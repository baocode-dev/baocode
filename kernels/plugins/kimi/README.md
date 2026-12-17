# @baocode/kernel-kimi

BaoCode kernel plugin for [Kimi Code CLI](https://github.com/MoonshotAI/kimi-code) using the Agent Client Protocol (ACP).

## Installation

Install Kimi Code CLI via npm (or the standalone installer):

```bash
npm install -g @moonshot-ai/kimi-code
```

Standalone script (macOS / Linux):

```bash
curl -fsSL https://code.kimi.com/kimi-code/install.sh | bash
```

> Note: The older Python `kimi-cli` package on PyPI is archived and replaced by `@moonshot-ai/kimi-code`.

Run `kimi` once in a terminal to sign in, or provide `KIMI_API_KEY` in plugin settings.

## Protocol & Flags

- **Executable:** `kimi`
- **Protocol:** ACP JSON-RPC 2.0 over stdio via `kimi acp`
- **Version check:** `kimi --version`

## Icon

`icon.svg` and `icon-dark.svg` are adapted from `kimi-color.svg` in [`@lobehub/icons-static-svg`](https://github.com/lobehub/lobe-icons) (MIT license; vertically centered `viewBox` with explicit `#111111` / `#ffffff` letterform fills and `#1783FF` accent dot; Kimi trademark belongs to Moonshot AI).

## Verification Status

Verified against the npm registry (`@moonshot-ai/kimi-code@2.10.1`, exposing `bin.kimi`) and official Kimi Code CLI documentation; `kimi` was not installed on the verification machine, so runtime behavior is covered by mock subprocess tests.
