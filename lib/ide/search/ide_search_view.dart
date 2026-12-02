/*---------------------------------------------------------------------------------------------
 *  Copyright (c) Microsoft Corporation. All rights reserved.
 *  Licensed under the MIT License. See License.txt in the project root for license information.
 *--------------------------------------------------------------------------------------------*/

// The Search view: the search and replace inputs with their toggles, the
// files to include and exclude, the message, and the results by file with
// each match's preview and actions.
//
// Adapted from VS Code 6a598d4a13031703d483d103c1d934a36ad27971:
// src/vs/workbench/contrib/search/browser/searchView.ts, searchWidget.ts,
// patternInputWidget.ts, searchResultsView.ts, searchActions*.ts and
// media/searchview.css. What the keyboard does here are the workbench's
// commands (ide_workbench_keys.dart), on [IdeSearchViewState]'s
// `focusNextInputBox`, `moveFocusToResults`… as upstream's on `SearchView`.
//
// Deviations: there is no search editor or search history, "Search only in
// Open Editors" is not offered, replacing does not preview a diff, and one
// row of the results is both focused and selected.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../base/smooth_scroll.dart';
import '../../chat/widgets/hover_builder.dart';
import '../../keybindings/keybinding_service.dart';
import '../../l10n/l10n.dart';
import '../../theme/codicons.dart';
import '../../theme/app_theme.dart';
import '../../theme/material_file_icons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart';
import '../file_service.dart'
    show IdeBinaryFileException, IdeFileNotFoundException, IdeFileService;
import '../ide_commands.dart' show ideWithKeybinding;
import '../ide_dialog.dart';
import '../ide_hover.dart';
import '../ide_input.dart';
import '../ide_list.dart';
import '../ide_menu.dart';
import '../ide_panes.dart';
import '../ide_workspace.dart';
import '../lsp/lsp_protocol.dart';
import '../../workspace/islands.dart';
import 'search_tree.dart';
import 'text_search.dart';

export 'search_tree.dart'
    show
        IdeSearchFileResult,
        IdeSearchFileRow,
        IdeSearchFileSelection,
        IdeSearchFolderRow,
        IdeSearchFolderSelection,
        IdeSearchMatchRow,
        IdeSearchMatchSelection,
        IdeSearchRow,
        IdeSearchRowList,
        IdeSearchSelection;

/// The inputs of the Search view, for [IdeSearchSession.requestFocus].
enum IdeSearchInput { query, replace }

/// The Search view's inputs and results, kept by the workbench while other
/// views show; it runs the searches.
class IdeSearchSession extends ChangeNotifier {
  IdeSearchSession({this.engine = ideSearchText, this.read, this.watch});

  final IdeTextSearch engine;

  /// A file's text as the results match it again after it changes: an
  /// open document's own, unsaved edits and all, as upstream's
  /// `FileMatch.updateMatchesForModel` follows the editor. None: the
  /// results stay as searched.
  Future<String> Function(String path)? read;

  /// Changes to a folder's entries: the folders of the results' files are
  /// watched, and the files matched again (see [refresh]) as they change,
  /// an agent's edit or another program's.
  Stream<void> Function(String directory)? watch;

  final query = TextEditingController();
  final replace = TextEditingController();
  final includes = TextEditingController();
  final excludes = TextEditingController();

  bool matchCase = false;
  bool wholeWord = false;
  bool useRegExp = false;
  bool preserveCase = false;
  bool useExcludesAndIgnoreFiles = true;
  // Folded away at first, as upstream's: the replace input, and the files
  // to include and exclude; as the user left them after that.
  bool replaceShown = false;
  bool detailsShown = false;

  /// Whether results show as a folder tree rather than a flat list of files.
  bool get viewAsTree => _viewAsTree;
  bool _viewAsTree = false;
  set viewAsTree(bool value) {
    if (_viewAsTree == value) return;
    _viewAsTree = value;
    if (!value) {
      if (selected case IdeSearchFolderSelection(:final path)) {
        final first = filesUnderFolder(path).firstOrNull;
        selected = first == null ? null : IdeSearchFileSelection(first.path);
      }
    }
    _rowsCache = null;
    _changed();
  }

  final List<IdeSearchFileResult> results = [];
  final Set<String> collapsed = {};
  final Set<String> collapsedFolders = {};

  final IdeSearchTree _tree = IdeSearchTree();
  bool _treeDirty = true;
  IdeSearchRowList? _rowsCache;

  /// The last search's query, while its results show.
  IdeTextQuery? searched;
  bool searching = false;
  bool limitHit = false;

  /// Why the search failed (an invalid expression).
  String? error;

  /// After Replace All: what was replaced.
  String? replaced;

  /// Asks the view to focus [focusInput] (see [requestFocus]), once it
  /// shows if it does not: the view handles requests up to
  /// [focusHandled].
  int focusRequest = 0;
  int focusHandled = 0;
  IdeSearchInput focusInput = IdeSearchInput.query;

  /// The selected (focused) row of the results: a folder, a file, or a match.
  IdeSearchSelection? selected;

  StreamSubscription<Object>? _search;
  Timer? _debounce;
  bool _disposed = false;

  /// The files the last search found, still followed (see [refresh]) when
  /// a change leaves them without matches: they show again once they
  /// match again.
  final Set<String> _followed = {};

  /// Those to match again, once the changes settle.
  final Set<String> _stale = {};
  Timer? _refreshTimer;

  /// Counts the searches and clears, for a refresh read during one to be
  /// dropped after it.
  int _generation = 0;

  /// The folders of [_followed] watched, by folder.
  final Map<String, StreamSubscription<void>> _watches = {};
  Timer? _watchTimer;

  static const _refreshDelay = Duration(milliseconds: 250);

  /// The most folders watched for one search's results.
  static const _maxWatched = 100;

  int get matchCount =>
      results.fold(0, (count, file) => count + file.matches.length);

  /// Sets the workspace root(s) used to build the folder tree and format
  /// relative paths. Does not notify listeners.
  void setScope(String root, [List<String> roots = const []]) {
    if (_tree.setScope(root, roots)) {
      _treeDirty = true;
      _rowsCache = null;
    }
  }

  void _ensureTree() {
    if (!_treeDirty && _tree.fileCount == results.length) return;
    _tree.rebuild(results);
    _treeDirty = false;
  }

  /// Human-readable relative folder of [filePath] for list view.
  String? relativeFolderOf(String filePath) => _tree.relativeFolderOf(filePath);

  /// Human-readable relative path of [filePath] for Copy.
  String relativeFileOf(String filePath) => _tree.relativeFileOf(filePath);

  /// All files under [folderPath] in tree order.
  List<IdeSearchFileResult> filesUnderFolder(String folderPath) {
    _ensureTree();
    return _tree.filesUnder(folderPath);
  }

  /// What is kept of it for the next run, as VS Code keeps it with the
  /// workspace: the files to include and exclude, the options (#268),
  /// whether the replace input and the files show, and list vs tree view.
  Map<String, Object?> get kept => {
    if (includes.text.isNotEmpty) 'includes': includes.text,
    if (excludes.text.isNotEmpty) 'excludes': excludes.text,
    if (matchCase) 'matchCase': true,
    if (wholeWord) 'wholeWord': true,
    if (useRegExp) 'useRegExp': true,
    if (preserveCase) 'preserveCase': true,
    if (!useExcludesAndIgnoreFiles) 'useExcludesAndIgnoreFiles': false,
    if (replaceShown) 'replaceShown': true,
    if (detailsShown) 'detailsShown': true,
    if (_viewAsTree) 'viewAsTree': true,
  };

  /// As [kept] gave it, before it searches.
  void restore(Object? kept) {
    if (kept is! Map) return;
    String text(String key) => switch (kept[key]) {
      final String text => text,
      _ => '',
    };
    includes.text = text('includes');
    excludes.text = text('excludes');
    matchCase = kept['matchCase'] == true;
    wholeWord = kept['wholeWord'] == true;
    useRegExp = kept['useRegExp'] == true;
    preserveCase = kept['preserveCase'] == true;
    useExcludesAndIgnoreFiles = kept['useExcludesAndIgnoreFiles'] != false;
    replaceShown = kept['replaceShown'] == true;
    // Files to include or exclude kept: shown, not to be missed.
    detailsShown =
        kept['detailsShown'] == true ||
        includes.text.isNotEmpty ||
        excludes.text.isNotEmpty;
    _viewAsTree = kept['viewAsTree'] == true;
    _rowsCache = null;
  }

  /// Told when [kept] may have changed: as the inputs are typed in, and
  /// as anything else of it does.
  late final Listenable keptChanges = Listenable.merge([
    includes,
    excludes,
    this,
  ]);

  IdeTextQuery get currentQuery => IdeTextQuery(
    query.text,
    isRegExp: useRegExp,
    isCaseSensitive: matchCase,
    isWordMatch: wholeWord,
    includes: includes.text,
    excludes: excludes.text,
    useExcludesAndIgnoreFiles: useExcludesAndIgnoreFiles,
  );

