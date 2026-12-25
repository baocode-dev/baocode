import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../chat/chat_history_view.dart';
import '../../chat/chat_session.dart';
import '../../chat/composer/composer.dart';
import '../../chat/composer/composer_draft.dart';
import '../../chat/open_editor.dart';
import '../../chat/widgets/user_message_bubble.dart';
import '../orchestrator_events.dart';
import '../orchestrator_mode.dart';
import '../orchestrator_runtime.dart';
import 'orchestrator_canvas.dart';
import 'orchestrator_card_primitives.dart';
import 'orchestrator_header_controls.dart';

/// Isolated Design Studio body for creating or editing reusable
/// [OrchestratorMode] templates without mutating or polluting the user's main
/// business conversation.
///
/// Renders transparent over [ChatScreen]'s seamless full-bleed dot-grid
/// backdrop; when hosted inside a titled BaoCode card, the editable mode title
/// and `取消 / 保存并启用` text buttons live in BaoCode's single native card
/// header (`showEmbeddedHeader: false`), eliminating double-stacked headers.
class OrchestratorDesignOverlay extends StatefulWidget {
  const OrchestratorDesignOverlay({
    super.key,
    required this.session,
    required this.runtime,
    required this.maxContentWidth,
    this.camera,
    this.paintLocalBackdrop = false,
    this.showEmbeddedHeader = false,
    this.coordinatorAgentId,
    this.coordinatorIconBuilder,
    this.coordinatorModelId,
    this.coordinatorModelLabel,
    this.coordinatorEffort,
    this.coordinatorModelOptions = const [],
    this.coordinatorEffortOptions = const [],
    this.openEditor,
    this.onSaveDraft,
    this.onCancelDesign,
    this.onDeleteMode,
  });

  final ChatSession session;
  final OrchestratorRuntime runtime;
  final double maxContentWidth;
  final TransformationController? camera;
  final bool paintLocalBackdrop;
  final bool showEmbeddedHeader;
  final String? coordinatorAgentId;
  final Widget Function(double size, Color color)? coordinatorIconBuilder;
  final String? coordinatorModelId;
  final String? coordinatorModelLabel;
  final String? coordinatorEffort;
  final List<OrchestratorModelOption> coordinatorModelOptions;
  final List<String> coordinatorEffortOptions;
  final OpenEditor? Function()? openEditor;
  final VoidCallback? onSaveDraft;
  final VoidCallback? onCancelDesign;
  final ValueChanged<String>? onDeleteMode;

  @override
  State<OrchestratorDesignOverlay> createState() =>
      _OrchestratorDesignOverlayState();
}

class _OrchestratorDesignOverlayState extends State<OrchestratorDesignOverlay> {
  late final TransformationController _ownedCamera = TransformationController();
  TransformationController get _camera => widget.camera ?? _ownedCamera;
  final ComposerDraft _localDraft = ComposerDraft();
  final ScrollController _offlineScroll = ScrollController();
  double _streamHeight = 148;
  ChatSession? _boundDesignSession;
  Widget? _frozenBody;

  @override
  void initState() {
    super.initState();
    widget.runtime.addListener(_onSourceChanged);
    _syncDesignSessionListener();
  }

