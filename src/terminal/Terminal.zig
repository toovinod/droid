const std = @import("std");
pub const input = @import("input.zig");
const UTF8Decoder = @import("UTF8Decoder.zig");
pub const Screen = @import("Screen.zig");

const Terminal = @This();

screen: Screen,
inactive: Screen,
alternate: bool = false,
application_cursor: bool = false,
application_keypad: bool = false,
bracketed_paste: bool = false,
replies: std.ArrayList(u8) = .empty,
charsets: [2]bool = .{ false, false },
active_charset: u1 = 0,
charset_target: ?u1 = null,
decoder: UTF8Decoder = .{},
state: State = .ground,
csi: CSI = .{},
osc: bool = false,

const State = enum { ground, escape, escape_intermediate, csi, csi_ignore, string, string_escape };
const CSI = struct {
    // Longer sequences are discarded through their final byte.
    parameters: [32]?u16 = @splat(null),
    index: usize = 0,
    private: bool = false,
    has_parameter: bool = false,
    // One bit per parameter introduced by a colon.
    subparameters: u32 = 0,
};

pub fn init(allocator: std.mem.Allocator, rows: u16, cols: u16) !Terminal {
    var screen = try Screen.init(allocator, rows, cols);
    errdefer screen.deinit();
    try screen.enableHistory(2000);
    return .{ .screen = screen, .inactive = try Screen.init(allocator, rows, cols) };
}

pub fn deinit(self: *Terminal) void {
    self.replies.deinit(self.screen.allocator);
    self.screen.deinit();
    self.inactive.deinit();
}

pub const Resize = struct {
    primary: Screen,
    alternate: []Screen.Cell,
    alternate_wraps: []?usize,
    rows: u16,
    cols: u16,

    pub fn deinit(self: *Resize, allocator: std.mem.Allocator) void {
        self.primary.deinit();
        allocator.free(self.alternate);
        allocator.free(self.alternate_wraps);
    }
};

pub fn prepareResize(self: *const Terminal, rows: u16, cols: u16) !?Resize {
    if (rows == 0 or cols == 0) return error.InvalidSize;
    if (rows == self.screen.rows and cols == self.screen.cols) return null;
    const allocator = self.screen.allocator;
    const primary = if (self.alternate) &self.inactive else &self.screen;
    var reflowed = try primary.reflow(rows, cols);
    errdefer reflowed.deinit();
    const cells = try allocator.alloc(Screen.Cell, @as(usize, rows) * cols);
    errdefer allocator.free(cells);
    return .{
        .primary = reflowed,
        .alternate = cells,
        .alternate_wraps = try allocator.alloc(?usize, rows),
        .rows = rows,
        .cols = cols,
    };
}

pub fn applyResize(self: *Terminal, resize: Resize) void {
    const primary = if (self.alternate) &self.inactive else &self.screen;
    const alternate = if (self.alternate) &self.screen else &self.inactive;
    primary.deinit();
    primary.* = resize.primary;
    alternate.resizeGrid(resize.alternate, resize.alternate_wraps, resize.rows, resize.cols);
}

pub fn feed(self: *Terminal, bytes: []const u8) std.mem.Allocator.Error!void {
    for (bytes) |byte| try self.consume(byte);
}

pub fn finish(self: *Terminal) std.mem.Allocator.Error!void {
    self.state = .ground;
    if (self.decoder.finish()) try self.screen.print(0xfffd);
}

fn consume(self: *Terminal, byte: u8) std.mem.Allocator.Error!void {
    if (byte == 0x18 or byte == 0x1a) {
        if (self.decoder.finish()) try self.screen.print(0xfffd);
        self.state = .ground;
        return;
    }

    switch (self.state) {
        .string, .string_escape => {
            if (self.state == .string_escape and byte == '\\' or self.osc and byte == 0x07) {
                self.state = .ground;
            } else {
                self.state = if (byte == 0x1b) .string_escape else .string;
            }
            return;
        },
        else => {},
    }

    switch (byte) {
        0x1b => {
            if (self.decoder.finish()) try self.screen.print(0xfffd);
            self.state = .escape;
        },
        0x00...0x1a, 0x1c...0x1f => {
            if (self.decoder.finish()) try self.screen.print(0xfffd);
            self.control(byte);
        },
        0x7f => {
            if (self.decoder.finish()) try self.screen.print(0xfffd);
        },
        else => switch (self.state) {
            .ground => try self.text(byte),
            .escape => self.escape(byte),
            .escape_intermediate => {
                if (byte >= 0x30) {
                    self.state = .ground;
                    if (self.charset_target) |target| self.charsets[target] = byte == '0';
                } else {
                    self.charset_target = null;
                }
            },
            .csi => try self.csiByte(byte),
            .csi_ignore => {
                if (byte >= 0x40 and byte <= 0x7e) self.state = .ground;
            },
            .string, .string_escape => unreachable,
        },
    }
}

