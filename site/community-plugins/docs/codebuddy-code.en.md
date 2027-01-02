# CodeBuddy Code

Connects Tencent's **CodeBuddy Code CLI** (`@tencent-ai/codebuddy-code`) to **BaoCode** over the native **Agent Client Protocol** (`codebuddy --acp`) across **Windows, macOS, and Linux**, featuring isolated multi-account OAuth sessions, managed API key slots, shared `~/.codebuddy/models.json` custom models, read-only Credits quota tracking, daily check-in, and cat travel automation.

## Highlights

- **Built-in CLI install & updates**: Checks the official latest stable release right from the CLI card, installs via the official native installer script when missing, and upgrades in place with `codebuddy update`.
- **Strictly isolated OAuth slots**: Each browser sign-in runs in its own isolated `HOME / USERPROFILE` and `refreshToken` chain — never reusing or invalidating your terminal CLI or WorkBuddy Desktop session. Supports International (Google / GitHub), China (WeChat / Phone), iOA Enterprise, and Self-hosted editions.
- **Managed API key slots & load balancing**: Stores API keys and auth tokens encrypted in the OS keychain, with 4 scheduling strategies (`manual`, `fill-first`, `round-robin`, `most-remaining`) and concurrent session isolation.
- **Shared custom models (`promptForm`)**: Add and edit OpenAI-compatible models in `~/.codebuddy/models.json` via BaoCode's native multi-field form dialog (without writing `availableModels`, synced to every OAuth slot), including context window tiers, max output tokens, capability toggles, and 6 reasoning effort levels (`minimal`–`max`).
- **Read-only Credits quota & compact toggle**: Queries remaining credits and individual credit packs using the current `accessToken` without rotating `refreshToken`. Account cards stay compact at a single total Credits row with an instant expand/collapse toggle for pack details.
- **Compact daily check-in & cat travel**: Consolidates all OAuth accounts into compact cards with inline single-account or batch daily check-in, destination picker for Buddy cat travel, automatic arrival reward claiming (with startup catch-up), and optional daily auto-departure.
- **Full ACP experience**: Live model catalog, permission modes (`default`, `acceptEdits`, `plan`, `auto`, `dontAsk`, `bypassPermissions`, `fullAccess`), reasoning effort, context window tiers, slash commands and skills, image inputs, file edit watching, context usage, and MCP forwarding.

## Quick Start

1. **Install CLI**: Click **Install** on the **CodeBuddy Code CLI** card in the plugin detail view (or run the official native install script).
2. **Sign in**: Click **Sign in with Browser** or **Add Account**, choose your region/channel to create an isolated OAuth slot, or add an API key slot.
3. **Start chatting**: Select **CodeBuddy Code** from the left rail of BaoCode's model picker in any conversation with seamless cross-plugin handoff.

## Notes

- Browser OAuth slots are intentionally isolated from your local CLI and WorkBuddy Desktop credentials; shell commands executed inside CodeBuddy see the active slot's `HOME`.
- Custom models follow CodeBuddy CLI's native `~/.codebuddy/models.json` schema, which stores custom model API keys in plaintext.
- API key slots do not expose a user billing token, so quota lookup, daily check-in, and cat travel apply only to OAuth accounts.

## Repository & Attribution

- Source repository: [hulisang/baocode-plugin-codebuddy-code](https://github.com/hulisang/baocode-plugin-codebuddy-code) (MIT License)
- `icon.svg` and `icon-dark.svg` are adapted from the logo bundled with `@tencent-ai/codebuddy-code` solely for plugin identification and remain the property of their trademark/copyright holder.
