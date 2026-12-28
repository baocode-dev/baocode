// The Search view's results as a list or a tree of folders: incremental
// folder trie (O(depth) insert/remove), on-the-fly folder compaction
// (`a/b/c` when a folder has only one child folder), and an O(files + folders)
// prefix-sum flat index so rendering and navigation stay O(log N) even with
// tens of thousands of matches.

import '../host_paths.dart';
import 'text_search.dart';

/// A file's results: its matches, less those dismissed or replaced.
class IdeSearchFileResult {
  IdeSearchFileResult(this.path, this.matches);

  final String path;
  final List<IdeTextMatch> matches;

  late final String basename = hostBasename(path);
  late final String _basenameLower = basename.toLowerCase();
  late final List<String> _segmentsLower = _splitPathLower(path);
}

/// Files before the subdirectories beside them, then by name
/// (case-insensitive, natural numeric order).
int compareSearchFileResults(IdeSearchFileResult a, IdeSearchFileResult b) {
  final aParts = a._segmentsLower;
  final bParts = b._segmentsLower;
  final limit = aParts.length < bParts.length ? aParts.length : bParts.length;
  for (var i = 0; i < limit; i++) {
    final aLast = i == aParts.length - 1;
    final bLast = i == bParts.length - 1;
    if (aLast != bLast) return aLast ? -1 : 1;
    final order = _compareNatural(aParts[i], bParts[i]);
    if (order != 0) return order;
  }
  final lengthOrder = aParts.length.compareTo(bParts.length);
  return lengthOrder != 0 ? lengthOrder : a.path.compareTo(b.path);
}

bool _isAsciiDigit(int unit) => unit >= 0x30 && unit <= 0x39;

/// Compares two lowercased names naturally (ASCII digit runs by numeric value,
/// ignoring leading zeros; everything else by code unit). Locale-independent
/// and safe for arbitrarily long digit runs.
int _compareNatural(String a, String b) {
  var i = 0;
  var j = 0;
  final aLen = a.length;
  final bLen = b.length;
  while (i < aLen && j < bLen) {
    final ca = a.codeUnitAt(i);
    final cb = b.codeUnitAt(j);
    if (_isAsciiDigit(ca) && _isAsciiDigit(cb)) {
      var aEnd = i + 1;
      while (aEnd < aLen && _isAsciiDigit(a.codeUnitAt(aEnd))) {
        aEnd++;
      }
      var bEnd = j + 1;
      while (bEnd < bLen && _isAsciiDigit(b.codeUnitAt(bEnd))) {
        bEnd++;
      }
      var aStart = i;
      while (aStart < aEnd - 1 && a.codeUnitAt(aStart) == 0x30) {
        aStart++;
      }
      var bStart = j;
      while (bStart < bEnd - 1 && b.codeUnitAt(bStart) == 0x30) {
        bStart++;
      }
      final aDigits = aEnd - aStart;
      final bDigits = bEnd - bStart;
      if (aDigits != bDigits) return aDigits < bDigits ? -1 : 1;
      for (var k = 0; k < aDigits; k++) {
        final da = a.codeUnitAt(aStart + k);
        final db = b.codeUnitAt(bStart + k);
        if (da != db) return da < db ? -1 : 1;
      }
      i = aEnd;
      j = bEnd;
      continue;
    }
    if (ca != cb) return ca < cb ? -1 : 1;
    i++;
    j++;
  }
  if (i < aLen) return 1;
  if (j < bLen) return -1;
  return 0;
}

List<String> _splitPathLower(String path) {
  final parts = hostSplit(path);
  return [for (final part in parts) part.toLowerCase()];
}

/// Identifies the selected (focused) row in the Search view.
sealed class IdeSearchSelection {
  const IdeSearchSelection();
}

final class IdeSearchFolderSelection extends IdeSearchSelection {
  const IdeSearchFolderSelection(this.path);

  final String path;

  @override
  bool operator ==(Object other) =>
      other is IdeSearchFolderSelection && other.path == path;

  @override
  int get hashCode => Object.hash(IdeSearchFolderSelection, path);
}

final class IdeSearchFileSelection extends IdeSearchSelection {
  const IdeSearchFileSelection(this.path);

