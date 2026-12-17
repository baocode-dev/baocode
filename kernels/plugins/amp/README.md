# @baocode/kernel-amp

BaoCode kernel plugin for [Amp](https://ampcode.com/) using its native non-interactive execute stream-JSON protocol.

## Installation

Install the Amp CLI via npm:

```bash
npm install -g @ampcode/cli
```

Or via the standalone installer:

```bash
curl -fsSL https://ampcode.com/install.sh | bash
```

> Note: The older `@sourcegraph/amp` npm package now wraps `@ampcode/cli`.

Authenticate with `amp login`, or set `AMP_API_KEY` in plugin settings.

## Protocol & Flags

Amp CLI does **not** ship a native ACP subcommand. This plugin drives Amp's verified Claude Code-compatible NDJSON execute interface:

- **First turn:** `amp --execute --stream-json --no-ide --no-jetbrains --no-notifications` (prompt passed via stdin)
- **Follow-up turns:** `amp threads continue <threadId> --execute --stream-json --no-ide --no-jetbrains --no-notifications`
- **Mode:** `--mode <smart|rush|free>`
- **Permissions:** `--dangerously-allow-all` when `Allow all` is selected
- **Optional flags:** `--visibility <private|workspace|group|public>`, `--settings-file <path>`, plus `extraArgs`
- **Environment:** `AMP_API_KEY` (secret), `AMP_URL`
- **Version check:** `amp --version`
- **Brief (`ctx.brief`):** Amp CLI has no `--system-prompt` / `--append-system-prompt` flag, so `formatForeignBriefReminder(ctx.brief)` is prepended once on stdin for the first turn of a new session (before `turn.notes`), respecting `ownPrompt`, and omitted on subsequent turns or resumed threads.
- **MCP servers (`ctx.mcpServers` / `ctx.sdkServers`):** Because `--mcp-config` takes inline JSON on argv (which would expose bearer tokens in process listings), when session MCP servers are present the plugin writes a merged `0o600` temporary `settings.json` (in a `0o700` directory under `os.tmpdir()`) combining any configured `settingsFile` (or `~/.config/amp/settings.json{,c}`) with `amp.mcpServers` entries (`url` + optional `headers`, matching `https://ampcode.com/cli-settings.schema.json` with no `type` property), passed via `--settings-file` and removed on `dispose()` or error.
- **Usage:** Maps `input_tokens`, `output_tokens`, `cache_read_input_tokens`, `cache_creation_input_tokens`, `reasoning_tokens` (or `output_tokens_details.{reasoning,thinking}_tokens`), `model`, and per-turn `costUsd` on `turnEnded`, plus cumulative session `costUsd` via `stats`.

## Icon

`icon.svg` is from `amp-color.svg` in [`@lobehub/icons-static-svg`](https://github.com/lobehub/lobe-icons) (MIT license; Amp trademark belongs to Sourcegraph).

## Verification Status

**Verified live** against `/usr/local/bin/amp` (`0.0.1764081384-g1961a8`): checked `--version`, `--help`, `threads continue --help`, and `threads new --help`. Also checked `@ampcode/cli@0.0.1797422445-g4c8a6f` on npm. End-to-end stream-JSON turn handling is covered by mock subprocess tests.
