# BaoCode Kernel Plugins

This workspace contains the Bun plugin host runtime, shared SDK packages, and official agent kernel plugins for BaoCode.

Each kernel plugin is a standalone standard npm package. Bun executes TypeScript (`.ts`, `.mts`) and JavaScript (`.js`, `.mjs`, `.cjs`, ESM or CJS) directly with no build step required.

## Workspace Layout

| Path | Package | Role |
| --- | --- | --- |
| `sdk/` | `@baocode/kernel-sdk` | Types, `defineKernel`, `createSessionEmitter`, `ForeignBrief` formatters, MCP loopback bridge helpers, and CLI/diff utilities. |
| `acp/` | `@baocode/kernel-acp` | Stdio JSON-RPC 2.0 `AcpClient` and `createAcpKernel` bridge. |
| `host/` | `@baocode/kernel-host` | Bun stdio JSON-RPC 2.0 runner (`src/runner.ts`) launched by BaoCode. |
| `plugins/<id>/` | `@baocode/kernel-<id>` | Official agent kernel plugins. |
| `catalog.json` | — | Index of official plugins displayed in **Customize → Plugins**. |

`sdk`, `acp`, and `host` have zero external npm runtime dependencies so they bundle offline via `bun build --target=bun`.

## Package Manifest (`package.json`)

BaoCode reads `package.json` statically on startup without spawning Bun. Declare plugin metadata under `baocode` and list `@baocode/kernel-sdk` (and `@baocode/kernel-acp` if used) in `peerDependencies` — never put `workspace:*` in `dependencies`.

```json
{
  "name": "@baocode/kernel-example",
  "version": "0.1.0",
  "type": "module",
  "license": "GPL-3.0-only",
  "main": "./src/index.ts",
  "exports": { ".": "./src/index.ts" },
  "files": ["src", "icon.svg", "README.md"],
  "baocode": {
    "type": "kernel",
    "apiVersion": 2,
    "id": "example",
    "label": "Example Agent",
    "description": {
      "en": "Short summary shown in Customize → Plugins",
      "zh": "在「自定义 → 插件」中显示的简短说明",
      "vi": "Mô tả ngắn hiển thị trong Tùy chỉnh → Plugin"
    },
    "icon": { "svg": "./icon.svg" },
    "entry": "./src/index.ts",
    "protocolMode": "events",
    "supportsRemote": true,
    "skills": "./skills",
    "legacyKernelIds": [],
    "capabilities": ["model", "mode", "commands", "context", "images", "mcpServers", "skills"],
    "platforms": ["macos", "windows", "linux"],
    "cli": {
      "binary": "example-cli",
      "installCommand": "bun add -g example-cli",
      "homepage": "https://example.com",
      "loginHint": {
        "en": "Run `example-cli login` in a terminal",
        "zh": "在终端运行 `example-cli login`",
        "vi": "Chạy `example-cli login` trong terminal"
      }
    },
    "configSchema": {
      "binaryPath": {
        "type": "string",
        "title": { "en": "CLI path", "zh": "CLI 路径", "vi": "Đường dẫn CLI" },
        "pathKind": "file"
      },
      "extraArgs": {
        "type": "string",
        "title": { "en": "Extra arguments", "zh": "附加参数", "vi": "Tham số bổ sung" }
      },
      "apiKey": {
        "type": "string",
        "title": { "en": "API key", "zh": "API 密钥", "vi": "Khóa API" },
        "secret": true
      }
    }
  },
  "peerDependencies": {
    "@baocode/kernel-sdk": "^0.1.0"
  }
}
```

