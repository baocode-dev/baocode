# @baocode/kernel-crush

BaoCode kernel plugin for [Crush](https://github.com/charmbracelet/crush) (by Charmbracelet) using its native headless `crush run` command.

## Installation

Install via npm:

```bash
npm install -g @charmland/crush
```

Or via Homebrew (macOS / Linux):

```bash
brew install charmbracelet/tap/crush
```

Or Windows (`winget install charmbracelet.crush`). Run `crush login` (or `crush`) to configure your providers.

## Protocol & Flags

Crush does **not** currently ship an `acp` subcommand or a `--output-format json` flag on `crush run`. This plugin drives Crush's native non-interactive CLI:

- **Run turn:** `crush run --quiet --cwd <cwd> [--model <m>] [--small-model <sm>] [--reasoning-effort <level>] [--normal | --yolo | --sysadmin] [--session <id> | --continue] -- <prompt>` (prompts over 8 KiB are piped via stdin)
- **Session continuity:** after the first completed turn, queries `crush session last --json --cwd <cwd>` to capture the session UUID and passes `--session <id>` on subsequent turns (falling back to `--continue` if unavailable)
- **Session catalog & rename:** `crush session list --json --cwd <cwd>`, `crush session delete <id> --json --cwd <cwd>`, `crush session rename <id> <title> --json --cwd <cwd>`
- **Version check:** `crush --version`
- **Brief (`ctx.brief`):** Crush's `--prompt` flag replaces a built-in prompt template rather than appending, so `formatForeignBriefReminder(ctx.brief)` is prepended once on the first turn of a new session (before `turn.notes`), respecting `ownPrompt`, and omitted on subsequent turns or resumed sessions. Prompts over 8 KiB automatically switch from `-- <prompt>` to stdin.
- **MCP servers (`ctx.mcpServers` / `ctx.sdkServers`):** Crush has no `--config` or `--mcp-config` flag; it reads `crush.json` (and sibling `crushrc`) from `CRUSH_GLOBAL_CONFIG` (a directory, defaulting to `$XDG_CONFIG_HOME/crush` or `~/.config/crush`). When session MCP servers are present, the plugin builds a `0o700` temp overlay directory under `os.tmpdir()`, symlinking existing global config entries (such as `crushrc`, `CRUSH.md`, and `plugins/`), merging any existing `crush.json` with `mcp.<name>` (`{ type: "http", url, headers, sessionless: true }`, shell-escaping `\`, `$`, `` ` ``) in a `0o600` `crush.json`, and setting `CRUSH_GLOBAL_CONFIG` (plus `CRUSH_CLIENT_SERVER=false` unless `--host`/`-H` is passed) while leaving `CRUSH_GLOBAL_DATA` credentials untouched. Cleaned up on `dispose()` or error.
- **Usage:** `crush run` emits plain text with no per-turn token/cost stream (and `session.PromptTokens`/`CompletionTokens` in `session show --json` track context-window size rather than billed per-turn deltas), so Crush does not currently report `TurnUsage`.

Because `crush run` emits plain streamed text on stdout without structured tool-call events, tool calls executed internally by Crush are not rendered as separate cards.

## Icon

`icon.svg` is an original geometric heart-and-sparkle mark in the Crush pink-to-violet palette created for BaoCode (GPL-3.0-only; avoids bundling assets from the upstream FSL-1.1-MIT repository).

## Verification Status

Verified against `charmbracelet/crush` `main` source (`internal/cmd/root.go`, `internal/cmd/run.go`, `internal/cmd/session.go`) and the npm registry (`@charmland/crush@1.0.0`, exposing `bin.crush`). `crush` was not installed on the verification machine, so runtime behavior is covered by mock subprocess tests.
