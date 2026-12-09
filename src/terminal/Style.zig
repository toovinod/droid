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

pub fn apply(self: *Style, parameters: []const ?u16, subparameters: u32) void {
    var index: usize = 0;
    while (index < parameters.len) : (index += 1) {
        const code = parameters[index] orelse 0;
        const following = (subparameters >> @as(u5, @intCast(index))) >> 1;
        const sub_count = @ctz(~following);
        if (sub_count != 0) {
            const args = parameters[index + 1 ..][0..sub_count];
            index += sub_count;
            switch (code) {
                4 => if (args.len == 1) {
                    switch (args[0] orelse 1) {
                        0 => self.underline = false,
                        1...5 => self.underline = true,
                        else => {},
                    }
                },
                38, 48 => {
                    const color = colonColor(args) orelse continue;
                    if (code == 38) self.foreground = color else self.background = color;
                },
                else => {},
            }
            continue;
        }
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
                const end = if (following == 0)
                    parameters.len
                else
                    index + @ctz(following);
                const color = extendedColor(parameters[0..end], &index) orelse continue;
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

fn colonColor(args: []const ?u16) ?Color {
    switch (args[0] orelse return null) {
        2 => {
            if (args.len != 4 and args.len != 5) return null;
            return rgb(args[args.len - 3 ..]);
        },
        5 => {
            if (args.len != 2) return null;
            return .{ .indexed = component(args[1]) orelse return null };
        },
        else => return null,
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
            return rgb(args[1..4]);
        },
        5 => {
            if (args.len < 2) return null;
            index.* += 1;
            return .{ .indexed = component(args[1]) orelse return null };
        },
        else => return null,
    }
}

fn rgb(args: []const ?u16) ?Color {
    return .{ .rgb = .{
        .r = component(args[0]) orelse return null,
        .g = component(args[1]) orelse return null,
        .b = component(args[2]) orelse return null,
    } };
}

fn component(value: ?u16) ?u8 {
    const number = value orelse return null;
    if (number > 255) return null;
    return @intCast(number);
}
