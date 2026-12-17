import { createAcpKernel } from "@baocode/kernel-acp";
import type { KernelHostContext } from "@baocode/kernel-sdk";

const BINARY = "kimi";
const INSTALL_COMMAND = "npm install -g @moonshot-ai/kimi-code";
const LOGIN_HINT =
  "Run `kimi` in a terminal to authenticate, or set KIMI_API_KEY.";
const HOMEPAGE = "https://github.com/MoonshotAI/kimi-code";

export const KIMI_CAPABILITIES = [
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
  return apiKey ? { KIMI_API_KEY: apiKey } : {};
}

export default createAcpKernel({
  id: "kimi",
  binary: BINARY,
  args: ["acp"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: INSTALL_COMMAND,
  loginHint: LOGIN_HINT,
  homepage: HOMEPAGE,
  versionArgs: ["--version"],
  capabilities: [...KIMI_CAPABILITIES],
  env: buildEnv,
});
