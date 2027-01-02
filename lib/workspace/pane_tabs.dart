import 'package:flutter/gestures.dart' show kMiddleMouseButton;
import 'package:flutter/material.dart';

import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/hover_scroll_text.dart';
import '../ide/ide_chat_title.dart' show IdeThreadIcon;
import '../ide/ide_hover.dart';
import '../ide/tab_strip_scroll.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import 'chat_drag.dart';
import 'thread_status_mark.dart';
import 'workspace.dart';

/// A pane's agents as tabs in its title bar, in place of its title: as
/// the bar's buttons are, without the editor tabs' borders. The one shown
/// is filled; a click shows another, its close button (or a middle click)
/// closes it, a right click opens its menu, and dragging one out splits it
/// into its own pane (or moves it into another).
class PaneTabs extends StatefulWidget {
  const PaneTabs({
    super.key,
    required this.tabs,
    required this.shown,
    required this.onSelect,
    required this.onClose,
    required this.onMenu,
    this.drag,
  });

  final List<AgentThread> tabs;
  final AgentThread shown;
  final ValueChanged<AgentThread> onSelect;
  final ValueChanged<AgentThread> onClose;
  final void Function(AgentThread tab, Offset position) onMenu;
  final ChatDrag? drag;

  @override
  State<PaneTabs> createState() => _PaneTabsState();
}

class _PaneTabsState extends State<PaneTabs> {
  final _scroll = ScrollController();
  final _shownKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _scheduleReveal();
  }

  @override
  void didUpdateWidget(PaneTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.shown, widget.shown) ||
        oldWidget.tabs.length != widget.tabs.length) {
      _scheduleReveal();
    }
  }

  void _scheduleReveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_shownKey.currentContext case final tab?) TabStripScroll.reveal(tab);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TabStripScroll(
    controller: _scroll,
    child: Row(
      children: [
        for (final (i, tab) in widget.tabs.indexed) ...[
          if (i > 0) const SizedBox(width: 2),
          _PaneTab(
            key: identical(tab, widget.shown) ? _shownKey : ObjectKey(tab),
            tab: tab,
            active: identical(tab, widget.shown),
            onSelect: () => widget.onSelect(tab),
            onClose: () => widget.onClose(tab),
            onMenu: (position) => widget.onMenu(tab, position),
            drag: widget.drag,
          ),
        ],
      ],
    ),
  );
}

class _PaneTab extends StatelessWidget {
  const _PaneTab({
    super.key,
    required this.tab,
    required this.active,
    required this.onSelect,
    required this.onClose,
    required this.onMenu,
    this.drag,
  });

  final AgentThread tab;
  final bool active;
  final VoidCallback onSelect;
  final VoidCallback onClose;
  final ValueChanged<Offset> onMenu;
  final ChatDrag? drag;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    return ChatDragSource(
      drag: drag,
      thread: tab,
      detach: true,
      child: ThreadStatusBuilder(
        tab,
        (context, indicator) => HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) {
            final foreground = active || hovered
                ? AppColors.textPrimary
                : AppColors.textMuted;
            // The close button while hovered or shown; else what its agent
            // is waiting on, if anything.
            final mark = switch (indicator) {
              ThreadIndicator.needsInput ||
              ThreadIndicator.unread ||
              ThreadIndicator.pending => ThreadStatusMark.indicator(indicator),
              _ => null,
            };
            final style = ThemeSurfaceStyle.current;
            final tabBox = Listener(
              onPointerDown: (event) {
                if (event.buttons & kMiddleMouseButton != 0) onClose();
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onSelect,
                onSecondaryTapUp: (details) => onMenu(details.globalPosition),
                child: Container(
                  height: 22,
                  constraints: const BoxConstraints(maxWidth: 220),
                  padding: const EdgeInsets.only(left: 7, right: 3),
                  decoration: style != null
                      ? null
                      : BoxDecoration(
                          color: active
                              ? colors['list.inactiveSelectionBackground']
                              : hovered
                              ? colors['toolbar.hoverBackground']
                              : null,
                          borderRadius: BorderRadius.circular(5),
                        ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconTheme.merge(
                        data: IconThemeData(size: 14, color: foreground),
                        child: SizedBox.square(
                          dimension: 16,
                          child: Center(child: IdeThreadIcon(tab)),
                        ),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        // Too long for the tab: scrolled to the rest while
                        // hovered, back to its start once left.
                        child: HoverScrollText(
                          tab.localizedTitle(l10n),
                          style: TextStyle(
                            color: foreground,
                            fontSize: 12,
                            fontWeight: active ? FontWeight.w500 : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      SizedBox.square(
                        dimension: 16,
                        child: hovered || (active && mark == null)
                            ? IdeHover(
                                message: l10n.commonClose,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: onClose,
                                  child: Icon(
                                    Codicons.close,
                                    size: 12,
                                    color: foreground,
                                  ),
                                ),
                              )
                            : Center(child: mark),
                      ),
                    ],
                  ),
                ),
              ),
            );
            return OpticalControlSurface.tab(
              borderRadius: BorderRadius.circular(5),
              hovered: hovered,
              selected: active,
              child: tabBox,
            );
          },
        ),
      ),
    );
  }
}
