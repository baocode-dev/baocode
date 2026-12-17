# @baocode/kernel-mistral-vibe

BaoCode kernel plugin for [Mistral Vibe](https://github.com/mistralai/mistral-vibe) using the bundled `vibe-acp` Agent Client Protocol server.

## Installation

Install with `uv` (Python 3.12+; 3.14 recommended):

```bash
uv tool install --python 3.14 mistral-vibe
```

Or use the bootstrap script (macOS / Linux):

```bash
curl -LsSf https://mistral.ai/vibe/install.sh | bash
```

Ensure `~/.local/bin` (or `~/.mistral/bin`) is on `PATH`, then run `vibe` once to sign in or set `MISTRAL_API_KEY` in plugin settings.

## Protocol & Flags

- **Executable:** `vibe-acp` (dedicated ACP entrypoint shipped alongside `vibe`)
- **Protocol:** ACP JSON-RPC 2.0 over stdio (no subcommand required)
- **Environment:** `MISTRAL_API_KEY` (from secret `apiKey`)
- **Version check:** `vibe-acp --version`

## Icon

`icon.svg` is from Iconify [`thesvg-color:mistral`](https://api.iconify.design/thesvg-color/mistral.svg) ([theSVG](https://github.com/glincker/thesvg), MIT license; `gold` normalized to `#ffd700`; Mistral trademark belongs to Mistral AI).

## Verification Status

Verified against `mistralai/mistral-vibe` `main` `pyproject.toml` (`[project.scripts]` declares `vibe`, `vibe-acp = "vibe.acp.entrypoint:main"`, and `vibe-app-server`) and official Mistral documentation; `vibe-acp` was not installed on the verification machine, so runtime behavior is covered by mock subprocess tests.