  /// The query as a regular expression; null (and [error]) when invalid.
  RegExp? get regExp {
    try {
      return currentQuery.toRegExp();
    } on FormatException {
      return null;
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// The visible rows (cached, O(files + folders) flat index): each folder (in
  /// tree mode), each file, and its matches unless collapsed.
  IdeSearchRowList get rows {
    final cached = _rowsCache;
    if (cached != null &&
        (!_viewAsTree || (!_treeDirty && _tree.fileCount == results.length))) {
      return cached;
    }
    if (_viewAsTree) {
      _ensureTree();
      return _rowsCache = IdeSearchRowList.tree(
        _tree,
        collapsed,
        collapsedFolders,
      );
    }
    return _rowsCache = IdeSearchRowList.flat(results, collapsed);
  }

  /// The [selected] row's index in [rows]; -1 when none shows.
  int get selectedIndex => rows.indexOf(selected);

  /// Whether any visible folder or file is expanded (upstream
  /// `viewHasSomeCollapsibleResult`).
  bool get anyExpanded => results.isNotEmpty && rows.anyExpanded;

  /// Asks the view (shown, or once it shows) to focus [input].
  void requestFocus([IdeSearchInput input = IdeSearchInput.query]) {
    focusInput = input;
    focusRequest++;
    _changed();
  }

  /// Selects [row] (none: null).
  void select(IdeSearchRow? row) {
    selected = row?.selection;
    _changed();
  }

  /// Selects by [selection] key directly.
  void selectBy(IdeSearchSelection? selection) {
    selected = selection;
    _changed();
  }

  /// Selects the next (or previous) match, expanding its file (and ancestor
  /// folders in tree view), from the selected row, around the ends (upstream
  /// `SearchView.selectNextMatch` and `selectPreviousMatch`); null when there
  /// are none.
  IdeSearchMatchRow? selectMatch({required bool next}) {
    final orderedFiles = _viewAsTree
        ? () {
            _ensureTree();
            return IdeSearchRowList.filesInTreeOrder(_tree);
          }()
        : results;
    final all = <(IdeSearchFileResult, IdeTextMatch)>[
      for (final file in orderedFiles)
        for (final match in file.matches) (file, match),
    ];
    if (all.isEmpty) return null;
    final selected = this.selected;
    var at = switch (selected) {
      IdeSearchMatchSelection(:final path, :final match) => all.indexWhere(
        (pair) => pair.$1.path == path && pair.$2 == match,
      ),
      IdeSearchFileSelection(:final path) => () {
        final first = all.indexWhere((pair) => pair.$1.path == path);
        return first < 0 ? -1 : (next ? first - 1 : first);
      }(),
      IdeSearchFolderSelection(:final path) => () {
        final firstFile = filesUnderFolder(path).firstOrNull;
        if (firstFile == null) return -1;
        final first = all.indexWhere((pair) => pair.$1.path == firstFile.path);
        return first < 0 ? -1 : (next ? first - 1 : first);
      }(),
      null => -1,
    };
    final index = next
        ? (at + 1) % all.length
        : (at < 0 ? all.length - 1 : (at - 1) % all.length);
    final (file, match) = all[index];
    collapsed.remove(file.path);
    if (_viewAsTree) {
      _ensureTree();
      collapsedFolders.removeAll(_tree.ancestorFoldersOf(file.path));
    }
    this.selected = IdeSearchMatchSelection(file.path, match);
    _rowsCache = null;
    _changed();
    return IdeSearchMatchRow(file: file, match: match, depth: 0);
  }

  /// Cancel Search: the search running stops, with the results so far.
  void cancel() {
    _debounce?.cancel();
    unawaited(_search?.cancel());
    _search = null;
    if (!searching) return;
    searching = false;
    _changed();
  }

  /// `search.searchOnType`: searches 300ms after the last change.
  void searchSoon(String root) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () => search(root));
  }

  /// Searches under [root] now, replacing the results.
  void search(String root, {List<String>? roots}) {
    _debounce?.cancel();
    unawaited(_search?.cancel());
    _search = null;
    _forget();
    if (roots != null) {
      _tree.setScope(root, roots);
    } else if (_tree.root.isEmpty ||
        (!_tree.isMultiRoot && _tree.root != root)) {
      _tree.setScope(root, const []);
    }
    results.clear();
    collapsed.clear();
    collapsedFolders.clear();
    _tree.clear();
    _treeDirty = !_viewAsTree;
    _rowsCache = null;
    limitHit = false;
    error = null;
    replaced = null;
    final query = currentQuery;
    if (query.pattern.isEmpty) {
      searched = null;
      searching = false;
      _changed();
      return;
    }
    try {
      query.toRegExp();
    } on FormatException catch (e) {
      searched = null;
      searching = false;
      error = e.message;
      _changed();
      return;
    }
    searched = query;
    searching = true;
    _changed();
    _search = engine(root, query).listen(
      (event) {
        switch (event) {
          case IdeFileMatches(:final path, :final matches):
            _followed.add(path);
            _insert(IdeSearchFileResult(path, [...matches]));
            _watchSoon();
          case IdeTextSearchComplete(:final limitHit):
            this.limitHit = limitHit;
            searching = false;
        }
        _changed();
      },
      onError: (Object e) {
        error = '$e';
        searching = false;
        _changed();
      },
      onDone: () {
        searching = false;
        _changed();
      },
    );
  }

  /// Adds [result] among [results] in their order, and incrementally into the
  /// folder trie when tree view is active.
  void _insert(IdeSearchFileResult result) {
    // The first after it, by halves: a search may find thousands.
    var low = 0;
    var high = results.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (compareSearchFileResults(results[middle], result) > 0) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    results.insert(low, result);
    if (_viewAsTree && !_treeDirty) {
      _tree.insert(result);
    } else {
      _treeDirty = true;
    }
    _rowsCache = null;
  }

  void _removeFile(IdeSearchFileResult file) {
    results.remove(file);
    collapsed.remove(file.path);
    if (!_treeDirty) _tree.remove(file.path);
    _rowsCache = null;
  }

  /// Stops following the last search's files.
  void _forget() {
    _generation++;
    _followed.clear();
    _stale.clear();
    _refreshTimer?.cancel();
    _watchTimer?.cancel();
    _watchTimer = null;
    for (final watch in _watches.values) {
      unawaited(watch.cancel());
    }
    _watches.clear();
  }

  /// Matches the files at [paths] again soon, those of the last search's
  /// results among them: what they match now replaces their matches, a
  /// file left without any drops out of the results (and comes back when
  /// it matches again), one gone or binary now too.
  void refresh(Iterable<String> paths) {
    if (read == null || searched == null || _disposed) return;
    final before = _stale.length;
    _stale.addAll(paths.where(_followed.contains));
    if (_stale.length == before) return;
    _refreshTimer?.cancel();
    _refreshTimer = Timer(_refreshDelay, () => unawaited(_refreshStale()));
  }

  Future<void> _refreshStale() async {
    final read = this.read;
    final query = searched;
    if (read == null || query == null) return;
    final generation = _generation;
    final paths = [..._stale];
    _stale.clear();
    final RegExp regExp;
    try {
      regExp = query.toRegExp();
    } on FormatException {
      return;
    }
    var changed = false;
    for (final path in paths) {
      List<IdeTextMatch> matches;
      try {
        final text = await read(path);
        matches = ideMatchLines(
          text,
          regExp,
          limit: query.maxResults,
          multiline: query.isMultiline,
        );
      } on IdeFileNotFoundException {
        matches = const [];
      } on IdeBinaryFileException {
        matches = const [];
      } catch (_) {
        // Not read this time (too large, a host away): left as it was.
        continue;
      }
      if (_disposed || generation != _generation) return;
      if (!_followed.contains(path)) continue;
      changed = _rematched(path, matches) || changed;
    }
    if (changed) _changed();
  }

  /// [path]'s results now [matches]; whether anything changed.
  bool _rematched(String path, List<IdeTextMatch> matches) {
    final file = results.where((file) => file.path == path).firstOrNull;
    if (file != null && _sameMatches(file.matches, matches)) return false;
    if (file == null && matches.isEmpty) return false;
    final selected = this.selected;
    if (matches.isEmpty) {
      if (file != null) _removeFile(file);
    } else if (file == null) {
      _insert(IdeSearchFileResult(path, [...matches]));
    } else {
      file.matches
        ..clear()
        ..addAll(matches);
      _rowsCache = null;
    }
    // The selected match, where its line still has it; else its file's
    // row, while it shows.
    switch (selected) {
      case IdeSearchMatchSelection(path: final selectedPath, :final match)
          when selectedPath == path:
        final same = matches
            .where((m) => m.line == match.line && m.start == match.start)
            .firstOrNull;
        this.selected = same != null
            ? IdeSearchMatchSelection(path, same)
            : matches.isEmpty
            ? null
            : IdeSearchFileSelection(path);
      case IdeSearchFileSelection(path: final selectedPath)
          when selectedPath == path && matches.isEmpty:
        this.selected = null;
      default:
        break;
    }
    return true;
  }

