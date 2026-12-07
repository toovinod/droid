import { homedir } from "node:os";
import { expect, test } from "bun:test";
import { startShell } from "../src/main/pty";

test("zsh takes commands and Ctrl+C through the real PTY", async () => {
  const decoder = new TextDecoder();
  const encoder = new TextEncoder();
  let output = "";
  const shell = startShell((bytes) => { output += decoder.decode(bytes, { stream: true }); });

  async function waitForOutput(text: string) {
    const deadline = performance.now() + 2500;
    while (!output.includes(text) && performance.now() < deadline) await Bun.sleep(10);
    expect(output).toContain(text);
  }

  try {
    await waitForOutput("droid% ");
    shell.writeInput(encoder.encode("pwd\r"));
    await waitForOutput(`\n${homedir()}\r\n`);

    shell.writeInput(encoder.encode("printf 'droid-%s\\n' sleeping; /bin/sleep 30\r"));
    await waitForOutput("droid-sleeping\r\n");
    await Bun.sleep(100);
    shell.writeInput(Uint8Array.of(0x03));
    shell.writeInput(encoder.encode("printf 'droid-%s\\n' alive; exit\r"));
    await waitForOutput("droid-alive\r\n");
    expect(await shell.exited).toBe(0);
  } finally {
    shell.closeShell();
  }
});

test("closing a live terminal ends its shell session", async () => {
  const shell = startShell(() => {});
  shell.closeShell();
  expect(await shell.exited).toBeNumber();
});
