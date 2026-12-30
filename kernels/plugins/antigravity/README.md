# @baocode/kernel-antigravity

BaoCode agent plugin for **Google Antigravity CLI** (`antigravity` / `agy`), communicating over the official Agent Client Protocol (ACP) via `stdio`.

## Features

- **Managed installation & updates:** Fetches official release manifests from Google's Antigravity CLI auto-updater feed, enforces the official `storage.googleapis.com/antigravity-public/antigravity-cli/` download prefix allowlist, verifies streaming SHA-512 checksums, extracts `.tar.gz`/`.zip` archives with path-traversal and symlink checks, and installs atomically into `<dataDir>/antigravity/bin/<version>/` with `<dataDir>/antigravity/bin/current`.
- **Remote SSH/WSL support:** Probes direct downloads with a 4-second timeout and automatically falls back to desktop download + upload when the remote host cannot reach Google directly. Supports headless OAuth sign-in via loopback port forwarding (or manual authorization code entry) and optional credential seeding from the desktop host.
- **Isolated workspace state:** Launches `antigravity acp --disable-telemetry --gemini-dir <dataDir>/antigravity/home` with `AGY_CLI_DISABLE_AUTO_UPDATE=true`, keeping BaoCode conversations separate from terminal CLI state. Automatically adopts legacy `~/.baocode-server/data/antigravity` data without overwriting existing files.
- **Authentication & credential sync:** Supports browser-based OAuth sign-in (including the `useWebSocket=false` onboarding fix for Antigravity CLI `>= 1.5.32`), sign-out, silent macOS Keychain metadata (`mdat`) checks, Windows Credential Manager probes, POSIX file-token sync (including `jetski-standalone-oauth-token` fallback and JWT `id_token` email extraction), and account-switch detection.
- **Models & quota:** Runs `antigravity models` and `antigravity --print /usage --output-format json` (zero model calls or token usage), persisting `account_cache.json` and `quota_cache.json` compatible with existing installations.
- **Full ACP capabilities:** `claude-stream` protocol mode, context usage estimation, MCP server pass-through, background tasks, subagent transcript watching, native swarm integration, and trilingual (`en` / `zh` / `vi`) status panels.
- **Experimental native images (Google sign-in only):** The internal `generateImage` action starts a separate ACP session in a temporary workspace, without BaoCode MCP servers. It asks a restricted dispatcher to delegate to Antigravity’s [built-in image-generator](https://antigravity.google/docs/subagents/). The CLI may make several attempts during its quality check; the plugin returns one verified result and never retries on another account or provider. Reference images are staged temporarily (up to 8 PNG, JPEG or WebP files, 20 MiB total).

Image generation requires CLI support for custom primary agents, a separate app-data directory, and native tool media in the worker transcript. These are CLI features, not guaranteed by ACP. The dispatcher opts out of inherited MCP and customizations, the temporary settings deny MCP, shell, URL and file-write operations, and the client declines permission requests. Actual tool availability and enforcement are controlled by the installed CLI. Unsupported versions and unverified results fail rather than falling back to a chat response or an MCP tool.

## Configuration

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `authMode` | enum (`oauth` \| `apiKey`) | `oauth` | Switch between Google Account (OAuth) and Gemini API Key / custom gateway authentication without signing out of saved Google accounts. |
| `apiKey` | string (secret) | *(empty)* | Gemini API Key stored in the OS keychain and injected as `GEMINI_API_KEY` when `authMode` is `apiKey`. |
| `apiBaseUrl` | string | *(empty)* | Optional custom Gemini-compatible gateway URL injected as `GOOGLE_GEMINI_BASE_URL` when `authMode` is `apiKey`. |
| `binaryPath` | string | *(empty)* | Optional override path to a custom Antigravity CLI executable. |
| `autoWarm` | boolean | `true` | Keep one idle pre-warmed process ready for faster conversation startup. |

## Data layout

```text
<dataDir>/antigravity/
├── bin/
│   ├── <version>/antigravity[.exe]
│   └── current
├── home/
│   └── antigravity-cli/brain/
├── account_cache.json
└── quota_cache.json
```

## Icon attribution

`icon.png` is copied from `assets/provider_logos/antigravity.png` (originally bundled from `https://antigravity.google` in commit `bf883523`). The Google Antigravity logo and trademark belong to Google.
