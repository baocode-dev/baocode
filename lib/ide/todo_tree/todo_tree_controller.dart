import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../file_service.dart'
    show IdeBinaryFileException, IdeFileNotFoundException;
import '../host_paths.dart';
import '../search/text_search.dart';
import 'todo_local.dart';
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

  /// Single-line display summary capped for fast sidebar layout.
  String get displaySummary {
    final raw = text.isEmpty ? lineText.trim() : text;
    if (raw.length <= 240) return raw;
    return '${raw.substring(0, 240)}…';
  }

  /// Bounded hover tooltip avoiding expensive layout on very long lines.
  String get tooltipText {
    final trimmed = lineText.trim();
    final preview = trimmed.length <= 300
        ? trimmed
        : '${trimmed.substring(0, 300)}…';
    return '$basename:${line + 1}  $preview';
  }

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

/// Virtualized prefix-sum flat list over grouped Todo rows (modeled after
/// `IdeSearchRowList`).
///
/// Stores one slice per visible group instead of allocating one row object per
/// Todo item, keeping build cost O(groups), random access O(log groups), and
/// selection/group lookup O(1) even with 10,000+ items.
class TodoTreeRowList extends ListBase<TodoTreeRow> {
  TodoTreeRowList._(
    this._slices,
    this._groupRows,
    this._sliceById, {
    required this.length,
    required this.visibleItemCount,
    required this.visibleGroupCount,
    required this.anyExpanded,
    required this.groupMode,
  });

  static final TodoTreeRowList empty = TodoTreeRowList._(
    const [],
    const {},
    const {},
    length: 0,
    visibleItemCount: 0,
    visibleGroupCount: 0,
    anyExpanded: false,
    groupMode: TodoGroupMode.byFile,
  );

  factory TodoTreeRowList._fromGroups(
    List<_TodoGroupData> groups,
    Set<String> collapsed, {
    required TodoGroupMode groupMode,
  }) {
    if (groups.isEmpty) return empty;
    final slices = <_GroupSlice>[];
    final groupRows = <String, int>{};
    final sliceById = <String, _GroupSlice>{};
    var row = 0;
    var itemCount = 0;
    var anyExpanded = false;
    for (final group in groups) {
      final expanded = !collapsed.contains(group.id);
      if (expanded) anyExpanded = true;
      final slice = _GroupSlice(
        startRow: row,
        group: group,
        expanded: expanded,
      );
      slices.add(slice);
      groupRows[group.id] = row;
      sliceById[group.id] = slice;
      itemCount += group.items.length;
      row += expanded ? 1 + group.items.length : 1;
    }
    return TodoTreeRowList._(
      slices,
      groupRows,
      sliceById,
      length: row,
      visibleItemCount: itemCount,
      visibleGroupCount: groups.length,
      anyExpanded: anyExpanded,
      groupMode: groupMode,
    );
  }

  final List<_GroupSlice> _slices;
  final Map<String, int> _groupRows;
  final Map<String, _GroupSlice> _sliceById;

  @override
  final int length;
  final int visibleItemCount;
  final int visibleGroupCount;
  final bool anyExpanded;
  final TodoGroupMode groupMode;

  @override
  set length(int newLength) =>
      throw UnsupportedError('TodoTreeRowList is unmodifiable');

  @override
  void operator []=(int index, TodoTreeRow value) =>
      throw UnsupportedError('TodoTreeRowList is unmodifiable');

  /// All visible group ids in display order without materializing child rows.
  Iterable<String> get groupIds => _slices.map((s) => s.group.id);

  /// Row index of [groupId] in O(1), or -1 if hidden.
  int indexOfGroup(String groupId) => _groupRows[groupId] ?? -1;

  /// Row index of [selection] in O(1) for groups and O(group size) for items.
  int indexOfSelection(TodoTreeSelection? selection) {
    switch (selection) {
      case null:
        return -1;
      case TodoTreeGroupSelection(:final groupId):
        return _groupRows[groupId] ?? -1;
      case TodoTreeItemSelection(:final item):
        final groupId = groupMode == TodoGroupMode.byFile
            ? item.path
            : item.tag;
        final slice = _sliceById[groupId];
        if (slice == null || !slice.expanded) return -1;
        final items = slice.group.items;
        for (var i = 0; i < items.length; i++) {
          if (items[i] == item) return slice.startRow + 1 + i;
        }
        return -1;
    }
  }

  @override
  TodoTreeRow operator [](int index) {
    RangeError.checkValidIndex(index, this, 'index', length);
    var low = 0;
    var high = _slices.length - 1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (_slices[mid].startRow <= index) {
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    final slice = _slices[high];
    final offset = index - slice.startRow;
    if (offset == 0) {
      final g = slice.group;
      return TodoTreeGroupRow(
        id: g.id,
        label: g.label,
        description: g.description,
        filePath: g.filePath,
        tag: g.tag,
        count: g.items.length,
        expanded: slice.expanded,
      );
    }
    return TodoTreeItemRow(
      groupId: slice.group.id,
      item: slice.group.items[offset - 1],
      showFile: groupMode == TodoGroupMode.byTag,
    );
  }
}

class _TodoGroupData {
  const _TodoGroupData({
    required this.id,
    required this.label,
    this.description,
    this.filePath,
    this.tag,
    required this.items,
  });

  final String id;
  final String label;
  final String? description;
  final String? filePath;
  final String? tag;
  final List<TodoItem> items;
}

class _GroupSlice {
  const _GroupSlice({
    required this.startRow,
    required this.group,
    required this.expanded,
  });

  final int startRow;
  final _TodoGroupData group;
  final bool expanded;
}

/// Cached per-file metadata so sorting, filtering, and row construction never
/// re-run `p.relative` / `.toLowerCase()` per build frame.
class _FileMeta {
  _FileMeta({
    required this.path,
    required this.basename,
    required this.relativeFile,
    required this.relativeFolder,
  }) : pathLower = path.toLowerCase();

  final String path;
  final String pathLower;
  final String basename;
  final String relativeFile;
  final String? relativeFolder;
}

/// Normalized root prefix for fast path stripping without calling `p.relative`
/// on every search result (adapted from `IdeSearchTree._RootSpec`).
class _TodoRootSpec {
  _TodoRootSpec(this.path, this.multiRootPrefix)
    : isWindows = isWindowsPath(path),
      normalized = _trimTrailingSep(path),
      basename = hostBasename(_trimTrailingSep(path)) {
    normalizedLower = isWindows ? normalized.toLowerCase() : normalized;
    endsWithSep =
        normalized.isNotEmpty &&
        _isSep(normalized.codeUnitAt(normalized.length - 1));
  }

  final String path;
  final String multiRootPrefix;
  final bool isWindows;
  final String normalized;
  final String basename;
  late final String normalizedLower;
  late final bool endsWithSep;

  bool equalsPath(String candidate) {
    final trimmed = _trimTrailingSep(candidate);
    return isWindows
        ? trimmed.toLowerCase() == normalizedLower
        : trimmed == normalized;
  }

  String? relativeOf(String filePath) {
    final prefixLen = normalized.length;
    if (prefixLen == 0 || filePath.length <= prefixLen) return null;
    if (isWindows) {
      if (filePath.substring(0, prefixLen).toLowerCase() != normalizedLower) {
        return null;
      }
    } else {
      if (!filePath.startsWith(normalized)) return null;
    }
    if (endsWithSep) {
      return filePath.substring(prefixLen);
    }
    if (!_isSep(filePath.codeUnitAt(prefixLen))) return null;
    if (filePath.length == prefixLen + 1) return null;
    return filePath.substring(prefixLen + 1);
  }

  static bool _isSep(int codeUnit) => codeUnit == 0x2F || codeUnit == 0x5C;

