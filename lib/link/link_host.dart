import 'dart:convert';
import 'dart:async';

import 'package:bao_link/bao_link.dart';
import 'package:flutter/foundation.dart';

import '../bots/bots.dart';
import '../customize/customization_store.dart';
import '../platform/event_log.dart';
import '../workspace/workspace.dart';
import 'desktop_link.dart';
import 'link_platform.dart';
import 'link_quota.dart';
import 'phone_push.dart';
import 'screen_host_service.dart';
import 'workspace_bridge.dart';

/// The UDP port the desktop takes if it is free (another if not): the same
/// one each time, for a firewall rule to name.
const defaultLinkPort = 47100;

/// A phone paired with this desktop.
class PairedPhone {
  const PairedPhone({
    required this.key,
    required this.name,
    required this.system,
    required this.pairedAt,
    this.lastSeen,
    this.push,
  });

  factory PairedPhone.fromJson(Map<String, Object?> json) => PairedPhone(
    key: decodeKey(json['key']! as String),
    name: json['name'] as String? ?? '',
    system: json['system'] as String? ?? '',
    pairedAt: DateTime.fromMillisecondsSinceEpoch(
      json['pairedAt'] as int? ?? 0,
    ),
    lastSeen: switch (json['lastSeen']) {
      final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
      _ => null,
    },
    push: switch (json['push']) {
      final Map<String, Object?> push => PhonePush.fromJson(push),
      _ => null,
    },
  );

  /// Its public key: what it is known by.
  final Uint8List key;
  final String name;

  /// Its OS and version, e.g. `iOS 26.1`.
  final String system;
  final DateTime pairedAt;
  final DateTime? lastSeen;

  /// What it asked to be pushed while away; none, nothing is.
  final PhonePush? push;

  String get id => deviceIdOf(key);
  String get fingerprint => fingerprintOf(key);

  PairedPhone copyWith({String? name, String? system, DateTime? lastSeen}) =>
      PairedPhone(
        key: key,
        name: name ?? this.name,
        system: system ?? this.system,
        pairedAt: pairedAt,
        lastSeen: lastSeen ?? this.lastSeen,
        push: push,
      );

  /// With [push] in place of what it asked before.
  PairedPhone withPush(PhonePush? push) => PairedPhone(
    key: key,
    name: name,
    system: system,
    pairedAt: pairedAt,
    lastSeen: lastSeen,
    push: push,
  );

  Map<String, Object?> toJson() => {
    'key': encodeKey(key),
    'name': name,
    'system': system,
    'pairedAt': pairedAt.millisecondsSinceEpoch,
    'lastSeen': ?lastSeen?.millisecondsSinceEpoch,
    'push': ?push?.toJson(),
  };
}

/// A phone paired before the link moved to iroh (its key of another kind):
/// it connects no more, and is shown as needing pairing again.
class LegacyPhone {
  const LegacyPhone({
    required this.name,
    required this.system,
    required this.pairedAt,
  });

  factory LegacyPhone.fromJson(Map<String, Object?> json) => LegacyPhone(
    name: json['name'] as String? ?? '',
    system: json['system'] as String? ?? '',
    pairedAt: DateTime.fromMillisecondsSinceEpoch(
      json['pairedAt'] as int? ?? 0,
    ),
  );

  final String name;
  final String system;
  final DateTime pairedAt;

  Map<String, Object?> toJson() => {
    'name': name,
    'system': system,
    'pairedAt': pairedAt.millisecondsSinceEpoch,
  };
}

/// A phone pairing, waiting for the user to compare the safety codes:
/// kept only once it says they matched. One that scanned the code has its
/// secret; one that found this desktop nearby has not, and is kept only
/// once the user here allows it too ([needsApproval]).
class PendingPairing {
  PendingPairing._(
    this._connection,
    this.name,
    this.system,
    this.code, {
    this.needsApproval = false,
    this.desktop = false,
  });

  final _Connection _connection;
  final String name;
  final String system;

  /// What both screens show (see [safetyCode]).
  final List<String> code;

  /// Found nearby: the user here has to allow it ([LinkHost.approvePending]).
  final bool needsApproval;
  final bool desktop;

  /// The user here allowed it.
  bool approved = false;

  /// The phone said the codes matched: waits for [approved].
  Completer<Object?>? _confirmed;
}

/// How the relays to keep to are chosen (Settings → Mobile).
enum LinkRelayMode {
  /// BaoCode's, the nearest that answers.
  auto,

  /// Those listed, in order: one at a time, the next when it cannot be
  /// reached, and back to one before it once it can. BaoCode's, or ones
  /// at addresses given.
  pinned,

  /// None: phones reach this computer directly, at [LinkHost.linkPort].
  /// It needs a public address, or that port forwarded to it.
  direct,
}

/// Where the link stands.
enum LinkHostStatus {
  /// Not allowed (Settings → Mobile), or no link on this platform.
  off,
  starting,

  /// On the network, taking phones' connections.
  listening,

  /// It could not get on the network ([LinkHost.error] says why).
  failed,
}

/// How many phone connections took which path, for the usage report (by
/// kind only: who, where and when are not kept).
class LinkPathCounts {
  LinkPathCounts([Map<String, int>? counts]) : _counts = {...?counts};

  final Map<String, int> _counts;

  void add(LinkPathKind kind) {
    if (kind == LinkPathKind.none) return;
    _counts[kind.name] = (_counts[kind.name] ?? 0) + 1;
  }

  /// What there is to report; null when nothing.
  Map<String, int>? get pending =>
      _counts.values.any((n) => n > 0) ? {..._counts} : null;

  /// [sent] got through: not reported again.
  void sent(Map<String, int> sent) {
    for (final MapEntry(:key, :value) in sent.entries) {
      final left = (_counts[key] ?? 0) - value;
      if (left > 0) {
        _counts[key] = left;
      } else {
        _counts.remove(key);
      }
    }
  }

  Map<String, int> toJson() => {..._counts};
}

/// The desktop's end of the link with its phones: on the network as its
/// key (iroh: phones reach it directly when they can, through a relay when
/// not), pairs new ones by QR code, and gives each one paired a
/// [WorkspaceBridge] to the workspace.
///
/// Kept in `state/mobile.json`: this desktop's key, the phones paired, and
/// the settings (allowed, discoverable, the user's own relays).
class LinkHost extends ChangeNotifier {
  LinkHost({
    required this.workspace,
    LinkPlatform? platform,
    ScreenHostService? screenHost,
    this.offerLifetime = const Duration(minutes: 10),
    this.customizations,
    this.bots,
    this.quota,
    this.filesOf = hostFilesOf,
    this.reachHost = reachProjectHost,
    this.pathSettle = const Duration(seconds: 15),
    this.relayFailover = const Duration(seconds: 5),
    this.relayRecheck = const Duration(minutes: 2),
    this.relayHeal = const Duration(seconds: 30),
  }) : platform = platform ?? LinkPlatform.current(),
       screenHost = screenHost ?? ScreenHostService(),
       _ownsScreenHost = screenHost == null {
    this.screenHost.addListener(_onScreenHostChanged);
  }

  final Workspace workspace;

  /// Remote screen streaming and input control host service.
  final ScreenHostService screenHost;
  final bool _ownsScreenHost;

  /// Claude Code's customizations here, for the phones to list.
  final CustomizationStore? customizations;

