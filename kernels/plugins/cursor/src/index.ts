import { createAcpKernel } from "@baocode/kernel-acp";
import type { KernelHostContext } from "@baocode/kernel-sdk";

export const CURSOR_CAPABILITIES = [
  "model",
  "mode",
  "commands",
  "context",
  "images",
  "watchEdits",
  "catalog",
] as const;

function buildEnv(ctx: KernelHostContext): Record<string, string | undefined> {
  const apiKey = ctx.secrets.apiKey?.trim();
  return apiKey ? { CURSOR_API_KEY: apiKey } : {};
}

export default createAcpKernel({
  id: "cursor",
  binary: "agent",
  alternateBinaries: ["cursor-agent"],
  args: ["acp"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: "curl https://cursor.com/install -fsS | bash",
  loginHint: "Run `agent login` (or `cursor-agent login`), or set CURSOR_API_KEY.",
  homepage: "https://cursor.com/cli",
  versionArgs: ["--version"],
  capabilities: [...CURSOR_CAPABILITIES],
  env: buildEnv,
});
