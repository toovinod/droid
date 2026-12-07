const Style = @This();

foreground: Color = .default,
background: Color = .default,
bold: bool = false,
faint: bool = false,
italic: bool = false,
underline: bool = false,
inverse: bool = false,
strikethrough: bool = false,

pub const Color = union(enum) {
    default,
    indexed: u8,
    rgb: struct { r: u8, g: u8, b: u8 },
};

pub fn apply(self: *Style, parameters: []const ?u16) void {
    var index: usize = 0;
    while (index < parameters.len) : (index += 1) {
        const code = parameters[index] orelse 0;
        switch (code) {
            0 => self.* = .{},
            1 => self.bold = true,
            2 => self.faint = true,
            3 => self.italic = true,
            4 => self.underline = true,
            7 => self.inverse = true,
            9 => self.strikethrough = true,
            22 => {
                self.bold = false;
                self.faint = false;
            },
            23 => self.italic = false,
            24 => self.underline = false,
            27 => self.inverse = false,
            29 => self.strikethrough = false,
            30...37 => self.foreground = .{ .indexed = @intCast(code - 30) },
            38, 48 => {
                const color = extendedColor(parameters, &index) orelse continue;
                if (code == 38) self.foreground = color else self.background = color;
            },
            39 => self.foreground = .default,
            40...47 => self.background = .{ .indexed = @intCast(code - 40) },
            49 => self.background = .default,
            90...97 => self.foreground = .{ .indexed = @intCast(code - 90 + 8) },
            100...107 => self.background = .{ .indexed = @intCast(code - 100 + 8) },
            else => {},
        }
    }
}

fn extendedColor(parameters: []const ?u16, index: *usize) ?Color {
    index.* += 1;
    const args = parameters[index.*..];
    if (args.len == 0) return null;
    switch (args[0] orelse 0) {
        2 => {
            index.* += @min(args.len - 1, 3);
            if (args.len < 4) return null;
            return .{ .rgb = .{
                .r = component(args[1]) orelse return null,
                .g = component(args[2]) orelse return null,
                .b = component(args[3]) orelse return null,
            } };
        },
        5 => {
            if (args.len < 2) return null;
            index.* += 1;
            return .{ .indexed = component(args[1]) orelse return null };
        },
        else => return null,
    }
}

fn component(value: ?u16) ?u8 {
    const number = value orelse return null;
    if (number > 255) return null;
    return @intCast(number);
}
