const std = @import("std");
const c = @import("c");
const core = @import("droid");
const Session = core.Session;
const Terminal = core.Terminal;
const input = Terminal.input;

const Panel = @This();
const allocator = std.heap.c_allocator;
const max_pending = 8 * 1024 * 1024;

session: Session,
terminal: Terminal,
pending: std.ArrayList(u8) = .empty,
written: usize = 0,

const Read = enum(c_int) { failed = -1, idle = 0, updated, closed };

const Screen = extern struct {
    rows: usize,
    cols: usize,
    cursor_row: usize,
    cursor_col: usize,
    history_rows: usize,
    history_added: u64,
    cursor_visible: bool,
    alternate: bool,
};

const Cell = extern struct {
    combining: ?[*]const u32 = null,
    combining_count: usize = 0,
    scalar: u32 = 0,
    foreground: u32 = 0xffffffff,
    background: u32 = 0xffffffff,
    width: u8 = 1,
    flags: u8 = 0,
};

pub export fn droid_open(rows: u16, cols: u16, directory: ?[*:0]const u8) ?*Panel {
    return open(rows, cols, if (directory) |path| std.mem.span(path) else null) catch null;
}

fn open(rows: u16, cols: u16, directory: ?[:0]const u8) !*Panel {
    const panel = try allocator.create(Panel);
    errdefer allocator.destroy(panel);
    var terminal = try Terminal.init(allocator, rows, cols);
    errdefer terminal.deinit();

    var environment: std.ArrayList(?[*:0]const u8) = .empty;
    defer environment.deinit(allocator);
    var inherited = c._NSGetEnviron().*;
    var locale = false;
    while (inherited[0] != null) : (inherited += 1) {
        const entry: [*:0]const u8 = @ptrCast(inherited[0]);
        const text = std.mem.span(entry);
        if (std.mem.startsWith(u8, text, "TERM=") or
            std.mem.startsWith(u8, text, "COLORTERM=") or
            std.mem.startsWith(u8, text, "TERM_PROGRAM=")) continue;
        locale = locale or (std.mem.startsWith(u8, text, "LANG=") and text.len > 5);
        try environment.append(allocator, entry);
    }
    try environment.appendSlice(allocator, &.{ "TERM=xterm-256color", "COLORTERM=truecolor", "TERM_PROGRAM=Droid" });
    if (!locale) try environment.append(allocator, "LANG=en_US.UTF-8");
    try environment.append(allocator, null);

    panel.* = .{
        .session = try Session.start(.{
            .path = "/bin/zsh",
            .argv = &.{ "zsh", "-l", "-i" },
            .cwd = directory,
            .env = environment.items[0 .. environment.items.len - 1 :null],
        }, .{ .rows = rows, .cols = cols }),
        .terminal = terminal,
    };
    return panel;
}

pub export fn droid_close(panel: *Panel) void {
    panel.session.deinit();
    panel.terminal.deinit();
    panel.pending.deinit(allocator);
    allocator.destroy(panel);
}

pub export fn droid_fd(panel: *const Panel) c_int {
    return panel.session.master;
}

pub export fn droid_resize(panel: *Panel, rows: u16, cols: u16) bool {
    var plan = (panel.terminal.prepareResize(rows, cols) catch return false) orelse return true;
    panel.session.resize(.{ .rows = rows, .cols = cols }) catch {
        plan.deinit(allocator);
        return false;
    };
    panel.terminal.applyResize(plan);
    return true;
}

pub export fn droid_read(panel: *Panel) Read {
    var buffer: [8192]u8 = undefined;
    var result: Read = .idle;
    for (0..8) |_| {
        const count = panel.session.read(&buffer) catch |err| return switch (err) {
            error.WouldBlock => result,
            else => .failed,
        };
        if (count == 0) {
            panel.terminal.finish() catch return .failed;
            _ = panel.session.pollExit() catch null;
            return .closed;
        }
        panel.terminal.feed(buffer[0..count]) catch return .failed;
        const replies = &panel.terminal.replies;
        if (!panel.queue(replies.items, false)) return .failed;
        replies.clearRetainingCapacity();
        result = .updated;
    }
    return result;
}

pub export fn droid_write(panel: *Panel) bool {
    while (panel.written < panel.pending.items.len) {
        const count = panel.session.write(panel.pending.items[panel.written..]) catch |err|
            return err == error.WouldBlock;
        if (count == 0) return false;
        panel.written += count;
    }
    panel.pending.clearRetainingCapacity();
    panel.written = 0;
    return true;
}

