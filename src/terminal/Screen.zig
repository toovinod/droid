const std = @import("std");
const c = @import("c");
const grapheme = @import("grapheme.zig");
pub const Style = @import("Style.zig");

const Screen = @This();

allocator: std.mem.Allocator,
locale: c.locale_t,
cells: []Cell,
wraps: []?usize,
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
history: []?Line = &.{},
history_start: usize = 0,
history_count: usize = 0,
history_added: u64 = 0,

pub const Position = struct { row: usize = 0, col: usize = 0 };

pub const Cell = struct {
    scalar: ?u21 = null,
    width: Width = .single,
    natural_wide: bool = false,
    style: Style = .{},
    combining: std.ArrayList(u32) = .empty,

    pub const Width = enum { single, wide, continuation };
};

pub const Line = struct { cells: []Cell, wrap: ?usize = null };

const Saved = struct { cursor: Position, style: Style, wrap_pending: bool, autowrap: bool, origin: bool };

pub fn init(allocator: std.mem.Allocator, rows: u16, cols: u16) !Screen {
    if (rows == 0 or cols == 0) return error.InvalidSize;
    const locale = c.newlocale(c.LC_CTYPE_MASK, "en_US.UTF-8", null) orelse
        return error.LocaleUnavailable;
    errdefer _ = c.freelocale(locale);

    const cells = try allocator.alloc(Cell, @as(usize, rows) * cols);
    errdefer allocator.free(cells);
    const wraps = try allocator.alloc(?usize, rows);
    @memset(wraps, null);
    @memset(cells, .{});
    return .{ .wraps = wraps, .allocator = allocator, .locale = locale, .cells = cells, .rows = rows, .cols = cols, .margin_bottom = rows - 1 };
}

pub fn deinit(self: *Screen) void {
    self.clearHistory();
    self.allocator.free(self.history);
    self.freeCells(self.cells);
    self.allocator.free(self.wraps);
    _ = c.freelocale(self.locale);
    self.* = undefined;
}

pub fn row(self: *const Screen, index: usize) []const Cell {
    return self.cells[index * self.cols ..][0..self.cols];
}

pub fn enableHistory(self: *Screen, max_rows: usize) !void {
    std.debug.assert(self.history.len == 0);
    self.history = try self.allocator.alloc(?Line, max_rows);
    @memset(self.history, null);
}

pub fn historyRow(self: *const Screen, index: usize) []const Cell {
    std.debug.assert(index < self.history_count);
    return self.historyLine(index).cells;
}

pub fn historyLine(self: *const Screen, index: usize) Line {
    return self.history[(self.history_start + index) % self.history.len].?;
}

fn clearHistory(self: *Screen) void {
    for (self.history) |*entry| {
        if (entry.*) |line| self.freeCells(line.cells);
        entry.* = null;
    }
    self.history_start = 0;
    self.history_count = 0;
}

fn remember(self: *Screen, cells: []Cell, wrap: ?usize) void {
    if (self.history.len == 0) return;
    const saved = self.allocator.dupe(Cell, cells) catch return;
    @memset(cells, .{});
    self.keepHistory(.{ .cells = saved, .wrap = wrap });
}

fn keepHistory(self: *Screen, line: Line) void {
    const slot = (self.history_start + self.history_count) % self.history.len;
    if (self.history_count == self.history.len) {
        self.freeCells(self.history[slot].?.cells);
        self.history_start = (self.history_start + 1) % self.history.len;
    } else {
        self.history_count += 1;
    }
    self.history[slot] = line;
    self.history_added +%= 1;
}

fn freeCells(self: *Screen, cells: []Cell) void {
    for (cells) |*cell| cell.combining.deinit(self.allocator);
    self.allocator.free(cells);
}

