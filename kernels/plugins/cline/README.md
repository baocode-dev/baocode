# @baocode/kernel-cline

BaoCode kernel plugin for **Cline CLI**, communicating over the Agent Client Protocol (ACP) via `stdio`.

## CLI details

- **Binary:** `cline`
- **Launch command:** `cline --acp`
- **Install:** `npm install -g cline` (requires Node.js 20+; Node.js 22+ recommended)
- **Authentication:** Run `cline auth` in a terminal to sign in with a Cline account or configure a BYOK provider (Anthropic, OpenAI, Gemini, OpenRouter, etc.).
- **Homepage:** https://cline.bot
- **Icon:** `icon.svg` and `icon-dark.svg` are from Iconify [`thesvg-color:cline`](https://api.iconify.design/thesvg-color/cline.svg) ([theSVG](https://github.com/glincker/thesvg), MIT license; `icon-dark.svg` uses a light foreground `#fafafa` for dark surfaces).

## Configuration

| Key | Type | Secret | Description |
| --- | --- | --- | --- |
| `binaryPath` | string | no | Custom path to `cline` (defaults to `PATH` lookup). |
| `extraArgs` | string | no | Additional shell-quoted arguments appended after `cline --acp`. |

## Verification status

- **Verified via documentation + mock tests** (the `cline` CLI binary was not installed on the verification machine).
- Confirmed from official `docs.cline.bot` and npm docs (2026): npm package `cline`, executable `cline`, ACP flag `--acp`, and `cline auth`.