  static bool _sameMatches(List<IdeTextMatch> a, List<IdeTextMatch> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final (x, y) = (a[i], b[i]);
      if (x.line != y.line ||
          x.endLine != y.endLine ||
          x.start != y.start ||
          x.end != y.end ||
          x.text != y.text) {
        return false;
      }
    }
    return true;
  }

  /// Watches the folders of [_followed], once the results coming in
  /// settle: each file's come in a message of its own.
  void _watchSoon() {
    if (watch == null || _watchTimer != null) return;
    _watchTimer = Timer(_refreshDelay, () {
      _watchTimer = null;
      _watchFollowed();
    });
  }

  void _watchFollowed() {
    final watch = this.watch;
    if (watch == null) return;
    final folders = <String, List<String>>{};
    for (final path in _followed) {
      final folder = _dirname(path);
      final files = folders[folder];
      if (files != null) {
        files.add(path);
      } else if (folders.length < _maxWatched) {
        folders[folder] = [path];
      }
    }
    for (final folder in _watches.keys.toList()) {
      if (!folders.containsKey(folder)) {
        unawaited(_watches.remove(folder)!.cancel());
      }
    }
    for (final folder in folders.keys) {
      _watches[folder] ??= watch(folder).listen(
        (_) => refresh(_followed.where((path) => _dirname(path) == folder)),
        onError: (Object _) {},
      );
    }
  }

  /// A remote host's paths may be Windows' or POSIX, whatever this one's.
  static String _dirname(String path) =>
      (path.contains(r'\') && !path.startsWith('/') ? p.windows : p.posix)
          .dirname(path);

  /// Clear Search Results: the inputs too, as VS Code clears them.
  void clear() {
    _debounce?.cancel();
    unawaited(_search?.cancel());
    _search = null;
    _forget();
    query.clear();
    replace.clear();
    results.clear();
    collapsed.clear();
    collapsedFolders.clear();
    _tree.clear();
    _treeDirty = !_viewAsTree;
    _rowsCache = null;
    selected = null;
    searched = null;
    searching = false;
    limitHit = false;
    error = null;
    replaced = null;
    _changed();
  }

  void dismiss(IdeSearchFileResult file, [IdeTextMatch? match]) {
    if (match == null) {
      // Dismissed: not to come back as the file changes.
      _followed.remove(file.path);
      _removeFile(file);
    } else if (file.matches.length == 1) {
      _removeFile(file);
    } else {
      file.matches.remove(match);
      _rowsCache = null;
    }
    _changed();
  }

  /// Dismisses every file under [folderPath].
  void dismissFolder(String folderPath) {
    _ensureTree();
    final files = _tree.filesUnder(folderPath);
    if (files.isEmpty) return;
    for (final file in files) {
      _followed.remove(file.path);
      _removeFile(file);
    }
    collapsedFolders.remove(folderPath);
    _rowsCache = null;
    _changed();
  }

  /// Removes [matches] from [file] (after Replace), dropping [file] when none
  /// remain. Does not notify listeners (caller calls [notify] once done).
  void removeMatches(IdeSearchFileResult file, Iterable<IdeTextMatch> matches) {
    for (final match in matches) {
      file.matches.remove(match);
    }
    if (file.matches.isEmpty) {
      _removeFile(file);
    } else {
      _rowsCache = null;
    }
  }

  /// Find in Folder...: searches in [relativeFolder].
  void findInFolder(String relativeFolder, String root) {
    includes.text = relativeFolder.isEmpty ? '' : './$relativeFolder';
    detailsShown = true;
    focusInput = IdeSearchInput.query;
    focusRequest++;
    if (query.text.isNotEmpty) {
      search(root);
    } else {
      _changed();
    }
  }

  void toggleCollapsed(String path) {
    if (!collapsed.remove(path)) collapsed.add(path);
    _rowsCache = null;
    _changed();
  }

  void toggleFolderCollapsed(String path) {
    if (!collapsedFolders.remove(path)) collapsedFolders.add(path);
    _rowsCache = null;
    _changed();
  }

  /// Collapse All when anything is expanded, else Expand All.
  void toggleCollapseAll() => anyExpanded ? collapseAll() : expandAll();

  /// Collapse All: a match selected gives way to its file (or top folder in
  /// tree view).
  void collapseAll() {
    collapsed.addAll(results.map((file) => file.path));
    if (_viewAsTree) {
      _ensureTree();
      collapsedFolders.addAll(_tree.compactedFolderPaths());
      switch (selected) {
        case IdeSearchMatchSelection(:final path):
        case IdeSearchFileSelection(:final path):
          final top = _tree.topFolderOfPath(path, isFolder: false);
          selected = top != null
              ? IdeSearchFolderSelection(top)
              : IdeSearchFileSelection(path);
        case IdeSearchFolderSelection(:final path):
          final top = _tree.topFolderOfPath(path, isFolder: true);
          if (top != null) selected = IdeSearchFolderSelection(top);
        case null:
          break;
      }
    } else {
      if (selected case IdeSearchMatchSelection(:final path)) {
        selected = IdeSearchFileSelection(path);
      }
    }
    _rowsCache = null;
    _changed();
  }

  void expandAll() {
    collapsed.clear();
    collapsedFolders.clear();
    _rowsCache = null;
    _changed();
  }

  void notify() {
    _rowsCache = null;
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    unawaited(_search?.cancel());
    _forget();
    query.dispose();
    replace.dispose();
    includes.dispose();
    excludes.dispose();
    super.dispose();
  }
}

/// A selected row's text: the list's selection foreground, focused or not;
/// the side bar's where the theme has none.
Color _selectedForeground({required bool focused}) {
  final colors = themeColors;
  return colors.get(
        focused
            ? 'list.activeSelectionForeground'
            : 'list.inactiveSelectionForeground',
      ) ??
      colors['sideBar.foreground'];
}

/// What replacing needs of a project: its open documents and files, and
/// how to write them. The IDE's [IdeWorkspace] is one; a host that offers
/// searching alone (the chat's side panel) passes none, and the Replace
/// inputs and buttons are not shown.
abstract interface class IdeSearchReplaceBackend {
  /// The project's open documents, whose unsaved text is what a replace
  /// works on.
  List<IdeDocument> get documents;

  /// The project's files, read and written.
  IdeFileService get files;

  /// Replaces the open document at [path]'s text (in the editor).
  void edit(String path, String text);

  /// Writes [document] out.
  Future<void> save(IdeDocument document);

  /// Tells the project's Git the files changed.
  void refreshGit();
}

class IdeSearchView extends StatefulWidget {
  const IdeSearchView({
    super.key,
    required this.session,
    required this.root,
    this.roots = const [],
    required this.onOpen,
    this.replaceBackend,
    this.onEscape,
    this.onError,
    this.titleActions = const [],
    this.titleBorder,
    this.background,
  });

  final IdeSearchSession session;

  /// The folder searched.
  final String root;

  /// The folders of a multi-folder workspace; empty for a single-folder project.
  final List<String> roots;

  /// Where replacing writes; null where only searching is offered (the
  /// side panel's), and the Replace inputs and buttons show not at all.
  final IdeSearchReplaceBackend? replaceBackend;

  /// Opens a match: its file with [range] selected; [focusEditor] when
  /// double-clicked.
  final Future<void> Function(
    String path,
    LspRange range, {
    required bool focusEditor,
  })
  onOpen;

  /// Escape in the search input: what the host does with it (the side
  /// panel closes the search and brings its tree back; the IDE leaves the
  /// workbench's own command to it, and gives none).
  final VoidCallback? onEscape;
  final ValueChanged<Object>? onError;

  /// The host's actions in the title, before the view's own (the side
  /// panel's, back to its tree).
  final List<Widget> titleActions;

  /// The line under the title, beside an editor's tabs (see
  /// [IdeViewTitle.border]).
  final Color? titleBorder;

  /// Behind it, the side bar's where not given.
  final Color? background;

  @override
  State<IdeSearchView> createState() => IdeSearchViewState();
}

/// The Search view's keyboard (upstream `SearchView`'s): its inputs and
/// its results, which the workbench's search commands and `list.*` move
/// in (see [contextKey]).
class IdeSearchViewState extends State<IdeSearchView>
    with IdeKeyboardList<IdeSearchView> {
  final FocusNode _queryFocus = FocusNode(debugLabel: 'search');
  final FocusNode _replaceFocus = FocusNode(debugLabel: 'search replace');
  final FocusNode _includesFocus = FocusNode(debugLabel: 'search include');
  final FocusNode _excludesFocus = FocusNode(debugLabel: 'search exclude');
  final FocusNode _resultsFocus = FocusNode(debugLabel: 'search results');
  final ScrollController _scroll = SmoothScrollController();

  /// The selection last scrolled into view.
  IdeSearchSelection? _revealed;

  IdeSearchSession get _session => widget.session;
  String get _root => widget.root;

  /// Whether the Replace inputs and buttons show: only where a host offers
  /// replacing ([IdeSearchView.replaceBackend]); a searching-alone host
  /// (the chat's side panel) shows none of them.
  bool get _replacing => widget.replaceBackend != null && _session.replaceShown;

  List<FocusNode> get _focusNodes => [
    _queryFocus,
    _replaceFocus,
    _includesFocus,
    _excludesFocus,
    _resultsFocus,
  ];

  @override
  void initState() {
    super.initState();
    _session.setScope(widget.root, widget.roots);
    _session.addListener(_changed);
    for (final node in _focusNodes) {
      node.addListener(_focusChanged);
    }
    _revealed = _session.selected;
    WidgetsBinding.instance.addPostFrameCallback((_) => _changed());
  }

  @override
  void didUpdateWidget(IdeSearchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session.removeListener(_changed);
      widget.session.addListener(_changed);
    }
    _session.setScope(widget.root, widget.roots);
  }

  @override
  void dispose() {
    _session.removeListener(_changed);
    for (final node in _focusNodes) {
      node.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  void _focusChanged() {
    if (mounted) setState(() {});
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    final session = _session;
    final focus = session.focusRequest != session.focusHandled;
    final reveal = session.selected != _revealed;
    if (!focus && !reveal) return;
    session.focusHandled = session.focusRequest;
    _revealed = session.selected;
    // After the rebuild: the replace input may show only then.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (focus) {
        _focusSearchWidget(
          replace: session.focusInput == IdeSearchInput.replace,
        );
      }
      if (reveal && session.selectedIndex >= 0) {
        ideRevealRow(_scroll, session.selectedIndex);
      }
    });
  }

  void _toggle(void Function() change) {
    change();
    _session.search(_root);
  }

  /// [command]'s keybinding, for a tooltip or a menu.
  String? _keybinding(String command) =>
      KeybindingService.instance.labelFor(command);

  /// [withKeys]' text with [command]'s keybinding, if it has one.
  String _withKeys(String Function(String keys) withKeys, String command) =>
      ideWithKeybinding(withKeys, _keybinding(command));

  // --- Keyboard ------------------------------------------------------------

  /// The focused row of the results, while they have the keyboard.
  IdeSearchRow? get _focusedRow {
    if (!_resultsFocus.hasFocus) return null;
    final index = _session.selectedIndex;
    return index < 0 ? null : _session.rows[index];
  }

  /// The view's context keys (upstream `Constants.SearchContext`'s that
  /// follow the focus); null for others.
  Object? contextKey(String key) {
    final row = _focusedRow;
    return switch (key) {
      'inputBoxFocus' =>
        _queryFocus.hasFocus ||
            _replaceFocus.hasFocus ||
            _includesFocus.hasFocus ||
            _excludesFocus.hasFocus,
      'searchInputBoxFocus' => _queryFocus.hasFocus,
      'replaceInputBoxFocus' => _replaceFocus.hasFocus,
      'patternIncludesInputBoxFocus' => _includesFocus.hasFocus,
      'patternExcludesInputBoxFocus' => _excludesFocus.hasFocus,
      'firstMatchFocus' => row != null && _session.selectedIndex == 0,
      'fileMatchOrMatchFocus' =>
        row is IdeSearchFileRow || row is IdeSearchMatchRow,
      'fileMatchOrFolderMatchFocus' ||
      'fileMatchOrFolderMatchWithResourceFocus' =>
        row is IdeSearchFileRow || row is IdeSearchFolderRow,
      'fileMatchFocus' => row is IdeSearchFileRow,
      'matchFocus' => row is IdeSearchMatchRow,
      'folderMatchFocus' => row is IdeSearchFolderRow,
      'isEditableItem' => true,
      _ => null,
    };
  }

  /// Focuses [node], its text selected (upstream `focus(select: true)`).
  void _focusField(FocusNode node, TextEditingController controller) {
    node.requestFocus();
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: controller.text.length,
    );
  }

  /// The search input focused, or the replace input if [replace] and it
  /// shows (upstream `SearchWidget.focus`).
  void _focusSearchWidget({bool replace = false}) {
    if (replace && _replacing) {
      _focusField(_replaceFocus, _session.replace);
    } else {
      _focusField(_queryFocus, _session.query);
    }
  }

  /// Focus Next Input: search, replace, files to include, files to exclude,
  /// then the results (upstream `focusNextInputBox`).
  void focusNextInputBox() {
    if (_queryFocus.hasFocus) {
      if (_replacing) {
        _focusSearchWidget(replace: true);
      } else {
        _moveFocusFromSearchOrReplace();
      }
    } else if (_replaceFocus.hasFocus) {
      _moveFocusFromSearchOrReplace();
    } else if (_includesFocus.hasFocus) {
      _focusField(_excludesFocus, _session.excludes);
    } else if (_excludesFocus.hasFocus) {
      moveFocusToResults(selectFirst: true);
    }
  }

  void _moveFocusFromSearchOrReplace() {
    if (_session.detailsShown) {
      _focusField(_includesFocus, _session.includes);
    } else {
      moveFocusToResults(selectFirst: true);
    }
  }

  /// Focus Previous Input, and Focus Search From Results (upstream
  /// `focusPreviousInputBox`).
  void focusPreviousInputBox() {
    if (_replaceFocus.hasFocus) {
      _focusSearchWidget();
    } else if (_includesFocus.hasFocus) {
      _focusSearchWidget(replace: true);
    } else if (_excludesFocus.hasFocus) {
      _focusField(_includesFocus, _session.includes);
    } else if (_resultsFocus.hasFocus) {
      if (_session.detailsShown) {
        _focusField(_excludesFocus, _session.excludes);
      } else {
        _focusSearchWidget(replace: true);
      }
    }
  }

  /// Focus List: the results focused; with [selectFirst], their first row
  /// when none is (upstream `moveFocusToResults`,
  /// `selectTreeIfNotSelected`).
  void moveFocusToResults({bool selectFirst = false}) {
    _resultsFocus.requestFocus();
    final rows = _session.rows;
    if (selectFirst && _session.selectedIndex < 0 && rows.isNotEmpty) {
      _session.select(rows.first);
    }
  }

  /// Toggle Query Details: the files to include and exclude shown, the
  /// first focused, or hidden, the search input focused.
  void toggleQueryDetails({bool? show}) {
    final session = _session;
    session.detailsShown = show ?? !session.detailsShown;
    session.notify();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (session.detailsShown) {
        _focusField(_includesFocus, session.includes);
      } else {
        _focusSearchWidget();
      }
    });
  }

  /// Close Replace Widget: the replace input hidden, the search input
  /// focused.
  void closeReplace() {
    _session.replaceShown = false;
    _session.notify();
    _focusSearchWidget();
  }

  /// Open Match: the focused match, or a file's first, opened in the
  /// editor, which is focused.
  void openFocused() {
    switch (_focusedRow) {
      case IdeSearchMatchRow(:final file, :final match):
        unawaited(_openMatch(file, match, focusEditor: true));
      case IdeSearchFileRow(:final file):
        final match = file.matches.firstOrNull;
        if (match != null) {
          unawaited(_openMatch(file, match, focusEditor: true));
        }
      case IdeSearchFolderRow() || null:
        break;
    }
  }

  /// Dismiss: the focused row's matches gone from the results, the row
  /// now in its place focused.
  void removeFocused() {
    final index = _session.selectedIndex;
    if (index < 0) return;
    switch (_session.rows[index]) {
      case IdeSearchFolderRow(:final path):
        _session.dismissFolder(path);
      case IdeSearchFileRow(:final file):
        _session.dismiss(file);
      case IdeSearchMatchRow(:final file, :final match):
        _session.dismiss(file, match);
    }
    _focusRowNear(index);
  }

  /// Replace, and Replace All in a file or folder row: the focused row's
  /// matches replaced, the row now in its place focused.
  void replaceFocused() {
    final index = _session.selectedIndex;
    if (index < 0 || !_session.replaceShown) return;
    final targets = switch (_session.rows[index]) {
      IdeSearchFolderRow(:final path) => {
        for (final file in _session.filesUnderFolder(path))
          file: [...file.matches],
      },
      IdeSearchFileRow(:final file) => {
        file: [...file.matches],
      },
      IdeSearchMatchRow(:final file, :final match) => {
        file: [match],
      },
    };
    if (targets.isEmpty) return;
    unawaited(
      _replace(targets).then((_) {
        if (mounted) _focusRowNear(index);
      }),
    );
  }

  void _focusRowNear(int index) {
    final rows = _session.rows;
    _session.select(
      rows.isEmpty ? null : rows[math.min(index, rows.length - 1)],
    );
    _resultsFocus.requestFocus();
  }

  /// Replace All, confirmed.
  void replaceAll() => unawaited(_replaceAll());

  /// Copy: the focused row's text; Copy Path: its file's or folder's path;
  /// Copy All.
  void copyFocused({bool path = false}) {
    final text = switch (_focusedRow) {
      IdeSearchFolderRow(path: final folderPath) =>
        path ? folderPath : _copyFolderText(folderPath),
      IdeSearchFileRow(:final file) => path ? file.path : _copyText(file),
      IdeSearchMatchRow(:final file, :final match) =>
        path ? file.path : _copyText(file, match),
      null => null,
    };
    if (text == null) return;
    unawaited(Clipboard.setData(ClipboardData(text: text)));
  }

  void copyAll() => unawaited(
    Clipboard.setData(
      ClipboardData(
        text: [for (final file in _session.results) _copyText(file)]
            .join('\n\n'),
      ),
    ),
  );

  // --- The results as a list (`list.*`) -------------------------------------

  @override
  bool get listHasFocus => _resultsFocus.hasFocus;

  @override
  int get listLength => _session.rows.length;

  @override
  int get listFocusedIndex => _session.selectedIndex;

  @override
  int get listPageSize => ideRowsPerPage(_scroll);

  @override
  void listFocusAt(int index) => _session.select(_session.rows[index]);

  /// A folder or file row toggles, a match opens (upstream `selectElement`).
  @override
  void listSelect() {
    switch (_focusedRow) {
      case IdeSearchFolderRow(:final path):
        _session.toggleFolderCollapsed(path);
      case IdeSearchFileRow(:final file):
        _session.toggleCollapsed(file.path);
      case IdeSearchMatchRow():
        openFocused();
      case null:
        break;
    }
  }

  @override
  void listToggleExpand() {
    switch (_focusedRow) {
      case IdeSearchFolderRow(:final path):
        _session.toggleFolderCollapsed(path);
      case IdeSearchFileRow(:final file):
        _session.toggleCollapsed(file.path);
      default:
        listSelect();
    }
  }

  @override
  void listExpand() {
    final index = _session.selectedIndex;
    if (index < 0 || !_resultsFocus.hasFocus) return;
    final rows = _session.rows;
    switch (rows[index]) {
      case IdeSearchFolderRow(:final path, :final expanded):
        if (!expanded) {
          _session.toggleFolderCollapsed(path);
        } else if (index + 1 < rows.length) {
          _session.select(rows[index + 1]);
        }
      case IdeSearchFileRow(:final file, :final expanded):
        if (!expanded) {
          _session.toggleCollapsed(file.path);
        } else if (file.matches.isNotEmpty) {
          _session.selectBy(
            IdeSearchMatchSelection(file.path, file.matches.first),
          );
        }
      case IdeSearchMatchRow():
        break;
    }
  }

  @override
  void listCollapse() {
    switch (_focusedRow) {
      case IdeSearchMatchRow(:final file):
        _session.selectBy(IdeSearchFileSelection(file.path));
      case IdeSearchFileRow(
        :final file,
        :final expanded,
        :final parentFolderPath,
      ):
        if (expanded) {
          _session.toggleCollapsed(file.path);
        } else if (parentFolderPath != null) {
          _session.selectBy(IdeSearchFolderSelection(parentFolderPath));
        }
      case IdeSearchFolderRow(
        :final path,
        :final expanded,
        :final parentFolderPath,
      ):
        if (expanded) {
          _session.toggleFolderCollapsed(path);
        } else if (parentFolderPath != null) {
          _session.selectBy(IdeSearchFolderSelection(parentFolderPath));
        }
      case null:
        break;
    }
  }

  @override
  void listCollapseAll() => _session.collapseAll();

  @override
  bool listTreeKey(String key) {
    final row = _focusedRow;
    if (row == null) return false;
    return switch (row) {
      IdeSearchFolderRow(:final expanded, :final parentFolderPath) =>
        switch (key) {
          'treeElementCanCollapse' => expanded,
          'treeElementCanExpand' => !expanded,
          'treeElementHasChild' => expanded,
          'treeElementHasParent' => parentFolderPath != null,
          _ => false,
        },
      IdeSearchFileRow(:final file, :final expanded, :final parentFolderPath) =>
        switch (key) {
          'treeElementCanCollapse' => expanded,
          'treeElementCanExpand' => !expanded,
          'treeElementHasChild' => expanded && file.matches.isNotEmpty,
          'treeElementHasParent' => parentFolderPath != null,
          _ => false,
        },
      IdeSearchMatchRow() => switch (key) {
        'treeElementHasParent' => true,
        _ => false,
      },
    };
  }

  // --- Replace -------------------------------------------------------------

  /// Replaces [matches] by file: open documents are edited (and saved
  /// when they had no unsaved changes), other files are rewritten. Returns
  /// how many were replaced.
  Future<int> _replace(
    Map<IdeSearchFileResult, List<IdeTextMatch>> matches,
  ) async {
    final regExp = _session.regExp;
    final searched = _session.searched;
    final backend = widget.replaceBackend;
    if (regExp == null || searched == null || backend == null) return 0;
    var count = 0;
    for (final MapEntry(key: file, value: list) in matches.entries) {
      try {
        final open = backend.documents
            .where((doc) => doc.path == file.path)
            .firstOrNull;
        final text = open?.text ?? await backend.files.read(file.path);
        final (updated, replaced) = _applyReplace(text, list, regExp);
        if (replaced == 0) continue;
        if (open != null) {
          if (open.readOnly) continue;
          final wasDirty = open.dirty;
          backend.edit(file.path, updated);
          if (!wasDirty) await backend.save(open);
        } else {
          await backend.files.write(file.path, updated, expectedText: text);
        }
        count += replaced;
        _session.removeMatches(file, list);
      } catch (error) {
        widget.onError?.call(error);
      }
    }
    backend.refreshGit();
    _session.notify();
    return count;
  }

  /// [text] with [matches] replaced, where their lines are unchanged.
  (String, int) _applyReplace(
    String text,
    List<IdeTextMatch> matches,
    RegExp regExp,
  ) {
    final lineStarts = [0];
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) lineStarts.add(i + 1);
    }
    final sorted = [...matches]
      ..sort((a, b) => a.line != b.line ? b.line - a.line : b.start - a.start);
    var result = text;
    var count = 0;
    for (final match in sorted) {
      if (match.line >= lineStarts.length) continue;
      final start = lineStarts[match.line];
      if (!text.startsWith(match.text, start)) continue;
      final replacement = ideReplaceString(
        match,
        _session.replace.text,
        regExp: regExp,
        isRegExp: _session.useRegExp,
        preserveCase: _session.preserveCase,
      );
      result = result.replaceRange(
        start + match.start,
        start + match.end,
        replacement,
      );
      count++;
    }
    return (result, count);
  }

  /// Replace All, confirmed as VS Code confirms it.
  Future<void> _replaceAll() async {
    final occurrences = _session.matchCount;
    final files = _session.results.length;
    if (occurrences == 0) return;
    final value = _session.replace.text;
    final l10n = context.l10n;
    final counts = l10n.searchOccurrences(occurrences, files);
    final pick = await showIdeDialog(
      context,
      type: IdeDialogType.question,
      message: value.isEmpty
          ? l10n.searchConfirmReplace(counts)
          : l10n.searchConfirmReplaceWith(counts, value),
      buttons: [l10n.searchReplace],
    );
    if (pick != 0 || !mounted) return;
    final replaced = await _replace({
      for (final file in [..._session.results]) file: [...file.matches],
    });
    if (!mounted) return;
    final done = l10n.searchOccurrences(replaced, files);
    _session.replaced = value.isEmpty
        ? l10n.searchReplaced(done)
        : l10n.searchReplacedWith(done, value);
    _session.notify();
  }

  // --- Widgets -------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final anyExpanded = session.anyExpanded;
    // The title's actions are the view's commands: their keybindings in
    // their tooltips (searchActionsTopBar.ts, in `MenuId.ViewTitle`).
    final keys = KeybindingService.instance;
    return ColoredBox(
      color:
          widget.background ??
          Islands.underOr(context, AppColors.sidebarSurface),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IdeViewTitle(
            context.l10n.searchTitle,
            border: widget.titleBorder,
            actions: [
              ...widget.titleActions,
              IdePaneAction(
                icon: Codicons.refresh,
                tooltip: keys.titleWithKeybinding(
                  context.l10n.commonRefresh,
                  'search.action.refreshSearchResults',
                ),
                onPressed: session.query.text.isEmpty
                    ? null
                    : () => session.search(_root),
              ),
              IdePaneAction(
                icon: Codicons.clearAll,
                tooltip: keys.titleWithKeybinding(
                  context.l10n.searchClearResults,
                  'search.action.clearSearchResults',
                ),
                onPressed: session.query.text.isEmpty && session.results.isEmpty
                    ? null
                    : session.clear,
              ),
              IdePaneAction(
                icon: session.viewAsTree
                    ? Codicons.listFlat
                    : Codicons.listTree,
                tooltip: session.viewAsTree
                    ? keys.titleWithKeybinding(
                        context.l10n.scmViewAsList,
                        'search.action.viewAsList',
                      )
                    : keys.titleWithKeybinding(
                        context.l10n.scmViewAsTree,
                        'search.action.viewAsTree',
                      ),
                onPressed: () => session.viewAsTree = !session.viewAsTree,
              ),
              IdePaneAction(
                icon: anyExpanded ? Codicons.collapseAll : Codicons.expandAll,
                tooltip: anyExpanded
                    ? keys.titleWithKeybinding(
                        context.l10n.commonCollapseAll,
                        'search.action.collapseSearchResults',
                      )
                    : keys.titleWithKeybinding(
                        context.l10n.commonExpandAll,
                        'search.action.expandSearchResults',
                      ),
                onPressed: session.results.isEmpty
                    ? null
                    : session.toggleCollapseAll,
              ),
            ],
          ),
          SizedBox(
            height: 2,
            child: session.searching
                ? LinearProgressIndicator(
                    minHeight: 2,
                    backgroundColor: Colors.transparent,
                    color: themeColors['progressBar.background'],
                  )
                : null,
          ),
          _widgets(),
          _details(),
          _messages(),
          Expanded(child: _results()),
        ],
      ),
    );
  }

  /// The search and replace inputs' (`textarea.input`), 2px shorter than
  /// the others.
  static const _widgetPadding = EdgeInsets.fromLTRB(6, 3, 0, 3);

  /// `.search-widgets-container`: the replace toggle, and the search and
  /// replace inputs.
  Widget _widgets() {
    final session = _session;
    final regExpError = session.error;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 4, 12, 6),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Only where replacing is offered: the searching-alone host
            // has nothing to toggle, its room kept so that the input lines
            // up with the include and exclude ones as it does here.
            if (widget.replaceBackend != null)
              _ToggleReplace(
                expanded: _replacing,
                onPressed: () {
                  session.replaceShown = !session.replaceShown;
                  session.notify();
                },
              )
            else
              const SizedBox(width: _ToggleReplace.width),
            const SizedBox(width: 2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  IdeInputBox(
                    controller: session.query,
                    focusNode: _queryFocus,
                    autofocus: true,
                    placeholder: context.l10n.searchTitle,
                    semanticsLabel: context.l10n.searchTitle,
                    padding: _widgetPadding,
                    // Lines pasted kept, as upstream's: it grows with
                    // them, and searches across lines.
                    maxLines: _queryMaxLines,
                    validation: regExpError == null
                        ? null
                        : IdeInputValidation(regExpError),
                    onChanged: (_) => session.searchSoon(_root),
                    shortcuts: {
                      // Enter searches; Ctrl+Enter (on a Mac too) is a new
                      // line, as upstream's `ctrlKeyMod | Enter`.
                      const SingleActivator(LogicalKeyboardKey.enter): () =>
                          session.search(_root),
                      const SingleActivator(
                        LogicalKeyboardKey.enter,
                        control: true,
                      ): () =>
                          _insertNewline(session.query),
                      // Escape leaves to the host where it asked for it
                      // (the side panel's search closes with it); the IDE
                      // passes none, and its own command handles the key.
                      const SingleActivator(LogicalKeyboardKey.escape):
                          ?widget.onEscape,
                    },
                    toggles: [
                      IdeInputToggle(
                        icon: Codicons.caseSensitive,
                        tooltip: _withKeys(
                          context.l10n.searchMatchCase,
                          'toggleSearchCaseSensitive',
                        ),
                        checked: session.matchCase,
                        onChanged: (value) =>
                            _toggle(() => session.matchCase = value),
                      ),
                      IdeInputToggle(
                        icon: Codicons.wholeWord,
                        tooltip: _withKeys(
                          context.l10n.searchMatchWholeWord,
                          'toggleSearchWholeWord',
                        ),
                        checked: session.wholeWord,
                        onChanged: (value) =>
                            _toggle(() => session.wholeWord = value),
                      ),
                      IdeInputToggle(
                        icon: Codicons.regex,
                        tooltip: _withKeys(
                          context.l10n.searchUseRegExp,
                          'toggleSearchRegex',
                        ),
                        checked: session.useRegExp,
                        onChanged: (value) =>
                            _toggle(() => session.useRegExp = value),
                      ),
                    ],
                  ),
                  if (_replacing) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: IdeInputBox(
                            controller: session.replace,
                            focusNode: _replaceFocus,
                            placeholder: context.l10n.searchReplace,
                            semanticsLabel: context.l10n.searchReplace,
                            padding: _widgetPadding,
                            onChanged: (_) => session.notify(),
                            toggles: [
                              IdeInputToggle(
                                icon: Codicons.preserveCase,
                                tooltip: _withKeys(
                                  context.l10n.searchPreserveCase,
                                  'toggleSearchPreserveCase',
                                ),
                                checked: session.preserveCase,
                                onChanged: (value) {
                                  session.preserveCase = value;
                                  session.notify();
                                },
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 2),
                        IdeActionButton(
                          icon: Codicons.replaceAll,
                          tooltip: _withKeys(
                            context.l10n.searchReplaceAllKeys,
                            'search.action.replaceAll',
                          ),
                          size: 22,
                          onPressed: session.results.isEmpty
                              ? null
                              : () => unawaited(_replaceAll()),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// How tall the search input grows, in lines.
  static const _queryMaxLines = 8;

  /// A line break where the caret is, in place of what is selected.
  void _insertNewline(TextEditingController controller) {
    final value = controller.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    controller.value = value.replaced(selection, '\n');
    _session.searchSoon(_root);
  }

  /// `.query-details`: Toggle Search Details, and the files to include and
  /// exclude.
  Widget _details() {
    final session = _session;
    // `.query-details h4`: the side bar's text.
    final heading = TextStyle(
      fontSize: 11,
      color: themeColors['sideBar.foreground'],
    );
    return Padding(
      padding: const EdgeInsets.only(left: 19, right: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerRight,
            // `right: -2px`.
            child: Transform.translate(
              offset: const Offset(2, 0),
              child: _ToggleDetails(
                expanded: session.detailsShown,
                onPressed: () {
                  session.detailsShown = !session.detailsShown;
                  session.notify();
                },
              ),
            ),
          ),
          if (session.detailsShown) ...[
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 2),
              child: Text(context.l10n.searchFilesToInclude, style: heading),
            ),
            IdeInputBox(
              controller: session.includes,
              focusNode: _includesFocus,
              placeholder: context.l10n.searchIncludeExample,
              semanticsLabel: context.l10n.searchFilesToInclude,
              onChanged: (_) => session.searchSoon(_root),
              onSubmitted: (_) => session.search(_root),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 2),
              child: Text(context.l10n.searchFilesToExclude, style: heading),
            ),
            IdeInputBox(
              controller: session.excludes,
              focusNode: _excludesFocus,
              placeholder: context.l10n.searchExcludeExample,
              semanticsLabel: context.l10n.searchFilesToExclude,
              onChanged: (_) => session.searchSoon(_root),
              onSubmitted: (_) => session.search(_root),
              toggles: [
                IdeInputToggle(
                  icon: Codicons.exclude,
                  tooltip: context.l10n.searchUseExcludeSettings,
                  checked: session.useExcludesAndIgnoreFiles,
                  onChanged: (value) =>
                      _toggle(() => session.useExcludesAndIgnoreFiles = value),
                ),
              ],
            ),
            const SizedBox(height: 4),
          ],
        ],
      ),
    );
  }

  /// `.messages`: the counts, or why there are none.
  Widget _messages() {
    final session = _session;
    final searched = session.searched;
    final l10n = context.l10n;
    final lines = <String>[];
    if (session.replaced case final replaced?) lines.add(replaced);
    // The counts as the results come in, as upstream's; why there are
    // none once it is done.
    if (searched != null) {
      final matches = session.matchCount;
      final files = session.results.length;
      if (session.limitHit) {
        lines.add(l10n.searchLimitHit);
      }
      if (matches > 0) {
        lines.add(l10n.searchResultCount(matches, files));
      } else if (session.replaced == null && !session.searching) {
        final include = searched.includes.trim();
        final exclude = searched.excludes.trim();
        lines.add(switch ((include.isEmpty, exclude.isEmpty)) {
          (false, false) => l10n.searchNoResultsIncludeExclude(
            include,
            exclude,
          ),
          (false, true) => l10n.searchNoResultsInclude(include),
          (true, false) => l10n.searchNoResultsExclude(exclude),
          (true, true) => l10n.searchNoResults,
        });
      }
    }
    if (lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: SelectableText(
                line,
                style: TextStyle(
                  fontSize: 13,
                  color: themeColors['search.resultsInfoForeground'],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _results() {
    final session = _session;
    final rows = session.rows;
    final treeView = session.viewAsTree;
    final selectedIndex = session.selectedIndex;
    final focused = _resultsFocus.hasFocus;
    final regExp = session.regExp;
    final replaceKeys = _keybinding('search.action.replace');
    final replaceAllKeys = _keybinding('search.action.replaceAllInFile');
    final dismissKeys = _keybinding('search.action.remove');
    return Focus(
      focusNode: _resultsFocus,
      child: ListView.builder(
        controller: _scroll,
        itemExtent: IdeListColors.rowHeight,
        itemCount: rows.length,
        itemBuilder: (context, index) {
          final row = rows[index];
          final selected = index == selectedIndex;
          void select() {
            _resultsFocus.requestFocus();
            session.select(row);
          }

          return switch (row) {
            IdeSearchFolderRow(
              :final path,
              :final label,
              :final depth,
              :final expanded,
              :final isRoot,
            ) =>
              _FolderRow(
                key: ValueKey(('folder', path)),
                path: path,
                label: label,
                depth: depth,
                expanded: expanded,
                isRoot: isRoot,
                selected: selected,
                focused: focused,
                replacing: _replacing,
                replaceAllKeys: replaceAllKeys,
                dismissKeys: dismissKeys,
                onTap: () {
                  select();
                  session.toggleFolderCollapsed(path);
                },
                onReplaceAll: () => unawaited(
                  _replace({
                    for (final file in session.filesUnderFolder(path))
                      file: [...file.matches],
                  }),
                ),
                onDismiss: () => session.dismissFolder(path),
                onContextMenu: (position) {
                  select();
                  unawaited(_showFolderMenu(position, path));
                },
              ),
            IdeSearchFileRow(:final file, :final depth, :final expanded) =>
              _FileRow(
                key: ValueKey(('file', file.path)),
                file: file,
                description: treeView
                    ? null
                    : session.relativeFolderOf(file.path),
                depth: depth,
                showGuides: treeView,
                expanded: expanded,
                selected: selected,
                focused: focused,
                replacing: _replacing,
                replaceAllKeys: replaceAllKeys,
                dismissKeys: dismissKeys,
                onTap: () {
                  select();
                  session.toggleCollapsed(file.path);
                },
                onReplaceAll: () => unawaited(
                  _replace({
                    file: [...file.matches],
                  }),
                ),
                onDismiss: () => session.dismiss(file),
                onContextMenu: (position) {
                  select();
                  unawaited(_showMenu(position, file, null));
                },
              ),
            IdeSearchMatchRow(:final file, :final match, :final depth) =>
              _MatchRow(
                key: ValueKey(('match', file.path, match.line, match.start)),
                match: match,
                depth: depth,
                showGuides: treeView,
                replacement: _replacing && regExp != null
                    ? ideReplaceString(
                        match,
                        session.replace.text,
                        regExp: regExp,
                        isRegExp: session.useRegExp,
                        preserveCase: session.preserveCase,
                      )
                    : null,
                selected: selected,
                focused: focused,
                replaceKeys: replaceKeys,
                dismissKeys: dismissKeys,
                onTap: () {
                  select();
                  unawaited(_openMatch(file, match, focusEditor: false));
                },
                onDoubleTap: () =>
                    unawaited(_openMatch(file, match, focusEditor: true)),
                onReplace: () => unawaited(
                  _replace({
                    file: [match],
                  }),
                ),
                onDismiss: () => session.dismiss(file, match),
                onContextMenu: (position) {
                  select();
                  unawaited(_showMenu(position, file, match));
                },
              ),
          };
        },
      ),
    );
  }

  Future<void> _openMatch(
    IdeSearchFileResult file,
    IdeTextMatch match, {
    required bool focusEditor,
  }) => widget.onOpen(
    file.path,
    LspRange(
      LspPosition(match.line, match.start),
      LspPosition(match.endLine, match.endColumn),
    ),
    focusEditor: focusEditor,
  );

  String _copyText(IdeSearchFileResult file, [IdeTextMatch? match]) {
    String line(IdeTextMatch match) =>
        '  ${match.line + 1},${match.start + 1}: ${match.text.trim()}';
    if (match != null) return line(match);
    return [
      _session.relativeFileOf(file.path),
      for (final match in file.matches) line(match),
    ].join('\n');
  }

  String _copyFolderText(String folderPath) => [
    for (final file in _session.filesUnderFolder(folderPath)) _copyText(file),
  ].join('\n\n');

  /// A folder row's context menu: Copy, Copy Path, Copy All, Replace All,
  /// and Dismiss.
  Future<void> _showFolderMenu(Offset position, String folderPath) =>
      showIdeMenu(
        context,
        position: position,
        entries: ideMenuGroups([
          [
            IdeMenuAction(
              context.l10n.commonCopy,
              keybinding: _keybinding('search.action.copyMatch'),
              onSelected: () => unawaited(
                Clipboard.setData(
                  ClipboardData(text: _copyFolderText(folderPath)),
                ),
              ),
            ),
            IdeMenuAction(
              context.l10n.tabCopyPath,
              keybinding: _keybinding('search.action.copyPath'),
              onSelected: () =>
                  unawaited(Clipboard.setData(ClipboardData(text: folderPath))),
            ),
            IdeMenuAction(
              context.l10n.searchCopyAll,
              keybinding: _keybinding('search.action.copyAll'),
              onSelected: copyAll,
            ),
          ],
          [
            if (_replacing)
              IdeMenuAction(
                context.l10n.searchReplaceAll,
                keybinding: _keybinding('search.action.replaceAllInFile'),
                onSelected: () => unawaited(
                  _replace({
                    for (final file in _session.filesUnderFolder(folderPath))
                      file: [...file.matches],
                  }),
                ),
              ),
            IdeMenuAction(
              context.l10n.searchDismiss,
              keybinding: _keybinding('search.action.remove'),
              onSelected: () => _session.dismissFolder(folderPath),
            ),
          ],
        ]),
      );

  /// The results' context menu: Copy, Copy Path, Copy All, and Dismiss.
  Future<void> _showMenu(
    Offset position,
    IdeSearchFileResult file,
    IdeTextMatch? match,
  ) => showIdeMenu(
    context,
    position: position,
    entries: ideMenuGroups([
      [
        IdeMenuAction(
          context.l10n.commonCopy,
          keybinding: _keybinding('search.action.copyMatch'),
          onSelected: () => unawaited(
            Clipboard.setData(ClipboardData(text: _copyText(file, match))),
          ),
        ),
        IdeMenuAction(
          context.l10n.tabCopyPath,
          keybinding: _keybinding('search.action.copyPath'),
          onSelected: () =>
              unawaited(Clipboard.setData(ClipboardData(text: file.path))),
        ),
        IdeMenuAction(
          context.l10n.searchCopyAll,
          keybinding: _keybinding('search.action.copyAll'),
          onSelected: copyAll,
        ),
      ],
      [
        if (_replacing)
          IdeMenuAction(
            match == null
                ? context.l10n.searchReplaceAll
                : context.l10n.searchReplace,
            keybinding: _keybinding(
              match == null
                  ? 'search.action.replaceAllInFile'
                  : 'search.action.replace',
            ),
            onSelected: () => unawaited(
              _replace({
                file: match == null ? [...file.matches] : [match],
              }),
            ),
          ),
        IdeMenuAction(
          context.l10n.searchDismiss,
          keybinding: _keybinding('search.action.remove'),
          onSelected: () => _session.dismiss(file, match),
        ),
      ],
    ]),
  );
}

/// `.toggle-replace-button`: a 16px column with the chevron.
class _ToggleReplace extends StatefulWidget {
  const _ToggleReplace({required this.expanded, required this.onPressed});

  static const width = 16.0;

  final bool expanded;
  final VoidCallback onPressed;

  @override
  State<_ToggleReplace> createState() => _ToggleReplaceState();
}

class _ToggleReplaceState extends State<_ToggleReplace> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: context.l10n.searchToggleReplace,
    child: Semantics(
      button: true,
      expanded: widget.expanded,
      label: context.l10n.searchToggleReplace,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: switch (ThemeSurfaceStyle.current) {
            _? => OpticalControlSurface(
              tier: OpticalControlTier.ghost,
              scale: SpecularScale.micro,
              hovered: _hover,
              width: _ToggleReplace.width,
              alignment: Alignment.center,
              borderRadius: BorderRadius.circular(4),
              child: Icon(
                widget.expanded ? Codicons.chevronDown : Codicons.chevronRight,
                size: 16,
                color: themeColors['sideBar.foreground'],
              ),
            ),
            null => Container(
              width: _ToggleReplace.width,
              decoration: BoxDecoration(
                color: _hover ? themeColors['toolbar.hoverBackground'] : null,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Icon(
                widget.expanded ? Codicons.chevronDown : Codicons.chevronRight,
                size: 16,
                color: themeColors['sideBar.foreground'],
              ),
            ),
          },
        ),
      ),
    ),
  );
}

