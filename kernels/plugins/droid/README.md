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

## Icon

`icon.svg` and `icon-dark.svg` are adapted from the official Factory AI favicon (`https://factory.ai/favicon.svg`; outer background removed, `viewBox` tightened, with `#111111` / `#fafafa` fills). The Factory mark is a trademark of Factory AI and is used solely to identify this integration.

## Verification Status

**Verified live** against `/Users/leokun/.local/bin/droid` (`0.164.0`): checked `--version`, `--help`, `exec --help` (including available model IDs, autonomy tiers, and session flags), and `daemon --help`. End-to-end `stream-json` turn handling is covered by mock subprocess tests.