  @override
  void didUpdateWidget(covariant OrchestratorDesignOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.runtime != widget.runtime) {
      oldWidget.runtime.removeListener(_onSourceChanged);
      widget.runtime.addListener(_onSourceChanged);
      _frozenBody = null;
    }
    if (oldWidget.session != widget.session) {
      _frozenBody = null;
    }
    _syncDesignSessionListener();
  }

  void _syncDesignSessionListener() {
    final next = widget.session.orchestratorDesignSession;
    if (identical(_boundDesignSession, next)) return;
    _boundDesignSession?.removeListener(_onSourceChanged);
    _boundDesignSession = next;
    _boundDesignSession?.addListener(_onSourceChanged);
  }

  void _onSourceChanged() {
    // Once Design Mode exits (cancel or save), ignore post-exit runtime clears
    // so the overlay fades out smoothly without flashing an empty canvas.
    if (!widget.runtime.isDesigning) return;
    _syncDesignSessionListener();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.runtime.removeListener(_onSourceChanged);
    _boundDesignSession?.removeListener(_onSourceChanged);
    _ownedCamera.dispose();
    _localDraft.dispose();
    _offlineScroll.dispose();
    super.dispose();
  }

  Widget _buildOfflineDesignStream(
    BuildContext context,
    OrchestratorPalette p,
    List<OrchestratorDesignMessage> messages,
  ) {
    return ListView.separated(
      controller: _offlineScroll,
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
      itemCount: messages.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final msg = messages[index];
        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: widget.maxContentWidth),
            child: msg.isUser
                ? Align(
                    alignment: Alignment.centerRight,
                    child: UserMessageBubble(text: msg.text),
                  )
                : Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      msg.text,
                      style: TextStyle(
                        color: p.text,
                        fontSize: 12.5,
                        height: 1.5,
                      ),
                    ),
                  ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final runtime = widget.runtime;
    if (!runtime.isDesigning && _frozenBody != null) {
      return _frozenBody!;
    }
    _syncDesignSessionListener();
    final p = OrchestratorPalette.of(context);
    final designSession = widget.session.orchestratorDesignSession;
    final draft = runtime.draft;
    final hasLiveStream =
        designSession != null &&
        (designSession.itemCount > 0 || designSession.isStreaming);
    final offlineMsgs = runtime.designMessages;
    // Only show the lower design dialogue pane when the active backend
    // actually has messages (never draw an empty gap below the divider).
    final showStream = designSession != null
        ? hasLiveStream
        : offlineMsgs.isNotEmpty;

    final body = Material(
      key: const ValueKey('orchestrator-design-overlay'),
      color: Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
              if (widget.showEmbeddedHeader)
                Container(
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: p.border)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: OrchestratorHeaderTitle(
                            runtime: runtime,
                            designing: true,
                            isLive: false,
                            expanded: true,
                            coordinatorAgentId: widget.coordinatorAgentId,
                            coordinatorIconBuilder:
                                widget.coordinatorIconBuilder,
                            onRenameMode: runtime.renameDesignMode,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OrchestratorHeaderActionsRow(
                        designing: true,
                        hasDraft: draft != null,
                        isLive: false,
                        expanded: true,
                        canDeleteMode:
                            draft != null && draft.isEditingExisting,
                        onDeleteMode:
                            draft != null &&
                                draft.isEditingExisting &&
                                widget.onDeleteMode != null
                            ? () => widget.onDeleteMode!(draft.mode.id)
                            : null,
                        onCancelDesign: widget.onCancelDesign,
                        onSaveDraft: widget.onSaveDraft,
                      ),
                    ],
                  ),
                ),

              // Upper blueprint canvas + optional lower ephemeral design dialogue
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final maxStreamH = math
                        .max(96.0, constraints.maxHeight * 0.45)
                        .clamp(96.0, 340.0);
                    final effectiveStreamH = _streamHeight.clamp(
                      76.0,
                      maxStreamH,
                    );

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: OrchestratorInfiniteCanvas(
                            runtime: runtime,
                            camera: _camera,
                            paintLocalBackdrop: widget.paintLocalBackdrop,
                            showTopRightButtons: false,
                            coordinatorAgentId: widget.coordinatorAgentId,
                            coordinatorIconBuilder:
                                widget.coordinatorIconBuilder,
                            coordinatorModelId: widget.coordinatorModelId,
                            coordinatorModelLabel: widget.coordinatorModelLabel,
                            coordinatorEffort: widget.coordinatorEffort,
                            coordinatorModelOptions:
                                widget.coordinatorModelOptions,
                            coordinatorEffortOptions:
                                widget.coordinatorEffortOptions,
                            onSelectCoordinatorModelAndEffort:
                                widget.session.selectCoordinatorModelAndEffort,
                            onUpdateDraft: (mode) =>
                                runtime.updateDraftMode(mode),
                            onSaveDraft: widget.onSaveDraft,
                            onExitDesign: widget.onCancelDesign,
                            onDeleteMode: widget.onDeleteMode,
                          ),
                        ),
                        if (showStream) ...[
                          MouseRegion(
                            cursor: SystemMouseCursors.resizeRow,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onVerticalDragUpdate: (d) => setState(() {
                                _streamHeight = (_streamHeight - d.delta.dy)
                                    .clamp(76.0, maxStreamH);
                              }),
                              child: SizedBox(
                                height: 14,
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    Divider(
                                      height: 1,
                                      thickness: 1,
                                      color: p.border,
                                    ),
                                    Container(
                                      width: 34,
                                      height: 3,
                                      decoration: BoxDecoration(
                                        color: p.textFaint.withValues(
                                          alpha: 0.45,
                                        ),
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          SizedBox(
                            key: const ValueKey('orchestrator-design-stream'),
                            height: effectiveStreamH,
                            child: designSession != null
                                ? ChatHistoryView(
                                    feed: designSession,
                                    maxContentWidth: widget.maxContentWidth,
                                    minimap: false,
                                  )
                                : _buildOfflineDesignStream(
                                    context,
                                    p,
                                    offlineMsgs,
                                  ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),

              // Isolated composer at the bottom of the Design Studio
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: widget.maxContentWidth,
                    ),
                    child: ChatComposer(
                      key: const ValueKey('orchestrator-design-composer'),
                      session: designSession ?? widget.session,
                      modeSession: widget.session,
                      draft: designSession?.draft ?? _localDraft,
                      openEditor: widget.openEditor,
                      placeholderOverride: '描述你想要的团队分工、模型分配或协作规则…',
                      bypassCoordinatorStreaming: true,
                      onIntercept: (msg) {
                        if (msg.text.trim().startsWith('/')) return false;
                        widget.session.sendOrchestratorDesignMessage(
                          msg,
                          editor: widget.openEditor,
                          from: UserPlace.computer,
                        );
                        return true;
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
    _frozenBody = body;
    return body;
  }
}
