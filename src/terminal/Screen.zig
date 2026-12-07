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
margin_top: usize = 0,
margin_bottom: usize,
origin: bool = false,
insert_mode: bool = false,
history: []?[]Cell = &.{},
history_start: usize = 0,
history_count: usize = 0,
history_added: u64 = 0,

pub const Position = struct { row: usize = 0, col: usize = 0 };

pub const Cell = struct {
    scalar: ?u21 = null,
    width: Width = .single,
    style: Style = .{},
    combining: std.ArrayList(u32) = .empty,

    pub const Width = enum { single, wide, continuation };
};

const Saved = struct { cursor: Position, style: Style, wrap_pending: bool, autowrap: bool, origin: bool };

pub fn init(allocator: std.mem.Allocator, rows: u16, cols: u16) !Screen {
    if (rows == 0 or cols == 0) return error.InvalidSize;
    const locale = c.newlocale(c.LC_CTYPE_MASK, "en_US.UTF-8", null) orelse
        return error.LocaleUnavailable;
    errdefer _ = c.freelocale(locale);

    const cells = try allocator.alloc(Cell, @as(usize, rows) * cols);
    @memset(cells, .{});
    return .{ .allocator = allocator, .locale = locale, .cells = cells, .rows = rows, .cols = cols, .margin_bottom = rows - 1 };
}

pub fn deinit(self: *Screen) void {
    self.clearHistory();
    self.allocator.free(self.history);
    self.freeCells(self.cells);
    _ = c.freelocale(self.locale);
    self.* = undefined;
}

pub fn row(self: *const Screen, index: usize) []const Cell {
    return self.cells[index * self.cols ..][0..self.cols];
}

pub fn enableHistory(self: *Screen, max_rows: usize) !void {
    std.debug.assert(self.history.len == 0);
    self.history = try self.allocator.alloc(?[]Cell, max_rows);
    @memset(self.history, null);
}

pub fn historyRow(self: *const Screen, index: usize) []const Cell {
    std.debug.assert(index < self.history_count);
    return self.history[(self.history_start + index) % self.history.len].?;
}

fn clearHistory(self: *Screen) void {
    for (self.history) |*entry| {
        if (entry.*) |cells| self.freeCells(cells);
        entry.* = null;
    }
    self.history_start = 0;
    self.history_count = 0;
}

fn remember(self: *Screen, cells: []Cell) void {
    if (self.history.len == 0) return;
    const saved = self.allocator.dupe(Cell, cells) catch return;
    @memset(cells, .{});
    const slot = (self.history_start + self.history_count) % self.history.len;
    if (self.history_count == self.history.len) {
        self.freeCells(self.history[slot].?);
        self.history_start = (self.history_start + 1) % self.history.len;
    } else {
        self.history_count += 1;
    }
    self.history[slot] = saved;
    self.history_added +%= 1;
}

fn freeCells(self: *Screen, cells: []Cell) void {
    for (cells) |*cell| cell.combining.deinit(self.allocator);
    self.allocator.free(cells);
}

pub fn resize(self: *Screen, cells: []Cell, rows: usize, cols: usize) void {
    @memset(cells, .{});
    const first = (self.cursor.row + 1) -| rows;
    for (0..first) |index| self.remember(self.cells[index * self.cols ..][0..self.cols]);

    for (0..@min(rows, self.rows - first)) |index| {
        const source = self.cells[(first + index) * self.cols ..][0..self.cols];
        const target = cells[index * cols ..][0..cols];
        const count = @min(cols, self.cols);
        const intact = if (source[count - 1].width == .wide) count - 1 else count;
        @memcpy(target[0..intact], source[0..intact]);
        @memset(source[0..intact], .{});
    }
    self.freeCells(self.cells);
    self.cells = cells;
    self.rows = rows;
    self.cols = cols;
    self.margin_top = 0;
    self.margin_bottom = rows - 1;
    if (self.saved) |*saved| {
        saved.cursor.row = @min(saved.cursor.row -| first, rows - 1);
        saved.cursor.col = @min(saved.cursor.col, cols - 1);
        saved.wrap_pending = false;
    }
    self.move(self.cursor.row -| first, self.cursor.col);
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
    if (self.insert_mode) self.shiftCharacters(if (fits_wide) 2 else 1, true);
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
    if (self.cursor.row == self.margin_bottom) {
        self.scroll(1, true);
    } else {
        self.cursor.row = @min(self.cursor.row + 1, self.rows - 1);
    }
}

