# @baocode/kernel-cursor

BaoCode kernel plugin for **Cursor Agent CLI**, communicating over the Agent Client Protocol (ACP) via `stdio`.

## CLI details

- **Binary:** `agent` (also accepts the explicit `cursor-agent` alias via `alternateBinaries`)
- **Launch command:** `agent --trust acp` for sessions (or `cursor-agent --trust acp`) when `trustWorkspace` is enabled (default); `agent acp` when disabled or when listing sessions.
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
| `trustWorkspace` | boolean | no | Default `true`. Pass `--trust` when opening an ACP session so untrusted folders do not fail non-interactively (persists `.workspace-trusted` under `~/.cursor/projects/`; skipped for catalog listing and when `extraArgs` already supplies `--trust`, `--yolo`, `-f`, or `--force`). |
| `extraArgs` | string | no | Additional shell-quoted arguments appended after `agent acp`. |

## Verification status

- **Verified via Cursor CLI (`2026.12.15-99da7c2`) ACP handshake + mock tests.**
- Confirmed from live `agent` CLI: `agent acp` rejects `session/new` with `-32600 Workspace Trust Required` in untrusted folders, `agent --trust acp` succeeds and writes `~/.cursor/projects/<slug>/.workspace-trusted` on startup, and `session/list` succeeds without `--trust` without creating `.workspace-trusted`.