  final String path;

  @override
  bool operator ==(Object other) =>
      other is IdeSearchFileSelection && other.path == path;

  @override
  int get hashCode => Object.hash(IdeSearchFileSelection, path);
}

final class IdeSearchMatchSelection extends IdeSearchSelection {
  const IdeSearchMatchSelection(this.path, this.match);

  final String path;
  final IdeTextMatch match;

  @override
  bool operator ==(Object other) =>
      other is IdeSearchMatchSelection &&
      other.path == path &&
      other.match == match;

  @override
  int get hashCode => Object.hash(IdeSearchMatchSelection, path, match);
}

/// A visible row in the Search results list or tree.
sealed class IdeSearchRow {
  const IdeSearchRow({required this.depth, this.parentFolderPath});

  /// Indentation depth (0 at top level).
  final int depth;

  /// The compacted parent folder's path in tree view; null at top level or
  /// in list view.
  final String? parentFolderPath;

  IdeSearchSelection get selection;
}

final class IdeSearchFolderRow extends IdeSearchRow {
  const IdeSearchFolderRow({
    required this.path,
    required this.label,
    required super.depth,
    required this.expanded,
    super.parentFolderPath,
    this.isRoot = false,
  });

  /// Full path of this folder (for a compacted chain `a/b`, the path of `b`).
  final String path;

  /// Label displayed for this folder (e.g. `lib/ide/search`).
  final String label;

  final bool expanded;

  /// True for top-level workspace folders in a multi-root workspace.
  final bool isRoot;

  @override
  IdeSearchSelection get selection => IdeSearchFolderSelection(path);
}

final class IdeSearchFileRow extends IdeSearchRow {
  const IdeSearchFileRow({
    required this.file,
    required super.depth,
    required this.expanded,
    super.parentFolderPath,
  });

  final IdeSearchFileResult file;
  final bool expanded;

  @override
  IdeSearchSelection get selection => IdeSearchFileSelection(file.path);
}

final class IdeSearchMatchRow extends IdeSearchRow {
  const IdeSearchMatchRow({
    required this.file,
    required this.match,
    required super.depth,
  });

  final IdeSearchFileResult file;
  final IdeTextMatch match;

  @override
  IdeSearchSelection get selection => IdeSearchMatchSelection(file.path, match);
}

/// A folder node inside [IdeSearchTree] (uncompacted trie).
class _FolderNode {
  _FolderNode({
    required this.path,
    required this.name,
    required this.mapKey,
    this.parent,
    this.isRoot = false,
    this.rootOrder = 0,
  }) : nameLower = name.toLowerCase();

  final String path;
  final String name;
  final String nameLower;
  final String mapKey;
  final bool isRoot;
  final int rootOrder;
  final _FolderNode? parent;

  final Map<String, _FolderNode> dirMap = {};
  final List<_FolderNode> dirs = [];
  final List<IdeSearchFileResult> files = [];
}

/// Normalized root prefix for fast path stripping without calling `p.relative`
/// on every search result.
class _RootSpec {
  _RootSpec(this.path, this.order)
    : isWindows = isWindowsPath(path),
      normalized = _trimTrailingSep(path),
      name = _rootName(path) {
    normalizedLower = isWindows ? normalized.toLowerCase() : normalized;
    endsWithSep =
        normalized.isNotEmpty &&
        _isSep(normalized.codeUnitAt(normalized.length - 1));
    separator = isWindows ? r'\' : '/';
  }

  final String path;
  final int order;
  final bool isWindows;
  final String normalized;
  late final String normalizedLower;
  late final bool endsWithSep;
  late final String separator;
  final String name;

  /// Returns the relative path inside this root if [filePath] is strictly
  /// within it, or null otherwise.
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
    // Keep `/` and Windows drive roots like `C:\` or `C:/`.
    while (end > 1 && _isSep(path.codeUnitAt(end - 1))) {
      if (end == 3 && path.codeUnitAt(1) == 0x3A) break;
      end--;
    }
    return end == path.length ? path : path.substring(0, end);
  }

  static String _rootName(String path) {
    final trimmed = _trimTrailingSep(path);
    final base = hostBasename(trimmed);
    return base.isEmpty ? trimmed : base;
  }
}

