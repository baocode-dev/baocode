/*---------------------------------------------------------------------------------------------
 *  Copyright (c) Microsoft Corporation. All rights reserved.
 *  Licensed under the MIT License. See License.txt in the project root for license information.
 *--------------------------------------------------------------------------------------------*/

import 'dart:async';
import 'dart:collection' show UnmodifiableSetView;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb, listEquals, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../base/smooth_scroll.dart';
import '../chat/composer/composer_files.dart';
import '../chat/composer/file_drag.dart';
import '../chat/composer/file_drop.dart';
import '../keybindings/keybinding_service.dart';
import '../l10n/l10n.dart';
import '../platform/app_paths.dart';
import '../platform/local_paths.dart'
    if (dart.library.io) '../platform/local_paths_io.dart'
    as local;
import '../theme/app_theme.dart' show AppColors;
import '../theme/codicons.dart';
import 'host_paths.dart';
import 'ide_hover.dart';
import '../theme/material_file_icons.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/islands.dart';
import '../workspace/window_controls.dart';

import 'package:bao_editor/monaco/vs/base/common/labels.dart';

import 'explorer_compact_folders.dart';
import 'explorer_excludes.dart';
import 'explorer_history.dart';
import 'file_service.dart';
import 'git/git_model.dart';
import 'git/git_repository.dart';
import 'ide_commands.dart';
import 'ide_dialog.dart';
import 'ide_input.dart';
import 'ide_list.dart';
import 'ide_menu.dart';
import 'save_copy.dart';
import 'transfer_progress.dart';

/// One folder segment of a compacted explorer row (e.g. `java`, `com`, `app`
/// in `java/com/app`).
@immutable
class IdeExplorerSegment {
  const IdeExplorerSegment({required this.path, required this.name});

  final String path;
  final String name;
}

/// One visible row of the explorer tree.
@immutable
class IdeExplorerRow {
  const IdeExplorerRow({
    required this.path,
    required this.name,
    required this.depth,
    required this.isDirectory,
    this.expanded = false,
    this.message,
    this.error,
    this.isRoot = false,
    this.segments = const [],
    this.isSymbolicLink = false,
    this.linkTarget,
    this.linkBroken = false,
  });

  final String path;
  final String name;
  final int depth;
  final bool isDirectory;
  final bool expanded;

  /// A folder of a multi-folder workspace, at the top of the tree: not
  /// renamed, moved nor deleted from it, only taken out of the workspace.
  final bool isRoot;

  /// A non-selectable note under a folder instead of an entry: the error
  /// reading it.
  final String? message;

  /// What reading the folder failed with, for [message].
  final Object? error;

  /// The compacted folder chain (top-most first, [path] last) when single-child
  /// folders are combined into one row; empty for files and uncompacted rows.
  final List<IdeExplorerSegment> segments;

  /// Whether this entry is a symbolic link. The path is the link itself.
  final bool isSymbolicLink;

  /// The link's target when [isSymbolicLink] and it is known.
  final String? linkTarget;

  /// Whether the link's target does not exist.
  final bool linkBroken;

  /// Whether this row combines two or more nested single-child folders.
  bool get isCompacted => segments.length > 1;

  /// The path of the top-most folder in this row (same as [path] unless
  /// compacted).
  String get topPath => segments.isEmpty ? path : segments.first.path;

  /// Whether [target] is this row's path or any folder segment in its chain.
  bool containsPath(String target) =>
      path == target || segments.any((segment) => segment.path == target);
}

/// The explorer's tree state, kept by the workbench so the expansion survives
/// switching side views and other parts (tabs, breadcrumbs) can reveal paths.
///
/// Entry paths are joined onto [root] from their names, so they match the
/// workspace's document paths even when [root] contains symlinks.
class IdeExplorerController extends ChangeNotifier {
  IdeExplorerController({
    required this.files,
    required String root,
    Stream<void> Function(String directory)? watch,
    List<String> roots = const [],
    p.Context? paths,
    IdeExplorerExcludes excludes = IdeExplorerExcludes.none,
    bool? compactFolders,
  }) : paths = paths ?? p.context,
       // A private field with a setter, so the parameter cannot be an
       // initializing formal.
       // ignore: prefer_initializing_formals
       _excludes = excludes,
       _compactFoldersOverride = compactFolders,
       root = (paths ?? p.context).normalize(root),
       _watchDirectory =
           watch ??
           switch (files) {
             final IdeHostFiles files => files.watchDirectory,
             _ => watchDirectory,
           } {
    if (_compactFoldersOverride == null) {
      ExplorerCompactFolders.on.addListener(_compactFoldersChanged);
    }
    unawaited(_load(this.root));
    this.roots = roots;
    _watchExpanded();
  }

  final IdeFileService files;
  final String root;
  final p.Context paths;

  /// Explicit override for compact folders; null follows
  /// [ExplorerCompactFolders.on].
  bool? _compactFoldersOverride;

  /// Whether single-child folders are compressed into one row (`a/b/c`).
  bool get compactFolders =>
      _compactFoldersOverride ?? ExplorerCompactFolders.on.value;

  set compactFolders(bool value) {
    final before = compactFolders;
    if (_compactFoldersOverride == null) {
      ExplorerCompactFolders.on.removeListener(_compactFoldersChanged);
    }
    _compactFoldersOverride = value;
    if (before == value) return;
    _changed();
    if (value) _compactExpanded();
  }

  void _compactFoldersChanged() {
    if (_disposed || _compactFoldersOverride != null) return;
    _changed();
    if (compactFolders) _compactExpanded();
  }

  /// Directory where a compacted chain must stop so an inline New File/Folder
  /// input can be shown directly under it.
  String? get uncompactParent => _uncompactParent;
  String? _uncompactParent;

  set uncompactParent(String? path) {
    if (_uncompactParent == path) return;
    _uncompactParent = path;
    _changed();
  }

  static const _maxCompactDepth = 64;

  /// The files and folders the tree leaves out (see
  /// [IdeExplorerExcludes]).
  IdeExplorerExcludes get excludes => _excludes;
  IdeExplorerExcludes _excludes;

  /// Shows [excludes] (the setting changed): the rows are made again.
  set excludes(IdeExplorerExcludes excludes) {
    if (_excludes == excludes) return;
    _excludes = excludes;
    _changed();
  }

  /// Whether [path] is shown: not among [excludes]. A hidden folder is not
  /// descended into, so what is under it is left out with it.
  bool _shown(String path) =>
      _excludes.isEmpty || !_excludes.hides(path, rootOf(path), paths);

  /// A multi-folder workspace's folders, the tree's top rows in place of
  /// [root]'s entries (as VS Code lists workspace folders); none for a
  /// folder's project.
  List<String> get roots => _roots;
  List<String> _roots = const [];

  /// Shows [roots] at the top of the tree: those added expanded, as VS
  /// Code opens them.
  set roots(List<String> roots) {
    final normalized = [for (final root in roots) paths.normalize(root)];
    if (listEquals(normalized, _roots)) return;
    for (final root in normalized) {
      if (!_roots.contains(root)) {
        _expanded.add(root);
        unawaited(_load(root));
      }
    }
    _expanded.removeWhere(
      (path) => !_inTree(path, normalized) && paths.isWithin(root, path),
    );
    _roots = normalized;
    _changed();
  }

  /// Whether [path] is a row's: under [roots], or [root] for a folder.
  bool _inTree(String path, List<String> roots) => roots.isEmpty
      ? paths.isWithin(root, path)
      : roots.any((r) => r == path || paths.isWithin(r, path));

  /// Whether [path] is in the tree: under [root], or a workspace folder.
  bool shows(String path) => _inTree(paths.normalize(path), _roots);

  /// Whether [path] is a workspace folder: the top of a tree.
  bool isRoot(String path) => path == root || _roots.contains(path);

  /// The top of [path]'s tree: its workspace folder, or [root].
  String rootOf(String path) {
    for (final root in _roots) {
      if (root == path || paths.isWithin(root, path)) return root;
    }
    return root;
  }

  /// Whether [path] is a folder with a row: one that may hold others
  /// selected (a workspace folder's, but not [root]).
  bool isFolderRow(String path) => _roots.isEmpty
      ? path != root && paths.isWithin(root, path)
      : _inTree(path, _roots);

  /// Where new items go when no row says: [root], or the first workspace
  /// folder.
  String get defaultFolder => _roots.firstOrNull ?? root;

  /// The root and the expanded folders, watched so the tree shows files
  /// made, moved or deleted outside it (an agent's, a terminal's), as VS
  /// Code's explorer follows its file watcher.
  final Stream<void> Function(String directory) _watchDirectory;
  final Map<String, StreamSubscription<void>> _watches = {};
  final Set<String> _changedDirectories = {};
  Timer? _changesTimer;
  final Map<String, List<IdeFile>> _children = {};
  final Map<String, Object> _errors = {};

  /// The file operations done here, to undo and redo.
  final ExplorerHistory history = ExplorerHistory();
  final Set<String> _expanded = {};
  final Map<String, Future<void>> _loads = {};
  List<IdeExplorerRow>? _rows;
  final IdeListSelection<String> _listSelection = IdeListSelection<String>();
  int _revealRequest = 0;
  bool _disposed = false;

  /// The focused row's path, if any (upstream's focus, as distinct from the
  /// selection): the one the keys move from, and which is acted on alone
  /// when it is not in the [selection].
  String? get selected => _listSelection.focused;

  /// The selected rows' paths: the focused one's alone, unless a modifier
  /// click or Shift with the arrows selected more.
  Set<String> get selection => UnmodifiableSetView(_listSelection.values);

  bool isSelected(String path) => _listSelection.values.contains(path);

  /// Whether [row] (or any segment of a compacted row) is in the selection.
  bool isRowSelected(IdeExplorerRow row) =>
      _listSelection.values.contains(row.path) ||
      row.segments.any(
        (segment) => _listSelection.values.contains(segment.path),
      );

  /// The visible row whose path or compacted segment matches [path].
  IdeExplorerRow? rowContaining(String? path) {
    if (path == null) return null;
    for (final row in rows) {
      if (row.message == null && row.containsPath(path)) return row;
    }
    return null;
  }

  /// Increments whenever the selection should be scrolled into view.
  int get revealRequest => _revealRequest;

  bool isExpanded(String path) => _expanded.contains(path);

  /// Rows in display order: expanded folders followed by their children.
  List<IdeExplorerRow> get rows => _rows ??= _buildRows();

  /// If [directory] has loaded without error and its only visible entry is a
  /// directory, returns that child directory; otherwise null.
  ({String path, String name})? _singleChildDirectory(String directory) {
    if (_errors.containsKey(directory)) return null;
    final entries = _children[directory];
    if (entries == null) return null;
    IdeFile? only;
    for (final entry in entries) {
      final path = paths.join(directory, entry.name);
      if (!_shown(path)) continue;
      if (only != null || !entry.isDirectory) return null;
      only = entry;
    }
    if (only == null) return null;
    return (path: paths.join(directory, only.name), name: only.name);
  }

  IdeFile? _listedChild(String directory, String name) {
    for (final entry in _children[directory] ?? const <IdeFile>[]) {
      if (entry.name == name) return entry;
    }
    return null;
  }

  /// Link info for [entry], or for a later folder in a compacted [segments]
  /// chain when the top folder itself is not a link.
  ({bool isSymbolicLink, String? linkTarget, bool linkBroken}) _symlinkOf(
    IdeFile entry,
    List<IdeExplorerSegment> segments,
  ) {
    if (entry.isSymbolicLink) {
      return (
        isSymbolicLink: true,
        linkTarget: entry.linkTarget,
        linkBroken: entry.linkBroken,
      );
    }
    for (final segment in segments.skip(1)) {
      final child = _listedChild(paths.dirname(segment.path), segment.name);
      if (child != null && child.isSymbolicLink) {
        return (
          isSymbolicLink: true,
          linkTarget: child.linkTarget,
          linkBroken: child.linkBroken,
        );
      }
    }
    return (isSymbolicLink: false, linkTarget: null, linkBroken: false);
  }

