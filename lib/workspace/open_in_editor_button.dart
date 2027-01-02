import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat/chat_keys.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/widgets/hover_builder.dart';
import '../icons/editor_icons.dart';
import '../ide/ide_hover.dart';
import '../keybindings/chat_keybindings.dart';
import '../l10n/l10n.dart';
import '../sidebar/sidebar_menu.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/thickness_border.dart';
import 'back_to_chat_button.dart';
import 'editor_launcher.dart';
import 'workspace.dart';

/// Split button for the title bar: opens [project] in the preferred editor
/// (the Fast Ide layout, or an app); its chevron switches which editor that
/// is (without opening it, and remembered), or copies the path. Shares the
/// lifted surface and thickness border of the sidebar's New Chat button and
/// the IDE's [BackToChatButton], and matches the latter's width so the
/// layout switches between them without a jump.
class OpenInEditorButton extends StatefulWidget {
  const OpenInEditorButton({
    super.key,
    required this.workspace,
    required this.project,
    this.agent,
    this.onOpenIde,
    this.compact = false,
  });

  final Workspace workspace;
  final Project project;

  /// The agent whose chat the IDE opens with [project]; null: the focused
  /// one's, where it is this project's.
  final AgentThread? agent;

  /// Shows the IDE in place of the workspace's (an agent's window has its
  /// own: see Workbench); null, the workspace's.
  final VoidCallback? onOpenIde;

  /// When true (narrow Windows/Linux header), shows only the editor icon and
  /// chevron so the conversation title retains readable width.
  final bool compact;

  /// Opens a project in an editor; replaceable under test.
  @visibleForTesting
  static Future<bool> Function(Editor editor, String path) launch =
      openInEditor;

  @override
  State<OpenInEditorButton> createState() => _OpenInEditorButtonState();
}

class _OpenInEditorButtonState extends State<OpenInEditorButton> {
  bool _hovered = false;
  bool _pressed = false;

