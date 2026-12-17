# @baocode/kernel-copilot

BaoCode kernel plugin for **GitHub Copilot CLI**, communicating over the Agent Client Protocol (ACP) via `stdio`.

## CLI details

- **Binary:** `copilot`
- **Launch command:** `copilot --acp --stdio`
- **Install:**
  - npm: `npm install -g @github/copilot` (requires Node.js 22+)
  - Homebrew: `brew install --cask copilot-cli`
  - WinGet: `winget install GitHub.Copilot`
- **Authentication:** Run `copilot` interactively and use `/login` (or authenticate via `gh auth login`), or provide **GitHub token** in Customize → Plugins (passed via `COPILOT_GITHUB_TOKEN`, stored in `SecretStore` only).
- **Homepage:** https://github.com/github/copilot-cli
- **Icon:** `icon.svg` and `icon-dark.svg` are from Iconify [`thesvg-color:github-copilot-light`](https://api.iconify.design/thesvg-color/github-copilot-light.svg) and [`thesvg-color:github-copilot-dark`](https://api.iconify.design/thesvg-color/github-copilot-dark.svg) ([theSVG](https://github.com/glincker/thesvg), MIT license; GitHub Copilot trademark belongs to GitHub).

## Configuration

| Key | Type | Secret | Description |
| --- | --- | --- | --- |
| `binaryPath` | string | no | Custom path to `copilot` (defaults to `PATH` lookup). |
| `token` | string | yes | Optional `COPILOT_GITHUB_TOKEN` value. |
| `extraArgs` | string | no | Additional shell-quoted arguments appended after `copilot --acp --stdio`. |

## Verification status

- **Verified via documentation + mock tests** (the `copilot` CLI binary was not installed on the verification machine).
- Confirmed from official GitHub Copilot CLI and ACP docs (2026): executable `copilot`, ACP flags `--acp --stdio`, npm package `@github/copilot`, Homebrew cask `copilot-cli`, WinGet `GitHub.Copilot`, `/login`, and `COPILOT_GITHUB_TOKEN`.
