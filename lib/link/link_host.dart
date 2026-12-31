import 'dart:async';
import 'dart:convert';

import 'package:bao_link/bao_link.dart';
import 'package:bao_screen/bao_screen.dart';
import 'package:flutter/foundation.dart';

import '../bots/bots.dart';
import '../customize/customization_store.dart';
import '../platform/event_log.dart';
import '../workspace/workspace.dart';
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
    this.acks = false,
    this.needsApproval = false,
  });

  final _Connection _connection;
  final String name;
  final String system;

  /// Whether the phone requested [LinkEvents.session] ack flow control.
  final bool acks;

  /// What both screens show (see [safetyCode]).
  final List<String> code;

  /// Found nearby: the user here has to allow it ([LinkHost.approvePending]).
  final bool needsApproval;

  /// The user here allowed it.
  bool approved = false;

  /// The phone said the codes matched: waits for [approved].
  Completer<Object?>? _confirmed;

  /// Auto-eviction timer for anonymous queued nearby pairing requests.
  Timer? _timeout;

  void cancelTimeout() {
    _timeout?.cancel();
    _timeout = null;
  }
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

/// Web-safe summary of one peer's persisted Mesh policy shown in Settings.
class MeshPeerPolicyEntry {
  const MeshPeerPolicyEntry({
    required this.peerId,
    required this.revoked,
    required this.capabilities,
  });

  final String peerId;
  final bool revoked;
  final List<String> capabilities;
}

/// Web-safe bridge exposing `DesktopV3Runtime` Mesh pairing, permission
/// management, and graceful shutdown to `LinkHost` and Settings without
/// importing `dart:io`.
abstract interface class MeshSettingsBridge implements Listenable {
  /// Currently generated 8-char formatted Crockford pairing code, if any.
  String? get activePairingCode;

  /// Connected v3 Mesh peer count.
  int get connectedMeshPeerCount;

  /// Snapshot of known peer policies for display and one-click revocation.
  List<MeshPeerPolicyEntry> get meshPolicyEntries;

  /// Generates a fresh 8-char Crockford Base32 pairing code.
  Future<String?> generatePairingCode();

  /// Clears the displayed pairing short code.
  void clearPairingCode();

  /// Immediately revokes [peerId] across workspace, remote broker, and mesh.
  Future<void> revokeMeshPeer(String peerId);

  /// Whether [peerId] currently has an active Protocol v3 Mesh connection.
  bool isPeerConnected(String peerId);

  /// Latest known transport path / RTT for a connected Protocol v3 [peerId],
  /// or `null` if not connected or not yet reported.
  LinkPath? peerPathOf(String peerId);

  /// Whether [peerId] is currently connected over Protocol v3 in the
  /// foreground (not marked `away`).
  bool isPeerInForeground(String peerId);

  /// Restores/grants standard paired-phone capabilities for [peerId] after a
  /// fresh pairing or re-pairing flow completes.
  void authorizePairedPhone(String peerId);

