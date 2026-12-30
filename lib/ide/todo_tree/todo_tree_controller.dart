import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../file_service.dart'
    show IdeBinaryFileException, IdeFileNotFoundException;
import '../host_paths.dart';
import '../search/text_search.dart';
import 'todo_tag.dart';

/// How the Todo Tree groups items in the sidebar.
enum TodoGroupMode { byFile, byTag }

/// One Todo comment discovered in a workspace file.
@immutable
class TodoItem {
  const TodoItem({
    required this.path,
    required this.line,
    required this.tagStart,
    required this.tagEnd,
    required this.tag,
    required this.text,
    required this.lineText,
  });

  final String path;

  /// Zero-based line index.
  final int line;

  /// Zero-based inclusive UTF-16 column of the tag start.
  final int tagStart;

  /// Zero-based exclusive UTF-16 column of the tag end.
  final int tagEnd;

  /// Canonical uppercase tag (e.g. `TODO`, `FIXME`).
  final String tag;

  /// Cleaned comment message.
  final String text;

  /// Full line text.
  final String lineText;

  String get basename => hostBasename(path);

  @override
  bool operator ==(Object other) =>
      other is TodoItem &&
      other.path == path &&
      other.line == line &&
      other.tagStart == tagStart &&
      other.tagEnd == tagEnd &&
      other.tag == tag &&
      other.text == text;

  @override
  int get hashCode => Object.hash(path, line, tagStart, tagEnd, tag, text);
}

/// Identifies the selected row in the Todo Tree.
sealed class TodoTreeSelection {
  const TodoTreeSelection();
}

final class TodoTreeGroupSelection extends TodoTreeSelection {
  const TodoTreeGroupSelection(this.groupId);

  final String groupId;

  @override
  bool operator ==(Object other) =>
      other is TodoTreeGroupSelection && other.groupId == groupId;

  @override
  int get hashCode => Object.hash(TodoTreeGroupSelection, groupId);
}

final class TodoTreeItemSelection extends TodoTreeSelection {
  const TodoTreeItemSelection(this.item);

  final TodoItem item;

  @override
  bool operator ==(Object other) =>
      other is TodoTreeItemSelection && other.item == item;

  @override
  int get hashCode => Object.hash(TodoTreeItemSelection, item);
}

/// One row of the flattened Todo Tree list.
sealed class TodoTreeRow {
  const TodoTreeRow();

  TodoTreeSelection get selection;
}

final class TodoTreeGroupRow extends TodoTreeRow {
  const TodoTreeGroupRow({
    required this.id,
    required this.label,
    this.description,
    this.filePath,
    this.tag,
    required this.count,
    required this.expanded,
  });

  final String id;
  final String label;
  final String? description;

  /// Non-null in [TodoGroupMode.byFile].
  final String? filePath;

  /// Non-null in [TodoGroupMode.byTag].
  final String? tag;
  final int count;
  final bool expanded;

  @override
  TodoTreeSelection get selection => TodoTreeGroupSelection(id);
}

final class TodoTreeItemRow extends TodoTreeRow {
  const TodoTreeItemRow({
    required this.groupId,
    required this.item,
    required this.showFile,
  });

  final String groupId;
  final TodoItem item;

  /// True in [TodoGroupMode.byTag] so each child displays its file & line.
  final bool showFile;

  @override
  TodoTreeSelection get selection => TodoTreeItemSelection(item);
}

/// Default build/cache directories excluded in addition to `.gitignore` and
/// [ideDefaultSearchExcludes] (`.git`, `node_modules`, `bower_components`, …).
const String defaultTodoExcludes =
    '**/.dart_tool,**/__pycache__,**/.gradle,**/.venv';

