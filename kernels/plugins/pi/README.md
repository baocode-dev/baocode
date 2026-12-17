# @baocode/kernel-pi

BaoCode kernel plugin for [Pi](https://pi.dev) (`@earendil-works/pi-coding-agent`) using its native headless RPC mode (`pi --mode rpc`).

## Installation

Install Pi globally via npm (Node.js 22.19+; `--ignore-scripts` is recommended by Pi):

```bash
npm install -g --ignore-scripts @earendil-works/pi-coding-agent
```

Or via the standalone installer:

```bash
curl -fsSL https://pi.dev/install.sh | sh
```

> Note: `@mariozechner/pi-coding-agent` is deprecated on npm and points to `@earendil-works/pi-coding-agent`.

## Protocol & Flags

Pi does **not** ship a built-in ACP server. This plugin launches a long-lived `pi --mode rpc` subprocess and speaks Pi's native strict-LF JSONL RPC protocol over stdin/stdout (splitting solely on `\n`, never on `U+2028`/`U+2029`):

- **Launch:** `pi --mode rpc [--provider <p>] [--model <m>] [--session-dir <dir>] [--no-session]`
- **Commands:** `get_state`, `get_available_models`, `get_available_thinking_levels`, `get_commands`, `prompt` (with optional base64 `images`), `clear_queue`, `abort`, `set_model`, `set_thinking_level`, `set_session_name`, `switch_session`, `get_session_stats`
- **Events:** `message_start` / `message_update` (`text_delta`, `thinking_delta`, `text_end`, `thinking_end`) / `message_end`, `tool_execution_start` / `tool_execution_update` / `tool_execution_end`, `compaction_start` / `compaction_end`, `auto_retry_start`, `session_info_changed`, `thinking_level_changed`, `extension_ui_request`, and `agent_settled` (with `agent_end` fallback for legacy 0.x builds when `data.disposition` is absent)
- **Shutdown:** closes `stdin` for orderly shutdown before escalating to `SIGTERM` / `SIGKILL`
- **Version check:** `pi --version`

## Icon

`icon.svg` is from Iconify [`logos:pi-code`](https://api.iconify.design/logos/pi-code.svg) ([SVG Logos](https://github.com/gilbarbara/logos), CC0-1.0).

## Verification Status

Verified against `earendil-works/pi` `main` documentation (`packages/coding-agent/docs/rpc.md`, `rpc-commands.md`, `json.md`) and the npm registry (`@earendil-works/pi-coding-agent@1.10.0`, exposing `bin.pi`). `pi` was not installed on the verification machine, so runtime behavior is covered by mock subprocess tests.
