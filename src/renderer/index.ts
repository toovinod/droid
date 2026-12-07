import { Electroview } from "electrobun/view";
import { terminalSize, type TerminalMessages } from "../messages";
import { Parser } from "../terminal/parser";
import { Screen } from "../terminal/screen";
import { draw } from "./renderer";

const terminal = document.querySelector<HTMLElement>("#terminal")!;
const canvas = document.querySelector<HTMLCanvasElement>("#screen")!;
const keyboard = document.querySelector<HTMLTextAreaElement>("#keyboard")!;
const status = document.querySelector<HTMLElement>("#session")!;
const size = document.querySelector<HTMLElement>("#size")!;
const screen = new Screen(terminalSize.cols, terminalSize.rows);
const parser = new Parser(screen);
const encoder = new TextEncoder();

let active = false;
let ended = false;
let drawPending = false;

const rpc = Electroview.defineRPC<TerminalMessages>({
  handlers: {
    requests: {},
    messages: {
      output({ bytes }) {
        parser.feed(Uint8Array.from(bytes));
        scheduleDraw();
      },
      exited({ code }) {
        ended = true;
        setStatus(`zsh exited (${code})`);
      },
    },
  },
});
new Electroview({ rpc });

function setStatus(label: string, running = false) {
  active = running;
  keyboard.readOnly = !running;
  status.textContent = label;
  status.dataset.active = String(running);
  scheduleDraw();
}

function scheduleDraw() {
  if (drawPending) return;
  drawPending = true;
  requestAnimationFrame(() => {
    drawPending = false;
    draw(canvas, screen, active && document.activeElement === keyboard && document.hasFocus());
  });
}

function sendInput(text: string) {
  if (active && text) rpc.send.input({ bytes: Array.from(encoder.encode(text)) });
}

keyboard.addEventListener("keydown", (event) => {
  if (!active || event.isComposing || event.metaKey || event.altKey) return;

  const key = event.key;
  if (event.ctrlKey && /^[a-z]$/i.test(key)) {
    event.preventDefault();
    sendInput(String.fromCharCode(key.toUpperCase().charCodeAt(0) & 0x1f));
    return;
  }

  const cursorPrefix = screen.applicationCursor ? "\x1bO" : "\x1b[";
  const specialKeys: Record<string, string> = {
    Enter: "\r", Backspace: "\x7f", Tab: "\t", Escape: "\x1b",
    ArrowUp: cursorPrefix + "A", ArrowDown: cursorPrefix + "B",
    ArrowRight: cursorPrefix + "C", ArrowLeft: cursorPrefix + "D",
  };
  const sequence = Object.hasOwn(specialKeys, key) ? specialKeys[key] : undefined;
  if (sequence !== undefined) {
    event.preventDefault();
    sendInput(sequence);
  }
});

keyboard.addEventListener("input", (event) => {
  if (event instanceof InputEvent && event.isComposing) return;
  sendInput(keyboard.value);
  keyboard.value = "";
});

keyboard.addEventListener("paste", (event) => {
  event.preventDefault();
  const text = event.clipboardData?.getData("text/plain");
  if (!text) return;

  const lines = text.replace(/\r\n|\n/g, "\r");
  sendInput(screen.bracketedPaste ? `\x1b[200~${lines}\x1b[201~` : lines);
});

terminal.addEventListener("pointerdown", () => keyboard.focus({ preventScroll: true }));
for (const event of ["dragover", "drop"]) document.addEventListener(event, (event) => event.preventDefault());
keyboard.addEventListener("focus", scheduleDraw);
keyboard.addEventListener("blur", scheduleDraw);
window.addEventListener("focus", scheduleDraw);
window.addEventListener("blur", scheduleDraw);
window.addEventListener("resize", scheduleDraw);

size.textContent = `${screen.cols} × ${screen.rows}`;
setStatus("Starting zsh…");

try {
  await rpc.request.start({});
  if (!ended) {
    setStatus("zsh", true);
    keyboard.focus({ preventScroll: true });
  }
} catch (error) {
  setStatus("Couldn’t start zsh");
  console.error(error);
}