  /// Graceful shutdown hook invoked before application exit.
  Future<void> shutdown();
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
    this.offerLifetime = const Duration(minutes: 5),
    this.authTimeout = const Duration(seconds: 5),
    this.pendingRequestTimeout = const Duration(seconds: 60),
    this.customizations,
    this.bots,
    this.quota,
    this.filesOf = hostFilesOf,
    this.reachHost = reachProjectHost,
    this.autoRelays,
    this.pathSettle = const Duration(seconds: 15),
    this.relayFailover = const Duration(seconds: 5),
    this.relayRecheck = const Duration(minutes: 2),
    this.relayHeal = const Duration(seconds: 30),
    this.wakeCheckInterval = const Duration(seconds: 15),
    this.wakeJumpThreshold = const Duration(seconds: 45),
    DateTime Function()? clock,
  }) : platform = platform ?? LinkPlatform.current(),
       screenHost = screenHost ?? ScreenHostService(),
       _ownsScreenHost = screenHost == null,
       _clock = clock ?? DateTime.now {
    this.screenHost.addListener(_onScreenHostChanged);
    if (this.platform case final LinkBranchUpdates updates) {
      updates.onBranchUpdated = _onBranchUpdated;
    }
    if (this.platform case final LinkProxyUpdates updates) {
      updates.onProxyChanged = _onProxyChanged;
    }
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

  /// Optional override supplying ordered relays in [LinkRelayMode.auto]
  /// (for example from a signed `RelayDirectoryClient` with
  /// `last_good_home_relay` promoted first).
  List<String> Function()? autoRelays;

  /// Optional desktop v3 / Mesh runtime bridge exposed to Settings UI.
  MeshSettingsBridge? meshSettings;

  /// None on the web: the link is not there.
  final LinkPlatform? platform;

  /// How long a QR code is good for.
  final Duration offerLifetime;

  /// How long an unauthenticated inbound connection may stay open before
  /// completing [LinkMethods.hello].
  final Duration authTimeout;

  /// How long an anonymous nearby pairing request may remain in queue before
  /// expiring automatically.
  final Duration pendingRequestTimeout;

  /// Maximum concurrent anonymous nearby pairing requests held in queue.
  static const maxPendingRequests = 8;

  static const _pairTokenBytes = 16;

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

  /// How often the wall clock is checked for sleep/wake jumps.
  final Duration wakeCheckInterval;

  /// Minimum wall-clock jump between wake ticks treated as a system wake.
  final Duration wakeJumpThreshold;

  final DateTime Function() _clock;
  Timer? _wakeTimer;
  DateTime? _lastWakeTick;
  bool _rebindingForProxy = false;
  bool _proxyRebindPending = false;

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

  bool _privacyScreenEnabled = true;

  /// Automatically cover the desktop physical monitor(s) with a local privacy
  /// screen during remote screen sessions (enabled by default).
  bool get privacyScreenEnabled => _privacyScreenEnabled;

  PrivacyScreenConfig _privacyScreenConfig = PrivacyScreenConfig.defaults;

  /// Custom appearance configuration (built-in, custom/AI image, or HTML) for
  /// the remote privacy screen.
  PrivacyScreenConfig get privacyScreenConfig => _privacyScreenConfig;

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
  bool _recheckPending = false;
  int _recheckGen = 0;

  /// Self-healing timer for auto mode or single-relay pinned mode when the
  /// endpoint loses its relay connection while the relay itself is reachable.
  Timer? _healTimer;
  bool _healing = false;
  bool _healPending = false;
  int _healGen = 0;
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
    LinkRelayMode.auto => switch (autoRelays?.call()) {
      final list? when list.isNotEmpty => list,
      _ => linkRelays(),
    },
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

  /// The phones paired, the most recently paired first.
  List<PairedPhone> get phones =>
      _phones.values.toList()..sort((a, b) => b.pairedAt.compareTo(a.pairedAt));

  List<LegacyPhone> _legacy = const [];

  /// Phones paired before the link moved to iroh: to pair again.
  List<LegacyPhone> get legacyPhones => _legacy;

  final List<_Connection> _connections = [];

  /// Whether the phone [id] is connected now (via v2 or v3).
  bool isConnected(String id) =>
      _connections.any((connection) => connection.phone?.id == id) ||
      (meshSettings?.isPeerConnected(id) ?? false);

  /// The path to the phone [id], while it is connected (via v2 or v3).
  LinkPath? pathOf(String id) {
    final v2Path = _connections
        .where((connection) => connection.phone?.id == id)
        .lastOrNull
        ?.path;
    if (v2Path != null && v2Path.kind != LinkPathKind.none) return v2Path;
    return meshSettings?.peerPathOf(id) ?? v2Path;
  }

  PairingOffer? _offer;

  /// The code shown to pair a phone, while it is.
  PairingOffer? get offer => _offer;

  Timer? _expiry;
  PendingPairing? _tokenPending;
  final List<PendingPairing> _pendingQueue = [];

  PendingPairing? get pending => _tokenPending ?? _pendingQueue.firstOrNull;

  @visibleForTesting
  int get pendingCount =>
      (_tokenPending == null ? 0 : 1) + _pendingQueue.length;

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
    _discoverable = json['discoverable'] != false;
    _allowScreenView = json['allowScreenView'] == true;
    _allowScreenControl =
        _allowScreenView && json['allowScreenControl'] == true;
    _autoVirtualDisplay = json['autoVirtualDisplay'] != false;
    _privacyScreenEnabled = json['privacyScreenEnabled'] != false;
    _privacyScreenConfig = switch (json['privacyScreen']) {
      final Map<Object?, Object?> map => PrivacyScreenConfig.fromJson(map),
      _ => PrivacyScreenConfig.defaults,
    };
    screenHost.configure(
      allowView: _allowScreenView,
      allowControl: _allowScreenControl,
      autoVirtualDisplay: _autoVirtualDisplay,
      privacyScreenEnabled: _privacyScreenEnabled,
      privacyScreenConfig: _privacyScreenConfig,
    );
    unawaited(screenHost.refreshPrivacyScreenSupport());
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
    if (_pinnedRelays.isNotEmpty) {
      _pinnedRelays = filterActiveRelays(_pinnedRelays);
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
    if (save) await _save();
    notifyListeners();
    if (_enabled) await _start();
    _syncPush();
  }

  Map<String, Object?> _toJson() => {
    'version': 2,
    'identity': _identity.toJson(),
    'enabled': _enabled,
    'discoverable': _discoverable,
    'allowScreenView': _allowScreenView,
    'allowScreenControl': allowScreenControl,
    'autoVirtualDisplay': _autoVirtualDisplay,
    'privacyScreenEnabled': _privacyScreenEnabled,
    'privacyScreen': _privacyScreenConfig.toJson(),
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
        appEvent('link', 'save mobile.json failed: $error');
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
              ) &&
              !(meshSettings?.isPeerInForeground(phone.id) ?? false))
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
      await _stop();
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
      unawaited(screenHost.ensurePermissions(screen: true));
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
      unawaited(screenHost.ensurePermissions(input: true));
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

  void setPrivacyScreenEnabled(bool enabled) {
    if (enabled == _privacyScreenEnabled) return;
    _privacyScreenEnabled = enabled;
    screenHost.configure(privacyScreenEnabled: _privacyScreenEnabled);
    if (_loaded) unawaited(_save());
    notifyListeners();
  }

  void setPrivacyScreenConfig(PrivacyScreenConfig config) {
    if (config == _privacyScreenConfig) return;
    _privacyScreenConfig = config;
    screenHost.configure(privacyScreenConfig: _privacyScreenConfig);
    if (_loaded) unawaited(_save());
    notifyListeners();
  }

  void _onScreenHostChanged() {
    if (!_disposed) notifyListeners();
  }

  void _onBranchUpdated() {
    if (_disposed) return;
    for (final connection in _connections) {
      connection.bridge?.refreshState();
    }
  }

  void _onProxyChanged() {
    if (_disposed || !_enabled) return;
    if (_rebindingForProxy) {
      _proxyRebindPending = true;
      return;
    }
    if (_status != LinkHostStatus.listening &&
        _status != LinkHostStatus.failed) {
      return;
    }
    _rebindingForProxy = true;
    unawaited(() async {
      try {
        do {
          _proxyRebindPending = false;
          appEvent('link', 'proxy route changed; rebinding endpoint');
          await _stop();
          if (_enabled && !_disposed) await _start();
        } while (_proxyRebindPending &&
            _enabled &&
            !_disposed &&
            (_status == LinkHostStatus.listening ||
                _status == LinkHostStatus.failed));
      } finally {
        _proxyRebindPending = false;
        _rebindingForProxy = false;
      }
    }());
  }

  void _startWakeMonitor() {
    _cancelWakeMonitor();
    if (wakeCheckInterval <= Duration.zero) return;
    _lastWakeTick = _clock();
    _wakeTimer = Timer.periodic(wakeCheckInterval, (_) => _checkWakeJump());
  }

  void _cancelWakeMonitor() {
    _wakeTimer?.cancel();
    _wakeTimer = null;
    _lastWakeTick = null;
  }

  void _checkWakeJump() {
    final now = _clock();
    final last = _lastWakeTick;
    _lastWakeTick = now;
    if (_disposed || !_enabled || _status != LinkHostStatus.listening) return;
    if (last == null) return;
    final gap = now.difference(last);
    if (gap >= wakeJumpThreshold) {
      appEvent(
        'link',
        'clock jump detected (${gap.inSeconds}s); refreshing network',
      );
      notifyNetworkChanged();
    }
  }

  /// Notifies the active node that network routes or power state changed so
  /// relays and paths refresh immediately instead of waiting for backoff.
  void notifyNetworkChanged() {
    final node = _node;
    if (node == null || _disposed || !_enabled) return;
    _healStep = 0;
    node.networkChanged();
    if (node case final LinkForceNetworkChange force) {
      unawaited(
        force.forceNetworkChange().catchError((Object error) {
          appEvent('link', 'forceNetworkChange failed: $error');
        }),
      );
    }
    if (_status != LinkHostStatus.listening ||
        _relayMode == LinkRelayMode.direct ||
        _info?.online == true ||
        _info?.denied != null) {
      return;
    }
    if (activeRelay != null && relays.length >= 2) {
      _cancelRecheck();
      if (_rechecking) {
        _recheckPending = true;
        _recheckGen++;
        return;
      }
      unawaited(_fallBack());
      return;
    }
    _cancelHeal();
    if (_healing) {
      _healPending = true;
      _healGen++;
      return;
    }
    unawaited(_healRelay());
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
    if (_enabled && !listEquals(beforeExternal, afterExternal)) {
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
    if (_enabled && (always || !listEquals(bound, _bound))) {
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
        !_enabled ||
        _status != LinkHostStatus.listening ||
        _relayMode == LinkRelayMode.direct ||
        _info?.denied != null) {
      return;
    }
    if (_info?.online == true) {
      _healStep = 0;
      return;
    }
    final list = relays;
    if (list.isEmpty) return;
    final gen = _healGen;
    _healing = true;
    var shouldReschedule = false;
    try {
      var reachable = false;
      for (final url in list) {
        if (await platform.probeRelay(url)) {
          reachable = true;
          break;
        }
        if (gen != _healGen) break;
      }
      if (gen != _healGen) return;
      if (_disposed ||
          !_enabled ||
          _status != LinkHostStatus.listening ||
          _info?.online == true ||
          _info?.denied != null) {
        return;
      }
      _healStep = (_healStep + 1).clamp(0, 2);
      if (reachable) {
        appEvent('link', 'relay offline while reachable; rebinding endpoint');
        debugPrint('link: relay offline while reachable, rebinding endpoint');
        await _stop();
        if (_enabled && !_disposed) await _start();
        return;
      }
      shouldReschedule = true;
    } finally {
      _healing = false;
      if (_healPending) {
        _healPending = false;
        final rerun =
            !_disposed &&
            _enabled &&
            _status == LinkHostStatus.listening &&
            _relayMode != LinkRelayMode.direct &&
            _info?.online != true &&
            _info?.denied == null &&
            (activeRelay == null || relays.length < 2);
        if (rerun) unawaited(_healRelay());
      } else if (shouldReschedule) {
        _scheduleHeal();
      }
    }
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
    final gen = _recheckGen;
    _rechecking = true;
    var reran = false;
    try {
      for (var i = 0; i < list.length; i++) {
        if (i == _active || (!down && i > _active)) continue;
        if (_turnedAway.contains(list[i])) continue;
        if (!await platform.probeRelay(list[i])) {
          if (gen != _recheckGen) return;
          continue;
        }
        if (gen != _recheckGen) return;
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
      if (_recheckPending) {
        _recheckPending = false;
        reran =
            !_disposed &&
            _enabled &&
            _status == LinkHostStatus.listening &&
            activeRelay != null &&
            relays.length >= 2 &&
            _info?.online != true &&
            _info?.denied == null;
        if (reran) unawaited(_fallBack());
      }
    }
    if (reran) return;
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

  Future<void> _start() async {
    final platform = this.platform;
    if (platform == null || _node != null) return;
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
      if (!_enabled || _disposed) {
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
      _startWakeMonitor();
    } on Object catch (error) {
      _status = LinkHostStatus.failed;
      _error = '$error';
    }
    _scheduleRecheck();
    notifyListeners();
  }

  Future<void> _stop() async {
    final node = _node;
    _node = null;
    _cancelRecheck();
    _recheckPending = false;
    _recheckGen++;
    _cancelHeal();
    _healPending = false;
    _healGen++;
    _cancelWakeMonitor();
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
    _clearAllPending();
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

  /// Current desktop [DeviceInfo] matching what v2 `LinkHost` advertises.
  DeviceInfo get deviceInfo => _deviceInfo();

  /// Cached Git branch for [project] when hosted locally.
  String? branchOfProject(Project project) =>
      project.host == null ? platform?.branchOf(project.root) : null;

  /// Whether paired phone [peerId] has an active push token registered.
  bool hasPushTokenFor(String peerId) =>
      _phones[peerId.toLowerCase()]?.push != null;

  /// Display name (falling back to OS/system) for paired phone [peerId].
  String? phoneNameOf(String peerId) {
    final phone = _phones[peerId.toLowerCase()];
    if (phone == null) return null;
    return phone.name.isNotEmpty ? phone.name : phone.system;
  }

  /// Updates the APNs push registration for paired phone [peerId]
  /// ([LinkMethods.push]). Returns `true` if the phone is paired.
  bool updatePhonePush(String peerId, Map<String, Object?> params) {
    final phone = _phones[peerId.toLowerCase()];
    if (phone == null) return false;
    _setPush(phone, params);
    return true;
  }

  /// Records a fresh `lastSeen` timestamp for paired phone [peerId] (e.g.
  /// when a Protocol v3 session disconnects).
  void touchPhoneLastSeen(String peerId) {
    final normalized = peerId.toLowerCase();
    final phone = _phones[normalized];
    if (phone == null) return;
    _phones[normalized] = phone.copyWith(lastSeen: DateTime.now());
    unawaited(_save());
    notifyListeners();
  }

  /// Removes paired phone [peerId] in response to a remote [LinkMethods.unpair]
  /// RPC over Protocol v3 (closes any active v2 connections and stops remote
  /// screen without synchronously tearing down the caller's v3 reply stream).
  bool removePhoneFromRemoteUnpair(String peerId) {
    final normalized = peerId.toLowerCase();
    if (_phones.remove(normalized) == null) return false;
    unawaited(screenHost.stopForPeer(normalized));
    for (final connection in [..._connections]) {
      if (connection.phone?.id == normalized) {
        connection.revoked = true;
        connection.peer.onChannel = null;
        unawaited(connection.peer.close());
      }
    }
    unawaited(_save());
    _syncPush();
    notifyListeners();
    return true;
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
    // Drop any stale pending pairing requests from an earlier session.
    _clearAllPending();
    _justPaired = null;
    _offer = PairingOffer(
      name: _device?.name ?? '',
      key: _identity.publicKey,
      token: randomBytes(_pairTokenBytes),
      expires: DateTime.now().add(offerLifetime),
      relays: _tellRelays,
      addrs: _tellAddrs,
      direct: _relayMode == LinkRelayMode.direct,
    );
    // Expired: stop accepting new hellos without aborting an active confirm.
    _expiry?.cancel();
    _expiry = Timer(offerLifetime, () {
      if (_disposed) return;
      _offer = null;
      notifyListeners();
    });
    notifyListeners();
    return _offer;
  }

  /// No longer shows the code; any phones waiting to pair are turned away.
  void endPairing() {
    _offer = null;
    _expiry?.cancel();
    _clearAllPending();
    notifyListeners();
  }

  /// The codes did not match, as the user says here: the phone is turned
  /// away, and the code shown no longer taken when rejecting a token pairing
  /// or when none remain queued.
  void rejectPending([PendingPairing? target]) {
    final current = target ?? pending;
    if (current == null) return;
    current.cancelTimeout();
    final wasToken = identical(_tokenPending, current);
    if (wasToken) {
      _tokenPending = null;
    } else if (!_pendingQueue.remove(current)) {
      return;
    }
    if (wasToken || (_tokenPending == null && _pendingQueue.isEmpty)) {
      _offer = null;
      _expiry?.cancel();
    }
    _turnAway(current);
    notifyListeners();
  }

  /// The codes matched, as the user says here, for a phone that found this
  /// desktop nearby: kept once it says so too (at once if it did). Not
  /// blocked by an unrelated pending QR token attempt.
  void approvePending([PendingPairing? target]) {
    final current = target ?? _pendingQueue.firstOrNull;
    if (current == null || !current.needsApproval) return;
    current.cancelTimeout();
    current.approved = true;
    if (current._confirmed case final confirmed? when !confirmed.isCompleted) {
      confirmed.complete(_finishPairing(current));
    }
    notifyListeners();
  }

  PendingPairing? _pendingFor(_Connection connection) {
    if (_tokenPending case final tokenPending?
        when tokenPending._connection == connection) {
      return tokenPending;
    }
    for (final entry in _pendingQueue) {
      if (entry._connection == connection) return entry;
    }
    return null;
  }

  void _removePending(_Connection connection) {
    PendingPairing? removed;
    if (_tokenPending case final tokenPending?
        when tokenPending._connection == connection) {
      _tokenPending = null;
      removed = tokenPending;
    } else {
      final index = _pendingQueue.indexWhere(
        (entry) => entry._connection == connection,
      );
      if (index != -1) {
        removed = _pendingQueue.removeAt(index);
      }
    }
    removed?.cancelTimeout();
    if (removed?._confirmed case final confirmed? when !confirmed.isCompleted) {
      confirmed.completeError(const LinkClosedException('gone'));
    }
  }

  void _clearAllPending() {
    final all = <PendingPairing>[?_tokenPending, ..._pendingQueue];
    _tokenPending = null;
    _pendingQueue.clear();
    for (final entry in all) {
      entry.cancelTimeout();
      _turnAway(entry);
    }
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
        connection.revoked = true;
        connection.peer.onChannel = null;
        unawaited(_notifyUnpairedAndClose(connection.peer));
      }
    }
    if (meshSettings case final mesh?) {
      unawaited(mesh.revokeMeshPeer(phone.id));
    }
    unawaited(_save());
    _syncPush();
    notifyListeners();
  }

  Future<void> _notifyUnpairedAndClose(LinkPeer peer) async {
    try {
      await peer
          .emit(LinkEvents.unpaired)
          .timeout(const Duration(milliseconds: 200));
    } on Object {
      // Best-effort flush before closing the peer.
    }
    await peer.close();
  }

  // --- Phones -----------------------------------------------------------------

  /// Accepts a legacy `baocode/link/2` connection forwarded by a dual-ALPN
  /// `MeshNode` sharing this host's underlying `IrohLinkNode`.
  void acceptLegacyConnection(LinkConnection connection) {
    if (_disposed || !_enabled) {
      connection.close();
      return;
    }
    unawaited(_accept(connection));
  }

  /// Active underlying network node, if currently bound.
  LinkNode? get activeNode => _node;

  Future<void> _accept(LinkConnection link) async {
    final key = keyOfDeviceId(link.remote);
    if (key == null) {
      link.close();
      return;
    }
    final LinkPeer peer;
    try {
      peer = await LinkPeer.accept(link);
    } on Object {
      return;
    }
    final connection = _Connection(peer, key, link);
    connection.authTimer = Timer(authTimeout, () {
      if (_disposed ||
          connection.bridge != null ||
          _pendingFor(connection) != null) {
        return;
      }
      unawaited(peer.close());
    });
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
        _removePending(connection);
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
    if (connection.revoked) {
      throw const LinkRemoteException(LinkErrors.unpaired, 'Not paired');
    }
    if (connection.bridge case final bridge?) {
      if (method == LinkMethods.ping) {
        return linkPingReply();
      }
      if (method == LinkMethods.push) {
        if (connection.phone case final phone?) _setPush(phone, params);
        return null;
      }
      if (method == LinkMethods.away) {
        final away = params['away'] == true;
        connection.away = away;
        bridge.setAway(away);
        return null;
      }
      if (method == LinkMethods.unpair) {
        if (connection.phone case final phone?) {
          unawaited(screenHost.stopForPeer(phone.id));
          _phones.remove(phone.id);
          if (meshSettings case final mesh?) {
            unawaited(mesh.revokeMeshPeer(phone.id));
          }
          unawaited(_save());
          _syncPush();
          notifyListeners();
        }
        connection.revoked = true;
        connection.peer.onChannel = null;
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
        final acks = params['ack'] == true;
        if (_phones[connection.id] case final phone?) {
          connection.cancelAuthTimer();
          _phones[phone.id] = phone.copyWith(
            name: name.isEmpty ? null : name,
            system: system.isEmpty ? null : system,
            lastSeen: DateTime.now(),
          );
          unawaited(_save());
          _connect(connection, _phones[phone.id]!, acks: acks);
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
          if (_pendingQueue.length >= maxPendingRequests ||
              _pendingQueue.any((p) => p._connection.id == connection.id)) {
            throw const LinkRemoteException(
              LinkErrors.busy,
              'Another phone is pairing',
            );
          }
          connection.cancelAuthTimer();
          final entry = PendingPairing._(
            connection,
            name,
            system,
            safetyCode(_identity.publicKey, key),
            acks: acks,
            needsApproval: true,
          );
          entry._timeout = Timer(pendingRequestTimeout, () {
            if (_disposed) return;
            if (_pendingQueue.remove(entry)) {
              _turnAway(entry);
              notifyListeners();
            }
          });
          _pendingQueue.add(entry);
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
        if (token.length != _pairTokenBytes ||
            offer == null ||
            offer.expiredAt(DateTime.now()) ||
            _tokenPending != null ||
            !_same(token, offer.token)) {
          throw const LinkRemoteException(
            LinkErrors.badToken,
            'The code is not shown, or has expired',
          );
        }
        connection.cancelAuthTimer();
        _tokenPending = PendingPairing._(
          connection,
          name,
          system,
          safetyCode(_identity.publicKey, key),
          acks: acks,
        );
        notifyListeners();
        return {'device': _deviceInfo().toJson(), 'pairing': true};
      case LinkMethods.confirm:
        final current = _pendingFor(connection);
        if (current == null) {
          throw const LinkRemoteException(LinkErrors.unpaired, 'Not pairing');
        }
        if (current.needsApproval && !current.approved) {
          // Answered once the user here says.
          final confirmed = current._confirmed ??= Completer();
          notifyListeners();
          return confirmed.future;
        }
        return _finishPairing(current);
    }
    throw const LinkRemoteException(LinkErrors.unpaired, 'Not paired');
  }

  /// Keeps [pending]'s phone, and connects it.
  Map<String, Object?> _finishPairing(PendingPairing pending) {
    final connection = pending._connection;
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
    pending.cancelTimeout();
    if (identical(_tokenPending, pending)) {
      _tokenPending = null;
    } else {
      _pendingQueue.remove(pending);
    }
    _clearAllPending();
    // Consume the pairing offer permanently once pairing succeeds.
    _offer = null;
    _expiry?.cancel();
    _justPaired = phone;
    meshSettings?.authorizePairedPhone(phone.id);
    unawaited(_save());
    _connect(connection, phone, acks: pending.acks);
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
    if (connection.link case final LinkConnectionHoldOpen holdOpen) {
      holdOpen.setHoldOpen(true);
    }
    connection.peer.onChannel = (method, params, channel) {
      if (connection.revoked) {
        throw const LinkRemoteException(LinkErrors.unpaired, 'Not paired');
      }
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
        hasPushToken: () => (_phones[phone.id] ?? phone).push != null,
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
          offer != null &&
          !offer.expiredAt(DateTime.now()) &&
          _tokenPending == null,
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
    if (platform case final LinkBranchUpdates updates) {
      updates.onBranchUpdated = null;
    }
    if (platform case final LinkProxyUpdates updates) {
      updates.onProxyChanged = null;
    }
    _cancelWakeMonitor();
    _expiry?.cancel();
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
  _Connection(this.peer, this.key, this.link) : id = deviceIdOf(key);

  final LinkPeer peer;
  final LinkConnection link;

  /// The phone's key, and its id from it.
  final Uint8List key;
  final String id;

  /// Once paired, or known.
  PairedPhone? phone;
  WorkspaceBridge? bridge;

  /// Its app in the background ([LinkMethods.away]): pushed to.
  bool away = false;

  /// Set as soon as this phone is unpaired so requests arriving during drain
  /// are rejected immediately.
  bool revoked = false;

  /// Closes the connection if [LinkMethods.hello] is not completed in time.
  Timer? authTimer;

  void cancelAuthTimer() {
    authTimer?.cancel();
    authTimer = null;
  }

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
    cancelAuthTimer();
    _countOnce?.call();
    _settle?.cancel();
    unawaited(_paths?.cancel());
  }
}
