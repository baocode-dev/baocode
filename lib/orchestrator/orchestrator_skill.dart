import 'dart:convert';

import 'orchestrator_board.dart' show orchestratorAllBroadcastCap;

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
      '(1) Act as Swarm coordinator: by default, hand substantive '
      'investigation, coding, debugging, refactoring, or review (even a single '
      'task) to workers — either spawning new workers via '
      '`session_new(name, text, files_owned?, worktree?, agent?, model?, '
      'effort?, fork?)` (use `worktree` when branch isolation helps, optional, '
      'and clean up temporary worktrees/branches after merging) '
      'or waking existing workers via `board_post` `@name` — '
      'so the main chat stays responsive; handle directly for quick Q&A, tiny '
      'edits, or when the user asks you to do it yourself; after delegating, '
      'END your turn and wait for automatic `@指挥官` board wakeups — do NOT '
      'poll `board_read` in a loop; '
      '(2) Omit `agent`/`model`/`effort` to automatically inherit the main '
      'conversation\'s current model and effort; if the user specifies another '
      'model/effort/adapter in chat, call `session_models` for exact multi-agent '
      'ids; '
      '(3) Coordinate through the append-only board: `board_post(text)` with '
      '`@name` / `@指挥官` wakes waiting/stopped targets, and `@all` never '
      'revives `stopped` members: on small teams (<= $orchestratorAllBroadcastCap '
      'live targets) it wakes all live teammates; on larger boards it narrows '
      'to active (`!done`) targets or rejects over-cap fan-out with a hint to '
      'use `@name` (mentions in code blocks/backticks or slash-delimited '
      'examples are ignored, and `[done]` posts never broadcast); '
      '`[done]` marks a task complete (immediately releasing `files_owned` '
      'locks; once all workers are `[done]`, the coordinator should post '
      '`[done]` without `@mentions` in the SAME turn as its final summary to '
      'close the board); `board_read(since?, limit?, status?, mine_only?, unread_only?)` '
      'inspects messages and live status (including the coordinator row); '
      '(4) Coordinator-only management: `orchestrator_control(action: '
      '"title"|"model"|"pause"|"resume"|"kill", ...)` names the board, '
      'hot-switches a worker\'s model/agent, pauses/resumes an explicit '
      '`session` (`<worker>`, `"workers"`, `"指挥官"`/`"coordinator"`, or '
      '`"all"` — with optional steering `text` on resume), or terminates a '
      'worker; `session_merge` merges worktree branches; '
      'the coordinator may observe external unarchived conversations read-only '
      'via `session_list(include_external: true)`, `session_read`, and '
      '`session_changes` (all writes remain blocked); '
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

- **Delegate to workers by default (Swarm coordinator)**: Hand substantive investigation, coding, debugging, refactoring, or review (even a single task) to workers — spawn new ones via `session_new` or wake existing relevant workers via `board_post` `@name` — so the main chat stays unblocked and context stays clean. Handle directly for quick Q&A, tiny edits, or when the user asks you to do it yourself.
- **Zero confirmation gate**: Spawn immediately with `session_new(name, text, files_owned?, worktree?, agent?, model?, effort?, fork?)`.
- **End your turn after spawning**: Once workers are spawned via `session_new`, END your turn and wait for automatic `@指挥官` board wakeups — do **NOT** poll `board_read` or `session_wait` in a loop.
- **Model & effort inheritance**: Omit `agent`, `model`, and `effort` to automatically inherit the coordinator's current main conversation model and effort. When the user explicitly asks for another model, effort, or adapter (`codex`, `antigravity`, custom provider), call `session_models` first to look up exact ids.
- **Ownership locks (`files_owned`)**: Pass disjoint `files_owned` paths/globs for parallel writers. Active write locks block conflicting spawns (including concurrent `session_new` calls) and runtime edits until the owning worker posts `[done]` or is killed.
- **Worktrees & forking**: Workers inherit the coordinator's working directory by default; use `worktree: "<branch>"` when branch isolation helps (optional, not required — e.g. parallel writers or risky changes), and remember to clean up temporary worktrees and merged branches once integrated. Pass `fork: true` to branch from the coordinator's conversation context.

