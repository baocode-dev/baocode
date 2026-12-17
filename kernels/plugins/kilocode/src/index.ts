import { createAcpKernel } from "@baocode/kernel-acp";

const BINARY = "kilo";
const INSTALL_COMMAND = "npm install -g @kilocode/cli";
const LOGIN_HINT =
  "Run `kilo` in a terminal to sign in or configure your provider credentials.";
const HOMEPAGE = "https://kilo.ai";

export const KILOCODE_CAPABILITIES = [
  "model",
  "mode",
  "commands",
  "context",
  "images",
  "watchEdits",
  "catalog",
] as const;

export default createAcpKernel({
  id: "kilocode",
  binary: BINARY,
  alternateBinaries: ["kilocode"],
  args: ["acp"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: INSTALL_COMMAND,
  loginHint: LOGIN_HINT,
  homepage: HOMEPAGE,
  versionArgs: ["--version"],
  capabilities: [...KILOCODE_CAPABILITIES],
});
