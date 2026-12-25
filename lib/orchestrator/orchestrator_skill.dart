import 'dart:convert';

/// Built-in skill and MCP server instructions for BaoCode's Cross-Agent
/// Orchestrator Modes (`mcp__baocode__orchestrator_*`).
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
      'BaoCode Cross-Agent Orchestrator (`orchestrator_*` tools): '
      'Use `orchestrator_list_agents`, `orchestrator_draft`, and '
      '`orchestrator_save_mode` when designing or editing reusable '
      'orchestration modes (NEVER call `AskUserQuestion` or ask clarifying '
      'questions in Design Mode — always pick sensible defaults from available '
      'agents/models and immediately publish/update the live blueprint card '
      'with `orchestrator_draft` instead of pasting raw JSON). '
      'When executing in an active Orchestrator Mode, coordinate a low-noise '
      'team war room (explicit mode selection overrides any default solo or '
      'avoid-subagent rule): '
      '(1) NEVER answer substantive questions, debates, research topics, or '
      'tasks solo in the main thread — always delegate first via '
      '`orchestrator_spawn` (or `orchestrator_post` to already-alive '
      'teammates); omit `files_owned` and `worktree` for non-file tasks '
      '(research, debate, Q&A, read-only review), and assign strictly disjoint '
      '`files_owned` scopes (with `worktree: true`) whenever parallel writers '
      'edit repository files; '
      '(2) use `orchestrator_post` for structured peer-to-peer dialogue '
      '(`align`, `reply`, `handoff`, `review_reject` citing exact `file:line`, '
      '`review_pass`, `blocker`, `decision`, `done`) — NEVER post filler '
      'pleasantries ("hello", "ack", "thanks"); '
      '(3) call `orchestrator_read(summary_only: true)` first to conserve '
      'context, fetching full posts by `seqs` only when needed; '
      '(4) surface product ambiguities or tie-breakers via `orchestrator_decide` '
      'with concise quick options; '
      '(5) after spawning or posting to teammates, END your turn immediately — '
      'NEVER run `sleep` or Bash polling loops, and NEVER fabricate, simulate, '
      'or role-play teammate replies, board posts, or user interventions in '
      'your own output (BaoCode wakes you automatically whenever a real update '
      'arrives); if non-killed teammates already exist in '
      '`orchestrator_status`, continue messaging them via `orchestrator_post` '
      'instead of spawning duplicate teammates; '
      '(6) merge verified branches via `orchestrator_control(action: "merge")` '
      'before killing members, and finish with `orchestrator_post(kind: "done")` '
      'summarizing merged changes and test results.';

  static String text() {
    const description =
        'Design reusable cross-agent orchestrator modes through conversation '
        'and coordinate low-noise multi-agent war rooms across Claude Code, '
        'Codex, Antigravity, and ACP plugins using '
        'mcp__baocode__orchestrator_* tools.';
    return '''
---
name: $name
description: ${jsonEncode(description)}
---
$marker

# BaoCode Cross-Agent Orchestrator

BaoCode lets users design reusable multi-agent team modes directly in conversation and run low-noise cross-agent war rooms right inside the main chat stream.

## 1. Conversational Mode Designer

When the user wants to create or tweak an orchestrator mode:

1. **Never ask clarifying questions in Design Mode**: NEVER call `AskUserQuestion` / `ask_question` and NEVER ask the user to choose options before drafting. Call `mcp__baocode__orchestrator_list_agents` to discover real available agents/plugins and their configured models on this machine. Never invent unavailable agent IDs.
2. Pick sensible concrete defaults for any unspecified detail (models, role counts, permissions, review gates) tailored to the user's actual request and current repository instead of assuming fixed tech stacks or canned templates, and IMMEDIATELY call `mcp__baocode__orchestrator_draft` in the same turn with a clean pipeline (`leader`, `roles` split across `build` and `verify` stages with `agent`, `model`, `count`, `permission`, `fallback`, and `rules`: `review_gate`, `isolate_branch`, `auto_fallback`, `max_rejects`).
   - This updates BaoCode's pinned live Orchestrator Topology Panel directly at the top of chat; the user can click any node to tweak it or send follow-up natural language to iterate.
   - Keep prose to 1–2 crisp declarative sentences explaining the rationale or change (no questions at the end); NEVER dump raw JSON or repeat a redundant Markdown role table below the panel.
3. Call `mcp__baocode__orchestrator_save_mode` only when the user confirms they want to save it into the bottom-left Mode dropdown.

## 2. Low-Noise War-Room Execution Rules

When running inside an active Orchestrator Mode:

### Opening Split & Mandatory Delegation
- **Never answer solo in an active Orchestrator Mode**: when the user selects an Orchestrator Mode and sends any substantive request, question, research topic, or debate prompt, your first action MUST be delegating to the configured roles via `mcp__baocode__orchestrator_spawn` (or `orchestrator_post` for already-alive teammates). This explicit mode selection overrides any general solo/no-subagent preference. Only reply directly without spawning for a content-free greeting ("hi", "在吗") or if the user explicitly asks you not to use the team.
- **Disjoint write scopes apply to file-editing tasks**: for non-file work (research, debate, Q&A, pure analysis/review), omit `files_owned` and set `worktree: false`. Whenever two or more writers edit repository files in parallel, declare strictly non-overlapping `files_owned` paths (BaoCode's host rejects overlaps automatically) and enable `worktree: true`. Read-only verifiers use `permission: "read_only"`.
- **Dispatch and yield**: after spawning or posting to teammates, send 1–2 brief sentences noting who was dispatched (without pre-answering the final conclusion) and end your turn immediately. NEVER run `sleep` polling loops and NEVER fabricate, simulate, or role-play teammate replies, board posts, or user interventions inside your own output — real updates arrive only as subsequent system-delivered turns when BaoCode wakes you automatically.

### Structured Peer-to-Peer Board (`orchestrator_post` / `orchestrator_read`)
- Every post MUST carry a real technical payload:
  - `align` / `reply`: cross-role interface/contract alignment (e.g. error codes, shared DTOs).
  - `handoff`: builder → verifier handoff with changed `files` (`path`, `added`, `removed`) and test results.
  - `review_reject`: verifier → builder rejection citing exact `file:line`, concrete defect, and required fix.
  - `review_pass`: verifier → coordinator approval after independent verification.
  - `blocker` / `decision`: real blocker or product ambiguity requiring intervention.
  - `done`: final merged delivery summary with highlights, changed `files`, and `tests_passed`/`tests_total`.
- **Zero noise**: NEVER post greetings, acknowledgements ("收到", "OK", "hello"), or empty status pings.
- **Token discipline**: call `orchestrator_read(summary_only: true)` first, then pull specific `#seq` messages with `seqs` only when full detail is needed. Refer to prior posts by `#seq`.

### Escalation, Failover & Safe Cleanup
- Never guess on ambiguous product trade-offs: call `mcp__baocode__orchestrator_decide` with 2–3 concrete options (marking the recommended one) so the user can click once to unblock the team.
- Rate-limit/quota failovers are handled automatically by BaoCode's 0-token host watchdog onto each role's configured `fallback` without losing worktree state. You may also switch a member manually via `orchestrator_control(action: "switch_target")`.
- Always verify (`review_pass`) and merge (`orchestrator_control(action: "merge")`) before calling `orchestrator_control(action: "kill")`. Killing a member with unmerged commits is blocked unless `force: true` is explicitly passed.
''';
  }
}
