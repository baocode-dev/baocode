# @baocode/kernel-gemini

BaoCode kernel plugin for **Google Gemini CLI**, communicating over the Agent Client Protocol (ACP) via `stdio`.

## CLI details

- **Binary:** `gemini`
- **Launch command:** `gemini --acp` (or `gemini --experimental-acp` when `useLegacyAcpFlag` is enabled for older releases)
- **Install:**
  - npm: `npm install -g @google/gemini-cli`
  - Homebrew: `brew install gemini-cli`
- **Authentication:** Run `gemini` interactively to sign in with Google, or set **Gemini API key** in Customize → Plugins (passed via `GEMINI_API_KEY`, stored in `SecretStore` only).
- **Homepage:** https://github.com/google-gemini/gemini-cli
- **Icon:** `icon.svg` is from Iconify [`thesvg-color:gemini-cli`](https://api.iconify.design/thesvg-color/gemini-cli.svg) ([theSVG](https://github.com/glincker/thesvg), MIT license; Gemini trademark belongs to Google).

## Configuration

| Key | Type | Secret | Description |
| --- | --- | --- | --- |
| `binaryPath` | string | no | Custom path to `gemini` (defaults to `PATH` lookup). |
| `apiKey` | string | yes | Optional `GEMINI_API_KEY` value. |
| `useLegacyAcpFlag` | boolean | no | Pass `--experimental-acp` instead of `--acp`. |
| `extraArgs` | string | no | Additional shell-quoted arguments appended to `gemini`. |

## Verification status

- **Verified via documentation + mock tests** (the `gemini` CLI binary was not installed on the verification machine).
- Confirmed from official `google-gemini/gemini-cli` and ACP docs (2026): executable `gemini`, ACP flag `--acp` (legacy `--experimental-acp`), npm package `@google/gemini-cli`, Homebrew formula `gemini-cli`, and `GEMINI_API_KEY` environment variable.
