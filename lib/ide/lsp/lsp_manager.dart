import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../host_paths.dart';
import 'json_rpc.dart';
import 'jdt_language_tools.dart';
import 'language_features.dart';
import 'lsp_client.dart';
import 'lsp_process.dart';
import 'lsp_protocol.dart';
import 'lsp_server_definition.dart';
import 'lsp_workspace_resolver.dart';
import 'vue_language_tools.dart';

class _Document {
  _Document(
    this.path,
    this.uri,
    this.language,
    this.text,
    this.version, {
    this.virtualSource,
  });

  final _VirtualSource? virtualSource;

  final String path;
  final String uri;
  final LspLanguage? language;
  String text;
  int version;

  /// The language's servers in order: those that serve it, and the ids
  /// with no definition (null).
  final List<(String, _Server?)> entries = [];

  /// Remote root markers are still being read before servers can attach.
  final List<Future<void>> attaching = [];

  Iterable<_Server> get servers => entries.map((e) => e.$2).nonNulls;

  String get languageId =>
      virtualSource?.document.languageId ??
      language?.languageId ??
      language?.id ??
      'plaintext';
}

class _VirtualSource {
  _VirtualSource(this.document, this.server);

  final LspVirtualDocument document;
  final _Server server;
  int version = 0;
  Future<LspVirtualDocumentContent>? reading;
}

/// One server definition running for one workspace folder.
class _Server {
  _Server(this.definition, this.root);

  final LspServerDefinition definition;
  final String root;

  String get id => definition.id;

  LanguageServerState state = LanguageServerState.idle;
  LspClient? client;
  Future<LspClient?>? starting;
  DateTime? runningAt;

  /// Bumped to abandon a start or restart under way.
  int generation = 0;
  String? message;
  String? statusProgress;
  String? runtimeError;
  LanguageServerSeverity? runtimeSeverity;
  final projectErrors = <String, String>{};

  /// The messages told the user since it started, each told once.
  final notified = <String>{};
  List<String> lastLog = const [];
  String? package;
  bool installable = false;
  String? missingRuntime;
  DateTime? retryAt;
  final Set<_Document> documents = {};
  final Map<String, _VirtualSource> sources = {};
  int sourceReads = 0;
  final List<DateTime> crashes = [];
  Timer? idleTimer;
  Timer? retryTimer;

  bool get isLive =>
      client != null ||
      starting != null ||
      state == LanguageServerState.running ||
      state == LanguageServerState.starting ||
      state == LanguageServerState.restarting;
}

/// Coordinates memory across multiple open [LspManager] workspaces (projects /
/// windows) by capping how many hidden workspaces keep hot language servers
/// running at once. Active visible workspaces are never evicted.
class LspLifecycleCoordinator {
  LspLifecycleCoordinator._();

  static final LspLifecycleCoordinator instance = LspLifecycleCoordinator._();

  final Set<LspManager> _managers = {};

  /// Maximum number of hidden (non-visible) workspaces permitted to keep warm
  /// language servers alive during their grace window. Keeping 1 allows instant
  /// A <-> B switching while bounding memory when hopping across many projects.
  int maxWarmHiddenWorkspaces = 1;

  void _register(LspManager manager) => _managers.add(manager);

  void _unregister(LspManager manager) => _managers.remove(manager);

  /// Enforces the hidden-workspace budget whenever a workspace becomes active
  /// or starts a server, immediately hibernating the oldest hidden workspaces
  /// past [maxWarmHiddenWorkspaces].
  void _enforceBudget({LspManager? exclude}) {
    final warmHidden = [
      for (final manager in _managers)
        if (!identical(manager, exclude) &&
            !manager.isShutDown &&
            !manager.isVisible &&
            manager.hasLiveServers)
          manager,
    ];
    if (warmHidden.length <= maxWarmHiddenWorkspaces) return;
    warmHidden.sort((a, b) => a._lastVisibleAt.compareTo(b._lastVisibleAt));
    final excess = warmHidden.length - maxWarmHiddenWorkspaces;
    for (var i = 0; i < excess; i++) {
      unawaited(warmHidden[i].hibernate());
    }
  }

  /// Broadcasts an OS foreground/background transition to all live managers.
  void setAppForeground(bool foreground) {
    for (final manager in [..._managers]) {
      manager.setAppForeground(foreground);
    }
  }

  @visibleForTesting
  void resetForTesting({int maxWarmHidden = 1}) {
    _managers.clear();
    maxWarmHiddenWorkspaces = maxWarmHidden;
  }
}