pub fn resizeGrid(self: *Screen, cells: []Cell, wraps: []?usize, rows: usize, cols: usize) void {
    @memset(cells, .{});
    const first = (self.cursor.row + 1) -| rows;
    @memset(wraps, null);

    for (0..@min(rows, self.rows - first)) |index| {
        const source = self.cells[(first + index) * self.cols ..][0..self.cols];
        const target = cells[index * cols ..][0..cols];
        const count = @min(cols, self.cols);
        const intact = if (source[count - 1].width == .wide) count - 1 else count;
        @memcpy(target[0..intact], source[0..intact]);
        @memset(source[0..intact], .{});
        if (self.wraps[first + index]) |end| wraps[index] = @min(end, cols);
    }
    self.freeCells(self.cells);
    self.allocator.free(self.wraps);
    self.cells = cells;
    self.wraps = wraps;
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
    if (try self.extendGlyph(scalar, width)) return;
    if (width == 0) return;
    if (self.wrap_pending) self.softWrap(self.cols);

    const wide = width == 2 and self.cols > 1;
    if (wide and self.cursor.col == self.cols - 1 and self.autowrap)
        self.softWrap(self.cols - 1);

    const index = self.cursorIndex();
    const fits_wide = wide and self.cursor.col < self.cols - 1;
    if (self.insert_mode) self.shiftCharacters(if (fits_wide) 2 else 1, true);
    self.clearGlyph(index);
    if (fits_wide) {
        self.clearGlyph(index + 1);
        self.cells[index + 1] = .{ .width = .continuation, .style = self.style };
    }
    self.cells[index] = .{
        .scalar = if (width < 0) 0xfffd else scalar,
        .natural_wide = width == 2,
        .width = if (fits_wide) .wide else .single,
        .style = self.style,
    };

    self.last_printed = index;
    const next = self.cursor.col + if (fits_wide) @as(usize, 2) else 1;
    self.wrap_pending = next == self.cols and self.autowrap;
    self.cursor.col = @min(next, self.cols - 1);
}

fn extendGlyph(self: *Screen, scalar: u21, width: c_int) std.mem.Allocator.Error!bool {
    const index = self.last_printed orelse return false;
    const cell = &self.cells[index];
    const base = cell.scalar orelse return false;
    if (!grapheme.extends(base, cell.combining.items, scalar)) return false;
    if (cell.combining.items.len == grapheme.max_extensions) return true;
    try cell.combining.append(self.allocator, scalar);
    if (!cell.natural_wide and (width == 2 or grapheme.emojiExtension(base, scalar)))
        self.widenGlyph(index);
    return true;
}

fn widenGlyph(self: *Screen, index: usize) void {
    var glyph = self.cells[index];
    glyph.natural_wide = true;
    self.cells[index].natural_wide = true;
    if (self.cols == 1) return;

    const col = index % self.cols;
    if (col == self.cols - 1) {
        if (!self.autowrap) return;
        self.cells[index] = .{ .style = glyph.style };
        self.softWrap(col);
    } else {
        self.cursor.col = col;
    }
    const destination = self.cursorIndex();
    if (destination != index) self.clearGlyph(destination);
    if (self.insert_mode) {
        self.cursor.col += 1;
        self.shiftCharacters(1, true);
        self.cursor.col -= 1;
    }
    self.clearGlyph(destination + 1);
    glyph.width = .wide;
    self.cells[destination] = glyph;
    self.cells[destination + 1] = .{ .width = .continuation, .style = glyph.style };
    self.last_printed = destination;
    const next = self.cursor.col + 2;
    self.wrap_pending = next == self.cols and self.autowrap;
    self.cursor.col = @min(next, self.cols - 1);
}

fn softWrap(self: *Screen, length: usize) void {
    self.wraps[self.cursor.row] = length;
    self.carriageReturn();
    self.advanceLine();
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
    self.wraps[self.cursor.row] = null;
    self.advanceLine();
}