  /// The user's bots, for the phones to chat with and edit.
  final Bots? bots;

  /// The conversations' quota, for the phones to show.
  final LinkQuota? quota;

  /// A project's files, for the phones to browse.
  final ProjectFiles Function(Project project) filesOf;

  /// A project's host connected, before its files are asked of it.
  final Future<void> Function(Project project) reachHost;

  /// None on the web: the link is not there.
  final LinkPlatform? platform;

  /// How long a QR code is good for.
  final Duration offerLifetime;

  /// How long a connection has to find its way (a hole punched) before
  /// its path is counted.
  final Duration pathSettle;

  /// How long the relay kept to may be out of reach before the next one
  /// listed is looked at.
  final Duration relayFailover;

  /// How often the ones listed before the relay kept to are looked at
  /// again, and, while it is out of reach, the others.
  final Duration relayRecheck;

  /// How long the relay may stay disconnected (when there is no secondary
  /// pinned relay to fail over to) before probing and rebinding a wedged
  /// endpoint (e.g. after sleep/wake or VPN/TUN changes).
  final Duration relayHeal;

  bool get supported => platform != null;

  late LinkIdentity _identity;
  bool _loaded = false;

  /// This desktop's key, as the phones show it.
  String get fingerprint => _loaded ? _identity.fingerprint : '';

  /// Its id on the network (relays name it in their ban lists).
  String get id => _loaded ? _identity.id : '';

  bool _enabled = false;

  /// Phones may connect (Settings → Mobile).
  bool get enabled => _enabled;

  bool get ready => _device != null;
  String get deviceName => _device?.name ?? '';
  bool _desktopEnabled = false;
  bool get desktopEnabled => _desktopEnabled;
  int _outbound = 0;

  bool get _needsNode => _enabled || _desktopEnabled || _outbound > 0;

  late final DesktopLink desktops = DesktopLink(
    connect: _dialDesktop,
    identity: () => _identity,
    device: _deviceInfo,
    save: _save,
  );

  Future<LinkConnection> _dialDesktop(LinkAddress address) async {
    if (!ready || _disposed) {
      throw const LinkClosedException('Link unavailable');
    }
    _outbound++;
    try {
      if (_node == null) await _start();
      final node = _node;
      if (node == null) throw const LinkClosedException('Link unavailable');
      final connection = await node.connect(address);
      unawaited(connection.closed.whenComplete(_releaseOutbound));
      return connection;
    } on Object {
      _releaseOutbound();
      rethrow;
    }
  }

  void _releaseOutbound() {
    _outbound--;
    if (!_needsNode && !_disposed) unawaited(_stopUnused());
  }

  bool _discoverable = true;

  /// Made known on the LAN (DNS-SD): for the phones paired to find it
  /// wherever its address moves, and new ones to list it nearby.
  bool get discoverable => _discoverable;

  bool _allowScreenView = false;

  /// Paired phones may view this computer's screen (Settings → Mobile).
  bool get allowScreenView => _allowScreenView;

  bool _allowScreenControl = false;

  /// Paired phones may control this computer's mouse and keyboard
  /// (requires [allowScreenView]).
  bool get allowScreenControl => _allowScreenView && _allowScreenControl;

  bool _autoVirtualDisplay = true;

  /// Automatically enable an installed Windows virtual display when a remote
  /// screen request finds 0 displays and disable it once the session ends.
  bool get autoVirtualDisplay => _autoVirtualDisplay;

  /// Advertised on the LAN now.
  bool get advertised => _advertised != null;

  LinkRelayMode _relayMode = LinkRelayMode.auto;
  LinkRelayMode get relayMode => _relayMode;

  List<String> _pinnedRelays = const [];

  /// Which of [relays] is kept to now, while [relayMode] is pinned: the
  /// first, unless it could not be reached.
  int _active = 0;

  /// Relays that turned this computer away: not gone back to until the
  /// list changes.
  final Set<String> _turnedAway = {};

  Timer? _recheck;

  /// [_recheck] is for the relay kept to being out of reach.
  bool _recheckDown = false;
  bool _rechecking = false;

  /// Self-healing timer for auto mode or single-relay pinned mode when the
  /// endpoint loses its relay connection while the relay itself is reachable.
  Timer? _healTimer;
  bool _healing = false;
  int _healStep = 0;

  int _linkPort = defaultLinkPort;

  /// The UDP port this computer takes for the link, told to phones while
  /// [relayMode] is direct.
  int get linkPort => _linkPort;

  /// A port a phone may be told: not one of the well-known ones.
  static bool validLinkPort(int port) => port >= 1024 && port <= 65535;

  bool _portmap = true;

  /// Automatic port mapping on the router (UPnP / NAT-PMP / PCP).
  bool get portmap => _portmap;

  PublicAddress? _publicAddress;

  /// Optional user-configured public address or DDNS domain (with optional port).
  String? get publicAddress => _publicAddress?.toString();

  /// [publicAddress] with [linkPort] filled in when no port was given.
  String? get effectivePublicAddress =>
      _publicAddress?.withDefaultPort(_linkPort);

  /// Literal external socket addresses passed to iroh's `external_addr`.
  List<String> get _externalAddrs => switch (_publicAddress) {
    final addr? when addr.isIp => [addr.withDefaultPort(_linkPort)],
    _ => const [],
  };

  /// Public / manual direct addresses shown in settings and advertised to phones.
  List<String> get directAddresses {
    final manual = effectivePublicAddress;
    return {
      ?manual,
      for (final addr in _info?.addrs ?? const <String>[])
        if (!isLanAddress(addr)) addr,
    }.toList();
  }

  /// The relays kept to; while [relayMode] is pinned, those listed, in
  /// order.
  List<String> get relays => switch (_relayMode) {
    LinkRelayMode.auto => linkRelays(),
    LinkRelayMode.pinned =>
      _pinnedRelays.isEmpty ? [defaultLinkRelays.first] : _pinnedRelays,
    LinkRelayMode.direct => const [],
  };

  /// The one of [relays] in use while [relayMode] is pinned.
  String? get activeRelay => _relayMode == LinkRelayMode.pinned
      ? relays[_active.clamp(0, relays.length - 1)]
      : null;

  /// What this computer is bound to: one listed at a time while pinned.
  List<String> get _bound => switch (activeRelay) {
    final relay? => [relay],
    null => relays,
  };

  LinkHostStatus _status = LinkHostStatus.off;
  LinkHostStatus get status => _status;

  String? _error;
  String? get error => _error;

  LinkNode? _node;
  LinkNodeInfo? _info;

  /// Where it stands on the network now: its addresses, its relay.
  LinkNodeInfo? get info => _info;

  final Map<String, PairedPhone> _phones = {};
  final Map<String, String> _desktopClients = {};
  Map<String, String> get desktopClients => Map.unmodifiable(_desktopClients);

  void forgetDesktopClient(String id) {
    if (_desktopClients.remove(id) == null) return;
    for (final connection in [..._connections]) {
      if (connection.desktop && connection.id == id) {
        unawaited(_revokeDesktop(connection));
      }
    }
    unawaited(_save());
    notifyListeners();
  }

