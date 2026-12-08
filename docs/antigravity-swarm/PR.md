# feat(antigravity): native swarm workspace, indexed replay and context provenance

Antigravity swarm activity previously appeared only as subagent cards. The
conversation now opens a Swarm side panel with outcome-grouped Overview,
searchable Markdown Board, current/exited Members, and Honeycomb/Mentions replay.
Each bee opens its existing worker conversation. Timeline controls support
actual post sequences, speed, timestamp pacing, filters and cancellable GIF
export in both themes.

The native coordinator discovers available models and assigns workers within
current permissions. Follow-up rounds reuse worker conversations; helpers can
fork warm native context. `added_by` establishes parentage, while structured
creator tool records establish fork provenance. Model usage prefers the applied
model. Exact inherited source-call fingerprints prevent counting copied history
again without dropping new child calls. Fingerprints retain fixed-size digests,
not large tool arguments.

`SwarmTimeline` indexes member events and mention edges, caches at most 24 frames,
and handles JSON-recreated snapshots and metadata-only updates. In the checked
10k-post/32-worker benchmark, 200 frames improve from 3549.625 ms to 387.983 ms
including index construction, with equal task/edge counts. Appending ten posts
processes only those ten. This is a synthetic measurement, not a model-speed claim.

Validation and materials:

- [Validation record](../antigravity-swarm-validation.md) and [architecture/references](../antigravity-swarm-design.md).
- Related unit/widget/transport tests only; no full suite run.
- Actual Windows `BaoCodeApp` smoke clicks the four tabs, graph modes and playback; captures both themes and a decoded 12-frame GIF using explicit demo data.
- Real Antigravity 1.5.25 smoke verifies three independent worker conversations, two-round reuse, a worker-created helper, and native fork; [evidence](evidence/native-smoke.json).
- [Overview](screenshots/zh-dark-01-overview-pane.png), [Board](screenshots/zh-dark-02-board-pane.png), [Members](screenshots/zh-dark-03-members-pane.png), [Honeycomb](screenshots/zh-dark-04-graph-plan-pane.png), [Mentions](screenshots/zh-dark-05-graph-mentions-pane.png), [light theme](screenshots/zh-light-01-overview-pane.png), [animated replay](screenshots/zh-dark-replay.gif).

Per-worker mode/effort settings are only reported when the installed CLI exposes
them. The native smoke's roster did not expose independent worker mode fields;
no unsupported mode application or provider cache-hit guarantee is claimed.

This text is prepared for local/fork review. The upstream contribution policy
currently closes public PRs; no remote PR was created by this work.
