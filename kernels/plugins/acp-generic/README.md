# @baocode/kernel-acp-generic

Generic BaoCode kernel plugin for running **any Agent Client Protocol (ACP)** CLI over `stdio`.

## Setup

Open **Customize → Plugins → Custom ACP** and configure:

| Key | Type | Required | Description |
| --- | --- | --- | --- |
| `command` | string | yes | Executable name on `PATH` or absolute path to an ACP-compatible CLI. |
| `args` | string | no | Optional shell-quoted arguments (for example `acp` or `--acp --stdio`). |
| `envJson` | string | no | Optional JSON object of string environment variables (e.g. `{"FOO":"bar"}`). |

Example:
- `command`: `my-acp-agent`
- `args`: `--acp --stdio`
- `envJson`: `{"LOG_LEVEL":"info"}`

## Notes

- There is no fixed `baocode.cli.binary` because the user supplies the executable at runtime.
- Do not store sensitive API keys in `envJson` if you share `settings.json`; prefer logging in through the target CLI or setting environment variables in your shell/keychain.
- `icon.svg` is from Iconify [`fluent-color:puzzle-piece-24`](https://api.iconify.design/fluent-color/puzzle-piece-24.svg) ([Fluent UI System Icons](https://github.com/microsoft/fluentui-system-icons), MIT license).
- Homepage: https://agentclientprotocol.com

## Verification status

- **Generic adapter — verified via mock ACP subprocess tests** (empty `command` health error, invalid `envJson` handling, missing binary, argument splitting, custom env propagation, and full turn execution).