  Future<void> _revokeDesktop(_Connection connection) async {
    connection.desktop = false;
    connection.bridge?.dispose();
    connection.bridge = null;
    try {
      await connection.peer
          .emit(LinkEvents.unpaired)
          .timeout(const Duration(seconds: 1));
    } on Object {
      // Revocation is already effective on the host.
    } finally {
      await connection.peer.close();
    }
  }

  /// The phones paired, the most recently paired first.
  List<PairedPhone> get phones =>
      _phones.values.toList()..sort((a, b) => b.pairedAt.compareTo(a.pairedAt));

  List<LegacyPhone> _legacy = const [];

  /// Phones paired before the link moved to iroh: to pair again.
  List<LegacyPhone> get legacyPhones => _legacy;

  final List<_Connection> _connections = [];

  /// Whether the phone [id] is connected now.
  bool isConnected(String id) =>
      _connections.any((connection) => connection.phone?.id == id);

  /// The path to the phone [id], while it is connected.
  LinkPath? pathOf(String id) => _connections
      .where((connection) => connection.phone?.id == id)
      .lastOrNull
      ?.path;

  PairingOffer? _offer;

  /// The code shown to pair a phone, while it is.
  PairingOffer? get offer => _offer;

  Timer? _expiry;
  PendingPairing? _pending;
  PendingPairing? get pending => _pending?.desktop == false ? _pending : null;
  PendingPairing? get desktopPending =>
      _pending?.desktop == true ? _pending : null;

  PairingOffer? _desktopOffer;
  PairingOffer? get desktopOffer => _desktopOffer;
  Timer? _desktopExpiry;

  PairedPhone? _justPaired;

  /// The phone paired from the code shown last, until a new one is shown.
  PairedPhone? get justPaired => _justPaired;

  StreamSubscription<LinkConnection>? _accepting;
  StreamSubscription<LinkNodeInfo>? _watching;
  DeviceInfo? _device;

  /// The connections' paths, for the usage report.
  LinkPathCounts _counts = LinkPathCounts();
  LinkPathCounts get pathCounts => _counts;

  // --- Loading and keeping ----------------------------------------------------

  /// Reads what is kept, and gets on the network if phones are allowed.
  Future<void> load() async {
    final platform = this.platform;
    if (platform == null) return;
    final json = await platform.read();
    var save = false;
    final identity = switch (json['identity']) {
      final Map<String, Object?> kept => LinkIdentity.fromJson(kept),
      _ => null,
    };
    _identity = identity ?? LinkIdentity.generate();
    _loaded = true;
    _enabled = json['enabled'] == true;
    _desktopEnabled = json['desktopEnabled'] == true;
    if (identity != null) {
      if (json['desktopClients'] case final Map<String, Object?> clients) {
        for (final MapEntry(:key, :value) in clients.entries) {
          if (value is String && keyOfDeviceId(key) != null) {
            _desktopClients[key] = value;
          }
        }
      }
    }
    _discoverable = json['discoverable'] != false;
    _allowScreenView = json['allowScreenView'] == true;
    _allowScreenControl =
        _allowScreenView && json['allowScreenControl'] == true;
    _autoVirtualDisplay = json['autoVirtualDisplay'] != false;
    screenHost.configure(
      allowView: _allowScreenView,
      allowControl: _allowScreenControl,
      autoVirtualDisplay: _autoVirtualDisplay,
    );
    if (_allowScreenView) {
      unawaited(screenHost.refreshPermissions());
    }
    unawaited(screenHost.reconcileVirtualDisplayOnStartup());
    _pinnedRelays = _relayList(json['pinnedRelays']);
    if (_pinnedRelays.isEmpty && json['pinnedRelay'] is String) {
      _pinnedRelays = _relayList([json['pinnedRelay']]);
    }
    if (json['linkPort'] case final int port when validLinkPort(port)) {
      _linkPort = port;
    }
    _portmap = json['portmap'] != false;
    if (json['publicAddress'] case final String text) {
      _publicAddress = PublicAddress.parse(text);
    }
    _relayMode =
        LinkRelayMode.values.asNameMap()[json['relayMode']] ??
        LinkRelayMode.auto;
    // One's own relays, kept before there was a choice: listed.
    final own = _relayList(json['relays']);
    if (json['relayMode'] == null && own.isNotEmpty) {
      _pinnedRelays = own;
      _relayMode = LinkRelayMode.pinned;
    }
    _legacy = [
      for (final phone in (json['legacyPhones'] as List?) ?? const [])
        if (phone is Map<String, Object?>) LegacyPhone.fromJson(phone),
    ];
    final kept = [
      for (final phone in (json['phones'] as List?) ?? const [])
        if (phone is Map<String, Object?>) phone,
    ];
    if (identity == null) {
      // The key of before (or none): the phones paired with it cannot
      // connect to the new one. Shown as needing pairing again.
      _legacy = [
        ..._legacy,
        for (final phone in kept) LegacyPhone.fromJson(phone),
      ];
      save = true;
    } else {
      for (final phone in kept) {
        try {
          final paired = PairedPhone.fromJson(phone);
          _phones[paired.id] = paired;
        } on Object {
          // Not one this version reads.
        }
      }
    }
    if (json['pathCounts'] case final Map<String, Object?> counts) {
      _counts = LinkPathCounts({
        for (final MapEntry(:key, :value) in counts.entries)
          if (value is int) key: value,
      });
    }
    _device = await platform.device();
    desktops.restore(identity == null ? null : json['desktopHosts']);
    if (save) await _save();
    notifyListeners();
    if (_needsNode) await _start();
    _syncPush();
  }

  Map<String, Object?> _toJson() => {
    'version': 2,
    'identity': _identity.toJson(),
    'enabled': _enabled,
    'desktopEnabled': _desktopEnabled,
    if (_desktopClients.isNotEmpty) 'desktopClients': Map.of(_desktopClients),
    if (desktops.hosts.isNotEmpty) 'desktopHosts': desktops.toJson(),
    'discoverable': _discoverable,
    'allowScreenView': _allowScreenView,
    'allowScreenControl': allowScreenControl,
    'autoVirtualDisplay': _autoVirtualDisplay,
    'relayMode': _relayMode.name,
    if (_pinnedRelays.isNotEmpty) 'pinnedRelays': _pinnedRelays,
    // For a version before there were more than one.
    'pinnedRelay': ?_pinnedRelays.firstOrNull,
    'linkPort': _linkPort,
    'portmap': _portmap,
    if (_publicAddress != null) 'publicAddress': _publicAddress.toString(),
    'phones': [for (final phone in _phones.values) phone.toJson()],
    if (_legacy.isNotEmpty)
      'legacyPhones': [for (final phone in _legacy) phone.toJson()],
    'pathCounts': _counts.toJson(),
  };

  Future<void> _saving = Future.value();

  Future<void> _save() {
    final platform = this.platform;
    if (platform == null || !_loaded) return Future.value();
    final json = _toJson();
    return _saving = _saving.then(
      (_) => platform.write(json).catchError((Object error) {
        debugPrint('mobile.json not kept: $error');
      }),
    );
  }

  /// [sent] of [pathCounts] got through the usage report.
  void pathCountsSent(Map<String, int> sent) {
    _counts.sent(sent);
    unawaited(_save());
  }

  // --- Settings ---------------------------------------------------------------

  // --- Pushes -----------------------------------------------------------------

  PushWatcher? _push;