fn advanceLine(self: *Screen) void {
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
            self.remember(self.cells[index * self.cols ..][0..self.cols], self.wraps[index]);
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
    const wraps = self.wraps[top .. bottom + 1];
    const shift = amount / self.cols;
    std.mem.rotate(Cell, region, if (up) amount else region.len - amount);
    std.mem.rotate(?usize, wraps, if (up) shift else wraps.len - shift);
    if (up) @memset(wraps[wraps.len - shift ..], null) else @memset(wraps[0..shift], null);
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
    @memset(self.wraps, null);
}

pub fn eraseDisplay(self: *Screen, mode: u16) void {
    const cursor = self.cursorIndex();
    switch (mode) {
        0 => self.erase(cursor, self.cells.len),
        1 => self.erase(0, cursor + 1),
        2 => {
            self.erase(0, self.cells.len);
            @memset(self.wraps, null);
        },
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
    const first_full = (first + self.cols - 1) / self.cols;
    const after_full = last / self.cols;
    if (first_full < after_full) @memset(self.wraps[first_full..after_full], null);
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

pub fn reflow(self: *const Screen, rows: u16, cols: u16) !Screen {
    var result = try init(self.allocator, rows, cols);
    errdefer result.deinit();
    try result.enableHistory(self.history.len);

    var layout = try Reflow.init(self.allocator, self.history.len + rows, rows, cols);
    defer layout.deinit();
    const cursor = self.anchor(self.cursor, self.wrap_pending);
    const saved = if (self.saved) |state| self.anchor(state.cursor, state.wrap_pending) else null;
    const printed = if (self.last_printed) |index| self.anchor(.{
        .row = index / self.cols,
        .col = index % self.cols,
    }, false) else null;

    var last = @max(self.cursor.row, if (self.saved) |state| state.cursor.row else 0);
    for (last + 1..self.rows) |index| {
        if (contentEnd(self.row(index)) > 0) last = index;
    }
    const total = self.history_count + last + 1;
    var index: usize = 0;
    while (index < total) : (index += 1) {
        const line = if (index < self.history_count)
            self.historyLine(index)
        else blk: {
            const row_index = index - self.history_count;
            break :blk Line{
                .cells = self.cells[row_index * self.cols ..][0..self.cols],
                .wrap = self.wraps[row_index],
            };
        };
        const anchors = [3]?Position{
            if (cursor.row == index) cursor else null,
            if (saved != null and saved.?.row == index) saved else null,
            if (printed != null and printed.?.row == index) printed else null,
        };
        if (!try layout.append(line, anchors)) break;
        if (line.wrap == null and index + 1 < total and !try layout.advance(false)) break;
    }

    const first = (layout.number + 1) -| rows;
    const history_first = first -| result.history.len;
    for (history_first..first) |row_index| result.keepHistory(layout.take(row_index));
    for (first..layout.number + 1) |row_index| {
        const destination = row_index - first;
        const line = layout.take(row_index);
        @memcpy(result.cells[destination * cols ..][0..cols], line.cells);
        result.wraps[destination] = line.wrap;
        self.allocator.free(line.cells);
    }

    const mapped = layout.mapped[0] orelse Position{};
    result.cursor = .{ .row = @min(mapped.row -| first, rows - 1), .col = @min(mapped.col, cols - 1) };
    result.wrap_pending = mapped.col == cols and self.autowrap;
    result.saved = self.saved;
    if (result.saved) |*state| {
        const point = layout.mapped[1] orelse mapped;
        state.cursor = .{ .row = @min(point.row -| first, rows - 1), .col = @min(point.col, cols - 1) };
        state.wrap_pending = point.col == cols and state.wrap_pending;
    }
    result.style = self.style;
    result.cursor_visible = self.cursor_visible;
    result.autowrap = self.autowrap;
    result.origin = self.origin;
    result.insert_mode = self.insert_mode;
    result.history_added = self.history_added;
    if (layout.mapped[2]) |point| {
        if (point.row >= first)
            result.last_printed = (point.row - first) * cols + point.col;
    }
    return result;
}

fn anchor(self: *const Screen, cursor: Position, pending: bool) Position {
    return .{ .row = self.history_count + cursor.row, .col = if (pending) self.cols else cursor.col };
}

fn contentEnd(cells: []const Cell) usize {
    var end = cells.len;
    while (end > 0) : (end -= 1) {
        const cell = cells[end - 1];
        if (cell.scalar != null or cell.width != .single or !std.meta.eql(cell.style, Style{}))
            break;
    }
    return end;
}

const Reflow = struct {
    allocator: std.mem.Allocator,
    slots: []?Line,
    rows: usize,
    cols: usize,
    number: usize = 0,
    column: usize = 0,
    mapped: [3]?Position = @splat(null),

    fn init(allocator: std.mem.Allocator, capacity: usize, rows: usize, cols: usize) !Reflow {
        const slots = try allocator.alloc(?Line, capacity);
        errdefer allocator.free(slots);
        @memset(slots, null);
        var layout: Reflow = .{ .allocator = allocator, .slots = slots, .rows = rows, .cols = cols };
        try layout.allocate();
        return layout;
    }

    fn deinit(self: *Reflow) void {
        for (self.slots) |entry| {
            if (entry) |line| self.free(line.cells);
        }
        self.allocator.free(self.slots);
    }

    fn free(self: *Reflow, cells: []Cell) void {
        for (cells) |*cell| cell.combining.deinit(self.allocator);
        self.allocator.free(cells);
    }

    fn allocate(self: *Reflow) !void {
        const cells = try self.allocator.alloc(Cell, self.cols);
        @memset(cells, .{});
        const slot = &self.slots[self.number % self.slots.len];
        if (slot.*) |line| self.free(line.cells);
        slot.* = .{ .cells = cells };
    }

    fn current(self: *Reflow) *Line {
        return &self.slots[self.number % self.slots.len].?;
    }

    fn advance(self: *Reflow, wrapped: bool) !bool {
        if (self.mapped[0]) |cursor| {
            if (self.number + 1 >= cursor.row + self.rows) return false;
        }
        if (wrapped) self.current().wrap = self.column;
        self.number += 1;
        self.column = 0;
        try self.allocate();
        return true;
    }

    fn take(self: *Reflow, number: usize) Line {
        const slot = &self.slots[number % self.slots.len];
        const line = slot.*.?;
        slot.* = null;
        return line;
    }

    fn append(self: *Reflow, line: Line, anchors: [3]?Position) !bool {
        var end = line.wrap orelse contentEnd(line.cells);
        for (anchors) |maybe| {
            if (maybe) |point| end = @max(end, point.col);
        }
        var index: usize = 0;
        while (index < end) {
            const cell = line.cells[index];
            const old_width: usize = if (cell.width == .wide) 2 else 1;
            const width: usize = if (cell.natural_wide and self.cols > 1) 2 else 1;
            if (self.column + width > self.cols and !try self.advance(true)) return false;
            self.map(anchors, index, old_width, width);
            var copy = cell;
            copy.combining = try cell.combining.clone(self.allocator);
            copy.width = if (width == 2) .wide else .single;
            const target = self.current().cells;
            target[self.column] = copy;
            if (width == 2)
                target[self.column + 1] = .{ .width = .continuation, .style = copy.style };
            self.column += width;
            index += old_width;
        }
        self.map(anchors, end, 1, 1);
        return true;
    }

    fn map(self: *Reflow, anchors: [3]?Position, index: usize, old_width: usize, width: usize) void {
        for (anchors, 0..) |maybe, slot| {
            const point = maybe orelse continue;
            if (point.col >= index and point.col < index + old_width) {
                self.mapped[slot] = .{
                    .row = self.number,
                    .col = self.column + @min(point.col - index, width - 1),
                };
            }
        }
    }
};
