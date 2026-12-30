# BaoCode Community Plugins Registry

This directory hosts the community-maintained plugin catalog surfaced in BaoCode's **Plugins** page (`https://baocode.dev/community-plugins/index.json`, with automatic fallback to `https://raw.githubusercontent.com/baocode-dev/baocode/main/site/community-plugins/index.json`).

Changes merged to `main` go live on `baocode.dev` within minutes — no BaoCode app release is required.

## Immutable Commit Pinning (Required)

Every community plugin entry **must** be pinned to a full 40-character lowercase hex Git commit SHA:

- `"commit"` must match `^[0-9a-f]{40}$`.
- `"source"` must be `github:<owner>/<repo>[/<subdir>]#<commit>`, with the exact same 40-character commit SHA and the same `<owner>/<repo>` as `"repository"`.
- Floating branch refs (e.g. `#main`), mutable tags (e.g. `#v1.0.0`), unpinned specs, `file:`, `bundled:`, and `npm:` specs are rejected by CI.

## Submitting or Updating a Community Plugin (PR Guide)

Open a pull request against `baocode-dev/baocode` touching only files under `site/community-plugins/`:

1. **Add or update an entry in `site/community-plugins/index.json`** inside `plugins` (`version`, `commit`, `source`, and any metadata updates).
2. **Add or update an icon under `site/community-plugins/icons/<id>.svg`** (or `.png`/`.webp`/`.jpg`, ≤ 64 KB; add `<id>-dark.svg` if needed for dark theme contrast). SVGs must not contain `<foreignObject>`, `data:image/`, or executable scripts. Prefer colorful product SVGs from [Iconify](https://icon-sets.iconify.design).
3. **Add or update Markdown documentation under `site/community-plugins/docs/`** (e.g. `<id>.en.md` and `<id>.zh.md`, ≤ 256 KB each). BaoCode renders this Markdown directly inside the plugin detail view.
4. **(Optional) Feedback & comments thread**: Maintainers link a `feedbackIssue` (`baocode-dev/baocode#<number>` or your plugin repo's issue) so users can leave comments and plugin authors can reply directly via GitHub authentication.

## Automated Verification & Auto-Merge CI

When a PR touches `site/community-plugins/`, `.github/workflows/community_plugins_ci.yml` runs on trusted `main` (untrusted PR code is never checked out):

1. Fetches the pinned commit tarball from `codeload.github.com` (never executes code or runs `npm install`), verifies `package.json` (`baocode.type === "kernel"`, matching `baocode.id` and `version`), rejects `preinstall`/`install`/`postinstall` scripts and `workspace:*` dependencies, and scans for Trojan Source bidi control characters and un-auditable large binary blobs.
2. Runs an AI diff security review (with strict prompt-injection isolation) covering hidden network egress, credential/env/keychain access, command injection/path traversal, Trojan Source/obfuscated payloads, weakened security boundaries, mismatched capabilities, and misleading/breaking version changes.
3. **Auto-merge (squash)**: When an **already-listed plugin's registered `author`** submits a PR that updates only their own plugin entry and its referenced `icons/` / `docs/` files under `site/community-plugins/`, all static + remote checks pass, and AI review returns `approve` with no P0/P1 findings, CI automatically squash-merges the PR (pinned to `head.sha`). Changes go live on `baocode.dev` within minutes and show an update badge to installed users.

New plugin submissions, removals, changes to `id`/`author`/`repository`, PRs touching files outside `site/community-plugins/` or unrelated plugin assets, or PRs without an AI `approve` verdict always wait for maintainer review.

## Entry Schema

| Field | Required | Rules |
| --- | --- | --- |
| `id` | Yes | `^[a-z0-9][a-z0-9-]{0,62}$`, must match `baocode.id` in your plugin's `package.json`, cannot collide with `claude-code`, `codex`, or `antigravity`. |
| `name` | Yes | Package name (e.g. `baocode-plugin-workbuddy`). |
| `label` | Yes | Plain string or `{ "en": "...", "zh": "...", "vi": "..." }`. |
| `description` | Yes | Short one-line summary (plain string or localized map). |
| `author` | Yes | GitHub username of the primary maintainer (used for **Author** badges and auto-merge ownership checks). |
| `authorUrl` | No | `https://` profile URL. |
| `repository` | Yes | Public `https://github.com/<owner>/<repo>` URL. |
| `commit` | Yes | Full 40-character lowercase hex Git commit SHA (`^[0-9a-f]{40}$`). |
| `source` | Yes | Pinned GitHub spec: `github:<owner>/<repo>[/<subdir>]#<commit>`. Must match `commit` and `repository`. |
| `version` | Yes | Current semver version (e.g. `0.1.0`), matching `package.json` at the pinned commit. Bumping this triggers the update badge for installed users. |
| `platforms` | No | Subset of `["macos", "windows", "linux"]`. Omit for all desktop platforms. |
| `icon` | No | `{ "svg": "icons/<id>.svg", "svgDark": "icons/<id>-dark.svg" }` or `{ "image": "icons/<id>.png" }`. Relative path under `icons/` only, ≤ 64 KB. |
| `readme` | No | Plain relative path (`"docs/<id>.md"`) or locale map (`{ "en": "docs/<id>.en.md", "zh": "docs/<id>.zh.md" }`). Relative path under `docs/` only, ≤ 256 KB. |
| `feedbackIssue` | No | `{ "owner": "...", "repo": "...", "number": 123 }` pointing to a public GitHub issue for comments & replies. |
| `capabilities` | No | Declared `KernelCapability` names implemented by the plugin. |
| `tags` | No | Search keywords. |

## Review & Safety Policy

- Community plugins are third-party code and always require explicit user trust confirmation before installation in BaoCode.
- Submissions must be open source, pass `plugin_validate` and pinned-tarball static + AI security review, avoid hidden telemetry/credential exfiltration, and keep all icon/doc files self-contained inside `site/community-plugins/`.
- Maintainers may remove listings that become unmaintained, broken, or unsafe.
