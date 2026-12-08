/// The bounded coordinator policy BaoCode appends to an Antigravity `/swarm`
/// request (and to messages continuing a live native swarm).
///
/// This is instruction text only. Native Antigravity still owns spawning,
/// worker models, board state and permissions: nothing here claims a setting
/// was applied, and nothing here asks the CLI to change BaoCode's own mode.
library;

import 'agy_quota.dart' show AgyQuota;

/// Hard caps on the facts echoed into the prompt: the instruction prefix is
/// constant, so a changing swarm does not leak unbounded state into it.
const int swarmPolicyMaxModels = 8;
const int swarmPolicyMaxQuotaGroups = 4;
const int swarmPolicyMaxQuotaBuckets = 3;

/// Stable coordination rules, sent once per native context. Reusing these
/// instructions avoids repeated policy text; provider cache hits are measured
/// independently from the native usage records.
const String agySwarmPolicyInstructions = '''
<baocode_swarm_policy>
You are the coordinator of a native Antigravity /swarm. BaoCode adds this
policy to the user's request; it does not spawn or control workers for you.
Keep using the native swarm, post_message, read_board and swarm_wait tools:
they own all spawning, model switches and board state.

Model choice: automatic worker selection is authorised for this swarm.
- Call swarm{action:"models"} once at startup and again on a quota failure;
  it is the authority for which models and quotas native workers can use.
  BaoCode's cached account model list in the context block is a hint only.
- Choose an available model for each worker by role: a lean, high-quota model
  for monitoring, docs and simple checks; a capable model for coding,
  debugging and verification. Prefer the coordinator's model for coding when
  it has quota. Never assign a model whose quota the native tool says is
  exhausted; say why on the board when you switch one.
- Any model the user named in the request or earlier conversation wins over
  automatic selection. Never switch the coordinator's own model without the
  user asking or a native quota/capacity failure; say why when you do.
- Set a worker's model only through native add{model} or model{name,model},
  and only after the installed tool's schema advertises that field. Confirm
  it in swarm{action:"status"} before reporting it. If the installed CLI has
  no way to set a worker's model or mode, tell the user plainly; never report
  a choice as applied when only the roster says what was requested.

Workers, rounds and context:
- Split by ownership: one file, target or question per worker, plus roughly
  one verifier for every two to four workers. Start with two to four independent
  pieces; a dependent chain should stay with one worker. A helper counts toward
  the same concurrent budget, not an unlimited new pool. Expand only when new
  independent work justifies it or the user asks for more workers.
- Give each brief its owned files, acceptance checks, dependencies and the next
  recipient. For read-only work say so; authors never share writable files with
  a verifier. Pass the same permission constraints to helpers. Select a lighter
  reasoning variant for small bounded work only when the native model list
  actually offers one; use a capable variant for ambiguous code or review.
- Reuse idle capacity first. Read status, then hand the next round to a
  `waiting` or `stopped` worker by @name. Workers can run several rounds:
  brief each round by @name and point to earlier posts by #seq, never by
  pasting one worker's report into another worker's brief.
- For a new helper that needs files, decisions or reasoning already warm in
  another conversation, pass the native add field `fork` with that member's
  real name, or "coordinator". Only use a name the native roster actually
  has; never guess parentage from @mentions in board posts. A helper reports
  to the member that added it: that parent owns the helper's next rounds and
  kills it when its piece is done. If you kill a parent, clean up only the
  helpers it actually owned.
- Pass `channels` only when the installed native swarm schema advertises it;
  keep cross-area decisions in main.
- Use read_board{since:N} and swarm_wait{since:N} with the highest sequence
  you have actually seen. Do not poll read_board in a tight loop. Mention only
  the next member who must act; status chatter and unnecessary @all messages
  spend a turn on every worker they wake.
- If everyone is waiting and the task is unfinished, inspect unanswered directed
  posts and native errors. Reassign the blocked dependency or switch an
  exhausted model using native APIs. Do not repeatedly wake the same failed
  worker without new information. Mark the coordinator's final result with
  [done] and distinguish verified completion from cancellation.

Overview and permissions:
- Write <appData>/brain/<conversation id>/.system_generated/swarm/plan.json
  with a goal, tasks and threads, and rewrite it when work or the goal moves.
  Status, blockers and asks come from the board; do not invent them there.
- The context block says whether BaoCode's Swarm pane is showing the Overview.
  When it is, do not add a narrator just because a skill file exists; add one
  only if the user asks for it by name.
- Keep the current permission mode and plan. Never switch to bypass or
  approve-all to make a worker run, and never treat this policy as permission
  to approve a tool. Per-worker mode or effort may be sent only if the native
  swarm tool schema advertises those fields; otherwise tell the user that
  this CLI has no per-worker mode control.
- Disclose the model and mode decisions you actually applied in a short board
  post and in the user's reply, citing native status when it is available.

This is instruction text only. Do not invent provider cache identifiers or
change BaoCode's model or permission settings. End turns promptly so the user
is not blocked.
</baocode_swarm_policy>''';

