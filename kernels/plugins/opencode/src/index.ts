import { createAcpKernel } from "@baocode/kernel-acp";

export const OPENCODE_CAPABILITIES = [
  "model",
  "mode",
  "commands",
  "context",
  "images",
  "watchEdits",
  "catalog",
] as const;

export default createAcpKernel({
  id: "opencode",
  binary: "opencode",
  args: ["acp"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: "curl -fsSL https://opencode.ai/install | bash",
  loginHint: "Run `opencode` in a terminal to connect an LLM provider.",
  homepage: "https://opencode.ai",
  versionArgs: ["--version"],
  capabilities: [...OPENCODE_CAPABILITIES],
});
