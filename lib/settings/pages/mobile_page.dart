import 'dart:async';
import 'dart:io';

import 'package:bao_link/bao_link.dart';
import 'package:bao_screen/bao_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../ide/ide_button.dart';
import '../../ide/ide_hover.dart';
import '../../ide/ide_menu.dart';
import '../../l10n/l10n.dart';
import '../../link/link_host.dart';
import '../../link/phone_downloads.dart';
import '../../link/privacy_screen_store.dart';
import '../../link/qr_view.dart';
import '../../models/model_providers.dart';
import '../../platform/app_platform.dart';
import '../../platform/event_log.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../workspace/editor_launcher.dart' show openExternal;
import '../../workspace/window_controls.dart';
import 'settings_dropdown.dart';
import 'settings_widgets.dart';

/// Settings → Mobile: whether phones may connect, how this computer stands
/// with its relays (and relays of one's own), pairing one by QR code, and the
/// phones paired, each with its path while connected.
class MobileSettingsPage extends StatefulWidget {
  const MobileSettingsPage({
    super.key,
    required this.host,
    this.pickPrivacyFile,
    this.privacyStore,
  });

  final LinkHost host;
  final Future<String?> Function()? pickPrivacyFile;
  final PrivacyScreenStore? privacyStore;

  @override
  State<MobileSettingsPage> createState() => _MobileSettingsPageState();
}

