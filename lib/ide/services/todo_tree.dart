import 'dart:async';

import 'package:bao_editor/monaco/flutter/document_snapshot.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../file_service.dart' show IdeHostFiles;
import '../ide_workspace.dart';
import '../search/text_search.dart';
import '../todo_tree/ide_todo_tree_view.dart';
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
/// visibility-driven lazy scanning, and persisted view state.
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
    controller.addListener(_onControllerChanged);
    layout.addListener(_syncVisibility);
    config.addListener(_syncConfig);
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
    watch: (directory) => workspace.watchFolder(directory),
    root: workspace.root,
    roots: workspace.roots,
    tags: config.todoTags,
  );

  final Map<String, DocumentSnapshot> _trackedOpenSnapshots = {};
  TodoGroupMode _keptGroupMode = TodoGroupMode.byFile;
  List<String> _keptExcludes = const [];
  bool _restoring = false;

  bool get visible =>
      layout.sidebarShown && layout.view == IdeSideView.todoTree;

  IdeDocument? _openFileDocument(String path) => workspace.documents
      .where((doc) => doc.isFile && doc.path == path)
      .firstOrNull;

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
  void workspaceChanged() {
    _trackedOpenSnapshots.clear();
    final ws = workspace;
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