  List<IdeExplorerRow> _buildRows() {
    final rows = <IdeExplorerRow>[];
    final compact = compactFolders;
    void add(String directory, int depth) {
      if (_errors[directory] case final error?) {
        rows.add(
          IdeExplorerRow(
            path: '$directory${paths.separator}',
            name: '',
            depth: depth,
            isDirectory: false,
            message: '$error',
            error: error,
          ),
        );
        return;
      }
      for (final entry in _children[directory] ?? const <IdeFile>[]) {
        final path = paths.join(directory, entry.name);
        // A hidden one is left out with everything under it.
        if (!_shown(path)) continue;
        if (!entry.isDirectory) {
          rows.add(
            IdeExplorerRow(
              path: path,
              name: entry.name,
              depth: depth,
              isDirectory: false,
              isSymbolicLink: entry.isSymbolicLink,
              linkTarget: entry.linkTarget,
              linkBroken: entry.linkBroken,
            ),
          );
          continue;
        }
        if (!compact) {
          final expanded = _expanded.contains(path);
          rows.add(
            IdeExplorerRow(
              path: path,
              name: entry.name,
              depth: depth,
              isDirectory: true,
              expanded: expanded,
              isSymbolicLink: entry.isSymbolicLink,
              linkTarget: entry.linkTarget,
              linkBroken: entry.linkBroken,
            ),
          );
          if (expanded) add(path, depth + 1);
          continue;
        }
        final segments = <IdeExplorerSegment>[
          IdeExplorerSegment(path: path, name: entry.name),
        ];
        var current = path;
        while (segments.length < _maxCompactDepth &&
            current != _uncompactParent) {
          final next = _singleChildDirectory(current);
          if (next == null) break;
          segments.add(IdeExplorerSegment(path: next.path, name: next.name));
          current = next.path;
        }
        final expanded = _expanded.contains(current);
        final compacted = segments.length > 1;
        final link = _symlinkOf(entry, segments);
        rows.add(
          IdeExplorerRow(
            path: current,
            name: compacted
                ? [for (final segment in segments) segment.name].join('/')
                : entry.name,
            depth: depth,
            isDirectory: true,
            expanded: expanded,
            segments: compacted ? segments : const [],
            isSymbolicLink: link.isSymbolicLink,
            linkTarget: link.linkTarget,
            linkBroken: link.linkBroken,
          ),
        );
        if (expanded) add(current, depth + 1);
      }
    }

    if (_roots.isEmpty) {
      add(root, 0);
      return rows;
    }
    for (final folder in _roots) {
      final expanded = _expanded.contains(folder);
      rows.add(
        IdeExplorerRow(
          path: folder,
          name: paths.basename(folder),
          depth: 0,
          isDirectory: true,
          expanded: expanded,
          isRoot: true,
        ),
      );
      if (expanded) add(folder, 1);
    }
    return rows;
  }

  void _changed() {
    if (_disposed) return;
    _rows = null;
    _watchExpanded();
    notifyListeners();
  }

  /// The root, expanded folders, and intermediate folders of visible compacted
  /// chains (so adding a sibling splits the chain live).
  Set<String> get _watchedDirectories {
    final directories = <String>{root, ..._expanded};
    if (compactFolders) {
      for (final row in rows) {
        if (!row.isCompacted) continue;
        for (var i = 0; i < row.segments.length - 1; i++) {
          directories.add(row.segments[i].path);
        }
      }
    }
    return directories;
  }

  /// Watches the root and the expanded folders (plus intermediate folders of
  /// visible compacted chains), and no others.
  void _watchExpanded() {
    final directories = _watchedDirectories;
    for (final directory in _watches.keys.toList()) {
      if (!directories.contains(directory)) {
        unawaited(_watches.remove(directory)!.cancel());
      }
    }
    for (final directory in directories) {
      if (_watches.containsKey(directory)) continue;
      _watches[directory] = _watchDirectory(directory).listen((_) {
        _changedDirectories.add(directory);
        // Read at most once per [_changesDelay], even while a build or an
        // install keeps writing.
        _changesTimer ??= Timer(_changesDelay, _reloadChanged);
      });
      // Unwatched while collapsed: what was read then may be stale.
      if (_children.containsKey(directory)) {
        unawaited(_load(directory, force: true));
      }
    }
  }

  static const _changesDelay = Duration(milliseconds: 200);

  void _reloadChanged() {
    _changesTimer = null;
    final directories = {..._changedDirectories};
    _changedDirectories.clear();
    for (final directory in directories) {
      if (_watches.containsKey(directory)) {
        unawaited(_load(directory, force: true));
      }
    }
  }

  Future<void> _load(
    String directory, {
    bool force = false,
    bool autoCompact = true,
  }) {
    if (!force && _children.containsKey(directory)) return Future.value();
    return _loads[directory] ??= () async {
      var failed = false;
      try {
        final entries = await files.list(directory);
        _children[directory] = entries;
        _errors.remove(directory);
      } catch (error) {
        failed = true;
        _errors[directory] = error;
      } finally {
        _loads.remove(directory);
        _changed();
      }
      if (!failed && autoCompact) _compactAfterLoad(directory);
    }();
  }

  void _compactAfterLoad(String directory) {
    if (_disposed || !compactFolders) return;
    if (!_expanded.contains(directory) || directory == _uncompactParent) return;
    final next = _singleChildDirectory(directory);
    if (next == null || _children.containsKey(next.path)) return;
    unawaited(expand(next.path));
  }

  void _compactExpanded() {
    if (_disposed || !compactFolders) return;
    for (final directory in _expanded.toList()) {
      if (directory == _uncompactParent) continue;
      final next = _singleChildDirectory(directory);
      if (next != null && !_children.containsKey(next.path)) {
        unawaited(expand(next.path));
      }
    }
  }

  void _advanceSelection(String from, String to) {
    var changed = false;
    if (_listSelection.focused == from) {
      _listSelection.focused = to;
      changed = true;
    }
    if (_listSelection.anchor == from) {
      _listSelection.anchor = to;
      changed = true;
    }
    if (_listSelection.values.remove(from)) {
      _listSelection.values.add(to);
      changed = true;
    }
    if (changed) _changed();
  }

  Future<void> expand(String directory) async {
    // Re-expanding a collapsed compact chain marks its intermediate segments
    // expanded too, so turning compactFolders off keeps the path open.
    var changed = false;
    final existing = rowContaining(directory);
    if (existing != null && existing.isCompacted) {
      for (final segment in existing.segments) {
        if (_expanded.add(segment.path)) changed = true;
        if (segment.path == directory) break;
      }
    }
    var current = directory;
    var depth = 0;
    while (true) {
      if (_expanded.add(current) || changed) {
        changed = false;
        _changed();
      }
      await _load(current, autoCompact: false);
      if (_disposed || !compactFolders) return;
      if (current == _uncompactParent || !_expanded.contains(current)) return;
      if (++depth >= _maxCompactDepth) return;
      final next = _singleChildDirectory(current);
      if (next == null) return;
      _advanceSelection(current, next.path);
      current = next.path;
    }
  }

  void collapse(String directory) {
    final row = rowContaining(directory);
    var removed = _expanded.remove(directory);
    if (row != null && row.isCompacted) {
      for (final segment in row.segments) {
        if (_expanded.remove(segment.path)) removed = true;
      }
    }
    if (!removed) return;
    _listSelection.values.removeWhere(
      (path) => paths.isWithin(directory, path),
    );
    if (_listSelection.focused case final focused?
        when paths.isWithin(directory, focused)) {
      _listSelection.focused = directory;
    }
    _changed();
  }

  Future<void> toggle(String directory) => _expanded.contains(directory)
      ? Future.sync(() => collapse(directory))
      : expand(directory);

  /// Collapses every folder.
  void collapseAll() {
    if (_expanded.isEmpty) return;
    _expanded.clear();
    _rows = null;
    final shown = {
      for (final row in rows) ...[
        row.path,
        for (final segment in row.segments) segment.path,
      ],
    };
    if (_listSelection.focused case final selected?
        when !shown.contains(selected)) {
      _listSelection.focused = null;
    }
    _listSelection.values.retainWhere(shown.contains);
    _changed();
  }

  /// Focuses and selects [path] alone (none for null), as a click does.
  void select(String? path, {bool reveal = false}) {
    if (!reveal &&
        _listSelection.focused == path &&
        setEquals(_listSelection.values, {?path})) {
      return;
    }
    _listSelection.select(path);
    if (reveal) _revealRequest++;
    _changed();
  }

  /// Adds [path] to the selection, or takes it out, and focuses it, as a
  /// Cmd (Ctrl) click does.
  void toggleSelection(String path) {
    _listSelection.toggle(path);
    _changed();
  }

  /// Selects the rows from the last one clicked to [path] and focuses it,
  /// as a Shift click or Shift with the arrows does.
  void selectRange(String path, {bool reveal = false}) {
    final visible = [
      for (final row in rows)
        if (row.message == null) row.path,
    ];
    final target = rowContaining(path)?.path ?? path;
    if (!visible.contains(target)) return;
    if (_listSelection.anchor case final anchor?
        when !visible.contains(anchor)) {
      if (rowContaining(anchor) case final anchoredRow?) {
        _listSelection.anchor = anchoredRow.path;
      }
    }
    _listSelection.range(target, visible);
    if (reveal) _revealRequest++;
    _changed();
  }

  /// Selects every row shown (`list.selectAll`).
  void selectAll() {
    final paths = [
      for (final row in rows)
        if (row.message == null) row.path,
    ];
    if (paths.isEmpty) return;
    _listSelection.selectAll(paths);
    _changed();
  }

  /// Expands the folders above [path], then selects and scrolls to it.
  Future<void> reveal(String path) async {
    final target = paths.normalize(path);
    if (target == root || !_inTree(target, _roots)) return;
    final top = rootOf(target);
    if (top == target) return select(target, reveal: true);
    final parts = paths.split(paths.relative(target, from: top));
    var directory = top;
    if (top != root && _expanded.add(top)) _changed();
    await _load(directory, autoCompact: false);
    for (final part in parts.take(parts.length - 1)) {
      directory = paths.join(directory, part);
      if (_expanded.add(directory)) _changed();
      await _load(directory, autoCompact: false);
      if (_disposed) return;
    }
    select(target, reveal: true);
  }

  /// Re-reads the root and every expanded folder, keeping the expansion.
  Future<void> refresh() async {
    final directories = _watchedDirectories.toList();
    await Future.wait([
      for (final directory in directories) _load(directory, force: true),
    ]);
  }

  /// [directory]'s entries, once read.
  List<IdeFile>? childrenOf(String directory) => _children[directory];

  /// What was cut or copied, to paste into a folder (the explorer's own
  /// clipboard, as VS Code keeps one).
  IdeExplorerClipboard? clipboard;

  /// Forgets [path] and what was under it (after a move or delete), so
  /// folders re-read and the expansion does not point at nothing.
  void forget(String path) {
    bool under(String other) => other == path || paths.isWithin(path, other);
    _expanded.removeWhere(under);
    _children.removeWhere((directory, _) => under(directory));
    if (_listSelection.focused case final selected? when under(selected)) {
      _listSelection.focused = null;
    }
    if (_listSelection.anchor case final anchor? when under(anchor)) {
      _listSelection.anchor = null;
    }
    _listSelection.values.removeWhere(under);
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_compactFoldersOverride == null) {
      ExplorerCompactFolders.on.removeListener(_compactFoldersChanged);
    }
    _changesTimer?.cancel();
    for (final watch in _watches.values) {
      unawaited(watch.cancel());
    }
    _watches.clear();
    super.dispose();
  }
}

/// What was cut or copied in an explorer, and what the system's clipboard
/// held once it was: files copied there since (in Finder, in Explorer, in
/// another tree) are what a paste puts in instead.
class IdeExplorerClipboard {
  IdeExplorerClipboard(this.files, {required this.cut, required this.system});

  final List<ComposerFile> files;
  final bool cut;

  /// The paths on the system's clipboard once [files] were cut or copied.
  final Future<Set<String>> system;
}

/// The files and folders on the system's clipboard; none when it cannot be
/// read.
Future<List<ComposerFile>> _systemClipboardFiles({
  bool materialize = true,
  bool useClearedFallback = true,
}) async {
  try {
    return await WindowControls.readPasteboardFiles(
      materialize: materialize,
      useClearedFallback: useClearedFallback,
    );
  } on PlatformException {
    return const [];
  }
}

Set<String> _pathsOf(List<ComposerFile> files) => {
  for (final file in files) p.normalize(file.path),
};