  static String _trimTrailingSep(String path) {
    if (path.isEmpty) return path;
    var end = path.length;
    while (end > 1 && _isSep(path.codeUnitAt(end - 1))) {
      if (end == 3 && path.codeUnitAt(1) == 0x3A) break;
      end--;
    }
    return end == path.length ? path : path.substring(0, end);
  }
}

/// File extensions whose syntax never supports `/* ... */`, `<!-- ... -->`,
/// `""" ... """`, or `''' ... '''` multiline block comments. Bare-line matches
/// (e.g. YAML `note: foo`) in these formats skip secondary file verification.
const Set<String> _noBlockCommentExtensions = {
  '.json',
  '.yaml',
  '.yml',
  '.ini',
  '.cfg',
  '.conf',
  '.env',
  '.csv',
  '.tsv',
  '.lock',
  '.log',
  '.properties',
  '.gitignore',
  '.sh',
  '.bash',
  '.zsh',
  '.fish',
};

bool _isBlockCommentImpossibleExtension(String path) {
  final dot = path.lastIndexOf('.');
  if (dot < 0) return false;
  final slash = math.max(path.lastIndexOf('/'), path.lastIndexOf(r'\'));
  if (dot <= slash) return false;
  return _noBlockCommentExtensions.contains(path.substring(dot).toLowerCase());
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

/// Callback that verifies a batch of files for multiline block-comment Todo
/// tags off the UI isolate without polluting `LocalFiles._snapshots`.
typedef TodoBatchVerifier =
    Future<Map<String, TodoLocalVerifyResult>?> Function(
      List<String> paths, {
      required List<String> tags,
      required int maxMatchesPerFile,
      required int maxBytes,
    });

/// Callback that scans a batch of files off the UI isolate in a single isolate
/// run during incremental refresh.
typedef TodoBatchScanner = Future<Map<String, TodoLocalVerifyResult>?> Function(
  List<String> paths, {
  required List<String> tags,
  required int maxMatchesPerFile,
  required int maxBytes,
});

/// Callback that scans one file off the UI isolate during incremental refresh.
typedef TodoFileScanner = Future<TodoLocalVerifyResult?> Function(
  String path, {
  required List<String> tags,
  required int maxMatches,
  required int maxBytes,
});

/// Lists direct non-recursive entries of [directory] for incremental watch
/// updates without re-scanning the entire workspace.
typedef TodoDirectoryLister =
    Future<({bool exists, List<TodoDirEntry> entries})?> Function(
      String directory,
    );

/// Scans workspace files for Todo comments, groups and filters results, and
/// keeps them up to date on document edits/saves and filesystem changes.
class TodoTreeController extends ChangeNotifier {
  TodoTreeController({
    this.engine = ideSearchText,
    this.read,
    this.verifyFiles,
    this.scanFiles,
    this.scanFile,
    this.listDirectory,
    this.statFile,
    this.watch,
    String root = '',
    List<String> roots = const [],
    List<String> tags = defaultTodoTags,
    List<String> excludes = const [],
    this.maxResults = 5000,
    this.refreshDebounce = const Duration(milliseconds: 250),
    this.watchDebounce = const Duration(milliseconds: 450),
    this.streamFlushInterval = const Duration(milliseconds: 100),
    this.maxVerifyFileBytes = 1024 * 1024,
    int maxVerifyFilesPerScan = 512,
    int maxWatchedFolders = 64,
    this.maxIncrementalRefreshFiles = 40,
    this.maxIncrementalWatchDirs = 8,
    int maxConcurrentReads = 8,
  }) : _root = root,
       _roots = List<String>.unmodifiable(roots),
       _hasScope = root.isNotEmpty || roots.isNotEmpty,
       _tags = normalizeTodoTags(tags),
       _matcher = TodoCommentMatcher(tags),
       _excludes = normalizeTodoExcludes(excludes),
       _maxVerifyFilesPerScan = math.max(1, maxVerifyFilesPerScan),
       _maxWatchedFolders = math.max(1, maxWatchedFolders),
       _maxConcurrentReads = math.max(1, maxConcurrentReads) {
    _rebuildRootSpecs();
  }

  final IdeTextSearch engine;

  /// Reads the current text of [path] (preferring open unsaved editor buffers,
  /// falling back to disk) for incremental refresh on edit/save.
  final Future<String> Function(String path)? read;

  /// Optional off-isolate batch verifier for files that may contain multiline
  /// block comments or docstrings during workspace scans.
  final TodoBatchVerifier? verifyFiles;

  /// Optional off-isolate batch scanner for incremental multi-file refreshes.
  final TodoBatchScanner? scanFiles;

  /// Optional off-isolate single-file scanner for incremental watch/edit
  /// updates without touching `LocalFiles._snapshots`.
  final TodoFileScanner? scanFile;

  /// Optional non-recursive directory lister used to convert directory watch
  /// events into targeted single-file incremental updates instead of full
  /// workspace rescans.
  final TodoDirectoryLister? listDirectory;

  /// Optional lightweight version token (e.g. `fileStamp`) used to skip
  /// unchanged files during directory watch incremental checks.
  final Future<Object?> Function(String path)? statFile;

  /// Watches a directory for external filesystem changes.
  final Stream<void> Function(String directory)? watch;

  /// Maximum verified matches accepted per scan to protect massive workspaces.
  final int maxResults;

  final Duration refreshDebounce;
  final Duration watchDebounce;

  /// Coalescing window for streaming scan notifications so large repositories
  /// never spam `notifyListeners()` on every incoming file.
  final Duration streamFlushInterval;

  /// Hard per-file byte limit for secondary full-file reads / verification.
  final int maxVerifyFileBytes;

  /// Upper bound on secondary file verifications per scan so noisy workspaces
  /// (e.g. thousands of files with bare `note:`) cannot stall scanning or SSH.
  int _maxVerifyFilesPerScan;
  int get maxVerifyFilesPerScan => _maxVerifyFilesPerScan;

  /// Maximum directories watched simultaneously while the sidebar is visible.
  int _maxWatchedFolders;
  int get maxWatchedFolders => _maxWatchedFolders;

  /// Maximum dirty files refreshed incrementally before coalescing into a
  /// single background workspace rescan.
  final int maxIncrementalRefreshFiles;

  /// Maximum simultaneously changed watched directories handled incrementally
  /// before coalescing into a single workspace rescan.
  final int maxIncrementalWatchDirs;

  /// Maximum concurrent single-file reads when using [read] fallback.
  int _maxConcurrentReads;
  int get maxConcurrentReads => _maxConcurrentReads;

  /// Updates scan/watch throttling limits dynamically (e.g. when switching a
  /// reused workbench controller between local and remote SSH workspaces).
  void updateLimits({
    int? maxVerifyFilesPerScan,
    int? maxWatchedFolders,
    int? maxConcurrentReads,
  }) {
    if (maxVerifyFilesPerScan != null && maxVerifyFilesPerScan > 0) {
      _maxVerifyFilesPerScan = maxVerifyFilesPerScan;
    }
    var watchLimitShrank = false;
    if (maxWatchedFolders != null && maxWatchedFolders > 0) {
      if (maxWatchedFolders < _maxWatchedFolders) watchLimitShrank = true;
      _maxWatchedFolders = maxWatchedFolders;
    }
    if (maxConcurrentReads != null && maxConcurrentReads > 0) {
      _maxConcurrentReads = maxConcurrentReads;
    }
    if (watchLimitShrank &&
        _visible &&
        !_disposed &&
        _watches.length > _maxWatchedFolders) {
      _syncWatches();
    }
  }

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
    _invalidateFilterCache();
    _changed();
  }

  String _filter = '';
  String get filter => _filter;
  set filter(String value) {
    if (_filter == value) return;
    _filter = value;
    _invalidateFilterCache(keepNarrowingBase: true);
    _changed();
  }

  String _root;
  List<String> _roots;
  bool _hasScope;
  List<_TodoRootSpec> _rootSpecs = const [];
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
  final Map<String, _FileMeta> _metaByFile = {};
  final Map<String, List<String>> _textLowerByFile = {};
  int _totalCount = 0;

  List<String> _sortedPaths = const [];
  bool _sortedDirty = false;

  // Orthogonal caches:
  // 1) Filtered & grouped data (only rebuilt on data / filter / groupMode / tags change).
  // 2) Prefix-sum virtualized row list (O(groups) rebuild on collapse/expand).
  List<_TodoGroupData>? _filteredGroupsCache;
  String _filteredNeedle = '';
  TodoGroupMode? _filteredMode;
  List<String>? _lastNarrowPaths;
  Map<String, List<TodoItem>>? _lastNarrowItems;
  String _lastNarrowNeedle = '';

  TodoTreeRowList? _rowsCache;

  final Set<String> _collapsedByFile = {};
  final Set<String> _collapsedByTag = {};

  TodoTreeSelection? _selected;
  TodoTreeSelection? get selected => _selected;

  StreamSubscription<Object>? _scanSub;
  Timer? _streamFlushTimer;
  Timer? _verifyCoalesceTimer;
  bool _streamDirty = false;
  int _generation = 0;
  DateTime? _lastScanStartedAt;

  final Set<String> _dirtyFiles = {};
  Timer? _fileRefreshTimer;

  final Map<String, StreamSubscription<void>> _watches = {};
  final Map<String, Set<String>> _knownSubdirs = {};
  final Map<String, Set<String>> _knownFiles = {};
  final Map<String, Object?> _fileStamps = {};
  final Set<String> _dirtyWatchDirs = {};
  final Set<String> _hiddenWatchedDirs = {};
  bool _watchesPausedWhileHidden = false;
  Timer? _watchSetupTimer;
  Timer? _watchRescanTimer;
  bool _disposed = false;

  Set<String> get _collapsed =>
      _groupMode == TodoGroupMode.byFile ? _collapsedByFile : _collapsedByTag;

  /// Total unfiltered Todo item count in O(1).
  int get totalCount => _totalCount;

  /// Total unfiltered file count in O(1).
  int get fileCount => _itemsByFile.length;

  /// All items across all files (unfiltered).
  Map<String, List<TodoItem>> get itemsByFile => Map.unmodifiable(_itemsByFile);

  void _rebuildRootSpecs() {
    final candidates = _roots.isNotEmpty
        ? _roots
        : (_root.isNotEmpty ? [_root] : const <String>[]);
    if (candidates.isEmpty) {
      _rootSpecs = const [];
      return;
    }
    final specs = [
      for (final r in candidates)
        if (r.isNotEmpty)
          _TodoRootSpec(
            r,
            _roots.length > 1 ? _multiRootPrefix(r, _roots) : '',
          ),
    ]..sort((a, b) => b.normalized.length.compareTo(a.normalized.length));
    _rootSpecs = specs;
  }

  void _invalidateDataCache() {
    _sortedDirty = true;
    _filteredGroupsCache = null;
    _lastNarrowPaths = null;
    _lastNarrowItems = null;
    _lastNarrowNeedle = '';
    _rowsCache = null;
  }

  void _invalidateFilterCache({bool keepNarrowingBase = false}) {
    _filteredGroupsCache = null;
    _rowsCache = null;
    if (!keepNarrowingBase) {
      _lastNarrowPaths = null;
      _lastNarrowItems = null;
      _lastNarrowNeedle = '';
    }
  }

  void _putFileItems(String path, List<TodoItem> items) {
    final prev = _itemsByFile[path];
    if (items.isEmpty) {
      if (prev != null) {
        _totalCount -= prev.length;
        _itemsByFile.remove(path);
        _metaByFile.remove(path);
        _textLowerByFile.remove(path);
        _sortedDirty = true;
      }
      return;
    }
    if (prev == null) {
      _totalCount += items.length;
      _sortedDirty = true;
    } else {
      _totalCount += items.length - prev.length;
    }
    _itemsByFile[path] = items;
    _metaByFile[path] ??= _buildFileMeta(path);
    _textLowerByFile.remove(path);
    _filteredGroupsCache = null;
    _lastNarrowPaths = null;
    _lastNarrowItems = null;
    _lastNarrowNeedle = '';
    _rowsCache = null;
  }

  void _removeFileItems(String path) {
    final prev = _itemsByFile.remove(path);
    if (prev != null) {
      _totalCount -= prev.length;
      _metaByFile.remove(path);
      _textLowerByFile.remove(path);
      _collapsedByFile.remove(path);
      _fileStamps.remove(path);
      _invalidateDataCache();
    }
  }

  void _clearAllItems() {
    _itemsByFile.clear();
    _metaByFile.clear();
    _textLowerByFile.clear();
    _totalCount = 0;
    _sortedPaths = const [];
    _sortedDirty = false;
    _invalidateDataCache();
  }

  _FileMeta _buildFileMeta(String path) {
    final rel = relativeFileOf(path);
    final dir = _dirname(rel);
    final folder = (dir.isEmpty || dir == '.' || dir == rel) ? null : dir;
    return _FileMeta(
      path: path,
      basename: hostBasename(path),
      relativeFile: rel,
      relativeFolder: folder,
    );
  }

  /// Updates the configured tag list; re-scans if already scanned and visible,
  /// or marks stale if hidden.
  void setTags(Iterable<String> rawTags) {
    final next = normalizeTodoTags(rawTags);
    if (listEquals(next, _tags)) return;
    _tags = next;
    _matcher = TodoCommentMatcher(next);
    _invalidateFilterCache();
    if (_hasScanned) {
      if (_visible) {
        scan(_root, roots: _roots);
        return;
      }
      _staleWorkspace = true;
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
    _invalidateDataCache();
    if (_hasScanned) {
      if (removedAny || _limitHit || _scanning) {
        if (_visible) {
          scan(_root, roots: _roots);
          return;
        }
        _staleWorkspace = true;
      } else if (_visible) {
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

  String _excludeKey(String path, {required bool isDirectory}) {
    if (path.isEmpty) return '';
    for (final spec in _rootSpecs) {
      if (spec.equalsPath(path)) return '';
      final relRaw = spec.relativeOf(path);
      if (relRaw != null) {
        var key = relRaw.replaceAll(r'\', '/').replaceAll(RegExp(r'/+'), '/');
        while (key.endsWith('/') && key.length > 1) {
          key = key.substring(0, key.length - 1);
        }
        if (key.isEmpty || key == '/' || key == '.') return '';
        if (spec.multiRootPrefix.isNotEmpty) {
          key = '${spec.multiRootPrefix}/$key';
        }
        return isDirectory ? '$key/' : key;
      }
    }
    return todoExcludeKey(
      path,
      isDirectory: isDirectory,
      root: _root,
      roots: _roots,
    );
  }

  void _pruneExcludedItems() {
    for (final path in _itemsByFile.keys.toList()) {
      if (_isExcludedPath(path)) {
        _removeFileItems(path);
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
  /// Lazily triggers the first scan (or catches up on stale/dirty/external
  /// changes) only when shown. Hiding immediately cancels any in-flight scan
  /// and tears down directory watches so hidden panels consume zero CPU/I/O,
  /// while remembering watched folders so re-showing never misses external
  /// disk changes that happened while hidden.
  void setVisible(bool value) {
    if (_visible == value) return;
    _visible = value;
    if (!_visible) {
      if (_scanning) {
        _staleWorkspace = true;
        cancel();
      }
      if (_dirtyWatchDirs.isNotEmpty) {
        _staleWorkspace = true;
        _dirtyWatchDirs.clear();
      }
      if (_hasScanned && watch != null) {
        if (_watches.isNotEmpty) {
          _hiddenWatchedDirs
            ..clear()
            ..addAll(_watches.keys);
          _watchesPausedWhileHidden = true;
        } else if (_watchSetupTimer != null) {
          // Watches had not attached yet before hiding; rescan when shown.
          _staleWorkspace = true;
        }
      }
      _fileRefreshTimer?.cancel();
      _fileRefreshTimer = null;
      _watchRescanTimer?.cancel();
      _watchRescanTimer = null;
      _clearWatches();
      return;
    }

    if (!_hasScope) return;
    if (!_hasScanned || _staleWorkspace) {
      _staleWorkspace = false;
      _watchesPausedWhileHidden = false;
      _hiddenWatchedDirs.clear();
      scan(_root, roots: _roots);
      return;
    }
    if (_watchesPausedWhileHidden) {
      _watchesPausedWhileHidden = false;
      final pausedDirs = [..._hiddenWatchedDirs];
      _hiddenWatchedDirs.clear();
      if (listDirectory == null ||
          pausedDirs.isEmpty ||
          pausedDirs.length > maxIncrementalWatchDirs) {
        _dirtyFiles.clear();
        scan(_root, roots: _roots);
        return;
      }
      if (_dirtyFiles.isNotEmpty) {
        if (_dirtyFiles.length > maxIncrementalRefreshFiles) {
          _dirtyFiles.clear();
          scan(_root, roots: _roots);
          return;
        }
        _scheduleDirtyFileFlush();
      }
      _scheduleWatchSetup();
      unawaited(_checkWatchedDirs(pausedDirs));
      return;
    }
    if (_dirtyFiles.isNotEmpty) {
      if (_dirtyFiles.length > maxIncrementalRefreshFiles) {
        _dirtyFiles.clear();
        scan(_root, roots: _roots);
        return;
      }
      _scheduleDirtyFileFlush();
    }
    _scheduleWatchSetup();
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
    _rebuildRootSpecs();
    cancel();
    _clearWatches();
    _knownSubdirs.clear();
    _knownFiles.clear();
    _fileStamps.clear();
    _dirtyFiles.clear();
    _dirtyWatchDirs.clear();
    _hiddenWatchedDirs.clear();
    _watchesPausedWhileHidden = false;
    _fileRefreshTimer?.cancel();
    _fileRefreshTimer = null;
    _watchRescanTimer?.cancel();
    _watchRescanTimer = null;
    _clearAllItems();
    _collapsedByFile.clear();
    _collapsedByTag.clear();
    _selected = null;
    _limitHit = false;
    _error = null;
    _hasScanned = false;
    _staleWorkspace = false;
    _lastScanStartedAt = null;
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
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    _verifyCoalesceTimer?.cancel();
    _verifyCoalesceTimer = null;
    _streamDirty = false;
    if (!_scanning) return;
    _scanning = false;
    _changed();
  }

  void _scheduleStreamFlush() {
    if (_disposed || !_streamDirty) return;
    if (streamFlushInterval <= Duration.zero) {
      _streamDirty = false;
      _changed();
      return;
    }
    _streamFlushTimer ??= Timer(streamFlushInterval, () {
      _streamFlushTimer = null;
      if (_disposed || !_streamDirty) return;
      _streamDirty = false;
      _changed();
    });
  }

  /// Scans [root] (or [roots]) now, cancelling any previous in-flight scan.
  void scan(String root, {List<String>? roots}) {
    _hasScope = true;
    var scopeUpdated = false;
    if (roots != null) {
      if (_root != root || !listEquals(_roots, roots)) scopeUpdated = true;
      _root = root;
      _roots = List<String>.unmodifiable(roots);
    } else if (_root != root) {
      scopeUpdated = true;
      _root = root;
      _roots = const [];
    }
    if (scopeUpdated) _rebuildRootSpecs();

    _generation++;
    final generation = _generation;
    unawaited(_scanSub?.cancel());
    _scanSub = null;
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    _verifyCoalesceTimer?.cancel();
    _verifyCoalesceTimer = null;
    _streamDirty = false;
    _dirtyFiles.clear();
    _dirtyWatchDirs.clear();
    _hiddenWatchedDirs.clear();
    _watchesPausedWhileHidden = false;
    _fileRefreshTimer?.cancel();
    _fileRefreshTimer = null;
    _watchRescanTimer?.cancel();
    _watchRescanTimer = null;
    _clearWatches();
    _knownSubdirs.clear();
    _knownFiles.clear();
    _fileStamps.clear();

    _clearAllItems();
    _limitHit = false;
    _error = null;
    _hasScanned = true;
    _staleWorkspace = false;
    _scanning = true;
    _lastScanStartedAt = DateTime.now();
    _changed();

    final batchVerifier = verifyFiles;
    final reader = read;
    final hasVerifier = batchVerifier != null || reader != null;
    // Allow modest raw-match headroom when block-comment verification may filter
    // false-positive bare lines; stop the underlying isolate stream immediately
    // once verified items reach [maxResults].
    final queryMaxResults = hasVerifier
        ? math.min(math.max(maxResults * 2, maxResults), 20000)
        : maxResults;

    final query = IdeTextQuery(
      _matcher.searchPattern,
      isRegExp: true,
      isCaseSensitive: true,
      excludes: searchExcludesForRoot(_root),
      useExcludesAndIgnoreFiles: true,
      maxResults: queryMaxResults,
    );

    final pendingVerifyQueue = Queue<_PendingVerifyFile>();
    final fallbackReadQueue = Queue<_PendingVerifyFile>();
    var activeBatches = 0;
    var activeReads = 0;
    var verifiedCount = 0;
    var regularVerifiedCount = 0;
    var streamDone = false;
    var totalMatched = 0;
    const verifyBatchSize = 24;
    const maxConcurrentBatches = 2;
    const verifyCoalesceDelay = Duration(milliseconds: 20);
    final totalVerifyBudget = _maxVerifyFilesPerScan;
    final reservedHighRisk = totalVerifyBudget <= 1
        ? 0
        : math.max(1, totalVerifyBudget ~/ 4);
    final regularVerifyBudget = totalVerifyBudget - reservedHighRisk;

    void cancelBatchTimer() {
      _verifyCoalesceTimer?.cancel();
      _verifyCoalesceTimer = null;
    }

    void stopUnderlyingStream() {
      if (streamDone) return;
      streamDone = true;
      unawaited(_scanSub?.cancel());
      _scanSub = null;
    }

    void maybeFinish() {
      if (_disposed || generation != _generation) {
        cancelBatchTimer();
        return;
      }
      if (!streamDone ||
          activeBatches > 0 ||
          activeReads > 0 ||
          pendingVerifyQueue.isNotEmpty ||
          fallbackReadQueue.isNotEmpty ||
          _verifyCoalesceTimer != null) {
        return;
      }
      if (_scanning) {
        _streamFlushTimer?.cancel();
        _streamFlushTimer = null;
        _streamDirty = false;
        _scanning = false;
        if (_visible) {
          _scheduleWatchSetup();
          if (_dirtyWatchDirs.isNotEmpty) {
            _scheduleWatchedDirsFlush();
          }
        }
        _changed();
      }
    }

    void recordParsed(String path, List<TodoItem> parsed) {
      if (parsed.isEmpty) return;
      final left = maxResults - totalMatched;
      if (left <= 0) {
        _limitHit = true;
        cancelBatchTimer();
        pendingVerifyQueue.clear();
        fallbackReadQueue.clear();
        stopUnderlyingStream();
        maybeFinish();
        return;
      }
      final kept = parsed.length > left ? parsed.sublist(0, left) : parsed;
      if (parsed.length > left) {
        _limitHit = true;
      }
      _putFileItems(path, kept);
      totalMatched += kept.length;
      if (totalMatched >= maxResults) {
        _limitHit = true;
        cancelBatchTimer();
        pendingVerifyQueue.clear();
        fallbackReadQueue.clear();
        stopUnderlyingStream();
        maybeFinish();
        return;
      }
      _streamDirty = true;
      _scheduleStreamFlush();
    }

    late Future<void> Function() pumpBatchVerify;

    Future<void> pumpReaderVerify() async {
      while (activeReads < _maxConcurrentReads &&
          fallbackReadQueue.isNotEmpty &&
          !_disposed &&
          generation == _generation) {
        if (totalMatched >= maxResults) {
          _limitHit = true;
          cancelBatchTimer();
          pendingVerifyQueue.clear();
          fallbackReadQueue.clear();
          stopUnderlyingStream();
          break;
        }
        final entry = fallbackReadQueue.removeFirst();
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
            if (text.length > maxVerifyFileBytes ||
                !TodoCommentMatcher.hasBlockCommentDelimiter(text)) {
              recordParsed(entry.path, entry.directItems);
              return;
            }
            final matches = _matcher.matchText(text, maxMatches: left + 1);
            recordParsed(entry.path, _toTodoItems(entry.path, matches));
          } on IdeFileNotFoundException {
            // File disappeared before verification read.
          } on IdeBinaryFileException {
            // Binary file skipped.
          } catch (_) {
            if (_disposed || generation != _generation) return;
            recordParsed(entry.path, entry.directItems);
          } finally {
            activeReads--;
            if (!_disposed && generation == _generation) {
              if (fallbackReadQueue.isNotEmpty) {
                unawaited(pumpReaderVerify());
              }
              if (pendingVerifyQueue.isNotEmpty) {
                unawaited(pumpBatchVerify());
              }
              if (fallbackReadQueue.isEmpty && pendingVerifyQueue.isEmpty) {
                maybeFinish();
              }
            }
          }
        }());
      }
      maybeFinish();
    }

    pumpBatchVerify = () async {
      cancelBatchTimer();
      while (activeBatches < maxConcurrentBatches &&
          pendingVerifyQueue.isNotEmpty &&
          !_disposed &&
          generation == _generation) {
        if (totalMatched >= maxResults) {
          _limitHit = true;
          cancelBatchTimer();
          pendingVerifyQueue.clear();
          fallbackReadQueue.clear();
          stopUnderlyingStream();
          break;
        }
        final batch = <_PendingVerifyFile>[];
        while (batch.length < verifyBatchSize &&
            pendingVerifyQueue.isNotEmpty) {
          batch.add(pendingVerifyQueue.removeFirst());
        }
        if (batch.isEmpty) break;
        activeBatches++;
        unawaited(() async {
          try {
            final left = maxResults - totalMatched;
            if (left <= 0) {
              _limitHit = true;
              return;
            }
            final results = await batchVerifier!(
              [for (final entry in batch) entry.path],
              tags: _tags,
              maxMatchesPerFile: left + 1,
              maxBytes: maxVerifyFileBytes,
            );
            if (_disposed || generation != _generation) return;
            for (final entry in batch) {
              if (totalMatched >= maxResults) {
                _limitHit = true;
                break;
              }
              final res = results?[entry.path];
              if (res == null) {
                if (reader != null) {
                  if (entry.highRisk) {
                    fallbackReadQueue.addFirst(entry);
                  } else {
                    fallbackReadQueue.addLast(entry);
                  }
                } else {
                  recordParsed(entry.path, entry.directItems);
                }
                continue;
              }
              if (res.missing || res.binary) continue;
              if (res.skipped || !res.hasBlockComment) {
                recordParsed(entry.path, entry.directItems);
                continue;
              }
              recordParsed(entry.path, _toTodoItems(entry.path, res.matches));
            }
          } catch (_) {
            if (_disposed || generation != _generation) return;
            for (final entry in batch) {
              recordParsed(entry.path, entry.directItems);
            }
          } finally {
            activeBatches--;
            if (!_disposed && generation == _generation) {
              if (fallbackReadQueue.isNotEmpty) {
                unawaited(pumpReaderVerify());
              }
              if (pendingVerifyQueue.isNotEmpty) {
                unawaited(pumpBatchVerify());
              }
              if (fallbackReadQueue.isEmpty && pendingVerifyQueue.isEmpty) {
                maybeFinish();
              }
            }
          }
        }());
      }
      maybeFinish();
    };

    void scheduleBatchVerify() {
      if (pendingVerifyQueue.length >= verifyBatchSize || streamDone) {
        unawaited(pumpBatchVerify());
        return;
      }
      _verifyCoalesceTimer ??= Timer(verifyCoalesceDelay, () {
        _verifyCoalesceTimer = null;
        if (_disposed || generation != _generation) return;
        unawaited(pumpBatchVerify());
      });
    }

    _scanSub = engine(_root, query).listen(
      (event) {
        if (_disposed || generation != _generation) return;
        switch (event) {
          case IdeFileMatches(:final path, :final matches):
            if (_isExcludedPath(path)) break;
            if (totalMatched >= maxResults) {
              _limitHit = true;
              cancelBatchTimer();
              stopUnderlyingStream();
              maybeFinish();
              break;
            }
            final (:directItems, :hasUnresolvedOrBare) = _analyzeSearchMatches(
              path,
              matches,
            );
            // Formats without block comments / multiline docstrings can safely
            // trust single-line [matchLine] results with zero secondary reads.
            // Languages that support block comments or triple-quoted strings
            // are verified off-isolate via [matchText] so nested comments
            // (`/* // TODO */`, `""" // TODO """`) and continuation lines
            // (` *TODO:`) stay 100% consistent with editor highlights, while
            // reserving a dedicated quota slice for high-risk bare hits.
            final canTrustDirect = _isBlockCommentImpossibleExtension(path);
            final withinBudget = hasUnresolvedOrBare
                ? verifiedCount < totalVerifyBudget
                : (regularVerifiedCount < regularVerifyBudget &&
                      verifiedCount < totalVerifyBudget);
            final shouldVerify = !canTrustDirect && hasVerifier && withinBudget;
            if (shouldVerify) {
              verifiedCount++;
              if (!hasUnresolvedOrBare) regularVerifiedCount++;
              final pending = _PendingVerifyFile(
                path: path,
                directItems: directItems,
                highRisk: hasUnresolvedOrBare,
              );
              if (batchVerifier != null) {
                if (hasUnresolvedOrBare) {
                  pendingVerifyQueue.addFirst(pending);
                } else {
                  pendingVerifyQueue.addLast(pending);
                }
                scheduleBatchVerify();
              } else {
                if (hasUnresolvedOrBare) {
                  fallbackReadQueue.addFirst(pending);
                } else {
                  fallbackReadQueue.addLast(pending);
                }
                unawaited(pumpReaderVerify());
              }
            } else {
              recordParsed(path, directItems);
            }
          case IdeTextSearchComplete(:final limitHit):
            // Only treat underlying limitHit as truncated if we did not
            // already stop at verified [maxResults] or if raw query hit cap.
            _limitHit = _limitHit || limitHit;
            streamDone = true;
            cancelBatchTimer();
            if (batchVerifier != null && pendingVerifyQueue.isNotEmpty) {
              unawaited(pumpBatchVerify());
            } else if (fallbackReadQueue.isNotEmpty) {
              unawaited(pumpReaderVerify());
            } else {
              maybeFinish();
            }
        }
      },
      onError: (Object error) {
        if (_disposed || generation != _generation) return;
        _generation++;
        unawaited(_scanSub?.cancel());
        _scanSub = null;
        cancelBatchTimer();
        pendingVerifyQueue.clear();
        fallbackReadQueue.clear();
        _streamFlushTimer?.cancel();
        _streamFlushTimer = null;
        _streamDirty = false;
        _error = '$error';
        _scanning = false;
        _changed();
      },
      onDone: () {
        if (_disposed || generation != _generation) return;
        streamDone = true;
        cancelBatchTimer();
        if (batchVerifier != null && pendingVerifyQueue.isNotEmpty) {
          unawaited(pumpBatchVerify());
        } else if (fallbackReadQueue.isNotEmpty) {
          unawaited(pumpReaderVerify());
        } else {
          maybeFinish();
        }
      },
    );
  }

  /// Classifies raw engine matches in a single pass: explicit comments are
  /// parsed via [TodoCommentMatcher.matchLine], and [hasUnresolvedOrBare] is
  /// true whenever any search-matched line either failed standalone [matchLine]
  /// (e.g. ` *TODO:` or bare un-starred block continuation) or satisfies
  /// [TodoCommentMatcher.mayNeedBlockCommentContext].
  ({List<TodoItem> directItems, bool hasUnresolvedOrBare})
  _analyzeSearchMatches(String path, List<IdeTextMatch> rawMatches) {
    final seenLines = <int>{};
    final items = <TodoItem>[];
    var hasUnresolvedOrBare = false;
    for (final raw in rawMatches) {
      if (!seenLines.add(raw.line)) continue;
      final lineText = raw.text;
      if (lineText.length > TodoCommentMatcher.maxLineLength) continue;
      final found = _matcher.matchLine(lineText, raw.line);
      if (found.isNotEmpty) {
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
      } else {
        hasUnresolvedOrBare = true;
      }
      if (!hasUnresolvedOrBare &&
          _matcher.mayNeedBlockCommentContext(lineText)) {
        hasUnresolvedOrBare = true;
      }
    }
    return (directItems: items, hasUnresolvedOrBare: hasUnresolvedOrBare);
  }

  List<TodoItem> _toTodoItems(String path, List<TodoCommentMatch> matches) => [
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

  /// Incrementally refreshes [paths] after edits or saves, debounced.
  ///
  /// Adds files that newly gained todo comments, updates changed files, and
  /// removes files whose todo comments were all deleted. When hidden, records
  /// up to [maxIncrementalRefreshFiles] dirty paths for fast catch-up on
  /// re-open instead of forcing a full workspace rescan.
  void refreshFiles(Iterable<String> paths) {
    if (_disposed ||
        !_hasScanned ||
        (read == null && scanFiles == null && scanFile == null)) {
      return;
    }
    final before = _dirtyFiles.length;
    for (final path in paths) {
      if (path.isEmpty) continue;
      if (_isExcludedPath(path) && !_itemsByFile.containsKey(path)) continue;
      _dirtyFiles.add(path);
    }
    if (_dirtyFiles.length == before) return;
    if (!_visible) {
      if (_dirtyFiles.length > maxIncrementalRefreshFiles) {
        _dirtyFiles.clear();
        _staleWorkspace = true;
      }
      return;
    }
    _scheduleDirtyFileFlush();
  }

  void _scheduleDirtyFileFlush() {
    _fileRefreshTimer?.cancel();
    _fileRefreshTimer = Timer(
      refreshDebounce,
      () => unawaited(_flushDirtyFiles()),
    );
  }

  Future<void> _flushDirtyFiles() async {
    _fileRefreshTimer = null;
    if ((read == null && scanFiles == null && scanFile == null) ||
        _disposed ||
        !_hasScanned) {
      return;
    }
    final paths = [..._dirtyFiles];
    _dirtyFiles.clear();
    if (paths.isEmpty) return;

    if (paths.length > maxIncrementalRefreshFiles) {
      if (_visible) {
        scan(_root, roots: _roots);
      } else {
        _staleWorkspace = true;
      }
      return;
    }
    await _refreshPathsIncremental(paths);
  }

  Future<void> _refreshPathsIncremental(List<String> paths) async {
    final generation = _generation;
    final reader = read;
    final batchScanner = scanFiles;
    final singleScanner = scanFile;
    final statter = statFile;
    var changed = false;

    final activePaths = <String>[];
    for (final path in paths) {
      if (_isExcludedPath(path)) {
        if (_itemsByFile.containsKey(path)) {
          _removeFileItems(path);
          changed = true;
        }
        continue;
      }
      activePaths.add(path);
    }

    // Sample file stamps BEFORE reading contents so concurrent edits during a
    // read never pair stale content with a newer stamp.
    final beforeStamps = <String, Object?>{};
    if (statter != null) {
      for (final path in activePaths) {
        beforeStamps[path] = await statter(path);
        if (_disposed || generation != _generation) return;
      }
    }

    Map<String, TodoLocalVerifyResult>? batchResults;
    if (batchScanner != null && activePaths.isNotEmpty) {
      try {
        batchResults = await batchScanner(
          activePaths,
          tags: _tags,
          maxMatchesPerFile: maxResults,
          maxBytes: maxVerifyFileBytes,
        );
      } catch (_) {
        batchResults = null;
      }
      if (_disposed || generation != _generation) return;
    }

    for (final path in activePaths) {
      if (_disposed || generation != _generation) return;
      List<TodoItem>? updated;
      TodoLocalVerifyResult? res = batchResults?[path];
      if (res == null && batchScanner == null && singleScanner != null) {
        try {
          res = await singleScanner(
            path,
            tags: _tags,
            maxMatches: maxResults,
            maxBytes: maxVerifyFileBytes,
          );
        } catch (_) {
          res = null;
        }
        if (_disposed || generation != _generation) return;
      }

      if (res != null) {
        if (res.missing || res.binary) {
          updated = const [];
        } else if (res.skipped) {
          // Oversized (> maxVerifyFileBytes) or temporarily unreadable file:
          // clear cached stamp and preserve existing items rather than wiping
          // valid matches discovered during the full scan.
          _fileStamps.remove(path);
          continue;
        } else {
          updated = _toTodoItems(path, res.matches);
        }
      }

      // Fall back to [reader] when off-isolate scanning was unavailable.
      if (updated == null && reader != null) {
        try {
          final text = await reader(path);
          if (_disposed || generation != _generation) return;
          if (text.length > maxVerifyFileBytes) {
            _fileStamps.remove(path);
            continue;
          }
          final matches = _matcher.matchText(text, maxMatches: maxResults);
          updated = _toTodoItems(path, matches);
        } on IdeFileNotFoundException {
          updated = const [];
        } on IdeBinaryFileException {
          updated = const [];
        } catch (_) {
          _fileStamps.remove(path);
          continue;
        }
      }
      if (updated == null) continue;
      if (_disposed || generation != _generation) return;

      if (statter != null) {
        final afterStamp = await statter(path);
        if (_disposed || generation != _generation) return;
        final beforeStamp = beforeStamps[path];
        if (beforeStamp != null && beforeStamp == afterStamp) {
          _fileStamps[path] = afterStamp;
        } else {
          _fileStamps.remove(path);
        }
      }

      final existing = _itemsByFile[path];
      if (updated.isEmpty) {
        if (existing != null) {
          _removeFileItems(path);
          changed = true;
        }
      } else if (existing == null || !listEquals(existing, updated)) {
        _putFileItems(path, updated);
        changed = true;
      }
    }

    if (changed && !_disposed && generation == _generation) {
      if (_visible) _scheduleWatchSetup();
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
    final relative = _fastRelativePath(path);
    return _defaultTodoExcludedGlobs.hasMatch(relative);
  }

  String _fastRelativePath(String path) {
    for (final spec in _rootSpecs) {
      final rel = spec.relativeOf(path);
      if (rel != null) return rel.replaceAll(r'\', '/');
    }
    var normalized = path.replaceAll(r'\', '/');
    while (normalized.startsWith('/')) {
      normalized = normalized.substring(1);
    }
    return normalized;
  }

  void _scheduleWatchSetup() {
    if (watch == null || _disposed || !_visible) return;
    _watchSetupTimer?.cancel();
    _watchSetupTimer = Timer(const Duration(milliseconds: 250), _syncWatches);
  }

  void _syncWatches() {
    _watchSetupTimer = null;
    final watch = this.watch;
    if (watch == null || _disposed || !_visible) return;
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
        _knownSubdirs.remove(dir);
        _knownFiles.remove(dir);
      }
    }
    final lister = listDirectory;
    final generation = _generation;
    for (final dir in desired) {
      if (_watches.containsKey(dir)) continue;
      late final StreamSubscription<void> sub;
      sub = watch(dir).listen(
        (_) => _onWatchedDirectoryChanged(dir),
        onError: (Object _) {},
        onDone: () {
          if (identical(_watches[dir], sub)) {
            _watches.remove(dir);
            _knownSubdirs.remove(dir);
            _knownFiles.remove(dir);
          }
        },
      );
      _watches[dir] = sub;
      if (lister != null &&
          (!_knownSubdirs.containsKey(dir) || !_knownFiles.containsKey(dir))) {
        unawaited(
          lister(dir).then((listing) {
            if (_disposed ||
                generation != _generation ||
                !_watches.containsKey(dir) ||
                listing == null ||
                !listing.exists) {
              return;
            }
            _knownSubdirs[dir] = {
              for (final e in listing.entries)
                if (e.isDirectory &&
                    !_isExcludedPath(e.path, isDirectory: true))
                  e.path,
            };
            _knownFiles[dir] = {
              for (final e in listing.entries)
                if (!e.isDirectory && !_isExcludedPath(e.path)) e.path,
            };
          }),
        );
      }
    }
  }

  void _onWatchedDirectoryChanged(String dir) {
    if (_disposed || !_hasScanned) return;
    if (!_visible) {
      _staleWorkspace = true;
      return;
    }
    _dirtyWatchDirs.add(dir);
    if (_scanning) return;
    _scheduleWatchedDirsFlush();
  }

  void _scheduleWatchedDirsFlush() {
    _watchRescanTimer?.cancel();
    _watchRescanTimer = Timer(
      watchDebounce,
      () => unawaited(_flushWatchedDirs()),
    );
  }

  Future<void> _flushWatchedDirs() async {
    _watchRescanTimer = null;
    if (_disposed || !_visible || !_hasScanned || _scanning) return;
    final dirs = [..._dirtyWatchDirs];
    _dirtyWatchDirs.clear();
    if (dirs.isEmpty) return;
    await _checkWatchedDirs(dirs);
  }

  static bool _isSameOrUnder(String path, String dir) {
    if (path == dir) return true;
    final windows = isWindowsPath(path) || isWindowsPath(dir);
    final pNorm = windows ? path.toLowerCase() : path;
    final dNorm = windows ? dir.toLowerCase() : dir;
    if (pNorm == dNorm) return true;
    if (pNorm.length <= dNorm.length || !pNorm.startsWith(dNorm)) return false;
    final sep = pNorm.codeUnitAt(dNorm.length);
    return sep == 0x2F || sep == 0x5C;
  }

  /// Drops every tracked file, watch, and cached directory baseline under
  /// [dir] (inclusive). Returns whether any Todo item was removed.
  bool _removeSubtree(String dir) {
    var removedAny = false;
    for (final path in _itemsByFile.keys.toList()) {
      if (_isSameOrUnder(path, dir)) {
        _removeFileItems(path);
        removedAny = true;
      }
    }
    if (_selected case TodoTreeItemSelection(:final item)
        when _isSameOrUnder(item.path, dir)) {
      _selected = null;
    } else if (_selected case TodoTreeGroupSelection(:final groupId)
        when _groupMode == TodoGroupMode.byFile &&
            _isSameOrUnder(groupId, dir)) {
      _selected = null;
    }
    for (final watched in _watches.keys.toList()) {
      if (_isSameOrUnder(watched, dir)) {
        unawaited(_watches.remove(watched)!.cancel());
      }
    }
    _knownSubdirs.removeWhere((k, _) => _isSameOrUnder(k, dir));
    _knownFiles.removeWhere((k, _) => _isSameOrUnder(k, dir));
    return removedAny;
  }

  Future<void> _checkWatchedDirs(List<String> dirs) async {
    if (_disposed || !_visible || !_hasScanned || _scanning) return;
    final lister = listDirectory;
    if (lister == null || dirs.length > maxIncrementalWatchDirs) {
      scan(_root, roots: _roots);
      return;
    }

    final generation = _generation;
    final statter = statFile;
    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    final watermarkMicros = _lastScanStartedAt == null
        ? null
        : _lastScanStartedAt!.microsecondsSinceEpoch - 2000000;

    final changedFiles = <String>{};
    var removedAny = false;

    for (final dir in dirs) {
      final listing = await lister(dir);
      if (_disposed || generation != _generation || !_visible) return;
      if (listing == null) {
        scan(_root, roots: _roots);
        return;
      }
      if (!listing.exists) {
        if (_removeSubtree(dir)) removedAny = true;
        continue;
      }

      final currentSubdirs = <String>{};
      final currentFiles = <String>{};
      for (final entry in listing.entries) {
        if (entry.isDirectory) {
          if (!_isExcludedPath(entry.path, isDirectory: true)) {
            currentSubdirs.add(entry.path);
          }
        } else if (!_isExcludedPath(entry.path)) {
          currentFiles.add(entry.path);
        }
      }

      final prevSubdirs = _knownSubdirs[dir];
      if (prevSubdirs == null) {
        _knownSubdirs[dir] = currentSubdirs;
        if (currentSubdirs.isNotEmpty) {
          // Baseline had not finished initializing before this event arrived;
          // conservatively rescan so a newly created subdirectory is not missed.
          scan(_root, roots: _roots);
          return;
        }
      } else {
        for (final removed in prevSubdirs.difference(currentSubdirs)) {
          if (_removeSubtree(removed)) removedAny = true;
        }
        final hasNewSubdir = currentSubdirs.any(
          (d) => !prevSubdirs.contains(d),
        );
        _knownSubdirs[dir] = currentSubdirs;
        if (hasNewSubdir) {
          scan(_root, roots: _roots);
          return;
        }
      }

      final prevFiles = _knownFiles[dir];
      _knownFiles[dir] = currentFiles;

      // Drop tracked files that disappeared from this directory.
      for (final tracked in _itemsByFile.keys.toList()) {
        if (_dirname(tracked) == dir && !currentFiles.contains(tracked)) {
          _removeFileItems(tracked);
          removedAny = true;
        }
      }

      if (statter == null) {
        if (currentFiles.length > maxIncrementalRefreshFiles) {
          scan(_root, roots: _roots);
          return;
        }
        changedFiles.addAll(currentFiles);
        continue;
      }

      // Inspect lightweight stamps to touch only newly added, hot (< 2s), or
      // modified files. New paths not in [prevFiles] are never skipped by the
      // mtime watermark (handles `mv` / `cp -p` / `git checkout` old mtimes).
      for (final filePath in currentFiles) {
        if (prevFiles != null && !prevFiles.contains(filePath)) {
          changedFiles.add(filePath);
          continue;
        }
        final stamp = await statter(filePath);
        if (_disposed || generation != _generation || !_visible) return;
        if (stamp == null) continue;
        final modifiedMicros = switch (stamp) {
          (final int mtime, int _) => mtime,
          _ => null,
        };
        final isHot =
            modifiedMicros != null &&
            (nowMicros - modifiedMicros).abs() < 2000000;
        final prevStamp = _fileStamps[filePath];
        if (prevStamp != null) {
          if (!isHot && prevStamp == stamp) continue;
          changedFiles.add(filePath);
          continue;
        }
        if (isHot ||
            prevFiles == null ||
            watermarkMicros == null ||
            modifiedMicros == null ||
            modifiedMicros >= watermarkMicros) {
          changedFiles.add(filePath);
        } else {
          _fileStamps[filePath] = stamp;
        }
      }
    }

    if (changedFiles.length > maxIncrementalRefreshFiles) {
      scan(_root, roots: _roots);
      return;
    }
    if (changedFiles.isNotEmpty) {
      await _refreshPathsIncremental(changedFiles.toList());
    } else if (removedAny) {
      _changed();
    }
  }

  void _clearWatches() {
    _watchSetupTimer?.cancel();
    _watchSetupTimer = null;
    for (final sub in _watches.values) {
      unawaited(sub.cancel());
    }
    _watches.clear();
  }

  /// Flattened virtualized visible rows for the current [groupMode], [filter],
  /// and collapsed group set.
  ///
  /// Returns a [TodoTreeRowList] (which implements `List<TodoTreeRow>`) so
  /// collapse/expand rebuilds in O(groups) without materializing child rows.
  TodoTreeRowList get rows {
    final cached = _rowsCache;
    if (cached != null) return cached;
    final groups = _ensureFilteredGroups();
    return _rowsCache = TodoTreeRowList._fromGroups(
      groups,
      _collapsed,
      groupMode: _groupMode,
    );
  }

  /// Number of items visible after applying [filter], in O(1).
  int get visibleItemCount => rows.visibleItemCount;

  /// Number of groups visible after applying [filter], in O(1).
  int get visibleGroupCount => rows.visibleGroupCount;

  /// Whether any visible group is expanded, in O(1).
  bool get anyExpanded => rows.anyExpanded;

  /// Row index of [selected] in O(1) for groups / O(group items) for items.
  int get selectedIndex => rows.indexOfSelection(_selected);

  /// Row index of [groupId] in O(1), or -1 if not visible.
  int groupRowIndex(String groupId) => rows.indexOfGroup(groupId);

  void select(TodoTreeRow? row) {
    final next = row?.selection;
    if (_selected == next) return;
    _selected = next;
    _changed();
  }

  void toggleGroup(String groupId) {
    final collapsed = _collapsed;
    if (!collapsed.remove(groupId)) collapsed.add(groupId);
    // Only invalidate the O(groups) prefix-sum slice list; keep sorted &
    // filtered groups intact.
    _rowsCache = null;
    _changed();
  }

  void collapseAll() {
    final collapsed = _collapsed;
    collapsed.addAll(rows.groupIds);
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

  List<String> _ensureSortedPaths() {
    if (!_sortedDirty) return _sortedPaths;
    final paths = _itemsByFile.keys.toList();
    paths.sort((a, b) {
      final aLower = _metaByFile[a]?.pathLower ?? a.toLowerCase();
      final bLower = _metaByFile[b]?.pathLower ?? b.toLowerCase();
      return aLower.compareTo(bLower);
    });
    _sortedPaths = paths;
    _sortedDirty = false;
    return paths;
  }

  List<String> _textLowerFor(String path, List<TodoItem> items) {
    final existing = _textLowerByFile[path];
    if (existing != null && existing.length == items.length) return existing;
    return _textLowerByFile[path] = [
      for (final item in items) item.text.toLowerCase(),
    ];
  }

  List<_TodoGroupData> _ensureFilteredGroups() {
    final needle = _filter.trim().toLowerCase();
    final cached = _filteredGroupsCache;
    if (cached != null &&
        _filteredNeedle == needle &&
        _filteredMode == _groupMode) {
      return cached;
    }

    final sortedPaths = _ensureSortedPaths();
    final Map<String, List<TodoItem>> filteredByFile;
    final List<String> candidatePaths;

    if (needle.isEmpty) {
      candidatePaths = sortedPaths;
      filteredByFile = _itemsByFile;
      _lastNarrowPaths = null;
      _lastNarrowItems = null;
      _lastNarrowNeedle = '';
    } else {
      // Incremental narrowing when typing forward (like `FileIndexStore.find`):
      // only rescan the previously matched subset.
      final canNarrow =
          _lastNarrowPaths != null &&
          _lastNarrowItems != null &&
          _lastNarrowNeedle.isNotEmpty &&
          needle.startsWith(_lastNarrowNeedle);
      final sourcePaths = canNarrow ? _lastNarrowPaths! : sortedPaths;
      final sourceItems = canNarrow ? _lastNarrowItems! : _itemsByFile;

      // Pre-compute which tags match [needle] once instead of calling
      // `item.tag.toLowerCase().contains(needle)` per item.
      final matchedTags = <String>{
        for (final tag in _tags)
          if (tag.toLowerCase().contains(needle)) tag,
      };
      final tagMatchCache = <String, bool>{};
      bool tagMatches(String tag) {
        if (matchedTags.contains(tag)) return true;
        return tagMatchCache.putIfAbsent(
          tag,
          () => tag.toLowerCase().contains(needle),
        );
      }

      final nextPaths = <String>[];
      final nextItems = <String, List<TodoItem>>{};
      for (final path in sourcePaths) {
        final items = sourceItems[path];
        if (items == null || items.isEmpty) continue;
        final meta = _metaByFile[path] ??= _buildFileMeta(path);
        if (meta.pathLower.contains(needle)) {
          nextPaths.add(path);
          nextItems[path] = items;
          continue;
        }
        final fullItems = _itemsByFile[path];
        final useCache = identical(items, fullItems);
        final lowerTexts = useCache ? _textLowerFor(path, items) : null;
        List<TodoItem>? kept;
        for (var i = 0; i < items.length; i++) {
          final item = items[i];
          if (tagMatches(item.tag) ||
              (lowerTexts != null
                  ? lowerTexts[i].contains(needle)
                  : item.text.toLowerCase().contains(needle))) {
            (kept ??= []).add(item);
          }
        }
        if (kept != null) {
          nextPaths.add(path);
          nextItems[path] = kept;
        }
      }
      candidatePaths = nextPaths;
      filteredByFile = nextItems;
      _lastNarrowPaths = nextPaths;
      _lastNarrowItems = nextItems;
      _lastNarrowNeedle = needle;
    }

    final List<_TodoGroupData> groups;
    if (_groupMode == TodoGroupMode.byFile) {
      groups = [
        for (final path in candidatePaths)
          if (filteredByFile[path] case final items? when items.isNotEmpty)
            () {
              final meta = _metaByFile[path] ??= _buildFileMeta(path);
              return _TodoGroupData(
                id: path,
                label: meta.basename,
                description: meta.relativeFolder,
                filePath: path,
                items: items,
              );
            }(),
      ];
    } else {
      final grouped = <String, List<TodoItem>>{};
      for (final path in candidatePaths) {
        final items = filteredByFile[path];
        if (items == null) continue;
        for (final item in items) {
          (grouped[item.tag] ??= []).add(item);
        }
      }
      final orderedTags = [
        for (final tag in _tags)
          if (grouped.containsKey(tag)) tag,
        for (final tag in grouped.keys)
          if (!_tags.contains(tag)) tag,
      ];
      groups = [
        for (final tag in orderedTags)
          _TodoGroupData(id: tag, label: tag, tag: tag, items: grouped[tag]!),
      ];
    }

    _filteredGroupsCache = groups;
    _filteredNeedle = needle;
    _filteredMode = _groupMode;
    return groups;
  }

  /// Human-readable relative folder of [filePath], or null if directly in root.
  String? relativeFolderOf(String filePath) {
    final cached = _metaByFile[filePath];
    if (cached != null) return cached.relativeFolder;
    final rel = relativeFileOf(filePath);
    final dir = _dirname(rel);
    if (dir.isEmpty || dir == '.' || dir == rel) return null;
    return dir;
  }

  /// Relative path of [filePath] against the matching workspace root.
  String relativeFileOf(String filePath) {
    final cached = _metaByFile[filePath];
    if (cached != null) return cached.relativeFile;
    for (final spec in _rootSpecs) {
      final rel = spec.relativeOf(filePath);
      if (rel != null) {
        final normalized = spec.isWindows ? rel : rel.replaceAll(r'\', '/');
        return _roots.length > 1 ? '${spec.basename}/$normalized' : normalized;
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
        _invalidateFilterCache();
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
      _invalidateDataCache();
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

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    unawaited(_scanSub?.cancel());
    _scanSub = null;
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    _verifyCoalesceTimer?.cancel();
    _verifyCoalesceTimer = null;
    _fileRefreshTimer?.cancel();
    _fileRefreshTimer = null;
    _watchRescanTimer?.cancel();
    _watchRescanTimer = null;
    _clearWatches();
    super.dispose();
  }
}

class _PendingVerifyFile {
  const _PendingVerifyFile({
    required this.path,
    required this.directItems,
    required this.highRisk,
  });

  final String path;
  final List<TodoItem> directItems;
  final bool highRisk;
}
