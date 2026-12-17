# @baocode/kernel-codex

BaoCode kernel plugin for **OpenAI Codex CLI**, speaking the native `codex app-server --stdio` newline-delimited JSON-RPC protocol.

## CLI details

- **Binary:** `codex`
- **Launch command:** `codex app-server --stdio`
- **Install:**
  - npm: `npm install -g @openai/codex`
  - Bun: `bun add -g @openai/codex`
  - Homebrew: `brew install --cask codex`
- **Authentication:** Run `codex login` in a terminal.
- **Homepage:** https://github.com/openai/codex
- **Icon:** `icon.svg` is derived from `codex-color.svg` in [`@lobehub/icons-static-svg`](https://github.com/lobehub/lobe-icons) (MIT license; outer white square removed and `viewBox` tightened; Codex/OpenAI trademark belongs to OpenAI).

## Supported protocol features

- Lifecycle: `initialize`, `initialized` notification, `model/list` (with graceful fallback to defaults), `thread/start`, `thread/resume`, `thread/list` (for session catalog), `thread/rollback` (for rewind), `turn/start` (text, notes, base64 data-URI images, `model`, `effort`, `approvalPolicy`, `sandboxPolicy`), `turn/interrupt`.
- Streaming notifications: `item/started`, `item/completed`, `item/agentMessage/delta`, `item/reasoning/summaryTextDelta`, `item/reasoning/textDelta`, `item/commandExecution/outputDelta`, `item/plan/delta`, `thread/tokenUsage/updated`, `thread/name/updated`, `turn/started`, `turn/completed`, `error`.
- Approvals: `item/commandExecution/requestApproval` and `item/fileChange/requestApproval` mapped to `accept` / `acceptForSession` / `decline`.
- File changes parsed via `parseUnifiedDiff` and emitted as both diff cards and `fileEdited` events.
- Note: `codex app-server` omits `"jsonrpc": "2.0"` on outbound frames; the client accepts frames with or without that field.

## Configuration

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `binaryPath` | string | — | Custom path to `codex` (defaults to `PATH` lookup). |
| `sandboxMode` | enum | `workspace-write` | `read-only`, `workspace-write`, or `danger-full-access` (Agent mode; Ask mode always uses `read-only`). |
| `approvalPolicy` | enum | `on-request` | `untrusted`, `on-request`, or `never` (Agent mode; Ask mode always uses `never`). |
| `extraArgs` | string | — | Additional shell-quoted arguments appended after `codex app-server --stdio`. |

## Verification status

- **Verified against a live CLI binary on this machine** plus full mock `app-server` subprocess tests.
- Live binary: `/usr/local/bin/codex` (`codex-cli 0.145.0`).
  - Verified `codex --version`, `codex --help`, `codex app-server --help` (`--stdio` / `--listen stdio://`).
  - Verified exact v2 request/notification schemas via `codex app-server generate-ts`.
  - Verified live `codex app-server --stdio` handshake (`initialize` → `initialized` → `model/list` → `thread/list`).