  /// Telling the phones that are away of what happens, while the link is
  /// on and a phone asked to be.
  void _syncPush() {
    final wanted =
        _loaded &&
        _enabled &&
        !_disposed &&
        _phones.values.any((phone) => phone.push != null);
    if (wanted && _push == null) {
      _push = PushWatcher(
        workspace: workspace,
        bots: bots,
        desktopId: () => id,
        desktopName: () => _deviceInfo().name,
        away: _awayPhones,
        send: _sendPush,
      )..start();
    } else if (!wanted) {
      _push?.dispose();
      _push = null;
    }
  }

  /// The phones to push to: those with a token, unless connected and in
  /// front.
  List<PhonePush> _awayPhones() => [
    for (final phone in _phones.values)
      if (phone.push case final push?
          when !_connections.any(
            (connection) =>
                connection.phone?.id == phone.id && !connection.away,
          ))
        push,
  ];

  Future<bool> _sendPush(PhonePush push, PushMessage message) async {
    final platform = this.platform;
    if (platform == null) return true;
    try {
      final (status, _) = await platform.postJson(pushEndpoint, {
        'token': push.token,
        if (push.sandbox) 'sandbox': true,
        'id': notificationIdOf(message.key),
        'key': message.key,
        'title': message.title,
        'body': message.body,
      });
      if (status != 410) return true;
      // The app gone from the phone, or another build in its place: asked
      // again when it connects.
      for (final phone in [..._phones.values]) {
        if (phone.push?.token == push.token) {
          _phones[phone.id] = phone.withPush(null);
        }
      }
      unawaited(_save());
      _syncPush();
      return false;
    } on Object catch (error) {
      debugPrint('push not sent: $error');
      return true;
    }
  }

  /// [phone] asked to be pushed [params] ([LinkMethods.push]); none, no
  /// more.
  void _setPush(PairedPhone phone, Map<String, Object?> params) {
    final push = PhonePush.fromJson(params);
    final had = _phones[phone.id];
    if (had == null) return;
    if (jsonEncode(had.push?.toJson()) == jsonEncode(push?.toJson())) return;
    _phones[phone.id] = had.withPush(push);
    unawaited(_save());
    _syncPush();
  }

  Future<void> setEnabled(bool enabled) async {
    if (!_loaded || enabled == _enabled) return;
    _enabled = enabled;
    unawaited(_save());
    notifyListeners();
    _syncPush();
    if (enabled) {
      await _start();
    } else {
      endPairing();
      if (_needsNode) {
        for (final connection in [..._connections]) {
          if (connection.phone != null) unawaited(connection.peer.close());
        }
      } else {
        await _stopUnused();
      }
    }
  }

  Future<void> setDesktopEnabled(bool enabled) async {
    if (!ready || enabled == _desktopEnabled) return;
    _desktopEnabled = enabled;
    unawaited(_save());
    if (!enabled) {
      endDesktopPairing();
      for (final connection in [..._connections]) {
        if (connection.desktop) {
          connection.bridge?.dispose();
          connection.bridge = null;
          unawaited(connection.peer.close());
        }
      }
    }
    notifyListeners();
    if (enabled) {
      await _start();
    } else if (!_needsNode) {
      await _stopUnused();
    }
  }

  void setDiscoverable(bool discoverable) {
    if (!_loaded || discoverable == _discoverable) return;
    _discoverable = discoverable;
    unawaited(_save());
    notifyListeners();
  }

  void setAllowScreenView(bool allowed) {
    if (!_loaded || allowed == _allowScreenView) return;
    _allowScreenView = allowed;
    if (!allowed) {
      _allowScreenControl = false;
    }
    screenHost.configure(
      allowView: _allowScreenView,
      allowControl: _allowScreenControl,
    );
    if (allowed) {
      unawaited(screenHost.refreshPermissions());
    }
    unawaited(_save());
    notifyListeners();
  }

  void setAllowScreenControl(bool allowed) {
    if (!_loaded) return;
    final effective = _allowScreenView && allowed;
    if (effective == allowScreenControl) return;
    _allowScreenControl = effective;
    screenHost.configure(allowControl: _allowScreenControl);
    if (effective) {
      unawaited(screenHost.refreshPermissions());
    }
    unawaited(_save());
    notifyListeners();
  }

  void setAutoVirtualDisplay(bool enabled) {
    if (!_loaded || enabled == _autoVirtualDisplay) return;
    _autoVirtualDisplay = enabled;
    screenHost.configure(autoVirtualDisplay: _autoVirtualDisplay);
    unawaited(_save());
    notifyListeners();
  }

  void _onScreenHostChanged() {
    if (!_disposed) notifyListeners();
  }

  Future<void> setRelayMode(LinkRelayMode mode) async {
    if (!_loaded || mode == _relayMode) return;
    await _relaysChanging(() {
      // Pinned with none listed yet: the one in use, if one is.
      if (mode == LinkRelayMode.pinned && _pinnedRelays.isEmpty) {
        _pinnedRelays = [
          ?_info?.home.where((status) => status.connected).firstOrNull?.url,
        ];
      }
      _relayMode = mode;
    });
  }

  /// Keeps to [urls], in order, the first that can be reached: BaoCode's
  /// relays, or the user's own. None, nothing changed.
  Future<void> setPinnedRelays(List<String> urls) async {
    final list = _relayList(urls);
    if (!_loaded || list.isEmpty) return;
    await _relaysChanging(() {
      _pinnedRelays = list;
      _relayMode = LinkRelayMode.pinned;
    });
  }

  /// [json]'s relay URLs, each once.
  static List<String> _relayList(Object? json) => {
    for (final url in (json as List?)?.whereType<String>() ?? const <String>[])
      ?parseRelayUrl(url),
  }.toList();

  /// Takes [port] for the link from now on (one a phone can be told).
  /// Answers false, changing nothing, for a port that is not one.
  Future<bool> setLinkPort(int port) async {
    if (!validLinkPort(port)) return false;
    if (!_loaded || port == _linkPort) return true;
    await _relaysChanging(() => _linkPort = port, always: true);
    return true;
  }

  /// Enables or disables automatic router port mapping (UPnP / NAT-PMP / PCP).
  Future<void> setPortmap(bool enabled) async {
    if (!_loaded || enabled == _portmap) return;
    await _relaysChanging(() => _portmap = enabled, always: true);
  }

  /// Sets or clears the optional public address / DDNS domain (`IPv4[:port]`,
  /// `[IPv6]:port`, `IPv6`, or `domain[:port]`). Empty or null clears it.
  /// Returns false without changing anything if invalid.
  Future<bool> setPublicAddress(String? text) async {
    final trimmed = text?.trim() ?? '';
    final PublicAddress? parsed;
    if (trimmed.isEmpty) {
      parsed = null;
    } else {
      parsed = PublicAddress.parse(trimmed);
      if (parsed == null) return false;
    }
    if (!_loaded || parsed == _publicAddress) return true;
    final beforeExternal = _externalAddrs;
    _publicAddress = parsed;
    final afterExternal = _externalAddrs;
    unawaited(_save());
    notifyListeners();
    if (_needsNode && !listEquals(beforeExternal, afterExternal)) {
      await _stop();
      await _start();
    }
    return true;
  }

