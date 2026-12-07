const std = @import("std");

pub const Key = enum(u8) {
    up,
    down,
    right,
    left,
    home,
    end,
    page_up,
    page_down,
    insert,
    delete,
    backspace,
    enter,
    tab,
    escape,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
    kp_0,
    kp_1,
    kp_2,
    kp_3,
    kp_4,
    kp_5,
    kp_6,
    kp_7,
    kp_8,
    kp_9,
    kp_decimal,
    kp_divide,
    kp_multiply,
    kp_subtract,
    kp_add,
    kp_enter,
    kp_equal,
};

pub const Modifiers = packed struct(u8) {
    shift: bool = false,
    alt: bool = false,
    control: bool = false,
    _: u5 = 0,

    fn parameter(self: Modifiers) u8 {
        return 1 + @as(u8, @intFromBool(self.shift)) +
            2 * @as(u8, @intFromBool(self.alt)) + 4 * @as(u8, @intFromBool(self.control));
    }
};

pub fn key(buffer: *[24]u8, value: Key, mods: Modifiers, app_cursor: bool, app_keypad: bool) []const u8 {
    const modifier = mods.parameter();
    switch (value) {
        .up, .down, .right, .left, .home, .end => {
            const suffix = "ABCDHF"[@intFromEnum(value)];
            if (modifier != 1) return format(buffer, "\x1b[1;{d}{c}", .{ modifier, suffix });
            return format(buffer, "\x1b{c}{c}", .{ if (app_cursor) @as(u8, 'O') else '[', suffix });
        },
        .page_up, .page_down, .insert, .delete => {
            const code = [_]u8{ 5, 6, 2, 3 };
            return tilde(buffer, code[@intFromEnum(value) - @intFromEnum(Key.page_up)], modifier);
        },
        .backspace => return legacy(buffer, if (mods.control) 0x08 else 0x7f, mods.alt),
        .enter => return legacy(buffer, '\r', mods.alt),
        .tab => return if (mods.shift) "\x1b[Z" else legacy(buffer, '\t', mods.alt),
        .escape => return legacy(buffer, 0x1b, mods.alt),
        .f1, .f2, .f3, .f4 => {
            const suffix: u8 = 'P' + @intFromEnum(value) - @intFromEnum(Key.f1);
            return if (modifier == 1) format(buffer, "\x1bO{c}", .{suffix}) else format(buffer, "\x1b[1;{d}{c}", .{ modifier, suffix });
        },
        .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12 => {
            const code = [_]u8{ 15, 17, 18, 19, 20, 21, 23, 24 };
            return tilde(buffer, code[@intFromEnum(value) - @intFromEnum(Key.f5)], modifier);
        },
        else => {
            const index = @intFromEnum(value) - @intFromEnum(Key.kp_0);
            return if (app_keypad) format(buffer, "\x1bO{c}", .{"pqrstuvwxynojmkMX"[index]}) else legacy(buffer, "0123456789./*-+\r="[index], mods.alt);
        },
    }
}

pub fn control(buffer: *[24]u8, ascii: u8, alt: bool) []const u8 {
    const byte = switch (ascii) {
        'a'...'z' => ascii - 'a' + 1,
        '@'...'_',
        => ascii & 0x1f,
        ' ', '2' => 0,
        '3'...'7' => ascii - '3' + 0x1b,
        '8', '?' => 0x7f,
        else => return "",
    };
    return legacy(buffer, byte, alt);
}

fn tilde(buffer: *[24]u8, code: u8, modifier: u8) []const u8 {
    return if (modifier == 1) format(buffer, "\x1b[{d}~", .{code}) else format(buffer, "\x1b[{d};{d}~", .{ code, modifier });
}

fn legacy(buffer: *[24]u8, byte: u8, alt: bool) []const u8 {
    return if (alt) format(buffer, "\x1b{c}", .{byte}) else format(buffer, "{c}", .{byte});
}

fn format(buffer: *[24]u8, comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.bufPrint(buffer, fmt, args) catch unreachable;
}

pub fn paste(allocator: std.mem.Allocator, output: *std.ArrayList(u8), text: []const u8, bracketed: bool) !void {
    const start = "\x1b[200~";
    const end = "\x1b[201~";
    const previous = output.items.len;
    errdefer output.shrinkRetainingCapacity(previous);
    try output.ensureUnusedCapacity(allocator, text.len + if (bracketed) start.len + end.len else 0);
    if (bracketed) output.appendSliceAssumeCapacity(start);
    var index: usize = 0;
    while (index < text.len) : (index += 1) {
        if (bracketed and std.mem.startsWith(u8, text[index..], end)) {
            index += end.len - 1;
            continue;
        }
        switch (text[index]) {
            '\r' => {
                if (index + 1 < text.len and text[index + 1] == '\n') index += 1;
                output.appendAssumeCapacity('\r');
            },
            '\n' => output.appendAssumeCapacity('\r'),
            else => |byte| output.appendAssumeCapacity(byte),
        }
    }
    if (bracketed) output.appendSliceAssumeCapacity(end);
}
