# Droid

Droid is a small macOS terminal emulator written in TypeScript. It opens one window with one local `zsh` session and an 80 × 24 screen. It starts in your home directory with a simple prompt.

## Run it

With Bun installed, run these commands from this folder:

```sh
bun install --frozen-lockfile
bun run --bun dev
```

The first launch fetches Electrobun's pinned macOS tools and builds the app. Run `bun run --bun build` to build without launching. On Apple Silicon, the development bundle is `build/dev-macos-arm64/Droid-dev.app`.

Run `bun test` for the parser and live PTY checks. Run `bun run --bun typecheck` after the first desktop build, which provides the Electrobun SDK types.

## Follow one command

1. `src/main/index.ts` opens the desktop window. When the view is ready, `startShell` in `src/main/pty.ts` starts `zsh` with its input and output attached to an OS pseudoterminal.
2. `src/renderer/index.ts` encodes typed text as UTF-8. Enter sends `0x0D`, and Ctrl+C sends `0x03`. `src/messages.ts` describes what the window and main process can send each other. The main process writes the input bytes to the PTY.
3. `Parser.feed` in `src/terminal/parser.ts` reads the returned bytes and recognizes controls for things like color, cursor movement, and erasing. It keeps its state when a read ends in the middle of a character or sequence.
4. `Screen` in `src/terminal/screen.ts` owns the characters, their styles, and the cursor. `draw` in `src/renderer/renderer.ts` uses that state to paint the Canvas in `src/renderer/index.html`.

Try `pwd`, edit a command with Backspace, or run `printf '\033[31mred\033[0m\n'` and trace the red text from the parser to the Canvas. To see the PTY handle an interrupt, run `sleep 30` and press Ctrl+C.

Version 1 implements a basic VT subset and 16 ANSI colors. Full-screen programs and Unicode character widths require additional terminal behavior.
