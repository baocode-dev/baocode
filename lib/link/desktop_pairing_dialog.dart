import 'dart:async';

import 'package:bao_link/bao_link.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ide/ide_button.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import 'desktop_link.dart';

Future<void> showDesktopPairing(BuildContext context, DesktopLink link) =>
    showDialog<void>(
      context: context,
      builder: (_) => _DesktopPairingDialog(link: link),
    );

String desktopLinkError(AppLocalizations l10n, Object error) => switch (error) {
  LinkRemoteException(:final code) => switch (code) {
    'invalidLink' => l10n.desktopLinkInvalidInvite,
    'expiredLink' ||
    LinkErrors.badToken ||
    LinkErrors.notPairing => l10n.desktopLinkExpiredInvite,
    'sameDevice' => l10n.desktopLinkSameDevice,
    'desktopInvite' => l10n.desktopLinkNeedsDesktopInvite,
    LinkErrors.rejected => l10n.desktopLinkRejected,
    LinkErrors.busy => l10n.desktopLinkBusy,
    LinkErrors.unpaired => l10n.desktopLinkUnpaired,
    _ => l10n.desktopLinkUnableToConnect,
  },
  _ => l10n.desktopLinkUnableToConnect,
};

class _DesktopPairingDialog extends StatefulWidget {
  const _DesktopPairingDialog({required this.link});

  final DesktopLink link;

  @override
  State<_DesktopPairingDialog> createState() => _DesktopPairingDialogState();
}

class _DesktopPairingDialogState extends State<_DesktopPairingDialog> {
  final _text = TextEditingController();
  DesktopPairing? _pairing;
  bool _busy = false;
  Object? _error;

  Future<void> _paste() async {
    final clipboard = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted || clipboard?.text == null || _busy || _pairing != null) {
      return;
    }
    _text.text = clipboard!.text!.trim();
    setState(() => _error = null);
  }

  Future<void> _connect() async {
    if (_busy || _text.text.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final pairing = await widget.link.beginPairing(_text.text);
      if (!mounted) {
        widget.link.cancelPairing(pairing);
        return;
      }
      setState(() => _pairing = pairing);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirm(DesktopPairing pairing) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.link.confirmPairing(pairing);
      if (!mounted) return;
      _pairing = null;
      Navigator.pop(context);
    } on Object catch (error) {
      if (!mounted) return;
      widget.link.cancelPairing(pairing);
      setState(() {
        _pairing = null;
        _busy = false;
        _error = error;
      });
    }
  }

  @override
  void dispose() {
    if (_pairing case final pairing?) widget.link.cancelPairing(pairing);
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final pairing = _pairing;
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text(
        pairing == null ? l10n.desktopLinkConnect : l10n.desktopLinkVerify,
      ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (pairing == null) ...[
              Text(l10n.desktopLinkPasteHint),
              const SizedBox(height: 14),
              TextField(
                autofocus: true,
                controller: _text,
                enabled: !_busy,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) => setState(() => _error = null),
                onSubmitted: (_) => unawaited(_connect()),
                decoration: InputDecoration(
                  hintText: 'baocode://pair?d=…',
                  border: const OutlineInputBorder(),
                  suffixIcon: Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: IdeButton(
                      label: l10n.commonPaste,
                      onPressed: _busy ? null : () => unawaited(_paste()),
                      secondary: true,
                    ),
                  ),
                  suffixIconConstraints: const BoxConstraints(minHeight: 30),
                ),
              ),
            ] else ...[
              Text(
                pairing.host.name,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Text(l10n.desktopLinkVerifyHint),
              const SizedBox(height: 12),
              DesktopSafetyCode(code: pairing.code),
              if (_busy) ...[
                const SizedBox(height: 12),
                Text(l10n.desktopLinkWaitingForHost(pairing.host.name)),
              ],
            ],
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              Text(
                desktopLinkError(l10n, error),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        IdeButton(
          label: l10n.commonCancel,
          secondary: true,
          onPressed: () => Navigator.pop(context),
        ),
        IdeButton(
          label: pairing == null
              ? l10n.desktopLinkConnectAction
              : l10n.desktopLinkVerifyAccept,
          spinning: _busy,
          onPressed: _busy || (pairing == null && _text.text.trim().isEmpty)
              ? null
              : () =>
                    unawaited(pairing == null ? _connect() : _confirm(pairing)),
        ),
      ],
    );
  }
}

class DesktopSafetyCode extends StatelessWidget {
  const DesktopSafetyCode({super.key, required this.code});

  final List<String> code;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 6,
    runSpacing: 6,
    children: [
      for (final group in code)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: AppColors.code,
            border: Border.all(color: AppColors.bubbleBorder()),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            group,
            style: const TextStyle(
              fontFeatures: [FontFeature.tabularFigures()],
              fontSize: 19,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
    ],
  );
}
