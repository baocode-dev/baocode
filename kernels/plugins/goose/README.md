# @baocode/kernel-goose

BaoCode kernel plugin for **Goose CLI** (Linux Foundation Agentic AI Foundation, originally created by Block), communicating over the Agent Client Protocol (ACP) via `stdio`.

## CLI details

- **Binary:** `goose`
- **Launch command:** `goose acp`
- **Install:**
  - macOS / Linux: `curl -fsSL https://github.com/aaif-goose/goose/releases/download/stable/download_cli.sh | bash` (pass `CONFIGURE=false` to skip the interactive wizard)
  - Homebrew: `brew install block-goose-cli`
- **Authentication / setup:** Run `goose configure` in a terminal to pick your LLM provider and credentials.
- **Homepage:** https://goose-docs.ai (repository: https://github.com/aaif-goose/goose)
- **Icon:** `icon.svg` and `icon-dark.svg` are from Iconify [`thesvg-color:goose-codename`](https://api.iconify.design/thesvg-color/goose-codename.svg) ([theSVG](https://github.com/glincker/thesvg), MIT license; `icon.svg` uses `#111111` for light surfaces and `icon-dark.svg` uses `#ffffff` for dark surfaces).

## Configuration

| Key | Type | Secret | Description |
| --- | --- | --- | --- |
| `binaryPath` | string | no | Custom path to `goose` (defaults to `PATH` lookup). |
| `disableKeyring` | boolean | no | Sets `GOOSE_DISABLE_KEYRING=true` to avoid blocking keyring prompts in headless ACP sessions. |
| `extraArgs` | string | no | Additional shell-quoted arguments appended after `goose acp`. |

## Verification status

- **Verified via documentation + mock tests** (the `goose` CLI binary was not installed on the verification machine).
- Confirmed from official `goose-docs.ai`, `aaif-goose/goose`, and Homebrew docs (2026): executable `goose`, ACP subcommand `goose acp`, install script on `aaif-goose/goose`, Homebrew formula `block-goose-cli`, and `goose configure`.
