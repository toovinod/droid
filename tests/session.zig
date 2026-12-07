const std = @import("std");
const c = @import("c");
const Session = @import("droid").Session;

const size: Session.Size = .{ .rows = 24, .cols = 80 };
const zsh: Session.Command = .{ .path = "/bin/zsh", .argv = &.{ "zsh", "-f", "-i" } };
const timeout_ms = 5_000;

test "interactive Zsh receives UTF-8, initial dimensions, and resize" {
    var session = try Session.start(zsh, size);
    defer session.deinit();
    try std.testing.expect(try session.pollExit() == null);

    try send(&session, "stty -echo; printf '%s\\n' DROID_''READY\n");
    try expectOutput(&session, "DROID_READY\r\n");

    try send(&session, "printf '%s:%s\\n' DROID \"你好 😀\"; stty size\n");
    try expectOutput(&session, "DROID:你好 😀\r\n24 80\r\n");

    try session.resize(.{ .rows = 37, .cols = 101 });
    try send(&session, "stty size\n");
    try expectOutput(&session, "37 101\r\n");

    try send(&session, "exit 7\n");
    try expectOutputEnd(&session);
    try std.testing.expectEqual(Session.Exit{ .exited = 7 }, try session.wait());
    try std.testing.expectEqual(Session.Exit{ .exited = 7 }, (try session.pollExit()).?);
}

test "Ctrl+C reaches the foreground job and Zsh continues" {
    var session = try Session.start(zsh, size);
    defer session.deinit();

    try send(&session, "stty -echo; PROMPT=DROID_''PROMPT'> '\n");
    try expectOutput(&session, "DROID_PROMPT> ");

    try send(&session, "/bin/sh -c 'printf \"%s\\n\" JOB_\"\"READY; exec /bin/sleep 30'\n");
    try expectOutput(&session, "JOB_READY\r\n");
    try send(&session, "\x03");
    try expectOutput(&session, "DROID_PROMPT> ");
    try send(&session, "printf '%s:%s\\n' JOB_STATUS \"$?\"\n");
    try expectOutput(&session, "JOB_STATUS:130\r\n");

    try send(&session, "exit 0\n");
    try expectOutputEnd(&session);
    try std.testing.expectEqual(Session.Exit{ .exited = 0 }, try session.wait());
}

test "resize signals the foreground process" {
    const command: Session.Command = .{
        .path = "/bin/zsh",
        .argv = &.{ "zsh", "-f", "-c", "trap 'stty size; read -r; exit 0' WINCH; printf 'WATCHING\\n'; while :; do sleep .05; done" },
    };
    var session = try Session.start(command, size);
    defer session.deinit();

    try expectOutput(&session, "WATCHING\r\n");
    try session.resize(.{ .rows = 38, .cols = 102 });
    try expectOutput(&session, "38 102\r\n");
    try send(&session, "\n");
    try expectOutputEnd(&session);
    try std.testing.expectEqual(Session.Exit{ .exited = 0 }, try session.wait());
}

test "wait reports termination by signal" {
    const command: Session.Command = .{
        .path = "/bin/zsh",
        .argv = &.{ "zsh", "-f", "-c", "kill -TERM $$" },
    };
    var session = try Session.start(command, size);
    defer session.deinit();

    try std.testing.expectEqual(Session.Exit{ .signaled = c.SIGTERM }, try session.wait());
    try expectOutputEnd(&session);
}

test "spawn reports invalid size, executable, and working directory" {
    try std.testing.expectError(error.InvalidSize, Session.start(zsh, .{ .rows = 0, .cols = 80 }));
    try std.testing.expectError(error.ExecFailed, Session.start(.{
        .path = "/dev/null/droid",
        .argv = &.{"droid"},
    }, size));
    var command = zsh;
    command.cwd = "/dev/null";
    try std.testing.expectError(error.ChangeDirectoryFailed, Session.start(command, size));
}

test "deinit reaps a running child" {
    const command: Session.Command = .{ .path = "/bin/sleep", .argv = &.{ "sleep", "30" } };
    var session = try Session.start(command, size);
    const pid = session.pid.?;
    session.deinit();

    var status: c_int = undefined;
    try std.testing.expectEqual(@as(c.pid_t, -1), c.waitpid(pid, &status, c.WNOHANG));
    try std.testing.expectEqual(@as(c_int, c.ECHILD), c.__error().*);
}

fn send(session: *Session, bytes: []const u8) !void {
    const deadline = deadlineMs();
    var remaining = bytes;
    while (remaining.len > 0) {
        try ready(session, c.POLLOUT, deadline);
        const count = session.write(remaining) catch |err| switch (err) {
            error.WouldBlock => continue,
            else => return err,
        };
        remaining = remaining[count..];
    }
}

fn expectOutput(session: *Session, needle: []const u8) !void {
    const deadline = deadlineMs();
    var received: [8192]u8 = undefined;
    var length: usize = 0;
    while (length < received.len) {
        const count = readReady(session, received[length..], deadline) catch |err| {
            std.debug.print("Waiting for {s}, received {s}\n", .{ needle, received[0..length] });
            return err;
        };
        if (count == 0) return error.UnexpectedOutputEnd;
        length += count;
        if (std.mem.indexOf(u8, received[0..length], needle) != null) return;
    }
    return error.ExpectedOutputMissing;
}

fn expectOutputEnd(session: *Session) !void {
    const deadline = deadlineMs();
    var buffer: [1024]u8 = undefined;
    while (try readReady(session, &buffer, deadline) != 0) {}
}

fn readReady(session: *Session, buffer: []u8, deadline: u64) !usize {
    while (true) {
        try ready(session, c.POLLIN, deadline);
        return session.read(buffer) catch |err| switch (err) {
            error.WouldBlock => continue,
            else => return err,
        };
    }
}

fn deadlineMs() u64 {
    return monotonicMs() + timeout_ms;
}

fn monotonicMs() u64 {
    return c.clock_gettime_nsec_np(c.CLOCK_MONOTONIC) / std.time.ns_per_ms;
}

fn ready(session: *Session, events: c_short, deadline: u64) !void {
    var fd: c.pollfd = .{ .fd = session.master, .events = events, .revents = 0 };
    while (true) {
        const now = monotonicMs();
        if (now >= deadline) return error.Timeout;
        const result = c.poll(&fd, 1, @intCast(deadline - now));
        if (result > 0) return;
        if (result == 0) return error.Timeout;
        if (c.__error().* != c.EINTR) return error.PollFailed;
    }
}
