import 'dart:async';

import 'package:bao_link/bao_link.dart';
import 'package:flutter/foundation.dart';

import '../chat/chat_feed.dart';
import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../chat/composer/composer_draft.dart';
import '../kernel/kernel_types.dart';
import 'chat_codec.dart';

/// A host authorized to be opened from this device.
class LinkedDesktop {
  const LinkedDesktop(this.id, this.device);

  final String id;
  final DeviceInfo device;

  String get name => device.name.isEmpty ? id.substring(0, 8) : device.name;

  Map<String, Object?> toJson() => {'id': id, 'device': device.toJson()};
}

class DesktopPairing {
  DesktopPairing._(this.host, this.code, this._peer, this.expires);

  final LinkedDesktop host;
  final List<String> code;
  final LinkPeer _peer;
  final DateTime expires;
}

/// The active outgoing link. The host owns the workspace and the underlying
/// iroh endpoint; this client owns only the remote view and its subscriptions.
class DesktopLink extends ChangeNotifier {
  DesktopLink({
    required this._connect,
    required this._identity,
    required this._device,
    required this._save,
  });

  final Future<LinkConnection> Function(LinkAddress) _connect;
  final LinkIdentity Function() _identity;
  final DeviceInfo Function() _device;
  final Future<void> Function() _save;
  final Map<String, LinkedDesktop> _hosts = {};

  List<LinkedDesktop> get hosts => List.unmodifiable(_hosts.values);
  LinkedDesktop? get host => _hosts[_activeId];

  String? _activeId;
  LinkState? state;
  DesktopSession? session;
  LinkPathKind path = LinkPathKind.none;
  Object? connectionError;
  Object? sessionError;
  bool connecting = false;
  bool readingEarlier = false;
  bool get connected => _peer?.isClosed == false;
  bool get canCreateSession =>
      connected && _creatingOn == null && state?.projects.isNotEmpty == true;

  LinkPeer? _peer;
  LinkPeer? _creatingOn;
  StreamSubscription<LinkEvent>? _events;
  StreamSubscription<LinkPath>? _paths;
  Timer? _retry;
  int _attempt = 0;
  int _generation = 0;
  int _stateRevision = 0;
  bool _disposed = false;

  void restore(Object? json) {
    for (final entry in json is List ? json : const []) {
      if (entry
          case {
            'id': final String id,
            'device': final Map<String, Object?> device,
          }
          when keyOfDeviceId(id) != null) {
        _hosts[id] = LinkedDesktop(id, DeviceInfo.fromJson(device));
      }
    }
    notifyListeners();
  }

  List<Map<String, Object?>> toJson() => [
    for (final host in _hosts.values) host.toJson(),
  ];

  Map<String, Object?> _hello() => {
    'name': _device().name,
    'system': _device().system,
    'client': desktopLinkClient,
    'ack': true,
  };

  LinkAddress _address(LinkedDesktop host) => LinkAddress(
    host.id,
    relays: host.device.direct
        ? const []
        : filterActiveRelays([...host.device.relays, ...defaultLinkRelays]),
    addrs: host.device.addrs,
  );

  Future<LinkPeer> _dial(LinkedDesktop host) async {
    final connection = await _connect(_address(host));
    try {
      if (connection.remote != host.id) {
        throw const LinkClosedException('Unexpected device');
      }
      return await LinkPeer.connect(connection, mirror: LinkSessionMirror());
    } on Object {
      connection.close();
      rethrow;
    }
  }