pub export fn droid_has_input(panel: *const Panel) bool {
    return panel.written < panel.pending.items.len;
}

pub export fn droid_text(panel: *Panel, text: ?[*]const u8, length: usize, paste: bool) bool {
    return panel.queue(if (text) |bytes| bytes[0..length] else return length == 0, paste);
}

pub export fn droid_key(panel: *Panel, raw_key: c_uint, modifiers: u8) bool {
    const key = std.enums.fromInt(input.Key, raw_key) orelse return false;
    var buffer: [24]u8 = undefined;
    return panel.queue(input.key(&buffer, key, @bitCast(modifiers & 7), panel.terminal.application_cursor, panel.terminal.application_keypad), false);
}

pub export fn droid_control(panel: *Panel, ascii: u8, alt: bool) bool {
    var buffer: [24]u8 = undefined;
    return panel.queue(input.control(&buffer, ascii, alt), false);
}

fn queue(panel: *Panel, bytes: []const u8, paste: bool) bool {
    if (bytes.len == 0) return true;
    if (bytes.len > max_pending - (panel.pending.items.len - panel.written) -| 12) return false;
    if (panel.written != 0) {
        const remaining = panel.pending.items[panel.written..];
        std.mem.copyForwards(u8, panel.pending.items[0..remaining.len], remaining);
        panel.pending.shrinkRetainingCapacity(remaining.len);
        panel.written = 0;
    }
    if (paste) {
        input.paste(allocator, &panel.pending, bytes, panel.terminal.bracketed_paste) catch return false;
    } else {
        panel.pending.appendSlice(allocator, bytes) catch return false;
    }
    return true;
}

pub export fn droid_screen(panel: *const Panel) Screen {
    const screen = &panel.terminal.screen;
    return .{
        .rows = screen.rows,
        .cols = screen.cols,
        .cursor_row = screen.cursor.row,
        .cursor_col = screen.cursor.col,
        .history_rows = screen.history_count,
        .history_added = screen.history_added,
        .cursor_visible = screen.cursor_visible,
        .alternate = panel.terminal.alternate,
    };
}

pub export fn droid_wrap(panel: *const Panel, scroll: usize, row: usize) usize {
    const screen = &panel.terminal.screen;
    if (row >= screen.rows) return 0;
    return @min(lineAt(screen, scroll, row).wrap orelse 0, screen.cols);
}

fn lineAt(screen: *const Terminal.Screen, scroll: usize, row: usize) struct {
    cells: []const Terminal.Screen.Cell,
    wrap: ?usize,
} {
    const line = screen.history_count - @min(scroll, screen.history_count) + row;
    if (line < screen.history_count) {
        const history = screen.historyLine(line);
        return .{ .cells = history.cells, .wrap = history.wrap };
    }
    const index = line - screen.history_count;
    return .{ .cells = screen.row(index), .wrap = screen.wraps[index] };
}

pub export fn droid_cell(panel: *const Panel, scroll: usize, row: usize, col: usize) Cell {
    const screen = &panel.terminal.screen;
    if (row >= screen.rows or col >= screen.cols) return .{};
    const source = lineAt(screen, scroll, row).cells;
    if (col >= source.len) return .{};
    const cell = &source[col];
    const style = cell.style;
    return .{
        .combining = if (cell.combining.items.len > 0) cell.combining.items.ptr else null,
        .combining_count = cell.combining.items.len,
        .scalar = if (cell.width == .wide and col + 1 == screen.cols) 0 else cell.scalar orelse 0,
        .foreground = encodeColor(style.foreground),
        .background = encodeColor(style.background),
        .width = switch (cell.width) {
            .continuation => 0,
            .single => 1,
            .wide => if (col + 1 < screen.cols) 2 else 1,
        },
        .flags = @bitCast(Flags{
            .bold = style.bold,
            .faint = style.faint,
            .italic = style.italic,
            .underline = style.underline,
            .inverse = style.inverse,
            .strikethrough = style.strikethrough,
        }),
    };
}

const Flags = packed struct(u8) {
    bold: bool,
    faint: bool,
    italic: bool,
    underline: bool,
    inverse: bool,
    strikethrough: bool,
    _: u2 = 0,
};

fn encodeColor(color: Terminal.Screen.Style.Color) u32 {
    return switch (color) {
        .default => 0xffffffff,
        .indexed => |i| 0x01000000 | @as(u32, i),
        .rgb => |rgb| (@as(u32, rgb.r) << 16) | (@as(u32, rgb.g) << 8) | rgb.b,
    };
}