  /// Makes [change] to the link's settings, kept; on the network again
  /// when the relay bound to changed, or with [always]. The relays listed
  /// changed, the first is kept to again.
  Future<void> _relaysChanging(
    void Function() change, {
    bool always = false,
  }) async {
    final before = relays;
    final bound = _bound;
    change();
    if (!listEquals(before, relays)) {
      _active = 0;
      _turnedAway.clear();
      _healStep = 0;
    }
    unawaited(_save());
    notifyListeners();
    if (_needsNode && (always || !listEquals(bound, _bound))) {
      await _stop();
      await _start();
    }
  }

  // --- Falling back ----------------------------------------------------------

  /// Looks again at the relays listed when it is time to: soon once the
  /// one kept to is out of reach, now and then while one before it is
  /// not kept to; never with one alone, or none listed.
  void _scheduleRecheck() {
    final relay = activeRelay;
    if (_status != LinkHostStatus.listening || _disposed) {
      _cancelRecheck();
      _cancelHeal();
      return;
    }
    if (relay == null || relays.length < 2) {
      _cancelRecheck();
      _scheduleHeal();
      return;
    }
    _cancelHeal();
    if (_info?.denied != null) _turnedAway.add(relay);
    final down = _down(relay);
    if (!down && _active == 0) {
      _cancelRecheck();
      return;
    }
    // Already looked at for this; out of reach, sooner than to go back.
    if (_recheck != null && (!down || _recheckDown)) return;
    _recheckIn(down ? relayFailover : relayRecheck, down: down);
  }

  /// Schedules a relay health probe when in auto mode (or single-relay pinned
  /// mode) and the endpoint is not connected to its home relay.
  void _scheduleHeal() {
    if (_relayMode == LinkRelayMode.direct ||
        relays.isEmpty ||
        _status != LinkHostStatus.listening ||
        _disposed) {
      _cancelHeal();
      return;
    }
    if (_info?.online == true) {
      _healStep = 0;
      _cancelHeal();
      return;
    }
    if (_info?.denied != null) {
      _cancelHeal();
      return;
    }
    if (_healTimer != null || _healing) return;
    final wait = relayHeal * (1 << _healStep.clamp(0, 2));
    _healTimer = Timer(wait, () {
      _healTimer = null;
      unawaited(_healRelay());
    });
  }

  void _cancelHeal() {
    _healTimer?.cancel();
    _healTimer = null;
  }

  Future<void> _healRelay() async {
    final platform = this.platform;
    if (platform == null ||
        _healing ||
        _disposed ||
        !_needsNode ||
        _status != LinkHostStatus.listening ||
        _relayMode == LinkRelayMode.direct) {
      return;
    }
    if (_info?.online == true) {
      _healStep = 0;
      return;
    }
    final list = relays;
    if (list.isEmpty) return;
    _healing = true;
    try {
      var reachable = false;
      for (final url in list) {
        if (await platform.probeRelay(url)) {
          reachable = true;
          break;
        }
      }
      if (_disposed ||
          !_needsNode ||
          _status != LinkHostStatus.listening ||
          _info?.online == true) {
        return;
      }
      _healStep = (_healStep + 1).clamp(0, 2);
      if (reachable) {
        appEvent('link', 'relay offline while reachable; rebinding endpoint');
        debugPrint('link: relay offline while reachable, rebinding endpoint');
        await _stop();
        if (_needsNode && !_disposed) await _start();
        return;
      }
    } finally {
      _healing = false;
    }
    _scheduleHeal();
  }

  /// [relay], the one kept to, cannot be kept to now.
  bool _down(String relay) =>
      _turnedAway.contains(relay) || !(_info?.online ?? false);

  void _recheckIn(Duration wait, {required bool down}) {
    _recheck?.cancel();
    _recheckDown = down;
    _recheck = Timer(wait, () {
      _recheck = null;
      unawaited(_fallBack());
    });
  }

  void _cancelRecheck() {
    _recheck?.cancel();
    _recheck = null;
  }

  /// Keeps to the first listed that answers: of those before the one kept
  /// to, while it is reached; of all, while it is not. None answers, it
  /// stays (iroh keeps trying it), and looks again later.
  Future<void> _fallBack() async {
    final platform = this.platform;
    final relay = activeRelay;
    if (platform == null || relay == null || _rechecking) return;
    final down = _down(relay);
    final list = relays;
    _rechecking = true;
    try {
      for (var i = 0; i < list.length; i++) {
        if (i == _active || (!down && i > _active)) continue;
        if (_turnedAway.contains(list[i])) continue;
        if (!await platform.probeRelay(list[i])) continue;
        // The settings, or the link, changed meanwhile.
        if (!listEquals(list, relays) ||
            activeRelay != relay ||
            _status != LinkHostStatus.listening) {
          return;
        }
        debugPrint(
          'relay: $relay ${down ? 'out of reach' : 'kept to'}, '
          'now ${list[i]}',
        );
        _active = i;
        await _stop();
        await _start();
        return;
      }
    } finally {
      _rechecking = false;
    }
    // Still where it was: looked at again later.
    if (activeRelay == relay &&
        _status == LinkHostStatus.listening &&
        _recheck == null) {
      _recheckIn(relayRecheck, down: _down(relay));
    }
  }

  /// Forgets a phone paired before the link moved to iroh.
  void forgetLegacy(LegacyPhone phone) {
    _legacy = [..._legacy]..remove(phone);
    unawaited(_save());
    notifyListeners();
  }

  // --- On the network ---------------------------------------------------------

  Future<void> _network = Future.value();