class _MobileSettingsPageState extends State<MobileSettingsPage>
    with WidgetsBindingObserver {
  bool _copied = false;
  Timer? _copiedTimer;
  bool _pairingBusy = false;

  /// The relays' settings shown: folded at first, as few change them.
  bool _relaysOpen = false;

  /// Custom picked to add, its address not yet given; and what is wrong
  /// with the address typed.
  bool _customPicked = false;
  String? _customError;

  /// What is wrong with the direct port typed.
  String? _portError;

  /// What is wrong with the public address / DDNS typed.
  String? _publicAddressError;

  /// Inline AI prompt editor & status for privacy screen generation.
  bool _privacyPromptOpen = false;
  bool _privacyBusy = false;
  String? _privacyError;
  final FocusNode _privacyPromptFocus = FocusNode();
  late final TextEditingController _privacyPromptController =
      TextEditingController(text: widget.host.privacyScreenConfig.prompt ?? '');

  /// Ticks while a code shows, for it to say when it expired, and while
  /// phones are connected, for their round trips.
  Timer? _ticker;

  LinkHost get _host => widget.host;
  PrivacyScreenStore get _privacyStore =>
      widget.privacyStore ?? PrivacyScreenStore.instance;
  MeshSettingsBridge? _attachedMesh;

  void _syncMeshListener() {
    final next = _host.meshSettings;
    if (identical(_attachedMesh, next)) return;
    _attachedMesh?.removeListener(_changed);
    _attachedMesh = next;
    _attachedMesh?.addListener(_changed);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _host.addListener(_changed);
    _syncMeshListener();
    unawaited(_host.refresh());
    unawaited(_host.screenHost.refreshPrivacyScreenSupport());
    if (AppPlatform.isMacOS) {
      unawaited(_host.screenHost.refreshPermissions());
    }
    if (AppPlatform.isWindows) {
      unawaited(_host.screenHost.refreshVirtualDisplayStatus());
    }
    _ticker = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_host.offer != null || _host.phones.any(_connected)) setState(() {});
    });
  }

  Future<void> _beginPairing() async {
    if (_pairingBusy) return;
    setState(() => _pairingBusy = true);
    try {
      await _host.beginPairing();
    } finally {
      if (mounted) setState(() => _pairingBusy = false);
    }
  }

  bool _connected(PairedPhone phone) => _host.isConnected(phone.id);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && AppPlatform.isMacOS) {
      unawaited(_host.screenHost.refreshPermissions());
    }
    if (state == AppLifecycleState.resumed && AppPlatform.isWindows) {
      unawaited(_host.screenHost.refreshVirtualDisplayStatus());
    }
  }

  @override
  void didUpdateWidget(MobileSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.host, widget.host)) {
      oldWidget.host.removeListener(_changed);
      widget.host.addListener(_changed);
    }
    _syncMeshListener();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _host.removeListener(_changed);
    _attachedMesh?.removeListener(_changed);
    _attachedMesh = null;
    _copiedTimer?.cancel();
    _ticker?.cancel();
    _privacyPromptFocus.dispose();
    _privacyPromptController.dispose();
    super.dispose();
  }

  void _changed() {
    _syncMeshListener();
    if (mounted) setState(() {});
  }

  void _copy(String link) {
    unawaited(Clipboard.setData(ClipboardData(text: link)));
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  /// A relay's URL as shown: its host (and port, when one is given).
  static String _relayName(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  }

  String _status(AppLocalizations l10n) {
    final host = _host;
    switch (host.status) {
      case LinkHostStatus.off:
        return l10n.mobileStatusOff;
      case LinkHostStatus.starting:
        return l10n.mobileStatusStarting;
      case LinkHostStatus.failed:
        return l10n.mobileStatusFailed(host.error ?? '');
      case LinkHostStatus.listening:
        if (host.relayMode == LinkRelayMode.direct) {
          return l10n.mobileStatusDirect;
        }
        final info = host.info;
        if (info?.denied case final reason?) {
          return l10n.mobileStatusDenied(reason);
        }
        final home = info?.home.where((s) => s.connected).firstOrNull;
        if (home == null) return l10n.mobileStatusNoRelay;
        return l10n.mobileStatusOnline(_relayName(home.url));
    }
  }

  static String _path(AppLocalizations l10n, LinkPath path) => [
    switch (path.kind) {
      LinkPathKind.lan => l10n.mobilePathLan,
      LinkPathKind.direct => l10n.mobilePathDirect,
      LinkPathKind.relay => l10n.mobilePathRelay,
      LinkPathKind.none => l10n.mobilePhoneConnected,
    },
    if (path.rtt case final rtt?) l10n.mobilePathRtt(rtt.inMilliseconds),
  ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final host = _host;
    return SettingsPage(
      title: l10n.settingsSectionMobile,
      description: l10n.mobileSettingsDescription,
      children: [
        // The app first: no phone pairs without it.
        SettingsGroup(
          title: l10n.mobileGetApp,
          description: l10n.mobileGetAppDescription,
          children: const [_PhoneDownloads()],
        ),
        SettingsCard(
          children: [
            SettingsSwitchRow(
              label: l10n.mobileAllow,
              description: l10n.mobileAllowDescription,
              value: host.enabled,
              onChanged: (value) => unawaited(host.setEnabled(value)),
            ),
            SettingsSwitchRow(
              label: l10n.mobileDiscoverable,
              description: l10n.mobileDiscoverableDescription,
              value: host.discoverable,
              onChanged: host.setDiscoverable,
            ),
            SettingsRow(label: l10n.mobileStatus, description: _status(l10n)),
          ],
        ),
        SettingsFolding(
          title: l10n.mobileRelay,
          description: host.relayMode == LinkRelayMode.direct
              ? null
              : l10n.mobileRelayDescription,
          summary: _relaysSummary(l10n),
          open: _relaysOpen,
          onToggle: () => setState(() => _relaysOpen = !_relaysOpen),
          children: [
            _relayMode(l10n),
            if (host.relayMode == LinkRelayMode.pinned) ...[
              for (final (index, url) in host.relays.indexed)
                _listedRelay(l10n, index, url),
              _addRelay(l10n),
              if (_customPicked) _customRelay(l10n),
            ],
            if (host.relayMode == LinkRelayMode.direct) ...[
              _directPort(l10n),
              _publicAddressRow(l10n),
              _directAddress(l10n),
            ] else if (!host.portmap || host.publicAddress != null) ...[
              _publicAddressRow(l10n),
            ],
            _portmapRow(l10n),
          ],
        ),
        SettingsGroup(
          title: l10n.mobileRemoteScreen,
          description: l10n.mobileRemoteScreenDescription,
          children: _remoteScreenRows(l10n),
        ),
        SettingsGroup(title: l10n.mobilePair, children: [_pairing(context)]),
        if (host.meshSettings case final mesh?) _meshGroup(context, mesh),
        SettingsGroup(
          title: l10n.mobilePhones,
          children: [
            if (host.phones.isEmpty && host.legacyPhones.isEmpty)
              SettingsRow(label: l10n.mobilePhonesNone),
            for (final phone in host.phones)
              SettingsRow(
                label: phone.name.isEmpty ? phone.fingerprint : phone.name,
                description: [
                  if (phone.system.isNotEmpty) phone.system,
                  if (host.pathOf(phone.id) case final path?)
                    _path(l10n, path)
                  else if (host.isConnected(phone.id))
                    l10n.mobilePhoneConnected
                  else if (phone.lastSeen case final seen?)
                    l10n.mobilePhoneLastSeen(_time(seen)),
                ].join(' · '),
                trailing: IdeButton(
                  label: l10n.mobilePhoneRemove,
                  icon: Codicons.trash,
                  secondary: true,
                  onPressed: () => host.unpair(phone),
                ),
              ),
            for (final phone in host.legacyPhones)
              SettingsRow(
                label: phone.name.isEmpty ? phone.system : phone.name,
                description: [
                  if (phone.system.isNotEmpty && phone.name.isNotEmpty)
                    phone.system,
                  l10n.mobileLegacyPhone,
                ].join(' · '),
                trailing: SettingsButtons(
                  children: [
                    IdeButton(
                      label: l10n.mobileLegacyRepair,
                      icon: Codicons.deviceMobile,
                      onPressed: host.supported
                          ? () => unawaited(host.beginPairing())
                          : null,
                    ),
                    IdeButton(
                      label: l10n.mobilePhoneRemove,
                      icon: Codicons.trash,
                      secondary: true,
                      onPressed: () => host.forgetLegacy(phone),
                    ),
                  ],
                ),
              ),
            SettingsRow(
              label: l10n.mobileThisComputerKey,
              description: l10n.mobileThisComputerKeyDescription,
              below: [
                SelectableText(host.fingerprint, style: SettingsText.path),
              ],
            ),
          ],
        ),
      ],
    );
  }

  static String _modeName(AppLocalizations l10n, LinkRelayMode mode) =>
      switch (mode) {
        LinkRelayMode.auto => l10n.mobileRelayModeAuto,
        LinkRelayMode.pinned => l10n.mobileRelayModePinned,
        LinkRelayMode.direct => l10n.mobileRelayModeDirect,
      };

  /// Folded, beside the heading: how they are chosen, and those listed
  /// when they are.
  String _relaysSummary(AppLocalizations l10n) {
    final host = _host;
    return [
      _modeName(l10n, host.relayMode),
      if (host.relayMode == LinkRelayMode.pinned)
        host.relays.map(_relayName).join(' → '),
    ].join(' · ');
  }

  Widget _relayMode(AppLocalizations l10n) {
    final host = _host;
    final current = host.relayMode;
    return SettingsRow(
      label: l10n.mobileRelayMode,
      description: switch (current) {
        LinkRelayMode.auto => l10n.mobileRelayModeAutoDescription,
        LinkRelayMode.pinned => l10n.mobileRelayModePinnedDescription,
        LinkRelayMode.direct => l10n.mobileRelayModeDirectDescription,
      },
      trailing: SettingsDropdown(
        current: _modeName(l10n, current),
        semanticLabel: '${l10n.mobileRelayMode}: ${_modeName(l10n, current)}',
        entries: () => [
          for (final mode in LinkRelayMode.values)
            IdeMenuAction(
              _modeName(l10n, mode),
              checked: mode == current,
              onSelected: () {
                setState(() => _customPicked = false);
                unawaited(host.setRelayMode(mode));
              },
            ),
        ],
      ),
    );
  }

  /// One of the relays listed, at [index]: moved up or down, or removed
  /// while it is not the last left.
  Widget _listedRelay(AppLocalizations l10n, int index, String url) {
    final host = _host;
    final list = host.relays;
    void move(int to) {
      final moved = [...list]..removeAt(index);
      moved.insert(to, url);
      unawaited(host.setPinnedRelays(moved));
    }

    final notes = [
      if (!defaultLinkRelays.contains(url)) l10n.mobileRelayCustom,
      if (url == host.activeRelay && host.info?.online == true)
        l10n.mobileRelayInUse,
    ];
    return SettingsRow(
      label: '${index + 1}. ${_relayName(url)}',
      description: notes.isEmpty ? null : notes.join(' · '),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IdeActionButton(
            icon: Codicons.arrowUp,
            tooltip: l10n.mobileRelayMoveUp,
            onPressed: index == 0 ? null : () => move(index - 1),
          ),
          IdeActionButton(
            icon: Codicons.arrowDown,
            tooltip: l10n.mobileRelayMoveDown,
            onPressed: index == list.length - 1 ? null : () => move(index + 1),
          ),
          IdeActionButton(
            icon: Codicons.close,
            tooltip: l10n.mobileRelayRemove,
            onPressed: list.length < 2
                ? null
                : () => unawaited(
                    host.setPinnedRelays([...list]..removeAt(index)),
                  ),
          ),
        ],
      ),
    );
  }

  /// Adds one of BaoCode's relays not listed yet, or Custom: an address
  /// typed below.
  Widget _addRelay(AppLocalizations l10n) {
    final host = _host;
    final listed = host.relays;
    final current = _customPicked
        ? l10n.mobileRelayCustom
        : l10n.mobileRelayAddPick;
    return SettingsRow(
      label: l10n.mobileRelayAdd,
      trailing: SettingsDropdown(
        current: current,
        semanticLabel: '${l10n.mobileRelayAdd}: $current',
        entries: () => [
          for (final url in defaultLinkRelays)
            if (!listed.contains(url))
              IdeMenuAction(
                _relayName(url),
                onSelected: () {
                  setState(() {
                    _customPicked = false;
                    _customError = null;
                  });
                  unawaited(host.setPinnedRelays([...listed, url]));
                },
              ),
          if (defaultLinkRelays.any((url) => !listed.contains(url)))
            const IdeMenuSeparator(),
          IdeMenuAction(
            l10n.mobileRelayCustom,
            checked: _customPicked,
            onSelected: () => setState(() => _customPicked = true),
          ),
        ],
      ),
    );
  }

  /// Custom: the address of one's own relay, listed last once it is
  /// entered.
  Widget _customRelay(AppLocalizations l10n) => SettingsRow(
    label: l10n.mobileRelayCustomAddress,
    description: _customError ?? l10n.mobileRelayCustomDescription,
    trailing: SettingsTextField(
      value: '',
      hint: 'https://relay.example.com',
      semanticLabel: l10n.mobileRelayCustomAddress,
      width: 260,
      autofocus: true,
      onSubmitted: (text) {
        final url = parseRelayUrl(text);
        setState(() {
          _customError = url == null && text.isNotEmpty
              ? l10n.mobileRelayInvalid
              : null;
          if (url != null) _customPicked = false;
        });
        if (url != null) {
          unawaited(_host.setPinnedRelays([..._host.relays, url]));
        }
      },
    ),
  );

  /// Direct-only: the UDP port phones are told, and where this computer
  /// can be reached at it.
  Widget _directPort(AppLocalizations l10n) => SettingsRow(
    label: l10n.mobileDirectPort,
    description: _portError ?? l10n.mobileDirectPortDescription,
    trailing: SettingsTextField(
      value: '${_host.linkPort}',
      hint: '$defaultLinkPort',
      semanticLabel: l10n.mobileDirectPort,
      width: 120,
      onSubmitted: (text) {
        final port = int.tryParse(text);
        if (port == null || !LinkHost.validLinkPort(port)) {
          setState(() => _portError = l10n.mobileDirectPortInvalid);
          return;
        }
        setState(() => _portError = null);
        unawaited(_host.setLinkPort(port));
      },
    ),
  );

  Widget _portmapRow(AppLocalizations l10n) => SettingsSwitchRow(
    label: l10n.mobilePortmap,
    description: l10n.mobilePortmapDescription,
    value: _host.portmap,
    onChanged: (value) => unawaited(_host.setPortmap(value)),
  );

  Widget _publicAddressRow(AppLocalizations l10n) => SettingsRow(
    label: l10n.mobilePublicAddress,
    description: _publicAddressError ?? l10n.mobilePublicAddressDescription,
    trailing: SettingsTextField(
      value: _host.publicAddress ?? '',
      hint: 'home.example.com:${_host.linkPort}',
      semanticLabel: l10n.mobilePublicAddress,
      width: 240,
      onSubmitted: (text) {
        if (text.isNotEmpty && PublicAddress.parse(text) == null) {
          setState(() => _publicAddressError = l10n.mobilePublicAddressInvalid);
          return;
        }
        setState(() => _publicAddressError = null);
        unawaited(_host.setPublicAddress(text));
      },
    ),
  );

  Widget _directAddress(AppLocalizations l10n) {
    final addrs = _host.directAddresses;
    return SettingsRow(
      label: l10n.mobileDirectAddress,
      description: addrs.isEmpty
          ? l10n.mobileDirectAddressNone
          : l10n.mobileDirectAddressDescription,
      below: [
        if (addrs.isNotEmpty)
          SelectableText(addrs.join('\n'), style: SettingsText.path),
      ],
    );
  }

  /// The pairing card's row: a button to show a code; the code; the
  /// safety code to compare once a phone scanned it; who was paired.
  Widget _pairing(BuildContext context) {
    final l10n = context.l10n;
    final host = _host;
    final offer = host.offer;
    final pending = host.pending;
    if (pending != null) {
      final name = pending.name.isEmpty ? pending.system : pending.name;
      if (pending.needsApproval) {
        // Found nearby, with no code scanned: allowed here, or not.
        return SettingsRow(
          label: l10n.mobilePairRequestTitle(name),
          description: l10n.mobilePairRequestBody,
          below: [
            Text(
              pending.code.join('  '),
              style: SettingsText.path.copyWith(
                fontSize: 26,
                fontWeight: FontWeight.w600,
                letterSpacing: 2,
              ),
            ),
            if (!pending.approved)
              SettingsButtons(
                children: [
                  IdeButton(
                    label: l10n.mobilePairAllow,
                    icon: Codicons.check,
                    onPressed: host.approvePending,
                  ),
                  IdeButton(
                    label: l10n.mobilePairMismatch,
                    secondary: true,
                    onPressed: host.rejectPending,
                  ),
                ],
              ),
          ],
        );
      }
      return SettingsRow(
        label: l10n.mobilePairVerifyTitle(name),
        description: l10n.mobilePairVerifyBody,
        below: [
          Text(
            pending.code.join('  '),
            style: SettingsText.path.copyWith(
              fontSize: 26,
              fontWeight: FontWeight.w600,
              letterSpacing: 2,
            ),
          ),
        ],
        trailing: IdeButton(
          label: l10n.mobilePairMismatch,
          secondary: true,
          onPressed: host.rejectPending,
        ),
      );
    }
    if (offer != null) {
      final expired = offer.expiredAt(DateTime.now());
      final link = offer.uri;
      return SettingsRow(
        label: l10n.mobilePair,
        description: expired
            ? l10n.mobilePairExpired
            : [
                l10n.mobilePairExpires(host.offerLifetime.inMinutes),
                if (host.advertised) l10n.mobilePairNearbyHint,
              ].join(' '),
        below: [
          if (!expired)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              // Clicked, its link copied: for a phone that cannot scan
              // it (the same as Copy Link under it).
              child: IdeHover(
                message: _copied
                    ? l10n.mobilePairCopied
                    : l10n.mobilePairQrHint,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: () => _copy(link),
                    child: QrView(data: link),
                  ),
                ),
              ),
            ),
          SettingsButtons(
            children: [
              IdeButton(
                label: l10n.mobilePairNewCode,
                icon: Codicons.refresh,
                secondary: true,
                spinning: _pairingBusy,
                onPressed: _pairingBusy
                    ? null
                    : () => unawaited(_beginPairing()),
              ),
              if (!expired)
                IdeButton(
                  label: _copied
                      ? l10n.mobilePairCopied
                      : l10n.mobilePairCopyLink,
                  icon: _copied ? Codicons.check : Codicons.copy,
                  secondary: true,
                  onPressed: () => _copy(link),
                ),
              IdeButton(
                label: l10n.mobilePairCancel,
                secondary: true,
                onPressed: host.endPairing,
              ),
            ],
          ),
        ],
      );
    }
    final paired = host.justPaired;
    return SettingsRow(
      label: l10n.mobilePair,
      description: paired == null
          ? l10n.mobilePairDescription
          : l10n.mobilePaired(paired.name),
      trailing: IdeButton(
        label: l10n.mobilePairShow,
        icon: Codicons.deviceMobile,
        onPressed: host.supported ? () => unawaited(host.beginPairing()) : null,
      ),
    );
  }

  List<Widget> _remoteScreenRows(AppLocalizations l10n) {
    final host = _host;
    final perms = host.screenHost.permissions;
    return [
      SettingsSwitchRow(
        label: l10n.mobileScreenAllowView,
        description: l10n.mobileScreenAllowViewDescription,
        value: host.allowScreenView,
        onChanged: host.setAllowScreenView,
      ),
      SettingsSwitchRow(
        label: l10n.mobileScreenAllowControl,
        description: l10n.mobileScreenAllowControlDescription,
        value: host.allowScreenControl,
        enabled: host.allowScreenView,
        onChanged: host.setAllowScreenControl,
      ),
      ..._privacyScreenRows(l10n),
      if (AppPlatform.isMacOS) ...[
        _permissionRow(
          l10n: l10n,
          label: l10n.mobileScreenPermissionScreen,
          missingDescription: l10n.mobileScreenPermissionScreenMissing,
          granted: perms?.screen == true,
          kind: ScreenPermissionKind.screen,
        ),
        _permissionRow(
          l10n: l10n,
          label: l10n.mobileScreenPermissionInput,
          missingDescription: l10n.mobileScreenPermissionInputMissing,
          granted: perms?.input == true,
          kind: ScreenPermissionKind.input,
        ),
      ],
      if (AppPlatform.isWindows) ..._windowsVirtualDisplayRows(l10n),
    ];
  }

  List<Widget> _privacyScreenRows(AppLocalizations l10n) {
    final host = _host;
    final screenHost = host.screenHost;
    final platformCapable = AppPlatform.isMacOS || AppPlatform.isWindows;
    final supported = screenHost.privacyScreenSupported || platformCapable;
    final config = host.privacyScreenConfig;

    return [
      SettingsSwitchRow(
        label: l10n.mobileScreenPrivacy,
        description: supported
            ? l10n.mobileScreenPrivacyDescription
            : l10n.mobileScreenPrivacyUnsupported,
        value: supported && host.privacyScreenEnabled,
        enabled: supported,
        onChanged: host.setPrivacyScreenEnabled,
      ),
      if (supported && host.privacyScreenEnabled)
        SettingsRow(
          label: l10n.mobileScreenPrivacyVisual,
          description: l10n.mobileScreenPrivacyVisualDescription,
          below: [
            const SizedBox(height: 4),
            _privacyPreviewCard(l10n, config),
            if (_privacyPromptOpen) ...[
              const SizedBox(height: 8),
              _privacyPromptBar(l10n),
            ],
            if (_privacyError != null) ...[
              const SizedBox(height: 6),
              Text(
                _privacyError!,
                style: SettingsText.description.copyWith(
                  color: AppColors.removed,
                ),
              ),
            ],
            const SizedBox(height: 8),
            SettingsButtons(
              children: [
                IdeButton(
                  label: l10n.mobileScreenPrivacyPickFile,
                  icon: Codicons.fileMedia,
                  secondary: true,
                  onPressed: _privacyBusy
                      ? null
                      : () => unawaited(_pickPrivacyScreenFile()),
                ),
                IdeButton(
                  label: _privacyBusy
                      ? l10n.mobileScreenPrivacyGenerating
                      : l10n.mobileScreenPrivacyGenerate,
                  icon: Codicons.sparkle,
                  secondary: !_privacyPromptOpen,
                  spinning: _privacyBusy,
                  onPressed: _privacyBusy
                      ? null
                      : () => setState(() {
                          _privacyPromptOpen = !_privacyPromptOpen;
                          _privacyError = null;
                        }),
                ),
                IdeButton(
                  label: l10n.mobileScreenPrivacyPreview,
                  icon: Codicons.eye,
                  secondary: true,
                  onPressed: _privacyBusy
                      ? null
                      : () => unawaited(screenHost.previewPrivacyScreen()),
                ),
                if (config.mode == PrivacyScreenMode.image)
                  IdeButton(
                    label: config.fit == PrivacyScreenFit.cover
                        ? l10n.mobileScreenPrivacyFitCover
                        : l10n.mobileScreenPrivacyFitContain,
                    icon: Codicons.screenFull,
                    secondary: true,
                    onPressed: _privacyBusy
                        ? null
                        : () => host.setPrivacyScreenConfig(
                            config.copyWith(
                              fit: config.fit == PrivacyScreenFit.cover
                                  ? PrivacyScreenFit.contain
                                  : PrivacyScreenFit.cover,
                            ),
                          ),
                  ),
                if (config.isCustom)
                  IdeButton(
                    label: l10n.mobileScreenPrivacyReset,
                    icon: Codicons.discard,
                    secondary: true,
                    onPressed: _privacyBusy
                        ? null
                        : () {
                            setState(() => _privacyError = null);
                            host.setPrivacyScreenConfig(
                              PrivacyScreenConfig.defaults,
                            );
                          },
                  ),
              ],
            ),
          ],
        ),
    ];
  }

  Widget _privacyPreviewCard(
    AppLocalizations l10n,
    PrivacyScreenConfig config,
  ) {
    final modeLabel = switch (config.mode) {
      PrivacyScreenMode.builtin => l10n.mobileScreenPrivacyModeBuiltin,
      PrivacyScreenMode.image => l10n.mobileScreenPrivacyModeImage,
      PrivacyScreenMode.html => l10n.mobileScreenPrivacyModeHtml,
    };
    final imageFile =
        config.mode == PrivacyScreenMode.image &&
            config.imagePath != null &&
            File(config.imagePath!).existsSync()
        ? File(config.imagePath!)
        : null;
    final detail = switch (config.mode) {
      PrivacyScreenMode.image =>
        config.prompt ??
            (config.imagePath != null ? p.basename(config.imagePath!) : null),
      PrivacyScreenMode.html =>
        config.prompt ??
            (config.htmlPath != null ? p.basename(config.htmlPath!) : null),
      PrivacyScreenMode.builtin => config.title,
    };

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Container(
              width: 112,
              height: 64,
              color: const Color(0xFF0B0D12),
              child: imageFile != null
                  ? Image.file(
                      imageFile,
                      fit: config.fit == PrivacyScreenFit.contain
                          ? BoxFit.contain
                          : BoxFit.cover,
                      errorBuilder: (_, _, _) => const Center(
                        child: Icon(
                          Codicons.eyeClosed,
                          size: 20,
                          color: Color(0xFFB4BAC8),
                        ),
                      ),
                    )
                  : Center(
                      child: Icon(
                        config.mode == PrivacyScreenMode.html
                            ? Codicons.code
                            : Codicons.eyeClosed,
                        size: 20,
                        color: const Color(0xFFB4BAC8),
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  modeLabel,
                  style: SettingsText.label.copyWith(fontSize: 12.5),
                ),
                if (detail != null && detail.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: SettingsText.description,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _privacyPromptBar(AppLocalizations l10n) {
    final hasImageModel = ModelProviders.current.imageModels.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!hasImageModel)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              l10n.mobileScreenPrivacyGenerateNoModel,
              style: SettingsText.description,
            ),
          ),
        Row(
          children: [
            Expanded(
              child: Container(
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: AppColors.surfaceRaised,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppColors.border),
                ),
                alignment: Alignment.centerLeft,
                child: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _privacyPromptController,
                  builder: (context, value, _) {
                    return Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        if (value.text.isEmpty)
                          Text(
                            l10n.mobileScreenPrivacyGeneratePlaceholder,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SettingsText.description.copyWith(
                              fontSize: 12.5,
                              height: 1.2,
                            ),
                          ),
                        EditableText(
                          controller: _privacyPromptController,
                          focusNode: _privacyPromptFocus,
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 12.5,
                            height: 1.2,
                          ),
                          cursorColor: AppColors.accent,
                          backgroundCursorColor: AppColors.surfaceRaised,
                          onSubmitted: (_) {
                            if (hasImageModel && !_privacyBusy) {
                              unawaited(_generatePrivacyScreenImage());
                            }
                          },
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
            const SizedBox(width: 8),
            IdeButton(
              label: _privacyBusy
                  ? l10n.mobileScreenPrivacyGenerating
                  : l10n.mobileScreenPrivacyGenerate,
              icon: Codicons.sparkle,
              spinning: _privacyBusy,
              onPressed: (!hasImageModel || _privacyBusy)
                  ? null
                  : () => unawaited(_generatePrivacyScreenImage()),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _pickPrivacyScreenFile() async {
    setState(() => _privacyError = null);
    final chosen =
        await (widget.pickPrivacyFile?.call() ??
            WindowControls.pickOpenFiles(
              multiple: false,
            ).then((paths) => paths.firstOrNull));
    if (chosen == null || chosen.isEmpty || !mounted) return;

    setState(() => _privacyBusy = true);
    try {
      if (PrivacyScreenStore.isHtmlPath(chosen)) {
        final saved = await _privacyStore.importHtmlFile(chosen);
        if (!mounted) return;
        _host.setPrivacyScreenConfig(
          _host.privacyScreenConfig.copyWith(
            mode: PrivacyScreenMode.html,
            htmlPath: saved,
            clearPrompt: true,
          ),
        );
      } else {
        final saved = await _privacyStore.importImageFile(chosen);
        if (!mounted) return;
        _host.setPrivacyScreenConfig(
          _host.privacyScreenConfig.copyWith(
            mode: PrivacyScreenMode.image,
            imagePath: saved,
            clearPrompt: true,
          ),
        );
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _privacyError = '$error');
      }
    } finally {
      if (mounted) setState(() => _privacyBusy = false);
    }
  }

  Future<void> _generatePrivacyScreenImage() async {
    final prompt = _privacyPromptController.text.trim();
    if (prompt.isEmpty) return;
    setState(() {
      _privacyBusy = true;
      _privacyError = null;
    });
    try {
      final generated = await _privacyStore.generateWithImageModel(
        prompt: prompt,
      );
      if (!mounted) return;
      _host.setPrivacyScreenConfig(
        _host.privacyScreenConfig.copyWith(
          mode: PrivacyScreenMode.image,
          imagePath: generated.path,
          prompt: prompt,
        ),
      );
      setState(() => _privacyPromptOpen = false);
    } on Object catch (error) {
      if (mounted) {
        setState(() => _privacyError = '$error');
      }
    } finally {
      if (mounted) setState(() => _privacyBusy = false);
    }
  }

  List<Widget> _windowsVirtualDisplayRows(AppLocalizations l10n) {
    final host = _host;
    final screenHost = host.screenHost;
    final status = screenHost.virtualDisplayStatus;
    final busy = screenHost.virtualDisplayBusy;
    final err = screenHost.virtualDisplayError;
    final ready = status?.readyForAutoToggle ?? false;
    final installedOnly = (status?.installed ?? false) && !ready;

    if (!ready) {
      final desc = err != null && err.isNotEmpty
          ? l10n.mobileScreenVirtualDisplayError(err)
          : l10n.mobileScreenVirtualDisplayDescription;
      return [
        SettingsRow(
          label: l10n.mobileScreenVirtualDisplay,
          description: desc,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IdeButton(
                label: busy
                    ? l10n.mobileScreenVirtualDisplayInstalling
                    : (installedOnly
                          ? l10n.mobileScreenVirtualDisplayRepair
                          : l10n.mobileScreenVirtualDisplayInstall),
                icon: Codicons.vm,
                secondary: !installedOnly,
                onPressed: busy
                    ? null
                    : () => unawaited(screenHost.installVirtualDisplay()),
              ),
              if (installedOnly) ...[
                const SizedBox(width: 6),
                IdeButton(
                  label: l10n.mobileScreenVirtualDisplayUninstall,
                  secondary: true,
                  onPressed: busy
                      ? null
                      : () => unawaited(screenHost.uninstallVirtualDisplay()),
                ),
              ],
            ],
          ),
        ),
      ];
    }

    final enabledNow = status?.enabled ?? false;
    final statusLabel = enabledNow
        ? l10n.mobileScreenVirtualDisplayActive
        : l10n.mobileScreenVirtualDisplayStandby;
    final desc = err != null && err.isNotEmpty
        ? l10n.mobileScreenVirtualDisplayError(err)
        : '${l10n.mobileScreenVirtualDisplayDescription} ($statusLabel)';

    return [
      SettingsSwitchRow(
        label: l10n.mobileScreenVirtualDisplay,
        description: desc,
        value: host.autoVirtualDisplay,
        enabled: host.allowScreenView && !busy,
        onChanged: host.setAutoVirtualDisplay,
      ),
      SettingsRow(
        label: l10n.mobileScreenVirtualDisplay,
        description: statusLabel,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IdeButton(
              label: busy
                  ? l10n.mobileScreenVirtualDisplayUninstalling
                  : l10n.mobileScreenVirtualDisplayUninstall,
              secondary: true,
              onPressed: busy
                  ? null
                  : () => unawaited(screenHost.uninstallVirtualDisplay()),
            ),
            const SizedBox(width: 6),
            IdeActionButton(
              icon: Codicons.refresh,
              tooltip: l10n.mobileScreenRefreshPermissions,
              spinning: busy,
              onPressed: busy ? null : screenHost.refreshVirtualDisplayStatus,
            ),
          ],
        ),
      ),
    ];
  }

  Widget _permissionRow({
    required AppLocalizations l10n,
    required String label,
    required String missingDescription,
    required bool granted,
    required ScreenPermissionKind kind,
  }) {
    return SettingsRow(
      label: label,
      description: granted ? null : missingDescription,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (granted)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Codicons.check, size: 15, color: AppColors.added),
                const SizedBox(width: 4),
                Text(
                  l10n.mobileScreenPermissionGranted,
                  style: SettingsText.description.copyWith(
                    color: AppColors.added,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            )
          else
            IdeButton(
              label: l10n.mobileScreenOpenSettings,
              icon: Codicons.linkExternal,
              secondary: true,
              onPressed: () =>
                  unawaited(_host.screenHost.openPermissionSettings(kind)),
            ),
          const SizedBox(width: 6),
          IdeActionButton(
            icon: Codicons.refresh,
            tooltip: l10n.mobileScreenRefreshPermissions,
            onPressed: _host.screenHost.refreshPermissions,
          ),
        ],
      ),
    );
  }

  Widget _meshGroup(BuildContext context, MeshSettingsBridge mesh) {
    final code = mesh.activePairingCode;
    final entries = mesh.meshPolicyEntries;
    return SettingsGroup(
      title: 'Mesh Devices & Pairing (v3)',
      description:
          'Generate an 8-character pairing code for another computer or '
          'revoke granted Mesh device permissions immediately.',
      children: [
        SettingsRow(
          label: code == null ? 'Pairing code' : 'Code: $code',
          description: code == null
              ? '${mesh.connectedMeshPeerCount} Mesh peer(s) connected'
              : 'Share this code with the other device to verify SAS pairing',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (code != null) ...[
                IdeHover(
                  message: 'Copy pairing code',
                  child: IdeButton(
                    label: 'Copy',
                    icon: Codicons.copy,
                    secondary: true,
                    onPressed: () => _copy(code),
                  ),
                ),
                const SizedBox(width: 6),
                IdeButton(
                  label: 'Clear',
                  secondary: true,
                  onPressed: mesh.clearPairingCode,
                ),
                const SizedBox(width: 6),
              ],
              IdeButton(
                label: code == null ? 'Generate code' : 'New code',
                icon: Codicons.key,
                onPressed: () => unawaited(
                  mesh.generatePairingCode().catchError((Object error) {
                    appEvent('mesh', 'generatePairingCode failed: $error');
                    return null;
                  }),
                ),
              ),
            ],
          ),
        ),
        for (final entry in entries)
          SettingsRow(
            label: entry.peerId.length > 16
                ? '${entry.peerId.substring(0, 8)}...${entry.peerId.substring(entry.peerId.length - 8)}'
                : entry.peerId,
            description: entry.revoked
                ? 'Revoked'
                : entry.capabilities.isEmpty
                ? 'No active capabilities'
                : entry.capabilities.join(', '),
            trailing: entry.revoked
                ? null
                : IdeHover(
                    message: 'Revoke access and disconnect active streams immediately',
                    child: IdeButton(
                      label: 'Revoke',
                      icon: Codicons.circleSlash,
                      secondary: true,
                      onPressed: () => unawaited(
                        mesh.revokeMeshPeer(entry.peerId).catchError((
                          Object error,
                        ) {
                          appEvent('mesh', 'revokeMeshPeer failed: $error');
                        }),
                      ),
                    ),
                  ),
          ),
      ],
    );
  }

  static String _time(DateTime time) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }
}

/// The phone app's downloads, as codes to scan: the site's own links
/// ([phoneDownloadTargets]), the same as its download page's, which lead to
/// the release current when scanned. Clicked, opened in the browser.
class _PhoneDownloads extends StatelessWidget {
  const _PhoneDownloads();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _PhoneDownload(
            os: 'android',
            name: 'Android',
            detail: l10n.mobileGetAndroidDetail,
          ),
          _PhoneDownload(
            os: 'ios',
            name: l10n.mobileGetIos,
            detail: l10n.mobileGetIosDetail,
          ),
        ],
      ),
    );
  }
}

class _PhoneDownload extends StatelessWidget {
  const _PhoneDownload({
    required this.os,
    required this.name,
    required this.detail,
  });

  final String os;
  final String name;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final url = phoneDownloadUrl(os);
    return Column(
      children: [
        IdeHover(
          message: context.l10n.mobileGetOpen(url),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () => unawaited(openExternal(url)),
              child: QrView(data: url, size: 148),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(name, style: SettingsText.label),
        Text(detail, style: SettingsText.description),
      ],
    );
  }
}
