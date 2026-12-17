# @baocode/kernel-kilocode

BaoCode kernel plugin for [Kilo Code](https://kilo.ai) (`@kilocode/cli`) using the Agent Client Protocol (ACP).

## Installation

Install the Kilo Code CLI globally via npm:

```bash
npm install -g @kilocode/cli
```

Then run `kilo` in a terminal to sign in or configure your providers in `kilo.jsonc`.

## Protocol & Flags

- **Executable:** `kilo` (also falls back to the `kilocode` alias published by `@kilocode/cli`)
- **Protocol:** ACP JSON-RPC 2.0 over stdio via `kilo acp` (subcommand, not `--acp`)
- **Version check:** `kilo --version`

## Icon

`icon.svg` and `icon-dark.svg` are from Iconify [`thesvg-color:kilo-code-light`](https://api.iconify.design/thesvg-color/kilo-code-light.svg) and [`thesvg-color:kilo-code-dark`](https://api.iconify.design/thesvg-color/kilo-code-dark.svg) ([theSVG](https://github.com/glincker/thesvg), MIT license; Kilo Code trademark belongs to Kilo Code).

## Verification Status

Verified against the npm registry (`@kilocode/cli@7.9.0`, exposing `bin.kilo` and `bin.kilocode`) and official Kilo Code documentation (`https://github.com/Kilo-Org/kilocode`); `kilo` was not installed on the verification machine, so runtime behavior is covered by mock subprocess tests.