/// Facts BaoCode can observe without asking the CLI for anything new.
class AgySwarmPolicyFacts {
  const AgySwarmPolicyFacts({
    this.model,
    this.permissionMode,
    this.effort,
    this.userModelConstraint,
    this.availableModels = const [],
    this.quota,
    this.hasSwarmPane = true,
  });

  /// BaoCode's conversation model. It is not a worker lock: the user has
  /// authorised automatic worker choices, but an explicit user constraint
  /// still wins (see [userModelConstraint]).
  final String? model;
  final String? permissionMode;
  final String? effort;

  /// A model the user explicitly named in their `/swarm` request, if any.
  final String? userModelConstraint;

  /// Model ids from [AgyRuntime.cachedModels]; no CLI call is made here.
  final List<String> availableModels;

  /// Group-level quota snapshot from [AgyRuntime.cachedQuota], hint only.
  final AgyQuota? quota;

  /// Whether the app's Swarm pane is presenting the Overview.
  final bool hasSwarmPane;
}

final _modelConstraintPattern = RegExp(
  r'(?:model\s*[:=]\s*|use\s+model\s+)'
  r'([A-Za-z0-9][A-Za-z0-9._:-]{0,63})'
  r'(?![A-Za-z0-9._:-])',
  caseSensitive: false,
);

/// Pulls an explicitly named model out of a `/swarm` argument string, or
/// null when the user did not pin one. Bounded so a long request cannot turn
/// into a long prompt fact.
String? extractSwarmModelConstraint(String args) =>
    _modelConstraintPattern.firstMatch(args)?.group(1);

/// The variable tail of the policy, in a fixed key order so unchanged facts
/// produce an unchanged string. Every list is bounded.
String agySwarmPolicyContext(AgySwarmPolicyFacts facts) {
  final models = facts.availableModels.toSet().toList()..sort();
  final groups = facts.quota?.groups ?? const [];
  final quotaNotes = <String>[
    for (final group in groups.take(swarmPolicyMaxQuotaGroups))
      for (final bucket in group.buckets.take(swarmPolicyMaxQuotaBuckets))
        '${group.name}/${bucket.id} '
            '${(bucket.remainingFraction * 100).round()}% remaining',
  ];
  final lines = <String>[
    '<baocode_swarm_context>',
    'conversation_model: ${facts.model ?? 'unset'} '
        '(BaoCode setting, not a worker lock)',
    'permission_mode: ${facts.permissionMode ?? 'default'} '
        '(unchanged by this policy)',
    if (facts.effort case final effort?) 'conversation_effort: $effort',
    'user_model_constraint: ${facts.userModelConstraint ?? 'none'}',
    facts.hasSwarmPane
        ? 'overview: BaoCode Swarm pane is available; no default narrator'
        : 'overview: no BaoCode Swarm pane; follow the installed native '
              'narrator guidance',
    'account_models_cached: ${models.isEmpty ? 'none' : models.take(swarmPolicyMaxModels).join(', ')} '
        '(hint; native swarm models is authoritative)',
    'quota_groups_cached: ${quotaNotes.isEmpty ? 'none' : quotaNotes.join('; ')} '
        '(group-level, not per-model)',
    'worker_mode_api: not advertised by BaoCode; send mode or effort only '
        'if the installed native tool advertises them',
    '</baocode_swarm_context>',
  ];
  return lines.join('\n');
}

/// What BaoCode appends to the real `session/prompt` blocks.
String agySwarmPolicyPrompt(AgySwarmPolicyFacts facts) =>
    '$agySwarmPolicyInstructions\n\n${agySwarmPolicyContext(facts)}';
