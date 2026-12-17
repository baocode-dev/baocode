import { createAcpKernel } from "@baocode/kernel-acp";
import type { KernelHostContext } from "@baocode/kernel-sdk";

export const GOOSE_CAPABILITIES = [
  "model",
  "mode",
  "commands",
  "context",
  "images",
  "watchEdits",
  "catalog",
] as const;

function buildEnv(ctx: KernelHostContext): Record<string, string | undefined> {
  return ctx.config.disableKeyring === true ? { GOOSE_DISABLE_KEYRING: "true" } : {};
}

export default createAcpKernel({
  id: "goose",
  binary: "goose",
  args: ["acp"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand:
    "curl -fsSL https://github.com/aaif-goose/goose/releases/download/stable/download_cli.sh | bash",
  loginHint: "Run `goose configure` in a terminal to choose a provider and model.",
  homepage: "https://goose-docs.ai",
  versionArgs: ["--version"],
  capabilities: [...GOOSE_CAPABILITIES],
  env: buildEnv,
});
