const std = @import("std");
const c = @import("c");
pub const Style = @import("Style.zig");

const Screen = @This();

allocator: std.mem.Allocator,
locale: c.locale_t,
cells: []Cell,
rows: usize,
cols: usize,
cursor: Position = .{},
saved: ?Saved = null,
style: Style = .{},
cursor_visible: bool = true,
autowrap: bool = true,
wrap_pending: bool = false,
last_printed: ?usize = null,

pub const Position = struct { row: usize = 0, col: usize = 0 };

pub const Cell = struct {
    scalar: ?u21 = null,
    width: Width = .single,
    style: Style = .{},
    combining: std.ArrayList(u21) = .empty,

    pub const Width = enum { single, wide, continuation };
};

const Saved = struct { cursor: Position, style: Style, wrap_pending: bool, autowrap: bool };

pub fn init(allocator: std.mem.Allocator, rows: u16, cols: u16) !Screen {
    if (rows == 0 or cols == 0) return error.InvalidSize;
    const locale = c.newlocale(c.LC_CTYPE_MASK, "en_US.UTF-8", null) orelse
        return error.LocaleUnavailable;
    errdefer _ = c.freelocale(locale);

    const cells = try allocator.alloc(Cell, @as(usize, rows) * cols);
    @memset(cells, .{});
    return .{ .allocator = allocator, .locale = locale, .cells = cells, .rows = rows, .cols = cols };
}

pub fn deinit(self: *Screen) void {
    for (self.cells) |*cell| cell.combining.deinit(self.allocator);
    self.allocator.free(self.cells);
    _ = c.freelocale(self.locale);
    self.* = undefined;
}

pub fn row(self: *const Screen, index: usize) []const Cell {
    return self.cells[index * self.cols ..][0..self.cols];
}

pub fn print(self: *Screen, scalar: u21) std.mem.Allocator.Error!void {
    const width = if (scalar < 0x7f) 1 else c.wcwidth_l(@intCast(scalar), self.locale);
    if (width == 0) {
        try self.combine(scalar);
        return;
    }

    if (self.wrap_pending) {
        self.carriageReturn();
        self.lineFeed();
    }

    const wide = width == 2 and self.cols > 1;
    if (wide and self.cursor.col == self.cols - 1 and self.autowrap) {
        self.carriageReturn();
        self.lineFeed();
    }

    const index = self.cursorIndex();
    const fits_wide = wide and self.cursor.col < self.cols - 1;
    self.clearGlyph(index);
    if (fits_wide) {
        self.clearGlyph(index + 1);
        self.cells[index + 1] = .{ .width = .continuation, .style = self.style };
    }
    self.cells[index] = .{
        .scalar = if (width < 0 or (width == 2 and !fits_wide)) 0xfffd else scalar,
        .width = if (fits_wide) .wide else .single,
        .style = self.style,
    };

    self.last_printed = index;
    const next = self.cursor.col + if (fits_wide) @as(usize, 2) else 1;
    self.wrap_pending = next == self.cols and self.autowrap;
    self.cursor.col = @min(next, self.cols - 1);
}

fn combine(self: *Screen, scalar: u21) std.mem.Allocator.Error!void {
    const index = self.last_printed orelse return;
    const cell = &self.cells[index];
    if (cell.combining.items.len < 32) try cell.combining.append(self.allocator, scalar);
}

pub fn move(self: *Screen, row_index: usize, col: usize) void {
    self.cursor = .{ .row = @min(row_index, self.rows - 1), .col = @min(col, self.cols - 1) };
    self.wrap_pending = false;
    self.last_printed = null;
}

pub fn carriageReturn(self: *Screen) void {
    self.move(self.cursor.row, 0);
}

pub fn lineFeed(self: *Screen) void {
    self.wrap_pending = false;
    self.last_printed = null;
    if (self.cursor.row < self.rows - 1) {
        self.cursor.row += 1;
    } else {
        std.mem.rotate(Cell, self.cells, self.cols);
        self.clear(self.cells.len - self.cols, self.cells.len);
    }
}

pub fn reverseIndex(self: *Screen) void {
    self.wrap_pending = false;
    self.last_printed = null;
    if (self.cursor.row > 0) {
        self.cursor.row -= 1;
    } else {
        std.mem.rotate(Cell, self.cells, self.cells.len - self.cols);
        self.clear(0, self.cols);
    }
}

pub fn save(self: *Screen) void {
    self.saved = .{
        .cursor = self.cursor,
        .style = self.style,
        .wrap_pending = self.wrap_pending,
        .autowrap = self.autowrap,
    };
}

pub fn restore(self: *Screen) void {
    const saved = self.saved orelse return;
    self.cursor = saved.cursor;
    self.style = saved.style;
    self.wrap_pending = saved.wrap_pending;
    self.autowrap = saved.autowrap;
    self.last_printed = null;
}

pub fn reset(self: *Screen) void {
    self.style = .{};
    self.cursor_visible = true;
    self.autowrap = true;
    self.saved = null;
    self.move(0, 0);
    self.clear(0, self.cells.len);
}

pub fn eraseDisplay(self: *Screen, mode: u16) void {
    const cursor = self.cursorIndex();
    switch (mode) {
        0 => self.erase(cursor, self.cells.len),
        1 => self.erase(0, cursor + 1),
        2 => self.erase(0, self.cells.len),
        else => {},
    }
}

pub fn eraseLine(self: *Screen, mode: u16) void {
    const start = self.cursor.row * self.cols;
    const cursor = start + self.cursor.col;
    const end = start + self.cols;
    switch (mode) {
        0 => self.erase(cursor, end),
        1 => self.erase(start, cursor + 1),
        2 => self.erase(start, end),
        else => {},
    }
}

pub fn eraseCharacters(self: *Screen, count: u16) void {
    if (count == 0) return;
    const cursor = self.cursorIndex();
    self.erase(cursor, cursor + @min(count, self.cols - self.cursor.col));
}

fn cursorIndex(self: *const Screen) usize {
    return self.cursor.row * self.cols + self.cursor.col;
}

fn erase(self: *Screen, start: usize, end: usize) void {
    self.last_printed = null;
    const first = if (self.cells[start].width == .continuation) start - 1 else start;
    const last = if (self.cells[end - 1].width == .wide) end + 1 else end;
    self.clear(first, last);
}

fn clearGlyph(self: *Screen, index: usize) void {
    switch (self.cells[index].width) {
        .single => self.clear(index, index + 1),
        .wide => self.clear(index, index + 2),
        .continuation => self.clear(index - 1, index + 1),
    }
}

fn clear(self: *Screen, start: usize, end: usize) void {
    for (self.cells[start..end]) |*cell| {
        cell.combining.deinit(self.allocator);
        cell.* = .{ .style = self.style };
    }
}
