import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../browser/embedded/browser_plugin.dart';
import '../../ide/ide_button.dart';
import '../../ide/ide_dialog.dart';
import '../../l10n/l10n.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import 'settings_widgets.dart';

/// [size] bytes, as a download's size reads: `120 MB`.
String _megabytes(int size) => '${(size / (1024 * 1024)).round()} MB';

/// Settings → Plugins: what BaoCode can have that it does not carry,
/// downloaded once the user asks for it and turned on and off here. The
/// built-in browser's (see [BrowserPlugin]) for now.
class PluginsSettingsPage extends StatelessWidget {
  const PluginsSettingsPage({super.key, this.browser});

  /// The built-in browser's; none where the app has none.
  final BrowserPlugin? browser;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final browser = this.browser;
    return SettingsPage(
      title: l10n.settingsSectionPlugins,
      description: l10n.pluginsDescription,
      children: [
        if (browser != null)
          BrowserPluginCard(plugin: browser)
        else
          SettingsCard(children: [SettingsRow(label: l10n.pluginsNone)]),
      ],
    );
  }
}

/// The built-in browser's card: what it is and how big, its download (and
/// its progress), then once downloaded whether it is on, and deleting it.
class BrowserPluginCard extends StatefulWidget {
  const BrowserPluginCard({super.key, required this.plugin});

  final BrowserPlugin plugin;

  @override
  State<BrowserPluginCard> createState() => _BrowserPluginCardState();
}

class _BrowserPluginCardState extends State<BrowserPluginCard> {
  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    await widget.plugin.init();
    if (!widget.plugin.installed) await widget.plugin.check();
  }

  Future<void> _uninstall(BuildContext context) async {
    final l10n = context.l10n;
    final chosen = await showIdeDialog(
      context,
      message: l10n.browserPluginDeleteConfirm,
      detail: l10n.browserPluginDeleteDetail,
      buttons: [l10n.browserPluginDelete],
    );
    if (chosen == 0) await widget.plugin.uninstall();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.plugin, widget.plugin.browser]),
    builder: (context, _) {
      final l10n = context.l10n;
      final plugin = widget.plugin;
      final progress = plugin.progress;
      final error = plugin.error;
      final muted = SettingsText.description;
      if (!plugin.supported) {
        return SettingsCard(
          children: [
            SettingsRow(
              label: l10n.browserPluginName,
              description: l10n.browserPluginUnsupported,
            ),
          ],
        );
      }
      return SettingsCard(
        children: [
          SettingsRow(
            label: l10n.browserPluginName,
            description: l10n.browserPluginDescription(BrowserPlugin.version),
            below: [
              if (progress != null) ...[
                Text(
                  l10n.browserPluginDownloading((progress * 100).round()),
                  style: muted,
                ),
                _Bar(value: progress),
              ] else
                Text(
                  plugin.installed
                      ? l10n.browserPluginInstalled
                      : l10n.browserPluginNotInstalled,
                  style: muted,
                ),
              if (plugin.restartNeeded)
                Text(l10n.browserPluginRestart, style: muted),
              if (error != null)
                Text(
                  l10n.browserPluginFailed(error),
                  style: muted.copyWith(color: themeColors['errorForeground']),
                ),
            ],
            trailing: plugin.installed
                ? SettingsSwitch(
                    value: plugin.enabled,
                    enabled: !plugin.busy,
                    semanticLabel: l10n.browserPluginName,
                    onChanged: (on) => unawaited(plugin.setEnabled(on)),
                  )
                : IdeButton(
                    label: switch (plugin.file) {
                      final file? => l10n.browserPluginInstallSize(
                        _megabytes(file.size),
                      ),
                      null => l10n.browserPluginInstall,
                    },
                    onPressed: plugin.busy
                        ? null
                        : () => unawaited(plugin.install()),
                  ),
          ),
          if (plugin.installed)
            SettingsRow(
              label: l10n.browserPluginDelete,
              description: l10n.browserPluginDeleteDescription,
              trailing: IdeButton(
                label: l10n.browserPluginDelete,
                secondary: true,
                onPressed: plugin.busy
                    ? null
                    : () => unawaited(_uninstall(context)),
              ),
            ),
        ],
      );
    },
  );
}

/// How much of a download has come, as a thin bar.
class _Bar extends StatelessWidget {
  const _Bar({required this.value});

  final double value;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(2),
    child: SizedBox(
      height: 4,
      width: 240,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: themeColors['progressBar.background'].withValues(alpha: 0.2),
          ),
          FractionallySizedBox(
            alignment: AlignmentDirectional.centerStart,
            widthFactor: value.clamp(0, 1),
            child: ColoredBox(color: themeColors['progressBar.background']),
          ),
        ],
      ),
    ),
  );
}
