# @baocode/kernel-qwen-code

BaoCode kernel plugin for [Qwen Code](https://github.com/QwenLM/qwen-code) using the Agent Client Protocol (ACP).

## Installation

Install the Qwen Code CLI (requires Node.js 22+):

```bash
npm install -g @qwen-code/qwen-code
```

Then run `qwen` once in a terminal to sign in with Qwen OAuth, or configure your provider API key (such as `OPENAI_API_KEY` or `DASHSCOPE_API_KEY`).

## Protocol & Flags

- **Executable:** `qwen`
- **Protocol:** ACP JSON-RPC 2.0 over stdio via `qwen --acp`
- **Legacy option:** Set `useLegacyAcpFlag: true` in plugin settings to pass `--experimental-acp` on older releases.
- **Version check:** `qwen --version`

## Icon

`icon.svg` is from Iconify [`logos:qwen-icon`](https://api.iconify.design/logos/qwen-icon.svg) ([SVG Logos](https://github.com/gilbarbara/logos), CC0-1.0; centered square `viewBox`; Qwen trademark belongs to Alibaba Cloud).

## Verification Status

Verified against the npm registry (`@qwen-code/qwen-code@0.30.3`, exposing `bin.qwen`) and official Qwen Code documentation; `qwen` was not installed on the verification machine, so runtime behavior is covered by mock subprocess tests.
