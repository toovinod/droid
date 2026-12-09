# Droid

<img src="macos/Resources/droid.png" alt="Droid logo" width="112">

Droid is a native macOS terminal powered by a Zig core and a Swift/AppKit interface. It opens your usual Zsh login shell.

- Run full-screen terminal programs like `vim` and `less`.
- Resize the window and reflow wrapped output, with 2,000 rows of scrollback.
- Use Unicode text, ANSI and true color, and native selection and clipboard shortcuts.
- Browse all 819 themes from Ghostty 1.4.0 offline. Open **Droid → Themes…** (⌘,) to switch live.

## Build and run

Requires macOS 14 or later, Zig 0.16.0, and the Xcode Command Line Tools.

```sh
zig build app -Doptimize=ReleaseSafe
open zig-out/Droid.app
```

Run the PTY integration tests with `zig build test`.
