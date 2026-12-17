import { createAcpKernel } from "@baocode/kernel-acp";

export const CLINE_CAPABILITIES = [
  "model",
  "mode",
  "commands",
  "context",
  "images",
  "watchEdits",
  "catalog",
] as const;

export default createAcpKernel({
  id: "cline",
  binary: "cline",
  args: ["--acp"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: "npm install -g cline",
  loginHint: "Run `cline auth` in a terminal to sign in or configure a provider.",
  homepage: "https://cline.bot",
  versionArgs: ["--version"],
  capabilities: [...CLINE_CAPABILITIES],
});
