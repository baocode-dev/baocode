# @baocode/kernel-codex

BaoCode kernel plugin for the [OpenAI Codex CLI](https://github.com/openai/codex) (`codex-cli 0.180.0+`).
Uses the native newline-delimited JSON-RPC connection to `codex app-server --stdio`
and the BaoCode v2 events API (`protocolMode: "events"`).

## Configuration

| Setting | Default | Behavior |
| --- | --- | --- |
| `authMode` | `"oauth"` | Switch between ChatGPT / Codex OAuth accounts (`"oauth"`) and an isolated OpenAI API Key / custom HTTPS gateway (`"apiKey"`). In `"apiKey"` mode all OAuth entrypoints are bypassed, `<pluginDataDir>/apikey-home` is used with `-c cli_auth_credentials_store="ephemeral"` and dedicated provider `baocode_custom`, and existing `accounts/*/codex-home` slots are never read or modified. |
| `apiKey` | empty (secret) | API key used when `authMode` is `"apiKey"`. Stored in the OS keychain and injected exclusively via child process env `BAOCODE_CODEX_API_KEY` (never written to disk, CLI arguments, or logs). |
| `apiBaseUrl` | empty | Optional custom HTTPS Responses API gateway URL for `"apiKey"` mode (`http://` is permitted only for loopback hosts `127.0.0.1`, `localhost`, `[::1]`; embedded URL credentials are rejected). When blank, explicitly targets `https://api.openai.com/v1`. Model caches are isolated per auth/gateway fingerprint (`last-models-apikey-<fp>.json`). |
| `binaryPath` | empty | Explicit path to the Codex CLI executable. Always takes precedence; a broken explicit path is reported directly without silent fallback. |
| `preferSystemCli` | `false` | When `true`, prefers an existing `codex` on `PATH` before the plugin-managed installation. When `false`, tries the plugin-managed installation first (automatically skipping broken/incomplete managed copies), then `PATH`, then WindowsApps / macOS desktop app paths. |
| `contextWindow` | empty | Optional default `model_context_window` token limit (for example `872000`) used when the picker context is set to Default. |
| `extraArgs` | empty | Additional quoted arguments appended after `codex app-server --stdio` (for example `-c model_reasoning_summary=auto`). Conflicting provider overrides (`model_provider`, `model_providers.baocode_custom.*`, `forced_login_method`, `cli_auth_credentials_store`) are rejected in `"apiKey"` mode. |

Sandbox and approval policies follow BaoCode's chat mode and permission selector
(`Full access` unlocks `danger-full-access`; `Ask` and `Plan` stay `read-only` with `approvalsReviewer: "user"`).

## Protocol & Capabilities (`codex-cli 0.180.0`)

- **Handshake & Transport**: Negotiates `capabilities: { experimentalApi: true, requiredHumanApproval: true, requestAttestation: false }` and captures `InitializeResponse` (including `codexHome`). Serializes all `stdin` JSON-RPC frames via a FIFO write queue, on Windows ends only the process it started itself (what that process started ends with the app's Job Object), and coordinates active processes through a maintenance lock to avoid Windows `EPERM` during CLI replacement or account removal.
- **Models & Caching**: Discovers models, per-model reasoning efforts, `fast` / `ultrafast` service tiers, `defaultServiceTier`, `inputModalities`, and `upgradeInfo` with a 12s timeout, single-flight deduplication, instant `refresh: false` disk-cache return, failure fallback to cached catalogs, and per-gateway fingerprint buckets in `"apiKey"` mode.
- **Interactive Approvals & Questions**: Supports both synchronous (`item/tool/requestUserInput`, `mcpServer/elicitation/request`, `humanCommand` requiring explicit one-time human decisions) and asynchronous (`agentMessage` async question queue within the active host turn) prompts, respects explicit `default_mode_request_user_input = false` / `--disable default_mode_request_user_input`, rejects secret prompts (`isSecret: true`) safely without leaking to history, and enforces strict invariants before auto-approving MCP tool calls.
- **Sessions, History & Accounts**: Supports all 19 `ThreadItem` variants, paginated `thread/revert` and legacy `thread/rollback` awareness, multi-account isolated `CODEX_HOME` pools with per-model cooldowns, remote credential sync, MCP server status/reload/auth with sanitized bidirectional key mapping, async local skill scanning, background terminals, subagents/swarm restore, and isolated `auxiliaryPrompt`.

## Development

From `kernels/`:

```sh
bun test plugins/codex
```

## License

GPL-3.0-only. The icon is derived from `codex-color.svg` in
[@lobehub/icons-static-svg](https://github.com/lobehub/lobe-icons) (MIT license).
The outer white square was removed and the viewBox tightened. Codex and OpenAI
trademarks belong to OpenAI.
