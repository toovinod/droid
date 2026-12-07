# Droid

Droid is a macOS terminal emulator in development. The first milestone is the Zig PTY session. The VT engine and Swift/AppKit window are later milestones.

## Build and test

Use Zig 0.16.0 and the macOS command-line tools.

```sh
zig build test
```

The tests launch Zsh on a real PTY. They exercise UTF-8 byte I/O, job control, resizing, and process exit.

## PTY session

- `src/pty.zig` opens and configures the Darwin PTY pair.
- `src/termio/Session.zig` attaches the child to the slave and gives the caller nonblocking access to the master.

The session inherits the host environment. The caller supplies a command, terminal size, and optional working directory. The caller owns the session and serializes its operations. It should watch the master for readiness, retain unwritten input after a partial write, and read output while the child is running. Darwin may discard queued output when the session leader exits. Call `deinit` to close the master and reap the child.
