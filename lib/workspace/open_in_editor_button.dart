import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat/chat_keys.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/widgets/hover_builder.dart';
import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../keybindings/chat_keybindings.dart';
import '../l10n/l10n.dart';
import '../sidebar/sidebar_menu.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import 'back_to_chat_button.dart';
import 'editor_launcher.dart';
import 'workspace.dart';

/// Split button for the title bar: opens [project] in the preferred editor
/// (the Fast Ide layout, or an app); its chevron switches which editor that
/// is (without opening it, and remembered), or copies the path. In the
/// colors of the IDE's [BackToChatButton], its counterpart there, and as
/// wide: the layout switches between them without a jump.
class OpenInEditorButton extends StatelessWidget {
  const OpenInEditorButton({
    super.key,
    required this.workspace,
    required this.project,
    this.agent,
    this.onOpenIde,
  });

  final Workspace workspace;
  final Project project;

  /// The agent whose chat the IDE opens with [project]; null: the focused
  /// one's, where it is this project's.
  final AgentThread? agent;

  /// Shows the IDE in place of the workspace's (an agent's window has its
  /// own: see Workbench); null, the workspace's.
  final VoidCallback? onOpenIde;

  /// Opens a project in an editor; replaceable under test.
  @visibleForTesting
  static Future<bool> Function(Editor editor, String path) launch =
      openInEditor;

  void _open(Editor editor) {
    // A remote project's files are not this machine's: only the IDE's own
    // opens them.
    if (editor == Editor.fastIde || project.host != null) {
      if (onOpenIde case final open?) return open();
      // The project in the IDE, with the agent's chat there.
      final thread =
          agent ??
          (workspace.current?.project == project ? workspace.current : null);
      if (thread != null) {
        workspace.openInIde(thread);
      } else {
        workspace
          ..openIdeFolder(project.path)
          ..layout = WorkspaceLayout.ide;
      }
    } else {
      launch(editor, project.path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final editor = workspace.preferredEditor;
    final open = context.l10n.workspaceOpenIn(
      editor.localizedPlatformLabel(context.l10n),
    );
    return SidebarMenu(
      width: 200,
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      items: () => [
        for (final option in Editor.availableEditors)
          SidebarMenuItem(
            option.localizedPlatformLabel(context.l10n),
            icon: option.icon,
            checked: option == workspace.preferredEditor,
            onSelected: () => workspace.preferredEditor = option,
          ),
        SidebarMenuItem(
          context.l10n.workspaceCopyPath,
          icon: Codicons.copy,
          onSelected: () =>
              Clipboard.setData(ClipboardData(text: project.path)),
        ),
      ],
      builder: (context, menu) {
        final style = ThemeSurfaceStyle.current;
        final foreground = style != null
            ? AppColors.textMuted
            : IdeButtonColors.foreground;
        final width = titleBarSwitchWidth(context);
        final radius = BorderRadius.circular(style != null ? 6 : 4);
        final innerRadius = style != null ? 5.0 : 3.0;
        final button = Container(
          height: 22,
          constraints: BoxConstraints(minWidth: width),
          decoration: BoxDecoration(
            color: style != null ? null : IdeButtonColors.background,
            gradient: style != null
                ? LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [style.glassButtonTop, style.glassButtonBottom],
                  )
                : null,
            borderRadius: radius,
            border: style == null
                ? Border.all(color: IdeButtonColors.border)
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                // The label's part fills what the chevron leaves.
                constraints: BoxConstraints(
                  minWidth: math.max(0, width - 2 - openInEditorChevronWidth),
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
                  padding: const EdgeInsets.only(left: 8, right: 6),
                  borderRadius: BorderRadius.horizontal(
                    left: Radius.circular(innerRadius),
                  ),
                  glassStyle: style,
                  childBuilder: (fg) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(editor.icon, size: 16, color: fg),
                      const SizedBox(width: 4),
                      Text(
                        editor.localizedPlatformLabel(context.l10n),
                        style: TextStyle(
                          color: fg,
                          fontSize: 12,
                          height: 16 / 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // As IdeButton's split button has it.
              Container(
                width: 1,
                height: 14,
                color: style != null
                    ? const Color(0x18FFFFFF)
                    : foreground.withValues(alpha: 0.25),
              ),
              _Segment(
                semanticsLabel: context.l10n.workspaceChooseEditor,
                active: menu.isOpen,
                onTap: menu.open,
                padding: const EdgeInsets.only(left: 3, right: 4),
                borderRadius: BorderRadius.horizontal(
                  right: Radius.circular(innerRadius),
                ),
                glassStyle: style,
                // As IdeButton's split button has it.
                childBuilder: (fg) =>
                    Icon(Codicons.chevronDown, size: 14, color: fg),
              ),
            ],
          ),
        );
        return style != null
            ? OpticalHoverRim(
                scale: SpecularScale.compact,
                borderRadius: radius,
                showStaticRim: true,
                staticRimTopColor: const Color(0x1CFFFFFF),
                staticRimBottomColor: const Color(0x0AFFFFFF),
                showInnerTopHighlight: true,
                outsetShadows: style.elev1Shadows,
                child: button,
              )
            : button;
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
    this.glassStyle,
    this.tooltip,
    this.active = false,
  });

  final String semanticsLabel;

  /// Its hover's text: [semanticsLabel] by default.
  final String? tooltip;
  final VoidCallback onTap;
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
                : IdeButtonColors.foreground;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Container(
                padding: padding,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: !lit
                      ? Colors.transparent
                      : style != null
                      ? const Color(0x11FFFFFF)
                      : IdeButtonColors.hoverBackground,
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
