import type { ElectrobunConfig } from "electrobun";

export default {
  app: {
    name: "Droid",
    identifier: "dev.droid.terminal",
    version: "0.1.0",
  },
  build: {
    mainProcess: "bun",
    bun: { entrypoint: "src/main/index.ts" },
    views: { terminal: { entrypoint: "src/renderer/index.ts" } },
    copy: { "src/renderer/index.html": "views/terminal/index.html" },
  },
} satisfies ElectrobunConfig;
