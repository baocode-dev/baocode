import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../chat/chat_history_view.dart';
import '../../chat/chat_session.dart';
import '../../chat/composer/composer.dart';
import '../../chat/composer/composer_draft.dart';
import '../../chat/open_editor.dart';
import '../../chat/widgets/user_message_bubble.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_events.dart';
import '../orchestrator_mode.dart';
import '../orchestrator_runtime.dart';
import 'orchestrator_canvas.dart';
import 'orchestrator_card_primitives.dart';

/// Isolated full-pane Design Studio overlay for creating or editing reusable
/// [OrchestratorMode] templates without mutating or polluting the user's main
/// business conversation.
///
/// When hosted on a live workspace, conversational design turns execute on an
/// ephemeral sidebar-invisible [ChatSession] (`session.orchestratorDesignSession`)
/// and are disposed automatically when the overlay closes.
class OrchestratorDesignOverlay extends StatefulWidget {
  const OrchestratorDesignOverlay({
    super.key,
    required this.session,
    required this.runtime,
    required this.maxContentWidth,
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
  final TransformationController _camera = TransformationController();
  final ComposerDraft _localDraft = ComposerDraft();
  final ScrollController _offlineScroll = ScrollController();
  double _streamHeight = 148;

  @override
  void dispose() {
    _camera.dispose();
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
    final p = OrchestratorPalette.of(context);
    final runtime = widget.runtime;
    final designSession = widget.session.orchestratorDesignSession;
    final listenable = designSession != null
        ? Listenable.merge([runtime, designSession])
        : runtime;

    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) {
        final draft = runtime.draft;
        final isEditingExisting = draft?.isEditingExisting ?? false;
        final headerTitle = draft != null && draft.mode.name.trim().isNotEmpty
            ? (isEditingExisting
                  ? '编辑编排模式 · ${draft.mode.name}'
                  : '新建编排模式 · ${draft.mode.name}')
            : (isEditingExisting ? '编辑编排模式' : '新建编排模式');

        return Material(
          key: const ValueKey('orchestrator-design-overlay'),
          color: AppColors.background,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Crisp isolated header bar
              Container(
                height: 38,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  border: Border(bottom: BorderSide(color: p.border)),
                ),
                child: Row(
                  children: [
                    Icon(
                      Codicons.typeHierarchySub,
                      size: 13.5,
                      color: p.accent,
                    ),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        headerTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '独立设计层 · 不写入业务对话',
                      style: TextStyle(color: p.textFaint, fontSize: 11),
                    ),
                    const Spacer(),
                    if (widget.onCancelDesign != null) ...[
                      OrchestratorCompactButton(
                        key: const ValueKey('canvas-cancel-design-btn'),
                        label: '取消',
                        tone: OrchestratorButtonTone.ghost,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4.5,
                        ),
                        fontSize: 11.5,
                        onTap: widget.onCancelDesign,
                      ),
                      if (draft != null) const SizedBox(width: 6),
                    ],
                    if (draft != null)
                      OrchestratorCompactButton(
                        key: const ValueKey('canvas-save-btn'),
                        label: '保存并启用',
                        tone: OrchestratorButtonTone.primary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 4.5,
                        ),
                        fontSize: 11.5,
                        onTap: widget.onSaveDraft,
                      ),
                  ],
                ),
              ),

              // Upper blueprint canvas + optional lower ephemeral design dialogue
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final hasLiveStream =
                        designSession != null &&
                        (designSession.itemCount > 0 ||
                            designSession.isStreaming);
                    final offlineMsgs = runtime.designMessages;
                    final showStream = hasLiveStream || offlineMsgs.isNotEmpty;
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
      },
    );
  }
}
