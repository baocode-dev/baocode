import 'package:flutter/foundation.dart';

import '../orchestrator_events.dart';
import '../orchestrator_mode.dart';

/// Resolved agent/model/effort metadata for an orchestrator member or
/// coordinator, used to render colored kernel icons and model/thinking badges
/// cleanly even for older saved snapshots.
typedef OrchestratorMemberMeta = ({String agentId, String model, String effort});

/// Callback bundle threaded from `ChatScreen` -> `ChatHistoryView` ->
/// `ChatItemView` -> in-chat Orchestrator cards.
///
/// Every callback is optional so individual cards can render standalone in
/// tests or degrade gracefully (e.g. file pills falling back to
/// `FileOpenScope`).
@immutable
class OrchestratorChatActions {
  const OrchestratorChatActions({
    this.onPickDesignIntent,
    this.onUpdateDraft,
    this.onRefineDraft,
    this.onSaveDraft,
    this.onUseSavedMode,
    this.onMentionMember,
    this.onOpenMember,
    this.onDirectMessageMember,
    this.onSelectDecision,
    this.onOpenFileDiff,
    this.onInspectRunTopology,
    this.hasArchivedRun,
    this.isMemberExpanded,
    this.onToggleMemberExpanded,
    this.resolveMemberMeta,
    this.availableAgents = const [],
  });

  /// Invoked when the user clicks a quick-intent onboarding chip in the
  /// orchestrator design greeting.
  final ValueChanged<String>? onPickDesignIntent;

  /// Invoked with the updated [OrchestratorMode] whenever the user tweaks a
  /// node, renames the mode, removes a role, or toggles a rule pill inline on
  /// the live Blueprint Card.
  final ValueChanged<OrchestratorMode>? onUpdateDraft;

  /// Invoked when the user clicks a footer quick-refinement chip on the
  /// Blueprint Card (e.g. `+ 加测试角色`, `审查换 Opus`, `换省钱模型`).
  final ValueChanged<String>? onRefineDraft;

  /// Invoked when the user clicks `保存为模式` on the Blueprint Card.
  final VoidCallback? onSaveDraft;

  /// Invoked when the user clicks `立即用此模式开工 →` on a saved Blueprint Card.
  final ValueChanged<String>? onUseSavedMode;

  /// Inserts `@<memberName> ` into the chat composer (used by contract
  /// "调整分工", peer message "回复", and decision "我自己打字补充…").
  final ValueChanged<String>? onMentionMember;

  /// Drills into the specified member's independent conversation drawer.
  final ValueChanged<String>? onOpenMember;

  /// Sends a direct message from an expanded member activity row straight to
  /// [memberId] without routing through the coordinator.
  final void Function(String memberId, String text)? onDirectMessageMember;

  /// Resolves a pending [OrchestratorDecisionRequest] when the user clicks one
  /// of its option buttons.
  final void Function(String decisionId, OrchestratorDecisionOption option)?
  onSelectDecision;

  /// Opens [path] in BaoCode's existing right-pane diff viewer. When null,
  /// file pills fall back to `FileOpenScope.find(context)`.
  final ValueChanged<String>? onOpenFileDiff;

  /// Reopens an archived historical run's topology in the top dock (`历史回看`)
  /// when the user clicks `查看拓扑` on a completed delivery card.
  final ValueChanged<String>? onInspectRunTopology;

  /// Returns true when a completed delivery card has an archived topology
  /// snapshot available for replay.
  final bool Function(String deliveryId)? hasArchivedRun;

  /// Optional external expansion lookup for member activity rows so expanded
  /// state survives list rebuilds.
  final bool Function(String memberId)? isMemberExpanded;

  /// Optional external toggle callback paired with [isMemberExpanded].
  final ValueChanged<String>? onToggleMemberExpanded;

  /// Resolves live kernel/model/effort metadata for a member id, member name,
  /// or `'指挥官'`.
  final OrchestratorMemberMeta? Function(String idOrName)? resolveMemberMeta;

  /// Fallback agent/model catalog used by the Blueprint Card inline dropdowns
  /// when `OrchestratorDraft.availableAgents` is empty.
  final List<OrchestratorAgentOption> availableAgents;
}
