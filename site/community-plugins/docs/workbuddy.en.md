# WorkBuddy

Connects **WorkBuddy Desktop** or Tencent's standalone **CodeBuddy CLI** to **BaoCode** across **Windows, macOS, and Linux** over native bidirectional `stream-json` with real-time streaming, isolated multi-account scheduling, credit tracking, daily automatic check-in, and BYOK custom models.

## Highlights

- **Cross-platform auto-detection**: Supports Windows (including WorkBuddy 5.13+ multi-version `versions/` directories and registry lookup), macOS, and Linux, automatically discovering the runtime, bundled Node.js, and offline model catalog.
- **Dual runtime modes**: Prefers an installed WorkBuddy Desktop bundle automatically, or switches to the standalone CodeBuddy CLI with one-click native installation (supporting both `codebuddy.cn` domestic and `codebuddy.ai` international editions).
- **Isolated multi-account scheduling**: Browser sign-ins live in private plugin profiles without touching or signing out your Desktop/terminal sessions. Official API keys are stored in the OS keychain, with 4 scheduling strategies (`manual`, `fill-first`, `round-robin`, `most-remaining`) and concurrent session isolation.
- **Credits & daily auto check-in**: View remaining credits, credit pack breakdowns, and model multipliers; automatically checks in once per day (Beijing time) for enabled browser accounts.
- **BYOK custom models first**: Add, edit, and remove custom models in `models.json` right inside the plugin panel — usable without signing in to a cloud account.
- **Smart proxy routing**: Defaults to bypassing BaoCode's proxy only for domestic WorkBuddy domains while keeping proxy routing for overseas BYOK models and CLI tools.
- **Full native protocol support**: Real-time thinking & tool streaming, permission approvals, interactive questions, queued message cancellation, reasoning effort, MCP bridging (`--strict-mcp-config` on by default), context usage breakdowns, file/conversation rewind, and lossless cross-plugin handoff.

## Quick Start

1. **Prepare runtime**: Keep **Runtime mode** on *Auto (desktop first)* if WorkBuddy Desktop is installed, or switch to *Standalone CodeBuddy CLI only* and click **Install CodeBuddy CLI**.
2. **Sign in or add models**: Use **Browser sign-in**, **Add API key**, or **Add model** (BYOK) in the plugin detail view.
3. **Start chatting**: Pick **WorkBuddy** from the left rail of BaoCode's model picker in any conversation.

## Notes

- Plugin browser accounts are intentionally isolated from WorkBuddy Desktop's login session; sign in once in the plugin panel to use cloud models (custom BYOK models work without sign-in).
- **Only expose BaoCode MCP servers** (`strictMcpConfig`) is enabled by default to avoid spawning Desktop's bundled plugin MCPs; disable it if you need them.

## Repository & Attribution

- Source repository: [yangshuai-lxx/baocode-plugin-workbuddy](https://github.com/yangshuai-lxx/baocode-plugin-workbuddy) (MIT License)
- `icon.svg` is derived from WorkBuddy's official artwork solely for plugin identification and remains the property of its trademark/copyright holder.
