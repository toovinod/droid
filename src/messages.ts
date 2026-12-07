import type { RPCSchema } from "electrobun/view";

export const terminalSize = { cols: 80, rows: 24 } as const;

export type TerminalMessages = {
  bun: RPCSchema<{
    requests: { start: { params: {}; response: void } };
    messages: { input: { bytes: number[] } };
  }>;
  webview: RPCSchema<{
    requests: {};
    messages: { output: { bytes: number[] }; exited: { code: number } };
  }>;
};
