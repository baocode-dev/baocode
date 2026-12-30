import 'dart:convert';

import '../agent_kernel.dart' show KernelCapability;

/// The Claude Code skill that guides agents when authoring, validating,
/// installing, reloading, inspecting, and debugging custom BaoCode agent
/// plugins (via `mcp__baocode__plugin_*` in `PluginTools`). It lives under
/// `<config>/skills/baocode-plugins/SKILL.md`; BaoCode updates it only while
/// [marker] remains present.
abstract final class PluginSkill {
  static const name = 'baocode-plugins';

  /// Marker indicating BaoCode manages this file; delete it to keep manual
  /// edits.
  static const marker =
      '<!-- Written by BaoCode, which keeps it up to date. '
      'Delete this line to keep your own changes. -->';

  /// Whether [existing] (the file's current text, or null if absent) should be
  /// replaced with [text].
  static bool stale(String? existing, String text) =>
      existing == null || (existing.contains(marker) && existing != text);

  static String text() {
    const description =
        'Build, scaffold, edit, validate, install, link, reload, inspect, '
        'and debug custom BaoCode agent plugins or CLI integrations directly '
        'inside chat using mcp__baocode__plugin_* tools. Use whenever the user '
        'asks to create, connect, wrap (ACP or custom), configure, fix, or '
        'troubleshoot a BaoCode plugin / external coding agent, including '
        'prompts like 开发/创建/编辑/调试/验证/安装/重载/接入自定义 BaoCode 插件 '
        '或把某个 CLI Agent 接入 BaoCode.';
    return '''
---
name: $name
description: ${jsonEncode(description)}
---
$marker

# Building BaoCode Plugins

Use this guide to create, edit, validate, link, reload, and troubleshoot custom BaoCode agent plugins directly in chat with the `mcp__baocode__plugin_*` tools.

## Host Source Reference & Capability Bar

- **Authoritative source**: https://github.com/baocode-dev/baocode — inspect `kernels/sdk`, `kernels/acp`, `kernels/plugins/antigravity`, `kernels/plugins/codex`, and `lib/kernel/plugins` on demand (raw URLs or GitHub API) whenever you need exact wire-protocol shapes, SDK exports, or reference patterns. Treat it as read-only reference; do **not** clone the full repository or edit BaoCode itself.
- **Target the official Antigravity plugin's capability bar** (`kernels/plugins/antigravity`): implement every capability the underlying agent/CLI supports rather than stopping at a minimal skeleton — Wire Protocol v2 (`apiVersion: 2`), streaming text & thinking, tool calls & edit watching (`watchEdits`), permission/mode approvals, model/effort/command discovery, images, MCP bridging (`mcp`), context usage breakdown & per-turn token accounting (`context`, `usage`), lossless handoff, auxiliary prompts (`auxiliary`), rich `statusPanel` & `actions`, auth/accounts/quota, and subagents/queue/remote where supported. Omit only what the backend genuinely lacks, and never declare stub capabilities.

## User-Facing Terminology (Strictly Follow)

- Always call these **plugins** (「插件」) when talking to the user. Never call them "kernels" (「内核」).
- Never mention the underlying JS/TS runtime (Bun) or internal installer flags to the user. (Agent note: BaoCode prepares its managed JS/TS runtime automatically and executes `.ts`, `.mts`, `.js`, `.mjs`, and `.cjs` — ESM or CJS — directly with no build step required.)
- Never print, echo, or log secret values (API keys, tokens, passwords).

## Standard npm Package Layout

```text
<plugin-id>/
  package.json        # npm metadata + "baocode" manifest
  src/index.ts        # plugin entry (or src/index.js for plain JS)
  icon.svg            # colorful SVG icon for light backgrounds (<= 64 KB)
  icon-dark.svg       # optional variant for dark backgrounds
  README.md           # setup notes, CLI install command, icon license
  test/index.test.ts  # optional tests
```

## `package.json` Schema

BaoCode reads `package.json` statically without launching the plugin process. Note that `baocode.type` is the literal string `"kernel"` (internal schema value only — still say "plugin" to the user).

```json
{
  "name": "baocode-plugin-example",
  "version": "0.1.0",
  "description": "Short summary of the plugin",
  "type": "module",
  "license": "MIT",
  "main": "./src/index.ts",
  "exports": { ".": "./src/index.ts" },
  "files": ["src", "icon.svg", "icon-dark.svg", "README.md"],
  "peerDependencies": {
    "@baocode/kernel-sdk": "^0.1.0",
    "@baocode/kernel-acp": "^0.1.0"
  },
  "baocode": {
    "type": "kernel",
    "apiVersion": 1,
    "id": "example-agent",
    "label": "Example Agent",
    "description": "Connect Example CLI to BaoCode",
    "entry": "./src/index.ts",
    "icon": {
      "svg": "./icon.svg",
      "svgDark": "./icon-dark.svg"
    },
    "capabilities": ["model", "mode", "commands", "context", "images"],
    "platforms": ["macos", "windows", "linux"],
    "cli": {
      "binary": "example-cli",
      "alternates": ["example"],
      "installCommand": "npm install -g example-cli",
      "homepage": "https://example.com",
      "loginHint": "Run `example-cli login` in a terminal."
    },
    "configSchema": {
      "binaryPath": {
        "type": "string",
        "title": "CLI path",
        "description": "Optional path to the executable.",
        "pathKind": "file"
      },
      "workDir": {
        "type": "string",
        "title": "Data folder",
        "pathKind": "directory"
      },
      "mode": {
        "type": "enum",
        "title": "Default mode",
        "enum": ["standard", "fast"],
        "default": "standard"
      },
      "maxRetries": {
        "type": "number",
        "title": "Max retries",
        "default": 2
      },
      "verbose": {
        "type": "boolean",
        "title": "Verbose logging",
        "default": false
      },
      "apiKey": {
        "type": "string",
        "title": "API key",
        "placeholder": "sk-...",
        "secret": true
      }
    }
  }
}
```

### Manifest Rules

- **`baocode.type`**: Must be `"kernel"`.
- **`baocode.apiVersion`**: Must be `1` or `2` (use `2` for new plugins using Wire Protocol v2 features).
- **`baocode.minAppVersion`**: Optional minimum BaoCode version (e.g. `"2.0.15"`). Omit for maximum compatibility; when set, older BaoCode builds refuse to install or update to it rather than overwriting a working copy.
- **`baocode.id`**: Must match `^[a-z0-9][a-z0-9-]{0,62}\$` and cannot be `claude-code` (reserved for the built-in agent).
- **`baocode.label`**: Required non-empty display name (`LocalizedText`: string, `%key%`, or `{ "en": "...", "zh": "...", "vi": "..." }`). `baocode.description` is an optional short `LocalizedText` summary. Keep top-level npm `description` as a plain string.
- **`baocode.entry`**: Optional relative path inside the package. Resolution order:
  `baocode.entry` → `exports["."]` (`bun` / `import` / `default`) → `main` → `./index.ts` → `./index.js`.
  Must stay inside the package directory (no absolute paths, no `..`, no escaping symlinks).
- **`baocode.icon`**: `{ "svg": "./icon.svg", "svgDark": "./icon-dark.svg" }` (also supports `{ "image": "./icon.png", "imageDark": "./icon-dark.png" }` or `{ "brand": "<name>" }`).
  - Pick a fitting colorful product SVG from https://icon-sets.iconify.design — prefer collections `thesvg-color`, `logos`, or `selfhst`. You can query `https://api.iconify.design/search?query=<product>` and fetch `https://api.iconify.design/<prefix>/<name>.svg` directly (check the icon's license and attribute it in `README.md`; do not copy proprietary app bundle artwork when publishing).
  - Keep SVGs **≤ 64 KB** (hard limit 256 KB), include an explicit `viewBox`, and avoid `<foreignObject>` or embedded `data:image/` so they render cleanly in `flutter_svg`.
  - Provide `svgDark` (readable on dark `#1E1E1E` surfaces) whenever `icon.svg` (readable on light `#FFFFFF` surfaces) uses dark or black fills/strokes. Include every icon file in `package.json` `files`.
- **`baocode.capabilities`** supports the following names. Declare only the capabilities implemented by the plugin.
  ${KernelCapability.values.map((cap) => '`${cap.name}`').join(', ')}.
- **`baocode.platforms`**: Optional subset of `["macos", "windows", "linux"]`. Omit to support all desktop platforms.
  - Support macOS, Windows, and Linux by default: resolve OS-specific install paths, handle `.exe`/`.cmd` and `~\\` home paths on Windows, pass `windowsHide: true` to `spawn(...)` so GUI sessions do not flash console windows, avoid macOS-only helpers like `open -a` without OS branching, and restrict `platforms` only when the target tool itself is OS-exclusive.
- **`baocode.cli`**: Optional `{ binary, alternates?, installCommand?, homepage?, loginHint? }` (`loginHint` accepts `LocalizedText`).
- **`baocode.configSchema`**: Field types are `string`, `boolean`, `number`, and `enum` (requires non-empty `enum` array). Optional properties: `title` (`LocalizedText`), `description` (`LocalizedText`), `default`, `placeholder` (`LocalizedText`), `group` (`LocalizedText`), `enumLabels` (`{ "<value>": LocalizedText }` keeping raw `enum` values untouched), `required`, `secret: true` (stored in the OS secret store and delivered via `ctx.secrets` / `ctx.host.secrets`), `pathKind: "file" | "directory"`.
- **Self-declared i18n (`LocalizedText` & `locales/<lang>.json`)**: User-facing manifest fields accept either a plain string, an inline locale map (`{ "en": "...", "zh": "...", "vi": "..." }`), or a `"%key%"` placeholder resolved from `locales/<lang>.json` (files under `locales/`, non-symlink, `^[A-Za-z0-9_-]+\\.json\$`, ≤ 256 KB, JSON object mapping keys to strings). Resolution checks exact tag (`zh-hans`/`zh-cn`), shorter prefix (`zh`), `en`, then first available value.
- **`baocode.protocolMode`**: Optional `"events"` (default) or `"claude-stream"` (raw Claude Code `stream-json` passthrough via `ctx.emitStream` / `session.rawControl` / `session.rawMessage`).
- **`baocode.supportsRemote`**: Optional boolean (default `false`) indicating the plugin can run on remote SSH/WSL hosts.
- **`baocode.legacyKernelIds`**: Optional array of previous internal ids (e.g. `["antigravity-acp"]`) so existing sessions and handoff markers stay linked.
- **`baocode.skillsDir`** (alias `baocode.skills`): Optional relative path (e.g. `"./skills"`, contained inside the package directory, non-symlink) containing `<skill-name>/SKILL.md` folders automatically surfaced under Customize → Skills while the plugin is enabled.
- **`baocode.mcpServers`**: Optional object of declared MCP server configurations.
- **`baocode.actions`**: Optional array of static `PluginActionSpec` items (`{ id, label, icon?, style?: "default" | "primary" | "danger", confirm?, disabled?, busyLabel? }`).
- **`peerDependencies` vs `dependencies`**: BaoCode injects `@baocode/kernel-sdk` and `@baocode/kernel-acp` automatically at runtime. List them in `peerDependencies` only — **NEVER** put `workspace:*` in `dependencies` (or `optionalDependencies`). Keep the plugin free of extra runtime dependencies when possible; if third-party npm packages are required, use normal semver ranges in `dependencies`.

## Minimal Working Templates

### 1. ACP Plugin (`@baocode/kernel-acp`)

Use this when wrapping a CLI that implements the Agent Client Protocol (ACP) over stdio. `createAcpKernel` automatically handles lifecycle, `turn.notes` handoff forwarding, streaming updates, tool calls, permission requests, and `checkHealth`.

```ts
import { createAcpKernel } from "@baocode/kernel-acp";

export default createAcpKernel({
  id: "example-acp",
  binary: "example-cli",
  args: ["--acp"],
  alternateBinaries: ["example"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: "npm install -g example-cli",
  loginHint: "Run `example-cli login` in a terminal.",
  homepage: "https://example.com",
  versionArgs: ["--version"],
  capabilities: ["model", "mode", "commands", "context", "images", "watchEdits", "catalog"],
  env: (ctx) => {
    const apiKey = ctx.secrets.apiKey?.trim();
    return apiKey ? { EXAMPLE_API_KEY: apiKey } : {};
  },
});
```

Additional optional `AcpKernelOptions`: `resolveLaunch(ctx, cwd, settings)` (returns `{ command, args, env?, cwd? }`), `defaultModes`, `defaultModels`, `defaultCommands`, `listSessions(ctx, cwd?)`, `checkAuth(ctx, executable)`, `parseConfigOptions(raw)`, `initClientInfo`.

### 2. Custom / Native Plugin (`@baocode/kernel-sdk`)

```ts
import { defineKernel, findExecutable, type KernelTurn } from "@baocode/kernel-sdk";

const BINARY = "example-cli";

function buildPrompt(turn: KernelTurn): string {
  const parts = (turn.notes ?? []).map((n) => n.trim()).filter(Boolean);
  parts.push(turn.text);
  return parts.join("\\n\\n");
}

export default defineKernel({
  capabilities: ["model"],

  async checkHealth(ctx) {
    const configuredPath =
      typeof ctx.config.binaryPath === "string" ? ctx.config.binaryPath : undefined;
    const exe = findExecutable(BINARY, { configuredPath, env: ctx.env });
    if (!exe) {
      return {
        status: "failed",
        message: `\${BINARY} was not found.`,
        installCommand: "npm install -g example-cli",
      };
    }
    return { status: "ready", message: `Found at \${exe}` };
  },

  async createSession(ctx) {
    let remoteSessionId = ctx.resume?.id ?? null;
    if (remoteSessionId) {
      ctx.emit.state({ sessionId: remoteSessionId });
    }
    ctx.emit.health({ status: "ready" });

    return {
      async send(turn, emit) {
        const startedAt = Date.now();
        emit.turnStarted(turn.id);
        emit.userMessage(turn.id, turn);

        const prompt = buildPrompt(turn);
        const msgId = `\${turn.id}:reply`;
        emit.assistantStart(msgId);
        const reply = `Received (\${prompt.length} chars): \${turn.text}`;
        emit.textDelta(msgId, 0, reply);
        emit.assistantDone(msgId, reply, { final: true });

        // If the backend supports resuming sessions, publish its session ID once known:
        if (!remoteSessionId) {
          remoteSessionId = `session-\${Date.now()}`;
          emit.state({ sessionId: remoteSessionId });
        }

        emit.turnEnded(turn.id, {
          workedMs: Date.now() - startedAt,
          finishedAt: Date.now(),
        });
      },
      async cancel() {},
      async dispose() {},
    };
  },
});
```

### 3. Pure JS / Zero-SDK Fallback

No `@baocode/kernel-sdk` import is needed; BaoCode still supplies `ctx.emit` and `(turn, emit)` (CommonJS `module.exports = { ... }` also works).

```js
export default {
  async createSession(ctx) {
    ctx.emit.health({ status: "ready" });
    return {
      async send(turn, emit) {
        emit.turnStarted(turn.id);
        emit.userMessage(turn.id, turn);

        const prompt = [...(turn.notes ?? []), turn.text].filter(Boolean).join("\\n\\n");
        const msgId = `\${turn.id}:reply`;
        emit.assistantStart(msgId);
        emit.textDelta(msgId, 0, prompt);
        emit.assistantDone(msgId);

        emit.turnEnded(turn.id, { finishedAt: Date.now() });
      },
      async cancel() {},
      async dispose() {},
    };
  },
};
```

## Key `SessionEmitter` Methods & SDK Helpers

### `SessionEmitter`

- **Turn & state**: `turnStarted(turnId, opts?)`, `turnEnded(turnId, opts?)`, `activity(kind, since?)` (`"waiting" | "compacting" | null`), `state(patch)` (`{ health, sessionId, capabilities, model, mode, permission, effort, commands, contextWindow, ... }`), `health(health)` (`{ status: "idle" | "starting" | "ready" | "failed", message?, detail? }`).
- **Messages & streaming**: `userMessage(id, turn)`, `assistantStart(id)`, `textDelta(id, offset, text, tokens?)` (`offset` is cumulative character offset in the item), `assistantDone(id, text?, opts?)`, `thinkingStart(id)`, `thinkingDone(id, text, seconds?)`, `itemUpserted(id, item, streaming?)`, `itemCompleted(id, item?)`, `itemRemoved(id)`.
- **Tools, edits & UI items**: `tool(id, item)`, `terminal(id, item)`, `diff(id, item)`, `notice(id, kind, text)`, `plan(id, item)`, `agent(id, item)`, `fileEdited(change, opts?)`, `planWritten(path)`, `sessionRenamed(title, automatic?)`.
- **Interactions & telemetry**: `interactionRequested(request)`, `interactionResolved(requestId)`, `output(output)`, `usage({ used, window })` (live context window snapshot), `stats({ costUsd })` (cumulative session cost in USD), `tasks(tasks)`, `swarmReported(swarm)`, `accountSwitched(info)`, `compactionRecorded(info)`, `stream(message)`. Pass per-turn delta `usage` (`TurnUsage`: optional `inputTokens` [non-cached], `outputTokens` [including reasoning], `cacheReadTokens`, `cacheCreationTokens`, `reasoningTokens`, `totalTokens`, `tokensPerSecond`, `costUsd` [per-turn USD delta], `model`) to `turnEnded(turnId, { usage, ... })` for `UsageLedger` accounting without double-counting.

### `KernelHostContext`, `KernelSessionContext` & Wire Protocol v2 Hooks

- `ctx.host`: `config`, `secrets`, `env` (merged with `proxyEnv`), `dataDir`, `pluginDataDir`, `locale`, `platform`, `arch`, `appVersion`, `hostInfo` (`{ isRemote, hostName?, platform, arch }`), `log(level, message, data?)`, `openUrl(url)`, `onConfigUpdated(cb)`, `reportActionProgress(actionId, progress, message?)`, `reportQuotaUpdated(quota)`, `reportStatusUpdated(status)`, `reportModelsUpdated(result)`, `promptInput(opts)`, `promptForm(opts)`, `downloadAsset(opts)`, `forwardLoopback(remotePort)`, `closeLoopback(id)`, `readLocalCredentials()`, `mcpCall(server, message)`, `storeNote(instanceId, note, op?)` (`op`: `"note"` default or `"append"`), `readStoreChain(instanceId)`, `getSecret(key)`, `setSecret(key, value)`, `deleteSecret(key)` (scoped to `kernel-plugin:<pluginId>:kv:<key>`).
- `ctx` (in `createSession`): `instanceId`, `cwd`, `resume`, `settings`, `workspace`, `mcpServers` (loopback HTTP endpoints with `Authorization: Bearer` headers bridging app SDK MCP servers **and** enabled user/project/local/flag/plugin MCP servers, with disabled servers/tools filtered by the host), `sdkServers`, `brief` (`ForeignBrief`: `systemPrompt`, `instructions`, `ownPrompt`, `appendedSystemPrompt`, `files`, `skills`, `skillsDirectory`, `directories`, `readable`, `folderInstructions`), `switches`, `persist`, `approvesAll`, `autocompact`, `permissionMode`, `effort`, `thinking`, `model`, `sessionId`, `handoffDir`, `hostInfo`, `host`, `emit`, `emitStream(message)`, `beforeEdit(path)`, `afterEdit(path)`.
- Optional v2 `KernelDefinition` methods: `getStatus(ctx, opts?)`, `runAction(ctx, actionId, params, signal)`, `getModels(ctx, opts?)`, `getQuota(ctx, opts?)`, `auxiliaryPrompt(ctx, params, signal)`, `forgetSession(ctx, params)`, `syncCredentials(ctx)`, `warm(ctx)`, `restoreSwarm(ctx, params)`, `readSwarmTranscript(ctx, params)`, `exportLocalCredentials(ctx)`.
- Optional v2 `KernelSession` methods: `contextUsage()`, `rawControl(subtype, request, requestId?)`, `rawMessage(message)`, `setConfig(key, value)`.
- `PluginSkill` & `acp` note: `createAcpKernel` automatically forwards `ctx.mcpServers` (with fallback retry) and injects `ctx.brief` once on new sessions (opt out via `skipMcpServers` / `skipBriefInjection`).
- Note: `console.log` and `process.stdout.write` are redirected to stderr by the host so protocol traffic stays clean; prefer `ctx.host.log(...)` for structured logs viewable in `mcp__baocode__plugin_logs`.

### Utility Exports from `@baocode/kernel-sdk`

- `findExecutable(binary, opts?)` → `string | null` (`opts`: `{ configuredPath?, alternates?, env?, extraDirs?, platform?, homeDir? }`).
- `parseUnifiedDiff(diff)` → `{ lines: DiffLine[], added: number, removed: number }`.
- `splitPath(filePath)` → `{ fileName: string, directory: string }`.
- `parseCliArgs(input)` → `string[]` (accepts `string | string[] | undefined`, supports POSIX quotes/escapes).
- `formatForeignBriefReminder(brief)` / `formatForeignBriefBody(brief)` → `string | null` (renders `ctx.brief` rules, skills, and instructions cleanly, honoring `ownPrompt`).
- `resolveSessionMcpServers(ctx)` → `{ servers, close() }` (combines `ctx.mcpServers` with local loopback endpoints for `ctx.sdkServers` forwarded via `ctx.host.mcpCall` in remote mode; call `await close()` in `dispose()`).

## Seamless Handoff Contract (CRITICAL)

- Every plugin **MUST** forward `turn.notes` into the prompt sent to the model. BaoCode puts lossless cross-plugin handoff context and the full transcript file path there. (`createAcpKernel` already forwards `turn.notes` automatically.)
- If the underlying agent supports resuming sessions, call `emit.state({ sessionId })` as soon as the remote session ID is known (and restore from `ctx.resume?.id` when provided). BaoCode then sends only incremental updates on later turns.
- Stateless plugins simply omit `sessionId`, and BaoCode hands off the full active conversation branch automatically.

## End-to-End Chat Workflow

1. **Scaffold** the plugin files in a clean folder (e.g. `~/baocode-plugins/<id>`, or inside the user's current repository if they are working in one).
2. **Validate** with `mcp__baocode__plugin_validate` (`{ "path": "<dir>" }`) until `valid: true`, fixing any errors and addressing warnings (such as missing icons or `files` entries).
3. **Install (link)** with `mcp__baocode__plugin_install` (`{ "source": "<dir>", "link": true }`). BaoCode will prompt the user for approval; link mode references the folder in place without copying.
4. **Check & refresh models** with `mcp__baocode__plugin_check` (`{ "id": "<id>", "refresh_models": true }`) to verify CLI health and populate models.
5. **Iterate & reload**: after editing code or `package.json`, call `mcp__baocode__plugin_reload` (`{ "id": "<id>" }`) to hot-reload without reinstalling.
6. **Debug** with `mcp__baocode__plugin_logs` (`{ "id": "<id>", "tail": 120 }`) to inspect stderr and host logs whenever something fails.
7. **Manage**: use `mcp__baocode__plugin_list` (`{ "include_catalog": true }`), `mcp__baocode__plugin_set_enabled` (`{ "id": "<id>", "enabled": true }`), and `mcp__baocode__plugin_uninstall` (`{ "id": "<id>", "delete_data": false }` — asks for approval and never deletes linked local source files).
8. **Hand off to the user**: tell them they can try it right away by opening **Plugins** at the top of the sidebar (to view status or fill in settings/API keys), or by switching to it in the left rail of the model picker right inside the **same** conversation — context transfers seamlessly. When ready to share, they can publish to GitHub (root `https://github.com/<owner>/<repo>` or subdirectory `github:<owner>/<repo>/<subdir>#<ref>`) or npm (`npm:@scope/pkg`).
''';
  }
}