/// Incremental folder trie over a search session's file results.
class IdeSearchTree {
  IdeSearchTree({String root = '', List<String> roots = const []}) {
    setScope(root, roots);
  }

  String _root = '';
  List<String> _roots = const [];

  /// Active root specs sorted by descending normalized length so nested roots
  /// match the most specific workspace folder first.
  List<_RootSpec> _matchSpecs = const [];
  bool _multiRoot = false;

  final _FolderNode _top = _FolderNode(path: '', name: '', mapKey: '');
  final Map<String, _FolderNode> _nodeByPath = {};
  final Map<String, _FolderNode> _fileParent = {};
  int _fileCount = 0;

  String get root => _root;
  List<String> get roots => _roots;
  bool get isMultiRoot => _multiRoot;
  int get fileCount => _fileCount;

  /// Updates the workspace root(s). Returns true if the scope changed.
  bool setScope(String root, List<String> roots) {
    if (root == _root && _sameStrings(roots, _roots)) return false;
    _root = root;
    _roots = List.unmodifiable(roots);
    _multiRoot = _roots.isNotEmpty;
    if (_multiRoot) {
      final specs = <_RootSpec>[
        for (var i = 0; i < _roots.length; i++) _RootSpec(_roots[i], i),
      ];
      specs.sort((a, b) => b.normalized.length.compareTo(a.normalized.length));
      _matchSpecs = specs;
    } else if (_root.isNotEmpty) {
      _matchSpecs = [_RootSpec(_root, 0)];
    } else {
      _matchSpecs = const [];
    }
    return true;
  }

  void clear() {
    _top.dirMap.clear();
    _top.dirs.clear();
    _top.files.clear();
    _nodeByPath.clear();
    _fileParent.clear();
    _fileCount = 0;
  }

  /// Rebuilds the trie from [results].
  void rebuild(Iterable<IdeSearchFileResult> results) {
    clear();
    for (final file in results) {
      insert(file);
    }
  }

  /// Inserts [file] in O(depth + log(siblings)).
  void insert(IdeSearchFileResult file) {
    if (_fileParent.containsKey(file.path)) {
      remove(file.path);
    }
    final match = _matchRoot(file.path);
    _FolderNode current = _top;
    if (match != null) {
      final (:spec, :relative) = match;
      if (_multiRoot) {
        current = _ensureRootFolder(spec);
      }
      final parts = _splitRelative(relative);
      if (parts.length > 1) {
        final sep = spec.separator;
        var currentPath = spec.endsWithSep
            ? spec.normalized.substring(0, spec.normalized.length - 1)
            : spec.normalized;
        for (var i = 0; i < parts.length - 1; i++) {
          final segment = parts[i];
          currentPath = '$currentPath$sep$segment';
          final mapKey = spec.isWindows ? segment.toLowerCase() : segment;
          current = _ensureChildFolder(
            current,
            path: currentPath,
            name: segment,
            mapKey: mapKey,
          );
        }
      }
    }
    _insertFileSorted(current.files, file);
    _fileParent[file.path] = current;
    _fileCount++;
  }

  /// Removes [filePath] in O(depth) and prunes any empty ancestor folders.
  void remove(String filePath) {
    var node = _fileParent.remove(filePath);
    if (node == null) return;
    final removed = _removeFileByPath(node.files, filePath);
    if (removed) _fileCount--;
    while (node != null &&
        !identical(node, _top) &&
        node.files.isEmpty &&
        node.dirs.isEmpty) {
      final parent = node.parent;
      if (parent == null) break;
      parent.dirMap.remove(node.mapKey);
      parent.dirs.remove(node);
      _nodeByPath.remove(node.path);
      node = parent;
    }
  }

  /// All files under [folderPath] in tree order.
  List<IdeSearchFileResult> filesUnder(String folderPath) {
    final node = _nodeByPath[folderPath];
    if (node == null) return const [];
    final out = <IdeSearchFileResult>[];
    void collect(_FolderNode dir) {
      for (final child in dir.dirs) {
        collect(child);
      }
      out.addAll(dir.files);
    }

    collect(node);
    return out;
  }

