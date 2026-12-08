# Antigravity native swarm

A `/swarm` conversation now has a native BaoCode pane containing Overview,
Board, Members and Graph. The coordinator and workers still run in Antigravity;
BaoCode reads the same append-only board, roster, plan and worker transcripts
that its existing native subagent view uses.

## Using it

1. Select an Antigravity model and send `/swarm` followed by the task.
2. A newly reported swarm opens its side-panel section once. **Open swarm**
   above the composer and the side-panel rail reopen it. In an embedded chat,
   the entry opens a dialog instead.
3. Overview groups work by the coordinator's plan. Board and Members are
   searchable. A member's open action uses the existing worker conversation;
   it does not start another model call.
4. Graph switches between a honeycomb of task groups and directed board
   mentions. Step or play through actual board posts, expand `@all`, or hide
   inactive members. Seeking pauses live following; Latest resumes it.

The pane updates from `ChatSession.swarm`. It requires no additional narrator
model or separate polling process. Existing narrator data remains compatible.

## Worker models, modes and context

BaoCode supplies a bounded orchestration policy to the native coordinator on
`/swarm`. It asks the coordinator to query native model availability and quota,
choose suitable worker models, respect explicit user constraints, and report
only settings confirmed by native status. Native `swarm add` / `swarm model`
perform the changes. Tool notifications are never rewritten to pretend a
worker setting was applied.

Workers are reused by name for later rounds. New helpers may fork an existing
member's context when the installed native tool supports it. Parentage and fork
source are separate: a worker can report to one parent while borrowing another
member's context. The UI shows model, parent, fork source, mode and effort only
when the native roster reports them.

A native CLI without per-worker mode/effort controls cannot acquire them through
this UI. The policy keeps the conversation's permission mode and asks the
coordinator to use only advertised worker options. It does not enable bypass or
approve-all.

The policy is sent once per native session, then reused through conversation
history; explicit `/swarm`, a restart, or compaction refreshes it. This avoids
repeating the policy on ordinary continuation messages. Provider prompt-cache
hits are not guaranteed. The Members cache figure counts only cache-read tokens
reported in loaded steps; it is not a whole-session cache measurement.

## Completion and replay

`plan.tasks` maps worker names to descriptions; `plan.threads[].tasks` lists
worker names. An outcome is accepted only from that worker's own `[done]` or
`[stall]` prefix post. Quoted markers and auxiliary reports do not complete a
task. A stopped or killed worker is not automatically successful.

Launch briefs address their recipients at the start of the post. A direct
follow-up from the coordinator or a roster-reported parent reopens work until
the worker reports again. Mentions in another brief's body do not reset it.
Each worker is counted once, with ungrouped workers under Other; a missing plan
falls back to the worker roster.

Replay limits outcome and mention evidence to the selected board sequence.
Playback advances by actual posts, including when sequence numbers have gaps,
and stops when the pane is hidden or reduced motion is requested. The current
plan groups and roster are not a complete historical lifecycle log; current
worker status/activity is omitted from historical detail views.

## Reproducible validation

Run only the relevant tests (the repository's full suite is intentionally
avoided):

```sh
flutter test --no-pub --concurrency=1 \
  test/swarm_presentation_test.dart \
  test/swarm/swarm_timeline_test.dart \
  test/swarm/swarm_export_test.dart \
  test/swarm_pane_test.dart \
  test/swarm_graph_view_test.dart \
  test/chat/swarm_pane_integration_test.dart \
  test/swarm/agy_swarm_policy_test.dart \
  test/swarm/swarm_model_test.dart \
  test/kernel/agy_transport_test.dart \
  test/chat/swarm_worker_composer_test.dart
```

The native application screenshot driver launches the full `BaoCodeApp` with
an isolated temporary data directory and scripted fixture sessions. It clicks
through the four tabs, graph modes and playback using pointer events and writes
PNG images plus `result.json`. These screenshots show the actual application
with **demo data, not live model output**.

```sh
flutter run -d windows -t tool/swarm_smoke.dart \
  --dart-define=SWARM_SHOTS_DIR=build/artifacts/antigravity-swarm/screenshots
```

Set `SWARM_LOCALES=zh,en` to capture both languages; Chinese and both light/dark
themes are the default. The driver records Flutter errors and fails rather
than treating a blank screenshot or render overflow as success.

The real Antigravity test is opt-in, makes model calls, and needs a signed-in
CLI. It creates a temporary workspace and brain directory, allows coordination
and fixture reads, and keeps ordinary permission checks. It checks distinct
worker conversations, board replies, multi-round reuse and a helper created
by a worker with native fork. It inspects the worker's own structured tool
records because nested calls are not all mirrored on the coordinator ACP stream.

```sh
REAL_AGY_SWARM_TEST=1 \
AGY_EXECUTABLE=/path/to/agy \
AGY_SWARM_MODEL=<available-native-model> \
flutter test --no-pub test/swarm/swarm_model_test.dart \
  --plain-name 'Real agy acp'
```

## Windows native build note

The `bao_iroh` dependency requires real Rust/MSVC compilation. On deeply nested
worktree paths, MASM may fail with A1009; a shell without Visual Studio's
include/library environment may also fail compiler detection. Building the
unchanged crate with its pinned Rust toolchain in a short temporary target
directory and putting the resulting DLL in the hook's documented
`packages/bao_iroh/build/prebuilt/x86_64-pc-windows-msvc/` directory uses the same
prebuilt mechanism as CI. No stub or native-build bypass is needed. Build outputs
and environment-specific dependency lock churn should not be committed.

## Review material

Implementation baseline: `4669319f`, on branch `feat/antigravity-swarm`.
Test results and screenshots are recorded in the accompanying validation report
once the runs complete. No remote publication is required to review the local
branch. Upstream currently documents that public PRs are closed; the changes
and examples can still be reviewed locally or on a fork.