/// `.query-details .more`: a bare 16px codicon in a 25 by 16 box.
class _ToggleDetails extends StatelessWidget {
  const _ToggleDetails({required this.expanded, required this.onPressed});

  final bool expanded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IdeHover(
    // `appendKeybinding` (searchView.ts `renderQueryDetails`).
    message: KeybindingService.instance.titleWithKeybinding(
      context.l10n.searchToggleDetails,
      'workbench.action.search.toggleQueryDetails',
    ),
    child: Semantics(
      button: true,
      expanded: expanded,
      label: context.l10n.searchToggleDetails,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final style = ThemeSurfaceStyle.current;
          final glyph = Icon(
            Codicons.ellipsis,
            size: 16,
            color: themeColors['sideBar.foreground'],
          );
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onPressed,
            child: style != null
                ? OpticalControlSurface(
                    tier: OpticalControlTier.ghost,
                    scale: SpecularScale.micro,
                    hovered: hovered,
                    selected: expanded,
                    width: 25,
                    height: 16,
                    alignment: Alignment.center,
                    borderRadius: BorderRadius.circular(4),
                    child: glyph,
                  )
                : SizedBox(width: 25, height: 16, child: glyph),
          );
        },
      ),
    ),
  );
}

/// Indentation step per tree level, matching [IdeExplorer.indent].
const _searchTreeIndent = 12.0;

