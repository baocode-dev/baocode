import { createAcpKernel } from "@baocode/kernel-acp";

export const KIRO_CAPABILITIES = [
  "model",
  "mode",
  "commands",
  "context",
  "images",
  "watchEdits",
  "catalog",
] as const;

export default createAcpKernel({
  id: "kiro",
  binary: "kiro-cli",
  args: ["acp"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: "curl -fsSL https://cli.kiro.dev/install | bash",
  loginHint: "Run `kiro-cli login` in a terminal to authenticate.",
  homepage: "https://kiro.dev",
  versionArgs: ["--version"],
  capabilities: [...KIRO_CAPABILITIES],
});