/// The file tree, as VS Code's explorer: chevrons, file icons, indent
/// guides, Git's colors and letters, selection that follows the active
/// editor, keyboard navigation while focused, and the context menu's file
/// operations (new, rename and delete in place, cut, copy and paste, with
/// the system's clipboard too).
///
/// Adapted from VS Code 6a598d4a13031703d483d103c1d934a36ad27971:
/// src/vs/workbench/contrib/files/browser (fileActions.ts,
/// fileActions.contribution.ts, views/explorerViewer.ts) and the Git
/// extension's decorations (extensions/git/src/decorationProvider.ts).
///
/// Deviations: items drag only onto the chat's composer (not to move
/// them), and deleting cannot be undone from the editor. Copied, local
/// items are on the system's clipboard too, and files copied there (in
/// Finder, in Explorer) paste in as copies, onto a remote project's host
/// too. Where no workbench runs its keybindings (the chat's side panel), it
/// runs those of its own commands itself.
class IdeExplorer extends StatefulWidget {
  const IdeExplorer({
    super.key,
    required this.controller,
    required this.onOpen,
    this.onPin,
    this.focusNode,
    this.git,
    this.onMoved,
    this.onDeleted,
    this.unsavedIn,
    this.trash,
    this.onError,
    this.onOpenInDefaultApp,
    this.onFindInFolder,
    this.isTodoExcluded,
    this.onToggleTodoExclude,
    this.onShowHistory,
    this.onShowLocalHistory,
    this.onCompareFiles,
    this.onOpenInTerminal,
    this.onAddToChat,
    this.isBound,
    this.local = true,
    this.repositories = const [],
    this.onAddFolder,
    this.onRemoveFolder,
    this.background,
  });

  final IdeExplorerController controller;

  /// What it is on; the side bar's by default.
  final Color? background;

  /// A multi-folder workspace's repositories, for the rows' colors and
  /// letters in place of [git]'s: each path's, that of the folder it is in.
  final List<IdeGitRepository> repositories;

  /// Add Folder to Workspace...; none for a folder's project.
  final VoidCallback? onAddFolder;

  /// Remove Folder from Workspace, of a workspace folder's row.
  final ValueChanged<String>? onRemoveFolder;

  /// Whether the files are this machine's: a remote project's are not
  /// shown in the file manager.
  final bool local;

  /// Opens a file; [focusEditor] when opened from the keyboard.
  final void Function(String path, bool focusEditor) onOpen;

  /// A double click on a file, after the click that opened it: pins that
  /// preview by path. None: the second click is another click.
  final ValueChanged<String>? onPin;
  final FocusNode? focusNode;

  /// For the rows' colors and letters.
  final IdeGitRepository? git;

  /// A file or folder was renamed or moved (cut and pasted).
  final void Function(String from, String to)? onMoved;
  final ValueChanged<String>? onDeleted;

  /// How many files in a file or folder have unsaved changes.
  final int Function(String path)? unsavedIn;

  /// Moves a file to the Trash (true once it did); null where there is
  /// none, and files are deleted permanently.
  final Future<bool> Function(String path)? trash;
  final ValueChanged<Object>? onError;

  /// Open in Default App: hands a file to the app the system opens it
  /// with; none where there is no such app.
  final ValueChanged<String>? onOpenInDefaultApp;

  /// Find in Folder...: searches in a folder.
  final ValueChanged<String>? onFindInFolder;

  /// Whether a file or folder is currently ignored in Todo Tree.
  final bool Function(String path, {required bool isDirectory})? isTodoExcluded;

  /// Toggles whether a file or folder is ignored in Todo Tree.
  final void Function(String path, {required bool isDirectory})?
  onToggleTodoExclude;

  /// Shows the Git log of a file or folder: Show History.
  final ValueChanged<String>? onShowHistory;

  /// Show Local History: a file's versions as saved, apart from Git.
  final ValueChanged<String>? onShowLocalHistory;

  /// Compares two files, the first's text against the second's (JetBrains'
  /// Compare Files, VS Code's Compare with Selected), or two folders.
  final void Function(String original, String modified, {bool folders})?
  onCompareFiles;

  /// Open in Terminal: opens a terminal in the folder, or in the one
  /// holding the file; null where there are no terminals.
  final ValueChanged<String>? onOpenInTerminal;

  /// Add to Chat: puts the clicked (or selected) files and folders into the
  /// chat's composer; null where there is no chat.
  final ValueChanged<List<ComposerFile>>? onAddToChat;

  /// Whether a keybinding has a key: the explorer leaves it to the
  /// workbench, which runs its command (see [IdeExplorerState.contextKey]).
  final bool Function(KeyEvent event)? isBound;

  static const rowHeight = 22.0;
  static const indent = 12.0;

  @override
  State<IdeExplorer> createState() => IdeExplorerState();
}

/// An inline input in the tree: a new file or folder in [parent], or a
/// rename of [renaming].
class _ExplorerEdit {
  const _ExplorerEdit.create(this.parent, {required this.directory})
    : renaming = null;
  _ExplorerEdit.rename(
    String this.renaming, {
    required this.parent,
    required this.directory,
  });

  final String parent;
  final bool directory;
  final String? renaming;
}