class _FolderRow extends StatelessWidget {
  const _FolderRow({
    super.key,
    required this.path,
    required this.label,
    required this.depth,
    required this.expanded,
    required this.isRoot,
    required this.selected,
    required this.focused,
    required this.replacing,
    required this.replaceAllKeys,
    required this.dismissKeys,
    required this.onTap,
    required this.onReplaceAll,
    required this.onDismiss,
    required this.onContextMenu,
  });

  final String path;
  final String label;
  final int depth;
  final bool expanded;
  final bool isRoot;
  final bool selected;
  final bool focused;
  final bool replacing;
  final String? replaceAllKeys;
  final String? dismissKeys;
  final VoidCallback onTap;
  final VoidCallback onReplaceAll;
  final VoidCallback onDismiss;
  final ValueChanged<Offset> onContextMenu;

  @override
  Widget build(BuildContext context) {
    final left = 4.0 + depth * _searchTreeIndent;
    return IdeListRow(
      selected: selected,
      focused: focused,
      onTap: onTap,
      onContextMenu: onContextMenu,
      tooltip: path,
      builder: (context, hovered) {
        final content = Padding(
          padding: EdgeInsets.only(left: left),
          child: Row(
            children: [
              Icon(
                expanded ? Codicons.chevronDown : Codicons.chevronRight,
                size: 16,
                color: themeColors['sideBar.foreground'],
              ),
              const SizedBox(width: 2),
              FolderIcon(path, size: 16, expanded: expanded),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: isRoot ? FontWeight.w600 : null,
                    color: selected
                        ? _selectedForeground(focused: focused)
                        : IdeListColors.foreground,
                  ),
                ),
              ),
              if (hovered || (selected && focused)) ...[
                if (replacing)
                  IdeActionButton(
                    icon: Codicons.replaceAll,
                    tooltip: ideWithKeybinding(
                      context.l10n.searchReplaceAllKeys,
                      replaceAllKeys,
                    ),
                    size: 20,
                    onPressed: onReplaceAll,
                  ),
                IdeActionButton(
                  icon: Codicons.close,
                  tooltip: ideWithKeybinding(
                    context.l10n.searchDismissKeys,
                    dismissKeys,
                  ),
                  size: 20,
                  onPressed: onDismiss,
                ),
                const SizedBox(width: 8),
              ] else
                const SizedBox(width: 12),
            ],
          ),
        );
        if (depth == 0) return content;
        return Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _SearchIndentGuidesPainter(
                  depth,
                  themeColors['tree.inactiveIndentGuidesStroke'],
                ),
              ),
            ),
            content,
          ],
        );
      },
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    super.key,
    required this.file,
    required this.description,
    required this.depth,
    required this.showGuides,
    required this.expanded,
    required this.selected,
    required this.focused,
    required this.replacing,
    required this.replaceAllKeys,
    required this.dismissKeys,
    required this.onTap,
    required this.onReplaceAll,
    required this.onDismiss,
    required this.onContextMenu,
  });

  final IdeSearchFileResult file;
  final String? description;
  final int depth;
  final bool showGuides;
  final bool expanded;
  final bool selected;
  final bool focused;
  final bool replacing;

  /// Replace All's and Dismiss's keybindings, for their tooltips.
  final String? replaceAllKeys;
  final String? dismissKeys;
  final VoidCallback onTap;
  final VoidCallback onReplaceAll;
  final VoidCallback onDismiss;
  final ValueChanged<Offset> onContextMenu;

  @override
  Widget build(BuildContext context) {
    final left = 4.0 + depth * _searchTreeIndent;
    return IdeListRow(
      selected: selected,
      focused: focused,
      onTap: onTap,
      onContextMenu: onContextMenu,
      tooltip: file.path,
      builder: (context, hovered) {
        final content = Padding(
          padding: EdgeInsets.only(left: left),
          child: Row(
            children: [
              Icon(
                expanded ? Codicons.chevronDown : Codicons.chevronRight,
                size: 16,
                color: themeColors['sideBar.foreground'],
              ),
              const SizedBox(width: 2),
              FileIcon(file.path, size: 16),
              const SizedBox(width: 5),
              Expanded(
                child: IdeResourceLabel(
                  name: file.basename,
                  description: description,
                  nameColor: selected
                      ? _selectedForeground(focused: focused)
                      : null,
                ),
              ),
              if (hovered || (selected && focused)) ...[
                if (replacing)
                  IdeActionButton(
                    icon: Codicons.replaceAll,
                    tooltip: ideWithKeybinding(
                      context.l10n.searchReplaceAllKeys,
                      replaceAllKeys,
                    ),
                    size: 20,
                    onPressed: onReplaceAll,
                  ),
                IdeActionButton(
                  icon: Codicons.close,
                  tooltip: ideWithKeybinding(
                    context.l10n.searchDismissKeys,
                    dismissKeys,
                  ),
                  size: 20,
                  onPressed: onDismiss,
                ),
                const SizedBox(width: 8),
              ] else
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: IdeCountBadge(file.matches.length),
                ),
            ],
          ),
        );
        if (!showGuides || depth == 0) return content;
        return Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _SearchIndentGuidesPainter(
                  depth,
                  themeColors['tree.inactiveIndentGuidesStroke'],
                ),
              ),
            ),
            content,
          ],
        );
      },
    );
  }
}

