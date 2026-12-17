import { createAcpKernel } from "@baocode/kernel-acp";
import type { KernelHostContext } from "@baocode/kernel-sdk";

export const COPILOT_CAPABILITIES = [
  "model",
  "mode",
  "commands",
  "context",
  "images",
  "watchEdits",
  "catalog",
] as const;

function buildEnv(ctx: KernelHostContext): Record<string, string | undefined> {
  const token = ctx.secrets.token?.trim();
  return token ? { COPILOT_GITHUB_TOKEN: token } : {};
}

export default createAcpKernel({
  id: "copilot",
  binary: "copilot",
  args: ["--acp", "--stdio"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: "npm install -g @github/copilot",
  loginHint: "Run `copilot` and execute `/login`, or set a GitHub token (COPILOT_GITHUB_TOKEN).",
  homepage: "https://github.com/github/copilot-cli",
  versionArgs: ["--version"],
  capabilities: [...COPILOT_CAPABILITIES],
  env: buildEnv,
});