fn text(self: *Terminal, byte: u8) std.mem.Allocator.Error!void {
    if (self.charsets[self.active_charset] and self.decoder.length == 0 and byte >= 0x60 and byte <= 0x7e) {
        try self.screen.print(line_drawing[byte - 0x60]);
        return;
    }
    switch (self.decoder.feed(byte)) {
        .pending => {},
        .scalar => |scalar| try self.screen.print(scalar),
        .retry => {
            try self.screen.print(0xfffd);
            switch (self.decoder.feed(byte)) {
                .pending => {},
                .scalar => |scalar| try self.screen.print(scalar),
                .retry => unreachable,
            }
        },
    }
}

fn control(self: *Terminal, byte: u8) void {
    const screen = &self.screen;
    switch (byte) {
        0x08 => screen.move(screen.cursor.row, screen.cursor.col -| 1),
        0x09 => screen.move(screen.cursor.row, (screen.cursor.col / 8 + 1) * 8),
        0x0a...0x0c => screen.lineFeed(),
        0x0d => screen.carriageReturn(),
        0x0e => self.active_charset = 1,
        0x0f => self.active_charset = 0,
        else => {},
    }
}

fn escape(self: *Terminal, byte: u8) void {
    self.state = .ground;
    switch (byte) {
        '[' => {
            self.csi = .{};
            self.state = .csi;
        },
        ']', 'P', 'X', '^', '_' => {
            self.osc = byte == ']';
            self.state = .string;
        },
        0x20...0x2f => {
            self.charset_target = switch (byte) {
                '(' => 0,
                ')' => 1,
                else => null,
            };
            self.state = .escape_intermediate;
        },
        '7' => self.screen.save(),
        '8' => self.screen.restore(),
        'D' => self.screen.lineFeed(),
        'E' => {
            self.screen.carriageReturn();
            self.screen.lineFeed();
        },
        'M' => self.screen.reverseIndex(),
        '=' => self.application_keypad = true,
        '>' => self.application_keypad = false,
        'c' => {
            self.switchScreen(false, false);
            self.screen.reset();
            self.inactive.reset();
            self.application_cursor = false;
            self.application_keypad = false;
            self.bracketed_paste = false;
            self.charsets = .{ false, false };
            self.active_charset = 0;
        },
        else => {},
    }
}

fn csiByte(self: *Terminal, byte: u8) std.mem.Allocator.Error!void {
    const sequence = &self.csi;
    switch (byte) {
        '0'...'9' => {
            sequence.has_parameter = true;
            const previous = sequence.parameters[sequence.index] orelse 0;
            sequence.parameters[sequence.index] = previous *| 10 +| (byte - '0');
        },
        ';', ':' => {
            sequence.has_parameter = true;
            if (sequence.index == sequence.parameters.len - 1) {
                self.state = .csi_ignore;
            } else {
                sequence.index += 1;
                if (byte == ':') sequence.subparameters |= @as(u32, 1) << @as(u5, @intCast(sequence.index));
            }
        },
        '?' => {
            if (!sequence.has_parameter and !sequence.private) {
                sequence.private = true;
            } else {
                self.state = .csi_ignore;
            }
        },
        0x40...0x7e => {
            self.state = .ground;
            const parameters = sequence.parameters[0 .. sequence.index + 1];
            if (sequence.private) {
                if (sequence.subparameters != 0) return;
                if (byte == 'n') try self.statusReply(parameters[0] orelse 0, true) else self.setModes(byte, parameters);
            } else if (byte == 'm') {
                self.screen.style.apply(parameters, sequence.subparameters);
            } else if (sequence.subparameters == 0) {
                try self.dispatch(byte, parameters);
            }
        },
        else => self.state = .csi_ignore,
    }
}

