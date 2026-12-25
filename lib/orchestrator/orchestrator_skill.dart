import 'dart:convert';

/// Built-in skill and MCP server instructions for BaoCode's event-sourced
/// Orchestrator v3 (`session_new` + `board_post` + `board_read` +
/// `orchestrator_control` + `session_merge` + `session_models`).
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
      'BaoCode Orchestrator v3 (stateless event-sourced board — NO plan/confirm '
      'gate): '
      '(1) Handle simple or sequential tasks directly; spawn parallel workers '
      'with `session_new(name, text, files_owned?, worktree?, agent?, model?, '
      'effort?, fork?)` when independent slices genuinely benefit from parallel '
      'execution; '
      '(2) Omit `agent`/`model`/`effort` to automatically inherit the main '
      'conversation\'s current model and effort; if the user specifies another '
      'model/effort/adapter in chat, call `session_models` for exact multi-agent '
      'ids; '
      '(3) Coordinate through the append-only board: `board_post(text)` with '
      '`@name` / `@指挥官` / `@all` wakes waiting targets and `[done]` marks a '
      'task complete (immediately releasing `files_owned` locks; coordinator '
      'posting `[done]` without `@mentions` closes the board); '
      '`board_read(since?, limit?, status?)` inspects messages and live status; '
      '(4) Coordinator-only management: `orchestrator_control(action: '
      '"title"|"model"|"pause"|"resume"|"kill", ...)` names the board, '
      'hot-switches a worker\'s model/agent, pauses/resumes any member or the '
      'team (with optional steering `text`), or terminates a worker; '
      '`session_merge` merges worktree branches; '
      '(5) Workers run unattended with full permissions — never ask the user '
      'questions, spawn sub-workers, or merge branches.';

  static String text() {
    const description =
        'Coordinate cross-agent teams in BaoCode using the event-sourced board '
        '(`board_post`, `board_read`, `orchestrator_control`) alongside '
        'SessionTools (`session_new`, `session_models`, `session_merge`).';
    return '''
---
name: $name
description: ${jsonEncode(description)}
---
$marker

# BaoCode Orchestrator v3 (Event-Sourced Board)

BaoCode Orchestrator uses a lightweight, stateless-machine append-only event board (`.board.jsonl`) with zero confirmation gates.

## 1. Spawning Workers (`session_new`)

- **Do not over-orchestrate**: Answer straightforward or strictly sequential tasks directly. Spawn workers only when independent parallel slices help.
- **Zero confirmation gate**: Spawn immediately with `session_new(name, text, files_owned?, worktree?, agent?, model?, effort?, fork?)`.
- **Model & effort inheritance**: Omit `agent`, `model`, and `effort` to automatically inherit the coordinator's current main conversation model and effort. When the user explicitly asks for another model, effort, or adapter (`codex`, `antigravity`, custom provider), call `session_models` first to look up exact ids.
- **Ownership locks (`files_owned`)**: Pass disjoint `files_owned` paths/globs for parallel writers. Active write locks block conflicting spawns and runtime edits until the owning worker posts `[done]` or is killed.
- **Worktrees & forking**: Workers inherit the coordinator's working directory by default; pass `worktree: "<branch>"` only when branch isolation is desired, and `fork: true` to branch from the coordinator's conversation context.

## 2. Shared Message Board (`board_post` & `board_read`)

- **`board_post(text)`** (coordinator & all workers):
  - Appends a numbered `#seq` message to the board.
  - `@name`, `@worker` (matches numbered shards `worker-1`, `worker-2`), `@指挥官`/`@coordinator`, and `@all` wake sleeping targets without interrupting working ones.
  - Prefix `[done]` (e.g. `@指挥官 [done] Implemented auth & tests pass`) to finish your slice and immediately release your `files_owned` write lock.
  - When the coordinator posts `[done]` with no `@mentions`, the board closes cleanly.
- **`board_read(since?, limit?, status?)`** (coordinator & all workers):
  - Reads posts after `#since` (advancing your read cursor), or passes `status: true` for a live table of all members (`working` / `waiting` / `stopped` / `killed`, model, read/post cursors, worktree, `files_owned`, and any errors).

## 3. Coordinator-Only Controls

- **`orchestrator_control(action: "title", title)`**: Names the orchestration board.
- **`orchestrator_control(action: "model", session, agent?, model?, effort?)`**: Switches a worker's model/effort in place (preserving context when on the same upstream) or hands over seamlessly across kernels.
- **`orchestrator_control(action: "pause", session?, reason?)`**: Kernel-agnostic pause (`stop()` + cancel queued turns without destroying session/worktree) for a worker, `指挥官`, or `"all"` (suppresses `@mention` auto-wakes & stall watchdog).
- **`orchestrator_control(action: "resume", session?, text?)`**: Resumes a paused/stopped worker, `指挥官`, or `"all"` via `send()` with an optional steering prompt `text`.
- **`orchestrator_control(action: "kill", session, reason?)`**: Stops a worker permanently and releases its `files_owned` lock.
- **`session_merge(session)`**: Merges a worker's isolated worktree branch back into the current branch.

## 4. Unattended Worker Rules

- Workers run silently with full permissions. Never ask the user questions or pause for confirmation.
- Report progress, blockers, and final `[done]` summaries via `board_post`.
- Only the coordinator may call `session_new`, `orchestrator_control`, or `session_merge`.
''';
  }
}