  Future<void> _runOnNetwork(Future<void> Function() work) {
    final result = _network.then((_) => work());
    _network = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> _start() => _runOnNetwork(_startNetwork);
  Future<void> _stop() => _runOnNetwork(_stopNetwork);
  Future<void> _stopUnused() => _runOnNetwork(() async {
    if (!_needsNode) await _stopNetwork();
  });

  Future<void> _startNetwork() async {
    final platform = this.platform;
    if (platform == null || _node != null || !_needsNode || _disposed) return;
    _status = LinkHostStatus.starting;
    _error = null;
    notifyListeners();
    try {
      final node = await platform.bind(
        _identity,
        relays: _bound,
        port: _linkPort,
        // Direct-only: phones were told this port, so there is no other.
        strictPort: _relayMode == LinkRelayMode.direct,
        portmap: _portmap,
        externalAddrs: _externalAddrs,
      );
      if (!_needsNode || _disposed) {
        await node.close();
        return;
      }
      _node = node;
      _accepting = node.incoming.listen(
        (connection) => unawaited(_accept(connection)),
      );
      _info = await node.info();
      _watching = node.changes.listen((info) {
        _info = info;
        _scheduleRecheck();
        notifyListeners();
      });
      _status = LinkHostStatus.listening;
    } on Object catch (error) {
      _status = LinkHostStatus.failed;
      _error = '$error';
    }
    _scheduleRecheck();
    notifyListeners();
  }

  Future<void> _stopNetwork() async {
    final node = _node;
    _node = null;
    _cancelRecheck();
    _cancelHeal();
    await _accepting?.cancel();
    _accepting = null;
    await _watching?.cancel();
    _watching = null;
    if (screenHost.isActive) {
      await screenHost.stopAll();
    }
    for (final connection in [..._connections]) {
      await connection.peer.close();
    }
    _connections.clear();
    _offer = null;
    _expiry?.cancel();
    _desktopOffer = null;
    _desktopExpiry?.cancel();
    _pending = null;
    _info = null;
    await node?.close();
    _status = LinkHostStatus.off;
    notifyListeners();
  }

  /// Where it stands on the network, asked again now.
  Future<void> refresh() async {
    final node = _node;
    if (node == null) return;
    _info = await node.info();
    _scheduleRecheck();
    notifyListeners();
  }

  /// The relays to tell a phone: the one kept to now first, then the rest
  /// (all those listed: it may fall back to any of them).
  /// None, on purpose, in direct-only mode.
  List<String> get _tellRelays => _relayMode == LinkRelayMode.direct
      ? const []
      : {...?_info?.relays, ...relays}.toList();

  /// The addresses to tell a phone: on the LAN first, a few at most (the
  /// QR code stays easy to scan), reserving room for manual and public
  /// addresses so virtual interfaces cannot crowd them out.
  List<String> get _tellAddrs {
    const limit = 8;
    final manual = effectivePublicAddress;
    final discovered = _info?.addrs ?? const <String>[];
    final lan = <String>[];
    final publicAddrs = <String>[?manual];
    for (final addr in discovered) {
      if (addr == manual) continue;
      if (isLanAddress(addr)) {
        if (!lan.contains(addr)) lan.add(addr);
      } else {
        if (!publicAddrs.contains(addr)) publicAddrs.add(addr);
      }
    }
    if (lan.length + publicAddrs.length <= limit) {
      return [...lan, ...publicAddrs];
    }
    final reservedPublic = publicAddrs.length.clamp(0, limit ~/ 2);
    final lanCount = lan.length.clamp(0, limit - reservedPublic);
    final publicCount = (limit - lanCount).clamp(0, publicAddrs.length);
    return [...lan.take(lanCount), ...publicAddrs.take(publicCount)];
  }

  DeviceInfo _deviceInfo() =>
      (_device ?? const DeviceInfo(name: '', kind: '', system: '')).copyWith(
        relays: _tellRelays,
        addrs: _tellAddrs,
        direct: _relayMode == LinkRelayMode.direct,
      );

  // --- Pairing ----------------------------------------------------------------

  /// Shows a new code to pair a phone with, allowing phones first if they
  /// were not.
  Future<PairingOffer?> beginPairing() async {
    if (!_loaded) return null;
    if (!_enabled) await setEnabled(true);
    await refresh();
    if (_status != LinkHostStatus.listening) return null;
    _justPaired = null;
    _offer = PairingOffer(
      name: _device?.name ?? '',
      key: _identity.publicKey,
      token: randomBytes(16),
      expires: DateTime.now().add(offerLifetime),
      relays: _tellRelays,
      addrs: _tellAddrs,
      direct: _relayMode == LinkRelayMode.direct,
    );
    // Expired: no longer advertised as pairing.
    _expiry?.cancel();
    _expiry = Timer(offerLifetime, notifyListeners);
    notifyListeners();
    return _offer;
  }

  Future<PairingOffer?> beginDesktopPairing() async {
    if (!ready || _disposed) return null;
    if (!_desktopEnabled) await setDesktopEnabled(true);
    await _start();
    await refresh();
    if (!_desktopEnabled || _status != LinkHostStatus.listening) return null;
    endDesktopPairing();
    final offer = _desktopOffer = PairingOffer(
      name: deviceName,
      key: _identity.publicKey,
      token: randomBytes(16),
      expires: DateTime.now().add(offerLifetime),
      relays: _tellRelays,
      addrs: _tellAddrs,
      direct: _relayMode == LinkRelayMode.direct,
    );
    _desktopExpiry = Timer(offerLifetime, endDesktopPairing);
    notifyListeners();
    return offer;
  }

  void endDesktopPairing() {
    _desktopExpiry?.cancel();
    _desktopOffer = null;
    if (desktopPending case final pending?) {
      _pending = null;
      _turnAway(pending);
    }
    notifyListeners();
  }

  void approveDesktopPairing() {
    final pending = desktopPending;
    final offer = _desktopOffer;
    if (pending == null || offer == null || offer.expiredAt(DateTime.now())) {
      return;
    }
    _approve(pending);
  }

  /// No longer shows the code; a phone comparing codes is turned away.
  void endPairing() {
    _offer = null;
    _expiry?.cancel();
    if (pending case final pair?) {
      _pending = null;
      _turnAway(pair);
    }
    notifyListeners();
  }

  /// The codes did not match, as the user says here: the phone is turned
  /// away, and the code shown no longer taken.
  void rejectPending() {
    final pending = this.pending;
    if (pending == null) return;
    _pending = null;
    _offer = null;
    _expiry?.cancel();
    _turnAway(pending);
    notifyListeners();
  }

  /// The codes matched, as the user says here, for a phone that found this
  /// desktop nearby: kept once it says so too (at once if it did).
  void approvePending() {
    final pending = this.pending;
    if (pending == null || !pending.needsApproval) return;
    _approve(pending);
  }

  void _approve(PendingPairing pending) {
    pending.approved = true;
    if (pending._confirmed case final confirmed?) {
      confirmed.complete(_finishPairing(pending));
    }
    notifyListeners();
  }

  /// Tells a phone waiting for the user here that it was turned down,
  /// then lets it go.
  void _turnAway(PendingPairing pending) {
    final confirmed = pending._confirmed;
    if (confirmed != null && !confirmed.isCompleted) {
      confirmed.completeError(
        const LinkRemoteException(LinkErrors.rejected, 'Turned down'),
      );
    }
    // After the answer has gone.
    Timer(
      const Duration(milliseconds: 200),
      () => unawaited(pending._connection.peer.close()),
    );
  }

  /// Forgets [phone]: told so, if it is connected, and disconnected.
  void unpair(PairedPhone phone) {
    if (_phones.remove(phone.id) == null) return;
    unawaited(screenHost.stopForPeer(phone.id));
    for (final connection in [..._connections]) {
      if (connection.phone?.id == phone.id) {
        connection.peer.emit(LinkEvents.unpaired);
        unawaited(connection.peer.close());
      }
    }
    unawaited(_save());
    _syncPush();
    notifyListeners();
  }

  // --- Phones -----------------------------------------------------------------

  Future<void> _accept(LinkConnection link) async {
    final key = keyOfDeviceId(link.remote);
    if (key == null || (!_enabled && !_desktopEnabled) || link.remote == id) {
      link.close();
      return;
    }
    final LinkPeer peer;
    try {
      peer = await LinkPeer.accept(link);
    } on Object {
      return;
    }
    if (_disposed || (!_enabled && !_desktopEnabled)) {
      unawaited(peer.close());
      return;
    }
    final connection = _Connection(peer, key);
    peer.onRequest = (method, params) =>
        _request(connection, key, method, params);
    _connections.add(connection);
    connection.watchPath(link, pathSettle, (kind) {
      _counts.add(kind);
      unawaited(_save());
    }, notifyListeners);
    unawaited(
      peer.done.then((_) {
        _connections.remove(connection);
        connection.dispose();
        connection.bridge?.dispose();
        if (_pending case final pending?
            when pending._connection == connection) {
          _pending = null;
          // Gone while the user here was asked.
          if (pending._confirmed case final confirmed?
              when !confirmed.isCompleted) {
            confirmed.completeError(const LinkClosedException('gone'));
          }
        }
        if (connection.phone case final phone?
            when _phones.containsKey(phone.id)) {
          _phones[phone.id] = _phones[phone.id]!.copyWith(
            lastSeen: DateTime.now(),
          );
          unawaited(_save());
        }
        notifyListeners();
      }),
    );
  }

  Future<Object?> _request(
    _Connection connection,
    Uint8List key,
    String method,
    Map<String, Object?> params,
  ) async {
    if (connection.desktop) {
      return _desktopRequest(connection, method, params);
    }
    if (connection.bridge case final bridge?) {
      if (!_enabled) {
        throw const LinkRemoteException(LinkErrors.unpaired, 'Link disabled');
      }
      if (method == LinkMethods.push) {
        if (connection.phone case final phone?) _setPush(phone, params);
        return null;
      }
      if (method == LinkMethods.away) {
        connection.away = params['away'] == true;
        return null;
      }
      if (method == LinkMethods.unpair) {
        if (connection.phone case final phone?) {
          _phones.remove(phone.id);
          unawaited(_save());
          _syncPush();
          notifyListeners();
        }
        // After the answer has gone.
        Timer(
          const Duration(milliseconds: 200),
          () => unawaited(connection.peer.close()),
        );
        return null;
      }
      return bridge.handle(method, params);
    }
    switch (method) {
      case LinkMethods.hello:
        final name = params['name'] as String? ?? '';
        final system = params['system'] as String? ?? '';
        if (params['client'] == desktopLinkClient ||
            _desktopClients.containsKey(connection.id)) {
          return _desktopHello(connection, key, name, system, params);
        }
        if (!_enabled) {
          throw const LinkRemoteException(
            LinkErrors.unpaired,
            'Phone link disabled',
          );
        }
        if (_phones[connection.id] case final phone?) {
          _phones[phone.id] = phone.copyWith(
            name: name.isEmpty ? null : name,
            system: system.isEmpty ? null : system,
            lastSeen: DateTime.now(),
          );
          unawaited(_save());
          _connect(connection, _phones[phone.id]!, acks: params['ack'] == true);
          return {'device': _deviceInfo().toJson()};
        }
        final offer = _offer;
        final token = switch (params['token']) {
          final String text => _decode(text),
          _ => null,
        };
        if (token == null && params['request'] == true) {
          // Found nearby: no secret, so the user here allows it.
          if (offer == null || offer.expiredAt(DateTime.now())) {
            throw const LinkRemoteException(
              LinkErrors.notPairing,
              'Not pairing a phone now',
            );
          }
          if (_pending != null) {
            throw const LinkRemoteException(
              LinkErrors.busy,
              'Another phone is pairing',
            );
          }
          _pending = PendingPairing._(
            connection,
            name,
            system,
            safetyCode(_identity.publicKey, key),
            needsApproval: true,
          );
          notifyListeners();
          return {
            'device': _deviceInfo().toJson(),
            'pairing': true,
            'approval': true,
          };
        }
        if (token == null) {
          throw const LinkRemoteException(LinkErrors.unpaired, 'Not paired');
        }
        if (offer == null ||
            offer.expiredAt(DateTime.now()) ||
            !_same(token, offer.token) ||
            _pending != null) {
          throw const LinkRemoteException(
            LinkErrors.badToken,
            'The code is not shown, or has expired',
          );
        }
        _pending = PendingPairing._(
          connection,
          name,
          system,
          safetyCode(_identity.publicKey, key),
        );
        notifyListeners();
        return {'device': _deviceInfo().toJson(), 'pairing': true};
      case LinkMethods.confirm:
        final pending = _pending;
        if (pending == null ||
            pending._connection != connection ||
            (pending.desktop &&
                (!_desktopEnabled ||
                    _desktopOffer?.expiredAt(DateTime.now()) != false))) {
          throw const LinkRemoteException(LinkErrors.unpaired, 'Not pairing');
        }
        if (pending.needsApproval && !pending.approved) {
          // Answered once the user here says.
          final confirmed = pending._confirmed ??= Completer();
          notifyListeners();
          return confirmed.future;
        }
        return _finishPairing(pending);
    }
    throw const LinkRemoteException(LinkErrors.unpaired, 'Not paired');
  }

  Map<String, Object?> _desktopHello(
    _Connection connection,
    Uint8List key,
    String name,
    String system,
    Map<String, Object?> params,
  ) {
    if (!_desktopEnabled) {
      throw const LinkRemoteException(
        LinkErrors.unpaired,
        'Desktop link disabled',
      );
    }
    if (params['token'] == null && _desktopClients.containsKey(connection.id)) {
      if (name.isNotEmpty && _desktopClients[connection.id] != name) {
        _desktopClients[connection.id] = name;
        unawaited(_save());
      }
      _connectDesktop(connection, acks: params['ack'] == true);
      return _desktopHelloReply();
    }
    final offer = _desktopOffer;
    final token = switch (params['token']) {
      final String text => _decode(text),
      _ => null,
    };
    if (token == null) {
      throw const LinkRemoteException(LinkErrors.unpaired, 'Not paired');
    }
    if (offer == null ||
        offer.expiredAt(DateTime.now()) ||
        !_same(token, offer.token)) {
      throw const LinkRemoteException(
        LinkErrors.badToken,
        'Desktop invitation expired or invalid',
      );
    }
    if (_pending != null) {
      throw const LinkRemoteException(
        LinkErrors.busy,
        'Another device is pairing',
      );
    }
    _pending = PendingPairing._(
      connection,
      name,
      system,
      safetyCode(_identity.publicKey, key),
      needsApproval: true,
      desktop: true,
    );
    notifyListeners();
    return {..._desktopHelloReply(), 'pairing': true, 'approval': true};
  }

  Map<String, Object?> _desktopHelloReply() => {
    'desktop': true,
    'device': _deviceInfo().toJson(),
  };

  Future<Object?> _desktopRequest(
    _Connection connection,
    String method,
    Map<String, Object?> params,
  ) async {
    final bridge = connection.bridge;
    if (!_desktopEnabled ||
        !_desktopClients.containsKey(connection.id) ||
        bridge == null) {
      throw const LinkRemoteException(LinkErrors.unpaired, 'Not paired');
    }
    switch (method) {
      case LinkMethods.unpair:
        _desktopClients.remove(connection.id);
        connection.bridge = null;
        bridge.dispose();
        unawaited(_save());
        notifyListeners();
        Timer(
          const Duration(milliseconds: 200),
          () => unawaited(connection.peer.close()),
        );
        return null;
      case LinkMethods.state:
      case LinkMethods.draft:
      case LinkMethods.open:
      case LinkMethods.earlier:
      case LinkMethods.close:
        return bridge.handle(method, params);
      case LinkMethods.send:
        return bridge.handle(method, {
          'session': params['session'] is String ? params['session'] : '',
          'text': params['text'],
          'id': params['id'],
        });
      case LinkMethods.answer:
        if (params['answer'] case {
          't': 'approval',
          'decision': 'allowOnce' || 'deny',
        }) {
          return bridge.handle(method, params);
        }
    }
    throw const LinkRemoteException(
      LinkErrors.unknown,
      'Unavailable for desktop link',
    );
  }

  void _connectDesktop(_Connection connection, {bool acks = true}) {
    for (final other in [..._connections]) {
      if (other != connection && other.desktop && other.id == connection.id) {
        other.bridge?.dispose();
        other.bridge = null;
        unawaited(other.peer.close());
      }
    }
    connection
      ..desktop = true
      ..bridge = (WorkspaceBridge(
        workspace: workspace,
        peer: connection.peer,
        device: _deviceInfo,
        desktop: true,
        acks: acks,
      )..start());
    notifyListeners();
  }

  /// Keeps the device once the required confirmations have arrived.
  Map<String, Object?> _finishPairing(PendingPairing pending) {
    final connection = pending._connection;
    if (pending.desktop) {
      _desktopClients[connection.id] = pending.name;
      _pending = null;
      _desktopOffer = null;
      _desktopExpiry?.cancel();
      unawaited(_save());
      _connectDesktop(connection);
      return _desktopHelloReply();
    }
    final phone = PairedPhone(
      key: connection.key,
      name: pending.name,
      system: pending.system,
      pairedAt: DateTime.now(),
      lastSeen: DateTime.now(),
    );
    _phones[phone.id] = phone;
    // The same phone, paired again since the move to iroh.
    _legacy = [
      for (final legacy in _legacy)
        if (legacy.name != phone.name) legacy,
    ];
    _pending = null;
    _offer = null;
    _expiry?.cancel();
    _justPaired = phone;
    unawaited(_save());
    _connect(connection, phone);
    return {'device': _deviceInfo().toJson()};
  }

  void _connect(
    _Connection connection,
    PairedPhone phone, {
    bool acks = false,
  }) {
    // One connection a phone: an older one is gone, not closed yet.
    for (final other in [..._connections]) {
      if (other != connection && other.phone?.id == phone.id) {
        unawaited(other.peer.close());
      }
    }
    connection.peer.onChannel = (method, params, channel) {
      if (method == LinkMethods.screenStream) {
        final currentPhone = _phones[phone.id] ?? phone;
        final deviceName = currentPhone.name.isNotEmpty
            ? currentPhone.name
            : currentPhone.system;
        return screenHost.handleChannel(
          connection.peer,
          deviceName,
          params,
          channel,
        );
      }
      throw LinkRemoteException(LinkErrors.unknown, 'No such channel: $method');
    };
    connection
      ..phone = phone
      ..bridge = (WorkspaceBridge(
        workspace: workspace,
        peer: connection.peer,
        device: _deviceInfo,
        branchOf: (project) =>
            project.host == null ? platform?.branchOf(project.root) : null,
        filesOf: filesOf,
        reachHost: reachHost,
        customizations: customizations,
        bots: bots,
        quota: quota,
        screenHost: screenHost,
        acks: acks,
      )..start());
    notifyListeners();
  }

  static Uint8List? _decode(String text) {
    try {
      return decodeKey(text);
    } on FormatException {
      return null;
    }
  }

  /// In constant time: how much of a token matched is not told by how long
  /// it took.
  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  // --- Being found -------------------------------------------------------------

  /// What is advertised now, and the handle to stop it.
  (LinkAdvert, LinkAdvertising)? _advertised;

  /// What is being made so: one change at a time.
  Future<void> _advertising = Future.value();

  /// Whether the app is quitting: advertised no more (see [stopAdvertising]).
  bool _unadvertised = false;

  /// No longer found on the LAN, as the app quits. On Windows the broadcast
  /// left to the engine's teardown takes the app down with it: its plugin
  /// lets go of its channel after the engine's messenger is gone. Not waited
  /// on for long: the quit goes on.
  Future<void> stopAdvertising() {
    _unadvertised = true;
    _syncAdvert();
    return _advertising.timeout(const Duration(seconds: 2), onTimeout: () {});
  }

  /// What this desktop should advertise now: nothing unless on the network
  /// and discoverable.
  LinkAdvert? get _wantedAdvert {
    final port = _info?.port;
    if (_disposed ||
        _unadvertised ||
        !_loaded ||
        !_enabled ||
        !_discoverable ||
        _status != LinkHostStatus.listening ||
        port == null) {
      return null;
    }
    final offer = _offer;
    return LinkAdvert(
      name: _device?.name ?? '',
      key: _identity.publicKey,
      port: port,
      pairing:
          offer != null && !offer.expiredAt(DateTime.now()) && _pending == null,
    );
  }

  /// Advertises what this desktop should, now that something changed.
  void _syncAdvert() {
    final platform = this.platform;
    if (platform == null) return;
    _advertising = _advertising.then((_) async {
      final wanted = _wantedAdvert;
      final current = _advertised;
      if (wanted == null && current == null) return;
      if (wanted != null && current != null && wanted.sameAs(current.$1)) {
        return;
      }
      _advertised = null;
      await current?.$2.stop();
      if (wanted == null) return;
      final advertising = await platform.advertise(wanted);
      if (advertising == null) return;
      // Changed meanwhile: the next sync puts it right.
      _advertised = (wanted, advertising);
      if (_wantedAdvert case final now? when now.sameAs(wanted)) return;
      _syncAdvert();
    });
  }

  /// Advertised as it should be, once the changes so far are: for tests.
  @visibleForTesting
  Future<void> get advertising => _advertising;

  bool _disposed = false;

  @override
  void notifyListeners() {
    _syncAdvert();
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    screenHost.removeListener(_onScreenHostChanged);
    _expiry?.cancel();
    _desktopExpiry?.cancel();
    desktops.dispose();
    _syncPush();
    unawaited(_stop());
    _syncAdvert();
    if (_ownsScreenHost) {
      screenHost.dispose();
    }
    super.dispose();
  }
}

class _Connection {
  _Connection(this.peer, this.key) : id = deviceIdOf(key);

