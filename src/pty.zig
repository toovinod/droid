const c = @import("c");

pub const Size = struct {
    rows: u16,
    cols: u16,
    width: u16 = 0,
    height: u16 = 0,

    pub fn native(self: Size) error{InvalidSize}!c.winsize {
        if (self.rows == 0 or self.cols == 0) return error.InvalidSize;
        return .{
            .ws_row = self.rows,
            .ws_col = self.cols,
            .ws_xpixel = self.width,
            .ws_ypixel = self.height,
        };
    }
};

pub const Pair = struct {
    master: c_int,
    slave: c_int,

    pub fn open(size: Size) !Pair {
        var dimensions = try size.native();
        var pair: Pair = undefined;
        if (c.openpty(&pair.master, &pair.slave, null, null, &dimensions) < 0)
            return error.OpenPtyFailed;
        errdefer _ = c.close(pair.master);
        errdefer _ = c.close(pair.slave);

        try closeOnExec(&pair.master);
        try closeOnExec(&pair.slave);
        if (c.fcntl(pair.master, c.F_SETFL, @as(c_int, c.O_NONBLOCK)) < 0)
            return error.ConfigureMasterFailed;

        var attributes: c.termios = undefined;
        if (c.tcgetattr(pair.slave, &attributes) < 0) return error.GetAttributesFailed;
        attributes.c_iflag |= c.IUTF8;
        if (c.tcsetattr(pair.slave, c.TCSANOW, &attributes) < 0)
            return error.SetAttributesFailed;

        return pair;
    }
};

pub fn closeOnExec(fd: *c_int) !void {
    // Child setup replaces descriptors 0 through 2.
    if (fd.* < 3) {
        const duplicate = c.fcntl(fd.*, c.F_DUPFD_CLOEXEC, @as(c_int, 3));
        if (duplicate < 0) return error.ConfigureDescriptorFailed;
        _ = c.close(fd.*);
        fd.* = duplicate;
    } else if (c.fcntl(fd.*, c.F_SETFD, @as(c_int, c.FD_CLOEXEC)) < 0) {
        return error.ConfigureDescriptorFailed;
    }
}
