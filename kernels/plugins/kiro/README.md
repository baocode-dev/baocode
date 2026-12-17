# @baocode/kernel-kiro

BaoCode kernel plugin for **Kiro CLI**, communicating over the Agent Client Protocol (ACP) via `stdio`.

## CLI details

- **Binary:** `kiro-cli`
- **Launch command:** `kiro-cli acp`
- **Install:** `curl -fsSL https://cli.kiro.dev/install | bash`
- **Authentication:** Run `kiro-cli login` in a terminal to sign in with GitHub, Google, AWS Builder ID, or SSO.
- **Homepage:** https://kiro.dev
- **Icon:** `icon.svg` is from Iconify [`thesvg-color:kiro`](https://api.iconify.design/thesvg-color/kiro.svg) ([theSVG](https://github.com/glincker/thesvg), MIT license; Kiro trademark belongs to Amazon Web Services).

## Configuration

| Key | Type | Secret | Description |
| --- | --- | --- | --- |
| `binaryPath` | string | no | Custom path to `kiro-cli` (defaults to `PATH` lookup). |
| `extraArgs` | string | no | Additional shell-quoted arguments appended after `kiro-cli acp` (for example `--agent-engine=v3`). |

## Verification status

- **Verified via documentation + mock tests** (the `kiro-cli` binary was not installed on the verification machine).
- Confirmed from official `kiro.dev` and ACP docs (2026): executable `kiro-cli`, ACP subcommand `kiro-cli acp`, install script `https://cli.kiro.dev/install`, and `kiro-cli login`.
