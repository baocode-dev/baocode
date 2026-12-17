# @baocode/kernel-droid

BaoCode kernel plugin for [Factory Droid](https://docs.factory.ai/cli/getting-started/overview) using its native non-interactive `droid exec --output-format stream-json` protocol.

## Installation

macOS / Linux:

```bash
curl -fsSL https://app.factory.ai/cli | sh
```

Windows (PowerShell):

```powershell
irm https://app.factory.ai/cli/windows | iex
```

Run `droid` once in a terminal to sign in via browser, or set `FACTORY_API_KEY` in plugin settings.

## Protocol & Flags

Factory Droid CLI does **not** ship an `acp` subcommand. This plugin drives `droid exec` with newline-delimited JSON output:

- **Command:** `droid exec --output-format stream-json --cwd <cwd>` (prompt passed via stdin)
- **Session continuation:** `-s <sessionId>` (captured from `session_id` in stream events)
- **Model selection:** `--model <id>` (supports `custom:<name>`)
- **Autonomy:** read-only by default (no flag), `--auto low|medium|high`, or `--skip-permissions-unsafe` (never combined with `--auto`)
- **Reasoning effort:** `--reasoning-effort <off|low|medium|high|xhigh|max>`
- **Optional:** `--use-spec`, plus `extraArgs`
- **Environment:** `FACTORY_API_KEY` (secret)
- **Version check:** `droid --version`
- **Brief (`ctx.brief`):** Prepends `formatForeignBriefReminder(ctx.brief)` once on stdin for the first turn of a new session (before `turn.notes`), respecting `ownPrompt`, and omits it on subsequent turns or resumed sessions (compatible with both `0.164.0` and `1.x`; newer CLIs also expose `--append-system-prompt-file`).
- **MCP servers (`ctx.mcpServers` / `ctx.sdkServers`):** In one-shot `droid exec --output-format stream-json` mode, Droid has no `--mcp-config` flag, no `mcpServers` key in `--settings`, and no `FACTORY_HOME` env var; it loads user MCP servers strictly from `$HOME/.factory/mcp.json`. When session MCP servers are present, the plugin stays on `stream-json` and launches Droid with a `0o700` temporary `HOME` (and `USERPROFILE` on Windows) overlay under `os.tmpdir()` (preserving `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, and `XDG_DATA_HOME` pointing to the original home when unset), symlinking existing home entries (excluding `.factory`) and `.factory/*` entries (excluding `mcp.json`), and writing a merged `0o600` `.factory/mcp.json` (`type: "http"`, `url`, `headers`, `disabled: false`, `oauth: false`). Cleaned up on `dispose()` or spawn error. Migrating to `droid exec --input-format stream-jsonrpc --output-format stream-jsonrpc` (which accepts native `mcpServers` in `droid.initialize_session` / `droid.load_session`) is a clean future upgrade once tested against a live `droid >= 1.0.0` binary.
- **Usage:** Maps `inputTokens`, `outputTokens`, `cacheReadTokens`, `cacheCreationTokens`, `reasoningTokens`, `model`, and per-turn `costUsd` on `turnEnded`, plus cumulative session `costUsd` via `stats`.

## Icon

`icon.svg` and `icon-dark.svg` are adapted from the official Factory AI favicon (`https://factory.ai/favicon.svg`; outer background removed, `viewBox` tightened, with `#111111` / `#fafafa` fills). The Factory mark is a trademark of Factory AI and is used solely to identify this integration.

## Verification Status

**Verified live** against `/Users/leokun/.local/bin/droid` (`0.164.0`): checked `--version`, `--help`, `exec --help` (including available model IDs, autonomy tiers, and session flags), and `daemon --help`. End-to-end `stream-json` turn handling is covered by mock subprocess tests.
