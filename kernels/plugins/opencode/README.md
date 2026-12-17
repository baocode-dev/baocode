# @baocode/kernel-opencode

BaoCode kernel plugin for **OpenCode**, communicating over the Agent Client Protocol (ACP) via `stdio`.

## CLI details

- **Binary:** `opencode`
- **Launch command:** `opencode acp`
- **Install:**
  - macOS / Linux: `curl -fsSL https://opencode.ai/install | bash` (see https://opencode.ai for v2 installer / Homebrew `brew install anomalyco/tap/opencode`)
  - npm: `npm install -g opencode-ai` (or `@opencode/cli` for v2)
- **Authentication:** Run `opencode` in a terminal and connect your preferred provider (e.g. via `/connect` or provider environment variables).
- **Homepage:** https://opencode.ai
- **Icon:** `icon.svg` and `icon-dark.svg` are adapted from Iconify [`logos:opencode-icon`](https://api.iconify.design/logos/opencode-icon.svg) ([SVG Logos](https://github.com/gilbarbara/logos), CC0-1.0; centered square `viewBox`, with a light-foreground dark-theme variant).

## Configuration

| Key | Type | Secret | Description |
| --- | --- | --- | --- |
| `binaryPath` | string | no | Custom path to `opencode` (defaults to `PATH` lookup). |
| `extraArgs` | string | no | Additional shell-quoted arguments appended after `opencode acp`. |

## Verification status

- **Verified via documentation + mock tests.**
- `/usr/local/bin/opencode` (`opencode-ai@1.1.23`) was present on the verification machine, but its bundled Mach-O arm64 binary (`/usr/local/lib/node_modules/opencode-ai/node_modules/opencode-darwin-arm64/bin/opencode`) terminated immediately with `SIGKILL` (exit code `137`), which the `opencode-ai` Node launcher wrapper swallowed as exit code `0` with no output. Reinstall OpenCode cleanly if you encounter the same behavior.
- ACP subcommand (`opencode acp`) and install commands were confirmed against official OpenCode / ACP documentation (2026) and exercised via a mock ACP subprocess test.