  Future<DesktopPairing> beginPairing(String link) async {
    final PairingOffer offer;
    try {
      offer = PairingOffer.parse(link);
    } on Object {
      // A parsing exception can contain the entire secret invitation.
      throw const LinkRemoteException('invalidLink', 'Invalid invitation');
    }
    if (offer.expiredAt(DateTime.now())) {
      throw const LinkRemoteException('expiredLink', 'Invitation expired');
    }
    final identity = _identity();
    if (offer.id == identity.id) {
      throw const LinkRemoteException('sameDevice', 'This computer');
    }
    final host = LinkedDesktop(
      offer.id,
      DeviceInfo(
        name: offer.name,
        kind: '',
        system: '',
        direct: offer.direct,
        relays: offer.relays,
        addrs: offer.addrs,
      ),
    );
    final peer = await _dial(host);
    try {
      final response = await peer.call(LinkMethods.hello, {
        ..._hello(),
        'token': encodeKey(offer.token),
      });
      if (_disposed) throw const LinkClosedException('Link unavailable');
      if (response case {
        'desktop': true,
        'pairing': true,
        'approval': true,
        'device': final Map<String, Object?> device,
      }) {
        return DesktopPairing._(
          LinkedDesktop(offer.id, DeviceInfo.fromJson(device)),
          safetyCode(offer.key, identity.publicKey),
          peer,
          offer.expires,
        );
      }
      throw const LinkRemoteException(
        'desktopInvite',
        'Use a desktop invitation',
      );
    } on Object {
      unawaited(peer.close());
      rethrow;
    }
  }

  void cancelPairing(DesktopPairing pairing) =>
      unawaited(pairing._peer.close());