class IdeExplorerState extends State<IdeExplorer>
    with IdeKeyboardList<IdeExplorer> {
  final ScrollController _scroll = SmoothScrollController();
  FocusNode? _ownFocusNode;
  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownFocusNode ??= FocusNode(debugLabel: 'explorer'));
  int _revealed = 0;
  _ExplorerEdit? _edit;

  IdeExplorerController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_changed);
    widget.git?.addListener(_changed);
    for (final repository in widget.repositories) {
      repository.addListener(_changed);
    }
    _focusNode.addListener(_focusChanged);
    _revealed = _controller.revealRequest;
    if (_controller.selected != null) _scheduleReveal();
  }

  @override
  void didUpdateWidget(IdeExplorer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
    if (oldWidget.git != widget.git) {
      oldWidget.git?.removeListener(_changed);
      widget.git?.addListener(_changed);
    }
    if (!listEquals(oldWidget.repositories, widget.repositories)) {
      for (final repository in oldWidget.repositories) {
        repository.removeListener(_changed);
      }
      for (final repository in widget.repositories) {
        repository.addListener(_changed);
      }
    }
  }

  /// The file or folder Select for Compare chose, to compare another of
  /// its kind with.
  ({String path, bool folder})? _selectedForCompare;

  @override
  void dispose() {
    if (_edit != null) _controller.uncompactParent = null;
    _controller.removeListener(_changed);
    widget.git?.removeListener(_changed);
    for (final repository in widget.repositories) {
      repository.removeListener(_changed);
    }
    _focusNode.removeListener(_focusChanged);
    _ownFocusNode?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _focusChanged() {
    if (mounted) setState(() {});
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    if (_controller.revealRequest != _revealed) {
      _revealed = _controller.revealRequest;
      _scheduleReveal();
    }
  }

  void _report(Object error) {
    // Given up by the user: nothing to tell.
    if (error is TransferCancelledException) return;
    widget.onError?.call(error);
  }

  void _scheduleReveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final selected = _controller.selected;
      if (selected == null) return;
      final index = _controller.rows.indexWhere(
        (row) => row.containsPath(selected),
      );
      if (index < 0) return;
      final top = index * IdeExplorer.rowHeight;
      ideRevealRange(_scroll, top, top + IdeExplorer.rowHeight);
    });
  }

  void _activate(IdeExplorerRow row, {required bool keyboard}) {
    if (row.message != null) return;
    _controller.select(row.path);
    if (row.isDirectory) {
      unawaited(_controller.toggle(row.path));
    } else {
      widget.onOpen(row.path, keyboard);
    }
  }

  /// A click: with Shift, selects the rows from the last one clicked; with
  /// Cmd (Ctrl), adds the row to the selection or takes it out; else opens
  /// it (upstream's `multiSelectModifier`, `ctrlCmd`). Clicking an intermediate
  /// segment of an expanded compacted folder selects that segment without
  /// collapsing the row, so F2 / Delete / New File target it directly.
  void _click(IdeExplorerRow row, {IdeExplorerSegment? segment}) {
    if (row.message != null) return;
    final targetPath = segment?.path ?? row.path;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isShiftPressed) {
      _controller.selectRange(row.path);
    } else if (ideUsesMacKeys
        ? keyboard.isMetaPressed
        : keyboard.isControlPressed) {
      _controller.toggleSelection(targetPath);
    } else if (row.isCompacted &&
        row.expanded &&
        segment != null &&
        segment.path != row.path) {
      _controller.select(segment.path);
    } else {
      _activate(row, keyboard: false);
    }
  }

  IdeExplorerRow? get _selectedRow =>
      _controller.rowContaining(_controller.selected);

  /// The effective resource for file operations on [row]: for a compacted row,
  /// resolves [segment] (or the currently focused segment, defaulting to the
  /// last segment) so operations act on that single folder rather than the
  /// joined display label.
  IdeExplorerRow _targetRow(IdeExplorerRow row, [IdeExplorerSegment? segment]) {
    if (!row.isCompacted) return row;
    final target =
        segment ??
        row.segments
            .where((item) => item.path == _controller.selected)
            .firstOrNull ??
        row.segments.last;
    return IdeExplorerRow(
      path: target.path,
      name: target.name,
      depth: row.depth,
      isDirectory: true,
      expanded: row.expanded,
      isRoot: row.isRoot,
    );
  }

  IdeExplorerRow? get _selectedTarget => switch (_selectedRow) {
    final row? => _targetRow(row),
    null => null,
  };

  /// What a command or the menu acts on for [row] (the focused row when
  /// null): the selection when [row] is in it, else [row] alone; of the
  /// selection, none under another selected folder (upstream
  /// `getMultiSelectedResources` and `distinctParents`).
  List<IdeExplorerRow> _targets([IdeExplorerRow? row]) {
    row ??= _selectedTarget;
    if (row == null) return const [];
    final selection = _controller.selection;
    if (selection.length < 2 || !selection.contains(row.path)) return [row];
    bool underSelected(String path) {
      for (
        var parent = _controller.paths.dirname(path);
        _controller.isFolderRow(parent);
        parent = _controller.paths.dirname(parent)
      ) {
        if (selection.contains(parent)) return true;
      }
      return false;
    }

    final result = <IdeExplorerRow>[];
    for (final visible in _controller.rows) {
      if (visible.message != null) continue;
      if (!visible.isCompacted) {
        if (selection.contains(visible.path) && !underSelected(visible.path)) {
          result.add(visible);
        }
        continue;
      }
      for (final segment in visible.segments) {
        if (selection.contains(segment.path) && !underSelected(segment.path)) {
          result.add(_targetRow(visible, segment));
        }
      }
    }
    return result;
  }

  /// The folder new items go in for [row]: itself, or its parent (the
  /// root for none).
  String _folderOf(IdeExplorerRow? row) => row == null
      ? _controller.defaultFolder
      : row.isDirectory
      ? row.path
      : _controller.paths.dirname(row.path);

  // --- Commands ------------------------------------------------------------
  // What the explorer's keybindings run, under upstream's ids: the file
  // operations of fileActions.contribution.ts (`explorer.newFile`,
  // `renameFile`, `moveFileToTrash`, `filesExplorer.copy`…) and the list
  // commands of listCommands.ts (`list.focusDown`, `list.expand`…). The
  // workbench resolves the keys (default_keybindings.dart), so keymaps and
  // keybindings.json decide them.

  /// Whether a keybinding has [event]: it is left to the workbench, which
  /// runs it, or, with none ([IdeExplorer.isBound] null), run here when it
  /// is one of [_commands]. A navigation key none has is kept, as
  /// upstream's list keeps it, rather than moving the focus out.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || _edit != null) return KeyEventResult.ignored;
    if (widget.isBound case final isBound?) {
      if (isBound(event)) return KeyEventResult.ignored;
    } else if (_runKeybinding(event)) {
      return KeyEventResult.handled;
    }
    return ideListNavigationKeys.contains(event.logicalKey)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  /// Runs the command of [event]'s keybinding, when it is one of
  /// [_commands]; whether it did.
  bool _runKeybinding(KeyEvent event) {
    final commands = _commands;
    final resolution = KeybindingService.instance.resolveEvent(
      event,
      context: _focusedContextKey,
      canRun: (item) => commands.containsKey(item.command),
    );
    if (resolution is! KeybindingFound) return false;
    commands[resolution.command]!(resolution.item.entry.args);
    return true;
  }

  /// The explorer's commands its keybindings run where no workbench runs
  /// them, by upstream's ids, given their arguments.
  Map<String, void Function(Object? args)> get _commands {
    // `list.focusDown` / `list.focusUp`'s argument: how many rows.
    int rows(Object? args) => args is num ? args.toInt() : 1;
    return {
      'explorer.newFile': (_) => unawaited(startCreate(directory: false)),
      'explorer.newFolder': (_) => unawaited(startCreate(directory: true)),
      'renameFile': (_) => renameSelected(),
      'moveFileToTrash': (_) => unawaited(deleteSelected()),
      'deleteFile': (_) => unawaited(deleteSelected(permanently: true)),
      'filesExplorer.copy': (_) => copySelected(),
      'filesExplorer.cut': (_) => copySelected(cut: true),
      'filesExplorer.paste': (_) => unawaited(pasteSelected()),
      'filesExplorer.openFilePreserveFocus': (_) => previewSelected(),
      'list.focusDown': (args) => focusNext(rows(args)),
      'list.focusUp': (args) => focusNext(-rows(args)),
      'list.focusPageDown': (_) => focusPage(1),
      'list.focusPageUp': (_) => focusPage(-1),
      'list.focusFirst': (_) => focusFirst(),
      'list.focusLast': (_) => focusLast(),
      'list.expand': (_) => expandSelected(),
      'list.collapse': (_) => collapseSelected(),
      'list.select': (_) => openSelected(),
      'list.toggleExpand': (_) => toggleSelected(),
      'list.expandSelectionDown': (_) => expandSelection(1),
      'list.expandSelectionUp': (_) => expandSelection(-1),
      'list.selectAll': (_) => selectAll(),
      'list.clear': (_) => clearSelection(),
      'list.collapseAll': (_) => _controller.collapseAll(),
      explorerUndoCommandId: (_) => unawaited(undo()),
      explorerRedoCommandId: (_) => unawaited(redo()),
    };
  }

  /// The context keys with the focus here.
  Object? _focusedContextKey(String key) => switch (key) {
    'filesExplorerFocus' ||
    'foldersViewVisible' ||
    'explorerViewletVisible' ||
    'listFocus' => true,
    'inputFocus' || 'textInputFocus' => false,
    _ => contextKey(key),
  };

  /// The explorer's context keys for its selection (upstream's
  /// `explorerResource*` and the tree's `treeElement*`); null for others.
  Object? contextKey(String key) {
    final row = _selectedRow;
    final folder = row != null && row.isDirectory;
    return switch (key) {
      // None selected: the root folder's.
      'explorerResourceIsRoot' => row == null || row.isRoot,
      'explorerResourceIsFolder' => row == null || folder,
      'explorerResourceReadonly' => false,
      'explorerResourceMoveableToTrash' => widget.trash != null,
      'treeElementCanCollapse' => folder && row.expanded,
      'treeElementCanExpand' => folder && !row.expanded,
      'treeElementHasChild' => folder && row.expanded && _firstChild != null,
      'treeElementHasParent' => row != null && row.depth > 0,
      'listSupportsMultiselect' => true,
      'listHasSelectionOrFocus' =>
        row != null || _controller.selection.isNotEmpty,
      _ => null,
    };
  }

  /// The rows a keyboard moves over (not messages).
  List<IdeExplorerRow> get _navigable => [
    for (final row in _controller.rows)
      if (row.message == null) row,
  ];

  int get _selectedIndex {
    final selected = _controller.selected;
    if (selected == null) return -1;
    return _navigable.indexWhere((row) => row.containsPath(selected));
  }

  IdeExplorerRow? get _firstChild {
    final rows = _navigable;
    final index = _selectedIndex;
    if (index < 0 || index + 1 >= rows.length) return null;
    final next = rows[index + 1];
    return next.depth > rows[index].depth ? next : null;
  }

  @override
  bool get listHasFocus => _focusNode.hasFocus;

  @override
  int get listLength => _navigable.length;

  @override
  int get listFocusedIndex => _selectedIndex;

  @override
  int get listPageSize =>
      ideRowsPerPage(_scroll, rowHeight: IdeExplorer.rowHeight);

  @override
  void listFocusAt(int index) {
    final rows = _navigable;
    if (rows.isEmpty) return;
    _controller.select(
      rows[index.clamp(0, rows.length - 1)].path,
      reveal: true,
    );
  }

  @override
  void listSelect() => openSelected();

  @override
  void listToggleExpand() => toggleSelected();

  @override
  void listExpand() => expandSelected();

  @override
  void listCollapse() => collapseSelected();

  @override
  void listCollapseAll() => _controller.collapseAll();

  @override
  bool get listSupportsMultiselect => true;

  @override
  bool get listHasSelection =>
      _controller.selected != null || _controller.selection.isNotEmpty;

  @override
  void listExpandSelection(int delta) => expandSelection(delta);

  @override
  void listSelectAll() => selectAll();

  @override
  void listClear() => clearSelection();

  @override
  bool listTreeKey(String key) => contextKey(key) == true;

  void focusNext(int delta) => listFocusNext(delta);

  void focusPage(int direction) => listFocusPage(direction);

  void focusFirst() => listFocusFirst();

  void focusLast() => listFocusLast();

  /// `list.expandSelectionDown` (1) / `list.expandSelectionUp` (-1): the
  /// selection from the last row clicked to the next one.
  void expandSelection(int delta) {
    final rows = _navigable;
    final index = _selectedIndex;
    if (index < 0) return listFocusAt(0);
    final next = rows[(index + delta).clamp(0, rows.length - 1)];
    _controller.selectRange(next.path, reveal: true);
  }

  /// `list.selectAll`.
  void selectAll() => _controller.selectAll();

  /// `list.clear`: selects nothing.
  void clearSelection() => _controller.select(null);

  /// The largest file kept to make again on Undo once deleted for good.
  static const _undoableBytes = 20 * 1024 * 1024;

  /// [path]'s bytes, to make it again on Undo; null for one too large, or
  /// that cannot be read.
  Future<Uint8List?> _bytesOf(String path) async {
    try {
      final bytes = await readBytesThrough(_controller.files, path);
      return bytes.length > _undoableBytes ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  bool get canUndo => _controller.history.canUndo;
  bool get canRedo => _controller.history.canRedo;

  /// Undoes the last file operation (VS Code's Undo in the explorer): one
  /// that fails is dropped, said why.
  Future<void> undo() async {
    final history = _controller.history;
    final operation = history.takeUndo();
    if (operation == null) return;
    final files = _controller.files;
    String? reveal;
    try {
      switch (operation) {
        case ExplorerMoved(:final moves):
          for (final (:from, :to) in moves.reversed) {
            await files.rename(to, from);
            _controller.forget(to);
            widget.onMoved?.call(to, from);
            reveal = from;
          }
        case ExplorerCreated(:final paths):
          for (final (:path, :directory) in paths.reversed) {
            if (!await _untouched(path, directory: directory)) return;
            await files.delete(path);
            _controller.forget(path);
            widget.onDeleted?.call(path);
          }
        case ExplorerCopied(:final copies):
          for (final (:copy, source: _) in copies.reversed) {
            await files.delete(copy);
            _controller.forget(copy);
            widget.onDeleted?.call(copy);
          }
        case ExplorerDeleted(:final path, :final bytes):
          await files.writeBytes(path, bytes);
          reveal = path;
      }
      history.undone(operation);
    } catch (error) {
      _report(error);
    } finally {
      await _controller.refresh();
      if (reveal != null) await _controller.reveal(reveal);
    }
  }

  /// Does again the last file operation undone.
  Future<void> redo() async {
    final history = _controller.history;
    final operation = history.takeRedo();
    if (operation == null) return;
    final files = _controller.files;
    String? reveal;
    try {
      switch (operation) {
        case ExplorerMoved(:final moves):
          for (final (:from, :to) in moves) {
            await files.rename(from, to);
            _controller.forget(from);
            widget.onMoved?.call(from, to);
            reveal = to;
          }
        case ExplorerCreated(:final paths):
          for (final (:path, :directory) in paths) {
            await files.create(path, directory: directory);
            reveal = path;
          }
        case ExplorerCopied(:final copies, :final upload):
          if (upload) {
            final uploading = context.l10n.explorerUploading;
            await withTransferProgress(
              context,
              uploading,
              (transfer) => uploadTo(
                files,
                [
                  for (final (:source, :copy) in copies)
                    (from: source, to: copy),
                ],
                onProgress: transfer.onProgress,
                onFile: transfer.onFile,
                cancel: transfer.cancel,
              ),
              cancellable: true,
            );
            reveal = copies.lastOrNull?.copy;
          } else {
            for (final (:source, :copy) in copies) {
              await files.copy(source, copy);
              reveal = copy;
            }
          }
        case ExplorerDeleted(:final path):
          await files.delete(path);
          _controller.forget(path);
          widget.onDeleted?.call(path);
      }
      history.redone(operation);
    } catch (error) {
      _report(error);
    } finally {
      await _controller.refresh();
      if (reveal != null) await _controller.reveal(reveal);
    }
  }

  /// Whether [path], made here, is as it was made (an empty file or
  /// folder), or the user lets Undo delete it anyway.
  Future<bool> _untouched(String path, {required bool directory}) async {
    final files = _controller.files;
    final empty = directory
        ? (await files.list(path)).isEmpty
        : (await files.read(path, force: true)).isEmpty;
    if (empty || !mounted) return empty;
    final l10n = context.l10n;
    final pick = await showIdeDialog(
      context,
      type: IdeDialogType.question,
      message: l10n.explorerUndoCreateChanged(_controller.paths.basename(path)),
      detail: l10n.explorerIrreversible,
      buttons: [l10n.commonDelete],
    );
    return pick == 0;
  }

  // --- Dragging within the tree ---------------------------------------------

  /// What is dragged from this tree, while it is.
  List<String>? _dragging;

  /// Its paths on this machine, once dragged out of the window (a remote
  /// project's downloaded): back over the tree, the drag is still a move.
  List<String>? _outward;

  /// The folder a drag would move into, highlighted with what is in it.
  String? _dropFolder;

  /// Whether what is dragged moves into [folder]: none of it is [folder]
  /// or above it, and some of it is elsewhere.
  bool _takes(String folder) {
    final dragging = _dragging;
    if (dragging == null || dragging.isEmpty) return false;
    final paths = _controller.paths;
    if (dragging.any(
      (path) => path == folder || paths.isWithin(path, folder),
    )) {
      return false;
    }
    return dragging.any((path) => paths.dirname(path) != folder);
  }

  /// Where a drop on [row] goes: a folder itself, a file's folder.
  String _folderFor(IdeExplorerRow row) =>
      row.isDirectory ? row.path : _controller.paths.dirname(row.path);

  void _hoverDrop(String? folder) {
    if (folder == _dropFolder) return;
    setState(() => _dropFolder = folder);
  }

  // --- Dragging in from other apps ------------------------------------------

  /// The rows shown, as last built: where a drag from another app is.
  List<(IdeExplorerRow, bool)> _shownRows = const [];
  final GlobalKey _listKey = GlobalKey();

  /// The folder files let go at [position] (the window's) go into: a
  /// folder's row, a file's folder, the top folder below the rows (the
  /// only one); null elsewhere.
  String? _folderAt(Offset position) {
    final box = _listKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    final local = box.globalToLocal(position);
    if (!(Offset.zero & box.size).contains(local)) return null;
    final offset = _scroll.hasClients ? _scroll.offset : 0.0;
    final index = ((local.dy + offset) / IdeExplorer.rowHeight).floor();
    if (index >= 0 && index < _shownRows.length) {
      final (row, editing) = _shownRows[index];
      if (editing || row.message != null) return null;
      return _folderFor(row);
    }
    return _topFolder;
  }

  /// What is let go below the rows goes into: the project's folder, or a
  /// workspace's only one; none among several (their rows take drops).
  String? get _topFolder => switch (_controller.roots) {
    [] => _controller.root,
    [final only] => only,
    _ => null,
  };

  /// Files from another app (Finder, Explorer) over the tree: the folder
  /// they would go into highlighted.
  void _fileDragOver(Offset position) => _hoverDrop(_folderAt(position));

  /// Files from another app let go over the tree: copied into the folder
  /// they are over (uploaded to a remote project's host), as VS Code does.
  /// What was dragged out of this tree and back in moves.
  void _fileDrop(Offset position, List<ComposerFile> files) {
    final folder = _folderAt(position);
    _hoverDrop(null);
    if (folder == null || files.isEmpty) return;
    final dropped = {for (final file in files) file.path};
    if (_dragging case final dragging?
        when setEquals({...dragging}, dropped) ||
            setEquals({...?_outward}, dropped)) {
      if (_takes(folder)) unawaited(_moveInto(dragging, folder));
      return;
    }
    unawaited(_paste(folder, (files: files, cut: false, external: true)));
  }

  /// Moves [sources] (dragged here) into [folder], as one operation.
  Future<void> _moveInto(List<String> sources, String folder) async {
    final files = _controller.files;
    final paths = _controller.paths;
    final moved = <({String from, String to})>[];
    String? last;
    try {
      for (final source in sources) {
        if (paths.dirname(source) == folder) continue;
        final target = paths.join(folder, paths.basename(source));
        await files.rename(source, target);
        _controller.forget(source);
        widget.onMoved?.call(source, target);
        moved.add((from: source, to: target));
        last = target;
      }
    } catch (error) {
      _report(error);
    }
    if (moved.isNotEmpty) _controller.history.done(ExplorerMoved(moved));
    await _controller.refresh();
    if (last != null) await _controller.reveal(last);
  }

  /// `list.expand`: opens the folder, or goes to its first child.
  void expandSelected() {
    final row = _selectedRow;
    if (row == null) return listFocusAt(0);
    if (!row.isDirectory) return;
    if (!row.expanded) {
      unawaited(_controller.expand(row.path));
    } else if (_firstChild case final child?) {
      _controller.select(child.path, reveal: true);
    }
  }

  /// `list.collapse`: closes the folder, or goes to the parent.
  void collapseSelected() {
    final row = _selectedRow;
    if (row == null) return listFocusAt(0);
    if (row.isDirectory && row.expanded) {
      _controller.collapse(row.path);
      return;
    }
    final parent = _controller.paths.dirname(row.topPath);
    if (row.depth > 0) _controller.select(parent, reveal: true);
  }

  /// `list.select`: opens the file, the editor focused, or toggles the
  /// folder.
  void openSelected() {
    if (_selectedRow case final row?) _activate(row, keyboard: true);
  }

  /// `list.toggleExpand`: toggles the folder.
  void toggleSelected() {
    final row = _selectedRow;
    if (row != null && row.isDirectory) unawaited(_controller.toggle(row.path));
  }

  /// `filesExplorer.openFilePreserveFocus`: opens the file, the focus kept
  /// here.
  void previewSelected() {
    final row = _selectedRow;
    if (row != null && !row.isDirectory) widget.onOpen(row.path, false);
  }

  /// `renameFile`.
  void renameSelected() {
    if (_selectedTarget case final row?) startRename(row);
  }

  /// `moveFileToTrash`, or `deleteFile` ([permanently]).
  Future<void> deleteSelected({bool permanently = false}) =>
      _delete(_targets(), permanently: permanently);

  /// `filesExplorer.copy`, or `filesExplorer.cut`.
  void copySelected({bool cut = false}) {
    final targets = _targets();
    if (targets.isNotEmpty) _copy(targets, cut: cut);
  }

  static List<String> _paths(List<IdeExplorerRow> rows) => [
    for (final row in rows) row.path,
  ];

  // --- Between this machine and a remote host --------------------------------

  /// [rows] as this machine's files, for other apps (Finder's paste, a drag
  /// out): a remote project's downloaded to a folder here first. Null when
  /// they cannot be had (a remote project's files that do not download).
  Future<List<String>?> _download(List<ComposerFile> rows) async {
    if (widget.local) return [for (final row in rows) row.path];
    final files = _controller.files;
    if (files is! IdeHostFiles) return null;
    final downloading = context.l10n.explorerDownloading;
    final folder = await newDownloadFolder();
    final taken = <String>{};
    final items = <({String from, String to, bool directory})>[];
    for (final (i, row) in rows.indexed) {
      final name = _controller.paths.basename(row.path);
      // The same name from two folders: each in a folder of its own.
      final to = taken.add(name)
          ? p.join(folder, name)
          : p.join(folder, '$i', name);
      items.add((from: row.path, to: to, directory: row.directory));
    }
    if (!mounted) return const [];
    try {
      await withTransferProgress(
        context,
        downloading,
        (transfer) => downloadFrom(
          files,
          items,
          onProgress: transfer.onProgress,
          onFile: transfer.onFile,
          cancel: transfer.cancel,
        ),
        cancellable: true,
      );
    } on TransferCancelledException {
      return null;
    }
    return [for (final item in items) item.to];
  }

  /// Download…: a remote project's [rows] to this machine. One file goes
  /// where the save panel says; more, or a folder, into a folder picked,
  /// what is there by their names written over once the user agrees. How
  /// far shown, and cancellable.
  Future<void> _downloadTo(List<IdeExplorerRow> rows) async {
    final files = _controller.files;
    if (files is! IdeHostFiles || rows.isEmpty) return;
    if (rows case [final row] when !row.isDirectory) {
      await saveFileCopyAs(files, row.path, context: context);
      return;
    }
    final folder = await WindowControls.pickDirectory();
    if (folder == null || !mounted) return;
    final items = <({String from, String to, bool directory})>[];
    final taken = <String>{};
    for (final row in rows) {
      final name = _controller.paths.basename(row.path);
      // The same name from two folders: the first one's.
      if (!taken.add(name)) continue;
      items.add((
        from: row.path,
        to: p.join(folder, name),
        directory: row.isDirectory,
      ));
    }
    var there = false;
    for (final item in items) {
      if (await local.exists(item.to)) there = true;
    }
    if (!mounted) return;
    final l10n = context.l10n;
    if (there) {
      final choice = await showIdeDialog(
        context,
        type: IdeDialogType.question,
        message: l10n.explorerDownloadExists(folder),
        buttons: [l10n.explorerDownloadReplace],
      );
      if (choice != 0 || !mounted) return;
    }
    await withTransferProgress(
      context,
      l10n.explorerDownloading,
      (transfer) => downloadFrom(
        files,
        items,
        onProgress: transfer.onProgress,
        onFile: transfer.onFile,
        cancel: transfer.cancel,
      ),
      cancellable: true,
    );
  }

  /// The most of a remote project's files a copy downloads onto the
  /// system's clipboard: more stay the app's, pasted here (on the host,
  /// with nothing downloaded), not to fill the connection to the host.
  static const clipboardDownloadLimit = 20 << 20;

  /// Copied, this machine's files are on the system's clipboard too, as
  /// Finder copies them: to paste into the chat, or into another app.
  /// A remote project's are downloaded first, to be on it as this
  /// machine's, unless they are big (see [clipboardDownloadLimit]).
  void _copy(List<IdeExplorerRow> rows, {required bool cut}) {
    final paths = _paths(rows);
    final written = cut
        ? Future<void>.value()
        : widget.local
        ? WindowControls.writePasteboardFiles(paths)
              .then((_) {}, onError: (Object _) {})
        : _copyDownloaded(rows);
    _controller.clipboard = IdeExplorerClipboard(
      [
        for (final row in rows)
          ComposerFile(row.path, directory: row.isDirectory),
      ],
      cut: cut,
      system: written.then(
        (_) async => _pathsOf(
          await _systemClipboardFiles(
            materialize: false,
            useClearedFallback: false,
          ),
        ),
      ),
    );
  }

  /// A remote project's [rows], downloaded onto the system's clipboard
  /// unless they take more than [clipboardDownloadLimit].
  Future<void> _copyDownloaded(List<IdeExplorerRow> rows) async {
    try {
      final files = _controller.files;
      if (files is IdeRangeFiles) {
        final size = await (files as IdeRangeFiles).sizeOf([
          for (final row in rows) row.path,
        ], limit: clipboardDownloadLimit);
        if (size > clipboardDownloadLimit) return;
      }
      final paths = await _download([
        for (final row in rows)
          ComposerFile(row.path, directory: row.isDirectory),
      ]);
      if (paths != null) await WindowControls.writePasteboardFiles(paths);
    } on Object catch (error) {
      if (mounted) _report(error);
    }
  }

  /// What a paste puts in: what was cut or copied here, unless other files
  /// were copied to the system's clipboard since, which are copied in
  /// ([external]: this machine's); null for nothing.
  Future<({List<ComposerFile> files, bool cut, bool external})?> _toPaste({
    bool materialize = true,
  }) async {
    final clipboard = _controller.clipboard;
    final system = await _systemClipboardFiles(materialize: materialize);
    if (clipboard != null &&
        (system.isEmpty ||
            setEquals(_pathsOf(system), await clipboard.system))) {
      return (files: clipboard.files, cut: clipboard.cut, external: false);
    }
    if (system.isEmpty) return null;
    return (files: system, cut: false, external: true);
  }

  /// `filesExplorer.paste`: into the selected folder, or the selected
  /// file's.
  Future<void> pasteSelected() => _paste(_folderOf(_selectedTarget));

  // --- File operations -----------------------------------------------------

  /// New File... / New Folder...: an input for the name in [parent] (the
  /// selection's folder when null).
  Future<void> startCreate({String? parent, required bool directory}) async {
    final folder = parent ?? _folderOf(_selectedTarget);
    // Creating under an intermediate segment of a compacted folder splits the
    // chain right after [folder] so the input appears directly beneath it.
    final container = _controller.rowContaining(folder);
    if (container != null &&
        container.isCompacted &&
        container.path != folder) {
      _controller.uncompactParent = folder;
    }
    if (folder != _controller.root) await _controller.expand(folder);
    if (!mounted) return;
    setState(() => _edit = _ExplorerEdit.create(folder, directory: directory));
  }

  void startRename(IdeExplorerRow row) {
    if (_controller.isRoot(row.path)) return;
    setState(
      () => _edit = _ExplorerEdit.rename(
        row.path,
        parent: _controller.paths.dirname(row.path),
        directory: row.isDirectory,
      ),
    );
  }

  void _cancelEdit() {
    if (_edit == null) return;
    _controller.uncompactParent = null;
    setState(() => _edit = null);
    _focusNode.requestFocus();
  }

  /// VS Code's `validateFileName`.
  IdeInputValidation? _validate(_ExplorerEdit edit, String name) {
    final l10n = context.l10n;
    if (name.trim().isEmpty) {
      return IdeInputValidation(l10n.explorerNameRequired);
    }
    if (name.startsWith('/') || name.startsWith(r'\')) {
      return IdeInputValidation(l10n.explorerNameStartsWithSlash);
    }
    final names = name.split(RegExp(r'[\\/]')).where((n) => n.isNotEmpty);
    final original = edit.renaming == null
        ? null
        : _controller.paths.basename(edit.renaming!);
    if (name != original) {
      final siblings = _controller.childrenOf(edit.parent) ?? const [];
      final first = names.first;
      final exists = siblings.any(
        (entry) =>
            entry.name == first &&
            (names.length == 1 || !entry.isDirectory) &&
            _controller.paths.join(edit.parent, entry.name) != edit.renaming,
      );
      if (exists) {
        return IdeInputValidation(l10n.explorerNameExists(name));
      }
    }
    if (names.any((n) => n == '.' || n == '..' || n.contains('\x00'))) {
      return IdeInputValidation(l10n.explorerNameInvalid(name));
    }
    if (names.any((n) => n.trim() != n)) {
      return IdeInputValidation(
        l10n.explorerNameWhitespace,
        IdeValidationSeverity.warning,
      );
    }
    return null;
  }

  Future<void> _commitEdit(_ExplorerEdit edit, String name) async {
    if (!identical(_edit, edit)) return;
    final original = edit.renaming == null
        ? null
        : _controller.paths.basename(edit.renaming!);
    final invalid = _validate(edit, name);
    if (name.trim().isEmpty ||
        name == original ||
        invalid?.severity == IdeValidationSeverity.error) {
      _cancelEdit();
      return;
    }
    _controller.uncompactParent = null;
    setState(() => _edit = null);
    _focusNode.requestFocus();
    final files = _controller.files;
    try {
      if (edit.renaming case final from?) {
        final wasExpanded = edit.directory && _controller.isExpanded(from);
        final to = _controller.paths.join(edit.parent, name);
        await files.rename(from, to);
        _controller.forget(from);
        widget.onMoved?.call(from, to);
        _controller.history.done(ExplorerMoved([(from: from, to: to)]));
        await _controller.refresh();
        await _controller.reveal(to);
        if (wasExpanded) await _controller.expand(to);
      } else {
        // `a/b/c.txt` makes the folders too.
        final parts = name.split(RegExp(r'[\\/]')).where((n) => n.isNotEmpty);
        var folder = edit.parent;
        final made = <({String path, bool directory})>[];
        for (final part in parts.take(parts.length - 1)) {
          folder = _controller.paths.join(folder, part);
          try {
            await files.create(folder, directory: true);
            made.add((path: folder, directory: true));
          } on IdeFileExistsException {
            // Already there.
          }
        }
        final path = _controller.paths.join(folder, parts.last);
        await files.create(path, directory: edit.directory);
        made.add((path: path, directory: edit.directory));
        _controller.history.done(ExplorerCreated(made));
        await _controller.refresh();
        await _controller.reveal(path);
        if (!edit.directory) widget.onOpen(path, true);
      }
    } catch (error) {
      _report(error);
      await _controller.refresh();
    }
  }

  /// Delete (to the Trash where there is one) or, [permanently], Delete
  /// Permanently, confirmed as VS Code's `deleteFiles` confirms.
  Future<void> _delete(
    List<IdeExplorerRow> targets, {
    bool permanently = false,
  }) async {
    final rows = [
      for (final row in targets)
        if (!_controller.isRoot(row.path)) row,
    ];
    if (rows.isEmpty) return;
    final trash = permanently ? null : widget.trash;
    final useTrash = trash != null;
    final l10n = context.l10n;
    final primary = useTrash ? l10n.explorerMoveToTrash : l10n.commonDelete;
    final single = rows.length == 1 ? rows.single : null;
    // Upstream's `getFileNamesMessage`: the first ten, then how many more.
    final names = [
      for (final row in rows.take(10)) row.name,
      if (rows.length > 10) l10n.explorerMoreFilesNotShown(rows.length - 10),
    ].join('\n');
    String detail(String text) => single == null ? '$names\n\n$text' : text;
    var unsaved = 0;
    for (final row in rows) {
      unsaved += widget.unsavedIn?.call(row.path) ?? 0;
    }
    final int? pick;
    if (unsaved > 0) {
      pick = await showIdeDialog(
        context,
        message: single == null
            ? l10n.explorerDeleteFilesUnsaved
            : single.isDirectory
            ? l10n.explorerDeleteFolderUnsaved(unsaved, single.name)
            : l10n.explorerDeleteFileUnsaved(single.name),
        detail: detail(l10n.explorerChangesLost),
        buttons: [primary],
      );
    } else if (useTrash) {
      pick = await showIdeDialog(
        context,
        type: IdeDialogType.question,
        message: single == null
            ? l10n.explorerConfirmDeleteMultiple(rows.length)
            : single.isDirectory
            ? l10n.explorerConfirmDeleteFolder(single.name)
            : l10n.explorerConfirmDeleteFile(single.name),
        detail: single == null
            ? detail(l10n.explorerRestoreFilesFromTrash)
            : l10n.explorerRestoreFromTrash,
        buttons: [primary],
      );
    } else {
      pick = await showIdeDialog(
        context,
        message: single == null
            ? l10n.explorerConfirmPermanentDeleteMultiple(rows.length)
            : single.isDirectory
            ? l10n.explorerConfirmPermanentDeleteFolder(single.name)
            : l10n.explorerConfirmPermanentDeleteFile(single.name),
        detail: single == null
            ? detail(l10n.explorerIrreversible)
            : single.isDirectory
            ? l10n.explorerIrreversible
            : l10n.explorerRestoreWithUndo,
        buttons: [primary],
      );
    }
    if (pick != 0 || !mounted) return;
    // Once the Trash fails, asked once, the rest go permanently.
    var toTrash = trash;
    for (final row in rows) {
      try {
        var trashed = false;
        if (toTrash != null) {
          try {
            trashed = await toTrash(row.path);
          } catch (_) {
            if (!mounted) return;
            final again = await showIdeDialog(
              context,
              message: l10n.explorerTrashFailed,
              detail: row.isDirectory || single == null
                  ? l10n.explorerIrreversible
                  : l10n.explorerRestoreWithUndo,
              buttons: [l10n.explorerDeletePermanently],
            );
            if (again != 0) break;
            toTrash = null;
          }
        }
        if (!trashed) {
          // A file's bytes, to make it again on Undo.
          final kept = row.isDirectory ? null : await _bytesOf(row.path);
          await _controller.files.delete(row.path);
          if (kept != null) {
            _controller.history.done(ExplorerDeleted(row.path, kept));
          }
        }
        _controller.forget(row.path);
        widget.onDeleted?.call(row.path);
      } catch (error) {
        _report(error);
      }
    }
    await _controller.refresh();
  }

  /// Paste: copies (with VS Code's simple incremental names when taken) or
  /// moves what was cut into [folder]; files from the system's clipboard
  /// are copied, onto a remote project's host too.
  Future<void> _paste(
    String folder, [
    ({List<ComposerFile> files, bool cut, bool external})? what,
  ]) async {
    final toPaste = what ?? await _toPaste();
    if (toPaste == null || !mounted) return;
    final files = _controller.files;
    final ancestor = context.l10n.explorerPasteIntoAncestor;
    final uploading = context.l10n.explorerUploading;
    // This machine's files, into a remote project's: uploaded together,
    // how far shown.
    final upload = toPaste.external && !widget.local;
    final uploads = <({String from, String to})>[];
    String? last;
    final moved = <({String from, String to})>[];
    final copied = <({String source, String copy})>[];
    try {
      await _controller.expand(folder);
      final taken = {
        for (final entry in _controller.childrenOf(folder) ?? const [])
          entry.name,
      };
      for (final file in toPaste.files) {
        final source = file.path;
        final sourceName = toPaste.external
            ? hostBasename(source)
            : _controller.paths.basename(source);
        final target = _controller.paths.join(folder, sourceName);
        if (toPaste.cut && target == source) continue;
        if (!upload &&
            (source == folder || _controller.paths.isWithin(source, folder))) {
          _report(ancestor);
          break;
        }
        if (toPaste.cut) {
          await files.rename(source, target);
          _controller.forget(source);
          widget.onMoved?.call(source, target);
          moved.add((from: source, to: target));
          last = target;
        } else {
          var name = sourceName;
          while (taken.contains(name)) {
            name = ideIncrementFileName(name, isFolder: file.directory);
          }
          taken.add(name);
          final copy = _controller.paths.join(folder, name);
          if (upload) {
            uploads.add((from: source, to: copy));
            continue;
          }
          await files.copy(source, copy);
          copied.add((source: source, copy: copy));
          last = copy;
        }
      }
      if (uploads.isNotEmpty) {
        if (!mounted) return;
        await withTransferProgress(
          context,
          uploading,
          (transfer) => uploadTo(
            files,
            uploads,
            onProgress: transfer.onProgress,
            onFile: transfer.onFile,
            cancel: transfer.cancel,
          ),
          cancellable: true,
        );
        for (final (:from, :to) in uploads) {
          copied.add((source: from, copy: to));
          last = to;
        }
      }
      if (toPaste.cut) _controller.clipboard = null;
    } catch (error) {
      _report(error);
    }
    if (moved.isNotEmpty) _controller.history.done(ExplorerMoved(moved));
    if (copied.isNotEmpty) {
      _controller.history.done(ExplorerCopied(copied, upload: upload));
    }
    await _controller.refresh();
    if (last != null) await _controller.reveal(last);
  }

  String _relative(String path) => _controller.paths
      .relative(path, from: _controller.rootOf(path))
      .replaceAll(r'\', '/');

  /// [command]'s keybinding, for the menu: the one that applies with the
  /// focus here.
  String? _keybinding(String command) =>
      KeybindingService.instance.labelFor(command, context: _focusedContextKey);

  /// `MenuId.ExplorerContext`, for [row] (or a specific [segment] of a
  /// compacted row) or (null) the empty space below the rows, which is the
  /// root folder's.
  Future<void> _showMenu(
    Offset position,
    IdeExplorerRow? row, {
    IdeExplorerSegment? segment,
  }) async {
    final target = row == null ? null : _targetRow(row, segment);
    // Upstream keeps the selection when the clicked row is in it, and acts
    // on all of it.
    if (target != null && !_controller.isSelected(target.path)) {
      _controller.select(target.path);
    }
    final path = target?.path ?? _controller.defaultFolder;
    final isFolder = target == null || target.isDirectory;
    final isRoot = target == null || target.isRoot;
    // Not a project's own folder, the first of those added to it.
    final workspaceFolder =
        target != null && target.isRoot && target.path != _controller.root;
    final targets = target == null
        ? const <IdeExplorerRow>[]
        : _targets(target);
    final canPaste = isFolder && await _toPaste(materialize: false) != null;
    if (!mounted) return;
    final multiple = targets.length > 1;
    final mac = ideUsesMacKeys;
    String? keys(List<IdeKeybinding> bindings) => [
      for (final binding in bindings)
        if (binding.appliesTo(mac: mac)) binding.label(),
    ].firstOrNull;
    final l10n = context.l10n;
    return showIdeMenu(
      context,
      position: position,
      entries: ideMenuGroups([
        [
          if (isFolder) ...[
            IdeMenuAction(
              l10n.explorerNewFile,
              keybinding: _keybinding('explorer.newFile'),
              onSelected: () =>
                  unawaited(startCreate(parent: path, directory: false)),
            ),
            IdeMenuAction(
              l10n.explorerNewFolder,
              keybinding: _keybinding('explorer.newFolder'),
              onSelected: () =>
                  unawaited(startCreate(parent: path, directory: true)),
            ),
          ],
          if (widget.local && WindowControls.canRevealInFileManager)
            IdeMenuAction(
              l10n.revealInFileManager,
              keybinding: keys(const [
                IdeKeybinding(
                  LogicalKeyboardKey.keyR,
                  primary: true,
                  alt: true,
                  mac: true,
                ),
              ]),
              onSelected: () =>
                  unawaited(WindowControls.revealInFileManager(path)),
            ),
          if (widget.onOpenInDefaultApp case final open?
              when targets.any((target) => !target.isDirectory))
            IdeMenuAction(
              l10n.openInDefaultApp,
              onSelected: () {
                for (final target in targets) {
                  if (!target.isDirectory) open(target.path);
                }
              },
            ),
          // Open in Terminal: in the folder, or in the one holding the
          // file; VS Code's `openInTerminal` (on the folder, the file's
          // folder too).
          if (widget.onOpenInTerminal case final openTerminal?)
            IdeMenuAction(
              l10n.explorerOpenInTerminal,
              onSelected: () => openTerminal(
                !isFolder ? _controller.paths.dirname(path) : path,
              ),
            ),
          // To this machine: a remote project's files and folders, as
          // VS Code's remote explorer downloads them; a file of this
          // machine's, elsewhere on it.
          if (!widget.local &&
              row != null &&
              canSaveFileCopy &&
              WindowControls.canPickDirectory)
            IdeMenuAction(
              l10n.explorerDownload,
              onSelected: () => unawaited(
                _downloadTo(targets).then<void>((_) {}, onError: _report),
              ),
            )
          else if (!isFolder && !multiple && canSaveFileCopy)
            IdeMenuAction(
              l10n.cmdSaveAs,
              onSelected: () => unawaited(
                saveFileCopyAs(
                  _controller.files,
                  path,
                  context: context,
                ).then<void>((_) {}, onError: _report),
              ),
            ),
        ],
        [
          if (widget.onAddToChat case final add? when targets.isNotEmpty)
            IdeMenuAction(
              l10n.sidePanelAddToChat,
              onSelected: () => add([
                for (final t in targets)
                  ComposerFile(t.path, directory: t.isDirectory),
              ]),
            ),
        ],
        [
          if (isFolder && !multiple && widget.onFindInFolder != null)
            IdeMenuAction(
              l10n.explorerFindInFolder,
              keybinding: keys(const [
                IdeKeybinding(LogicalKeyboardKey.keyF, shift: true, alt: true),
              ]),
              onSelected: () => widget.onFindInFolder!(path),
            ),
          if (!isRoot && !multiple && widget.onToggleTodoExclude != null)
            IdeMenuAction(
              (widget.isTodoExcluded?.call(path, isDirectory: isFolder) ??
                      false)
                  ? l10n.todoTreeInclude
                  : l10n.todoTreeIgnore,
              onSelected: () =>
                  widget.onToggleTodoExclude!(path, isDirectory: isFolder),
            ),
        ],
        [
          if (widget.onShowHistory case final show?
              when !multiple &&
                  (widget.git != null || widget.repositories.isNotEmpty))
            IdeMenuAction(l10n.gitShowHistory, onSelected: () => show(path)),
          if (widget.onShowLocalHistory case final show?
              when !multiple && !isFolder)
            IdeMenuAction(l10n.localHistoryShow, onSelected: () => show(path)),
        ],
        if (widget.onCompareFiles case final compare?)
          [
            if (targets.length == 2 &&
                targets.first.isDirectory == targets.last.isDirectory)
              IdeMenuAction(
                l10n.explorerCompareSelected,
                onSelected: () => compare(
                  targets.first.path,
                  targets.last.path,
                  folders: targets.first.isDirectory,
                ),
              )
            else if (!multiple) ...[
              if (_selectedForCompare case (path: final selected, :final folder)
                  when selected != path && folder == isFolder)
                IdeMenuAction(
                  l10n.explorerCompareWithSelected(
                    _controller.paths.basename(selected),
                  ),
                  onSelected: () => compare(selected, path, folders: folder),
                ),
              IdeMenuAction(
                l10n.explorerSelectForCompare,
                onSelected: () =>
                    _selectedForCompare = (path: path, folder: isFolder),
              ),
            ],
          ],
        [
          if (!isRoot) ...[
            IdeMenuAction(
              l10n.commonCut,
              keybinding: _keybinding('filesExplorer.cut'),
              onSelected: () => _copy(targets, cut: true),
            ),
            IdeMenuAction(
              l10n.commonCopy,
              keybinding: _keybinding('filesExplorer.copy'),
              onSelected: () => _copy(targets, cut: false),
            ),
          ],
          if (isFolder)
            IdeMenuAction(
              l10n.commonPaste,
              keybinding: _keybinding('filesExplorer.paste'),
              enabled: canPaste,
              onSelected: () => unawaited(_paste(path)),
            ),
        ],
        [
          IdeMenuAction(
            l10n.tabCopyPath,
            keybinding: keys(const [
              IdeKeybinding(
                LogicalKeyboardKey.keyC,
                primary: true,
                alt: true,
                mac: true,
              ),
              IdeKeybinding(
                LogicalKeyboardKey.keyC,
                shift: true,
                alt: true,
                mac: false,
              ),
            ]),
            onSelected: () => unawaited(
              Clipboard.setData(
                ClipboardData(
                  text: multiple ? _paths(targets).join('\n') : path,
                ),
              ),
            ),
          ),
          IdeMenuAction(
            l10n.tabCopyRelativePath,
            keybinding: keys(const [
              IdeKeybinding(
                LogicalKeyboardKey.keyC,
                primary: true,
                alt: true,
                shift: true,
                mac: true,
              ),
            ]),
            onSelected: () => unawaited(
              Clipboard.setData(
                ClipboardData(
                  text: multiple
                      ? [for (final t in targets) _relative(t.path)].join('\n')
                      : _relative(path),
                ),
              ),
            ),
          ),
        ],
        [
          if (widget.onAddFolder case final add? when row == null)
            IdeMenuAction(l10n.ideAddFolderToWorkspace, onSelected: add),
          if (widget.onRemoveFolder case final remove? when workspaceFolder)
            IdeMenuAction(
              l10n.ideRemoveFolderFromWorkspace,
              onSelected: () => remove(path),
            ),
        ],
        [
          if (!isRoot) ...[
            if (!multiple)
              IdeMenuAction(
                l10n.explorerRename,
                keybinding: _keybinding('renameFile'),
                onSelected: () => startRename(target),
              ),
            IdeMenuAction(
              l10n.commonDelete,
              keybinding: _keybinding(
                widget.trash == null ? 'deleteFile' : 'moveFileToTrash',
              ),
              onSelected: () => unawaited(_delete(targets)),
            ),
          ],
        ],
      ]),
    );
  }

  // --- Rows ----------------------------------------------------------------

  /// The rows with the edit's input in place: a new item first in its
  /// folder, a rename in its row.
  List<(IdeExplorerRow, bool)> _rowsWithEdit() {
    final rows = _controller.rows;
    final edit = _edit;
    if (edit == null) return [for (final row in rows) (row, false)];
    if (edit.renaming case final renaming?) {
      return [for (final row in rows) (row, row.containsPath(renaming))];
    }
    IdeExplorerRow input(int depth) => IdeExplorerRow(
      path: _controller.paths.join(edit.parent, '\x00new'),
      name: '',
      depth: depth,
      isDirectory: edit.directory,
    );
    final result = <(IdeExplorerRow, bool)>[
      if (edit.parent == _controller.root) (input(0), true),
    ];
    for (final row in rows) {
      result.add((row, false));
      if (row.path == edit.parent) result.add((input(row.depth + 1), true));
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final rows = _shownRows = _rowsWithEdit();
    final focused = _focusNode.hasFocus;
    final decorations = widget.git?.decorations;
    final repositories = widget.repositories;
    IdeGitDecorations? decorationsOf(String path) {
      if (repositories.isEmpty) return decorations;
      // The deepest: a repository in another's subfolder decorates its own.
      IdeGitRepository? deepest;
      for (final repository in repositories) {
        final root = repository.state?.root;
        if (root != null &&
            (_controller.paths.equals(root, path) ||
                _controller.paths.isWithin(root, path)) &&
            root.length > (deepest?.state?.root.length ?? -1)) {
          deepest = repository;
        }
      }
      return deepest?.decorations;
    }

    // A selected row drags the whole selection.
    List<ComposerFile>? selectedFiles;
    List<ComposerFile> dragged(IdeExplorerRow row) {
      ComposerFile file(IdeExplorerRow row) =>
          ComposerFile(row.path, directory: row.isDirectory);
      if (_controller.selection.length < 2 || !_controller.isRowSelected(row)) {
        return [file(_targetRow(row))];
      }
      return selectedFiles ??= [
        for (final target in _targets(_targetRow(row))) file(target),
      ];
    }

    final tree = ColoredBox(
      // Modern UI: the panes are the side bar's.
      color:
          widget.background ??
          IslandSurface.colorOf(context) ??
          AppColors.background,
      child: Focus(
        focusNode: _focusNode,
        onKeyEvent: _onKey,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          // Below the rows: none selected, as VS Code's list does, so that
          // New File… and the rest are at the top folder.
          onTap: () {
            _focusNode.requestFocus();
            clearSelection();
          },
          onSecondaryTapUp: (details) {
            _focusNode.requestFocus();
            clearSelection();
            unawaited(_showMenu(details.globalPosition, null));
          },
          child: _rootDropTarget(
            ListView.builder(
              key: _listKey,
              controller: _scroll,
              itemExtent: IdeExplorer.rowHeight,
              padding: const EdgeInsets.only(bottom: 12),
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final (row, editing) = rows[index];
                if (editing) {
                  final edit = _edit!;
                  return _ExplorerEditRow(
                    key: ValueKey(('edit', row.path)),
                    row: row,
                    edit: edit,
                    paths: _controller.paths,
                    validate: (name) => _validate(edit, name),
                    onSubmit: (name) => unawaited(_commitEdit(edit, name)),
                    onCancel: _cancelEdit,
                  );
                }
                final selectedPath = _controller.selected;
                final view = _ExplorerRowView(
                  row: row,
                  selected: _controller.isRowSelected(row),
                  focusedItem:
                      selectedPath != null && row.containsPath(selectedPath),
                  focusedPath: selectedPath,
                  focused: focused,
                  decoration: switch (decorationsOf(row.path)) {
                    _ when row.message != null => null,
                    null => null,
                    final decorations when row.isDirectory =>
                      decorations.folder(row.path),
                    final decorations => decorations.file(row.path),
                  },
                  onTap: (segment) {
                    _focusNode.requestFocus();
                    _click(row, segment: segment);
                  },
                  onDoubleTap: row.isDirectory || widget.onPin == null
                      ? null
                      : () => widget.onPin!(row.path),
                  onContextMenu: (position, segment) {
                    _focusNode.requestFocus();
                    unawaited(_showMenu(position, row, segment: segment));
                  },
                );
                if (row.message != null) {
                  return KeyedSubtree(key: ValueKey(row.path), child: view);
                }
                // Dragged onto the chat's composer, it goes in as a file;
                // within the tree, it moves into the folder dropped on.
                final folder = _folderFor(row);
                final drop = _dropFolder;
                final inDrop =
                    drop != null &&
                    (row.containsPath(drop) ||
                        _controller.paths.isWithin(drop, row.topPath));
                return FileDraggable(
                  key: ValueKey(row.path),
                  files: dragged(row),
                  // Out of the window, to other apps: a remote project's
                  // downloaded first.
                  localPaths: widget.local
                      ? () => [for (final file in dragged(row)) file.path]
                      : null,
                  outward: () async => _outward = await _download(dragged(row)),
                  onDragStarted: () =>
                      _dragging = [for (final file in dragged(row)) file.path],
                  onDragEnd: () {
                    _dragging = null;
                    _outward = null;
                    _hoverDrop(null);
                  },
                  child: DragTarget<FileDragData>(
                    onWillAcceptWithDetails: (_) {
                      final takes = _takes(folder);
                      _hoverDrop(takes ? folder : null);
                      return takes;
                    },
                    onLeave: (_) {
                      if (_dropFolder == folder) _hoverDrop(null);
                    },
                    onAcceptWithDetails: (_) {
                      final sources = _dragging ?? const <String>[];
                      _hoverDrop(null);
                      unawaited(_moveInto(sources, folder));
                    },
                    builder: (context, _, _) => inDrop
                        ? DecoratedBox(
                            decoration: BoxDecoration(
                              color: themeColors['list.dropBackground'],
                            ),
                            child: view,
                          )
                        : view,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    // Files dragged in from other apps.
    return FileDropRegion(delegate: _ExplorerFileDrop(this), child: tree);
  }

  /// [list], dropped on below its rows: what is dragged moves to the top
  /// folder (the only one; a workspace's folders take drops on their rows),
  /// all of the tree highlighted.
  Widget _rootDropTarget(Widget list) {
    final root = _topFolder;
    if (root == null) return list;
    return DragTarget<FileDragData>(
      onWillAcceptWithDetails: (_) {
        final takes = _takes(root);
        _hoverDrop(takes ? root : null);
        return takes;
      },
      onLeave: (_) {
        if (_dropFolder == root) _hoverDrop(null);
      },
      onAcceptWithDetails: (_) {
        final sources = _dragging ?? const <String>[];
        _hoverDrop(null);
        unawaited(_moveInto(sources, root));
      },
      builder: (context, _, _) => _dropFolder == root
          ? DecoratedBox(
              decoration: BoxDecoration(
                color: themeColors['list.dropBackground'],
              ),
              child: list,
            )
          : list,
    );
  }
}

/// VS Code's `incrementFileName` with `explorer.incrementalNaming: simple`:
/// `a.txt` → `a copy.txt` → `a copy 2.txt`.
String ideIncrementFileName(String name, {required bool isFolder}) {
  final extension = isFolder ? '' : p.extension(name);
  final prefix = isFolder ? name : p.basenameWithoutExtension(name);
  final match = RegExp(r'^(.+ copy)( \d+)?$').firstMatch(prefix);
  if (match != null) {
    final number = match[2] == null ? 1 : int.parse(match[2]!.trim());
    return number == 0
        ? '${match[1]}$extension'
        : '${match[1]} ${number + 1}$extension';
  }
  return '$prefix copy$extension';
}

/// The user's home, which path labels start at as `~` (none on the web).
final String _userHome = kIsWeb ? '' : AppPaths.home(Platform.environment);

String _pathLabel(String path) => tildify(path, _userHome);

/// Files dragged onto the tree from other apps.
class _ExplorerFileDrop implements FileDropDelegate {
  _ExplorerFileDrop(this._explorer);

  final IdeExplorerState _explorer;

  @override
  void fileDragOver(Offset position, List<ComposerFile> files) {
    if (_explorer.mounted) _explorer._fileDragOver(position);
  }

  @override
  void fileDragLeave() {
    if (_explorer.mounted) _explorer._hoverDrop(null);
  }

  @override
  void fileDrop(Offset position, List<ComposerFile> files) {
    if (_explorer.mounted) _explorer._fileDrop(position, files);
  }
}

/// A small link mark on a file or folder icon (VS Code's symlink badge).
/// A broken link is dimmed, and the mark uses the warning color.
class _SymlinkIcon extends StatelessWidget {
  const _SymlinkIcon({required this.broken, required this.icon});

  final bool broken;
  final Widget icon;

  @override
  Widget build(BuildContext context) {
    final badge =
        themeColors[broken
            ? 'problemsWarningIcon.foreground'
            : 'icon.foreground'];
    return SizedBox(
      width: 16,
      height: 16,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (broken) Opacity(opacity: 0.45, child: icon) else icon,
          Positioned(
            right: -1,
            bottom: -1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: themeColors['sideBar.background'],
                shape: BoxShape.circle,
              ),
              child: Icon(Codicons.link, size: 10, color: badge),
            ),
          ),
        ],
      ),
    );
  }
}

class _ExplorerRowView extends StatefulWidget {
  const _ExplorerRowView({
    required this.row,
    required this.selected,
    required this.focusedItem,
    required this.focusedPath,
    required this.focused,
    required this.decoration,
    required this.onTap,
    required this.onContextMenu,
    this.onDoubleTap,
  });

  final IdeExplorerRow row;
  final bool selected;

  /// The list's focused row: outlined while the list has focus.
  final bool focusedItem;

  /// Currently focused path (may match an intermediate segment of a compacted
  /// row).
  final String? focusedPath;
  final bool focused;
  final IdeGitDecoration? decoration;
  final ValueChanged<IdeExplorerSegment?> onTap;
  final VoidCallback? onDoubleTap;
  final void Function(Offset position, IdeExplorerSegment? segment)
  onContextMenu;

  @override
  State<_ExplorerRowView> createState() => _ExplorerRowViewState();
}

class _ExplorerRowViewState extends State<_ExplorerRowView> {
  final GlobalKey _labelKey = GlobalKey();
  IdeExplorerSegment? _hoveredSegment;
  Offset? _lastPointerDown;

  @override
  void didUpdateWidget(_ExplorerRowView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.row.isCompacted) _hoveredSegment = null;
  }

  /// Resolves which compacted folder segment (if any) lies under
  /// [globalPosition]; returns null for the empty area past the text or outside
  /// the label (acting on the whole row's end folder).
  IdeExplorerSegment? _segmentAt(Offset? globalPosition) {
    final row = widget.row;
    if (!row.isCompacted || globalPosition == null) return null;
    final renderObject = _labelKey.currentContext?.findRenderObject();
    if (renderObject is! RenderParagraph || !renderObject.hasSize) return null;
    final local = renderObject.globalToLocal(globalPosition);
    if (local.dx < 0 || local.dy < 0 || local.dy > renderObject.size.height) {
      return null;
    }
    if (!renderObject.didExceedMaxLines) {
      final textEnd = renderObject
          .getOffsetForCaret(TextPosition(offset: row.name.length), Rect.zero)
          .dx;
      if (local.dx > textEnd + 2) return null;
    }
    final offset = renderObject.getPositionForOffset(local).offset;
    var start = 0;
    for (final segment in row.segments) {
      final end = start + segment.name.length;
      if (offset >= start && offset <= end) return segment;
      start = end + 1;
    }
    return null;
  }

  void _updateHover(Offset position) {
    if (!widget.row.isCompacted) return;
    final next = _segmentAt(position);
    if (next?.path != _hoveredSegment?.path) {
      setState(() => _hoveredSegment = next);
    }
  }

  void _clearHover() {
    if (_hoveredSegment != null) setState(() => _hoveredSegment = null);
  }

  String _rowTooltip(
    BuildContext context,
    IdeExplorerRow row,
    String pathLabel,
    IdeGitDecoration? decoration,
  ) {
    final l10n = context.l10n;
    final target = row.linkTarget;
    final parts = <String>[
      pathLabel,
      if (row.isSymbolicLink)
        row.linkBroken
            ? (target == null
                  ? l10n.explorerBrokenSymbolicLink
                  : l10n.explorerBrokenSymbolicLinkTarget(target))
            : (target == null
                  ? l10n.explorerSymbolicLink
                  : l10n.explorerSymbolicLinkTarget(target)),
      ?decoration?.localizedTooltip(l10n),
    ];
    return parts.join(' • ');
  }

  Widget _buildLabel(Color foreground, Color? color, IdeGitDecoration? deco) {
    final row = widget.row;
    final baseStyle = TextStyle(
      fontSize: 13,
      // A workspace folder's, bold as VS Code's roots.
      fontWeight: row.isRoot ? FontWeight.w600 : null,
      color: color ?? foreground,
      decoration: deco?.strikeThrough ?? false
          ? TextDecoration.lineThrough
          : null,
      decorationColor: color,
    );
    if (!row.isCompacted) {
      return Text(
        row.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: baseStyle,
      );
    }
    final slashStyle = baseStyle.copyWith(
      color: (color ?? foreground).withValues(alpha: 0.55),
    );
    final activeSegmentBg = IdeListColors.focusOutline.withValues(alpha: 0.25);
    final spans = <InlineSpan>[];
    for (var i = 0; i < row.segments.length; i++) {
      if (i > 0) spans.add(TextSpan(text: '/', style: slashStyle));
      final segment = row.segments[i];
      final hovered = _hoveredSegment?.path == segment.path;
      final activeIntermediate =
          widget.focusedItem &&
          widget.focusedPath == segment.path &&
          segment.path != row.path;
      spans.add(
        TextSpan(
          text: segment.name,
          style: baseStyle.copyWith(
            decoration: hovered
                ? TextDecoration.underline
                : baseStyle.decoration,
            decorationColor: hovered ? (color ?? foreground) : color,
            backgroundColor: activeIntermediate ? activeSegmentBg : null,
          ),
        ),
      );
    }
    return Text.rich(
      TextSpan(children: spans),
      key: _labelKey,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final left = 4 + row.depth * IdeExplorer.indent;
    final guides = CustomPaint(
      painter: _IndentGuidesPainter(
        row.depth,
        themeColors['tree.inactiveIndentGuidesStroke'],
      ),
      child: const SizedBox.expand(),
    );
    if (row.message case final message?) {
      final denied = row.error is IdeFileAccessDeniedException;
      return Stack(
        children: [
          Positioned.fill(child: guides),
          Padding(
            padding: EdgeInsets.only(left: left + 24, right: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: IdeHover(
                message: switch (row.error) {
                  final error? => localizedFileError(context.l10n, error),
                  null => message,
                },
                followMouse: true,
                child: Row(
                  children: [
                    if (denied) ...[
                      Icon(
                        Codicons.lock,
                        size: 12,
                        color: IdeListColors.errorForeground,
                      ),
                      const SizedBox(width: 4),
                    ],
                    Flexible(
                      child: Text(
                        denied
                            ? context.l10n.explorerNoPermission
                            : context.l10n.explorerCannotReadFolder(
                                switch (row.error) {
                                  final error? => localizedFileError(
                                    context.l10n,
                                    error,
                                  ),
                                  null => message,
                                },
                              ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: IdeListColors.errorForeground,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }
    final decoration = widget.decoration;
    final color = decoration?.color;
    final letter = decoration?.letter;
    final tooltipPath = _hoveredSegment?.path ?? row.path;
    final listRow = IdeListRow(
      selected: widget.selected,
      focusedItem: widget.focusedItem,
      focused: widget.focused,
      onTap: () => widget.onTap(_segmentAt(_lastPointerDown)),
      onDoubleTap: widget.onDoubleTap,
      onContextMenu: (position) =>
          widget.onContextMenu(position, _segmentAt(position)),
      // ResourceLabel's title (labels.ts): the path label, tildified as
      // `labelService.getUriLabel` does, then the link's and the decoration's.
      tooltip: _rowTooltip(context, row, _pathLabel(tooltipPath), decoration),
      builder: (context, hovered) {
        // The row's color (`listWidget.ts` `DefaultStyleController`), and
        // its twistie's: `icon.foreground`, but the row's when selected
        // unless the theme has a selection icon color.
        final foreground = widget.selected
            ? (widget.focused
                  ? IdeListColors.activeSelectionForeground
                  : IdeListColors.inactiveSelectionForeground)
            : hovered
            ? IdeListColors.hoverForeground
            : IdeListColors.foreground;
        final twistie = widget.selected
            ? themeColors.get(
                    widget.focused
                        ? 'list.activeSelectionIconForeground'
                        : 'list.inactiveSelectionIconForeground',
                  ) ??
                  foreground
            : themeColors['icon.foreground'];
        final labelColor = row.linkBroken && color == null && !widget.selected
            ? foreground.withValues(alpha: 0.55)
            : color;
        final fileIcon = row.isDirectory
            ? FolderIcon(row.path, size: 16, expanded: row.expanded)
            : FileIcon(row.path, size: 16);
        final icon = row.isSymbolicLink
            ? _SymlinkIcon(broken: row.linkBroken, icon: fileIcon)
            : fileIcon;
        return Stack(
          children: [
            Positioned.fill(child: guides),
            Padding(
              padding: EdgeInsets.only(left: left),
              child: Row(
                children: [
                  SizedBox(
                    width: 16,
                    child: row.isDirectory
                        ? Icon(
                            row.expanded
                                ? Codicons.chevronDown
                                : Codicons.chevronRight,
                            size: 16,
                            color: twistie,
                          )
                        : null,
                  ),
                  const SizedBox(width: 2),
                  icon,
                  const SizedBox(width: 5),
                  Expanded(
                    child: _buildLabel(foreground, labelColor, decoration),
                  ),
                  if (letter == '•')
                    // `bubble`: a dot for a folder with changes inside.
                    Padding(
                      padding: const EdgeInsets.only(left: 5, right: 14),
                      child: Icon(
                        Codicons.circleFilled,
                        size: 14,
                        color: (color ?? foreground).withValues(alpha: .4),
                      ),
                    )
                  else if (letter != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 5, right: 16),
                      child: Text(
                        letter,
                        style: TextStyle(
                          fontSize: 13 * .9,
                          fontWeight: FontWeight.w600,
                          color: (color ?? foreground).withValues(alpha: .75),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
    if (!row.isCompacted) return listRow;
    return MouseRegion(
      onHover: (event) => _updateHover(event.position),
      onExit: (_) => _clearHover(),
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (event) => _lastPointerDown = event.position,
        child: listRow,
      ),
    );
  }
}

/// A row's inline input: New File/Folder's name, or a rename.
class _ExplorerEditRow extends StatefulWidget {
  const _ExplorerEditRow({
    super.key,
    required this.row,
    required this.edit,
    required this.paths,
    required this.validate,
    required this.onSubmit,
    required this.onCancel,
  });

  final IdeExplorerRow row;
  final _ExplorerEdit edit;
  final p.Context paths;
  final IdeInputValidation? Function(String name) validate;
  final ValueChanged<String> onSubmit;
  final VoidCallback onCancel;

  @override
  State<_ExplorerEditRow> createState() => _ExplorerEditRowState();
}

class _ExplorerEditRowState extends State<_ExplorerEditRow> {
  late final TextEditingController _controller;
  final FocusNode _focus = FocusNode(debugLabel: 'explorer input');
  IdeInputValidation? _validation;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    final name = widget.edit.renaming == null
        ? ''
        : widget.paths.basename(widget.edit.renaming!);
    // A rename selects the name without its extension.
    final dot = name.lastIndexOf('.');
    final end = widget.edit.directory || dot <= 0 ? name.length : dot;
    _controller = TextEditingController(text: name)
      ..selection = TextSelection(baseOffset: 0, extentOffset: end);
    _focus.addListener(_blurred);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.removeListener(_blurred);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// Leaving the input accepts it, as VS Code's does.
  void _blurred() {
    if (!_focus.hasFocus && !_done && mounted) _submit();
  }

  void _submit() {
    if (_done) return;
    _done = true;
    widget.onSubmit(_controller.text);
  }

  void _cancel() {
    if (_done) return;
    _done = true;
    widget.onCancel();
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final left = 4 + IdeListColors.inset + row.depth * IdeExplorer.indent;
    final name = _controller.text;
    String prefix = '';
    String suffix = '';
    if (widget.edit.renaming case final renaming? when row.isCompacted) {
      final index = row.segments.indexWhere((s) => s.path == renaming);
      if (index > 0) {
        prefix =
            '${[for (final s in row.segments.take(index)) s.name].join('/')}/';
      }
      if (index >= 0 && index + 1 < row.segments.length) {
        suffix =
            '/${[for (final s in row.segments.skip(index + 1)) s.name].join('/')}';
      }
    }
    final siblingStyle = TextStyle(
      fontSize: 13,
      color: IdeListColors.foreground.withValues(alpha: 0.75),
    );
    return Padding(
      padding: EdgeInsets.only(left: left, right: IdeListColors.inset + 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Reserve room for the icon gap (18 + 16 + 5) and a usable input box
          // so long compacted prefixes/suffixes ellipsize instead of overflowing.
          const leadingWidth = 39.0;
          const minInputWidth = 60.0;
          final siblingCount =
              (prefix.isNotEmpty ? 1 : 0) + (suffix.isNotEmpty ? 1 : 0);
          final siblingMax = siblingCount == 0
              ? 0.0
              : ((constraints.maxWidth - leadingWidth - minInputWidth) /
                        siblingCount)
                    .clamp(0.0, double.infinity);
          return Row(
            children: [
              const SizedBox(width: 18),
              if (row.isDirectory)
                FolderIcon(
                  widget.paths.join(widget.edit.parent, name),
                  size: 16,
                )
              else
                FileIcon(name.isEmpty ? 'file' : name, size: 16),
              const SizedBox(width: 5),
              if (prefix.isNotEmpty && siblingMax > 0)
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: siblingMax),
                  child: Text(
                    prefix,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: siblingStyle,
                  ),
                ),
              Expanded(
                child: IdeInputBox(
                  controller: _controller,
                  focusNode: _focus,
                  fontSize: 13,
                  lineHeight: 18,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  validation: _validation,
                  floatingValidation: true,
                  onChanged: (value) =>
                      setState(() => _validation = widget.validate(value)),
                  onSubmitted: (_) => _submit(),
                  shortcuts: {
                    const SingleActivator(LogicalKeyboardKey.escape): _cancel,
                  },
                ),
              ),
              if (suffix.isNotEmpty && siblingMax > 0)
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: siblingMax),
                  child: Text(
                    suffix,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: siblingStyle,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// The row's indent guides, all in `tree.inactiveIndentGuidesStroke` (none
/// is the active one's).
class _IndentGuidesPainter extends CustomPainter {
  const _IndentGuidesPainter(this.depth, this.color);

  final int depth;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (depth == 0) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (var level = 0; level < depth; level++) {
      final x = 4 + level * IdeExplorer.indent + 8.5;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_IndentGuidesPainter oldDelegate) =>
      oldDelegate.depth != depth || oldDelegate.color != color;
}