  final LinkPeer peer;

  /// The phone's key, and its id from it.
  final Uint8List key;
  final String id;

  /// Once paired, or known.
  PairedPhone? phone;
  bool desktop = false;
  WorkspaceBridge? bridge;

  /// Its app in the background ([LinkMethods.away]): pushed to.
  bool away = false;

  /// The path to it now.
  LinkPath path = LinkPath.none;

  StreamSubscription<LinkPath>? _paths;
  Timer? _settle;

  /// Follows [connection]'s path; once it has had [settle] to find its way
  /// (or ends sooner), tells [count] the best it found.
  void watchPath(
    LinkConnection connection,
    Duration settle,
    void Function(LinkPathKind kind) count,
    void Function() changed,
  ) {
    var best = LinkPathKind.none;
    var counted = false;
    void countOnce() {
      if (counted) return;
      counted = true;
      count(best);
    }

    _paths = connection.paths.listen(
      (path) {
        this.path = path;
        if (_rank(path.kind) > _rank(best)) best = path.kind;
        changed();
      },
      onDone: countOnce,
      onError: (Object _) => countOnce(),
    );
    _settle = Timer(settle, countOnce);
    _countOnce = countOnce;
  }

  void Function()? _countOnce;

  static int _rank(LinkPathKind kind) => switch (kind) {
    LinkPathKind.none => 0,
    LinkPathKind.relay => 1,
    LinkPathKind.direct => 2,
    LinkPathKind.lan => 3,
  };

  void dispose() {
    _countOnce?.call();
    _settle?.cancel();
    unawaited(_paths?.cancel());
  }
}
