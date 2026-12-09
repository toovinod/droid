const CFString = opaque {};

extern "c" fn CFStringCreateWithCharacters(?*const anyopaque, [*]const u16, isize) ?*const CFString;
extern "c" fn CFStringGetRangeOfComposedCharactersAtIndex(*const CFString, isize) extern struct {
    location: isize,
    length: isize,
};
extern "c" fn CFRelease(*const CFString) void;

pub const max_extensions = 32;

pub fn extends(base: u21, tail: []const u32, next: u21) bool {
    if (base < 0x80 and next < 0x80 and tail.len == 0) return false;
    var units: [2 * (max_extensions + 2)]u16 = undefined;
    var len = encode(base, &units);
    for (tail) |scalar| len += encode(scalar, units[len..]);
    len += encode(next, units[len..]);
    const string = CFStringCreateWithCharacters(null, &units, @intCast(len)) orelse return false;
    defer CFRelease(string);
    return CFStringGetRangeOfComposedCharactersAtIndex(string, 0).length == len;
}

fn encode(scalar: u32, output: []u16) usize {
    if (scalar <= 0xffff) {
        output[0] = @intCast(scalar);
        return 1;
    }
    const value = scalar - 0x10000;
    output[0] = @intCast(0xd800 + (value >> 10));
    output[1] = @intCast(0xdc00 + (value & 0x3ff));
    return 2;
}

pub fn emojiExtension(base: u21, next: u21) bool {
    return switch (next) {
        0xfe0f => base >= 0x203c or keycapBase(base),
        0x20e3 => keycapBase(base),
        0x1f1e6...0x1f1ff => base >= 0x1f1e6 and base <= 0x1f1ff,
        else => false,
    };
}

fn keycapBase(scalar: u21) bool {
    return scalar == '#' or scalar == '*' or (scalar >= '0' and scalar <= '9');
}
