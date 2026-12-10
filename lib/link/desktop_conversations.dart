import 'dart:async';

import 'package:bao_link/bao_link.dart';
import 'package:flutter/material.dart';

import '../chat/chat_history_view.dart';
import '../chat/chat_keys.dart';
import '../chat/chat_screen.dart' show ChatScreen, ConversationColumn;
import '../chat/chat_width.dart';
import '../chat/composer/composer.dart' show ComposerSendButton;
import '../chat/composer/composer_surface.dart';
import '../chat/widgets/chat_minimap.dart';
import '../chat/widgets/hover_scroll_text.dart';
import '../ide/ide_button.dart';
import '../kernel/kernel_types.dart';
import '../keybindings/chat_keybindings.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/islands.dart';
import '../workspace/title_bar_double_click.dart';
import '../workspace/window_controls.dart';
import 'desktop_link.dart';
import 'desktop_pairing_dialog.dart';

class DesktopConversationView extends StatelessWidget {
  const DesktopConversationView({
    super.key,
    required this.link,
    required this.host,
    this.sidebarToggle,
    this.sidebarAtRight = false,
    this.titleBarInset = Islands.inset,
    this.titleBarEnd = 8,
  });

  final DesktopLink link;
  final LinkedDesktop host;
  final Widget? sidebarToggle;
  final bool sidebarAtRight;
  final double titleBarInset;
  final double titleBarEnd;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final session = link.session;
    final title = link.state?.sessions
        .where((summary) => summary.id == session?.id)
        .firstOrNull
        ?.title;
    final draftProject = switch (session?.draftProject) {
      final id? =>
        link.state?.projects.where((project) => project.id == id).firstOrNull,
      null => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!WindowControls.drawsHeader)
          TitleBarDoubleClick(
            windowStart: titleBarInset >= AppMetrics.trafficLightsWidth
                ? titleBarInset
                : 0,
            child: SizedBox(
              height: AppMetrics.titleBarHeight,
              child: Padding(
                padding: EdgeInsets.only(
                  left: titleBarInset,
                  right: titleBarEnd,
                ),
                child: Row(
                  children: [
                    if (sidebarToggle case final toggle? when !sidebarAtRight)
                      TitleBarControls(child: toggle),
                    const Spacer(),
                    if (sidebarToggle case final toggle? when sidebarAtRight)
                      TitleBarControls(child: toggle),
                  ],
                ),
              ),
            ),
          ),
        Expanded(
          child: Island(
            color: AppColors.conversationSurface,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TitleBarDoubleClick(
                  child: SizedBox(
                    height: ChatScreen.cardHeaderHeight,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: Islands.inset,
                      ),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TitleBarDragHandle(
                          child: HoverScrollText(
                            title ??
                                (draftProject == null
                                    ? host.name
                                    : l10n.sidebarNewAgentIn(
                                        draftProject.name,
                                      )),
                            style: TextStyle(
                              color: AppColors.textMuted,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (link.connectionError case final error?)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Islands.inset,
                    ),
                    child: Text(
                      desktopLinkError(l10n, error),
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ),
                Expanded(
                  child: session == null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              link.state?.sessions.isEmpty == true
                                  ? l10n.desktopLinkNoSessions
                                  : l10n.desktopLinkSelectSession,
                              style: TextStyle(color: AppColors.textMuted),
                            ),
                          ),
                        )
                      : _DesktopSessionView(
                          key: ObjectKey(session),
                          link: link,
                          session: session,
                          host: host,
                        ),
                ),
              ],
            ),
          ),
        ),
        _connectionStatus(context),
      ],
    );
  }

  Widget _connectionStatus(BuildContext context) {
    final l10n = context.l10n;
    final status = link.connecting
        ? l10n.sidebarHostConnecting
        : link.connected
        ? l10n.desktopLinkRunningOn(host.name)
        : l10n.sidebarHostDisconnected;
    final path = link.connected
        ? switch (link.path) {
            LinkPathKind.lan => l10n.mobilePathLan,
            LinkPathKind.direct => l10n.mobilePathDirect,
            LinkPathKind.relay => l10n.mobilePathRelay,
            LinkPathKind.none => null,
          }
        : null;
    return SizedBox(
      height: Islands.belowHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Islands.inset),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: AppColors.textMuted, fontSize: 11.5),
          child: Row(
            children: [
              Icon(
                Codicons.circleFilled,
                size: 7,
                color: link.connected
                    ? const Color(0xff61bf6b)
                    : AppColors.textFaint,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (path != null) Text(path),
              if (!link.connected && !link.connecting)
                IdeButton(
                  label: l10n.remoteRetry,
                  onPressed: link.reconnect,
                  secondary: true,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopSessionView extends StatefulWidget {
  const _DesktopSessionView({
    super.key,
    required this.link,
    required this.session,
    required this.host,
  });

  final DesktopLink link;
  final DesktopSession session;
  final LinkedDesktop host;

  @override
  State<_DesktopSessionView> createState() => _DesktopSessionViewState();
}

class _DesktopSessionViewState extends State<_DesktopSessionView>
    with ChatKeyTarget<_DesktopSessionView> {
  final _draft = TextEditingController();
  final _inputFocus = FocusNode();
  bool _sending = false;
  String? _sendId;
  String? _pendingText;
  String? _answering;
  String? _answered;
  String? _error;

  bool get _ready => widget.link.connected && widget.session.ready;

  @override
  Object? chatContextKey(String key) => switch (key) {
    ChatContextKeys.inChatInput => _inputFocus.hasFocus,
    ChatContextKeys.inputHasText => _draft.text.trim().isNotEmpty,
    _ => null,
  };

  @override
  Map<String, VoidCallback> get chatCommands => {
    if (_inputFocus.hasFocus) ChatCommandIds.submit: () => unawaited(_send()),
  };

  Future<void> _send() async {
    final text = _draft.text.trim();
    if (_sending || text.isEmpty || !_ready) return;
    if (_pendingText != text) {
      _sendId = encodeKey(randomBytes(16));
      _pendingText = text;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.link.send(widget.session, text, _sendId!);
      if (!mounted) return;
      if (_draft.text.trim() == text) _draft.clear();
      _pendingText = null;
      _sendId = null;
    } on Object {
      if (mounted) setState(() => _error = context.l10n.desktopLinkSendError);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _answer(String request, ApprovalDecision decision) async {
    if (_answering != null || _answered == request) return;
    setState(() {
      _answering = request;
      _error = null;
    });
    try {
      await widget.link.answer(widget.session, request, decision);
      if (mounted) setState(() => _answered = request);
    } on Object {
      if (mounted) setState(() => _error = context.l10n.desktopLinkAnswerError);
    } finally {
      if (mounted) setState(() => _answering = null);
    }
  }

  Future<void> _earlier() async {
    setState(() => _error = null);
    try {
      await widget.link.earlier();
    } on Object {
      if (mounted) {
        setState(() => _error = context.l10n.desktopLinkSessionError);
      }
    }
  }

  @override
  void dispose() {
    _draft.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([ChatWidth.current, ChatMinimap.enabled]),
    builder: (context, _) => _buildSession(context),
  );

  Widget _buildSession(BuildContext context) {
    final l10n = context.l10n;
    final current = widget.session;
    final width = ChatWidth.current.value;
    final link = widget.link;
    final enabled = _ready;
    final interaction = current.interaction;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (link.sessionError != null)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Text(l10n.desktopLinkSessionError),
                IdeButton(
                  label: l10n.remoteRetry,
                  onPressed: link.retrySession,
                ),
              ],
            ),
          ),
        if (current.hasEarlier)
          Center(
            child: IdeButton(
              label: l10n.chatLoadEarlier,
              secondary: true,
              spinning: link.readingEarlier,
              onPressed: enabled && !link.readingEarlier
                  ? () => unawaited(_earlier())
                  : null,
            ),
          ),
        Expanded(
          child: current.opening && current.itemCount == 0
              ? const Center(
                  child: SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : ChatHistoryView(
                  feed: current,
                  underTitle: true,
                  maxContentWidth: width,
                  minimap: ChatMinimap.enabled.value,
                ),
        ),
        ConversationColumn(
          maxWidth: width,
          minimap: false,
          inset: Islands.inset,
          bottom: Islands.inset,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (interaction case {'t': 'approval', 'id': final String request}
                  when _answered != request)
                _DesktopApproval(
                  request: interaction,
                  enabled: enabled && _answering == null,
                  onAnswer: (decision) => unawaited(_answer(request, decision)),
                )
              else if (interaction case {'t': 'question'})
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Text(
                    l10n.desktopLinkOtherInteraction(widget.host.name),
                  ),
                ),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
                  child: Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ListenableBuilder(
                listenable: _inputFocus,
                builder: (context, child) => Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: (_, event) =>
                      ChatKeys.dispatch(event) ?? KeyEventResult.ignored,
                  child: ComposerSurface(
                    focused: _inputFocus.hasFocus,
                    child: child!,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _draft,
                      focusNode: _inputFocus,
                      enabled: enabled,
                      minLines: 2,
                      maxLines: 4,
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 13.5,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.fromLTRB(
                          12,
                          10,
                          12,
                          6,
                        ),
                        border: InputBorder.none,
                        hintText: current.draftProject == null
                            ? l10n.desktopLinkContinue
                            : l10n.desktopLinkFirstMessage,
                        hintStyle: TextStyle(
                          color:
                              themeColors['agentsChatInput.placeholderForeground'],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: ValueListenableBuilder(
                          valueListenable: _draft,
                          builder: (context, draft, _) => ComposerSendButton(
                            enabled:
                                enabled &&
                                !_sending &&
                                draft.text.trim().isNotEmpty,
                            onSend: () => unawaited(_send()),
                            tooltip: ChatKeys.titleWithKey(
                              l10n.desktopLinkSend,
                              ChatCommandIds.submit,
                              const {
                                ChatContextKeys.inChatInput: true,
                                ChatContextKeys.inputHasText: true,
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DesktopApproval extends StatelessWidget {
  const _DesktopApproval({
    required this.request,
    required this.enabled,
    required this.onAnswer,
  });

  final Map<String, Object?> request;
  final bool enabled;
  final ValueChanged<ApprovalDecision> onAnswer;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final preview = request['preview'];
    final details = switch (preview) {
      {'t': 'command', 'command': final String command} => command,
      {'t': 'text', 'text': final String text} => text,
      {'t': 'diff', 'path': final String path, 'lines': final List lines} => [
        path,
        for (final line in lines)
          if (line case [final int type, _, final String text])
            '${switch (type) {
              0 => '+',
              1 => '-',
              _ => ' ',
            }} $text',
      ].join('\n'),
      _ => null,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border.all(color: AppColors.bubbleBorder()),
          borderRadius: BorderRadius.circular(9),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Codicons.shield, size: 16, color: AppColors.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.desktopLinkApproval,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            for (final line in <String>{
              if (request['title'] case final String title
                  when title.isNotEmpty)
                title,
              if (request['tool'] case final String tool when tool.isNotEmpty)
                tool,
              if (request['reason'] case final String reason
                  when reason.isNotEmpty)
                reason,
              if (preview case {'description': final String description}
                  when description.isNotEmpty)
                description,
            })
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Text(line, maxLines: 3, overflow: TextOverflow.ellipsis),
              ),
            if (details != null && details.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(8),
                constraints: const BoxConstraints(maxHeight: 105),
                decoration: BoxDecoration(
                  color: AppColors.code,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    details,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.end,
              children: [
                IdeButton(
                  label: l10n.interactionDeny,
                  secondary: true,
                  onPressed: enabled
                      ? () => onAnswer(ApprovalDecision.deny)
                      : null,
                ),
                IdeButton(
                  label: l10n.interactionAllowOnce,
                  onPressed: enabled
                      ? () => onAnswer(ApprovalDecision.allowOnce)
                      : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