  /// Ancestor folder paths of [filePath] (including compacted chain endpoints),
  /// from closest parent up to the top-level folder.
  List<String> ancestorFoldersOf(String filePath) {
    var node = _fileParent[filePath];
    if (node == null || identical(node, _top)) return const [];
    final out = <String>[];
    while (node != null && !identical(node, _top)) {
      out.add(node.path);
      node = node.parent;
    }
    return out;
  }

  /// All compacted folder paths currently present in the tree (for Collapse All).
  List<String> compactedFolderPaths() {
    final out = <String>[];
    void visit(_FolderNode parent) {
      for (final dir in parent.dirs) {
        final (leaf, _) = _compact(dir);
        out.add(leaf.path);
        visit(leaf);
      }
    }

    visit(_top);
    return out;
  }

  /// The top-level compacted folder path containing [path] (file or folder), or
  /// null if [path] is at the top level.
  String? topFolderOfPath(String path, {required bool isFolder}) {
    var node = isFolder ? _nodeByPath[path] : _fileParent[path];
    if (node == null || identical(node, _top)) return null;
    while (node!.parent != null && !identical(node.parent, _top)) {
      node = node.parent;
    }
    final (leaf, _) = _compact(node);
    return leaf.path;
  }

  /// Human-readable relative directory for list view and Copy.
  ///
  /// For multi-root workspaces, prefixes the workspace folder name (e.g.
  /// `monad/lib/ide`) instead of producing `../../../../../...`.
  String? relativeFolderOf(String filePath) {
    final match = _matchRoot(filePath);
    if (match != null) {
      final (:spec, :relative) = match;
      final parts = _splitRelative(relative);
      if (parts.length <= 1) {
        return _multiRoot ? spec.name : null;
      }
      final relDir = parts.sublist(0, parts.length - 1).join('/');
      return _multiRoot ? '${spec.name}/$relDir' : relDir;
    }
    if (_root.isEmpty) return null;
    final folder = hostRelative(hostDirname(filePath), from: _root);
    return folder == '.' ? null : folder;
  }

