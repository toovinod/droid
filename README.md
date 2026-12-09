# Droid

Droid is a single-pane macOS terminal. A Swift/AppKit view draws the Zig terminal core and hosts your normal Zsh login session.

## Build and test

Use Zig 0.16.0 and the macOS command-line tools. The app runs on macOS 14 or later.

```sh
zig build app -Doptimize=ReleaseSafe
open zig-out/Droid.app
zig build test
```

Drag to select text, use the Edit menu or Command-C and Command-V to copy and paste, and use the scroll wheel or Shift-Page Up and Shift-Page Down to view earlier output.

The PTY tests launch Zsh on a real PTY. They exercise UTF-8 byte I/O, job control, resizing, and process exit.

## PTY session

- `src/pty.zig` opens and configures the Darwin PTY pair.
- `src/termio/Session.zig` attaches the child to the slave and gives the caller nonblocking access to the master.

The session inherits the host environment. The caller supplies a command, terminal size, and optional working directory. The caller owns the session and serializes its operations. It should watch the master for readiness, retain unwritten input after a partial write, and read output while the child is running. Darwin may discard queued output when the session leader exits. Call `deinit` to close the master and reap the child.

## Terminal emulation

`src/terminal/Terminal.zig` accepts raw PTY output through `feed`. The parser keeps UTF-8 and escape-sequence state across reads. The screen exposes the visible grid, cell styles, and cursor. It supports basic cursor controls, erasing, autowrap, and viewport scrolling, with indexed and RGB colors. Character widths use macOS's UTF-8 locale. Wide characters and combining marks have cell support. Call `finish` after the last read to flush an incomplete UTF-8 sequence.

The core supports an alternate screen, scrolling regions, application cursor and keypad modes, and bracketed paste. The normal screen keeps the last 2,000 scrolled rows. Resize preserves existing cells and keeps the cursor in view. The normal screen and its scrollback reflow soft-wrapped lines when columns change. Hard line breaks are preserved, including when copying across wrapped rows. Full-screen programs keep their grid and redraw after a resize. The terminal groups composed text, including joined emoji and flags, before drawing a cell.
