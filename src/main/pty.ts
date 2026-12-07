import { homedir } from "node:os";
import { terminalSize } from "../messages";

export function startShell(onOutput: (bytes: Uint8Array) => void) {
  let finishOutput!: () => void;
  const outputEnded = new Promise<void>((resolve) => { finishOutput = resolve; });

  const child = Bun.spawn(["/bin/zsh", "-f", "-i"], {
    cwd: homedir(),
    env: { ...process.env, TERM: "vt100", PS1: "droid%# ", PROMPT_EOL_MARK: "" },
    terminal: {
      ...terminalSize,
      data(_terminal, bytes) {
        onOutput(bytes);
      },
      exit() {
        finishOutput();
      },
    },
  });

  const terminal = child.terminal!;
  const exited = Promise.all([child.exited, outputEnded]).then(([code]) => {
    terminal.close();
    return code;
  });

  return {
    exited,
    writeInput(bytes: Uint8Array) {
      if (!terminal.closed) terminal.write(bytes);
    },
    closeShell() {
      if (child.exitCode === null) child.kill("SIGHUP");
      terminal.close();
      finishOutput();
    },
  };
}
