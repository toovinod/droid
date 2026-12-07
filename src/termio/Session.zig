const c = @import("c");
const pty = @import("../pty.zig");

const Session = @This();

master: c_int,
pid: ?c.pid_t,
exit: ?Exit = null,

pub const Size = pty.Size;
pub const Exit = union(enum) {
    exited: u8,
    signaled: u8,
};

pub const Command = struct {
    path: [:0]const u8,
    argv: [:null]const ?[*:0]const u8,
    cwd: ?[:0]const u8 = null,
    env: ?[:null]const ?[*:0]const u8 = null,
};

pub fn start(command: Command, size: Size) !Session {
    const pair = try pty.Pair.open(size);
    errdefer _ = c.close(pair.master);
    defer _ = c.close(pair.slave);

    var setup_pipe: [2]c_int = undefined;
    if (c.pipe(&setup_pipe) < 0) return error.SetupPipeFailed;
    defer _ = c.close(setup_pipe[0]);
    var setup_writer = setup_pipe[1];
    defer if (setup_writer >= 0) {
        _ = c.close(setup_writer);
    };
    try pty.closeOnExec(&setup_pipe[0]);
    try pty.closeOnExec(&setup_writer);

    const env: [*c]const [*c]u8 = if (command.env) |entries| @ptrCast(entries.ptr) else @ptrCast(c._NSGetEnviron().*);
    const child = c.fork();
    if (child < 0) return error.ForkFailed;
    if (child == 0) {
        _ = c.close(pair.master);
        _ = c.close(setup_pipe[0]);
        execChild(command, @ptrCast(env), pair.slave, setup_writer);
    }

    _ = c.close(setup_writer);
    setup_writer = -1;
    var session: Session = .{ .master = pair.master, .pid = child };
    errdefer session.reapChild();

    // Successful exec closes the writer; a byte identifies a pre-exec failure.
    var failure: u8 = undefined;
    while (true) {
        const count = c.read(setup_pipe[0], &failure, 1);
        if (count == 0) return session;
        if (count == 1) return switch (failure) {
            1 => error.ChildSetupFailed,
            2 => error.ChangeDirectoryFailed,
            else => error.ExecFailed,
        };
        if (c.__error().* != c.EINTR) return error.SetupReadFailed;
    }
}

fn execChild(
    command: Command,
    env: [*c]const [*c]u8,
    slave: c_int,
    setup_writer: c_int,
) noreturn {
    if (c.setsid() < 0 or c.ioctl(slave, c.TIOCSCTTY, @as(c_int, 0)) < 0)
        childFailed(setup_writer, 1);
    for (0..3) |fd| {
        if (c.dup2(slave, @intCast(fd)) < 0) childFailed(setup_writer, 1);
    }
    _ = c.close(slave);

    // A GUI host may leave signals blocked or ignored.
    const default_signal: c.struct_sigaction = .{ .__sigaction_u = .{ .__sa_handler = null } };
    for ([_]c_int{ c.SIGHUP, c.SIGINT, c.SIGQUIT, c.SIGPIPE, c.SIGTERM, c.SIGCHLD, c.SIGTSTP, c.SIGTTIN, c.SIGTTOU }) |signal| {
        if (c.sigaction(signal, &default_signal, null) < 0) childFailed(setup_writer, 1);
    }
    var mask: c.sigset_t = undefined;
    if (c.sigemptyset(&mask) < 0 or c.sigprocmask(c.SIG_SETMASK, &mask, null) < 0)
        childFailed(setup_writer, 1);

    if (command.cwd) |cwd| {
        if (c.chdir(cwd.ptr) < 0) childFailed(setup_writer, 2);
    }
    _ = c.execve(command.path.ptr, @ptrCast(command.argv.ptr), env);
    childFailed(setup_writer, 3);
}

fn childFailed(fd: c_int, stage: u8) noreturn {
    while (c.write(fd, &stage, 1) < 0 and c.__error().* == c.EINTR) {}
    c._exit(127);
}

/// A nonblocking read. Zero indicates end of output for a nonempty buffer.
pub fn read(self: *const Session, buffer: []u8) !usize {
    while (true) {
        const count = c.read(self.master, buffer.ptr, buffer.len);
        if (count >= 0) return @intCast(count);
        switch (c.__error().*) {
            c.EINTR => continue,
            c.EAGAIN => return error.WouldBlock,
            c.EIO => return 0,
            else => return error.ReadFailed,
        }
    }
}

/// The caller retains any bytes left after a partial write.
pub fn write(self: *const Session, bytes: []const u8) !usize {
    while (true) {
        const count = c.write(self.master, bytes.ptr, bytes.len);
        if (count >= 0) return @intCast(count);
        switch (c.__error().*) {
            c.EINTR => continue,
            c.EAGAIN => return error.WouldBlock,
            else => return error.WriteFailed,
        }
    }
}

pub fn resize(self: *const Session, size: Size) !void {
    var dimensions = try size.native();
    if (c.ioctl(self.master, c.TIOCSWINSZ, &dimensions) < 0) return error.ResizeFailed;
}

pub fn pollExit(self: *Session) !?Exit {
    return self.waitForExit(c.WNOHANG);
}

pub fn wait(self: *Session) !Exit {
    return (try self.waitForExit(0)) orelse error.WaitFailed;
}

fn waitForExit(self: *Session, options: c_int) !?Exit {
    const child = self.pid orelse return self.exit;
    while (true) {
        var status: c_int = undefined;
        const result = c.waitpid(child, &status, options);
        if (result == 0) return null;
        if (result < 0) {
            switch (c.__error().*) {
                c.EINTR => continue,
                c.ECHILD => self.pid = null,
                else => {},
            }
            return error.WaitFailed;
        }
        if (c.WIFEXITED(status)) {
            self.exit = .{ .exited = @intCast(c.WEXITSTATUS(status)) };
        } else if (c.WIFSIGNALED(status)) {
            self.exit = .{ .signaled = @intCast(c.WTERMSIG(status)) };
        } else {
            continue;
        }
        self.pid = null;
        return self.exit;
    }
}

fn reapChild(self: *Session) void {
    _ = self.pollExit() catch null;
    if (self.pid) |child| {
        _ = c.kill(child, c.SIGKILL);
        _ = self.wait() catch {};
    }
}

pub fn deinit(self: *Session) void {
    _ = c.close(self.master);
    self.reapChild();
    self.* = undefined;
}