- **ID rules**: lowercase alphanumeric with hyphens (`^[a-z0-9][a-z0-9-]{0,62}$`), excluding `claude-code`.
- **Entry resolution**: `baocode.entry` → `exports["."]` (`bun` / `import` / `default`) → `main` → `./index.ts` → `./index.js`.
- **Icons**: `{ "brand": "<name>" }`, `{ "svg": "./icon.svg" }`, or `{ "image": "./icon.png" }` (must stay inside the package directory and be ≤ 256 KB).
- **Secrets**: Fields marked `"secret": true` are stored in the OS secret store and delivered via the `initialize` / `plugin/configUpdated` RPCs, never written to plain settings files or CLI args. In v2, plugins can also store per-plugin key-value secrets via `ctx.host.getSecret` / `setSecret` / `deleteSecret`.
- **Localization (`LocalizedText` & `locales/*.json`)**: User-facing manifest fields (`label`, `description`, `cli.loginHint`, `configSchema[*].{title,description,group,placeholder,enumLabels}`) and dynamic status/action/quota labels accept `LocalizedText = string | Record<string, string>` (e.g. `{ "en": "...", "zh": "...", "vi": "..." }`). Use `resolveLocalized(text, locale)` from `@baocode/kernel-sdk` — lookup normalizes `_` to `-`, tries exact tag (`zh-Hans`, `zh-CN`), progressively shorter language prefix (`zh`), `en`, then the first non-empty value. Plugins may also place `locales/<lang>.json` files (≤ 256 KB, no symlinks) in the package root and reference keys as `"%myKey%"` in `package.json`. Keep top-level npm `"description"` as a plain string.
- **Bundled `skills` directory**: Set `"skills": "./skills"` (must stay inside the package directory) containing `<skill-name>/SKILL.md` entries. BaoCode automatically discovers skills from enabled plugins and hides them when the plugin is disabled or uninstalled.
- **Protocol mode (`events` vs `claude-stream`)**: Defaults to `"events"` (structured `KernelEvent` via `ctx.emit`). Plugins declaring `"protocolMode": "claude-stream"` (and capability `"claudeStream"`) emit raw Claude Code `stream-json` frames via `ctx.emitStream(message)` / `emit.stream(message)` and accept inbound `user` / `control_response` / `control_request` messages via `session.rawMessage` and `session.rawControl`.
- **Remote support & legacy IDs**: Set `"supportsRemote": true` when the plugin can execute on SSH/WSL hosts via `baocode-server` (inspect `ctx.hostInfo.isRemote`). Set `"legacyKernelIds"` (e.g. `["antigravity-acp"]`) to preserve session compatibility after renaming a built-in kernel.

## Minimal Plugin Example (TS / JS)

At runtime, the host runner injects its bundled `@baocode/kernel-sdk` and `@baocode/kernel-acp` via `Bun.plugin`.

```ts
import { defineKernel } from "@baocode/kernel-sdk";

export default defineKernel({
  capabilities: ["model"],
  async createSession(ctx) {
    ctx.emit.health({ status: "ready" });
    return {
      async send(turn, emit) {
        emit.turnStarted(turn.id);
        emit.userMessage(turn.id, turn);

        const msgId = `${turn.id}:reply`;
        emit.assistantStart(msgId);
        emit.textDelta(msgId, 0, `Echo: ${turn.text}`);
        emit.assistantDone(msgId);

        emit.turnEnded(turn.id, { finishedAt: Date.now() });
      },
      async cancel() {},
      async dispose() {},
    };
  },
});
```

Plain JavaScript (ESM or CommonJS `module.exports = { createSession(ctx) { ... } }`) works without importing `@baocode/kernel-sdk`.

## Wrapping an ACP Agent