  /// Human-readable relative file path for Copy.
  String relativeFileOf(String filePath) {
    final match = _matchRoot(filePath);
    if (match != null) {
      final (:spec, :relative) = match;
      final normalized = relative.replaceAll(r'\', '/');
      return _multiRoot ? '${spec.name}/$normalized' : normalized;
    }
    return _root.isEmpty ? filePath : hostRelative(filePath, from: _root);
  }

  ({_RootSpec spec, String relative})? _matchRoot(String filePath) {
    for (final spec in _matchSpecs) {
      final rel = spec.relativeOf(filePath);
      if (rel != null) return (spec: spec, relative: rel);
    }
    return null;
  }

  _FolderNode _ensureRootFolder(_RootSpec spec) {
    final key = spec.normalizedLower;
    final existing = _top.dirMap[key];
    if (existing != null) return existing;
    final node = _FolderNode(
      path: spec.normalized,
      name: spec.name,
      mapKey: key,
      parent: _top,
      isRoot: true,
      rootOrder: spec.order,
    );
    _top.dirMap[key] = node;
    _nodeByPath[spec.normalized] = node;
    // Keep workspace roots in their configured order.
    var i = _top.dirs.length;
    while (i > 0 && _top.dirs[i - 1].rootOrder > node.rootOrder) {
      i--;
    }
    _top.dirs.insert(i, node);
    return node;
  }

  _FolderNode _ensureChildFolder(
    _FolderNode parent, {
    required String path,
    required String name,
    required String mapKey,
  }) {
    final existing = parent.dirMap[mapKey];
    if (existing != null) return existing;
    final node = _FolderNode(
      path: path,
      name: name,
      mapKey: mapKey,
      parent: parent,
    );
    parent.dirMap[mapKey] = node;
    _nodeByPath[path] = node;
    _insertFolderSorted(parent.dirs, node);
    return node;
  }

  static void _insertFolderSorted(List<_FolderNode> dirs, _FolderNode node) {
    var low = 0;
    var high = dirs.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      final other = dirs[mid];
      var cmp = _compareNatural(other.nameLower, node.nameLower);
      if (cmp == 0) cmp = other.name.compareTo(node.name);
      if (cmp == 0) cmp = other.path.compareTo(node.path);
      if (cmp > 0) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    dirs.insert(low, node);
  }

  static void _insertFileSorted(
    List<IdeSearchFileResult> files,
    IdeSearchFileResult file,
  ) {
    var low = 0;
    var high = files.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      final other = files[mid];
      var cmp = _compareNatural(other._basenameLower, file._basenameLower);
      if (cmp == 0) cmp = other.basename.compareTo(file.basename);
      if (cmp == 0) cmp = other.path.compareTo(file.path);
      if (cmp > 0) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    files.insert(low, file);
  }

  static bool _removeFileByPath(
    List<IdeSearchFileResult> files,
    String filePath,
  ) {
    for (var i = 0; i < files.length; i++) {
      if (files[i].path == filePath) {
        files.removeAt(i);
        return true;
      }
    }
    return false;
  }

  static List<String> _splitRelative(String relative) {
    final parts = <String>[];
    var start = 0;
    for (var i = 0; i < relative.length; i++) {
      final unit = relative.codeUnitAt(i);
      if (unit == 0x2F || unit == 0x5C) {
        if (i > start) parts.add(relative.substring(start, i));
        start = i + 1;
      }
    }
    if (start < relative.length) parts.add(relative.substring(start));
    return parts;
  }

  static (_FolderNode, String) _compact(_FolderNode dir) {
    if (dir.isRoot) return (dir, dir.name);
    var current = dir;
    if (current.files.isEmpty && current.dirs.length == 1) {
      final buffer = StringBuffer(current.name);
      while (current.files.isEmpty && current.dirs.length == 1) {
        current = current.dirs.first;
        buffer
          ..write('/')
          ..write(current.name);
      }
      return (current, buffer.toString());
    }
    return (current, current.name);
  }

  static bool _sameStrings(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// An entry in [IdeSearchRowList]: either one folder row, or a file row plus
/// its (optional) expanded matches starting at [startRow] + 1.
class _FlatEntry {
  const _FlatEntry.folder({
    required this.startRow,
    required this.depth,
    required this.path,
    required this.label,
    required this.isRoot,
    required this.expanded,
    required this.parentFolderPath,
  }) : file = null;

  const _FlatEntry.file({
    required this.startRow,
    required this.depth,
    required this.file,
    required this.expanded,
    required this.parentFolderPath,
  }) : path = '',
       label = '',
       isRoot = false;

  final int startRow;
  final int depth;
  final IdeSearchFileResult? file;
  final String path;
  final String label;
  final bool isRoot;
  final bool expanded;
  final String? parentFolderPath;
}

/// Virtualized flat index over Search results (list or tree mode).
///
/// Stores one entry per visible folder or file (never one per match), so
/// building takes O(folders + files), indexing takes O(log(folders + files)),
/// and selection lookup takes O(1) for folders/files.
class IdeSearchRowList {
  IdeSearchRowList._(
    this._entries,
    this.length,
    this.anyExpanded,
    this._folderRows,
    this._fileEntries,
  );

  /// Flat list mode: every file at depth 0, followed by its matches if expanded.
  factory IdeSearchRowList.flat(
    List<IdeSearchFileResult> results,
    Set<String> collapsedFiles,
  ) {
    final entries = <_FlatEntry>[];
    final fileEntries = <String, _FlatEntry>{};
    var row = 0;
    var anyExpanded = false;
    for (final file in results) {
      final expanded = !collapsedFiles.contains(file.path);
      if (expanded) anyExpanded = true;
      final entry = _FlatEntry.file(
        startRow: row,
        depth: 0,
        file: file,
        expanded: expanded,
        parentFolderPath: null,
      );
      entries.add(entry);
      fileEntries[file.path] = entry;
      row += expanded ? 1 + file.matches.length : 1;
    }
    return IdeSearchRowList._(entries, row, anyExpanded, const {}, fileEntries);
  }

  /// Tree mode: folders (with single-child folder chains compacted) and files.
  factory IdeSearchRowList.tree(
    IdeSearchTree tree,
    Set<String> collapsedFiles,
    Set<String> collapsedFolders,
  ) {
    final entries = <_FlatEntry>[];
    final folderRows = <String, int>{};
    final fileEntries = <String, _FlatEntry>{};
    var row = 0;
    var anyExpanded = false;

    void visit(_FolderNode parent, int depth, String? parentFolderPath) {
      for (final dir in parent.dirs) {
        final (leaf, label) = IdeSearchTree._compact(dir);
        final expanded = !collapsedFolders.contains(leaf.path);
        if (expanded) anyExpanded = true;
        folderRows[leaf.path] = row;
        entries.add(
          _FlatEntry.folder(
            startRow: row,
            depth: depth,
            path: leaf.path,
            label: label,
            isRoot: dir.isRoot,
            expanded: expanded,
            parentFolderPath: parentFolderPath,
          ),
        );
        row += 1;
        if (expanded) {
          visit(leaf, depth + 1, leaf.path);
        }
      }
      for (final file in parent.files) {
        final expanded = !collapsedFiles.contains(file.path);
        if (expanded) anyExpanded = true;
        final entry = _FlatEntry.file(
          startRow: row,
          depth: depth,
          file: file,
          expanded: expanded,
          parentFolderPath: parentFolderPath,
        );
        entries.add(entry);
        fileEntries[file.path] = entry;
        row += expanded ? 1 + file.matches.length : 1;
      }
    }

    visit(tree._top, 0, null);
    return IdeSearchRowList._(
      entries,
      row,
      anyExpanded,
      folderRows,
      fileEntries,
    );
  }

  final List<_FlatEntry> _entries;
  final Map<String, int> _folderRows;
  final Map<String, _FlatEntry> _fileEntries;

  /// Total visible row count (folders + files + expanded matches).
  final int length;

  /// Whether any visible folder or file is expanded.
  final bool anyExpanded;

  bool get isEmpty => length == 0;
  bool get isNotEmpty => length > 0;

  IdeSearchRow get first => this[0];

  /// Returns the row at [index] in O(log(folders + files)).
  IdeSearchRow operator [](int index) {
    RangeError.checkValidIndex(index, this, 'index', length);
    var low = 0;
    var high = _entries.length - 1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (_entries[mid].startRow <= index) {
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    final entry = _entries[high];
    final file = entry.file;
    if (file == null) {
      return IdeSearchFolderRow(
        path: entry.path,
        label: entry.label,
        depth: entry.depth,
        expanded: entry.expanded,
        parentFolderPath: entry.parentFolderPath,
        isRoot: entry.isRoot,
      );
    }
    final offset = index - entry.startRow;
    if (offset == 0) {
      return IdeSearchFileRow(
        file: file,
        depth: entry.depth,
        expanded: entry.expanded,
        parentFolderPath: entry.parentFolderPath,
      );
    }
    return IdeSearchMatchRow(
      file: file,
      match: file.matches[offset - 1],
      depth: entry.depth + 1,
    );
  }

  /// Row index of [selected], or -1 if hidden or absent.
  int indexOf(IdeSearchSelection? selected) => switch (selected) {
    null => -1,
    IdeSearchFolderSelection(:final path) => _folderRows[path] ?? -1,
    IdeSearchFileSelection(:final path) => _fileEntries[path]?.startRow ?? -1,
    IdeSearchMatchSelection(:final path, :final match) => () {
      final entry = _fileEntries[path];
      if (entry == null || !entry.expanded) return -1;
      final at = entry.file!.matches.indexOf(match);
      return at < 0 ? -1 : entry.startRow + 1 + at;
    }(),
  };

  /// All files in their visual order (top to bottom), regardless of collapse.
  /// Used for F4 / Shift+F4 match navigation in tree mode.
  static List<IdeSearchFileResult> filesInTreeOrder(IdeSearchTree tree) {
    final out = <IdeSearchFileResult>[];
    void visit(_FolderNode node) {
      for (final dir in node.dirs) {
        visit(dir);
      }
      out.addAll(node.files);
    }

    visit(tree._top);
    return out;
  }
}