/// Normalizes persisted Todo Tree exclude paths: trims whitespace, converts
/// `\` to `/`, collapses duplicate `/`, strips leading `./`, preserves a
/// single trailing `/` to distinguish directories from files, removes empty
/// entries, and deduplicates while preserving order.
List<String> normalizeTodoExcludes(Iterable<String> raw) {
  final seen = <String>{};
  final normalized = <String>[];
  for (final entry in raw) {
    var path = entry
        .trim()
        .replaceAll(r'\', '/')
        .replaceAll(RegExp(r'/+'), '/');
    while (path.startsWith('./')) {
      path = path.substring(2);
    }
    if (path.isEmpty || path == '/' || path == '.') continue;
    if (seen.add(path)) normalized.add(path);
  }
  return List<String>.unmodifiable(normalized);
}

/// Computes the canonical exclude key for [path] relative to [root]/[roots].
///
/// Directories end with `/` (e.g. `dist/`); files do not (e.g. `src/gen.dart`).
/// In multi-root workspaces, the entry is prefixed with its root folder name
/// (or normalized root path when roots share a basename) so ignoring a path in
/// one root does not affect another root. Returns an empty string when [path]
/// is a workspace root itself.
String todoExcludeKey(
  String path, {
  required bool isDirectory,
  String root = '',
  List<String> roots = const [],
}) {
  if (path.isEmpty) return '';
  final match = _matchWorkspaceRoot(path, root, roots);
  String key;
  if (match != null) {
    if (match.context.equals(match.root, path)) return '';
    final rel = match.context
        .relative(path, from: match.root)
        .replaceAll(r'\', '/');
    if (rel.isEmpty || rel == '.') return '';
    if (roots.length > 1) {
      final prefix = _multiRootPrefix(match.root, roots);
      key = '$prefix/$rel';
    } else {
      key = rel;
    }
  } else {
    final candidates = roots.isNotEmpty ? roots : [root];
    for (final candidate in candidates) {
      if (candidate.isEmpty) continue;
      if (_contextFor(path, candidate).equals(candidate, path)) return '';
    }
    key = capitalDrive(path).replaceAll(r'\', '/');
  }
  key = key.replaceAll(RegExp(r'/+'), '/');
  while (key.endsWith('/') && key.length > 1) {
    key = key.substring(0, key.length - 1);
  }
  if (key.isEmpty || key == '/' || key == '.') return '';
  return isDirectory ? '$key/' : key;
}

final _globMeta = RegExp(r'[*?{},[\]]');

/// Combines [defaultTodoExcludes] with user-ignored workspace entries targeting
/// [targetRoot] into the comma-separated glob string expected by
/// [IdeTextQuery.excludes].
///
/// Entries are emitted as root-anchored `./...` patterns so ignoring `dist/`
/// excludes `dist/**` without touching `distribute/` or `dist.dart`, and
/// ignoring `src/gen.dart` excludes only that exact file. Paths containing glob
/// metacharacters are skipped here and enforced via exact path matching in
/// [isTodoPathExcluded].
String buildTodoSearchExcludes(
  Iterable<String> excludes, {
  String targetRoot = '',
  List<String> roots = const [],
}) {
  final parts = <String>[defaultTodoExcludes];
  final isMultiRoot = roots.length > 1;
  final rootPrefix = isMultiRoot && targetRoot.isNotEmpty
      ? '${_multiRootPrefix(targetRoot, roots)}/'
      : null;

  for (final raw in normalizeTodoExcludes(excludes)) {
    String? relative;
    if (rootPrefix != null) {
      if (!raw.startsWith(rootPrefix)) continue;
      relative = raw.substring(rootPrefix.length);
    } else {
      // Absolute external paths (empty-window open files) are not under a root.
      if (raw.startsWith('/') || isWindowsPath(raw)) continue;
      relative = raw;
    }
    if (relative.endsWith('/')) {
      relative = relative.substring(0, relative.length - 1);
    }
    if (relative.isEmpty || _globMeta.hasMatch(relative)) continue;
    parts.add('./$relative');
  }
  return parts.join(',');
}

/// Returns whether [path] is excluded by [excludes] (plus built-in search and
/// Todo Tree default excludes when [includeDefaults] is true) relative to
/// [root] / [roots].
bool isTodoPathExcluded(
  String path, {
  bool isDirectory = false,
  String root = '',
  List<String> roots = const [],
  Iterable<String> excludes = const [],
  bool includeDefaults = true,
}) {
  final normalized = normalizeTodoExcludes(excludes);
  if (normalized.isNotEmpty) {
    final key = todoExcludeKey(
      path,
      isDirectory: isDirectory,
      root: root,
      roots: roots,
    );
    if (_matchesTodoExcludeEntries(key, normalized, isDirectory: isDirectory)) {
      return true;
    }
  }
  if (!includeDefaults) return false;
  final rel = _relativeToMatchingRoot(path, root, roots);
  return _defaultTodoExcludedGlobs.hasMatch(rel);
}

bool _matchesTodoExcludeEntries(
  String key,
  List<String> excludes, {
  required bool isDirectory,
}) {
  if (key.isEmpty || excludes.isEmpty) return false;
  for (final entry in excludes) {
    if (entry.endsWith('/')) {
      if (key.startsWith(entry)) return true;
    } else {
      if (!isDirectory && key == entry) return true;
    }
  }
  return false;
}

final IdePathGlobs _defaultTodoExcludedGlobs = IdePathGlobs([
  ...ideSearchPathGlobs(defaultTodoExcludes),
  ...ideDefaultSearchExcludes,
]);

p.Context _contextFor(String path, [String other = '']) =>
    isWindowsPath(path) ||
        isWindowsPath(other) ||
        ((path.contains(r'\') || other.contains(r'\')) &&
            !path.startsWith('/') &&
            !other.startsWith('/'))
    ? p.windows
    : p.posix;

({String root, p.Context context})? _matchWorkspaceRoot(
  String path,
  String root,
  List<String> roots,
) {
  final candidates = roots.isNotEmpty ? roots : [root];
  String? bestRoot;
  p.Context? bestContext;
  for (final candidate in candidates) {
    if (candidate.isEmpty) continue;
    final context = _contextFor(path, candidate);
    if (context.isWithin(candidate, path)) {
      if (bestRoot == null || candidate.length > bestRoot.length) {
        bestRoot = candidate;
        bestContext = context;
      }
    }
  }
  if (bestRoot == null || bestContext == null) return null;
  return (root: bestRoot, context: bestContext);
}

String _multiRootPrefix(String targetRoot, List<String> roots) {
  final base = hostBasename(targetRoot);
  var count = 0;
  for (final r in roots) {
    if (hostBasename(r) == base) count++;
  }
  if (count <= 1 && base.isNotEmpty) return base;
  var normalized = capitalDrive(targetRoot).replaceAll(r'\', '/');
  while (normalized.endsWith('/') && normalized.length > 1) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

String _relativeToMatchingRoot(String path, String root, List<String> roots) {
  final match = _matchWorkspaceRoot(path, root, roots);
  if (match != null) {
    return match.context.relative(path, from: match.root).replaceAll(r'\', '/');
  }
  var normalized = path.replaceAll(r'\', '/');
  while (normalized.startsWith('/')) {
    normalized = normalized.substring(1);
  }
  return normalized;
}

/// Scans workspace files for Todo comments, groups and filters results, and
/// keeps them up to date on document edits/saves and filesystem changes.
class TodoTreeController extends ChangeNotifier {
  TodoTreeController({
    this.engine = ideSearchText,
    this.read,
    this.watch,
    String root = '',
    List<String> roots = const [],
    List<String> tags = defaultTodoTags,
    List<String> excludes = const [],
    this.maxResults = 5000,
    this.refreshDebounce = const Duration(milliseconds: 250),
    this.watchDebounce = const Duration(milliseconds: 450),
  }) : _root = root,
       _roots = List<String>.unmodifiable(roots),
       _hasScope = root.isNotEmpty || roots.isNotEmpty,
       _tags = normalizeTodoTags(tags),
       _matcher = TodoCommentMatcher(tags),
       _excludes = normalizeTodoExcludes(excludes);

  final IdeTextSearch engine;

  /// Reads the current text of [path] (preferring open unsaved editor buffers,
  /// falling back to disk) for incremental refresh on edit/save.
  final Future<String> Function(String path)? read;

  /// Watches a directory for external filesystem changes.
  final Stream<void> Function(String directory)? watch;

  /// Maximum raw matches accepted per scan to protect massive repositories.
  final int maxResults;

  final Duration refreshDebounce;
  final Duration watchDebounce;

  List<String> _tags;
  TodoCommentMatcher _matcher;
  List<String> get tags => _tags;

  List<String> _excludes;
  List<String> get excludes => _excludes;

  TodoGroupMode _groupMode = TodoGroupMode.byFile;
  TodoGroupMode get groupMode => _groupMode;
  set groupMode(TodoGroupMode mode) {
    if (_groupMode == mode) return;
    _groupMode = mode;
    _rowsCache = null;
    _changed();
  }

  String _filter = '';
  String get filter => _filter;
  set filter(String value) {
    if (_filter == value) return;
    _filter = value;
    _rowsCache = null;
    _changed();
  }

  String _root;
  List<String> _roots;
  bool _hasScope;
  String get root => _root;
  List<String> get roots => _roots;

  bool _visible = false;
  bool get visible => _visible;

  bool _hasScanned = false;
  bool get hasScanned => _hasScanned;

  bool _scanning = false;
  bool get scanning => _scanning;

  bool _limitHit = false;
  bool get limitHit => _limitHit;

  bool _staleWorkspace = false;
  String? _error;
  String? get error => _error;

  final Map<String, List<TodoItem>> _itemsByFile = {};
  final Set<String> _collapsedByFile = {};
  final Set<String> _collapsedByTag = {};

  TodoTreeSelection? _selected;
  TodoTreeSelection? get selected => _selected;

  List<TodoTreeRow>? _rowsCache;

  StreamSubscription<Object>? _scanSub;
  int _generation = 0;

  final Set<String> _dirtyFiles = {};
  Timer? _fileRefreshTimer;

  final Map<String, StreamSubscription<void>> _watches = {};
  Timer? _watchSetupTimer;
  Timer? _watchRescanTimer;
  bool _disposed = false;

  static const _maxWatchedFolders = 100;

  Set<String> get _collapsed =>
      _groupMode == TodoGroupMode.byFile ? _collapsedByFile : _collapsedByTag;

  int get totalCount =>
      _itemsByFile.values.fold(0, (sum, list) => sum + list.length);

  int get fileCount => _itemsByFile.length;

  /// All items across all files (unfiltered).
  Map<String, List<TodoItem>> get itemsByFile => Map.unmodifiable(_itemsByFile);

  /// Updates the configured tag list; re-scans if already scanned and visible,
  /// or marks stale if hidden.
  void setTags(Iterable<String> rawTags) {
    final next = normalizeTodoTags(rawTags);
    if (listEquals(next, _tags)) return;
    _tags = next;
    _matcher = TodoCommentMatcher(next);
    _rowsCache = null;
    if (_hasScanned) {
      if (_visible) {
        scan(_root, roots: _roots);
      } else {
        _staleWorkspace = true;
      }
    }
    _changed();
  }

  /// Whether [path] is explicitly toggled as ignored in this workspace.
  bool hasExclude(String path, {required bool isDirectory}) {
    final key = _excludeKey(path, isDirectory: isDirectory);
    return key.isNotEmpty && _excludes.contains(key);
  }

  /// Toggles whether [path] (file or directory) is ignored in Todo Tree.
  void toggleExclude(String path, {required bool isDirectory}) {
    setPathExcluded(
      path,
      isDirectory: isDirectory,
      excluded: !hasExclude(path, isDirectory: isDirectory),
    );
  }

  /// Explicitly marks [path] (file or directory) as ignored or included.
  void setPathExcluded(
    String path, {
    required bool isDirectory,
    required bool excluded,
  }) {
    final key = _excludeKey(path, isDirectory: isDirectory);
    if (key.isEmpty) return;
    final next = [..._excludes];
    if (excluded) {
      if (next.contains(key)) return;
      next.add(key);
    } else {
      if (!next.remove(key)) return;
    }
    setExcludes(next);
  }

  /// Replaces the persisted workspace exclude list.
  ///
  /// Immediately drops newly excluded entries from memory. When any exclude is
  /// removed (or when the previous scan was truncated or still running),
  /// triggers a rescan if visible or marks the workspace stale if hidden.
  void setExcludes(Iterable<String> rawExcludes) {
    final next = normalizeTodoExcludes(rawExcludes);
    if (listEquals(next, _excludes)) return;
    final previous = _excludes;
    final removedAny = previous.any((entry) => !next.contains(entry));
    _excludes = next;
    _pruneExcludedItems();
    _rowsCache = null;
    if (_hasScanned) {
      if (removedAny || _limitHit || _scanning) {
        if (_visible) {
          scan(_root, roots: _roots);
          return;
        }
        _staleWorkspace = true;
      } else {
        _scheduleWatchSetup();
      }
    }
    _changed();
  }

  /// Returns the search engine exclude string for [targetRoot].
  String searchExcludesForRoot(String targetRoot) =>
      buildTodoSearchExcludes(_excludes, targetRoot: targetRoot, roots: _roots);

  /// Returns the parent directory of [filePath] if it is a subdirectory inside
  /// the workspace (not a workspace root itself); otherwise null.
  String? parentSubdirectoryOf(String filePath) {
    final match = _matchWorkspaceRoot(filePath, _root, _roots);
    if (match == null) return null;
    final dir = match.context.dirname(filePath);
    if (dir.isEmpty ||
        match.context.equals(dir, match.root) ||
        !match.context.isWithin(match.root, dir)) {
      return null;
    }
    return dir;
  }

  String _excludeKey(String path, {required bool isDirectory}) =>
      todoExcludeKey(
        path,
        isDirectory: isDirectory,
        root: _root,
        roots: _roots,
      );

  void _pruneExcludedItems() {
    for (final path in _itemsByFile.keys.toList()) {
      if (_isExcludedPath(path)) {
        _itemsByFile.remove(path);
        _collapsedByFile.remove(path);
      }
    }
    _dirtyFiles.removeWhere(_isExcludedPath);
    if (_selected case TodoTreeItemSelection(:final item)
        when _isExcludedPath(item.path)) {
      _selected = null;
    } else if (_selected case TodoTreeGroupSelection(:final groupId)
        when _groupMode == TodoGroupMode.byFile && _isExcludedPath(groupId)) {
      _selected = null;
    }
  }

  /// Tracks whether the Todo Tree sidebar is currently visible.
  ///
  /// Lazily triggers the first scan (or catches up on stale filesystem changes)
  /// only when shown.
  void setVisible(bool value) {
    if (_visible == value) return;
    _visible = value;
    if (_visible && _hasScope && (!_hasScanned || _staleWorkspace)) {
      _staleWorkspace = false;
      scan(_root, roots: _roots);
    }
  }

  /// Updates the workspace root(s). When the scope actually changes, cancels
  /// any in-flight scan, clears stale results and watches, and re-scans only
  /// if currently visible.
  void setScope(String root, [List<String> roots = const []]) {
    final normalizedRoots = List<String>.unmodifiable(roots);
    final changed =
        !_hasScope || _root != root || !listEquals(_roots, normalizedRoots);
    _hasScope = true;
    if (!changed) return;
    _root = root;
    _roots = normalizedRoots;
    cancel();
    _clearWatches();
    _dirtyFiles.clear();
    _fileRefreshTimer?.cancel();
    _watchRescanTimer?.cancel();
    _itemsByFile.clear();
    _collapsedByFile.clear();
    _collapsedByTag.clear();
    _selected = null;
    _limitHit = false;
    _error = null;
    _hasScanned = false;
    _staleWorkspace = false;
    _rowsCache = null;
    if (_visible) {
      scan(_root, roots: _roots);
    } else {
      _changed();
    }
  }

  /// Starts a scan only if this scope has not been scanned yet (or went stale).
  void ensureScanned(String root, {List<String> roots = const []}) {
    setScope(root, roots);
    if (!_hasScanned || _staleWorkspace) {
      _staleWorkspace = false;
      scan(_root, roots: _roots);
    }
  }

  /// Cancels any active scan without discarding results gathered so far.
  void cancel() {
    _generation++;
    unawaited(_scanSub?.cancel());
    _scanSub = null;
    if (!_scanning) return;
    _scanning = false;
    _changed();
  }

  /// Scans [root] (or [roots]) now, cancelling any previous in-flight scan.
  void scan(String root, {List<String>? roots}) {
    _hasScope = true;
    if (roots != null) {
      _root = root;
      _roots = List<String>.unmodifiable(roots);
    } else if (_root != root) {
      _root = root;
      _roots = const [];
    }
    _generation++;
    final generation = _generation;
    unawaited(_scanSub?.cancel());
    _scanSub = null;
    _dirtyFiles.clear();
    _fileRefreshTimer?.cancel();
    _watchRescanTimer?.cancel();
    _clearWatches();

    _itemsByFile.clear();
    _limitHit = false;
    _error = null;
    _hasScanned = true;
    _staleWorkspace = false;
    _scanning = true;
    _rowsCache = null;
    _changed();

    final query = IdeTextQuery(
      _matcher.searchPattern,
      isRegExp: true,
      isCaseSensitive: true,
      excludes: searchExcludesForRoot(_root),
      useExcludesAndIgnoreFiles: true,
      maxResults: maxResults,
    );

    final reader = read;
    final pendingQueue = Queue<IdeFileMatches>();
    var activeReads = 0;
    var streamDone = false;
    var totalMatched = 0;
    const maxConcurrentReads = 8;

    void maybeFinish() {
      if (_disposed || generation != _generation) return;
      if (!streamDone || activeReads > 0 || pendingQueue.isNotEmpty) return;
      if (_scanning) {
        _scanning = false;
        _rowsCache = null;
        _scheduleWatchSetup();
        _changed();
      }
    }

    void recordParsed(String path, List<TodoItem> parsed) {
      if (parsed.isEmpty) return;
      final left = maxResults - totalMatched;
      if (left <= 0) {
        _limitHit = true;
        return;
      }
      final kept = parsed.length > left ? parsed.sublist(0, left) : parsed;
      if (parsed.length > left) _limitHit = true;
      _itemsByFile[path] = kept;
      totalMatched += kept.length;
      _rowsCache = null;
      _changed();
    }

    Future<void> pumpQueue() async {
      while (activeReads < maxConcurrentReads &&
          pendingQueue.isNotEmpty &&
          !_disposed &&
          generation == _generation) {
        final entry = pendingQueue.removeFirst();
        if (totalMatched >= maxResults) {
          _limitHit = true;
          pendingQueue.clear();
          break;
        }
        activeReads++;
        unawaited(() async {
          try {
            final text = await reader!(entry.path);
            if (_disposed || generation != _generation) return;
            final left = maxResults - totalMatched;
            if (left <= 0) {
              _limitHit = true;
              return;
            }
            final matches = _matcher.matchText(text, maxMatches: left + 1);
            final parsed = [
              for (final m in matches)
                TodoItem(
                  path: entry.path,
                  line: m.line,
                  tagStart: m.tagStart,
                  tagEnd: m.tagEnd,
                  tag: m.tag,
                  text: m.text,
                  lineText: m.lineText,
                ),
            ];
            recordParsed(entry.path, parsed);
          } on IdeFileNotFoundException {
            // File disappeared before verification read.
          } on IdeBinaryFileException {
            // Binary file skipped.
          } catch (_) {
            if (_disposed || generation != _generation) return;
            recordParsed(
              entry.path,
              _parseSearchMatches(entry.path, entry.matches),
            );
          } finally {
            activeReads--;
            if (!_disposed && generation == _generation) {
              if (pendingQueue.isNotEmpty) {
                unawaited(pumpQueue());
              } else {
                maybeFinish();
              }
            }
          }
        }());
      }
      maybeFinish();
    }

    _scanSub = engine(_root, query).listen(
      (event) {
        if (_disposed || generation != _generation) return;
        switch (event) {
          case IdeFileMatches(:final path, :final matches):
            if (_isExcludedPath(path)) break;
            if (reader != null) {
              pendingQueue.add(IdeFileMatches(path, matches));
              unawaited(pumpQueue());
            } else {
              recordParsed(path, _parseSearchMatches(path, matches));
            }
          case IdeTextSearchComplete(:final limitHit):
            _limitHit = _limitHit || limitHit;
            streamDone = true;
            maybeFinish();
        }
      },
      onError: (Object error) {
        if (_disposed || generation != _generation) return;
        pendingQueue.clear();
        _error = '$error';
        _scanning = false;
        _changed();
      },
      onDone: () {
        if (_disposed || generation != _generation) return;
        streamDone = true;
        maybeFinish();
      },
    );
  }

  List<TodoItem> _parseSearchMatches(
    String path,
    List<IdeTextMatch> rawMatches,
  ) {
    final seenLines = <int>{};
    final items = <TodoItem>[];
    for (final raw in rawMatches) {
      if (!seenLines.add(raw.line)) continue;
      final found = _matcher.matchLine(raw.text, raw.line);
      for (final m in found) {
        items.add(
          TodoItem(
            path: path,
            line: m.line,
            tagStart: m.tagStart,
            tagEnd: m.tagEnd,
            tag: m.tag,
            text: m.text,
            lineText: m.lineText,
          ),
        );
      }
    }
    return items;
  }

  /// Incrementally refreshes [paths] after edits or saves, debounced.
  ///
  /// Adds files that newly gained todo comments, updates changed files, and
  /// removes files whose todo comments were all deleted.
  void refreshFiles(Iterable<String> paths) {
    if (_disposed || !_hasScanned || read == null) return;
    if (!_visible) {
      _staleWorkspace = true;
      return;
    }
    final before = _dirtyFiles.length;
    for (final path in paths) {
      if (path.isEmpty) continue;
      if (_isExcludedPath(path) && !_itemsByFile.containsKey(path)) continue;
      _dirtyFiles.add(path);
    }
    if (_dirtyFiles.length == before) return;
    _fileRefreshTimer?.cancel();
    _fileRefreshTimer = Timer(
      refreshDebounce,
      () => unawaited(_flushDirtyFiles()),
    );
  }

  Future<void> _flushDirtyFiles() async {
    final read = this.read;
    if (read == null || _disposed || !_hasScanned) return;
    final generation = _generation;
    final paths = [..._dirtyFiles];
    _dirtyFiles.clear();
    var changed = false;

    for (final path in paths) {
      if (_isExcludedPath(path)) {
        if (_itemsByFile.remove(path) != null) changed = true;
        continue;
      }
      List<TodoItem> updated;
      try {
        final text = await read(path);
        final matches = _matcher.matchText(text, maxMatches: maxResults);
        updated = [
          for (final m in matches)
            TodoItem(
              path: path,
              line: m.line,
              tagStart: m.tagStart,
              tagEnd: m.tagEnd,
              tag: m.tag,
              text: m.text,
              lineText: m.lineText,
            ),
        ];
      } on IdeFileNotFoundException {
        updated = const [];
      } on IdeBinaryFileException {
        updated = const [];
      } catch (_) {
        continue;
      }
      if (_disposed || generation != _generation) return;

      final existing = _itemsByFile[path];
      if (updated.isEmpty) {
        if (existing != null) {
          _itemsByFile.remove(path);
          changed = true;
        }
      } else if (existing == null || !listEquals(existing, updated)) {
        _itemsByFile[path] = updated;
        changed = true;
      }
    }

    if (changed) {
      _rowsCache = null;
      _scheduleWatchSetup();
      _changed();
    }
  }

  /// Whether [path] is excluded by default rules or user-ignored files/folders.
  bool isExcludedPath(String path, {bool isDirectory = false}) =>
      _isExcludedPath(path, isDirectory: isDirectory);

  bool _isExcludedPath(String path, {bool isDirectory = false}) {
    if (_excludes.isNotEmpty) {
      final key = _excludeKey(path, isDirectory: isDirectory);
      if (_matchesTodoExcludeEntries(
        key,
        _excludes,
        isDirectory: isDirectory,
      )) {
        return true;
      }
    }
    final relative = _relativeToMatchingRoot(path, _root, _roots);
    return _defaultTodoExcludedGlobs.hasMatch(relative);
  }

  void _scheduleWatchSetup() {
    if (watch == null || _disposed) return;
    _watchSetupTimer?.cancel();
    _watchSetupTimer = Timer(const Duration(milliseconds: 250), _syncWatches);
  }

  void _syncWatches() {
    final watch = this.watch;
    if (watch == null || _disposed) return;
    final desired = <String>{};
    for (final root in _roots.isNotEmpty ? _roots : [_root]) {
      if (root.isNotEmpty && desired.length < _maxWatchedFolders) {
        desired.add(root);
      }
    }
    for (final path in _itemsByFile.keys) {
      if (desired.length >= _maxWatchedFolders) break;
      final dir = _dirname(path);
      if (dir.isNotEmpty) desired.add(dir);
    }
    for (final dir in _watches.keys.toList()) {
      if (!desired.contains(dir)) {
        unawaited(_watches.remove(dir)!.cancel());
      }
    }
    for (final dir in desired) {
      _watches[dir] ??= watch(dir)
          .listen((_) => _onWatchedDirectoryChanged(), onError: (Object _) {});
    }
  }

  void _onWatchedDirectoryChanged() {
    if (_disposed || !_hasScanned) return;
    if (!_visible) {
      _staleWorkspace = true;
      return;
    }
    if (_scanning) return;
    _watchRescanTimer?.cancel();
    _watchRescanTimer = Timer(watchDebounce, () {
      if (_disposed || !_visible) return;
      scan(_root, roots: _roots);
    });
  }

  void _clearWatches() {
    _watchSetupTimer?.cancel();
    _watchSetupTimer = null;
    for (final sub in _watches.values) {
      unawaited(sub.cancel());
    }
    _watches.clear();
  }

  /// Flattened visible rows for the current [groupMode], [filter], and
  /// collapsed group set.
  List<TodoTreeRow> get rows {
    final cached = _rowsCache;
    if (cached != null) return cached;
    return _rowsCache = _buildRows();
  }

  /// Number of items visible after applying [filter].
  int get visibleItemCount {
    var count = 0;
    for (final row in rows) {
      if (row is TodoTreeGroupRow) count += row.count;
    }
    return count;
  }

  /// Number of groups visible after applying [filter].
  int get visibleGroupCount {
    var count = 0;
    for (final row in rows) {
      if (row is TodoTreeGroupRow) count++;
    }
    return count;
  }

  bool get anyExpanded =>
      rows.any((row) => row is TodoTreeGroupRow && row.expanded);

  int get selectedIndex {
    final sel = _selected;
    if (sel == null) return -1;
    final list = rows;
    for (var i = 0; i < list.length; i++) {
      if (list[i].selection == sel) return i;
    }
    return -1;
  }

  void select(TodoTreeRow? row) {
    final next = row?.selection;
    if (_selected == next) return;
    _selected = next;
    _changed();
  }

  void toggleGroup(String groupId) {
    final collapsed = _collapsed;
    if (!collapsed.remove(groupId)) collapsed.add(groupId);
    _rowsCache = null;
    _changed();
  }

  void collapseAll() {
    final collapsed = _collapsed;
    for (final row in rows) {
      if (row is TodoTreeGroupRow) collapsed.add(row.id);
    }
    if (_selected case TodoTreeItemSelection(:final item)) {
      _selected = TodoTreeGroupSelection(
        _groupMode == TodoGroupMode.byFile ? item.path : item.tag,
      );
    }
    _rowsCache = null;
    _changed();
  }

  void expandAll() {
    _collapsed.clear();
    _rowsCache = null;
    _changed();
  }

  void toggleCollapseAll() => anyExpanded ? collapseAll() : expandAll();

  List<TodoTreeRow> _buildRows() {
    final needle = _filter.trim().toLowerCase();
    bool matchesFilter(TodoItem item) {
      if (needle.isEmpty) return true;
      return item.tag.toLowerCase().contains(needle) ||
          item.text.toLowerCase().contains(needle) ||
          item.path.toLowerCase().contains(needle);
    }

    final result = <TodoTreeRow>[];
    if (_groupMode == TodoGroupMode.byFile) {
      final sortedPaths = _itemsByFile.keys.toList()..sort(_comparePaths);
      for (final path in sortedPaths) {
        final items = [
          for (final item in _itemsByFile[path]!)
            if (matchesFilter(item)) item,
        ];
        if (items.isEmpty) continue;
        final expanded = !_collapsedByFile.contains(path);
        result.add(
          TodoTreeGroupRow(
            id: path,
            label: hostBasename(path),
            description: relativeFolderOf(path),
            filePath: path,
            count: items.length,
            expanded: expanded,
          ),
        );
        if (expanded) {
          for (final item in items) {
            result.add(
              TodoTreeItemRow(groupId: path, item: item, showFile: false),
            );
          }
        }
      }
      return result;
    }

    // Group by tag, preserving configured tag order.
    final grouped = <String, List<TodoItem>>{};
    final sortedPaths = _itemsByFile.keys.toList()..sort(_comparePaths);
    for (final path in sortedPaths) {
      for (final item in _itemsByFile[path]!) {
        if (!matchesFilter(item)) continue;
        (grouped[item.tag] ??= []).add(item);
      }
    }
    final orderedTags = [
      for (final tag in _tags)
        if (grouped.containsKey(tag)) tag,
      for (final tag in grouped.keys)
        if (!_tags.contains(tag)) tag,
    ];
    for (final tag in orderedTags) {
      final items = grouped[tag]!;
      final expanded = !_collapsedByTag.contains(tag);
      result.add(
        TodoTreeGroupRow(
          id: tag,
          label: tag,
          tag: tag,
          count: items.length,
          expanded: expanded,
        ),
      );
      if (expanded) {
        for (final item in items) {
          result.add(TodoTreeItemRow(groupId: tag, item: item, showFile: true));
        }
      }
    }
    return result;
  }

  /// Human-readable relative folder of [filePath], or null if directly in root.
  String? relativeFolderOf(String filePath) {
    final rel = relativeFileOf(filePath);
    final dir = _dirname(rel);
    if (dir.isEmpty || dir == '.' || dir == rel) return null;
    return dir;
  }

  /// Relative path of [filePath] against the matching workspace root.
  String relativeFileOf(String filePath) {
    final context = _pathContext(filePath);
    final candidates = _roots.isNotEmpty ? _roots : [_root];
    for (final root in candidates) {
      if (root.isEmpty) continue;
      if (context.isWithin(root, filePath)) {
        final rel = context.relative(filePath, from: root);
        return _roots.length > 1 ? '${hostBasename(root)}/$rel' : rel;
      }
    }
    return filePath;
  }

  /// Serializable state kept across runs in workspace view state.
  Map<String, Object?> get kept => {
    if (_groupMode != TodoGroupMode.byFile) 'groupMode': _groupMode.name,
    if (_excludes.isNotEmpty) 'excludes': _excludes,
  };

  void restore(Object? state) {
    final map = state is Map ? state : null;
    var changed = false;
    if (map?['groupMode'] case final String name) {
      final nextMode = TodoGroupMode.values.asNameMap()[name] ?? _groupMode;
      if (nextMode != _groupMode) {
        _groupMode = nextMode;
        _rowsCache = null;
        changed = true;
      }
    }
    final restoredExcludes = switch (map?['excludes']) {
      final List<Object?> raw => normalizeTodoExcludes([
        for (final entry in raw)
          if (entry is String) entry,
      ]),
      _ => const <String>[],
    };
    if (!listEquals(restoredExcludes, _excludes)) {
      _excludes = restoredExcludes;
      _pruneExcludedItems();
      _rowsCache = null;
      changed = true;
      if (_hasScanned) {
        if (_visible) {
          scan(_root, roots: _roots);
          return;
        }
        _staleWorkspace = true;
      }
    }
    if (changed) _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  static p.Context _pathContext(String path) => _contextFor(path);

  static String _dirname(String path) => _pathContext(path).dirname(path);

  static int _comparePaths(String a, String b) =>
      a.toLowerCase().compareTo(b.toLowerCase());

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    unawaited(_scanSub?.cancel());
    _scanSub = null;
    _fileRefreshTimer?.cancel();
    _watchRescanTimer?.cancel();
    _clearWatches();
    super.dispose();
  }
}