  Future<void> confirmPairing(DesktopPairing pairing) async {
    final remaining = pairing.expires.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw const LinkRemoteException('expiredLink', 'Invitation expired');
    }
    final result = await pairing._peer.call(
      LinkMethods.confirm,
      const {},
      remaining,
    );
    if (_disposed) throw const LinkClosedException('Link unavailable');
    if (result case {
      'desktop': true,
      'device': final Map<String, Object?> device,
    }) {
      final linked = LinkedDesktop(
        pairing.host.id,
        DeviceInfo.fromJson(device),
      );
      _hosts[linked.id] = linked;
      _activate(linked.id);
      _attach(pairing._peer);
      unawaited(_save());
      return;
    }
    throw const LinkRemoteException(
      'desktopInvite',
      'Use a desktop invitation',
    );
  }

  void _activate(String? id) {
    _generation++;
    _retry?.cancel();
    _attempt = 0;
    _detach();
    _activeId = id;
    state = null;
    _clearSession();
    connectionError = null;
    connecting = false;
  }

  void selectHost(String? id) {
    if (_activeId == id || (id != null && !_hosts.containsKey(id))) return;
    _activate(id);
    if (id == null) {
      notifyListeners();
    } else {
      unawaited(_reconnect());
    }
  }

  Future<void> forget(String id) async {
    final peer = _activeId == id ? _peer : null;
    if (peer != null) {
      try {
        await peer.call(
          LinkMethods.unpair,
          const {},
          const Duration(seconds: 3),
        );
      } on Object {
        // Forget locally even if the host went away.
      }
    }
    _removeHost(id);
  }

  void _removeHost(String id) {
    if (_hosts.remove(id) == null) return;
    if (_activeId == id) _activate(null);
    unawaited(_save());
    notifyListeners();
  }

  void reconnect() {
    if (connecting || connected) return;
    _retry?.cancel();
    unawaited(_reconnect());
  }

  Future<void> _reconnect() async {
    final host = this.host;
    if (host == null || _disposed) return;
    final generation = _generation;
    connecting = true;
    connectionError = null;
    notifyListeners();
    LinkPeer? peer;
    try {
      peer = await _dial(host);
      if (generation != _generation) return;
      final reply = await peer.call(LinkMethods.hello, _hello());
      if (generation != _generation) return;
      if (reply case {
        'desktop': true,
        'device': final Map<String, Object?> device,
      }) {
        _hosts[host.id] = LinkedDesktop(host.id, DeviceInfo.fromJson(device));
        _attach(peer);
        unawaited(_save());
        peer = null;
      } else {
        throw const LinkRemoteException(
          'desktopInvite',
          'Use a desktop invitation',
        );
      }
    } on Object catch (error) {
      if (generation != _generation) return;
      connecting = false;
      connectionError = error;
      if (error is! LinkRemoteException || error.code != LinkErrors.unpaired) {
        _retryLater();
      }
      notifyListeners();
    } finally {
      if (peer != null) unawaited(peer.close());
    }
  }

  void _retryLater() {
    final delay = 2 << _attempt.clamp(0, 4);
    _attempt++;
    _retry = Timer(Duration(seconds: delay), reconnect);
  }

  void _attach(LinkPeer peer) {
    _peer = peer;
    _attempt = 0;
    connecting = false;
    connectionError = null;
    _events = peer.events.listen((event) => _event(peer, event));
    void updatePath(LinkPath point) {
      if (_peer != peer || _disposed || path == point.kind) return;
      path = point.kind;
      notifyListeners();
    }

    var receivedPath = false;
    _paths = peer.connection.paths.listen((point) {
      receivedPath = true;
      updatePath(point);
    }, onError: (Object _) {});
    // The native watcher first emits on a change or its next polling tick.
    unawaited(
      peer.connection.path().then<void>((point) {
        if (!receivedPath) updatePath(point);
      }, onError: (Object _) {}),
    );
    unawaited(
      peer.done.then((_) {
        if (_peer != peer || _disposed) return;
        _detach();
        _retryLater();
        notifyListeners();
      }),
    );
    unawaited(_refresh(peer));
    notifyListeners();
  }

  Future<void> _refresh(LinkPeer peer) async {
    final revision = _stateRevision;
    try {
      final json = await peer.call(LinkMethods.state);
      if (_peer != peer) return;
      if (revision == _stateRevision && json is Map<String, Object?>) {
        _applyState(json);
      }
      if (session case final current? when !current.ready && !current.opening) {
        unawaited(_open(peer, current));
      }
    } on Object catch (error) {
      if (_peer != peer) return;
      connectionError = error;
      unawaited(peer.close());
      notifyListeners();
    }
  }

  void _applyState(Map<String, Object?> data) {
    final snapshot = state = LinkState.fromJson(data);
    _stateRevision++;
    if (session case final current?) {
      if (snapshot.sessions.any((summary) => summary.id == current.id)) {
        current.draftProject = null;
      } else if (current.draftProject == null ||
          !snapshot.projects.any((p) => p.id == current.draftProject)) {
        _unfollow(current);
        _clearSession();
      }
    }
    notifyListeners();
  }

  void _event(LinkPeer peer, LinkEvent event) {
    if (_peer != peer || _disposed) return;
    if (event.name == LinkEvents.unpaired) {
      if (host case final linked?) _removeHost(linked.id);
      return;
    }
    final data = event.data;
    if (data is! Map<String, Object?>) return;
    if (event.name == LinkEvents.state) {
      _applyState(data);
      return;
    }
    final current = session;
    if (current == null || data['session'] != current.id) return;
    switch (event.name) {
      case LinkEvents.session:
        current.apply(LinkSessionUpdate.fromJson(data));
        notifyListeners();
      case LinkEvents.earlier:
        current.prepend(
          (data['items'] as List?) ?? const [],
          data['earlier'] == true,
        );
        notifyListeners();
      case LinkEvents.resync:
        current.ready = false;
        if (!current.opening) unawaited(_open(peer, current));
    }
  }

  /// Opens a draft in [project] if the host and selection are still active.
  Future<bool> createSession(ProjectInfo project) async {
    final peer = _peer;
    if (peer == null || !canCreateSession) return false;
    final previous = session;
    _creatingOn = peer;
    notifyListeners();
    try {
      final reply = await peer.call(LinkMethods.draft, {'project': project.id});
      if (_peer != peer || session != previous) return false;
      if (reply case {'session': final String id} when id.isNotEmpty) {
        _selectSession(id, draftProject: project.id);
        return true;
      }
      throw const LinkClosedException('No conversation returned');
    } finally {
      if (_creatingOn == peer) {
        _creatingOn = null;
        notifyListeners();
      }
    }
  }

  void openSession(String id) => _selectSession(id);

  void _selectSession(String id, {String? draftProject}) {
    if (session?.id == id) return;
    if (session case final old?) _unfollow(old);
    _clearSession();
    final current = session = DesktopSession(id, draftProject: draftProject);
    if (_peer case final peer?) unawaited(_open(peer, current));
    notifyListeners();
  }

  void _unfollow(DesktopSession current) {
    final peer = _peer;
    if (peer == null) return;
    unawaited(
      peer
          .call(LinkMethods.close, {'session': current.id})
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  void _clearSession() {
    session?.dispose();
    session = null;
    sessionError = null;
    readingEarlier = false;
  }

  void retrySession() {
    if ((_peer, session) case (final peer?, final current?)) {
      if (!current.opening) unawaited(_open(peer, current));
    }
  }

  Future<void> _open(LinkPeer peer, DesktopSession current) async {
    current.opening = true;
    sessionError = null;
    notifyListeners();
    try {
      await peer.call(LinkMethods.open, {
        'session': current.id,
        'window': current.wireCount < 100 ? 100 : current.wireCount,
      });
    } on Object catch (error) {
      if (_peer == peer && session == current) sessionError = error;
    } finally {
      if (_peer == peer && session == current) {
        current.opening = false;
        notifyListeners();
        // The mirror delivers the open response before this continuation.
        // If it asked for a resync, retry once with its cleared baseline.
        if (!current.ready && sessionError == null) {
          if (current.resyncing) {
            sessionError = const LinkClosedException(
              'Conversation could not be synchronized',
            );
            notifyListeners();
          } else {
            current.resyncing = true;
            await _open(peer, current);
            current.resyncing = false;
          }
        }
      }
    }
  }

  Future<void> earlier() async {
    if (readingEarlier) return;
    final current = session;
    if (current == null) return;
    final peer = _sessionPeer(current);
    readingEarlier = true;
    notifyListeners();
    try {
      await peer.call(LinkMethods.earlier, {
        'session': current.id,
        'count': 50,
      });
    } finally {
      if (!_disposed && session == current) {
        readingEarlier = false;
        notifyListeners();
      }
    }
  }

  LinkPeer _sessionPeer(DesktopSession current) {
    final peer = _peer;
    if (peer == null || !connected || session != current || !current.ready) {
      throw const LinkClosedException('Session is disconnected');
    }
    return peer;
  }

  Future<void> send(DesktopSession current, String message, String id) async {
    await _sessionPeer(current).call(LinkMethods.send, {
      'session': current.id,
      'text': message,
      'id': id,
    });
  }

  Future<void> answer(
    DesktopSession current,
    String request,
    ApprovalDecision decision,
  ) async {
    await _sessionPeer(current).call(LinkMethods.answer, {
      'session': current.id,
      'request': request,
      'answer': {'t': 'approval', 'decision': decision.name},
    });
  }

  void _detach() {
    final peer = _peer;
    _peer = null;
    _creatingOn = null;
    unawaited(_events?.cancel());
    unawaited(_paths?.cancel());
    _events = null;
    _paths = null;
    if (peer != null) unawaited(peer.close());
    path = LinkPathKind.none;
    if (session case final current?) {
      current.ready = false;
      current.opening = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _retry?.cancel();
    _detach();
    _clearSession();
    super.dispose();
  }
}

class DesktopSession extends ChangeNotifier implements ChatFeed {
  DesktopSession(this.id, {this.draftProject});

  final String id;

  /// The project of a new conversation until the host lists it.
  String? draftProject;
  final List<ChatItem?> _items = [];
  List<ChatItem> _visible = const [];
  bool ready = false;
  bool opening = false;
  bool resyncing = false;
  bool hasEarlier = false;
  Map<String, Object?>? interaction;

  int get wireCount => _items.length;

  void apply(LinkSessionUpdate update) {
    if (update.start < 0 || update.start > _items.length) return;
    _items.replaceRange(
      update.start,
      _items.length,
      update.items.map(ChatCodec.decode),
    );
    _visible = _items.whereType<ChatItem>().toList();
    interaction = update.interaction;
    hasEarlier = update.earlier == true;
    ready = true;
    isStreaming = update.live;
    notifyListeners();
  }

  void prepend(List<Object?> items, bool earlier) {
    _items.insertAll(0, items.map(ChatCodec.decode));
    _visible = _items.whereType<ChatItem>().toList();
    hasEarlier = earlier;
    notifyListeners();
  }

  @override
  int get itemCount => _visible.length;

  @override
  ChatItem itemAt(int index) => _visible[index];

  @override
  bool isStreaming = false;

  @override
  bool get isUnprompted => false;

  @override
  bool get canEditMessages => false;

  @override
  ({int index, ComposerDraft draft})? get editing => null;

  @override
  set editing(({int index, ComposerDraft draft})? value) {}

  @override
  void editMessage(int index, ComposerMessage message, {UserPlace? from}) {}

  @override
  VoidCallback? moveToBackgroundAt(int index) => null;

  @override
  VoidCallback? stopAt(int index) => null;
}
