import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../ide/ide_hover.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/ui_zoom.dart';
import '../chat_models.dart';
import '../composer/message_recall_drag.dart';
import '../widgets/hover_builder.dart';
import 'panel_card.dart' show DockRadius;

/// Remembers which queued messages were expanded in each conversation across
/// switches.
final Expando<Set<String>> _rememberedQueueExpanded = Expando(
  'queue panel expanded',
);

/// The messages sent while the agent works, docked above the composer
/// until their turn: each to be clicked to preview in full, dragged into
/// another place, taken back to edit, sent at once (the turn running stopped
/// for it), or taken back.
class QueuePanel extends StatefulWidget {
  const QueuePanel({
    super.key,
    required this.messages,
    required this.onMove,
    required this.onEdit,
    required this.onSendNow,
    required this.onRemove,
    this.onSetHeld,
    this.isStreaming = true,
    this.stateKey,
  });

  /// With their ids, the next first.
  final List<(String, UserMessageItem)> messages;

  /// Puts the message [id] at [index] among those queued.
  final void Function(String id, int index) onMove;
  final ValueChanged<String> onEdit;
  final ValueChanged<String> onSendNow;
  final ValueChanged<String> onRemove;

  /// Marks message [id] as held (待定, won't auto-send) or resumes auto-send.
  final void Function(String id, bool held)? onSetHeld;

  /// Whether the agent currently has a turn running (affects Send Now tooltip).
  final bool isStreaming;

  /// Conversation object used to remember expanded items across switches.
  final Object? stateKey;

  @override
  State<QueuePanel> createState() => _QueuePanelState();
}

class _QueuePanelState extends State<QueuePanel> {
  final Set<String> _expanded = {};

  void _restoreExpanded() {
    _expanded.clear();
    if (widget.stateKey case final key?) {
      final saved = _rememberedQueueExpanded[key];
      if (saved != null && saved.isNotEmpty) {
        final ids = {for (final (id, _) in widget.messages) id};
        _expanded.addAll(saved.where(ids.contains));
      }
    }
  }

  void _saveExpanded() {
    if (widget.stateKey case final key?) {
      _rememberedQueueExpanded[key] = _expanded.isEmpty
          ? null
          : Set<String>.of(_expanded);
    }
  }

  @override
  void initState() {
    super.initState();
    _restoreExpanded();
  }

