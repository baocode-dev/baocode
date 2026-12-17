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

## Icon

`icon.svg` is from `amp-color.svg` in [`@lobehub/icons-static-svg`](https://github.com/lobehub/lobe-icons) (MIT license; Amp trademark belongs to Sourcegraph).

## Verification Status

**Verified live** against `/usr/local/bin/amp` (`0.0.1764081384-g1961a8`): checked `--version`, `--help`, `threads continue --help`, and `threads new --help`. Also checked `@ampcode/cli@0.0.1797422445-g4c8a6f` on npm. End-to-end stream-JSON turn handling is covered by mock subprocess tests.
