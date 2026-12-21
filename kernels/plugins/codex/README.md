# @baocode/kernel-codex

BaoCode kernel plugin for the [OpenAI Codex CLI](https://github.com/openai/codex).
Uses the native newline-delimited JSON-RPC connection to `codex app-server --stdio`
and the BaoCode v2 events API. The CLI owns account credentials and thread storage.

## Getting started

Use a BaoCode build with kernel plugin API 2. Select Codex, check its status panel,
and sign in there or run `codex login` on the machine that runs the plugin.
The installation action uses npm in the plugin's data directory. A CLI installed
with `npm install -g @openai/codex` also works. Update an external CLI with its
original installer. Remote hosts can use device sign-in. If remote npm fails,
BaoCode can fetch the platform package from the official npm registry on the
desktop and transfer it to the host. The plugin checks the package URL, SHA-512
digest and executable version before replacing the previous installation.
An explicitly configured `CODEX_HOME` must be an existing directory on that host.

| Setting | Default | Behavior |
| --- | --- | --- |
| `binaryPath` | empty | An explicit path takes precedence. Otherwise the plugin tries PATH, its managed installation and known macOS desktop app paths in order. A broken explicit path is reported. |
| `sandboxMode` | `workspace-write` | Agent can use `read-only`, `workspace-write` or `danger-full-access`. Ask and Plan request a read-only local sandbox. |
| `approvalPolicy` | `on-request` | Agent accepts `untrusted`, `on-request` or `never`. Disabling prompts keeps the sandbox in place. |
| `contextWindow` | empty | Optional default `model_context_window` token limit (for example `872000`) used when the model picker context is set to Default. |
| `extraArgs` | empty | Additional quoted arguments for app-server, such as `-c model_reasoning_summary=auto`. Avoid secrets in process arguments. |

## Supported workflows

- Discover models, per-model reasoning effort, per-model Fast mode (`serviceTier`
  priority tier), and context window presets (`Default`, `272K`, `400K`, `872K`,
  `1M`). Changing context size mid-session reloads persisted threads with the new
  `model_context_window` override. Send text, notes and images. Stream replies,
  reasoning summaries, terminal output, file changes and tool results.
- Queue, reorder or cancel follow-ups. Send a queued message to the active turn
  using native steering when possible. Interrupt, release or resume the thread.
- List sessions by project, rename, fork, rewind or archive them. Direct catalog
  sessions page through saved turns. Shared chats use BaoCode's transcript.
  Rewind uses `thread/revert` for paginated threads and `thread/rollback` for older
  CLIs. File changes are preserved. The CLI must support the requested operation.
- Run explicitly listed skill and command prompts with quoted arguments, numbered
  placeholders and skill directories. The original slash command stays in the chat.
  A remote workspace resolves its own paths through its MCP bridge.
- Use `/review [instructions]` in Agent mode or `/compact` for native operations.
  Use `/diff` and `/init` for guided prompts. `/new` switches to a fresh thread.
  Plan mode uses native collaboration settings. Completed plans appear as
  actionable cards in compatible shared chats. Older hosts receive plain text.
- Show approvals, structured questions, MCP elicitation, plan steps, Codex
  subagents, and background terminal tasks. Stop only terminals reported by the
  current thread. The UI depends on the host adapter in the matching BaoCode build.
- Discover MCP tools, refresh, reconnect and initiate authentication. Reconnect
  reloads MCP registrations in the current app-server. Toggle a Codex-configured
  server when idle. This relaunches the session with a temporary override and
  leaves `config.toml` intact. Active turns, background terminals, ephemeral
  threads, and BaoCode-managed bridges are protected from this operation.
- Display account and quota information when available, context size, token
  counts and rate-limit resets. API-key and custom-provider sessions can lack
  subscription quotas. Title and commit-message helpers use ephemeral,
  isolated threads and decline requests for tools or privileges.

Some RPCs depend on the installed CLI version and its experimental API. Older
servers may omit background tasks or reject isolated auxiliary requests.
Codex collaboration uses native child-thread events for the swarm view. Reopening
a conversation restores direct children visible to the current account. A removed
account must be reselected before its session can be started again.

## Verification

From the BaoCode repository root, with Bun and project dependencies available:

```sh
(cd kernels && bun test --timeout 15000 plugins/codex host sdk)
BAOCODE_CODEX_TEST_BINARY=/absolute/path/to/codex bun test kernels/plugins/codex/test/native.test.ts
flutter test test/kernel/plugins/codex_plugin_test.dart
dart run tool/bundle_kernel_host.dart --check
dart run tool/publish_plugins.dart --no-sign --smoke --out /tmp/baocode-plugins
bun kernels/plugins/codex/test/live.ts --replay
bun kernels/plugins/codex/test/live.ts --codex /absolute/path/to/codex
```

The regular suite includes real subprocess pipes, scripted RPC responses and
HTTP relay tests requiring permission to listen on ephemeral loopback ports.
The opt-in live smoke test starts BaoCode's actual runner with a temporary
home and an unreachable local provider. It exercises startup, model discovery,
a real turn, retry and cancellation without using a personal account.
On POSIX, `--replay` uses a scripted app-server to check a complete successful
stream, UTF-8, usage deduplication and the final host event.
Pass `--plugin /absolute/path/to/unpacked/codex` to test a release directory.
The native tests use real app-server processes, temporary homes, a local
Responses fixture and a local MCP tool. They cover successful turns, fork,
rewind, resume, isolated auxiliary prompts, and toggling MCP without a config
write. Live provider responses, OAuth consent and SSH require separate checks.

## License

GPL-3.0-only. The icon is derived from `codex-color.svg` in
[@lobehub/icons-static-svg](https://github.com/lobehub/lobe-icons) (MIT license).
The outer white square was removed and the viewBox tightened. Codex and OpenAI
trademarks belong to OpenAI.
