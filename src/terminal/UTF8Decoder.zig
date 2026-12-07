const std = @import("std");

const UTF8Decoder = @This();

bytes: [4]u8 = undefined,
length: u3 = 0,
expected: u3 = 0,

pub const Result = union(enum) {
    pending,
    scalar: u21,
    retry,
};

pub fn feed(self: *UTF8Decoder, byte: u8) Result {
    if (self.length == 0) {
        if (byte < 0x80) return .{ .scalar = byte };
        if (byte < 0xc2 or byte > 0xf4) return .{ .scalar = 0xfffd };
        self.expected = std.unicode.utf8ByteSequenceLength(byte) catch unreachable;
    } else if (!self.validContinuation(byte)) {
        self.length = 0;
        return .retry;
    }

    self.bytes[self.length] = byte;
    self.length += 1;
    if (self.length < self.expected) return .pending;

    defer self.length = 0;
    return .{ .scalar = std.unicode.utf8Decode(self.bytes[0..self.length]) catch unreachable };
}

fn validContinuation(self: *const UTF8Decoder, byte: u8) bool {
    if (byte < 0x80 or byte > 0xbf) return false;
    if (self.length > 1) return true;
    return switch (self.bytes[0]) {
        0xe0 => byte >= 0xa0,
        0xed => byte <= 0x9f,
        0xf0 => byte >= 0x90,
        0xf4 => byte <= 0x8f,
        else => true,
    };
}

pub fn finish(self: *UTF8Decoder) bool {
    const incomplete = self.length != 0;
    self.length = 0;
    return incomplete;
}