  @override
  void didUpdateWidget(QueuePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.stateKey, widget.stateKey)) {
      _restoreExpanded();
      return;
    }
    if (_expanded.isNotEmpty) {
      final ids = {for (final (id, _) in widget.messages) id};
      _expanded.removeWhere((id) => !ids.contains(id));
      _saveExpanded();
    }
  }

  void _toggle(String id) {
    setState(() {
      if (!_expanded.remove(id)) _expanded.add(id);
      _saveExpanded();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final messages = widget.messages;
    final heldCount = messages.where((m) => m.$2.held).length;
    final activeCount = messages.length - heldCount;
    final allHeld = activeCount == 0 && heldCount > 0;
    final headerText = heldCount == 0
        ? l10n.queuedMessages(messages.length)
        : allHeld
        ? l10n.queuedAllHeld(heldCount)
        : l10n.queuedMixed(activeCount, heldCount);
    final headerColor = allHeld ? AppColors.caution : AppColors.textMuted;
    // UiZoom.zoomed multiplies the media ratio by the window's UI scale.
    final viewRatio = View.of(context).devicePixelRatio;
    final zoom = MediaQuery.devicePixelRatioOf(context) / viewRatio;
    final borderRadius = BorderRadius.circular(DockRadius.card);
    return OpticalHoverRim.card(
      borderRadius: borderRadius,
      margin: const EdgeInsets.symmetric(horizontal: 10),
      enabled: true,
      fallbackDecoration: BoxDecoration(
        color: AppColors.bubbleFill,
        borderRadius: borderRadius,
        border: Border.all(color: AppColors.bubbleBorder()),
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 7, 12, 3),
              child: Row(
                children: [
                  Icon(
                    allHeld ? Codicons.debugPause : Icons.schedule_rounded,
                    size: 13,
                    color: headerColor,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    headerText,
                    style: TextStyle(
                      color: headerColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            _QueueViewport(
              zoom: zoom,
              maxHeight: _expanded.isEmpty ? 150 : 280,
              child: ReorderableListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(5, 0, 5, 5) * zoom,
                buildDefaultDragHandles: false,
                proxyDecorator: (child, index, animation) {
                  final proxy = Material(
                    color: AppColors.surface,
                    elevation: 3,
                    borderRadius: BorderRadius.circular(8 * zoom),
                    child: child,
                  );
                  return zoom == 1
                      ? proxy
                      : ExcludeSemantics(
                          child: _QueueDragProxy(zoom: zoom, child: proxy),
                        );
                },
                // The index given is where it goes, the one it came from
                // already taken out.
                onReorderItem: (oldIndex, newIndex) =>
                    widget.onMove(messages[oldIndex].$1, newIndex),
                children: [
                  for (var i = 0; i < messages.length; i++)
                    _QueuedRow(
                      key: ValueKey(messages[i].$1),
                      index: i,
                      zoom: zoom,
                      message: messages[i].$2,
                      isStreaming: widget.isStreaming,
                      expanded: _expanded.contains(messages[i].$1),
                      reorderable: messages.length > 1,
                      recallDragData: widget.stateKey == null
                          ? null
                          : MessageRecallDragData(
                              session: widget.stateKey!,
                              preview: messages[i].$2.text,
                              imageCount: messages[i].$2.images.length,
                              onRecall: () => widget.onEdit(messages[i].$1),
                            ),
                      onToggle: () => _toggle(messages[i].$1),
                      onEdit: () => widget.onEdit(messages[i].$1),
                      onSendNow: () => widget.onSendNow(messages[i].$1),
                      onRemove: () => widget.onRemove(messages[i].$1),
                      onSetHeld: widget.onSetHeld == null
                          ? null
                          : (held) => widget.onSetHeld!(messages[i].$1, held),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QueueViewport extends StatelessWidget {
  const _QueueViewport({
    required this.zoom,
    required this.maxHeight,
    required this.child,
  });

  final double zoom;
  final double maxHeight;
  final Widget child;

  // Flutter compares window pointer positions with the rows' local sizes.
  // Lay out the list in window units, but draw its rows at the UI zoom.
  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: maxHeight),
    child: UiZoom(scale: 1 / zoom, child: child),
  );
}

class _QueueDragProxy extends SingleChildRenderObjectWidget {
  const _QueueDragProxy({required this.zoom, required super.child});

  final double zoom;

  @override
  _RenderQueueDragProxy createRenderObject(BuildContext context) =>
      _RenderQueueDragProxy(
        Overlay.of(context).context.findRenderObject()! as RenderBox,
        zoom,
      );

  @override
  void updateRenderObject(BuildContext context, _RenderQueueDragProxy proxy) {
    proxy.zoom = zoom;
    proxy.markNeedsPaint();
  }
}

class _RenderQueueDragProxy extends RenderProxyBox {
  _RenderQueueDragProxy(this.overlay, this.zoom);

  final RenderBox overlay;
  double zoom;

  // Flutter lays out the proxy in window units, but the overlay treats them
  // as zoomed units. Undo that zoom around the overlay's origin, not the row's.
  Matrix4 get _correction {
    final origin = localToGlobal(Offset.zero, ancestor: overlay);
    final shift = origin / zoom - origin;
    return Matrix4.diagonal3Values(1 / zoom, 1 / zoom, 1)
      ..setTranslationRaw(shift.dx, shift.dy, 0);
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      context.pushTransform(needsCompositing, offset, _correction, super.paint);

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.multiply(_correction);

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) => false;
}

class _QueuedRow extends StatelessWidget {
  const _QueuedRow({
    super.key,
    required this.index,
    required this.zoom,
    required this.message,
    required this.isStreaming,
    required this.expanded,
    required this.reorderable,
    this.recallDragData,
    required this.onToggle,
    required this.onEdit,
    required this.onSendNow,
    required this.onRemove,
    this.onSetHeld,
  });

  /// Where it is in the queue.
  final int index;
  final double zoom;
  final UserMessageItem message;
  final bool isStreaming;
  final bool expanded;
  final bool reorderable;
  final MessageRecallDragData? recallDragData;
  final VoidCallback onToggle;
  final VoidCallback onEdit;
  final VoidCallback onSendNow;
  final VoidCallback onRemove;
  final ValueChanged<bool>? onSetHeld;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final held = message.held;
    final fullText = message.text.trim();
    final summary = fullText.replaceAll(RegExp(r'\s+'), ' ');
    final imagesLabel = message.images.isNotEmpty
        ? l10n.queuedImages(message.images.length)
        : null;
    final collapsedLabel = [
      if (summary.isNotEmpty) summary,
      ?imagesLabel,
    ].join(' · ');
    final row = HoverBuilder(
      builder: (context, hovered) => _draggable(
        context,
        Container(
          margin: held ? const EdgeInsets.symmetric(vertical: 1) : null,
          decoration: held
              ? BoxDecoration(
                  color: AppColors.caution.withValues(
                    alpha: hovered || expanded ? 0.14 : 0.08,
                  ),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: AppColors.caution.withValues(alpha: 0.28),
                  ),
                )
              : null,
          child: OpticalControlSurface(
            tier: OpticalControlTier.row,
            hovered: hovered,
            selected: expanded,
            enableHoverRim: false,
            showSelectedOutline: false,
            padding: const EdgeInsets.fromLTRB(4, 3, 4, 3),
            borderRadius: BorderRadius.circular(6),
            fallbackDecoration: BoxDecoration(
              color: held
                  ? null
                  : hovered || expanded
                  ? AppColors.bubbleHover
                  : null,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              crossAxisAlignment: expanded
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                // The handle says the row drags; the whole row does.
                Padding(
                  padding: EdgeInsets.only(top: expanded ? 3 : 0),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.grab,
                    child: Opacity(
                      opacity: hovered ? 0.9 : 0.45,
                      child: Icon(
                        Codicons.gripper,
                        size: 13,
                        color: held ? AppColors.caution : AppColors.textMuted,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                if (held) ...[
                  Padding(
                    padding: EdgeInsets.only(top: expanded ? 2 : 0),
                    child: _HeldBadge(label: l10n.queuedHeldBadge),
                  ),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  // A click previews the full message in place; editing is via
                  // the pencil button so tapping never pulls it out of order.
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onToggle,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: expanded
                          ? ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 160),
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 2,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (fullText.isNotEmpty)
                                      Text(
                                        fullText,
                                        style: TextStyle(
                                          color: AppColors.text,
                                          fontSize: 12.5,
                                          height: 1.4,
                                        ),
                                      ),
                                    if (imagesLabel != null) ...[
                                      if (fullText.isNotEmpty)
                                        const SizedBox(height: 4),
                                      Text(
                                        imagesLabel,
                                        style: TextStyle(
                                          color: AppColors.textMuted,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            )
                          : Text(
                              collapsedLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppColors.text,
                                fontSize: 12.5,
                              ),
                            ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                if (onSetHeld case final setHeld?)
                  _Action(
                    icon: held ? Codicons.play : Codicons.debugPause,
                    color: held ? AppColors.caution : null,
                    tooltip: held ? l10n.queuedUnhold : l10n.queuedHold,
                    onTap: () => setHeld(!held),
                  ),
                if (recallDragData case final dragData? when reorderable)
                  Draggable<MessageRecallDragData>(
                    data: dragData,
                    dragAnchorStrategy: pointerDragAnchorStrategy,
                    feedback: MessageRecallDragFeedback(data: dragData),
                    child: _Action(
                      icon: Codicons.edit,
                      tooltip: l10n.queuedEdit,
                      onTap: onEdit,
                    ),
                  )
                else
                  _Action(
                    icon: Codicons.edit,
                    tooltip: l10n.queuedEdit,
                    onTap: onEdit,
                  ),
                _Action(
                  icon: Codicons.arrowUp,
                  tooltip: isStreaming ? l10n.queuedSendNow : l10n.queuedSend,
                  onTap: onSendNow,
                ),
                _Action(
                  icon: Codicons.trash,
                  tooltip: l10n.queuedRemove,
                  onTap: onRemove,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return UiZoom(scale: zoom, child: row);
  }

  /// Drags the row to reorder when multiple messages are queued; when there is
  /// only one queued message, dragging it pulls it straight down into the
  /// composer to recall and edit.
  Widget _draggable(BuildContext context, Widget child) {
    if (!reorderable) {
      if (recallDragData case final dragData?) {
        return Draggable<MessageRecallDragData>(
          data: dragData,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          feedback: MessageRecallDragFeedback(data: dragData),
          childWhenDragging: Opacity(opacity: 0.35, child: child),
          child: child,
        );
      }
      return child;
    }
    return switch (Theme.of(context).platform) {
      TargetPlatform.iOS || TargetPlatform.android || TargetPlatform.fuchsia =>
        ReorderableDelayedDragStartListener(index: index, child: child),
      _ => ReorderableDragStartListener(index: index, child: child),
    };
  }
}

class _HeldBadge extends StatelessWidget {
  const _HeldBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
    decoration: BoxDecoration(
      color: AppColors.caution.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Codicons.debugPause, size: 10.5, color: AppColors.caution),
        const SizedBox(width: 3),
        Text(
          label,
          style: TextStyle(
            color: AppColors.caution,
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            height: 1.15,
          ),
        ),
      ],
    ),
  );
}

class _Action extends StatelessWidget {
  const _Action({
    required this.icon,
    required this.tooltip,
    this.color,
    this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final Color? color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return IdeHover(
      message: tooltip,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => Semantics(
          button: true,
          label: tooltip,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: OpticalControlSurface(
              tier: OpticalControlTier.ghost,
              hovered: hovered,
              padding: const EdgeInsets.all(3),
              margin: const EdgeInsets.only(left: 2),
              borderRadius: BorderRadius.circular(5),
              fallbackDecoration: BoxDecoration(
                color: hovered ? AppColors.bubbleHover : null,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Icon(
                icon,
                size: 14,
                color:
                    color ??
                    (ThemeSurfaceStyle.current != null && hovered
                        ? AppColors.textPrimary
                        : AppColors.textMuted),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