pub fn reverseIndex(self: *Screen) void {
    self.wrap_pending = false;
    self.last_printed = null;
    if (self.cursor.row == self.margin_top) {
        self.scroll(1, false);
    } else {
        self.cursor.row -|= 1;
    }
}

pub fn position(self: *Screen, row_index: usize, col: usize) void {
    const top = if (self.origin) self.margin_top else 0;
    const bottom = if (self.origin) self.margin_bottom else self.rows - 1;
    self.move(@min(top + row_index, bottom), col);
}

pub fn vertical(self: *Screen, count: usize, down: bool, col: usize) void {
    const row_index = self.cursor.row;
    const limit = if (down)
        (if (row_index <= self.margin_bottom) self.margin_bottom else self.rows - 1)
    else
        (if (row_index >= self.margin_top) self.margin_top else 0);
    self.move(if (down) @min(row_index + count, limit) else @max(row_index -| count, limit), col);
}

pub fn margins(self: *Screen, top: usize, bottom: usize) void {
    if (top >= bottom or bottom >= self.rows) return;
    self.margin_top = top;
    self.margin_bottom = bottom;
    self.position(0, 0);
}

pub fn scroll(self: *Screen, count: usize, up: bool) void {
    if (up and self.margin_top == 0 and self.margin_bottom == self.rows - 1) {
        for (0..@min(count, self.rows)) |index| {
            self.remember(self.cells[index * self.cols ..][0..self.cols]);
        }
    }
    self.scrollRows(self.margin_top, self.margin_bottom, count, up);
}

pub fn shiftLines(self: *Screen, count: usize, insert: bool) void {
    if (self.cursor.row < self.margin_top or self.cursor.row > self.margin_bottom) return;
    self.scrollRows(self.cursor.row, self.margin_bottom, count, !insert);
    self.wrap_pending = false;
}

fn scrollRows(self: *Screen, top: usize, bottom: usize, count: usize, up: bool) void {
    const start = top * self.cols;
    const end = (bottom + 1) * self.cols;
    const amount = @min(count, bottom - top + 1) * self.cols;
    const region = self.cells[start..end];
    std.mem.rotate(Cell, region, if (up) amount else region.len - amount);
    if (up) self.clear(end - amount, end) else self.clear(start, start + amount);
    self.last_printed = null;
}

pub fn shiftCharacters(self: *Screen, count: usize, insert: bool) void {
    const start = self.cursorIndex();
    const end = (self.cursor.row + 1) * self.cols;
    const amount = @min(count, end - start);
    if (amount == 0) return;

    // Remove any wide glyph cut by the edge or by the shifted range.
    self.clearSplit(start);
    self.clearSplit(if (insert) end - amount else start + amount);
    const region = self.cells[start..end];
    std.mem.rotate(Cell, region, if (insert) region.len - amount else amount);
    if (insert) self.clear(start, start + amount) else self.clear(end - amount, end);

    self.wrap_pending = false;
    self.last_printed = null;
}

fn clearSplit(self: *Screen, index: usize) void {
    if (index < self.cells.len and self.cells[index].width == .continuation)
        self.clearGlyph(index);
}

pub fn save(self: *Screen) void {
    self.saved = .{
        .cursor = self.cursor,
        .style = self.style,
        .wrap_pending = self.wrap_pending,
        .autowrap = self.autowrap,
        .origin = self.origin,
    };
}

pub fn restore(self: *Screen) void {
    const saved = self.saved orelse return;
    self.cursor = saved.cursor;
    self.style = saved.style;
    self.wrap_pending = saved.wrap_pending;
    self.autowrap = saved.autowrap;
    self.origin = saved.origin;
    self.last_printed = null;
}

pub fn reset(self: *Screen) void {
    self.style = .{};
    self.cursor_visible = true;
    self.autowrap = true;
    self.saved = null;
    self.margin_top = 0;
    self.margin_bottom = self.rows - 1;
    self.origin = false;
    self.insert_mode = false;
    self.move(0, 0);
    self.clear(0, self.cells.len);
}

pub fn eraseDisplay(self: *Screen, mode: u16) void {
    const cursor = self.cursorIndex();
    switch (mode) {
        0 => self.erase(cursor, self.cells.len),
        1 => self.erase(0, cursor + 1),
        2 => self.erase(0, self.cells.len),
        3 => self.clearHistory(),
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