class _MatchRow extends StatelessWidget {
  const _MatchRow({
    super.key,
    required this.match,
    required this.depth,
    required this.showGuides,
    required this.replacement,
    required this.selected,
    required this.focused,
    required this.replaceKeys,
    required this.dismissKeys,
    required this.onTap,
    required this.onDoubleTap,
    required this.onReplace,
    required this.onDismiss,
    required this.onContextMenu,
  });

  final IdeTextMatch match;
  final int depth;
  final bool showGuides;

  /// The replace string, while replacing.
  final String? replacement;
  final bool selected;
  final bool focused;

  /// Replace's and Dismiss's keybindings, for their tooltips.
  final String? replaceKeys;
  final String? dismissKeys;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onReplace;
  final VoidCallback onDismiss;
  final ValueChanged<Offset> onContextMenu;

  @override
  Widget build(BuildContext context) {
    final preview = ideMatchPreview(match);
    final replacement = this.replacement;
    // searchview.css: high contrast themes outline matches instead of
    // filling them (not drawn here).
    final colors = themeColors;
    Color? fill(String id) => colors.highContrast ? null : colors[id];
    final left = 4.0 + depth * _searchTreeIndent + 18.0;
    return IdeListRow(
      selected: selected,
      focused: focused,
      onTap: onTap,
      onDoubleTap: onDoubleTap,
      onContextMenu: onContextMenu,
      tooltip: replacement == null ? null : '${match.matched} → $replacement',
      builder: (context, hovered) {
        final content = Padding(
          padding: EdgeInsets.only(left: left),
          child: Row(
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: preview.before),
                      TextSpan(
                        text: preview.inside,
                        style: TextStyle(
                          backgroundColor: fill(
                            replacement == null
                                ? 'editor.findMatchHighlightBackground'
                                : 'diffEditor.removedTextBackground',
                          ),
                          decoration: replacement == null
                              ? null
                              : TextDecoration.lineThrough,
                        ),
                      ),
                      if (replacement != null && replacement.isNotEmpty)
                        TextSpan(
                          text: replacement,
                          style: TextStyle(
                            backgroundColor: fill(
                              'diffEditor.insertedTextBackground',
                            ),
                          ),
                        ),
                      TextSpan(text: preview.after),
                    ],
                  ),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    color: selected
                        ? _selectedForeground(focused: focused)
                        : colors['sideBar.foreground'],
                  ),
                ),
              ),
              if (hovered || (selected && focused)) ...[
                if (replacement != null)
                  IdeActionButton(
                    icon: Codicons.replace,
                    tooltip: ideWithKeybinding(
                      context.l10n.searchReplaceKeys,
                      replaceKeys,
                    ),
                    size: 20,
                    onPressed: onReplace,
                  ),
                IdeActionButton(
                  icon: Codicons.close,
                  tooltip: ideWithKeybinding(
                    context.l10n.searchDismissKeys,
                    dismissKeys,
                  ),
                  size: 20,
                  onPressed: onDismiss,
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        );
        if (!showGuides || depth == 0) return content;
        return Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _SearchIndentGuidesPainter(
                  depth,
                  colors['tree.inactiveIndentGuidesStroke'],
                ),
              ),
            ),
            content,
          ],
        );
      },
    );
  }
}

class _SearchIndentGuidesPainter extends CustomPainter {
  const _SearchIndentGuidesPainter(this.depth, this.color);

  final int depth;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (depth == 0) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (var level = 0; level < depth; level++) {
      final x = 4.0 + level * _searchTreeIndent + 8.5;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_SearchIndentGuidesPainter oldDelegate) =>
      oldDelegate.depth != depth || oldDelegate.color != color;
}
