import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../panels/interaction_panel.dart' show PanelButton;
import '../session_links.dart';
import 'agent_message_block.dart';
import 'assistant_text.dart';
import 'code_citation.dart' show MarkdownSnapshotScope;

/// A message another agent sent the agent, not the user's bubble: a
/// subagent's (SendMessage), under its name (what it was given to do), or
/// another conversation's (handing work on, or reporting back), under its
/// title. It cannot be edited.
///
/// Renders as a plain-text collapsible step row
/// (`收到信息 [内核icon] 名称 ↙ [时间]`), with no leading icon or bubble;
/// clicking expands the full Markdown body (and full timestamp) in place.
class AgentMessageCard extends StatelessWidget {
  const AgentMessageCard({
    super.key,
    required this.agent,
    required this.text,
    this.session,
    this.sentAt,
    this.expanded,
    this.onToggle,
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

  /// Controlled expansion state forwarded to [AgentMessageBlock]; when null,
  /// expansion is managed locally.
  final bool? expanded;

  /// Controlled toggle callback forwarded to [AgentMessageBlock].
  final VoidCallback? onToggle;

  /// Opens the subagent's own view (e.g. a swarm worker's [SubagentFeed]) when
  /// clicked, where [session] is null.
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final links = SessionLinks.of(context);
    final linkedSession = session;
    final opens = links != null && linkedSession != null;
    final linkedModel = switch (linkedSession) {
      final id? => links?.modelOf(id),
      null => null,
    };
    final rosterKernel =
        (linkedSession != null
            ? ChatKernelScope.maybePeerKernelOf(context, linkedSession)
            : null) ??
        ChatKernelScope.maybePeerKernelOf(context, agent);
    final peerKernel = rosterKernel ?? linkedModel;

    // Resolve model + effort from authoritative roster first, then linked
    // session model, then session default badge (e.g. native swarm worker
    // inheriting coordinator's model).
    final rosterModel =
        (linkedSession != null
            ? ChatKernelScope.maybePeerModelOf(context, linkedSession)
            : null) ??
        ChatKernelScope.maybePeerModelOf(context, agent);
    final resolvedBadge = switch (rosterModel) {
      final m? when m.trim().isNotEmpty => m,
      _ => switch (linkedModel) {
        final m? when m.trim().isNotEmpty => formatAgentModelAndEffort(m),
        _ => ChatKernelScope.maybeModelBadgeOf(context) ?? '',
      },
    };

    return AgentMessageBlock(
      direction: AgentMessageDirection.inbound,
      peerName: agent,
      modelBadge: resolvedBadge.isEmpty ? null : resolvedBadge,
      kernelId: peerKernel,
      avatarTooltip: agent,
      semanticsLabel: l10n.chatAgentMessageSemantics(agent),
      preview: extractMessagePreview(text),
      sentAt: sentAt,
      expanded: expanded,
      onToggle: onToggle,
      trailingAction: opens && !MarkdownSnapshotScope.active(context)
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
