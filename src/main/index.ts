import { BrowserView, BrowserWindow } from "electrobun/main";
import type { TerminalMessages } from "../messages";
import { startShell } from "./pty";

let shell: ReturnType<typeof startShell> | undefined;
let closing = false;

const rpc = BrowserView.defineRPC<TerminalMessages>({
  handlers: {
    requests: {
      start() {
        if (shell || closing) return;

        shell = startShell((bytes) => {
          if (!closing) rpc.send.output({ bytes: Array.from(bytes) });
        });
        void shell.exited.then((code) => {
          if (!closing) rpc.send.exited({ code });
        });
      },
    },
    messages: {
      input({ bytes }) {
        shell?.writeInput(Uint8Array.from(bytes));
      },
    },
  },
});

const window = new BrowserWindow({
  title: "Droid",
  url: "views://terminal/index.html",
  frame: { width: 784, height: 548 },
  renderer: "native",
  rpc,
});

window.webview.setNavigationRules(["views://terminal/index.html"]);
window.on("close", () => {
  closing = true;
  shell?.closeShell();
});
