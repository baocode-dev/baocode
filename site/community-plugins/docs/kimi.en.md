# Kimi Code CLI (BaoCode Community Plugin)

Connect Moonshot AI's **Kimi Code CLI (2.x)** to BaoCode over standard ACP (Agent Client Protocol), featuring one-click device sign-in, live membership quota & booster wallet tracking, API Key / custom gateway support, and Kimi-friendly proxy routing.

## Key Features

- **Native ACP Session**: Streaming responses, thinking effort levels (`Off` / `Low` / `Medium` / `High`), model selection, slash commands, context & token usage tracking, file edit watching (`watchEdits`), image inputs, and MCP tool integration.
- **Mode-Based Permissions**: Uses Kimi CLI's native modes (`Default`, `Plan`, `Auto`, and `YOLO` with caution indicator) to control execution autonomy.
- **One-Click Sign in with Kimi**: Click **Sign in with Kimi** in the status panel to launch `kimi login`, parse the device verification code in real time, and open your browser automatically. Supports instant cancellation with clean process-tree teardown and refreshes status, quota, and models immediately upon completion.
- **Dual Authentication Modes**:
  - **CLI Mode (default)**: Reuses local `~/.kimi-code` OAuth credentials across Mainland China (`mainland-cn`) and Global (`global`) regions, with automatic email and phone masking.
  - **API Key Mode**: Stores your API key in the OS keychain (`secret: true`) with optional custom `API Base URL` and model ID.
- **Quota & Booster Wallet Tracking**: Displays remaining Kimi membership quota windows (5-hour, 7-day, monthly total, and monthly coding) plus booster wallet balances (`¥` / `$`). Surfaces clear recovery guidance whenever credentials expire or return `401`/`403`.
- **3-State Proxy Policy**: Defaults to **Kimi direct** (`bypass-kimi`), adding Moonshot/Kimi domains and localhost to `NO_PROXY` while preserving BaoCode's proxy for other traffic; also supports **Follow** and **Direct** modes.

## Prerequisites: Install Kimi Code CLI 2.x

This plugin requires **Kimi Code CLI 2.x** (legacy Python `kimi-cli 1.x` is detected and flagged for upgrade).

### Install via npm (Recommended, Cross-Platform)

```bash
npm install -g @moonshot-ai/kimi-code
```

### Verify Installation

Run `kimi --version` and confirm it reports version `2.x`. See the [Kimi Code documentation](https://moonshotai.github.io/kimi-code/) for alternative installation methods.

## Sign In & Getting Started

### Option 1: One-Click Sign In (Recommended)

1. Open the **Kimi Code** plugin status panel in BaoCode.
2. Click **Sign in with Kimi** — the plugin displays the device verification code and opens the authorization page in your browser.
3. Confirm the code in your browser; BaoCode refreshes your account profile, quota, and model catalog automatically.

> Already signed in via `kimi login` in your terminal? The plugin automatically picks up your local credentials.

### Option 2: API Key / Custom Gateway

1. Switch **Auth mode (`authMode`)** to `apiKey`.
2. Enter your **API Key** (stored securely in the OS keychain).
3. Optionally configure **API Base URL** and **Model ID** (default: `kimi-k2.5`), then click **Test Connection**.

## Configuration Reference

| Option | Group | Default | Description |
| --- | --- | --- | --- |
| `authMode` | Auth | `cli` | `cli` (one-click OAuth / local CLI credentials) or `apiKey` |
| `apiKey` | Auth | Empty | API key stored in the system keychain (`secret: true`) |
| `apiBaseUrl` | Auth | Empty | Custom API base URL (`apiKey` mode only; defaults to `https://api.moonshot.cn/v1`) |
| `apiModel` | Auth | `kimi-k2.5` | Model ID used in `apiKey` mode |
| `region` | Auth | `auto` | Service region: `auto` (reads `~/.kimi-code/region`), `mainland-cn`, or `global` |
| `binaryPath` | Runtime | Empty | Custom path to the `kimi` executable; auto-discovered when empty |
| `extraArgs` | Runtime | Empty | Extra CLI arguments passed before `acp` |
| `proxyMode` | Network | `bypass-kimi` | Proxy policy: `bypass-kimi` (direct to Kimi domains), `follow`, or `system` |

## Handling Expired Credentials

When the local OAuth `access_token` expires or an API call returns `401`/`403`, the plugin **automatically refreshes and atomically rotates credentials** using your local `refresh_token` with single-flight deduplication. Only when the refresh token itself expires or is revoked do the Auth and Quota cards prompt you to recover:

- Click **Re-sign in** in the status panel to re-authorize; or
- Send a chat message so Kimi CLI attempts recovery, then click **Refresh**.

## License & Attribution

- Plugin source code: [MIT License](https://github.com/xgboo5t/baocode-plugin-kimi/blob/main/LICENSE)
- Icons: Static SVG vector assets (CC0 1.0), with no scripts or external references.
