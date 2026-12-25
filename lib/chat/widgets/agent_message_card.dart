import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../orchestrator/orchestrator_board.dart'
    show formatOrchestratorShortModel;
import '../message_times.dart';
import '../panels/interaction_panel.dart' show PanelButton;
import '../session_links.dart';
import 'agent_message_block.dart';
import 'assistant_text.dart';
import 'message_time.dart';

/// A message another agent sent the agent, not the user's bubble: a
/// subagent's (SendMessage), under its name (what it was given to do), or
/// another conversation's (handing work on, or reporting back), under its
/// title. It cannot be edited.
///
/// Renders as a pure-content single-line right-aligned IM bubble with
/// BaoCode's native top-right curved tail and a bare colored kernel/plugin
/// icon. Clicking expands the full Markdown body in place.
class AgentMessageCard extends StatelessWidget {
  const AgentMessageCard({
    super.key,
    required this.agent,
    required this.text,
    this.session,
    this.sentAt,
    this.onOpen,
  });

  /// The subagent: what it was given to do, else its id; or the
  /// conversation's title.
  final String agent;
  final String text;

  /// The conversation's id ([SessionLinkHost]), for one that sent it.
  final String? session;

  /// When this message was sent, shown when [MessageTimes.shown] is on.
  final DateTime? sentAt;

  /// Opens the subagent's own view (e.g. a swarm worker's [SubagentFeed]) when
  /// clicked, where [session] is null.
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final links = SessionLinks.of(context);
    final linkedSession = session;
    final opens = links != null && linkedSession != null;
    final model = switch (linkedSession) {
      final id? => links?.modelOf(id),
      null => null,
    };

    final timeWidget = switch (sentAt) {
      final at? => ListenableBuilder(
        listenable: MessageTimes.shown,
        builder: (context, _) => MessageTimes.shown.value
            ? MessageTimeLabel(at: at)
            : const SizedBox.shrink(),
      ),
      null => null,
    };

    final shortModel = model == null ? '' : formatOrchestratorShortModel(model);
    return AgentMessageBlock(
      direction: AgentMessageDirection.inbound,
      peerName: agent,
      modelBadge: shortModel.isEmpty ? null : shortModel,
      kernelId: model,
      avatarTooltip: agent,
      semanticsLabel: l10n.chatAgentMessageSemantics(agent),
      preview: extractMessagePreview(text),
      trailingTime: timeWidget,
      trailingAction: opens
          ? _AnswerButton(links: links, session: linkedSession)
          : null,
      bodyBuilder: (_) => AssistantText(text),
    );
  }
}

/// While the conversation waits on the user: a button to go answer it
/// there. Only it follows how the conversation stands, not the card.
class _AnswerButton extends StatelessWidget {
  const _AnswerButton({required this.links, required this.session});

  final SessionLinkHost links;
  final String session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: links.statuses,
    builder: (context, _) {
      if (links.statusOf(session) != HandedStatus.waiting) {
        return const SizedBox.shrink();
      }
      return SizedBox(
        height: 20,
        child: FittedBox(
          child: PanelButton(
            label: context.l10n.sessionAnswer,
            primary: true,
            onTap: () => links.open(session),
          ),
        ),
      );
    },
  );
}