/// The language servers of one project: starts the servers a document's
/// language names when it opens (sharing one per server and workspace
/// folder), keeps them in sync with the editor, merges their answers, and
/// restarts them when they crash.
///
/// Workspace folders consolidate monorepo/workspace members (Cargo workspaces,
/// Go `go.work`, JS/TS monorepos, Dart pub workspaces, C# `.sln`, Python
/// `uv`/`poetry`, JVM multi-module builds, Elixir umbrellas, PHP, CMake) onto
/// a single server, and never spawn new servers inside third-party dependency
/// caches or toolchains.
///
/// Hand it to the workspace, which then drives it and shuts it down:
/// `IdeWorkspace(root, languages: LspManager(root, catalog, provider))`.
class LspManager extends ChangeNotifier
    implements
        LanguageFeatures,
        LanguageDocumentSync,
        LanguageVirtualDocuments,
        LanguageLifecycle {
  LspManager(
    String root,
    this.catalog,
    this.provider, {
    LspProcessStarter? startProcess,
    LspDirectoryWatcher? watchDirectory,
    FutureOr<bool> Function(String path)? pathExists,
    FutureOr<List<String>> Function(String directory)? listDirectory,
    LspFileReader? readFile,
    Iterable<String> workspaceRoots = const [],
    p.Context? paths,
    this._processId,
    this.idleTimeout = const Duration(minutes: 3),
    this.hiddenHibernateTimeout = const Duration(seconds: 90),
    this.backgroundHibernateTimeout = const Duration(minutes: 5),
    this.diagnosticsDebounce = const Duration(milliseconds: 32),
    DateTime Function()? clock,
    this.requestTimeout = const Duration(seconds: 30),
    this.initializeTimeout = const Duration(seconds: 60),
    this.shutdownTimeout = const Duration(seconds: 3),
    this.initialBackoff = const Duration(seconds: 1),
    this.maxBackoff = const Duration(seconds: 30),
    this.maxCrashes = 5,
    this.crashWindow = const Duration(minutes: 3),
    this.watchDebounce = const Duration(milliseconds: 200),
    this.registerInCoordinator = true,
  }) : root = (paths ?? p.context).normalize(
         (paths ?? p.context).absolute(root),
       ),
       _paths = paths ?? p.context,
       _startProcess = startProcess ?? startLspProcess,
       _watchDirectory = watchDirectory ?? watchLspDirectory,
       _pathExists = pathExists ?? lspPathExists,
       _listDirectory = listDirectory ?? lspListDirectory,
       // When callers supply a custom [pathExists] mock without [readFile],
       // avoid accidentally reading the real filesystem for mocked paths.
       _readFile = readFile ?? (pathExists == null ? lspReadFile : null),
       _clock = clock ?? DateTime.now {
    _lastVisibleAt = _clock();
    setWorkspaceRoots(workspaceRoots);
    if (registerInCoordinator) {
      LspLifecycleCoordinator.instance._register(this);
    }
  }

  /// The project folder.
  final String root;
  final LspCatalog catalog;
  final LspServerProvider provider;

  /// How long a server with no open document keeps running.
  final Duration idleTimeout;

  /// How long servers keep running after the workspace's IDE view is hidden
  /// (e.g. switched to Chat or another project) before hibernating.
  final Duration hiddenHibernateTimeout;

  /// How long servers keep running after the app moves to the OS background
  /// before hibernating.
  final Duration backgroundHibernateTimeout;

  /// Coalescing window for bursty `textDocument/publishDiagnostics` updates.
  final Duration diagnosticsDebounce;
  final Duration requestTimeout;
  final Duration initializeTimeout;
  final Duration shutdownTimeout;

  /// The first restart's delay after a crash; each further crash within
  /// [crashWindow] doubles it, up to [maxBackoff]. The [maxCrashes]th
  /// crash within [crashWindow] gives up ([LanguageServerState.failed]).
  final Duration initialBackoff;
  final Duration maxBackoff;
  final int maxCrashes;
  final Duration crashWindow;

  /// How long file changes on disk are gathered before servers hear of them.
  final Duration watchDebounce;

  /// Whether this manager participates in [LspLifecycleCoordinator]'s
  /// cross-workspace warm-server budget.
  final bool registerInCoordinator;

  final LspProcessStarter _startProcess;
  final LspDirectoryWatcher _watchDirectory;

  /// Whether a path is there, the names in a folder, and small manifest text:
  /// for the workspace folders' root markers. On another machine they answer
  /// later, and documents are matched to servers once they have.
  final FutureOr<bool> Function(String path) _pathExists;
  final FutureOr<List<String>> Function(String directory) _listDirectory;
  final LspFileReader? _readFile;

  /// How the servers' machine spells paths: POSIX on a remote host.
  final p.Context _paths;

  /// The process the servers are told to outlive no longer than: the
  /// app's here, the server's on a remote host.
  final int? Function()? _processId;

  bool get _windowsPaths => _paths.style == p.Style.windows;
  final DateTime Function() _clock;

  final List<String> _workspaceRoots = [];
  final _documents = <String, _Document>{};
  final _servers = <String, _Server>{};
  static int _nextSourceNamespace = 0;
  final _sourceNamespace = ++_nextSourceNamespace;
  final _virtualSources = <String, _VirtualSource>{};
  final _sourceChanges = StreamController<String>.broadcast();

  /// Paths navigated to via Go-to-Definition / References, mapped to the
  /// owning server that returned them so opening a dependency or path-dep
  /// target reuses that server instead of spawning a new one.
  final _navigatedServers = <String, _Server>{};
  static const _maxNavigatedPaths = 500;

  /// Short-lived caches for workspace root marker/manifest lookups (huge win
  /// over SSH where each `stat` is a network round-trip). Cleared on catalog
  /// reloads, root changes, or watched manifest changes.
  final _existsCache = <String, FutureOr<bool>>{};
  final _listCache = <String, FutureOr<List<String>>>{};
  final _readCache = <String, FutureOr<String?>>{};

  /// Active cancel tokens for high-frequency cancellable requests, keyed by
  /// `(normalizedPath, requestKind)` so superseded requests send
  /// `$/cancelRequest` immediately.
  final _inFlightTokens = <(String, LanguageRequest), JsonRpcCancelToken>{};

  /// Diagnostics by document path, then by server.
  final _diagnostics = <String, Map<_Server, List<LspDiagnostic>>>{};
  final _edits = StreamController<LspApplyEditRequest>.broadcast();
  final _serverMessages = StreamController<LspServerMessage>.broadcast();
  final _progressChanges = ValueNotifier(0);
  final _installs = <String, Future<void>>{};
  StreamSubscription<LspFileEvent>? _watch;
  final _fileEvents = <String, LspFileChangeType>{};
  Timer? _fileEventTimer;
  Timer? _hibernateTimer;
  Timer? _diagnosticsNotifyTimer;
  bool _diagnosticsNotifyPending = false;
  bool _visible = true;
  bool _appForeground = true;
  bool _transportSuspended = false;
  String? _activeDocument;
  late DateTime _lastVisibleAt;
  bool _shutDown = false;
  bool _disposed = false;

  /// Whether it was shut down: it runs no servers again.
  bool get isShutDown => _shutDown;

  /// Whether this workspace's IDE view is currently visible.
  bool get isVisible => _visible;

  /// Whether the host app is currently in the foreground.
  bool get isAppForeground => _appForeground;

  /// Whether this workspace is actively foregrounded and allowed to run
  /// file watchers and auto-start servers.
  bool get _isForegroundActive => _visible && _appForeground && !_shutDown;

  /// Whether any server in this manager is currently running or starting.
  bool get hasLiveServers => _servers.values.any((s) => s.isLive);

  /// The number of server instances currently tracked (live or stopped).
  @visibleForTesting
  int get serverCount => _servers.length;

  /// The number of server instances currently running or starting.
  @visibleForTesting
  int get liveServerCount => _servers.values.where((s) => s.isLive).length;

  /// Whether the recursive directory watcher is currently attached.
  @visibleForTesting
  bool get isWatching => _watch != null;

  void _invalidateWorkspaceCache() {
    _existsCache.clear();
    _listCache.clear();
    _readCache.clear();
  }

  FutureOr<bool> _cachedPathExists(String path) {
    final key = _normalize(path);
    if (_existsCache.containsKey(key)) return _existsCache[key]!;
    final result = _pathExists(path);
    _existsCache[key] = result;
    if (result is Future<bool>) {
      return result.then(
        (value) {
          if (identical(_existsCache[key], result)) _existsCache[key] = value;
          return value;
        },
        onError: (Object _) {
          if (identical(_existsCache[key], result)) _existsCache.remove(key);
          return false;
        },
      );
    }
    return result;
  }

  FutureOr<List<String>> _cachedListDirectory(String directory) {
    final key = _normalize(directory);
    if (_listCache.containsKey(key)) return _listCache[key]!;
    final result = _listDirectory(directory);
    _listCache[key] = result;
    if (result is Future<List<String>>) {
      return result.then(
        (value) {
          if (identical(_listCache[key], result)) _listCache[key] = value;
          return value;
        },
        onError: (Object _) {
          if (identical(_listCache[key], result)) _listCache.remove(key);
          return const <String>[];
        },
      );
    }
    return result;
  }

  FutureOr<String?> _cachedReadFile(String path) {
    final reader = _readFile;
    if (reader == null) return null;
    final key = _normalize(path);
    if (_readCache.containsKey(key)) return _readCache[key]!;
    final result = reader(path);
    _readCache[key] = result;
    if (result is Future<String?>) {
      return result.then(
        (value) {
          if (identical(_readCache[key], result)) _readCache[key] = value;
          return value;
        },
        onError: (Object _) {
          if (identical(_readCache[key], result)) _readCache.remove(key);
          return null;
        },
      );
    }
    return result;
  }

  @override
  void setWorkspaceRoots(Iterable<String> roots) {
    final normalized = [
      for (final folder in roots)
        _normalize(_paths.normalize(_paths.absolute(folder))),
    ];
    if (listEquals(normalized, _workspaceRoots)) return;
    _workspaceRoots
      ..clear()
      ..addAll(normalized);
    _invalidateWorkspaceCache();
  }

  /// Pauses file watching while a remote SSH transport is disconnected, and
  /// wakes foreground servers that hibernated remotely once reconnected.
  @protected
  void setTransportSuspended(bool suspended) {
    if (_transportSuspended == suspended) return;
    _transportSuspended = suspended;
    _updateWatching();
    if (!suspended && _isForegroundActive) {
      _wakeForegroundServers();
    }
  }

  @override
  void setVisible(bool visible) {
    if (_shutDown || _visible == visible) return;
    _visible = visible;
    if (visible) {
      _lastVisibleAt = _clock();
    }
    _onActivityStateChanged();
  }

  @override
  void setAppForeground(bool foreground) {
    if (_shutDown || _appForeground == foreground) return;
    _appForeground = foreground;
    if (foreground && _visible) {
      _lastVisibleAt = _clock();
    }
    _onActivityStateChanged();
  }

  @override
  void setActiveDocument(String? path) {
    final normalized = path == null ? null : _normalize(path);
    if (_activeDocument == normalized) return;
    _activeDocument = normalized;
    if (_isForegroundActive && normalized != null) {
      _wakeDocument(normalized);
    }
  }

  void _onActivityStateChanged() {
    if (_shutDown) return;
    if (_isForegroundActive) {
      _hibernateTimer?.cancel();
      _hibernateTimer = null;
      if (registerInCoordinator) {
        LspLifecycleCoordinator.instance._enforceBudget(exclude: this);
      }
      _updateWatching();
      _wakeForegroundServers();
    } else {
      _cancelAllInFlight();
      _updateWatching();
      _scheduleHibernate();
    }
  }

  void _scheduleHibernate() {
    _hibernateTimer?.cancel();
    _hibernateTimer = null;
    if (_isForegroundActive || _shutDown || !hasLiveServers) return;
    final delay = !_visible
        ? hiddenHibernateTimeout
        : backgroundHibernateTimeout;
    _hibernateTimer = Timer(delay, () {
      _hibernateTimer = null;
      if (!_isForegroundActive && !_shutDown) {
        unawaited(hibernate());
      }
    });
  }

  void _wakeDocument(String normalizedPath) {
    if (_transportSuspended) return;
    final doc = _documents[normalizedPath];
    if (doc == null) return;
    for (final server in doc.servers) {
      if (server.state == LanguageServerState.stopped ||
          server.state == LanguageServerState.idle) {
        unawaited(_ensure(server));
      }
    }
  }

  void _wakeForegroundServers() {
    if (_transportSuspended) return;
    final active = _activeDocument;
    if (active != null && _documents.containsKey(active)) {
      _wakeDocument(active);
      return;
    }
    for (final server in _servers.values) {
      if (server.documents.isNotEmpty &&
          (server.state == LanguageServerState.stopped ||
              server.state == LanguageServerState.idle)) {
        unawaited(_ensure(server));
      }
    }
  }

  @override
  Future<void> hibernate() async {
    if (_shutDown) return;
    _hibernateTimer?.cancel();
    _hibernateTimer = null;
    _cancelAllInFlight();
    final stopping = <Future<void>>[];
    var changed = false;
    for (final server in _servers.values) {
      server
        ..idleTimer?.cancel()
        ..retryTimer?.cancel()
        ..retryTimer = null
        ..retryAt = null;
      final client = server.client;
      final wasLive = server.isLive;
      if (!wasLive) continue;
      changed = true;
      server
        ..generation += 1
        ..starting = null
        ..client = null
        ..statusProgress = null
        ..runtimeError = null
        ..runtimeSeverity = null
        ..projectErrors.clear()
        ..notified.clear();
      if (server.state != LanguageServerState.installing &&
          server.state != LanguageServerState.missing) {
        server.state = LanguageServerState.stopped;
      }
      _clearDiagnostics(server);
      if (client != null) {
        server.lastLog = client.log;
        stopping.add(client.shutdown(timeout: shutdownTimeout));
      }
    }
    _updateWatching();
    if (changed) _notify();
    if (stopping.isNotEmpty) {
      await Future.wait(stopping);
    }
  }

  /// [path] as the documents are kept by: on Windows its drive in capitals
  /// (see [capitalDrive]).
  String _normalize(String path) {
    if (_virtualSources.containsKey(path)) return path;
    final normalized = _paths.normalize(_paths.absolute(path));
    return _windowsPaths ? capitalDrive(normalized) : normalized;
  }

  String _uriOf(String path) =>
      Uri.file(path, windows: _windowsPaths).toString();

  String? _pathOf(String uri) {
    try {
      final parsed = Uri.parse(uri);
      return parsed.scheme == 'file'
          ? _normalize(parsed.toFilePath(windows: _windowsPaths))
          : null;
    } on Object {
      return null;
    }
  }

  void _notify() {
    _diagnosticsNotifyTimer?.cancel();
    _diagnosticsNotifyTimer = null;
    _diagnosticsNotifyPending = false;
    if (!_disposed) notifyListeners();
  }

  /// Leading+trailing throttle for `textDocument/publishDiagnostics`: the first
  /// update notifies immediately (zero latency), while bursts of hundreds of
  /// diagnostics arriving within [diagnosticsDebounce] coalesce into a single
  /// trailing notification.
  void _scheduleDiagnosticsNotify() {
    if (_disposed) return;
    if (diagnosticsDebounce <= Duration.zero) {
      _notify();
      return;
    }
    if (_diagnosticsNotifyTimer == null) {
      notifyListeners();
      _diagnosticsNotifyTimer = Timer(diagnosticsDebounce, _flushDiagnosticsNotify);
    } else {
      _diagnosticsNotifyPending = true;
    }
  }

  void _flushDiagnosticsNotify() {
    _diagnosticsNotifyTimer = null;
    if (_disposed || !_diagnosticsNotifyPending) return;
    _diagnosticsNotifyPending = false;
    notifyListeners();
    _diagnosticsNotifyTimer = Timer(diagnosticsDebounce, _flushDiagnosticsNotify);
  }

  void _recordNavigatedPath(String path, _Server server) {
    _navigatedServers.remove(path);
    _navigatedServers[path] = server;
    if (_navigatedServers.length > _maxNavigatedPaths) {
      _navigatedServers.remove(_navigatedServers.keys.first);
    }
  }

  /// Picks an existing workspace server for [id] to reuse when an external or
  /// third-party dependency file is opened, preferring running/starting ones.
  _Server? _existingServerFor(String id) {
    _Server? fallback;
    for (final server in _servers.values) {
      if (server.id != id) continue;
      if (server.state == LanguageServerState.running ||
          server.state == LanguageServerState.starting) {
        return server;
      }
      fallback ??= server;
    }
    return fallback;
  }

  /// Attaches [doc] directly to an already-existing [server] (e.g. when a
  /// third-party dependency or Go-to-Definition target is opened) without
  /// spawning a new server rooted at the dependency directory.
  void _attachExisting(_Document doc, String id, _Server server) {
    doc.entries.add((id, server));
    server.documents.add(doc);
    server.idleTimer?.cancel();
    final client = server.client;
    if (server.state == LanguageServerState.running && client != null) {
      client.didOpen(doc.uri, doc.languageId, doc.version, doc.text);
    } else if (_isForegroundActive &&
        (server.state == LanguageServerState.idle ||
            server.state == LanguageServerState.stopped)) {
      unawaited(_ensure(server));
    }
  }

  // Java library source documents. Their editor identities never enter the
  // host's file service; every request uses the original URI and server.

  @override
  LspVirtualDocument? virtualDocumentFor(String path) =>
      _virtualSources[path]?.document;

  @override
  int virtualDocumentVersion(String path) =>
      _virtualSources[path]?.version ?? -1;

  @override
  Stream<String> get virtualDocumentChanges => _sourceChanges.stream;

  LspLocation _sourceLocation(LspClient client, LspLocation location) {
    if (Uri.tryParse(location.uri)?.scheme != 'jdt' ||
        !isJdtLanguageServer(client.definition)) {
      return location;
    }
    final server = _servers.values
        .where((server) => identical(server.client, client))
        .firstOrNull;
    if (server == null) return location;
    final source = server.sources.putIfAbsent(location.uri, () {
      final segments = Uri.parse(location.uri).pathSegments;
      final file = segments.lastOrNull ?? 'Source.class';
      final name = file.endsWith('.class')
          ? '${file.substring(0, file.length - 6)}.java'
          : file.endsWith('.java')
          ? file
          : '$file.java';
      final path = Uri(
        scheme: 'baocode-lsp',
        host: 'sources-$_sourceNamespace',
        pathSegments: ['${_virtualSources.length}', name],
      ).toString();
      final source = _VirtualSource(
        LspVirtualDocument(path: path, uri: location.uri, name: name),
        server,
      );
      _virtualSources[path] = source;
      return source;
    });
    return LspLocation(
      location.uri,
      location.range,
      selectionRange: location.selectionRange,
      virtualDocument: source.document,
    );
  }

  static const _maxSourceReadAttempts = 4;

  @override
  Future<LspVirtualDocumentContent> readVirtualDocument(String path) =>
      _readVirtualDocument(path, attempt: 0);

  Future<LspVirtualDocumentContent> _readVirtualDocument(
    String path, {
    required int attempt,
  }) {
    final source = _virtualSources[path];
    if (_shutDown || source == null) {
      return Future.error(StateError('Library source is no longer available'));
    }
    final pending = source.reading;
    if (pending != null) return pending;
    late final Future<LspVirtualDocumentContent> reading;
    reading = () async {
      final server = source.server;
      server.sourceReads++;
      server.idleTimer?.cancel();
      try {
        final client = await _ensure(server);
        if (client == null) {
          throw StateError(server.message ?? '${server.id} is not running');
        }
        final version = source.version;
        final answer = await client.request('java/classFileContents', {
          'uri': source.document.uri,
        });
        if (_shutDown) throw const JsonRpcClosed('java/classFileContents');
        if (!identical(server.client, client) || source.version != version) {
          // Source attachments can finish downloading during the first read.
          // Share the read for the new epoch rather than publish stale text.
          if (identical(source.reading, reading)) source.reading = null;
          if (attempt + 1 >= _maxSourceReadAttempts) {
            throw LspSourceException(source.document.name);
          }
          return await _readVirtualDocument(path, attempt: attempt + 1);
        }
        if (answer is! String || answer.isEmpty) {
          throw LspSourceException(source.document.name);
        }
        return LspVirtualDocumentContent(answer, version);
      } on LspSourceException {
        rethrow;
      } on Object catch (error) {
        throw LspSourceException(source.document.name, cause: error);
      } finally {
        server.sourceReads--;
        _scheduleIdle(server);
        if (identical(source.reading, reading)) source.reading = null;
      }
    }();
    source.reading = reading;
    return reading;
  }

  @override
  void openVirtualDocument(String path, LspVirtualDocumentContent content) {
    final source = _virtualSources[path];
    if (_shutDown || source == null || content.version != source.version) {
      return;
    }
    final existing = _documents[path];
    if (existing != null) {
      existing
        ..text = content.text
        ..version = content.version;
      // A refreshed virtual source is not an edit. Reopen the URI with the
      // new snapshot, never send didChange/didSave.
      source.server.client?.didClose(existing.uri);
      source.server.client?.didOpen(
        existing.uri,
        existing.languageId,
        existing.version,
        existing.text,
      );
      return;
    }
    final doc = _Document(
      path,
      source.document.uri,
      null,
      content.text,
      content.version,
      virtualSource: source,
    )..entries.add((source.server.id, source.server));
    _documents[path] = doc;
    source.server
      ..documents.add(doc)
      ..idleTimer?.cancel();
    source.server.client?.didOpen(
      doc.uri,
      doc.languageId,
      doc.version,
      doc.text,
    );
    _notify();
  }

  @override
  void closeVirtualDocument(String path) => closeDocument(path);

  void _invalidateSources(_Server server) {
    for (final source in server.sources.values) {
      source
        ..version += 1
        ..reading = null;
      if (!_disposed) _sourceChanges.add(source.document.path);
    }
  }

  void _sourceEvent(_Server server, LspClient client, Object? params) {
    if (!identical(server.client, client) || params is! Map) return;
    if (params['eventType'] == 500) _invalidateSources(server);
  }

  // Documents.

  @override
  void openDocument(String path, String text, {int version = 0}) {
    if (_shutDown) return;
    path = _normalize(path);
    if (_virtualSources.containsKey(path)) return;
    if (_documents.containsKey(path)) {
      changeDocument(path, text, version: version);
      return;
    }
    final newline = text.indexOf(RegExp('[\r\n]'));
    final language = catalog.languageFor(
      path,
      firstLine: newline < 0 ? text : text.substring(0, newline),
    );
    final doc = _Document(path, _uriOf(path), language, text, version);
    _documents[path] = doc;
    for (final id in language?.servers ?? const <String>[]) {
      final definition = catalog.server(id);
      if (definition == null) {
        doc.entries.add((id, null));
        continue;
      }
      final inside =
          containingWorkspaceRoot(
            path,
            root: root,
            workspaceRoots: _workspaceRoots,
            paths: _paths,
          ) !=
          null;
      final thirdParty = isThirdPartyOrDependencyPath(
        path,
        root: root,
        workspaceRoots: _workspaceRoots,
        paths: _paths,
      );
      if (thirdParty || !inside) {
        final navigated = _navigatedServers[path];
        if (navigated != null &&
            navigated.id == id &&
            _servers.values.contains(navigated)) {
          _attachExisting(doc, id, navigated);
          continue;
        }
        if (thirdParty) {
          // Never spawn a language server inside third-party dependencies,
          // registries, toolchains, or build outputs; reuse the workspace
          // server if one already exists so hover/navigation keep working.
          final existing = _existingServerFor(id);
          if (existing != null) _attachExisting(doc, id, existing);
          continue;
        }
      }
      final folder = _workspaceFolder(path, definition, language!);
      if (folder is Future<String?>) {
        // Its markers looked for on another machine: matched once found.
        doc.attaching.add(
          folder.then<void>((folder) {
            if (_shutDown || !identical(_documents[path], doc)) return;
            _attach(doc, id, definition, folder);
            _notify();
          }, onError: (Object _) {}),
        );
      } else {
        _attach(doc, id, definition, folder);
      }
    }
    _notify();
  }

  /// Has [doc] served by [definition]'s server for [folder] (none for
  /// null), started if need be.
  void _attach(
    _Document doc,
    String id,
    LspServerDefinition definition,
    String? folder,
  ) {
    if (folder == null) return;
    final server = _servers.putIfAbsent(
      '$id\u0000$folder',
      () => _Server(definition, folder),
    );
    doc.entries.add((id, server));
    server.documents.add(doc);
    server.idleTimer?.cancel();
    final client = server.client;
    if (server.state == LanguageServerState.running && client != null) {
      client.didOpen(doc.uri, doc.languageId, doc.version, doc.text);
    } else if (_isForegroundActive && !_transportSuspended) {
      unawaited(_ensure(server));
    }
  }

  @override
  void changeDocument(
    String path,
    String text, {
    required int version,
    List<LspTextDocumentContentChange>? changes,
  }) {
    final doc = _documents[_normalize(path)];
    if (doc == null || _shutDown || doc.virtualSource != null) return;
    doc
      ..text = text
      ..version = version;
    for (final server in doc.servers) {
      final client = server.client;
      if (server.state != LanguageServerState.running || client == null) {
        continue;
      }
      client.didChange(doc.uri, version, text, changes: changes);
    }
  }

  @override
  void saveDocument(String path, String text) {
    final doc = _documents[_normalize(path)];
    if (doc == null || _shutDown || doc.virtualSource != null) return;
    for (final server in doc.servers) {
      server.client?.didSave(doc.uri, text);
    }
  }

  @override
  void closeDocument(String path) {
    final normalized = _normalize(path);
    _cancelInFlightForPath(normalized);
    final doc = _documents.remove(normalized);
    if (doc == null) return;
    for (final server in doc.servers) {
      server.documents.remove(doc);
      server.client?.didClose(doc.uri);
      _scheduleIdle(server);
    }
    _notify();
  }

  /// Matches the open documents to servers again, after [catalog] changed
  /// (it finished loading, or the user's settings were edited).
  void reloadCatalog() {
    if (_shutDown) return;
    _invalidateWorkspaceCache();
    for (final doc in [..._documents.values]) {
      if (doc.virtualSource != null) continue;
      closeDocument(doc.path);
      openDocument(doc.path, doc.text, version: doc.version);
    }
  }

  /// The workspace folder of [path] for [definition]; later where the
  /// markers are looked for on another machine.
  FutureOr<String?> _workspaceFolder(
    String path,
    LspServerDefinition definition,
    LspLanguage language,
  ) => resolveLspWorkspaceFolder(
    path: path,
    root: root,
    workspaceRoots: _workspaceRoots,
    definition: definition,
    language: language,
    paths: _paths,
    pathExists: _cachedPathExists,
    listDirectory: _cachedListDirectory,
    readFile: _readFile == null ? null : _cachedReadFile,
  );

  // Server lifecycle.

  Future<LspClient?> _ensure(_Server server) {
    if (_shutDown) return Future.value();
    switch (server.state) {
      case LanguageServerState.running:
        return Future.value(server.client);
      case LanguageServerState.starting:
        return server.starting ?? Future.value();
      case LanguageServerState.idle || LanguageServerState.stopped:
        return server.starting = _start(server);
      case LanguageServerState.restarting ||
          LanguageServerState.failed ||
          LanguageServerState.missing ||
          LanguageServerState.installing:
        return Future.value();
    }
  }

  Future<LspClient?> _start(_Server server) async {
    if (registerInCoordinator) {
      LspLifecycleCoordinator.instance._enforceBudget(exclude: this);
    }
    final generation = ++server.generation;
    bool stale() => generation != server.generation || _shutDown;
    server
      ..idleTimer?.cancel()
      ..state = LanguageServerState.starting
      ..retryAt = null
      ..statusProgress = null
      ..runtimeError = null
      ..runtimeSeverity = null
      ..projectErrors.clear()
      ..notified.clear()
      ..lastLog = const [];
    _notify();
    LspClient? client;
    try {
      final location = await provider.locate(server.definition);
      if (stale()) return null;
      final String executable;
      switch (location) {
        case LspServerMissing(:final package, :final missingRuntime):
          server
            ..package = package ?? server.definition.masonPackage
            ..missingRuntime = missingRuntime
            ..installable = (package ?? server.definition.masonPackage) != null
            ..state = LanguageServerState.missing;
          _notify();
          return null;
        case LspServerFound():
          executable = location.executable;
      }
      final definition = await _launchDefinition(server);
      if (stale()) return null;
      final process = await _startProcess(
        LspLaunch(
          serverId: server.id,
          executable: executable,
          arguments: server.definition.args,
          workingDirectory: server.root,
          environment: server.definition.environment,
        ),
      );
      if (stale()) {
        process.kill(force: true);
        return null;
      }
      late final LspClient started;
      started = client = LspClient(
        definition: definition,
        rootPath: server.root,
        processId: _processId?.call(),
        windowsPaths: _windowsPaths,
        process: process,
        requestTimeout: requestTimeout,
        onDiagnostics: (uri, diagnostics) =>
            _publish(server, started, uri, diagnostics),
        onChanged: () => _clientChanged(server, started),
        onProgress: () {
          if (identical(server.client, started) && !_disposed) {
            _progressChanges.value++;
          }
        },
        onMessage: (type, message) =>
            _clientMessage(server, started, type, message),
        onApplyEdit: _applyEdit,
        onExit: (code, {required crashed}) =>
            _exited(server, started, code, crashed: crashed),
        notifications: {
          'tsserver/request': (params) =>
              _tsserverRequests(server, started, params),
          'language/status': (params) =>
              _languageStatus(server, started, params),
          'language/eventNotification': (params) =>
              _sourceEvent(server, started, params),
        },
      );
      server.client = started;
      await started.initialize(timeout: initializeTimeout);
      if (stale() || !identical(server.client, started)) {
        if (started.isRunning) started.kill();
        return null;
      }
      server
        ..state = LanguageServerState.running
        ..runningAt = _clock()
        ..message = null;
      for (final doc in server.documents) {
        if (doc.virtualSource == null) {
          started.didOpen(doc.uri, doc.languageId, doc.version, doc.text);
        }
      }
      _invalidateSources(server);
      _updateWatching();
      _notify();
      if (server.documents.isEmpty) {
        _scheduleIdle(server);
      } else if (!_isForegroundActive) {
        _scheduleHibernate();
      }
      return started;
    } on JsonRpcClosed {
      // It exited while starting: its exit says whether it crashed.
      if (client != null && client.isRunning) client.kill();
      return null;
    } on Object catch (error) {
      if (client != null) {
        if (identical(server.client, client)) {
          server.lastLog = client.log;
          server.client = null;
        }
        if (client.isRunning) client.kill();
      }
      if (stale()) return null;
      server
        ..state = LanguageServerState.failed
        ..message = _describe(error, client);
      _notify();
      return null;
    } finally {
      if (generation == server.generation) server.starting = null;
    }
  }

  static String _describe(Object error, LspClient? client) {
    final reason = switch (error) {
      LspStartException() => error.toString(),
      TimeoutException() => 'The server did not answer initialize in time',
      JsonRpcError(:final message) => message,
      _ => '$error',
    };
    final tail = client?.stderrTail ?? '';
    return tail.isEmpty ? reason : '$reason\n$tail';
  }

  // Vue (see vue_language_tools.dart).

  /// How long a `tsserver/request` may take: the first loads the whole
  /// project, and vue-language-server keeps the answer.
  static const tsserverRequestTimeout = Duration(minutes: 5);

  /// What [server] starts with: a TypeScript server with Vue's tsserver
  /// plugin, when there is one to load.
  Future<LspServerDefinition> _launchDefinition(_Server server) async {
    final definition = server.definition;
    if (!isTypeScriptServer(definition)) return definition;
    final location = await _vuePluginLocation(server.root);
    return location == null
        ? definition
        : withTypeScriptPlugin(
            definition,
            name: vuePluginName,
            location: location,
            languages: const ['vue'],
          );
  }

  /// Where `@vue/typescript-plugin` loads from for a TypeScript server at
  /// [root]: beside the Vue language server `.vue` files use, so the two
  /// speak the same version; else the project's own `node_modules`.
  Future<String?> _vuePluginLocation(String root) async {
    try {
      final vue = catalog.languageFor(_paths.join(root, 'index.vue'));
      for (final id in vue?.servers ?? const <String>[]) {
        final definition = catalog.server(id);
        if (definition == null || !isVueLanguageServer(definition)) continue;
        if (await provider.locate(definition) case LspServerFound(
          :final executable,
        )) {
          final package = await vueLanguageServerPackage(
            executable,
            paths: _paths,
            exists: _pathExists,
          );
          if (package != null) return package;
        }
      }
      return await projectVuePlugin(root, paths: _paths, exists: _pathExists);
    } on Object {
      return null;
    }
  }

  /// Answers [from]'s `tsserver/request`s with `tsserver/response`s, from
  /// the TypeScript server of the same documents; null when there is none
  /// or it fails, as [from] waits for an answer to each.
  void _tsserverRequests(_Server from, LspClient client, Object? params) {
    for (final (id, command, args) in tsserverRequests(params)) {
      unawaited(
        _tsserver(from, command, args).then((body) {
          if (identical(from.client, client) && client.isRunning) {
            client.notify('tsserver/response', [
              [id, body],
            ]);
          }
        }),
      );
    }
  }

  Future<Object?> _tsserver(_Server from, String command, Object? args) async {
    final hosts = <_Server>{
      for (final doc in from.documents)
        for (final server in doc.servers)
          if (!identical(server, from) &&
              (isTypeScriptServer(server.definition) ||
                  (server.client?.commands.contains(tsserverRequestCommand) ??
                      false)))
            server,
    };
    for (final host in hosts) {
      final client = await _ensure(host);
      if (client == null || !identical(host.client, client)) continue;
      final answer = await _ask(client, 'workspace/executeCommand', {
        'command': tsserverRequestCommand,
        'arguments': [
          command,
          args,
          {'isAsync': true, 'lowPriority': true},
        ],
      }, timeout: tsserverRequestTimeout);
      return answer is Map ? answer['body'] : null;
    }
    return null;
  }

  /// Restarts the servers that started with what [installed] had not
  /// installed yet: a TypeScript server without Vue's plugin, a Vue server
  /// that had no TypeScript server to ask.
  void _restartPartners(Iterable<_Server> installed) {
    final partners = <_Server>{
      for (final target in installed)
        for (final doc in target.documents)
          for (final server in doc.servers)
            if (server.client != null &&
                (isVueLanguageServer(target.definition) &&
                        isTypeScriptServer(server.definition) ||
                    isTypeScriptServer(target.definition) &&
                        isVueLanguageServer(server.definition)))
              server,
    };
    for (final server in partners) {
      final client = server.client;
      server
        ..idleTimer?.cancel()
        ..retryTimer?.cancel()
        ..generation += 1
        ..starting = null
        ..client = null
        ..state = LanguageServerState.idle;
      _clearDiagnostics(server);
      if (client != null) {
        unawaited(client.shutdown(timeout: shutdownTimeout));
      }
      unawaited(_ensure(server));
    }
    if (partners.isNotEmpty) _updateWatching();
  }

  void _exited(
    _Server server,
    LspClient client,
    int code, {
    required bool crashed,
  }) {
    _clearDiagnostics(server);
    if (!identical(server.client, client)) {
      _notify();
      return;
    }
    server
      ..lastLog = client.log
      ..client = null
      ..statusProgress = null
      ..runtimeError = null
      ..runtimeSeverity = null
      ..projectErrors.clear()
      ..notified.clear();
    _updateWatching();
    if (_shutDown) return;
    if (!crashed) {
      final wasActiveState =
          server.state == LanguageServerState.running ||
          server.state == LanguageServerState.starting;
      if (wasActiveState) {
        server.state = LanguageServerState.stopped;
      }
      final hibernatedRemotely = switch (client.process) {
        final HibernatableLspProcess p => p.hibernatedRemotely,
        _ => false,
      };
      if (hibernatedRemotely &&
          wasActiveState &&
          _isForegroundActive &&
          !_transportSuspended &&
          server.documents.isNotEmpty &&
          (_activeDocument == null ||
              server.documents.any((d) => d.path == _activeDocument))) {
        unawaited(_ensure(server));
      }
      _notify();
      return;
    }
    server
      ..generation += 1
      ..starting = null;
    // Never burn crash-retry budget or respawn servers while hidden,
    // backgrounded, or disconnected over SSH: leave stopped so returning to
    // foreground/reconnect starts cleanly.
    if (!_isForegroundActive || _transportSuspended) {
      server.state = LanguageServerState.stopped;
      _notify();
      return;
    }
    final now = _clock();
    server.crashes
      ..add(now)
      ..removeWhere((time) => now.difference(time) > crashWindow);
    final tail = client.stderrTail;
    final exit = 'Exited with code $code';
    if (server.crashes.length >= maxCrashes) {
      server
        ..state = LanguageServerState.failed
        ..retryAt = null
        ..message =
            '${server.id} crashed ${server.crashes.length} times: '
            '${tail.isEmpty ? exit : '$exit\n$tail'}';
      _notify();
      return;
    }
    final factor = math.pow(2, server.crashes.length - 1).toInt();
    final delay = initialBackoff * factor > maxBackoff
        ? maxBackoff
        : initialBackoff * factor;
    final generation = server.generation;
    server
      ..state = LanguageServerState.restarting
      ..retryAt = now.add(delay)
      ..message = tail.isEmpty ? exit : '$exit\n$tail'
      ..retryTimer?.cancel()
      ..retryTimer = Timer(delay, () {
        server.retryTimer = null;
        if (generation != server.generation ||
            server.state != LanguageServerState.restarting) {
          return;
        }
        server.state = server.documents.isEmpty
            ? LanguageServerState.stopped
            : LanguageServerState.idle;
        if (server.documents.isEmpty) {
          _notify();
        } else {
          unawaited(_ensure(server));
        }
      });
    _notify();
  }

  void _scheduleIdle(_Server server) {
    server.idleTimer?.cancel();
    if (server.documents.isNotEmpty ||
        server.sourceReads > 0 ||
        server.client == null) {
      return;
    }
    server.idleTimer = Timer(idleTimeout, () {
      server.idleTimer = null;
      if (server.documents.isEmpty && server.sourceReads == 0) {
        unawaited(_stop(server));
      }
    });
  }

  Future<void> _stop(
    _Server server, {
    LanguageServerState state = LanguageServerState.stopped,
  }) async {
    server
      ..idleTimer?.cancel()
      ..retryTimer?.cancel()
      ..generation += 1
      ..starting = null
      ..state = state;
    final client = server.client;
    _notify();
    if (client != null) await client.shutdown(timeout: shutdownTimeout);
  }

  Iterable<_Server> _serversNamed(String serverId, String? path) {
    final doc = path == null ? null : _documents[_normalize(path)];
    return _servers.values.where(
      (s) => s.id == serverId && (doc == null || s.documents.contains(doc)),
    );
  }

  @override
  void retry(String serverId, {String? path}) {
    if (_shutDown) return;
    for (final server in [..._serversNamed(serverId, path)]) {
      if (server.state == LanguageServerState.running ||
          server.state == LanguageServerState.starting ||
          server.state == LanguageServerState.installing) {
        continue;
      }
      server
        ..retryTimer?.cancel()
        ..retryTimer = null
        ..crashes.clear()
        ..retryAt = null
        ..message = null
        ..statusProgress = null
        ..runtimeError = null
        ..runtimeSeverity = null
        ..state = LanguageServerState.idle;
      if (server.documents.isNotEmpty) unawaited(_ensure(server));
    }
    _notify();
  }

  @override
  Future<void> install(String serverId, {String? path}) =>
      _installs[serverId] ??= _install(serverId, path).whenComplete(() {
        // Not `=>`: whenComplete would wait for the future it returns.
        _installs.remove(serverId);
      });

  Future<void> _install(String serverId, String? path) async {
    final targets = [
      for (final server in _serversNamed(serverId, path))
        if (server.state == LanguageServerState.missing ||
            server.state == LanguageServerState.failed)
          server,
    ];
    if (targets.isEmpty || _shutDown) return;
    final package =
        targets.map((s) => s.package).nonNulls.firstOrNull ??
        catalog.server(serverId)?.masonPackage;
    if (package == null) {
      for (final server in targets) {
        server.message = 'Nothing installs $serverId';
      }
      _notify();
      return;
    }
    for (final server in targets) {
      server
        ..state = LanguageServerState.installing
        ..message = 'Installing $package…';
    }
    _notify();
    try {
      await provider.install(
        package,
        onProgress: (message) {
          for (final server in targets) {
            if (server.state == LanguageServerState.installing) {
              server.message = message;
            }
          }
          _notify();
        },
      );
    } on Object catch (error) {
      for (final server in targets) {
        server
          ..state = LanguageServerState.missing
          ..message = error is LspInstallException
              ? error.toString()
              : 'Installing $package failed: $error';
      }
      _notify();
      return;
    }
    for (final server in targets) {
      if (server.state != LanguageServerState.installing) continue;
      server
        ..state = LanguageServerState.idle
        ..message = null
        ..crashes.clear();
      if (server.documents.isNotEmpty) unawaited(_ensure(server));
    }
    _restartPartners(targets);
    _notify();
  }

  /// Starts the servers again, their processes lost with the connection
  /// to their host: each is given its documents again, as they are now
  /// (unsaved changes and all). When hidden/backgrounded, servers stay stopped
  /// until the workspace returns to the foreground; when foregrounded with an
  /// active document, only that document's servers wake immediately.
  void restartServers() {
    if (_shutDown) return;
    _cancelAllInFlight();
    _invalidateWorkspaceCache();
    final activeDoc = _activeDocument == null
        ? null
        : _documents[_activeDocument];
    for (final server in _servers.values) {
      final client = server.client;
      server
        ..idleTimer?.cancel()
        ..retryTimer?.cancel()
        ..generation += 1
        ..starting = null
        ..client = null
        ..crashes.clear()
        ..retryAt = null
        ..message = null;
      client?.kill();
      _clearDiagnostics(server);
      if (server.state == LanguageServerState.installing) continue;
      if (server.documents.isEmpty || !_isForegroundActive) {
        server.state = LanguageServerState.stopped;
        continue;
      }
      final shouldStartNow =
          activeDoc == null || activeDoc.servers.contains(server);
      server.state = shouldStartNow
          ? LanguageServerState.idle
          : LanguageServerState.stopped;
      if (shouldStartNow) unawaited(_ensure(server));
    }
    _updateWatching();
    _notify();
  }

  @override
  Future<void> shutdown() => _shutdown ??= _stopAll();

  Future<void>? _shutdown;

  Future<void> _stopAll() async {
    _shutDown = true;
    if (registerInCoordinator) {
      LspLifecycleCoordinator.instance._unregister(this);
    }
    _hibernateTimer?.cancel();
    _hibernateTimer = null;
    _diagnosticsNotifyTimer?.cancel();
    _diagnosticsNotifyTimer = null;
    _cancelAllInFlight();
    _fileEventTimer?.cancel();
    unawaited(_watch?.cancel());
    _watch = null;
    final stopping = <Future<void>>[];
    for (final server in _servers.values) {
      server
        ..idleTimer?.cancel()
        ..retryTimer?.cancel()
        ..generation += 1
        ..state = LanguageServerState.stopped;
      if (server.client case final client?) {
        server.client = null;
        stopping.add(client.shutdown(timeout: shutdownTimeout));
      }
    }
    _documents.clear();
    _diagnostics.clear();
    _navigatedServers.clear();
    _invalidateWorkspaceCache();
    _notify();
    await Future.wait(stopping);
  }

  @override
  void dispose() {
    unawaited(shutdown());
    _disposed = true;
    _diagnosticsNotifyTimer?.cancel();
    _diagnosticsNotifyTimer = null;
    _hibernateTimer?.cancel();
    _hibernateTimer = null;
    unawaited(_edits.close());
    unawaited(_serverMessages.close());
    unawaited(_sourceChanges.close());
    _progressChanges.dispose();
    super.dispose();
  }

  // Server traffic.

  void _clientChanged(_Server server, LspClient client) {
    if (!identical(server.client, client)) return;
    _updateWatching();
    _notify();
  }

  static String _notifiedKey(LspMessageType type, String message) =>
      '${type.name}\u0000$message';

  void _clientMessage(
    _Server server,
    LspClient client,
    LspMessageType type,
    String message,
  ) {
    if (!identical(server.client, client) || _disposed) return;
    if (type != LspMessageType.error && type != LspMessageType.warning) {
      return;
    }
    _emitServerMessage(server, type, message);
  }

  /// Handles JDTLS-style `language/status` notifications (`Starting`,
  /// `Message`, `ServiceReady`, `Started`, `Error`, `Warning`).
  void _languageStatus(_Server server, LspClient client, Object? params) {
    if (!identical(server.client, client) || _disposed) return;
    if (params is! Map) return;
    final type = params['type'];
    if (type is! String) return;
    final rawMessage = params['message'];
    final message = rawMessage is String ? rawMessage.trim() : '';
    client.recordLog(
      message.isEmpty ? '[status] $type' : '[status] $type: $message',
    );
    switch (type) {
      case 'Starting' || 'Message':
        final text = message.isNotEmpty
            ? message
            : (type == 'Starting' ? 'Starting…' : null);
        if (text != null && server.statusProgress != text) {
          server.statusProgress = text;
          _progressChanges.value++;
        }
      case 'ServiceReady' || 'Started':
        if (server.statusProgress != null) {
          server.statusProgress = null;
          _progressChanges.value++;
        }
      case 'Error':
        final text = message.isNotEmpty ? message : 'Language server error';
        final progressChanged = server.statusProgress != null;
        server
          ..statusProgress = null
          ..runtimeError = text
          ..runtimeSeverity = LanguageServerSeverity.error;
        if (progressChanged) _progressChanges.value++;
        _notify();
        _emitServerMessage(server, LspMessageType.error, text);
      case 'Warning':
        if (message.isEmpty) return;
        if (server.runtimeSeverity != LanguageServerSeverity.error) {
          server
            ..runtimeError = message
            ..runtimeSeverity = LanguageServerSeverity.warning;
          _notify();
        }
        _emitServerMessage(server, LspMessageType.warning, message);
    }
  }

  void _emitServerMessage(_Server server, LspMessageType type, String message) {
    if (_disposed || _shutDown || !_serverMessages.hasListener) return;
    // Servers repeat themselves (each build, each save): once a run.
    if (!server.notified.add(_notifiedKey(type, message))) return;
    _serverMessages.add(
      LspServerMessage(
        serverId: server.id,
        type: type,
        message: message,
        path: server.documents.firstOrNull?.path,
      ),
    );
  }

  void _publish(
    _Server server,
    LspClient client,
    String uri,
    List<LspDiagnostic> diagnostics,
  ) {
    if (!identical(server.client, client) ||
        !server.definition.provides(LspFeature.diagnostics)) {
      return;
    }
    final path = server.sources[uri]?.document.path ?? _pathOf(uri) ?? uri;
    // Drop diagnostics for unopened third-party dependency files so Problems
    // panel and memory aren't flooded by external crates/node_modules.
    if (diagnostics.isNotEmpty &&
        !_documents.containsKey(path) &&
        !_virtualSources.containsKey(path) &&
        isThirdPartyOrDependencyPath(
          path,
          root: root,
          workspaceRoots: _workspaceRoots,
          paths: _paths,
        )) {
      return;
    }
    if (diagnostics.isEmpty) {
      final byServer = _diagnostics[path];
      if (byServer == null || byServer.remove(server) == null) return;
      if (byServer.isEmpty) _diagnostics.remove(path);
    } else {
      (_diagnostics[path] ??= {})[server] = diagnostics;
    }
    _publishProjectError(server, client, path, diagnostics);
    if (_documents.containsKey(path) || _virtualSources.containsKey(path)) {
      _notify();
    } else {
      _scheduleDiagnosticsNotify();
    }
  }

  /// A failed Maven/Gradle model is often a build-file diagnostic rather
  /// than a `language/status` error. Keep it visible while editing Java files,
  /// without turning ordinary source errors into project-wide notifications.
  void _publishProjectError(
    _Server server,
    LspClient client,
    String path,
    List<LspDiagnostic> diagnostics,
  ) {
    final name = _paths.basename(path);
    if (!const {
      'pom.xml',
      'build.gradle',
      'build.gradle.kts',
      'settings.gradle',
      'settings.gradle.kts',
      '.project',
      '.classpath',
    }.contains(name)) {
      return;
    }
    if (!server.documents.any((doc) => doc.language?.id == 'java')) return;
    final previous = server.projectErrors[path];
    final errors = diagnostics
        .where((d) => d.severity == LspDiagnosticSeverity.error)
        .map((d) => d.message.trim())
        .where((message) => message.isNotEmpty)
        .toSet();
    if (errors.isEmpty) {
      server.projectErrors.remove(path);
      // Fixed: told again should it come back.
      if (previous != null) {
        server.notified.remove(_notifiedKey(LspMessageType.error, previous));
      }
      return;
    }
    final message = errors.join('\n');
    server.projectErrors[path] = message;
    if (previous == message) return;
    client.recordLog('[project] $path: $message');
    _emitServerMessage(server, LspMessageType.error, message);
  }

  void _clearDiagnostics(_Server server) {
    var changed = false;
    _diagnostics.removeWhere((_, byServer) {
      changed |= byServer.remove(server) != null;
      return byServer.isEmpty;
    });
    if (changed) _notify();
  }

  Future<bool> _applyEdit(LspWorkspaceEdit edit, String? label) {
    if (_disposed || !_edits.hasListener) return Future.value(false);
    final request = LspApplyEditRequest(edit, label: label);
    final answer = Completer<bool>();
    request.onComplete(answer.complete);
    _edits.add(request);
    return answer.future;
  }

  void _updateWatching() {
    final needed =
        _isForegroundActive &&
        !_transportSuspended &&
        _servers.values.any((s) => s.client?.fileWatchers.isNotEmpty ?? false);
    if (needed && _watch == null) {
      _watch = _watchDirectory(root).listen(_fileChanged, onError: (_) {});
    } else if (!needed && _watch != null) {
      unawaited(_watch!.cancel());
      _watch = null;
      _fileEventTimer?.cancel();
      _fileEventTimer = null;
      _fileEvents.clear();
    }
  }

  /// How many file changes wait to be told at most, and how many are told
  /// at once (VS Code's watcher's throttle: `maxBufferedWork` and
  /// `maxWorkChunkSize`): a folder whose files keep changing (a home folder
  /// opened, a build) drops what is past it rather than holding up the
  /// window matching them.
  static const maxBufferedFileEvents = 30000;
  static const fileEventChunk = 500;

  /// Manifest filenames whose changes invalidate cached workspace-folder
  /// lookups.
  static const _workspaceManifestNames = {
    'Cargo.toml',
    'Cargo.lock',
    'rust-project.json',
    'go.work',
    'go.mod',
    'package.json',
    'tsconfig.json',
    'jsconfig.json',
    'pnpm-workspace.yaml',
    'pnpm-workspace.yml',
    'turbo.json',
    'nx.json',
    'lerna.json',
    'rush.json',
    'pubspec.yaml',
    'pubspec.lock',
    'melos.yaml',
    'pyproject.toml',
    'uv.lock',
    'poetry.lock',
    'pyrightconfig.json',
    'pom.xml',
    'settings.gradle',
    'settings.gradle.kts',
    'build.gradle',
    'build.gradle.kts',
    'mix.exs',
    'mix.lock',
    'composer.json',
    'CMakeLists.txt',
    'compile_commands.json',
  };

  bool _watchExcluded(String path) => isLspWatchExcluded(path, paths: _paths);

  void _fileChanged(LspFileEvent event) {
    if (_watchExcluded(event.path)) return;
    final path = _normalize(event.path);
    final base = _paths.basename(path);
    if (_workspaceManifestNames.contains(base) ||
        base.endsWith('.sln') ||
        base.endsWith('.slnx') ||
        base.endsWith('.csproj')) {
      _invalidateWorkspaceCache();
    }
    final previous = _fileEvents[path];
    if (previous == null && _fileEvents.length >= maxBufferedFileEvents) {
      return;
    }
    final type = switch ((previous, event.type)) {
      (LspFileChangeType.created, LspFileChangeType.changed) =>
        LspFileChangeType.created,
      (LspFileChangeType.created, LspFileChangeType.deleted) => null,
      (LspFileChangeType.deleted, LspFileChangeType.created) =>
        LspFileChangeType.changed,
      (_, final type) => type,
    };
    if (type == null) {
      _fileEvents.remove(path);
    } else {
      _fileEvents[path] = type;
    }
    _fileEventTimer ??= Timer(watchDebounce, _flushFileEvents);
  }

  /// Tells the servers the first [fileEventChunk] changes waiting; the
  /// rest after another [watchDebounce].
  void _flushFileEvents() {
    _fileEventTimer = null;
    final events = [
      for (final MapEntry(:key, :value) in _fileEvents.entries.take(
        fileEventChunk,
      ))
        LspFileEvent(key, value),
    ];
    for (final event in events) {
      _fileEvents.remove(event.path);
    }
    if (_fileEvents.isNotEmpty) {
      _fileEventTimer = Timer(watchDebounce, _flushFileEvents);
    }
    for (final server in _servers.values) {
      final client = server.client;
      if (client == null || !client.isInitialized) continue;
      final watchers = client.fileWatchers;
      if (watchers.isEmpty) continue;
      client.didChangeWatchedFiles([
        for (final event in events)
          if (_watched(watchers, server.root, event)) event,
      ]);
    }
  }

  /// Whether one of [watchers] (of a server at [root]) watches [event]: by
  /// its path, or one without a base by the path under [root] (worked out
  /// once, not for each watcher).
  bool _watched(
    List<LspFileWatcher> watchers,
    String root,
    LspFileEvent event,
  ) {
    String? relative;
    var inRoot = false;
    var known = false;
    for (final watcher in watchers) {
      if (watcher.matches(event.path, event.type)) return true;
      if (watcher.basePath != null) continue;
      if (!known) {
        known = true;
        inRoot = _paths.isWithin(root, event.path);
        if (inRoot) relative = _paths.relative(event.path, from: root);
      }
      if (inRoot && watcher.matches(relative!, event.type)) return true;
    }
    return false;
  }

  // Answers.

  static LspFeature _featureOf(LanguageRequest request) => switch (request) {
    LanguageRequest.hover => LspFeature.hover,
    LanguageRequest.definition ||
    LanguageRequest.typeDefinition ||
    LanguageRequest.implementation => LspFeature.gotoDefinition,
    LanguageRequest.references => LspFeature.gotoReference,
    LanguageRequest.completion => LspFeature.completion,
    LanguageRequest.signatureHelp => LspFeature.signatureHelp,
    LanguageRequest.rename => LspFeature.rename,
    LanguageRequest.format || LanguageRequest.rangeFormat => LspFeature.format,
    LanguageRequest.documentSymbols => LspFeature.documentSymbols,
    LanguageRequest.codeActions => LspFeature.codeAction,
    LanguageRequest.semanticTokens => LspFeature.semanticTokens,
  };

  static bool _readOnlyRequest(LanguageRequest request) => switch (request) {
    LanguageRequest.hover ||
    LanguageRequest.definition ||
    LanguageRequest.typeDefinition ||
    LanguageRequest.implementation ||
    LanguageRequest.references ||
    LanguageRequest.documentSymbols ||
    LanguageRequest.semanticTokens => true,
    _ => false,
  };

  /// The running clients attached to [doc] that can answer [request], in
  /// the language's order.
  Iterable<LspClient> _runningFor(
    _Document doc,
    LanguageRequest request,
  ) sync* {
    if (doc.virtualSource != null && !_readOnlyRequest(request)) return;
    for (final server in doc.servers) {
      final client = server.client;
      if (server.state != LanguageServerState.running || client == null) {
        continue;
      }
      if (!server.definition.provides(_featureOf(request))) continue;
      if (client.supports(
        request,
        path: doc.path,
        languageId: doc.languageId,
        uri: doc.uri,
      )) {
        yield client;
      }
    }
  }

  /// Like [_runningFor], after waiting for servers that are starting (or
  /// starting stopped ones).
  Future<(_Document, List<LspClient>)?> _clients(
    String path,
    LanguageRequest request, {
    bool waitForRegistration = false,
  }) async {
    final doc = _documents[_normalize(path)];
    if (doc == null ||
        (doc.virtualSource != null && !_readOnlyRequest(request))) {
      return null;
    }
    await Future.wait(doc.attaching);
    if (_shutDown || !identical(_documents[doc.path], doc)) return null;
    await Future.wait([
      for (final server in doc.servers)
        if (server.definition.provides(_featureOf(request))) _ensure(server),
    ]);
    if (!identical(_documents[doc.path], doc)) return null;
    final now = _clock();
    final deadlines = [
      if (waitForRegistration)
        for (final server in doc.servers)
          if (server.state == LanguageServerState.running &&
              server.definition.provides(_featureOf(request)) &&
              server.runningAt != null)
            server.runningAt!.add(const Duration(seconds: 2)),
    ].where((deadline) => deadline.isAfter(now)).toList()..sort();
    if (deadlines.isNotEmpty && _runningFor(doc, request).isEmpty) {
      // Dart registers navigation after initialized/didOpen. Allow that
      // brief startup window; unsupported commands must not wait forever.
      final remaining = deadlines.last.difference(now);
      final wait = remaining < requestTimeout ? remaining : requestTimeout;
      final ready = Completer<void>();
      void changed() {
        if (_shutDown ||
            !identical(_documents[doc.path], doc) ||
            _runningFor(doc, request).isNotEmpty ||
            doc.servers.every((s) => s.state != LanguageServerState.running)) {
          if (!ready.isCompleted) ready.complete();
        }
      }

      addListener(changed);
      try {
        changed();
        await ready.future.timeout(wait, onTimeout: () {});
      } finally {
        removeListener(changed);
      }
    }
    if (_shutDown || !identical(_documents[doc.path], doc)) return null;
    return (doc, _runningFor(doc, request).toList());
  }

  static const _cancellableRequests = {
    LanguageRequest.hover,
    LanguageRequest.completion,
    LanguageRequest.signatureHelp,
    LanguageRequest.semanticTokens,
    LanguageRequest.codeActions,
    LanguageRequest.documentSymbols,
  };

  /// Issues a fresh cancel token for [request] on [normalizedPath], canceling
  /// any previous in-flight request of the same kind on that document so the
  /// language server aborts obsolete work via `$/cancelRequest`.
  JsonRpcCancelToken? _nextCancelToken(
    String normalizedPath,
    LanguageRequest request,
  ) {
    if (!_cancellableRequests.contains(request)) return null;
    final key = (normalizedPath, request);
    _inFlightTokens.remove(key)?.cancel();
    return _inFlightTokens[key] = JsonRpcCancelToken();
  }

  void _releaseCancelToken(
    String normalizedPath,
    LanguageRequest request,
    JsonRpcCancelToken? token,
  ) {
    if (token == null) return;
    final key = (normalizedPath, request);
    if (identical(_inFlightTokens[key], token)) _inFlightTokens.remove(key);
  }

  void _cancelInFlightForPath(String normalizedPath) {
    final keys = [
      for (final key in _inFlightTokens.keys)
        if (key.$1 == normalizedPath) key,
    ];
    for (final key in keys) {
      _inFlightTokens.remove(key)?.cancel();
    }
  }

  void _cancelAllInFlight() {
    for (final token in [..._inFlightTokens.values]) {
      token.cancel();
    }
    _inFlightTokens.clear();
  }

  Future<Object?> _ask(
    LspClient client,
    String method,
    Object? params, {
    Duration? timeout,
    JsonRpcCancelToken? cancel,
  }) async {
    try {
      return await client.request(
        method,
        params,
        timeout: timeout,
        cancel: cancel,
      );
    } on Object {
      // An error, a cancellation, a timeout or a crash: no answer from this server.
      return null;
    }
  }

  /// Asks every client able to answer [request], in order.
  Future<List<(LspClient, Object?)>> _askAll(
    String path,
    LanguageRequest request,
    String method,
    Object? Function(_Document doc) params, {
    bool waitForRegistration = false,
  }) async {
    final normalized = _normalize(path);
    final cancel = _nextCancelToken(normalized, request);
    try {
      final found = await _clients(
        path,
        request,
        waitForRegistration: waitForRegistration,
      );
      if (found == null || (cancel?.isCancelled ?? false)) return const [];
      final (doc, clients) = found;
      final answers = await Future.wait([
        for (final client in clients)
          _ask(client, method, params(doc), cancel: cancel),
      ]);
      return [for (var i = 0; i < clients.length; i++) (clients[i], answers[i])];
    } finally {
      _releaseCancelToken(normalized, request, cancel);
    }
  }

  /// Asks the first client able to answer [request]; with [answered], the
  /// next one in turn while its answer is not one [answered] takes (e.g.
  /// Vue's server, which renames none of a template's TypeScript).
  Future<(LspClient, Object?)?> _askFirst(
    String path,
    LanguageRequest request,
    String method,
    Object? Function(_Document doc) params, {
    bool Function(Object? answer)? answered,
  }) async {
    final normalized = _normalize(path);
    final cancel = _nextCancelToken(normalized, request);
    try {
      final found = await _clients(path, request);
      if (found == null || (cancel?.isCancelled ?? false)) return null;
      for (final client in found.$2) {
        if (cancel?.isCancelled ?? false) return null;
        final answer = await _ask(
          client,
          method,
          params(found.$1),
          cancel: cancel,
        );
        if (answered == null || answered(answer)) return (client, answer);
      }
      return null;
    } finally {
      _releaseCancelToken(normalized, request, cancel);
    }
  }

  static JsonMap _position(_Document doc, LspPosition position) => {
    'textDocument': {'uri': doc.uri},
    'position': position.toJson(),
  };

  @override
  List<LspDiagnostic> diagnosticsFor(String path) {
    path = _normalize(path);
    final byServer = _diagnostics[path];
    if (byServer == null) return const [];
    final order = [...?_documents[path]?.servers];
    return [
      for (final server in order) ...?byServer[server],
      for (final MapEntry(:key, :value) in byServer.entries)
        if (!order.contains(key)) ...value,
    ];
  }

  @override
  Map<String, List<LspDiagnostic>> get allDiagnostics => {
    for (final path in _diagnostics.keys) path: diagnosticsFor(path),
  };

  @override
  bool supports(String path, LanguageRequest request) {
    final doc = _documents[_normalize(path)];
    return doc != null && _runningFor(doc, request).isNotEmpty;
  }

  Set<String> _characters(String path, LanguageRequest request, String key) {
    final doc = _documents[_normalize(path)];
    if (doc == null) return const {};
    return {
      for (final client in _runningFor(doc, request))
        ...client.characters(
          request,
          key,
          path: doc.path,
          languageId: doc.languageId,
          uri: doc.uri,
        ),
    };
  }

  @override
  Set<String> completionTriggerCharacters(String path) =>
      _characters(path, LanguageRequest.completion, 'triggerCharacters');

  @override
  Set<String> signatureHelpTriggerCharacters(String path) =>
      _characters(path, LanguageRequest.signatureHelp, 'triggerCharacters');

  @override
  Set<String> signatureHelpRetriggerCharacters(String path) =>
      _characters(path, LanguageRequest.signatureHelp, 'retriggerCharacters');

  @override
  Future<LspHover?> hover(String path, LspPosition position) async {
    final answers = await _askAll(
      path,
      LanguageRequest.hover,
      'textDocument/hover',
      (doc) => _position(doc, position),
    );
    final hovers = [
      for (final (_, answer) in answers) ?LspHover.fromJson(answer),
    ];
    if (hovers.isEmpty) return null;
    return LspHover(
      hovers.map((h) => h.markdown).join('\n\n---\n\n'),
      range: hovers.map((h) => h.range).nonNulls.firstOrNull,
    );
  }

  Future<List<LspLocation>> _locations(
    String path,
    LanguageRequest request,
    String method,
    Object? Function(_Document doc) params,
  ) async {
    final answers = await _askAll(
      path,
      request,
      method,
      params,
      waitForRegistration: true,
    );
    final seen = <String>{};
    final locations = <LspLocation>[];
    for (final (client, answer) in answers) {
      final owner = _servers.values
          .where((s) => identical(s.client, client))
          .firstOrNull;
      if (owner == null) continue;
      for (final raw in LspLocation.listFromJson(answer)) {
        final location = _sourceLocation(client, raw);
        final filePath = location.virtualDocument == null
            ? _pathOf(location.uri)
            : null;
        if (filePath != null) _recordNavigatedPath(filePath, owner);
        final key =
            location.virtualDocument?.path ??
            filePath ??
            location.uri;
        if (seen.add('$key|${location.revealRange}')) locations.add(location);
      }
    }
    return locations;
  }

  @override
  Future<List<LspLocation>> definition(String path, LspPosition position) =>
      _locations(
        path,
        LanguageRequest.definition,
        'textDocument/definition',
        (doc) => _position(doc, position),
      );

  @override
  Future<List<LspLocation>> typeDefinition(String path, LspPosition position) =>
      _locations(
        path,
        LanguageRequest.typeDefinition,
        'textDocument/typeDefinition',
        (doc) => _position(doc, position),
      );

  @override
  Future<List<LspLocation>> implementation(String path, LspPosition position) =>
      _locations(
        path,
        LanguageRequest.implementation,
        'textDocument/implementation',
        (doc) => _position(doc, position),
      );

  @override
  Future<List<LspLocation>> references(
    String path,
    LspPosition position, {
    bool includeDeclaration = true,
  }) => _locations(
    path,
    LanguageRequest.references,
    'textDocument/references',
    (doc) => {
      ..._position(doc, position),
      'context': {'includeDeclaration': includeDeclaration},
    },
  );

  @override
  Future<LspCompletionList> completion(
    String path,
    LspPosition position, {
    String? triggerCharacter,
    bool retrigger = false,
  }) async {
    final normalized = _normalize(path);
    final cancel = _nextCancelToken(normalized, LanguageRequest.completion);
    try {
      final found = await _clients(path, LanguageRequest.completion);
      if (found == null || (cancel?.isCancelled ?? false)) {
        return LspCompletionList.empty;
      }
      final (doc, clients) = found;
      final lists = await Future.wait([
        for (final client in clients)
          _ask(
            client,
            'textDocument/completion',
            {
              ..._position(doc, position),
              'context':
                  triggerCharacter != null &&
                      client
                          .characters(
                            LanguageRequest.completion,
                            'triggerCharacters',
                            path: doc.path,
                            languageId: doc.languageId,
                            uri: doc.uri,
                          )
                          .contains(triggerCharacter)
                  ? {'triggerKind': 2, 'triggerCharacter': triggerCharacter}
                  : {'triggerKind': retrigger ? 3 : 1},
            },
            cancel: cancel,
          ).then(
            (answer) =>
                LspCompletionList.fromJson(answer, serverId: client.serverId),
          ),
      ]);
      return LspCompletionList([
        for (final list in lists) ...list.items,
      ], isIncomplete: lists.any((list) => list.isIncomplete));
    } finally {
      _releaseCancelToken(normalized, LanguageRequest.completion, cancel);
    }
  }

  LspClient? _clientOf(_Document doc, String? serverId) {
    for (final server in doc.servers) {
      if (server.id == serverId &&
          server.state == LanguageServerState.running) {
        return server.client;
      }
    }
    return null;
  }

  @override
  Future<LspCompletionItem> resolveCompletion(
    String path,
    LspCompletionItem item,
  ) async {
    final doc = _documents[_normalize(path)];
    final client = doc == null ? null : _clientOf(doc, item.serverId);
    if (doc == null || client == null || doc.virtualSource != null) return item;
    final options = client.optionsFor(
      LanguageRequest.completion,
      path: doc.path,
      languageId: doc.languageId,
      uri: doc.uri,
    );
    if (options?['resolveProvider'] != true) return item;
    final answer = await _ask(client, 'completionItem/resolve', item.json);
    if (answer is! Map) return item;
    final resolved = answer.cast<String, Object?>();
    return LspCompletionItem.fromJson(
      resolved,
      serverId: item.serverId,
      // Defaults the list gave it are not in what the server sends back.
      defaultRange: resolved['textEdit'] == null ? item.textEdit?.range : null,
      defaultSnippet: item.isSnippet,
    );
  }

  @override
  Future<LspSignatureHelp?> signatureHelp(
    String path,
    LspPosition position, {
    String? triggerCharacter,
    bool retrigger = false,
  }) async {
    final answers = await _askAll(
      path,
      LanguageRequest.signatureHelp,
      'textDocument/signatureHelp',
      (doc) => {
        ..._position(doc, position),
        'context': {
          'triggerKind': triggerCharacter != null ? 2 : (retrigger ? 3 : 1),
          'triggerCharacter': ?triggerCharacter,
          'isRetrigger': retrigger,
        },
      },
    );
    for (final (_, answer) in answers) {
      if (LspSignatureHelp.fromJson(answer) case final help?) return help;
    }
    return null;
  }

  @override
  Future<({LspRange range, String placeholder})?> prepareRename(
    String path,
    LspPosition position,
  ) async {
    final found = await _clients(path, LanguageRequest.rename);
    if (found == null) return null;
    final (doc, clients) = found;
    // In the language's order, the first that can rename here.
    for (final client in clients) {
      final options = client.optionsFor(
        LanguageRequest.rename,
        path: doc.path,
        languageId: doc.languageId,
        uri: doc.uri,
      );
      if (options?['prepareProvider'] != true) {
        return _wordAt(doc.text, position);
      }
      final answer = await _ask(
        client,
        'textDocument/prepareRename',
        _position(doc, position),
      );
      if (answer is! Map) continue;
      final map = answer.cast<String, Object?>();
      if (map['defaultBehavior'] == true) return _wordAt(doc.text, position);
      if (map['range'] case final Map range) {
        final parsed = LspRange.fromJson(range.cast());
        return (
          range: parsed,
          placeholder:
              map['placeholder'] as String? ?? _textIn(doc.text, parsed),
        );
      }
      if (map.containsKey('start')) {
        final parsed = LspRange.fromJson(map);
        return (range: parsed, placeholder: _textIn(doc.text, parsed));
      }
    }
    return null;
  }

  @override
  Future<LspWorkspaceEdit?> rename(
    String path,
    LspPosition position,
    String newName,
  ) async {
    final answer = await _askFirst(
      path,
      LanguageRequest.rename,
      'textDocument/rename',
      (doc) => {..._position(doc, position), 'newName': newName},
      answered: (answer) => answer is Map,
    );
    final edit = answer?.$2;
    return edit is Map
        ? LspWorkspaceEdit.fromJson(edit.cast<String, Object?>())
        : null;
  }

  @override
  Future<List<LspTextEdit>> format(
    String path, {
    LspRange? range,
    required int tabSize,
    required bool insertSpaces,
  }) async {
    final options = {'tabSize': tabSize, 'insertSpaces': insertSpaces};
    final answer = range == null
        ? await _askFirst(
            path,
            LanguageRequest.format,
            'textDocument/formatting',
            (doc) => {
              'textDocument': {'uri': doc.uri},
              'options': options,
            },
          )
        : await _askFirst(
            path,
            LanguageRequest.rangeFormat,
            'textDocument/rangeFormatting',
            (doc) => {
              'textDocument': {'uri': doc.uri},
              'range': range.toJson(),
              'options': options,
            },
          );
    return LspTextEdit.listFromJson(answer?.$2);
  }

  @override
  Future<List<LspDocumentSymbol>> documentSymbols(String path) async {
    final answer = await _askFirst(
      path,
      LanguageRequest.documentSymbols,
      'textDocument/documentSymbol',
      (doc) => {
        'textDocument': {'uri': doc.uri},
      },
    );
    return LspDocumentSymbol.listFromJson(answer?.$2);
  }

  @override
  Future<List<LspCodeAction>> codeActions(
    String path,
    LspRange range, {
    List<LspDiagnostic> diagnostics = const [],
    List<String>? only,
  }) async {
    final answers = await _askAll(
      path,
      LanguageRequest.codeActions,
      'textDocument/codeAction',
      (doc) => {
        'textDocument': {'uri': doc.uri},
        'range': range.toJson(),
        'context': {
          'diagnostics': [for (final d in diagnostics) d.json],
          'only': ?only,
          'triggerKind': 1,
        },
      },
    );
    return [
      for (final (client, answer) in answers)
        if (answer is List)
          for (final action in answer)
            if (action is Map)
              LspCodeAction.fromJson(
                action.cast<String, Object?>(),
                serverId: client.serverId,
              ),
    ];
  }

  @override
  Future<LspCodeAction> resolveCodeAction(
    String path,
    LspCodeAction action,
  ) async {
    final doc = _documents[_normalize(path)];
    final client = doc == null ? null : _clientOf(doc, action.serverId);
    if (doc == null ||
        client == null ||
        doc.virtualSource != null ||
        action.edit != null) {
      return action;
    }
    final options = client.optionsFor(
      LanguageRequest.codeActions,
      path: doc.path,
      languageId: doc.languageId,
      uri: doc.uri,
    );
    if (options?['resolveProvider'] != true) return action;
    final answer = await _ask(client, 'codeAction/resolve', action.json);
    return answer is Map
        ? LspCodeAction.fromJson(
            answer.cast<String, Object?>(),
            serverId: action.serverId,
          )
        : action;
  }

  @override
  Future<void> executeCommand(
    String path,
    LspCommand command, {
    String? serverId,
  }) async {
    final doc = _documents[_normalize(path)];
    if (doc == null || doc.virtualSource != null) return;
    LspClient? client;
    if (serverId != null) {
      client = _clientOf(doc, serverId);
    } else {
      for (final server in doc.servers) {
        final candidate = server.client;
        if (server.state == LanguageServerState.running &&
            candidate != null &&
            candidate.commands.contains(command.command)) {
          client = candidate;
          break;
        }
      }
    }
    if (client == null) return;
    await _ask(client, 'workspace/executeCommand', {
      'command': command.command,
      'arguments': ?command.arguments,
    }, timeout: requestTimeout * 2);
  }

  @override
  Future<List<LspSemanticToken>?> semanticTokens(String path) async {
    final normalized = _normalize(path);
    final cancel = _nextCancelToken(normalized, LanguageRequest.semanticTokens);
    try {
      final found = await _clients(path, LanguageRequest.semanticTokens);
      if (found == null || (cancel?.isCancelled ?? false)) return null;
      final (doc, clients) = found;
      for (final client in clients) {
        if (cancel?.isCancelled ?? false) return null;
        final legend = client.semanticTokensLegend(
          path: doc.path,
          languageId: doc.languageId,
          uri: doc.uri,
        );
        if (legend == null) continue;
        final answer = await _ask(
          client,
          'textDocument/semanticTokens/full',
          {
            'textDocument': {'uri': doc.uri},
          },
          cancel: cancel,
        );
        if (answer is! Map || answer['data'] is! List) return null;
        return legend.decode([
          for (final n in answer['data']! as List)
            if (n is num) n.toInt(),
        ]);
      }
      return null;
    } finally {
      _releaseCancelToken(normalized, LanguageRequest.semanticTokens, cancel);
    }
  }

  @override
  Stream<LspApplyEditRequest> get workspaceEdits => _edits.stream;

  @override
  Stream<LspServerMessage> get serverMessages => _serverMessages.stream;

  @override
  Listenable get progressChanges => _progressChanges;

  @override
  List<LanguageServerStatus> statusFor(String path) {
    final doc = _documents[_normalize(path)];
    if (doc == null) return const [];
    return [
      for (final (id, server) in doc.entries)
        if (server == null)
          LanguageServerStatus(
            serverId: id,
            state: LanguageServerState.failed,
            message: 'No language server is defined as $id',
          )
        else
          LanguageServerStatus(
            serverId: server.id,
            state: server.state,
            message: server.message,
            progress: server.state == LanguageServerState.running
                ? (server.client?.progress ?? server.statusProgress)
                : null,
            error: server.state == LanguageServerState.running
                ? (server.projectErrors.values.firstOrNull ??
                      server.runtimeError)
                : null,
            severity: server.state == LanguageServerState.running
                ? (server.projectErrors.isNotEmpty
                      ? LanguageServerSeverity.error
                      : server.runtimeSeverity)
                : null,
            installable:
                server.installable &&
                server.missingRuntime == null &&
                server.state == LanguageServerState.missing,
            missingRuntime: server.missingRuntime,
            retryAt: server.state == LanguageServerState.restarting
                ? server.retryAt
                : null,
          ),
    ];
  }

  /// What a server attached to [path] (or any server named [serverId])
  /// logged and printed, newest last, for an output view.
  @override
  List<String> logFor(String serverId, {String? path}) => [
    for (final server in _serversNamed(serverId, path))
      ...(server.client?.log ?? server.lastLog),
  ];

  /// The running client of [serverId] for [path] (or any), for tests and
  /// diagnostics.
  @visibleForTesting
  LspClient? clientFor(String serverId, {String? path}) =>
      _serversNamed(serverId, path).map((s) => s.client).nonNulls.firstOrNull;
}

