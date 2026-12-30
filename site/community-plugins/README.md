# BaoCode Community Plugins Registry

This directory hosts the community-maintained plugin catalog surfaced in BaoCode's **Plugins** page (`https://baocode.dev/community-plugins/index.json`, with automatic fallback to `https://raw.githubusercontent.com/baocode-dev/baocode/main/site/community-plugins/index.json`).

Changes merged to `main` go live on `baocode.dev` within minutes — no BaoCode app release is required.

## Submitting or Updating a Community Plugin (PR Guide)

Open a pull request against `baocode-dev/baocode` touching only files under `site/community-plugins/`:

1. **Add or update an entry in `site/community-plugins/index.json`** inside `plugins`.
2. **Add an icon under `site/community-plugins/icons/<id>.svg`** (or `.png`, ≤ 64 KB; add `<id>-dark.svg` if needed for dark theme contrast). Prefer colorful product SVGs from [Iconify](https://icon-sets.iconify.design).
3. **Add Markdown documentation under `site/community-plugins/docs/`** (e.g. `<id>.en.md` and `<id>.zh.md`, ≤ 256 KB each). BaoCode renders this Markdown directly inside the plugin detail view.
4. **(Optional) Feedback & comments thread**: Maintainers link a `feedbackIssue` (`baocode-dev/baocode#<number>` or your plugin repo's issue) so users can leave comments and plugin authors can reply directly via GitHub authentication.

## Entry Schema

| Field | Required | Rules |
| --- | --- | --- |
| `id` | Yes | `^[a-z0-9][a-z0-9-]{0,62}$`, must match `baocode.id` in your plugin's `package.json`, cannot collide with `claude-code` or official bundled plugins. |
| `name` | Yes | npm/package name (e.g. `baocode-plugin-workbuddy`). |
| `label` | Yes | Plain string or `{ "en": "...", "zh": "...", "vi": "..." }`. |
| `description` | Yes | Short one-line summary (plain string or localized map). |
| `author` | Yes | GitHub username of the primary maintainer (used to display the **Author** badge on replies). |
| `authorUrl` | No | `https://` profile URL. |
| `repository` | Yes | Public `https://` repository URL. |
| `source` | Yes | Public install spec accepted by BaoCode: `github:<owner>/<repo>[/<subdir>][#<ref>]` or `npm:<pkg>`. Local `file:` and `bundled:` sources are rejected. |
| `version` | Yes | Current semver version (e.g. `0.1.0`). Bumping this triggers the update badge for installed users. |
| `platforms` | No | Subset of `["macos", "windows", "linux"]`. Omit for all desktop platforms. |
| `icon` | No | `{ "svg": "icons/<id>.svg", "svgDark": "icons/<id>-dark.svg" }` or `{ "image": "icons/<id>.png" }`. Relative path under `site/community-plugins/` only. |
| `readme` | No | Plain relative path (`"docs/<id>.md"`) or locale map (`{ "en": "docs/<id>.en.md", "zh": "docs/<id>.zh.md" }`). |
| `feedbackIssue` | No | `{ "owner": "...", "repo": "...", "number": 123 }` pointing to a public GitHub issue for comments & replies. |
| `capabilities` | No | Declared `KernelCapability` names implemented by the plugin. |
| `tags` | No | Search keywords. |

## Review & Safety Policy

- Community plugins are third-party code and always require explicit user trust confirmation before installation in BaoCode.
- Submissions must be open source, pass `plugin_validate`, avoid hidden telemetry/credential exfiltration, and keep all icon/doc files self-contained inside `site/community-plugins/`.
- Maintainers may remove listings that become unmaintained, broken, or unsafe.
