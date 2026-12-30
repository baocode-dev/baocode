# BaoCode Community Plugins Registry

This directory hosts the community-maintained plugin catalog surfaced in BaoCode's **Plugins** page (`https://baocode.dev/community-plugins/index.json`, with automatic fallback to `https://raw.githubusercontent.com/baocode-dev/baocode/main/site/community-plugins/index.json`).

Changes merged to `main` go live on `baocode.dev` within minutes — no BaoCode app release is required.

## Immutable Commit Pinning (Required)

Every community plugin entry **must** be pinned to a full 40-character lowercase hex Git commit SHA:

- `"commit"` must match `^[0-9a-f]{40}$`.
- `"source"` must be `github:<owner>/<repo>[/<subdir>]#<commit>`, with the exact same 40-character commit SHA and the same `<owner>/<repo>` as `"repository"`.
- Floating branch refs (e.g. `#main`), mutable tags (e.g. `#v1.0.0`), unpinned specs, `file:`, `bundled:`, and `npm:` specs are rejected by CI.

## Submitting or Updating a Community Plugin (PR Guide)

Open a pull request against `baocode-dev/baocode` (`main` branch) touching only files under `site/community-plugins/`:

1. **Add or update an entry in `site/community-plugins/index.json`** inside `plugins` (`version`, `commit`, `source`, and any metadata updates).
2. **Add or update an icon under `site/community-plugins/icons/`** named `<id>.svg` / `<id>-dark.svg` / `<id>/...` (or `.png`/`.webp`/`.jpg`/`.jpeg`, ≤ 64 KB). Assets cannot be shared across plugins. SVGs must not contain scripts, `<foreignObject>`, `<iframe`/`<object`/`<embed`/`<animate`/`<set>`, `data:` URIs, external `http(s):` links/`url(...)`, `<?xml-stylesheet`, `@import`, or bidi control characters. Prefer colorful product SVGs from [Iconify](https://icon-sets.iconify.design).
3. **Add or update Markdown documentation under `site/community-plugins/docs/`** named `<id>.md`, `<id>-*.md`, or `<id>/*.md` (e.g. `<id>.en.md` and `<id>.zh.md`, ≤ 256 KB each). BaoCode renders this Markdown directly inside the plugin detail view.
4. **(Optional) Feedback & comments thread**: Maintainers link a `feedbackIssue` pointing to either `baocode-dev/baocode#<number>` or your plugin's own `repository` so users can leave comments and plugin authors can reply directly via GitHub authentication.

## Automated Verification & Auto-Merge CI

When a PR targets `main` and touches `site/community-plugins/`, `.github/workflows/community_plugins_ci.yml` runs strictly on trusted `main` (`persist-credentials: false`; untrusted PR code is never checked out):

1. Verifies `pr.base.ref === "main"`, `pr.base.repo`, and PR file list integrity (TOCTOU `head.sha`/`base.sha` and `changed_files` match).
2. Fetches the pinned commit tarball from `codeload.github.com` (redirect-allowlisted, max 3 hops, never executes code or runs `npm install`), rejects symlinks/hardlinks/special tar flags/duplicate paths, verifies `package.json` (`baocode.type === "kernel"`, matching `baocode.id`, `name`, and `version`), rejects `preinstall`/`install`/`postinstall`/`preprepare`/`prepare`/`postprepare` scripts, `binding.gyp`, executable binaries, NUL bytes in source files, `workspace:*`/unpinned/local dependency specs, and bidi control characters.
3. Runs an AI diff security review (with strict prompt-injection isolation and `redirect: "error"`) covering the normalized `index.json` field diff, changed `docs/*.md` / `icons/*.svg` diffs, and exact tarball tree-to-tree diff inside `subdir`. Any context truncation fails closed to manual review.
4. **Auto-merge (squash)**: When an **already-listed plugin's registered `author`** submits a PR against `main` updating only their own plugin entry and its owned `icons/` / `docs/` files (no `id`/`author`/`repository`/`subdir` tampering), all static + remote checks pass with zero truncation, and AI review returns `approve` with no P0/P1 findings, CI automatically squash-merges the PR (pinned to `head.sha`). Changes go live on `baocode.dev` within minutes and show an update badge to installed users.

New plugin submissions, removals, changes to `id`/`author`/`repository`/`subdir`, PRs touching files outside `site/community-plugins/` or unrelated/other plugins' assets, truncated review contexts, or PRs without an AI `approve` verdict always wait for maintainer review.

## Entry Schema

| Field | Required | Rules |
| --- | --- | --- |
| `id` | Yes | `^[a-z0-9][a-z0-9-]{0,62}$`, must match `baocode.id` in your plugin's `package.json`, cannot collide with `claude-code`, `codex`, or `antigravity`. |
| `name` | Yes | Package name (e.g. `baocode-plugin-workbuddy`), matching `package.json`'s `name`. |
| `label` | Yes | Plain string or `{ "en": "...", "zh": "...", "vi": "..." }`. |
| `description` | Yes | Short one-line summary (plain string or localized map). |
| `author` | Yes | GitHub username of the primary maintainer (used for **Author** badges and auto-merge ownership checks). |
| `authorUrl` | No | `https://` profile URL. |
| `repository` | Yes | Public `https://github.com/<owner>/<repo>` URL. |
| `commit` | Yes | Full 40-character lowercase hex Git commit SHA (`^[0-9a-f]{40}$`). |
| `source` | Yes | Pinned GitHub spec: `github:<owner>/<repo>[/<subdir>]#<commit>`. Must match `commit` and `repository`. |
| `version` | Yes | Current semver version (e.g. `0.1.0`), matching `package.json` at the pinned commit. Bumping this triggers the update badge for installed users. |
| `platforms` | No | Subset of `["macos", "windows", "linux"]`. Omit for all desktop platforms. |
| `protocolMode` | No | `"events"` (default) or `"claude-stream"`. |
| `supportsRemote` | No | Boolean indicating remote host support. |
| `icon` | No | `{ "svg": "icons/<id>.svg", "svgDark": "icons/<id>-dark.svg", "image": "icons/<id>.png", "imageDark": "icons/<id>-dark.png" }`. Unique relative path under `icons/` prefixed with `<id>.`/`<id>-`/`<id>/`, ≤ 64 KB. |
| `readme` | No | Plain relative `.md` path (`"docs/<id>.md"`) or locale map (`{ "en": "docs/<id>.en.md", "zh": "docs/<id>.zh.md" }`). Unique relative path under `docs/` prefixed with `<id>.`/`<id>-`/`<id>/`, ≤ 256 KB. |
| `feedbackIssue` | No | `{ "owner": "...", "repo": "...", "number": 123 }` pointing to `baocode-dev/baocode` or the plugin's own `repository`. |
| `capabilities` | No | Array of valid `KernelCapability` names implemented by the plugin. |
| `tags` | No | Array of non-empty search keywords. |

## Review & Safety Policy

- Community plugins are third-party code and always require explicit user trust confirmation before installation in BaoCode.
- Submissions must be open source, pass `plugin_validate` and pinned-tarball static + AI security review, avoid hidden telemetry/credential exfiltration, and keep all icon/doc files self-contained inside `site/community-plugins/`.
- Maintainers may remove listings that become unmaintained, broken, or unsafe.