  void _open(Editor editor) {
    // A remote project's files are not this machine's: only the IDE's own
    // opens them.
    if (editor == Editor.fastIde || widget.project.host != null) {
      if (widget.onOpenIde case final open?) return open();
      // The project in the IDE, with the agent's chat there.
      final thread =
          widget.agent ??
          (widget.workspace.current?.project == widget.project
              ? widget.workspace.current
              : null);
      if (thread != null) {
        widget.workspace.openInIde(thread);
      } else {
        widget.workspace
          ..openIdeFolder(widget.project.path)
          ..layout = WorkspaceLayout.ide;
      }
    } else {
      OpenInEditorButton.launch(editor, widget.project.path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final editor = widget.workspace.preferredEditor;
    final open = context.l10n.workspaceOpenIn(
      editor.localizedPlatformLabel(context.l10n),
    );
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = AppColors.text;
    final rail = AppColors.background;
    final baseSurface = ThicknessBorderDecoration.controlSurface(
      background: rail,
      isDark: isDark,
    );
    final hoverSurface = ThicknessBorderDecoration.controlSurface(
      background: rail,
      isDark: isDark,
      hovered: true,
    );
    return SidebarMenu(
      width: 200,
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      items: () => [
        for (final option in Editor.availableEditors)
          SidebarMenuItem(
            option.localizedPlatformLabel(context.l10n),
            icon: option == Editor.fastIde ? option.icon : null,
            leading: option == Editor.fastIde
                ? null
                : EditorIcon(option, size: 16),
            checked: option == widget.workspace.preferredEditor,
            onSelected: () => widget.workspace.preferredEditor = option,
          ),
        SidebarMenuItem(
          context.l10n.workspaceCopyPath,
          leading: const CopyPathIcon(size: 16),
          onSelected: () =>
              Clipboard.setData(ClipboardData(text: widget.project.path)),
        ),
      ],
      builder: (context, menu) {
        final style = ThemeSurfaceStyle.current;
        final width = widget.compact ? 0.0 : titleBarSwitchWidth(context);
        final row = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              // The label's part fills what the chevron leaves.
              constraints: BoxConstraints(
                minWidth: widget.compact
                    ? 0
                    : math.max(0, width - 2 - openInEditorChevronWidth),
              ),
              child: _Segment(
                semanticsLabel: open,
                // The Fast Ide's with the keys of Open in Fast Ide, which
                // does the same; an app's has none.
                tooltip: editor == Editor.fastIde
                    ? ChatKeys.titleWithKey(
                        open,
                        ChatCommandIds.openIde,
                        ChatKeys.chatLayout,
                      )
                    : open,
                onTap: () => _open(editor),
                onPressedChanged: (pressed) =>
                    setState(() => _pressed = pressed),
                hoverColor: hoverSurface,
                padding: widget.compact
                    ? const EdgeInsets.symmetric(horizontal: 6)
                    : const EdgeInsets.only(left: 8, right: 6),
                borderRadius: const BorderRadius.horizontal(
                  left: Radius.circular(5),
                ),
                glassStyle: style,
                childBuilder: (fg) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (editor == Editor.fastIde)
                      Icon(editor.icon, size: 16, color: fg)
                    else
                      EditorIcon(editor, size: 15),
                    if (!widget.compact) ...[
                      SizedBox(width: editor == Editor.fastIde ? 4 : 5),
                      Text(
                        editor.localizedPlatformLabel(context.l10n),
                        style: TextStyle(
                          color: fg,
                          fontSize: 12,
                          height: 16 / 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            // As IdeButton's split button has it.
            Container(
              width: 1,
              height: style != null ? 14 : 12,
              color: style != null
                  ? const Color(0x18FFFFFF)
                  : foreground.withValues(alpha: isDark ? 0.14 : 0.12),
            ),
            _Segment(
              semanticsLabel: context.l10n.workspaceChooseEditor,
              active: menu.isOpen,
              onTap: menu.open,
              onPressedChanged: (pressed) => setState(() => _pressed = pressed),
              hoverColor: hoverSurface,
              padding: const EdgeInsets.only(left: 3, right: 4),
              borderRadius: const BorderRadius.horizontal(
                right: Radius.circular(5),
              ),
              glassStyle: style,
              childBuilder: (fg) =>
                  Icon(Codicons.chevronDown, size: 14, color: fg),
            ),
          ],
        );
        return MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: width),
            child: style != null
                ? OpticalControlSurface(
                    tier: OpticalControlTier.glass,
                    hovered: _hovered || menu.isOpen,
                    pressed: _pressed,
                    height: 22,
                    child: row,
                  )
                : AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    transform: Matrix4.translationValues(
                      0,
                      _pressed ? 0.5 : 0,
                      0,
                    ),
                    height: 22,
                    decoration: ThicknessBorderDecoration.fromSurface(
                      color: baseSurface,
                      borderRadius: 6,
                      isDark: isDark,
                      emphasized: _hovered || menu.isOpen,
                    ),
                    child: row,
                  ),
          ),
        );
      },
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({
    required this.semanticsLabel,
    required this.onTap,
    required this.padding,
    required this.borderRadius,
    required this.childBuilder,
    required this.hoverColor,
    this.onPressedChanged,
    this.glassStyle,
    this.tooltip,
    this.active = false,
  });

  final String semanticsLabel;

  /// Its hover's text: [semanticsLabel] by default.
  final String? tooltip;
  final VoidCallback onTap;
  final ValueChanged<bool>? onPressedChanged;
  final Color hoverColor;
  final EdgeInsets padding;
  final BorderRadius borderRadius;
  final Widget Function(Color foreground) childBuilder;
  final ThemeSurfaceStyle? glassStyle;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final style = glassStyle;
    return IdeHover(
      message: tooltip ?? semanticsLabel,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: semanticsLabel,
        excludeSemantics: true,
        child: HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) {
            final lit = active || hovered;
            final fg = style != null
                ? (lit ? AppColors.textPrimary : AppColors.textMuted)
                : AppColors.text;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              onTapDown: (_) => onPressedChanged?.call(true),
              onTapUp: (_) => onPressedChanged?.call(false),
              onTapCancel: () => onPressedChanged?.call(false),
              child: Container(
                padding: padding,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: !lit
                      ? Colors.transparent
                      : style != null
                      ? const Color(0x11FFFFFF)
                      : hoverColor,
                  borderRadius: borderRadius,
                ),
                child: childBuilder(fg),
              ),
            );
          },
        ),
      ),
    );
  }
}
