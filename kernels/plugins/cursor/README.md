# @baocode/kernel-cursor

BaoCode kernel plugin for **Cursor Agent CLI**, communicating over the Agent Client Protocol (ACP) via `stdio`.

## CLI details

- **Binary:** `agent` (also accepts the explicit `cursor-agent` alias via `alternateBinaries`)
- **Launch command:** `agent acp` (or `cursor-agent acp`)
- **Install:**
  - macOS / Linux / WSL: `curl https://cursor.com/install -fsS | bash`
  - Windows (PowerShell): `irm 'https://cursor.com/install?win32=true' | iex`
- **Authentication:** Run `agent login` (or `cursor-agent login`), or set **Cursor API key** in Customize → Plugins (passed via `CURSOR_API_KEY`, stored in `SecretStore` only).
- **Homepage:** https://cursor.com/cli
- **Icon:** `icon.svg` and `icon-dark.svg` are from Iconify [`thesvg-color:cursor-light`](https://api.iconify.design/thesvg-color/cursor-light.svg) and [`thesvg-color:cursor-dark`](https://api.iconify.design/thesvg-color/cursor-dark.svg) ([theSVG](https://github.com/glincker/thesvg), MIT license; centered square `viewBox`; Cursor trademark belongs to Anysphere).

## Configuration

| Key | Type | Secret | Description |
| --- | --- | --- | --- |
| `binaryPath` | string | no | Custom path to `agent` or `cursor-agent` (useful if another `agent` binary is on `PATH`). |
| `apiKey` | string | yes | Optional `CURSOR_API_KEY` value. |
| `extraArgs` | string | no | Additional shell-quoted arguments appended after `agent acp`. |

## Verification status

- **Verified via documentation + mock tests** (neither `agent` nor `cursor-agent` was installed on the verification machine).
- Confirmed from Cursor CLI and ACP docs (2026): installer registers both `agent` and `cursor-agent`, native ACP subcommand is `agent acp` / `cursor-agent acp`, install scripts for Unix/Windows, `agent login` / `cursor-agent login`, and `CURSOR_API_KEY`.
