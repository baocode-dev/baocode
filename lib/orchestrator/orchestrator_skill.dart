import 'dart:convert';

/// Built-in skill and MCP server instructions for BaoCode's Orchestrator v2
/// (`.scheduler` + `session_*` + `board_write` + `orchestrator_mark`).
///
/// Installed under `<config>/skills/baocode-orchestrator/SKILL.md` on desktop
/// while [marker] remains present.
abstract final class OrchestratorSkill {
  static const name = 'baocode-orchestrator';

  static const feature = 'orchestrator';

  /// Marker indicating BaoCode manages this skill; delete it to preserve manual edits.
  static const marker =
      '<!-- Written by BaoCode, which keeps it up to date. '
      'Delete this line to keep your own changes. -->';

  /// Whether [existing] should be overwritten with [text].
  static bool stale(String? existing, String text) =>
      existing == null || (existing.contains(marker) && existing != text);

  /// Concise server instructions injected via `ClaudeSdkTools.instructFor`.
  static const String serverInstructions =
      'BaoCode Orchestrator v2 (`.scheduler` + `session_*` + `board_write` + '
      '`orchestrator_mark`): '
      '(1) In `idle` phase, inspect the repo as needed and use native `Write` '
      'to create the allocated `<schedulerPath>` JSON (`fallback: "auto"`, NO '
      'per-role `permission` field, using only locally available agents/models); '
      'in `drafting` phase, use native `Edit` for incremental updates and do '
      'NOT call `session_new` before the user confirms; '
      '(2) once confirmed (`running`), dispatch workers via `session_new` '
      '(passing `role`, `agent`, `model`, `effort`, `files_owned`, `worktree`) '
      'and collaborate P2P via `session_send` using readable short names (never '
      'raw UUIDs); '
      '(3) EVERY member (coordinator & workers) MUST record key interface '
      'agreements, progress, review findings, and risks to the shared '
      'consensus board (`<boardPath>`) via `board_write`; '
      '(4) workers run in an unattended full-permission background environment '
      'and must never ask the user questions, merge branches, or finalize the '
      'run; '
      '(5) wrap-up is strictly coordinator-only: record review outcomes via '
      '`orchestrator_mark(review_updates: ...)`, merge verified branches via '
      '`session_merge`, and close the run with `orchestrator_mark(complete: true)` '
      'once all open gates are cleared.';

  static String text() {
    const description =
        'Coordinate cross-agent teams in BaoCode using `.scheduler` JSON files, '
        'native SessionTools (`session_new`, `session_send`, `session_read`, '
        '`session_changes`, `session_merge`), shared consensus board '
        '(`board_write`), and coordinator review/completion gates '
        '(`orchestrator_mark`).';
    return '''
---
name: $name
description: ${jsonEncode(description)}
---
$marker

# BaoCode Cross-Agent Orchestrator v2

BaoCode Orchestrator v2 uses a native `.scheduler` JSON file paired with a mutex-protected `.board.md` shared consensus board, native `SessionTools` for cross-kernel spawning and P2P messaging, and two slim orchestrator MCP tools: `board_write` and `orchestrator_mark`.

## 1. Drafting the `.scheduler` File (`idle` → `drafting`)

1. **Inspect & write (`idle`)**: Read the repository as needed, then use native `Write` to create the allocated `<schedulerPath>` JSON using only locally available agents/models listed in your reminder:
   - Top-level `fallback` is always `"auto"` (rate-limit failover is handled automatically by BaoCode).
   - Do **NOT** include a per-role `permission` field (workers run unattended with full permissions; `verify` roles follow a read-only behavioral constraint).
   - Each role defines `id`, `name`, `stage` (`build` | `verify`), `agent`, `model`, optional `effort`, `count` (`fixed_1` | `up_to_2` | `up_to_3` | `up_to_4`), and `duty`.
   - `rules` defines `review_gate`, `isolate_branch`, and `max_rejects`.
2. **Incremental updates (`drafting`)**: Use native `Edit` on `<schedulerPath>` for tweaks instead of rewriting the full file. Respect any `[画布修改]` diffs made by the user on the interactive canvas.
3. **Wait for confirmation**: Never call `session_new` or edit repository source files before the user confirms the scheduler (or `autoConfirm` triggers).

## 2. Live Execution (`running`)

1. **Spawn with `session_new`**: Once confirmed, spawn roles via `session_new` with `role`, `text`, optional `agent`, `model`, `effort`, disjoint `files_owned` (for parallel writers), and optional `worktree` branch name (isolated worktrees are created automatically for `build` roles when `isolate_branch` is enabled). BaoCode allocates readable short names (`后端`, `前端`, `前端-2`).
2. **P2P messaging via `session_send`**: All members (`指挥官` + every worker) may message each other directly by readable short name — never guess or expose raw UUIDs.
3. **Mandatory consensus board (`board_write`)**: Every member MUST call `board_write(content, section)` to record interface contracts, progress milestones, verification findings, and risks into `<boardPath>`.
4. **Unattended background workers**: Workers operate in an unattended, silent full-permission environment. Never ask the user questions or pause for confirmation — message peers/coordinator and write to the consensus board instead.
5. **Verify roles (`stage: "verify"`)**: Read-only behavioral verification — never modify business source files; run tests/checks and report concrete `file:line` findings.

## 3. Coordinator-Only Wrap-Up (`completed`)

Only the main coordinator may merge branches and close the orchestration:
1. Record verification results via `orchestrator_mark(review_updates: [{target, status: "passed"|"rejected", note}])`.
2. Merge verified worktree branches via `session_merge(session: "<shortName>")`.
3. Once all `Open Gates Before Complete` are clear, call `orchestrator_mark(complete: true, delivery: {headline, highlights, tests_passed, tests_total})` and present the final summary to the user.
''';
  }
}
