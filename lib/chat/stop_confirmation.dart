import 'package:flutter/widgets.dart';

import '../ide/ide_dialog.dart';
import '../l10n/l10n.dart';
import '../orchestrator/orchestrator_mode.dart';
import 'chat_session.dart';

/// Stops [session]'s turn and/or running orchestrator members, asking for
/// confirmation when running orchestrator members would be stopped or when
/// background tasks run and interrupting ends them too (e.g. Claude Code CLI,
/// Antigravity).
///
/// Returns true if stopping actually proceeded, false if the user cancelled.
Future<bool> stopTurn(BuildContext context, ChatSession session) async {
  final l10n = context.l10n;
  final orchestratorRunning = session.runningOrchestratorMemberCount;
  final background = session.stopEndsBackgroundTasks
      ? (session.tasks?.length ?? 0)
      : 0;
  if (orchestratorRunning > 0) {
    final detail = background > 0
        ? l10n.stopConfirmOrchestratorAndBackgroundDetail(
            orchestratorRunning,
            background,
          )
        : l10n.stopConfirmOrchestratorDetail(orchestratorRunning);
    final choice = await showIdeDialog(
      context,
      message: l10n.stopConfirmOrchestratorMessage,
      detail: detail,
      buttons: [l10n.stopConfirmOrchestratorStop],
      type: IdeDialogType.question,
    );
    if (choice != 0) return false;
    if (session.isStreaming) {
      session.stop();
    } else {
      session.stopOrchestratorMembers();
    }
    return true;
  }
  if (background > 0) {
    final choice = await showIdeDialog(
      context,
      message: l10n.stopConfirmMessage,
      detail: l10n.stopConfirmDetail(background),
      buttons: [l10n.stopConfirmStop],
      type: IdeDialogType.question,
    );
    if (choice != 0) return false;
  }
  session.stop();
  return true;
}

/// Asks for confirmation before deleting a saved [OrchestratorMode].
/// Returns true if the mode was deleted.
Future<bool> confirmDeleteOrchestratorMode(
  BuildContext context,
  ChatSession session,
  OrchestratorMode mode,
) async {
  final l10n = context.l10n;
  final choice = await showIdeDialog(
    context,
    message: l10n.orchestratorDeleteModeConfirm(mode.name),
    detail: l10n.orchestratorDeleteModeDetail,
    buttons: [l10n.commonDelete],
    type: IdeDialogType.warning,
  );
  if (choice != 0) return false;
  return session.deleteOrchestratorMode(mode.id);
}