## 2. Shared Message Board (`board_post` & `board_read`)

- **`board_post(text)`** (coordinator & all workers):
  - Appends a numbered `#seq` message to the board without swallowing earlier unread peer messages.
  - `@name`, `@worker` (matches numbered shards `worker-1`, `worker-2`), and `@指挥官`/`@coordinator` wake the named target (including reviving a `[done]` or `stopped` member). `@all` never cold-starts `stopped` members: on small teams (<= $orchestratorAllBroadcastCap live non-paused/killed targets) it wakes all live teammates including recently `[done]` ones; on larger boards it narrows to active (`!done`) targets, and if active targets still exceed $orchestratorAllBroadcastCap it skips fan-out and tells you to address specific `@name`s. `[done]` posts never broadcast, and mentions inside fenced code blocks, inline backticks, or slash-delimited examples are ignored.
  - Returns an explicit delivery summary (`woken`, `deferred`, `skipped_paused`, `skipped_killed`, optional `skipped_done`/`skipped_stopped`/`skipped_over_cap`/`broadcast_narrowed`/`broadcast_rejected`/`note`, and `unknown_mentions` if any).
  - Prefix `[done]` (e.g. `@指挥官 [done] Implemented auth & tests pass`) to finish your slice and immediately release your `files_owned` write lock.
  - When all workers have posted `[done]`, the coordinator should post `[done]` (with no `@mentions`) in the same turn as its final summary to close the board cleanly.
- **`board_read(since?, limit?, status?, mine_only?, unread_only?)`** (coordinator & all workers):
  - Reads posts in local time after `#since` (advancing your read cursor), reporting `omitted_earlier`, `next_since`, `head`, and any internal non-message sequence gaps (`title`/`model`/`pause`/`resume`/`kill`/`close`).
  - Pass `mine_only: true` for messages mentioning you / `@all` / your own spawn brief, or `unread_only: true` for unread messages after your `lastReadSeq`.
  - Pass `status: true` for a live table of the coordinator (`指挥官`) and all workers (`working` / `waiting` / `stopped` / `killed`, model, read/post cursors, unread count, worktree, `files_owned`, and errors).

## 3. Coordinator-Only Controls

- **`orchestrator_control(action: "title", title)`**: Names the orchestration board.
- **`orchestrator_control(action: "model", session, agent?, model?, effort?)`**: Switches a worker's model/effort in place (preserving context when on the same upstream) or hands over seamlessly across kernels.
- **`orchestrator_control(action: "pause", session, reason?)`**: Requires explicit `session` (`<worker>`, `"workers"` to pause workers only without stopping the coordinator, `"指挥官"`/`"coordinator"`, or `"all"`). Kernel-agnostic pause (`stop()` + cancel queued turns without destroying session/worktree) suppressing `@mention` auto-wakes & stall watchdog.
- **`orchestrator_control(action: "resume", session, text?)`**: Requires explicit `session` (`<worker>`, `"workers"` to resume paused workers only, `"指挥官"`/`"coordinator"`, or `"all"`). Resumes paused sessions via `send()` with an optional steering prompt `text` (never wakes unpaused idle workers).
- **`orchestrator_control(action: "kill", session, reason?)`**: Stops a worker permanently and releases its `files_owned` lock.
- **`session_merge(session)`**: Merges a worker's isolated worktree branch back into the current branch.
- **External read-only observation (coordinator-only)**: Call `session_list(include_external: true)` plus `session_read` / `session_changes` to inspect unarchived sidebar conversations across projects without mutating them (writes remain blocked, and workers cannot access external conversations).

## 4. Unattended Worker Rules

- Workers run silently with full permissions. Never ask the user questions or pause for confirmation.
- Report progress, blockers, and final `[done]` summaries via `board_post` (addressing `@指挥官` or peers by name).
- Only the coordinator may call `session_new`, `orchestrator_control`, or `session_merge`.
''';
  }
}
