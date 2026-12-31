import 'dart:async';

import 'package:bao_editor/monaco/flutter/document_snapshot.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../file_service.dart' show IdeHostFiles, fileStamp, isLocalFileService;
import '../ide_workspace.dart';
import '../search/text_search.dart';
import '../todo_tree/ide_todo_tree_view.dart';
import '../todo_tree/todo_local.dart';
import '../todo_tree/todo_tag.dart';
import '../todo_tree/todo_tree_controller.dart';
import '../workbench/contributions.dart';
import '../workbench/services.dart';
import '../workbench/storage.dart';
import '../workbench/views.dart';
import 'configuration.dart';
import 'layout.dart';

/// Workbench service owning the Todo Tree controller, wiring it to the active
/// workspace (local, multi-root, or SSH remote), user tag configuration,
/// visibility-driven lazy scanning, off-isolate verification, and persisted
/// view state.
class TodoTreeService
    implements WorkbenchStorageParticipant, WorkbenchDisposable {
  TodoTreeService({
    required this.host,
    required this.layout,
    required this.config,
    required this._workspace,
    required this._textSearch,
    required this._storage,
  }) {
    _trackedWorkspace = workspace;
    controller.addListener(_onControllerChanged);
    layout.addListener(_syncVisibility);
    config.addListener(_syncConfig);
    _syncLimits();
    _syncConfig();
    _syncVisibility();
  }

  final WorkbenchHost host;
  final LayoutService layout;
  final ConfigurationService config;
  final IdeWorkspace Function() _workspace;
  IdeWorkspace get workspace => _workspace();

  final IdeTextSearch Function() _textSearch;
  final WorkbenchStorage _storage;

  final viewKey = GlobalKey<IdeTodoTreeViewState>();
  IdeTodoTreeViewState? get view => viewKey.currentState;

  bool get _isRemote => workspace.files is IdeHostFiles;
  bool get _isLocal => isLocalFileService(workspace.files);

  static const _localMaxVerifyFilesPerScan = 512;
  static const _remoteMaxVerifyFilesPerScan = 48;
  static const _localMaxWatchedFolders = 64;
  static const _remoteMaxWatchedFolders = 16;
  static const _localMaxConcurrentReads = 8;
  static const _remoteMaxConcurrentReads = 4;

  late final TodoTreeController controller = TodoTreeController(
    engine: (root, query) => switch (workspace) {
      final IdeWorkspace ws when ws.isMultiRoot => _searchMultiRoot(
        ws.roots,
        query,
      ),
      IdeWorkspace(hasFolder: true, files: final IdeHostFiles files) =>
        files.searchText(root, query),
      IdeWorkspace(hasFolder: true) => _textSearch()(root, query),
      _ => _searchOpenFiles(query),
    },
    read: (path) async =>
        _openFileDocument(path)?.text ?? workspace.files.read(path),
    verifyFiles: _verifyBatch,
    scanFiles: _scanBatchFiles,
    scanFile: _scanSingleFile,
    listDirectory: _listDirectory,
    statFile: _statFile,
    watch: (directory) => workspace.watchFolder(directory),
    root: workspace.root,
    roots: workspace.roots,
    tags: config.todoTags,
    maxVerifyFilesPerScan: _isRemote
        ? _remoteMaxVerifyFilesPerScan
        : _localMaxVerifyFilesPerScan,
    maxWatchedFolders: _isRemote
        ? _remoteMaxWatchedFolders
        : _localMaxWatchedFolders,
    maxConcurrentReads: _isRemote
        ? _remoteMaxConcurrentReads
        : _localMaxConcurrentReads,
  );

  void _syncLimits() {
    final remote = _isRemote;
    controller.updateLimits(
      maxVerifyFilesPerScan: remote
          ? _remoteMaxVerifyFilesPerScan
          : _localMaxVerifyFilesPerScan,
      maxWatchedFolders: remote
          ? _remoteMaxWatchedFolders
          : _localMaxWatchedFolders,
      maxConcurrentReads: remote
          ? _remoteMaxConcurrentReads
          : _localMaxConcurrentReads,
    );
  }

  IdeWorkspace? _trackedWorkspace;
  final Map<String, DocumentSnapshot> _trackedOpenSnapshots = {};
  TodoGroupMode _keptGroupMode = TodoGroupMode.byFile;
  List<String> _keptExcludes = const [];
  bool _restoring = false;

  /// Whether the Todo Tree sidebar is actually visible on screen (accounting
  /// for narrow windows / maximized chat where `layout.sidebar` is true but
  /// `layout.layout.sidebarVisible` is false, as well as offstage workbenches).
  bool get visible {
    if (!layout.layout.sidebarVisible || layout.view != IdeSideView.todoTree) {
      return false;
    }
    final ctx = host.context;
    if (ctx != null) {
      var enabled = true;
      ctx.visitAncestorElements((element) {
        final widget = element.widget;
        if (widget is TickerMode && !widget.enabled) {
          enabled = false;
          return false;
        }
        return true;
      });
      if (!enabled) return false;
    }
    return true;
  }

  IdeDocument? _openFileDocument(String path) => workspace.documents
      .where((doc) => doc.isFile && doc.path == path)
      .firstOrNull;

  /// Off-isolate batch verification for local files and in-memory open editor
  /// buffers. Paths not resolved here (e.g. unopened remote SSH files or Web)
  /// are omitted from the returned map so [TodoTreeController] falls back to
  /// its bounded [TodoTreeController.read] path.
  Future<Map<String, TodoLocalVerifyResult>?> _verifyBatch(
    List<String> paths, {
    required List<String> tags,
    required int maxMatchesPerFile,
    required int maxBytes,
  }) async {
    final out = <String, TodoLocalVerifyResult>{};
    final diskPaths = <String>[];
    TodoCommentMatcher? openMatcher;
    for (final path in paths) {
      final open = _openFileDocument(path);
      if (open != null) {
        final text = open.text;
        if (text.length > maxBytes) {
          out[path] = const TodoLocalVerifyResult.skipped();
        } else if (!TodoCommentMatcher.hasBlockCommentDelimiter(text)) {
          out[path] = const TodoLocalVerifyResult.noBlockComment();
        } else {
          openMatcher ??= TodoCommentMatcher(tags);
          out[path] = TodoLocalVerifyResult.matched(
            openMatcher.matchText(text, maxMatches: maxMatchesPerFile),
          );
        }
      } else if (_isLocal) {
        diskPaths.add(path);
      }
    }
    if (diskPaths.isNotEmpty) {
      final diskResults = await verifyLocalTodoFiles(
        diskPaths,
        tags: tags,
        maxMatchesPerFile: maxMatchesPerFile,
        maxBytes: maxBytes,
      );
      if (diskResults != null) out.addAll(diskResults);
    }
    return out.isEmpty ? null : out;
  }

  /// Off-isolate batch scan for incremental multi-file updates: open editor
  /// buffers are matched in memory and unopened local disk files are scanned in
  /// a single background isolate run.
  Future<Map<String, TodoLocalVerifyResult>?> _scanBatchFiles(
    List<String> paths, {
    required List<String> tags,
    required int maxMatchesPerFile,
    required int maxBytes,
  }) async {
    final out = <String, TodoLocalVerifyResult>{};
    final diskPaths = <String>[];
    TodoCommentMatcher? openMatcher;
    for (final path in paths) {
      final open = _openFileDocument(path);
      if (open != null) {
        final text = open.text;
        if (text.length > maxBytes) {
          out[path] = const TodoLocalVerifyResult.skipped();
        } else {
          openMatcher ??= TodoCommentMatcher(tags);
          out[path] = TodoLocalVerifyResult.matched(
            openMatcher.matchText(text, maxMatches: maxMatchesPerFile),
          );
        }
      } else if (_isLocal) {
        diskPaths.add(path);
      }
    }
    if (diskPaths.isNotEmpty) {
      final diskResults = await scanLocalTodoFiles(
        diskPaths,
        tags: tags,
        maxMatchesPerFile: maxMatchesPerFile,
        maxBytes: maxBytes,
      );
      if (diskResults != null) out.addAll(diskResults);
    }
    return out.isEmpty ? null : out;
  }

  /// Off-isolate single-file scan for local incremental updates without
  /// touching `LocalFiles._serialize` or `LocalFiles._snapshots`.
  Future<TodoLocalVerifyResult?> _scanSingleFile(
    String path, {
    required List<String> tags,
    required int maxMatches,
    required int maxBytes,
  }) async {
    final open = _openFileDocument(path);
    if (open != null) {
      final text = open.text;
      if (text.length > maxBytes) return const TodoLocalVerifyResult.skipped();
      return TodoLocalVerifyResult.matched(
        TodoCommentMatcher(tags).matchText(text, maxMatches: maxMatches),
      );
    }
    if (!_isLocal) return null;
    return scanLocalTodoFile(
      path,
      tags: tags,
      maxMatches: maxMatches,
      maxBytes: maxBytes,
    );
  }

  Future<({bool exists, List<TodoDirEntry> entries})?> _listDirectory(
    String directory,
  ) {
    if (_isLocal) return listLocalTodoDirectory(directory);
    return Future.value(null);
  }

  Future<Object?> _statFile(String path) {
    if (_isLocal) return fileStamp(path);
    return Future.value(null);
  }

  Stream<Object> _searchMultiRoot(List<String> roots, IdeTextQuery query) {
    if (roots.isEmpty) {
      return Stream.value(const IdeTextSearchComplete(limitHit: false));
    }
    final search = _textSearch();
    late final StreamController<Object> out;
    final subscriptions = <StreamSubscription<Object>>[];
    var open = roots.length;
    var limitHit = false;
    void ended() {
      if (--open > 0) return;
      out
        ..add(IdeTextSearchComplete(limitHit: limitHit))
        ..close();
    }

    out = StreamController<Object>(
      onListen: () {
        for (final root in roots) {
          final rootQuery = IdeTextQuery(
            query.pattern,
            isRegExp: query.isRegExp,
            isCaseSensitive: query.isCaseSensitive,
            isWordMatch: query.isWordMatch,
            includes: query.includes,
            excludes: controller.searchExcludesForRoot(root),
            useExcludesAndIgnoreFiles: query.useExcludesAndIgnoreFiles,
            maxResults: query.maxResults,
          );
          subscriptions.add(
            search(root, rootQuery).listen(
              (event) {
                if (event is IdeTextSearchComplete) {
                  limitHit |= event.limitHit;
                } else {
                  out.add(event);
                }
              },
              onError: out.addError,
              onDone: ended,
            ),
          );
        }
      },
      onCancel: () async {
        for (final sub in subscriptions) {
          await sub.cancel();
        }
      },
    );
    return out.stream;
  }

  Stream<Object> _searchOpenFiles(IdeTextQuery query) async* {
    final pattern = query.toRegExp();
    var count = 0;
    var limitHit = false;
    final searched = <String>{};
    for (final doc in [...workspace.documents]) {
      if (!doc.isFile || !searched.add(doc.path)) continue;
      if (controller.isExcludedPath(doc.path)) continue;
      final left = query.maxResults - count;
      final matches = ideMatchLines(
        doc.text,
        pattern,
        limit: left + 1,
        multiline: query.isMultiline,
      );
      if (matches.length > left) {
        limitHit = true;
        matches.removeRange(left, matches.length);
      }
      count += matches.length;
      if (matches.isNotEmpty) yield IdeFileMatches(doc.path, matches);
      if (limitHit) break;
    }
    yield IdeTextSearchComplete(limitHit: limitHit);
  }

  void _syncVisibility() {
    controller.setVisible(visible);
  }

  void _syncConfig() {
    controller.setTags(config.todoTags);
  }

  void _onControllerChanged() {
    if (_restoring) return;
    var dirty = false;
    if (controller.groupMode != _keptGroupMode) {
      _keptGroupMode = controller.groupMode;
      dirty = true;
    }
    if (!listEquals(controller.excludes, _keptExcludes)) {
      _keptExcludes = controller.excludes;
      dirty = true;
    }
    if (dirty) _storage.changed();
  }

  /// Called when the workspace or its multi-root folders change.
  ///
  /// Only resets tracked open-document snapshots when the workspace instance
  /// or its root scope actually changed, avoiding redundant re-parsing of all
  /// open editors on ordinary tab switches or active-editor updates.
  void workspaceChanged() {
    final ws = workspace;
    _syncLimits();
    final scopeChanged =
        !identical(_trackedWorkspace, ws) ||
        controller.root != ws.root ||
        !listEquals(controller.roots, ws.roots);
    if (scopeChanged) {
      _trackedWorkspace = ws;
      _trackedOpenSnapshots.clear();
    }
    controller.setScope(ws.root, ws.roots);
    _syncVisibility();
  }

  /// Called when open documents are edited, saved, opened, or closed.
  ///
  /// Only paths whose [DocumentSnapshot] changed (or that were just opened or
  /// closed) are queued for incremental re-parsing, avoiding re-scanning
  /// untouched open buffers on every keystroke.
  void documentsChanged() {
    final current = <String, DocumentSnapshot>{
      for (final doc in workspace.documents)
        if (doc.isFile) doc.path: doc.model.snapshot,
    };
    final changed = <String>[];
    for (final MapEntry(:key, :value) in current.entries) {
      final previous = _trackedOpenSnapshots[key];
      if (previous == null || !identical(previous, value)) {
        changed.add(key);
      }
    }
    for (final path in _trackedOpenSnapshots.keys) {
      if (!current.containsKey(path)) changed.add(path);
    }
    _trackedOpenSnapshots
      ..clear()
      ..addAll(current);
    if (changed.isNotEmpty) {
      controller.refreshFiles(changed);
    }
  }

  /// Refreshes the Todo Tree now.
  void refresh() {
    final ws = workspace;
    controller.scan(ws.root, roots: ws.roots);
  }

  /// Persists custom [tags] into `settings.json` (and updates scanner/editor).
  void setTags(List<String> tags) {
    config.todoTags = normalizeTodoTags(tags);
  }

  /// Restores default tags in `settings.json`.
  void resetTags() {
    config.resetTodoTags();
  }

  /// Whether [path] (file or directory) is explicitly ignored in Todo Tree.
  bool isPathExcluded(String path, {required bool isDirectory}) =>
      controller.hasExclude(path, isDirectory: isDirectory);

  /// Toggles whether [path] (file or directory) is ignored in Todo Tree.
  void togglePathExcluded(String path, {required bool isDirectory}) {
    controller.toggleExclude(path, isDirectory: isDirectory);
  }

  Object? contextKey(String key) => switch (key) {
    'todoTreeVisible' => visible,
    'todoTreeFocus' => visible && layout.sidebarFocus.hasFocus,
    _ => null,
  };

  @override
  void restoreState(Map<String, Object?> kept) {
    _restoring = true;
    try {
      controller.restore(kept['todoTree']);
    } finally {
      _restoring = false;
    }
    _keptGroupMode = controller.groupMode;
    _keptExcludes = controller.excludes;
  }

  @override
  void saveState(Map<String, Object?> into) {
    final kept = controller.kept;
    if (kept.isNotEmpty) into['todoTree'] = kept;
  }

  @override
  void dispose() {
    controller.removeListener(_onControllerChanged);
    layout.removeListener(_syncVisibility);
    config.removeListener(_syncConfig);
    controller.dispose();
  }
}
