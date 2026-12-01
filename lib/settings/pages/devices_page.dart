import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ide/ide_button.dart';
import '../../ide/ide_dialog.dart';
import '../../l10n/l10n.dart';
import '../../link/desktop_pairing_dialog.dart';
import '../../link/link_host.dart';
import '../../theme/codicons.dart';
import 'settings_widgets.dart';

class DeviceSettingsPage extends StatefulWidget {
  const DeviceSettingsPage({super.key, required this.host});

  final LinkHost host;

  @override
  State<DeviceSettingsPage> createState() => _DeviceSettingsPageState();
}

class _DeviceSettingsPageState extends State<DeviceSettingsPage> {
  bool _copying = false;
  bool _copied = false;
  bool _copyFailed = false;

  Future<void> _invite() async {
    setState(() {
      _copying = true;
      _copyFailed = false;
      _copied = false;
    });
    try {
      final offer = await widget.host.beginDesktopPairing();
      if (!mounted) return;
      if (offer == null) {
        setState(() => _copyFailed = true);
        return;
      }
      await Clipboard.setData(ClipboardData(text: offer.uri));
      if (mounted) setState(() => _copied = true);
    } on Object {
      if (mounted) setState(() => _copyFailed = true);
    } finally {
      if (mounted) setState(() => _copying = false);
    }
  }

  Future<void> _forget(String name, VoidCallback remove) async {
    final l10n = context.l10n;
    final confirmed = await showIdeDialog(
      context,
      message: l10n.desktopLinkForgetPrompt(name),
      buttons: [l10n.desktopLinkForget],
    );
    if (mounted && confirmed == 0) remove();
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    final l10n = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([host, host.desktops]),
      builder: (context, _) {
        final pending = host.desktopPending;
        return SettingsPage(
          title: l10n.settingsSectionDevices,
          children: [
            SettingsGroup(
              title: host.deviceName.isEmpty
                  ? l10n.sidebarThisMachine
                  : host.deviceName,
              children: [
                SettingsSwitchRow(
                  label: l10n.desktopLinkAllow,
                  description: l10n.desktopLinkAllowDescription,
                  value: host.desktopEnabled,
                  enabled: host.ready,
                  onChanged: (enabled) =>
                      unawaited(host.setDesktopEnabled(enabled)),
                ),
                if (pending == null)
                  SettingsRow(
                    label: l10n.desktopLinkInvite,
                    description: l10n.desktopLinkExpiry(
                      host.offerLifetime.inMinutes,
                    ),
                    below: [
                      if (_copyFailed) Text(l10n.desktopLinkUnableToConnect),
                      if (host.desktopOffer != null)
                        IdeButton(
                          label: l10n.commonCancel,
                          secondary: true,
                          onPressed: host.endDesktopPairing,
                        ),
                    ],
                    trailing: IdeButton(
                      label: _copied && host.desktopOffer != null
                          ? l10n.mobilePairCopied
                          : l10n.desktopLinkCopyInvite,
                      icon: Codicons.link,
                      spinning: _copying,
                      onPressed: host.ready && !_copying
                          ? () => unawaited(_invite())
                          : null,
                    ),
                  )
                else
                  SettingsRow(
                    label: l10n.desktopLinkVerify,
                    description: l10n.desktopLinkRequested(
                      pending.name.isEmpty
                          ? l10n.desktopLinkUnknownDevice
                          : pending.name,
                    ),
                    below: [
                      Text(l10n.desktopLinkVerifyHint),
                      DesktopSafetyCode(code: pending.code),
                      if (pending.approved)
                        Text(l10n.desktopLinkWaitingForClient),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          IdeButton(
                            label: l10n.commonCancel,
                            secondary: true,
                            onPressed: host.endDesktopPairing,
                          ),
                          IdeButton(
                            label: l10n.desktopLinkAllowConnection,
                            onPressed: pending.approved
                                ? null
                                : host.approveDesktopPairing,
                          ),
                        ],
                      ),
                    ],
                  ),
              ],
            ),
            SettingsGroup(
              title: l10n.desktopLinkHosts,
              children: [
                SettingsRow(
                  label: l10n.desktopLinkConnect,
                  description: l10n.desktopLinkPasteHint,
                  trailing: IdeButton(
                    label: l10n.desktopLinkConnectAction,
                    onPressed: host.ready
                        ? () => unawaited(
                            showDesktopPairing(context, host.desktops),
                          )
                        : null,
                  ),
                ),
                for (final linked in host.desktops.hosts)
                  SettingsRow(
                    label: linked.name,
                    trailing: IdeButton(
                      label: l10n.desktopLinkForget,
                      secondary: true,
                      onPressed: () => unawaited(
                        _forget(linked.name, () {
                          unawaited(host.desktops.forget(linked.id));
                        }),
                      ),
                    ),
                  ),
              ],
            ),
            if (host.desktopClients.isNotEmpty)
              SettingsGroup(
                title: l10n.desktopLinkClients,
                children: [
                  for (final MapEntry(:key, :value)
                      in host.desktopClients.entries)
                    SettingsRow(
                      label: value.isEmpty ? key.substring(0, 8) : value,
                      trailing: IdeButton(
                        label: l10n.desktopLinkForget,
                        secondary: true,
                        onPressed: () => unawaited(
                          _forget(
                            value.isEmpty ? key.substring(0, 8) : value,
                            () => host.forgetDesktopClient(key),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
          ],
        );
      },
    );
  }
}