/// The UTF-16 offset of [position] in [text], lines broken at CRLF, CR and
/// LF; characters past a line's end clamp to it.
int _offsetAt(String text, LspPosition position) {
  var offset = 0;
  for (var line = 0; line < position.line; line++) {
    final next = text.indexOf(RegExp('\r\n|\r|\n'), offset);
    if (next < 0) return text.length;
    offset = next + (text.startsWith('\r\n', next) ? 2 : 1);
  }
  var end = offset;
  while (end < text.length &&
      text.codeUnitAt(end) != 0x0A &&
      text.codeUnitAt(end) != 0x0D) {
    end++;
  }
  return math.min(offset + position.character, end);
}

String _textIn(String text, LspRange range) {
  final start = _offsetAt(text, range.start);
  final end = _offsetAt(text, range.end);
  return end > start ? text.substring(start, end) : '';
}

final _word = RegExp(r'[\p{L}\p{N}_$]', unicode: true);

/// The identifier at [position], for rename without a server's prepare.
({LspRange range, String placeholder})? _wordAt(
  String text,
  LspPosition position,
) {
  final offset = _offsetAt(text, position);
  bool word(int i) => i >= 0 && i < text.length && _word.hasMatch(text[i]);
  var start = offset;
  while (word(start - 1)) {
    start--;
  }
  var end = offset;
  while (word(end)) {
    end++;
  }
  if (start == end) return null;
  final lineStart = _offsetAt(text, LspPosition(position.line, 0));
  return (
    range: LspRange(
      LspPosition(position.line, start - lineStart),
      LspPosition(position.line, end - lineStart),
    ),
    placeholder: text.substring(start, end),
  );
}