fn dispatch(self: *Terminal, byte: u8, parameters: []const ?u16) std.mem.Allocator.Error!void {
    const screen = &self.screen;
    const cursor = screen.cursor;
    const first = parameters[0] orelse 0;
    const count = @max(first, 1);
    switch (byte) {
        'A' => screen.vertical(count, false, cursor.col),
        'B', 'e' => screen.vertical(count, true, cursor.col),
        'C', 'a' => screen.move(cursor.row, cursor.col + count),
        'D' => screen.move(cursor.row, cursor.col -| count),
        'E' => screen.vertical(count, true, 0),
        'F' => screen.vertical(count, false, 0),
        'G', '`' => screen.move(cursor.row, count - 1),
        'H', 'f' => {
            const col = if (parameters.len > 1) parameters[1] orelse 0 else 0;
            screen.position(count - 1, @max(col, 1) - 1);
        },
        'd' => screen.position(count - 1, cursor.col),
        'J' => screen.eraseDisplay(first),
        'K' => screen.eraseLine(first),
        'X' => screen.eraseCharacters(count),
        '@' => screen.shiftCharacters(count, true),
        'P' => screen.shiftCharacters(count, false),
        'L' => screen.shiftLines(count, true),
        'M' => screen.shiftLines(count, false),
        'S' => screen.scroll(count, true),
        'T' => screen.scroll(count, false),
        'r' => {
            const bottom: usize = if (parameters.len > 1) parameters[1] orelse 0 else 0;
            screen.margins(count - 1, if (bottom == 0) screen.rows - 1 else bottom - 1);
        },
        'h', 'l' => {
            for (parameters) |parameter| {
                if (parameter == 4) screen.insert_mode = byte == 'h';
            }
        },
        'c' => if (first == 0) try self.reply("\x1b[?1;2c"),
        'n' => try self.statusReply(first, false),
        's' => screen.save(),
        'u' => screen.restore(),
        else => {},
    }
}

fn setModes(self: *Terminal, byte: u8, parameters: []const ?u16) void {
    if (byte != 'h' and byte != 'l') return;
    const enabled = byte == 'h';
    for (parameters) |parameter| {
        switch (parameter orelse 0) {
            1 => self.application_cursor = enabled,
            6 => {
                self.screen.origin = enabled;
                self.screen.position(0, 0);
            },
            7 => {
                self.screen.autowrap = enabled;
                if (!enabled) self.screen.wrap_pending = false;
            },
            25 => self.screen.cursor_visible = enabled,
            47 => self.switchScreen(enabled, false),
            1047 => {
                if (!enabled and self.alternate) self.screen.reset();
                self.switchScreen(enabled, false);
            },
            1048 => if (enabled) self.screen.save() else self.screen.restore(),
            1049 => self.switchScreen(enabled, true),
            2004 => self.bracketed_paste = enabled,
            else => {},
        }
    }
}

fn switchScreen(self: *Terminal, alternate: bool, clear: bool) void {
    if (self.alternate == alternate) return;
    const visible = self.screen.cursor_visible;
    std.mem.swap(Screen, &self.screen, &self.inactive);
    self.alternate = alternate;
    if (alternate and clear) self.screen.reset();
    self.screen.cursor_visible = visible;
}

fn statusReply(self: *Terminal, request: u16, private: bool) std.mem.Allocator.Error!void {
    switch (request) {
        5 => if (!private) try self.reply("\x1b[0n"),
        6 => {
            var buffer: [32]u8 = undefined;
            const screen = &self.screen;
            const row = screen.cursor.row -| (if (screen.origin) screen.margin_top else 0);
            const response = std.fmt.bufPrint(&buffer, "\x1b[{s}{d};{d}R", .{
                if (private) "?" else "", row + 1, screen.cursor.col + 1,
            }) catch unreachable;
            try self.reply(response);
        },
        else => {},
    }
}

fn reply(self: *Terminal, bytes: []const u8) std.mem.Allocator.Error!void {
    if (self.replies.items.len + bytes.len <= 64 * 1024)
        try self.replies.appendSlice(self.screen.allocator, bytes);
}

const line_drawing = [_]u21{
    '◆',
    '▒',
    '␉',
    '␌',
    '␍',
    '␊',
    '°',
    '±',
    '␤',
    '␋',
    '┘',
    '┐',
    '┌',
    '└',
    '┼',
    '⎺',
    '⎻',
    '─',
    '⎼',
    '⎽',
    '├',
    '┤',
    '┴',
    '┬',
    '│',
    '≤',
    '≥',
    'π',
    '≠',
    '£',
    '·',
};