For any CLI implementing the [Agent Client Protocol (ACP)](https://agentclientprotocol.com/) over stdio, use `createAcpKernel`:

```ts
import { createAcpKernel } from "@baocode/kernel-acp";

export default createAcpKernel({
  id: "my-acp-agent",
  binary: "my-agent",
  args: ["acp"],
  alternateBinaries: ["my-agent-cli"],
  installCommand: "bun add -g my-agent",
  loginHint: "Run `my-agent login` in a terminal",
  homepage: "https://example.com/my-agent",
  capabilities: ["model", "mode", "commands", "context", "images", "watchEdits", "catalog"],
});
```

`createAcpKernel` handles:
- Lifecycle (`initialize`, optional `authenticate`, `session/new`, `session/load`, `session/list`, `session/prompt`, `session/cancel`, `session/set_mode`, `session/set_model`, `session/set_config_option`).
- `session/update` translation (`agent_message_chunk`, `agent_thought_chunk`, `user_message_chunk`, `tool_call`, `tool_call_update`, `plan`, `available_commands_update`, `current_mode_update`, `config_option_update`, `session_info_update`, `usage_update`).
- Server-initiated requests (`session/request_permission`, `fs/read_text_file` confined to the workspace root plus canonicalized read-only paths from `ctx.brief` and `ctx.handoffDir`, workspace-confined `fs/write_text_file` with `beforeEdit`/`afterEdit` hooks, and workspace-confined `terminal/*` backed by `Bun.spawn`).
- `checkHealth` executable lookup, `--version` probing, and optional `checkAuth`.
- **Wire Protocol v2 pass-through**: resolves `ctx.mcpServers` plus loopback HTTP bridges for any `ctx.sdkServers` not already served by the host via `resolveSessionMcpServers` from `@baocode/kernel-sdk` (encoded via `formatAcpMcpServers` as `{ type, name, url, headers: [{ name, value }] }`), forwards them in `session/new` and `session/load`, retries once with `[]` and remembers per `AcpClient` when an agent rejects MCP servers (`skipMcpServers: true` opts out), reports server status via `mcpServers` state patches / `session/mcp` `refresh`, and closes local endpoints on `release` / `dispose` / exit. On the first prompt of a new ACP session, injects a concise `<system-reminder>` built with `formatForeignBriefReminder(ctx.brief)` (from `@baocode/kernel-sdk`, also re-exported by `@baocode/kernel-acp`) containing user instructions, `CLAUDE.md`/rule files, auto-memory guidance, and skill summaries/paths — respecting `ownPrompt`, deduplicated per ACP session, and skipped when resuming via `session/load` (`skipBriefInjection: true` opts out).

## Wire Protocol v2 Summary

Wire Protocol v2 (`PROTOCOL_VERSION = 2`) is 100% backward compatible with v1 plugins (`apiVersion: 1`). The runner (`kernels/host/src/runner.ts`) accepts `protocolVersion: 1 | 2` in `initialize` and responds with `protocolVersion: 2`. It is launched as:

```sh
bun run runner.js --plugin <pluginDir> --entry <entryPath> [--sdk <sdkPath>] [--acp <acpPath>]
```

It communicates over **newline-delimited JSON-RPC 2.0** on `stdin`/`stdout`. Before importing the plugin, all `console.{log,info,debug,warn}` and `process.stdout.write` calls are redirected to `stderr`.

### Capabilities

v1 (25): `model`, `mode`, `permission`, `effort`, `contextSize`, `fast`, `commands`, `suggestFiles`, `context`, `usage`, `usageLimit`, `backgroundTasks`, `queue`, `revertChanges`, `watchEdits`, `rewind`, `fork`, `rename`, `images`, `loadHistory`, `mcp`, `confirmModelSwitch`, `modelFallback`, `startPlans`, `catalog`.

v2 additions (11): `swarm`, `subagents`, `quota`, `auxiliary`, `remote`, `auth`, `actions`, `statusPanel`, `skills`, `mcpServers`, `claudeStream`.

### Host → Runner Requests

| Method | Params | Result |
| --- | --- | --- |
| `initialize` | `{ protocolVersion, appVersion, platform, arch, dataDir, pluginDataDir, locale, config, secrets, proxyEnv, hostInfo? }` | `{ protocolVersion: 2, capabilities, descriptorOverrides?, hasCatalog }` |
| `shutdown` | `{}` | `{ ok: true }` |
| `plugin/checkHealth` | `{}` | `HealthCheckResult` |
| `plugin/configUpdated` | `{ config?, secrets?, proxyEnv? }` | `{ ok: true }` |
| `plugin/status` *(v2)* | `{ refresh? }` | `PluginStatusPanel` (`-32601` if unimplemented) |
| `plugin/action` *(v2)* | `{ actionId, params? }` | `PluginActionResult` (`-32601` if unimplemented; `$/cancel` aborts `signal`) |
| `plugin/models` *(v2)* | `{ refresh? }` | `ModelListResult` (`-32601` if unimplemented) |
| `plugin/quota` *(v2)* | `{ refresh? }` | `PluginQuotaSnapshot` (`-32601` if unimplemented) |
| `plugin/auxiliaryPrompt` *(v2)* | `{ prompt, systemPrompt?, model?, effort?, maxTokens?, cwd? }` | `{ text, usage? }` (`-32601` if unimplemented; `$/cancel` aborts `signal`) |
| `plugin/forgetSession` *(v2)* | `{ sessionId, remoteSessionId? }` | `{ ok: true }` |
| `plugin/syncCredentials` *(v2)* | `{}` | `CredentialSyncResult` (`{ changed: false }` if unimplemented) |
| `plugin/warm` *(v2)* | `{}` | `{ ok: true }` |
| `plugin/restoreSwarm` *(v2)* | `{ sessionId, remoteSessionId? }` | `{ snapshot: Record \| null }` |
| `plugin/readSwarmTranscript` *(v2)* | `{ conversationId }` | `{ steps: Record[] }` |
| `plugin/exportLocalCredentials` *(v2)* | `{}` | `{ credentials: Record \| null }` |
| `catalog/projects` | `{}` | `{ projects: ProjectRecord[] }` |
| `catalog/sessionsIn` | `{ cwd }` | `{ sessions: SessionRecord[] }` |
| `catalog/delete` | `{ id, cwd? }` | `{ ok: true }` |
| `catalog/moveSessions` | `{ from, to }` | `{ moved: number }` |
| `session/create` | `{ instanceId, cwd?, resume?, settings?, workspace?, mcpServers?, sdkServers?, brief?, switches?, persist?, approvesAll?, autocompact?, permissionMode?, effort?, fast?, thinking?, model?, sessionId?, handoffDir? }` | `{ ok: true }` |
| `session/prepare` | `{ instanceId }` | `{ ok: true }` |
| `session/release` | `{ instanceId }` | `{ ok: true }` |
| `session/dispose` | `{ instanceId }` | `{ ok: true }` |
| `session/restart` | `{ instanceId }` | `{ ok: true }` |
| `session/send` | `{ instanceId, turn }` | `{ ok: true }` |
| `session/cancel` | `{ instanceId }` | `{ ok: true }` |
| `session/answer` | `{ instanceId, requestId, answer }` | `{ ok: true }` |
| `session/select` | `{ instanceId, kind, id, model? }` | `{ ok: true }` |
| `session/suggestFiles` | `{ instanceId, query }` | `{ files: string[] }` |
| `session/loadEarlier` | `{ instanceId }` | `{ ok: true }` |
| `session/rename` | `{ instanceId, title }` | `{ ok: true }` |
| `session/rewind` | `{ instanceId, itemId, index, turns, lastSeen? }` | `{ rewound: boolean }` |
| `session/fork` | `{ instanceId, before?, title }` | `{ session: SessionRecord \| null }` |
| `session/revertChanges` | `{ instanceId, sinceTurn }` | `{ ok: true }` |
| `session/stopTask` | `{ instanceId, taskId }` | `{ ok: true }` |
| `session/moveToBackground` | `{ instanceId, toolUseId }` | `{ ok: true }` |
| `session/cancelQueued` | `{ instanceId, turnId }` | `{ cancelled: boolean }` |
| `session/sendQueuedNow` | `{ instanceId, turnId }` | `{ ok: true }` |
| `session/moveQueued` | `{ instanceId, turnId, index }` | `{ ok: true }` |
| `session/startBuilding` | `{ instanceId }` | `{ ok: true }` |
| `session/refreshUsage` | `{ instanceId, force? }` | `{ ok: true }` |
| `session/mcp` | `{ instanceId, action, name?, enabled? }` | `{ ok: true, servers?, url?, result? }` |
| `session/contextUsage` *(v2)* | `{ instanceId }` | `{ usage: Record \| null }` |
| `session/rawControl` *(v2)* | `{ instanceId, subtype, request?, requestId? }` | `{ response: Record \| null }` (`-32601` if unimplemented) |
| `session/rawMessage` *(v2)* | `{ instanceId, message }` | `{ ok: true }` (`-32601` if unimplemented) |
| `session/setConfig` *(v2)* | `{ instanceId, key, value }` | `{ ok: true }` |

Host → Runner cancellation notification: `$/cancel` with `{ id }` (aborts the in-flight request's `AbortSignal` — used by `runAction` and `auxiliaryPrompt` — and replies with error code `-32800`).

### Runner → Host Requests & Notifications

- Requests (string IDs `h-1`, `h-2`, …):
  - `host/beforeEdit`: `{ instanceId, path }` → `{}`
  - `host/afterEdit`: `{ instanceId, path }` → `{}`
  - `host/openUrl`: `{ url }` → `{ opened: boolean } | boolean`
  - `host/promptInput` *(v2)*: `PromptInputOptions` → `{ value: string | null }`
  - `host/promptForm` *(v2)*: `PromptFormOptions` (`title`, `message?`, `fields` of `string` / `number` / `boolean` / `enum`, `confirmLabel?`, `cancelLabel?`) → `{ values: Record<string, string | number | boolean> | null }` (accessible via `ctx.promptForm(opts)`; supports `secret`, `multiline`, `required`, numeric `min`/`max`/`integer`, and inline validation)
  - `host/downloadAsset` *(v2)*: `DownloadAssetOptions` → `{ path: string, size?: number }` (used by remote plugins to have the desktop download, verify SHA-256/SHA-512, and upload assets)
  - `host/forwardLoopback` *(v2)*: `{ remotePort }` → `{ localPort: number, id: string }` (OAuth callback forwarding on remote hosts)
  - `host/closeLoopback` *(v2)*: `{ id }` → `{}`
  - `host/readLocalCredentials` *(v2)*: `{}` → `{ credentials: Record | null }`
  - `host/mcpCall` *(v2)*: `{ server, message, instanceId? }` → `{ response: Record | null }`
  - `host/readStoreChain` *(v2)*: `{ instanceId }` → `{ chain: Record[], file?, sessionId?, leaf? }`
  - `host/getSecret` *(v2)*: `{ key }` → `{ value: string | null }`
  - `host/setSecret` *(v2)*: `{ key, value }` → `{}`
  - `host/deleteSecret` *(v2)*: `{ key }` → `{}`
- Notifications:
  - `session/event`: `{ instanceId, event }` — `event.type` is one of `turnStarted`, `turnEnded`, `activity`, `itemUpserted`, `itemCompleted`, `itemRemoved`, `textDelta`, `historyPrepended`, `queueReordered`, `interactionRequested`, `interactionResolved`, `fileEdited`, `planWritten`, `sessionRenamed`, `changesReverted`, `rewound`, `output`, `usage`, `tasks`, `stats`, plus v2 `swarmReported`, `accountSwitched`, `compactionRecorded`.
  - `session/state`: `{ instanceId, state }` — partial `KernelStatePatch`.
  - `session/stream` *(v2)*: `{ instanceId, message }` — raw `stream-json` frame from `ctx.emitStream` / `emit.stream`.
  - `host/log`: `{ level, message, data? }`.
  - `host/actionProgress` *(v2)*: `{ actionId, progress: number | null, message? }`.
  - `host/storeNote` *(v2)*: `{ instanceId, op: "note" | "append", entry }` — appends or records a note on the host `SessionStore` via `ctx.host.storeNote(instanceId, entry, op?)`.
  - `plugin/quotaUpdated` *(v2)*: `{ quota: PluginQuotaSnapshot | null }`.
  - `plugin/statusUpdated` *(v2)*: `{ status: PluginStatusPanel }`.
  - `plugin/modelsUpdated` *(v2)*: `{ result: ModelListResult }`.

### Dynamic `statusPanel`, `actions`, and `quota`

- **`statusPanel`**: Return `PluginStatusPanel` from `getStatus(ctx, { refresh? })` (and push updates with `ctx.reportStatusUpdated`). Includes optional `setupStage` (`idle`, `checking`, `needsInstall`, `installing`, `needsSignIn`, `signingIn`, `ready`, `error`), `setupMessage`, `account`, `version`, `latestVersion`, and structured `cards` (`rows`, `badge`, `quotaGroups`, `progress`, `actions`, `banner`).
- **`actions`**: Declare static actions in `baocode.actions` or inline inside `PluginStatusCard` / `PluginStatusRow` / `PluginStatusBanner`. Clicking an action invokes `runAction(ctx, actionId, params, signal)`; report progress via `ctx.reportActionProgress(actionId, progress, message)` and return `PluginActionResult` (`ok`, `message?`, `openUrl?`, `refreshStatus?`, `refreshModels?`, `refreshQuota?`, `data?`).
- **`quota`**: Return `PluginQuotaSnapshot` (`account?`, `updatedAt?`, `groups` of `PluginQuotaBucket` with `remainingFraction` in `[0, 1]` and optional `resetTime`) from `getQuota(ctx, { refresh? })` or push updates with `ctx.reportQuotaUpdated`.
- **`mcpServers` & `brief`**: In `session/create`, the host passes loopback HTTP MCP endpoints in `ctx.mcpServers` (plus raw names in `ctx.sdkServers`) and a `ForeignBrief` (`systemPrompt`, `instructions`, `ownPrompt`, `appendedSystemPrompt`, `text`, `autoMemoryDir`, `files`, `skills`, `skillsDirectory`, `directories`, `readable`, `folderInstructions`) in `ctx.brief`.

All timestamps are Unix epoch milliseconds. `ChatItem` uses discriminator `t` (`user`, `text`, `thinking`, `tool`, `agent`, `notice`, `plan`, `terminal`, `diff`, `live`). `InteractionRequest` and `InteractionAnswer` use discriminator `type` (`approval`, `question`).

## Local Testing & Bundling

Run all tests in the workspace:

```sh
cd kernels
bun test
```

Verify standalone bundles:

```sh
bun build --target=bun --external @baocode/kernel-sdk --external @baocode/kernel-acp kernels/host/src/runner.ts --outfile /tmp/runner.js
bun build --target=bun kernels/sdk/src/index.ts --outfile /tmp/sdk.js
bun build --target=bun --external @baocode/kernel-sdk kernels/acp/src/index.ts --outfile /tmp/acp.js
```

To rebuild the app's embedded host bundle from the repository root:

```sh
dart run tool/bundle_kernel_host.dart
```

## Installing a Plugin

In BaoCode, open **Customize → Plugins → Install**:

- **GitHub repository**: `https://github.com/<owner>/<repo>`
- **GitHub branch/tag & monorepo subdirectory**: `https://github.com/<owner>/<repo>/tree/<ref>/<subdir>` or `github:<owner>/<repo>/<subdir>#<ref>`
- **npm package**: `npm:@scope/kernel-pkg` or `@scope/kernel-pkg@0.1.0`
- **Local directory** (with optional link mode for development): `/path/to/my-plugin` — edit `.ts` files and click **Reload** to apply changes.
