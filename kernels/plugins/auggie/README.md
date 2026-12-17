# @baocode/kernel-auggie

BaoCode kernel plugin for [Auggie](https://augmentcode.com) (Augment Code CLI) using the Agent Client Protocol (ACP).

## Installation

Install Auggie globally via npm (Node.js 20+; 22+ recommended for 1.x):

```bash
npm install -g @augmentcode/auggie
```

Authenticate with `auggie login` (0.x) or `auggie auth login` (1.x), or supply `AUGMENT_SESSION_AUTH` / `--augment-token-file` in plugin settings.

## Protocol & Flags

- **Executable:** `auggie`
- **Protocol:** ACP JSON-RPC 2.0 over stdio via `auggie --acp`
- **Options passed when configured:** `-w <workspace-root>`, `--model <id>`, `--ask`, `--augment-token-file <path>`, plus `extraArgs`
- **Environment:** `AUGMENT_SESSION_AUTH` (from secret `sessionAuth`)
- **Version check:** `auggie --version`

## Icon

`icon.svg` and `icon-dark.svg` are adapted from the official Augment Code favicon (`https://www.augmentcode.com/favicon.svg`; CSS `<style>` inlined into explicit `#111111` / `#ffffff` fills with an explicit `viewBox`). The Augment mark is a trademark of Augment Code and is used solely to identify this integration.

## Verification Status

**Verified live** against `/usr/local/bin/auggie` (`0.12.0 (commit caae5f40)`): `--version`, `--help`, and a live JSON-RPC `initialize` handshake over `auggie --acp` (returned `protocolVersion: 1`, `agentCapabilities.promptCapabilities.image: true`). Also checked `@augmentcode/auggie@1.2.3` on npm.
