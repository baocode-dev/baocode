import 'package:flutter/widgets.dart';

import '../ide/ide_dialog.dart';
import '../l10n/l10n.dart';
import 'chat_session.dart';

/// Asks for confirmation before stopping [session] when running orchestrator
/// members would be stopped or when background tasks run and interrupting ends
/// them too (e.g. Claude Code CLI, Antigravity).
///
/// Returns true if stopping should proceed (including when no confirmation is
/// required), false if the user cancelled.
Future<bool> confirmStopTurn(BuildContext context, ChatSession session) async {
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
    return choice == 0;
  }
  if (background > 0) {
    final choice = await showIdeDialog(
      context,
      message: l10n.stopConfirmMessage,
      detail: l10n.stopConfirmDetail(background),
      buttons: [l10n.stopConfirmStop],
      type: IdeDialogType.question,
    );
    return choice == 0;
  }
  return true;
}

/// Stops [session]'s turn and/or running orchestrator members, asking for
/// confirmation when running orchestrator members would be stopped or when
/// background tasks run and interrupting ends them too (e.g. Claude Code CLI,
/// Antigravity).
///
/// Returns true if stopping actually proceeded, false if the user cancelled.
Future<bool> stopTurn(BuildContext context, ChatSession session) async {
  final orchestratorRunning = session.runningOrchestratorMemberCount;
  if (!await confirmStopTurn(context, session)) return false;
  if (orchestratorRunning > 0 && !session.isStreaming) {
    session.stopOrchestratorMembers();
  } else {
    session.stop();
  }
  return true;
}
