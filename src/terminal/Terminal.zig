const std = @import("std");
const UTF8Decoder = @import("UTF8Decoder.zig");
pub const Screen = @import("Screen.zig");

const Terminal = @This();

screen: Screen,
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
};

pub fn init(allocator: std.mem.Allocator, rows: u16, cols: u16) !Terminal {
    return .{ .screen = try Screen.init(allocator, rows, cols) };
}

pub fn deinit(self: *Terminal) void {
    self.screen.deinit();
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
                if (byte >= 0x30) self.state = .ground;
            },
            .csi => self.csiByte(byte),
            .csi_ignore => {
                if (byte >= 0x40 and byte <= 0x7e) self.state = .ground;
            },
            .string, .string_escape => unreachable,
        },
    }
}

fn text(self: *Terminal, byte: u8) std.mem.Allocator.Error!void {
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
        0x20...0x2f => self.state = .escape_intermediate,
        '7' => self.screen.save(),
        '8' => self.screen.restore(),
        'D' => self.screen.lineFeed(),
        'E' => {
            self.screen.carriageReturn();
            self.screen.lineFeed();
        },
        'M' => self.screen.reverseIndex(),
        'c' => self.screen.reset(),
        else => {},
    }
}

fn csiByte(self: *Terminal, byte: u8) void {
    const sequence = &self.csi;
    switch (byte) {
        '0'...'9' => {
            sequence.has_parameter = true;
            const previous = sequence.parameters[sequence.index] orelse 0;
            sequence.parameters[sequence.index] = previous *| 10 +| (byte - '0');
        },
        ';' => {
            sequence.has_parameter = true;
            if (sequence.index == sequence.parameters.len - 1) {
                self.state = .csi_ignore;
            } else {
                sequence.index += 1;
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
                self.setModes(byte, parameters);
            } else {
                self.dispatch(byte, parameters);
            }
        },
        else => self.state = .csi_ignore,
    }
}

fn dispatch(self: *Terminal, byte: u8, parameters: []const ?u16) void {
    const screen = &self.screen;
    const cursor = screen.cursor;
    const first = parameters[0] orelse 0;
    const count = @max(first, 1);
    switch (byte) {
        'A' => screen.move(cursor.row -| count, cursor.col),
        'B', 'e' => screen.move(cursor.row + count, cursor.col),
        'C', 'a' => screen.move(cursor.row, cursor.col + count),
        'D' => screen.move(cursor.row, cursor.col -| count),
        'E' => screen.move(cursor.row + count, 0),
        'F' => screen.move(cursor.row -| count, 0),
        'G', '`' => screen.move(cursor.row, count - 1),
        'H', 'f' => {
            const col = if (parameters.len > 1) parameters[1] orelse 0 else 0;
            screen.move(count - 1, @max(col, 1) - 1);
        },
        'd' => screen.move(count - 1, cursor.col),
        'J' => screen.eraseDisplay(first),
        'K' => screen.eraseLine(first),
        'X' => screen.eraseCharacters(count),
        'm' => screen.style.apply(parameters),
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
            7 => {
                self.screen.autowrap = enabled;
                if (!enabled) self.screen.wrap_pending = false;
            },
            25 => self.screen.cursor_visible = enabled,
            else => {},
        }
    }
}
