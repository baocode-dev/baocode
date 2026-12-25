import 'dart:async';

import 'package:flutter/material.dart';

import '../../ide/ide_hover.dart';
import '../../ide/ide_spinning.dart';
import '../../ide/ide_switch.dart';
import '../../kernel/kernel_types.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../widgets/hover_builder.dart';
import 'interaction_panel.dart';
import 'panel_card.dart';

/// Modal area, opened from the composer: the MCP servers the agent uses,
/// whether each is up, and what to do about one that is not.
class McpServersPanel extends StatelessWidget {
  const McpServersPanel({
    super.key,
    required this.servers,
    required this.onClose,
    required this.onRefresh,
    required this.onSetEnabled,
    required this.onReconnect,
    required this.onSignIn,
  });

  final List<McpServer> servers;
  final VoidCallback onClose;
  final FutureOr<void> Function() onRefresh;
  final void Function(McpServer server, bool enabled) onSetEnabled;
  final ValueChanged<McpServer> onReconnect;
  final ValueChanged<McpServer> onSignIn;

  @override
  Widget build(BuildContext context) {
    final connected = servers
        .where((server) => server.status == McpServerStatus.connected)
        .length;
    return PanelCard(
      header: Row(
        children: [
          Text(
            context.l10n.mcpServers,
            style: TextStyle(
              color: AppColors.text,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(width: 8),
          if (servers.isNotEmpty)
            Text(
              context.l10n.mcpConnectedOf(connected, servers.length),
              style: TextStyle(color: AppColors.textFaint, fontSize: 11),
            ),
          const Spacer(),
          _HeaderIcon(
            icon: Icons.refresh_rounded,
            tooltip: context.l10n.mcpRefresh,
            onTap: onRefresh,
          ),
          const SizedBox(width: 8),
          _HeaderIcon(
            icon: Icons.close_rounded,
            tooltip: context.l10n.commonClose,
            onTap: onClose,
          ),
        ],
      ),
      child: servers.isEmpty
          ? Padding(
              padding: EdgeInsets.fromLTRB(4, 4, 4, 2),
              child: Text(
                context.l10n.mcpNoServers,
                style: TextStyle(color: AppColors.textFaint, fontSize: 12),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final server in servers)
                  _ServerRow(
                    server: server,
                    onSetEnabled: (enabled) => onSetEnabled(server, enabled),
                    onReconnect: () => onReconnect(server),
                    onSignIn: () => onSignIn(server),
                  ),
              ],
            ),
    );
  }
}

class _ServerRow extends StatelessWidget {
  const _ServerRow({
    required this.server,
    required this.onSetEnabled,
    required this.onReconnect,
    required this.onSignIn,
  });

  final McpServer server;
  final ValueChanged<bool> onSetEnabled;
  final VoidCallback onReconnect;
  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) {
    // As upstream's MCP server list.
    final colors = themeColors;
    final l10n = context.l10n;
    final (color, label) = switch (server.status) {
      McpServerStatus.connected => (colors['charts.green'], l10n.mcpConnected),
      McpServerStatus.pending => (
        colors['progressBar.background'],
        l10n.mcpConnecting,
      ),
      McpServerStatus.failed => (colors['errorForeground'], l10n.mcpFailed),
      McpServerStatus.needsAuth => (
        colors['list.warningForeground'],
        l10n.mcpNeedsSignIn,
      ),
      McpServerStatus.disabled => (AppColors.textFaint, l10n.mcpDisabled),
    };
    final details = [
      ?server.scope,
      if (server.tools.isNotEmpty) l10n.chatToolCount(server.tools.length),
      if (server.version case final version?) 'v$version',
    ].join(' · ');
    final action = switch (server.status) {
      McpServerStatus.failed => PanelButton(
        label: l10n.mcpReconnect,
        onTap: onReconnect,
      ),
      McpServerStatus.needsAuth => PanelButton(
        label: l10n.mcpSignIn,
        primary: true,
        onTap: onSignIn,
      ),
      _ => null,
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 5, 0, 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        server.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: AppColors.text, fontSize: 13),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(label, style: TextStyle(color: color, fontSize: 11.5)),
                  ],
                ),
                if (details.isNotEmpty)
                  Text(
                    details,
                    style: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11.5,
                    ),
                  ),
                if (server.error case final error?
                    when server.status == McpServerStatus.failed)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      error,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontFamily: AppFonts.mono,
                        fontFamilyFallback: AppFonts.monoFallbacks,
                        fontSize: 11,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (action != null) ...[const SizedBox(width: 8), action],
          const SizedBox(width: 8),
          IdeHover(
            message: server.status == McpServerStatus.disabled
                ? l10n.mcpEnable
                : l10n.mcpDisable,
            child: IdeSwitch(
              value: server.status != McpServerStatus.disabled,
              enabled: server.status != McpServerStatus.pending,
              semanticLabel: server.name,
              onChanged: onSetEnabled,
            ),
          ),
        ],
      ),
    );
  }
}

class _HeaderIcon extends StatefulWidget {
  const _HeaderIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final FutureOr<void> Function() onTap;

  @override
  State<_HeaderIcon> createState() => _HeaderIconState();
}

class _HeaderIconState extends State<_HeaderIcon> {
  bool _running = false;
  int _spinTrigger = 0;

  bool get _spinOnTap => IdeRefreshSpin.isRefreshIcon(widget.icon);

  void _handleTap() {
    if (_running) return;
    final result = widget.onTap();
    if (!mounted) return;
    if (!_spinOnTap) {
      if (result is Future<void>) unawaited(result);
      return;
    }
    if (result is Future<void>) {
      setState(() {
        _running = true;
        _spinTrigger++;
      });
      unawaited(_track(result));
    } else {
      setState(() => _spinTrigger++);
    }
  }

  Future<void> _track(Future<void> future) async {
    try {
      await future;
    } finally {
      if (mounted) {
        setState(() => _running = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return IdeHover(
      message: widget.tooltip,
      child: HoverBuilder(
        cursor: _running ? MouseCursor.defer : SystemMouseCursors.click,
        builder: (context, hovered) {
          final rawIcon = Icon(
            widget.icon,
            size: 15,
            color: hovered && !_running
                ? (ThemeSurfaceStyle.current != null
                      ? AppColors.textPrimary
                      : AppColors.text)
                : AppColors.textMuted,
          );
          final childIcon = _spinOnTap
              ? IdeRefreshSpin(
                  spinning: _running,
                  trigger: _spinTrigger,
                  child: rawIcon,
                )
              : rawIcon;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _running ? null : _handleTap,
            child: OpticalControlSurface(
              tier: OpticalControlTier.ghost,
              hovered: hovered && !_running,
              enabled: !_running,
              padding: ThemeSurfaceStyle.current != null
                  ? const EdgeInsets.all(2)
                  : null,
              borderRadius: BorderRadius.circular(4),
              child: childIcon,
            ),
          );
        },
      ),
    );
  }
}
