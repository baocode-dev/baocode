import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'package:bao_editor/monaco/flutter/editor_document_model.dart';

import 'file_encoding.dart';
import 'file_service.dart';
import 'file_views.dart';
import 'git/git_repository.dart';
import 'git/scm_host.dart';
import 'git/repository_scan.dart';
import 'host_paths.dart';
import 'ide_layout.dart';
import 'ide_local_history.dart';
import 'ide_notifications.dart';
import 'ide_view_state.dart';
import 'lsp/language_features.dart';
import 'lsp/lsp_protocol.dart';
import 'search/ide_search_view.dart' show IdeSearchReplaceBackend;

/// The original side of a diff tab: text at a revision, read again when
/// the repository changes (VS Code's `git:` documents).
class IdeDiffOriginal {
  IdeDiffOriginal(this.read);

  /// Reads the text.
  final Future<String> Function() read;

  /// The text; null while first read.
  final ValueNotifier<String?> text = ValueNotifier(null);

  /// Reads the text again; false when it failed.
  Future<bool> reload() async {
    try {
      text.value = await read();
      return true;
    } catch (_) {
      text.value ??= '';
      return false;
    }
  }

  void dispose() => text.dispose();
}

class IdeDocument {
  /// Prefix added to [key] when a local-machine file is opened in a remote
  /// workspace, so it never collides with a remote file at the same path.
  static const localPrefix = 'local:\u0000';

  IdeDocument(
    this.path,
    String text, {
    this.forced = false,
    this.isLocal = false,
    String encoding = TextEncodings.utf8Id,
    this.encodingGuessed = false,
  }) : model = EditorDocumentModel(text),
       encoding = TextEncodings.normalizeId(encoding),
       openError = null,
       label = null,
       readRevision = null,
       virtualDocument = null,
       _canTailRevision = false,
       diff = null,
       isMedia = false,
       view = null,
       isUntitled = false;

  /// A new file, not saved anywhere yet: [path] is its name alone
  /// (`Untitled-1`), and saving it asks where to (Save As).
  IdeDocument.untitled(this.path, {String? encoding})
    : model = EditorDocumentModel(''),
      encoding = TextEncodings.normalizeId(
        encoding ?? FileEncodingSettings.defaultEncoding.value,
      ),
      encodingGuessed = false,
      openError = null,
      label = null,
      readRevision = null,
      virtualDocument = null,
      _canTailRevision = false,
      diff = null,
      isMedia = false,
      view = null,
      isUntitled = true,
      forced = false,
      isLocal = false;

  /// An image, shown in VS Code's image preview rather than the text
  /// editor, or a file of a [FileView] ([view], its id), shown as that:
  /// it has no text.
  IdeDocument.media(this.path, {this.view, this.isLocal = false})
    : model = EditorDocumentModel(''),
      encoding = TextEncodings.utf8Id,
      encodingGuessed = false,
      openError = null,
      label = null,
      readRevision = null,
      virtualDocument = null,
      _canTailRevision = false,
      diff = null,
      isMedia = true,
      isUntitled = false,
      forced = false;

  /// A file the editor could not open: its tab shows [openError] in VS
  /// Code's placeholder editor, and it has no text.
  IdeDocument.unopenable(
    this.path,
    Object this.openError, {
    this.isLocal = false,
  }) : model = EditorDocumentModel(''),
       encoding = TextEncodings.utf8Id,
       encodingGuessed = false,
       label = null,
       readRevision = null,
       virtualDocument = null,
       _canTailRevision = false,
       diff = null,
       isMedia = false,
       view = null,
       isUntitled = false,
       forced = false;

  /// [path]'s text at a revision (Git's), read-only, titled with [label]
  /// (`Deleted`, `Index`): VS Code's editor of a `git:` document.
  /// Set [canTail] for live read-only sources (such as LSP logs or read-only
  /// local files) that can be monitored with `tail -f`.
  IdeDocument.revision(
    this.path,
    String text, {
    required String this.label,
    required Future<String> Function() this.readRevision,
    this.encoding = TextEncodings.utf8Id,
    bool canTail = false,
    this.isLocal = false,
  }) : model = EditorDocumentModel(text),
       encodingGuessed = false,
       openError = null,
       virtualDocument = null,
       _canTailRevision = canTail,
       diff = null,
       isMedia = false,
       view = null,
       isUntitled = false,
       forced = false;

  /// Library source read from its language server, not from the file service.
  IdeDocument.virtual(
    LspVirtualDocument source,
    LspVirtualDocumentContent content,
  ) : path = source.path,
      model = EditorDocumentModel(content.text),
      virtualDocument = source,
      virtualVersion = content.version,
      encoding = TextEncodings.utf8Id,
      encodingGuessed = false,
      openError = null,
      label = null,
      readRevision = null,
      _canTailRevision = false,
      diff = null,
      isMedia = false,
      view = null,
      isUntitled = false,
      forced = false,
      isLocal = false;

  /// A diff tab: [diff]'s original against [model], [path]'s file (then
  /// shared with its other tabs) or, with [readRevision], its text at a
  /// revision; titled with [label] (`Working Tree`, `Index`).
  IdeDocument.diff(
    this.path,
    this.model, {
    required String this.label,
    required IdeDiffOriginal this.diff,
    this.readRevision,
    String encoding = TextEncodings.utf8Id,
    this.encodingGuessed = false,
    this.isLocal = false,
  }) : encoding = TextEncodings.normalizeId(encoding),
       openError = null,
       virtualDocument = null,
       _canTailRevision = false,
       isMedia = false,
       view = null,
       isUntitled = false,
       forced = false;

  /// [path]'s own tab of the [model] its diff tab has.
  IdeDocument._shared(this.path, IdeDocument existing)
    : model = existing.model,
      encoding = existing.encoding,
      encodingGuessed = existing.encodingGuessed,
      openError = null,
      label = null,
      readRevision = null,
      virtualDocument = null,
      _canTailRevision = false,
      diff = null,
      isMedia = false,
      view = null,
      isUntitled = false,
      forced = existing.forced,
      isLocal = existing.isLocal;

  /// [document], new, saved to [path]: the same text and history.
  IdeDocument._saved(this.path, IdeDocument document)
    : model = document.model,
      encoding = document.encoding,
      encodingGuessed = false,
      openError = null,
      label = null,
      readRevision = null,
      virtualDocument = null,
      _canTailRevision = false,
      diff = null,
      isMedia = false,
      view = null,
      isUntitled = false,
      forced = false,
      isLocal = document.isLocal,
      preview = document.preview;

  /// [document] at [path], after its file moved: the same text, history
  /// and unsaved changes.
  IdeDocument._moved(this.path, IdeDocument document)
    : model = document.model,
      encoding = document.encoding,
      encodingGuessed = document.encodingGuessed,
      openError = document.openError,
      label = document.label,
      readRevision = document.readRevision,
      virtualDocument = document.virtualDocument,
      _canTailRevision = document._canTailRevision,
      diff = document.diff,
      isMedia = document.isMedia,
      view = document.view,
      isUntitled = document.isUntitled,
      forced = document.forced,
      isLocal = document.isLocal,
      tailing = document.tailing,
      preview = document.preview;

  final String path;
  final EditorDocumentModel model;
  final LspVirtualDocument? virtualDocument;
  int virtualVersion = -1;

  /// Canonical character encoding id for this document (e.g. `utf8`, `utf8bom`,
  /// `utf16le`, `gbk`, `shiftjis`, `windows1252`).
  String encoding;

  /// Whether [encoding] was auto-guessed from the file's raw bytes.
  bool encodingGuessed;

  /// Why the file is not shown ([IdeBinaryFileException],
  /// [IdeFileTooLargeException], or the read's error); null when it is.
  final Object? openError;

  /// What the tab's title says after the name, in parentheses (nothing,
  /// empty); null for a file's own tab.
  final String? label;

  /// Reads the text again, where it is at a revision, not the file's: the
  /// document is then read-only.
  final Future<String> Function()? readRevision;

  /// Whether a [readRevision] tab supports live tail (`tail -f`) polling.
  final bool _canTailRevision;

  /// The original side, for a diff tab.
  final IdeDiffOriginal? diff;

  /// Whether the tab is the image preview's, or a [FileView]'s
  /// ([IdeDocument.media]).
  final bool isMedia;

  /// The [FileView] the tab shows its file in (its id), if any.
  final String? view;

  /// Whether it is a new file not saved yet ([IdeDocument.untitled]).
  final bool isUntitled;

  /// Whether the file was opened past the binary / size checks (Open Anyway).
  final bool forced;

  /// Whether this tab holds a local-machine file inside a remote workspace.
  final bool isLocal;

  /// Whether its file was deleted while open: the tab says so, and saving
  /// makes the file again (VS Code's orphaned editors).
  bool deleted = false;

  /// Whether Notepad++-style tail (`tail -f`) monitoring is active on this
  /// tab: read-only, periodically polled, and auto-scrolled to the bottom.
  bool tailing = false;

  /// Whether the tab is a preview (VS Code's): italic, and replaced by the
  /// next file opened as one, unless it is dirty or pinned.
  bool preview = false;

  /// Tells the tab apart from [path]'s others.
  String get key {
    final base = label == null ? path : '$path\u0000$label';
    return isLocal ? '$localPrefix$base' : base;
  }

  /// Whether the text is the file's: saved to it, and given to language
  /// servers.
  bool get isFile =>
      readRevision == null &&
      virtualDocument == null &&
      openError == null &&
      !isMedia &&
      !isUntitled;

  /// Whether this document can be tailed (a real text file tab, or a
  /// read-only revision backed by a live source such as a log).
  bool get canTail =>
      diff == null && (isFile || (readRevision != null && _canTailRevision));
  bool get readOnly =>
      readRevision != null || virtualDocument != null || tailing;

  String get text => model.text;
  set text(String value) => model.replaceText(value);
  String get savedText => model.savedText;
  set savedText(String value) => model.markSaved(value);

  String get name => virtualDocument?.name ?? hostBasename(path);

  /// The tab's title: the name, and the [label].
  String get title => label?.isNotEmpty ?? false ? '$name ($label)' : name;
  bool get dirty => !readOnly && model.isDirty;

  void dispose() {
    model.dispose();
    diff?.dispose();
  }
}

/// Open files belong to the IDE pane, not to any one agent conversation.
class IdeWorkspace extends ChangeNotifier
    implements IdeSearchReplaceBackend, IdeScmHost {
  IdeWorkspace(
    this.root, {
    IdeFileService? files,
    IdeFileService? localFiles,
    this.languages,
    this._git,
    this.hasFolder = true,
    Stream<void> Function(String directory)? watch,
    Stream<void> Function(String directory)? watchLocal,
    List<String> roots = const [],
    this._gitOf,
    this.projectFolder = false,
    IdeRepositoryDetection? repositoryDetection,
    this.openWorktree,
    p.Context? paths,
    Duration? tailPollInterval,
  }) : _detection = repositoryDetection,
       paths = paths == null
           ? p.context
           : p.Context(style: paths.style, current: root),
       files = files ?? IdeFileService(root),
       _localOverride = localFiles,
       _tailPollInterval =
           tailPollInterval ??
           (files is IdeHostFiles
               ? const Duration(milliseconds: 1500)
               : const Duration(milliseconds: 600)),
       _watchDirectory =
           watch ??
           switch (files) {
             final IdeHostFiles files => files.watchDirectory,
             _ => watchDirectory,
           },
       _watchLocalDirectory = watchLocal ?? watchDirectory {
    addListener(_watchOpenFiles);
    _virtualChanges = _virtuals?.virtualDocumentChanges.listen(_sourceChanged);
    _setRoots(roots);
  }

  /// The project's folder; a multi-folder workspace's own (empty) folder
  /// when it has [roots].
  @override
  final String root;

  /// Path syntax of the project's host, with relative paths based at [root]
  /// when supplied; this machine's context otherwise.
  final p.Context paths;

  /// The folders of a multi-folder workspace, each a root of the explorer
  /// and a repository of Source Control, as VS Code's workspace folders;
  /// empty for a folder's project.
  List<String> get roots => List.unmodifiable(_roots);
  final List<String> _roots = [];

  /// Whether it shows a multi-folder workspace (even one with no folders
  /// yet); a [projectFolder] only while folders are added to it.
  bool get isMultiRoot =>
      _gitOf != null && (!projectFolder || _roots.isNotEmpty);

  /// Whether [root] is a project's folder that folders may be added to:
  /// then [roots], it the first of them, and a multi-folder workspace
  /// while there are any; a folder's project again without.
  final bool projectFolder;

  /// Makes the repository of a workspace folder.
  final IdeGitRepository? Function(String root)? _gitOf;

  /// Has the workspace hold [roots] from now on: the repositories of those
  /// gone are let go, those added made.
  set roots(List<String> roots) {
    if (listEquals(roots, _roots)) return;
    _setRoots(roots);
    notifyListeners();
  }

  void _setRoots(List<String> roots) {
    final gitOf = _gitOf;
    for (final root in _roots) {
      if (roots.contains(root)) continue;
      // The project's own repository stays its own.
      final gone = _repositories.remove(root);
      final found = _found.remove(root) ?? const <(String, IdeGitRepository)>[];
      _repositoryScans.remove(root);
      _releaseRepository(gone);
      for (final (_, git) in found) {
        _releaseRepository(git);
      }
    }
    _roots
      ..clear()
      ..addAll(roots);
    if (!isMultiRoot) {
      // A folder's project: its repository, and those in its subfolders.
      if (_git != null && hasFolder) {
        _watchRepository(_git);
        _detectIn(root);
      }
    } else if (gitOf != null) {
      for (final root in roots) {
        if (!_repositories.containsKey(root)) {
          _repositories[root] = projectFolder && paths.equals(root, this.root)
              ? _git
              : gitOf(root);
        }
        _watchRepository(_repositories[root]);
        _detectIn(root);
      }
    }
    for (final own in [..._worktrees.keys]) {
      if (!_ownRepositories.any((r) => identical(r.$2, own))) {
        _worktrees.remove(own)?.dispose();
      }
    }
    if (!_ownRepositories.any((r) => identical(r.$2, _activeRepository))) {
      _activeRepository = null;
    }
  }

  /// Watches each folder's repository for changes in whether it is a Git
  /// repository (its first load, `git init`, `.git` removed): when active
  /// repositories change, listeners (Source Control, Explorer, status bar)
  /// follow.
  final Map<IdeGitRepository, VoidCallback> _repositoryWatches = Map.identity();

  void _watchRepository(IdeGitRepository? git) {
    if (git == null || _repositoryWatches.containsKey(git)) return;
    var loaded = git.loaded;
    var isRepository = git.isRepository;
    void onChanged() {
      if (_disposed) return;
      if (git.loaded == loaded && git.isRepository == isRepository) return;
      loaded = git.loaded;
      isRepository = git.isRepository;
      if (!_ownRepositories.any((r) => identical(r.$2, _activeRepository))) {
        _activeRepository = null;
      }
      notifyListeners();
    }

    _repositoryWatches[git] = onChanged;
    git.addListener(onChanged);
  }

  void _unwatchRepository(IdeGitRepository? git) {
    if (git == null) return;
    final listener = _repositoryWatches.remove(git);
    if (listener != null) git.removeListener(listener);
  }

  /// The workspace folders' repositories, by folder: null for one that is
  /// none (or not yet known to be one).
  final Map<String, IdeGitRepository?> _repositories = {};

  /// Finds the repositories in the folders' subfolders; null for none.
  final IdeRepositoryDetection? _detection;

  /// The repositories found in each folder's subfolders (the project's
  /// own folder's, for one folder), by path; empty while being looked for.
  final Map<String, List<(String path, IdeGitRepository git)>> _found = {};

  final Map<String, Object> _repositoryScans = {};
  Future<void>? _repositoryRescan;

  List<String> get _repositoryFolders => isMultiRoot ? _roots : [root];

  /// Rechecks the open folders, retaining existing repository objects and
  /// selection. A failed folder keeps its last result; callers hear its error.
  /// Repeated requests share the scan already in progress.
  Future<void> rescanRepositories() {
    if (_disposed || !hasFolder) return Future.value();
    return _repositoryRescan ??= Future.wait([
      for (final folder in _repositoryFolders.toSet())
        _scanRepositoriesIn(folder, refreshFolder: true),
    ]).then<void>((_) {}).whenComplete(() => _repositoryRescan = null);
  }

  /// Looks for the repositories in [folder]'s subfolders, once.
  void _detectIn(String folder) {
    if (_detection == null || _found.containsKey(folder)) return;
    _found[folder] = const [];
    unawaited(_scanRepositoriesIn(folder).catchError((Object _) {}));
  }

  Future<void> _scanRepositoriesIn(
    String folder, {
    bool refreshFolder = false,
  }) async {
    final scan = Object();
    _repositoryScans[folder] = scan;
    bool current() =>
        !_disposed &&
        identical(_repositoryScans[folder], scan) &&
        _repositoryFolders.any((root) => paths.equals(root, folder));
    if (refreshFolder) {
      final own = _folderGit(folder);
      await own?.refresh(force: true);
      if (own?.error case final error?) throw error;
    }
    if (!current()) return;
    final detection = _detection;
    if (detection == null) return;
    final foundPaths = await detection.find(folder);
    if (!current()) return;
    final found = <(String, IdeGitRepository)>[];
    final opened = <IdeGitRepository>[];
    try {
      for (final path in foundPaths) {
        if (_repositoryFolders.any((root) => paths.equals(root, path)) ||
            found.any((entry) => paths.equals(entry.$1, path))) {
          continue;
        }
        final existing = _foundRepository(path);
        final git = existing ?? detection.open(path);
        if (existing == null) opened.add(git);
        found.add((path, git));
      }
      await Future.wait([for (final (_, git) in found) git.refresh()]);
      if (!current()) {
        for (final git in opened) {
          _releaseRepository(git);
        }
        return;
      }
      for (final git in opened) {
        if (git.error case final error?) throw error;
      }
      found.removeWhere((entry) => entry.$2.loaded && !entry.$2.isRepository);
      // Another overlapping folder may have published this path while its
      // first status loaded. Keep that object rather than two copies.
      for (var index = 0; index < found.length; index++) {
        final (path, git) = found[index];
        found[index] = (path, _foundRepository(path) ?? git);
      }
    } catch (_) {
      for (final git in opened) {
        _releaseRepository(git);
      }
      rethrow;
    }
    final previous = _found[folder] ?? const <(String, IdeGitRepository)>[];
    _found[folder] = found;
    for (final (_, git) in found) {
      _watchRepository(git);
    }
    for (final git in [...opened, for (final (_, git) in previous) git]) {
      _releaseRepository(git);
    }
    for (final own in [..._worktrees.keys]) {
      if (!_ownRepositories.any((entry) => identical(entry.$2, own))) {
        _worktrees.remove(own)?.dispose();
      }
    }
    if (!_ownRepositories.any(
      (entry) => identical(entry.$2, _activeRepository),
    )) {
      _activeRepository = null;
    }
    _watchRepository(_folderGit(folder));
    notifyListeners();
  }

  IdeGitRepository? _foundRepository(String path) {
    for (final entries in _found.values) {
      for (final entry in entries) {
        if (paths.equals(entry.$1, path)) return entry.$2;
      }
    }
    return null;
  }

  /// Repositories found through overlapping folders may be shared.
  void _releaseRepository(IdeGitRepository? git) {
    if (git == null ||
        identical(git, _git) ||
        _repositories.values.any((value) => identical(value, git)) ||
        _found.values.any(
          (entries) => entries.any((entry) => identical(entry.$2, git)),
        )) {
      return;
    }
    _unwatchRepository(git);
    _worktrees.remove(git)?.dispose();
    git.dispose();
  }

  /// The repository of a workspace folder (the project's folder, for
  /// one).
  IdeGitRepository? _folderGit(String folder) =>
      isMultiRoot ? _repositories[folder] : _git;

  /// The repositories of [roots], in their order, each followed by those
  /// found in its subfolders (`git.autoRepositoryDetection`); a project of
  /// one folder's, its own and those found in its subfolders, when there
  /// are any (none otherwise: [git] is its one). Folders known not to be
  /// repositories are left out when any other is. Each the worktree
  /// picked in its place, where one is ([showWorktree]).
  @override
  List<(String root, IdeGitRepository git)> get repositories => [
    for (final (folder, git) in _ownRepositories)
      (folder, _worktrees[git] ?? git),
  ];

  List<(String root, IdeGitRepository git)> get _ownRepositories {
    final unique = <(String, IdeGitRepository)>[];
    for (final folder in _repositoryFolders) {
      if (!isMultiRoot && (_found[folder]?.isEmpty ?? true)) continue;
      for (final entry in ideFolderRepositories(
        folder,
        _folderGit(folder),
        _found[folder] ?? const [],
      )) {
        if (!unique.any((other) => paths.equals(other.$1, entry.$1))) {
          unique.add(entry);
        }
      }
    }
    return ideActiveRepositories(unique);
  }

  IdeGitRepository? _activeRepository;

  /// Where each tab's editor was left, by its key: given back when it
  /// shows again (VS Code's editors' view state).
  final IdeViewStates viewStates = IdeViewStates();

  /// The document each moved or saved elsewhere became.
  final Expando<IdeDocument> _successors = Expando();

  IdeDocument _latest(IdeDocument doc) {
    for (var next = _successors[doc]; next != null; next = _successors[doc]) {
      doc = next;
    }
    return doc;
  }

  /// [doc]'s view state, where it was left.
  IdeViewState viewStateOf(IdeDocument doc) => viewStates[_latest(doc).key];

  /// [doc]'s view state, [update]d: the document it became's, after it
  /// moved.
  void keepViewState(
    IdeDocument doc,
    IdeViewState Function(IdeViewState kept) update,
  ) {
    final latest = _latest(doc);
    // A new file closed is gone; another of its name is another.
    if (latest.isUntitled && !_documents.contains(latest)) return;
    viewStates.keep(latest.key, update(viewStates[latest.key]));
  }

  /// [from] is [to] from now on: its view state too.
  void _succeeded(IdeDocument from, IdeDocument to) {
    _successors[from] = to;
    viewStates.move(from.key, to.key);
  }

  /// Repositories whose groups are folded in CHANGES, by root (#76).
  @override
  final Set<String> scmCollapsedRepositories = {};

  /// Appends [lines] to the file at [path]: in its editor, saved, when it
  /// is open; else on disk.
  @override
  Future<void> appendLines(String path, String lines) async {
    final normalized = paths.normalize(path);
    final doc = _documents.where((d) => d.path == normalized).firstOrNull;
    if (doc == null || doc.openError != null) {
      await ideAppendLinesToFile(files, path, lines);
      return;
    }
    edit(doc.path, ideAppendLines(doc.text, lines));
    await save(doc);
  }

  /// The repository SCm, the status bar and the timeline show:
  /// the one picked of a workspace's (its first until one is).
  @override
  void selectRepository(IdeGitRepository repository) {
    // A worktree picked in a repository's place: that repository.
    for (final MapEntry(key: own, value: worktree) in _worktrees.entries) {
      if (identical(worktree, repository)) repository = own;
    }
    if (identical(repository, _activeRepository)) return;
    _activeRepository = repository;
    notifyListeners();
  }

  /// The workspace folder [path] is in; null for none of them.
  String? rootOf(String path) {
    for (final root in _roots) {
      if (paths.equals(root, path) || paths.isWithin(root, path)) return root;
    }
    return null;
  }

  /// [path] relative to its root, with `/` separators: in a multi-folder
  /// workspace after the name of its folder (as VS Code labels them),
  /// itself when in none.
  String relativePath(String path) {
    if (!isMultiRoot) {
      return paths.relative(path, from: root).replaceAll(r'\', '/');
    }
    final folder = rootOf(path);
    if (folder == null) return path;
    final relative = paths.relative(path, from: folder).replaceAll(r'\', '/');
    final name = paths.basename(folder);
    return relative == '.' ? name : '$name/$relative';
  }

  /// The repository [path] is in: the deepest of those found in its
  /// workspace folder's subfolders, else the folder's own.
  IdeGitRepository? gitAt(String path) {
    final folder = isMultiRoot ? rootOf(path) : root;
    (String, IdeGitRepository)? deepest;
    for (final found
        in _found[folder] ?? const <(String, IdeGitRepository)>[]) {
      if (!paths.equals(found.$1, path) && !paths.isWithin(found.$1, path)) {
        continue;
      }
      if (deepest == null || found.$1.length > deepest.$1.length) {
        deepest = found;
      }
    }
    if (deepest != null) return deepest.$2;
    return switch (rootOf(path)) {
      final root? => _repositories[root],
      null => isMultiRoot ? null : _git,
    };
  }

  /// Whether [root] is a folder the user opened; without one (the IDE's
  /// empty window, [root] then the home folder), there is no explorer
  /// tree, and Search and Quick Open cover the open files alone.
  final bool hasFolder;

  @override
  final IdeFileService files;

  /// Language servers for this workspace's documents; null for none.
  ///
  /// When it is also a [LanguageDocumentSync] (the LSP manager), the
  /// workspace keeps it in sync: open, every change (incrementally), save
  /// and close; disposing the workspace shuts it down.
  final LanguageFeatures? languages;

  /// The project's Git repository, for the explorer's decorations, Source
  /// Control and the timeline; null for none. Disposed with the workspace.
  /// A multi-folder workspace's is the one picked of its [repositories], as
  /// is a folder's with repositories in its subfolders.
  /// The worktree picked in its place, where one is ([showWorktree]).
  @override
  IdeGitRepository? get git => switch (_pickedGit) {
    final git? => _worktrees[git] ?? git,
    null => null,
  };
  final IdeGitRepository? _git;

  IdeGitRepository? get _pickedGit {
    if (!isMultiRoot && (_found[root]?.isEmpty ?? true)) return _git;
    final own = _ownRepositories;
    if (_activeRepository case final active?
        when own.any((r) => identical(r.$2, active))) {
      return active;
    }
    return own.firstOrNull?.$2;
  }

  /// Makes the repository of a worktree's folder; worktrees are only
  /// listed when null.
  final IdeGitRepository? Function(String path)? openWorktree;

  /// The worktrees Source Control shows in place of the repositories they
  /// are of, as picked on the Git log: by the latter.
  final Map<IdeGitRepository, IdeGitRepository> _worktrees = Map.identity();

  /// Has Source Control show the worktree at [path] of the repository
  /// shown: its changes, its branch, what Git does; its main one's (the
  /// folder's own) again for it.
  void showWorktree(String path) {
    final own = _pickedGit;
    final open = openWorktree;
    if (own == null || open == null) return;
    final current = _worktrees[own];
    if (paths.equals(path, (current ?? own).service.root)) return;
    final git = paths.equals(path, own.service.root) ? null : open(path);
    current?.dispose();
    if (git == null) {
      _worktrees.remove(own);
    } else {
      _worktrees[own] = git;
    }
    notifyListeners();
  }

  /// Tells the project's Git its files changed, after a search replaced
  /// some ([IdeSearchReplaceBackend.refreshGit]).
  @override
  void refreshGit() => git?.scheduleRefresh();

  LanguageDocumentSync? get _sync => switch (languages) {
    final LanguageDocumentSync sync => sync,
    _ => null,
  };

  LanguageVirtualDocuments? get _virtuals => switch (languages) {
    final LanguageVirtualDocuments sources => sources,
    _ => null,
  };
  StreamSubscription<String>? _virtualChanges;

  /// The workbench reports source refresh failures in its current locale.
  void Function(Object error)? onSourceError;

  /// Which of the workbench's parts show, for the window's header to toggle
  /// as well (see [IdeLayout]).
  final IdeLayout layout = IdeLayout();

  /// Whether Go Back and Go Forward have somewhere to go, for the title
  /// bar's arrows beside its search, the window's header's as well.
  final ValueNotifier<({bool back, bool forward})> navigation = ValueNotifier((
    back: false,
    forward: false,
  ));

  /// The workbench's notifications.
  final IdeNotifications notifications = IdeNotifications();

  /// Language server sync, by file model (a file's tabs share one).
  final Map<EditorDocumentModel, StreamSubscription<EditorContentChangeEvent>>
  _syncing = {};
  final List<IdeDocument> _documents = [];

  /// Preview tabs, so an edit that dirties one pins it.
  final Map<IdeDocument, StreamSubscription<EditorContentChangeEvent>>
  _previewWatches = {};
  final Map<String, Future<DecodedFileText>> _reads = {};
  final Set<String> _pendingPins = {};

  Future<DecodedFileText> _readFile(
    String path, {
    bool force = false,
    String? encoding,
    bool local = false,
  }) => readEncodedThrough(
    local && files is IdeHostFiles ? _local : files,
    path,
    force: force,
    encoding: encoding ?? FileEncodingOverrides.instance.of(path),
    defaultEncoding: FileEncodingSettings.defaultEncoding.value,
    autoGuess: FileEncodingSettings.autoGuess.value,
  );

  /// The folders of the open files, watched for changes made outside the
  /// editor (an agent's edit, another program's): VS Code's file watcher.
  final Stream<void> Function(String directory) _watchDirectory;
  final Stream<void> Function(String directory) _watchLocalDirectory;
  IdeFileService? _localOverride;
  IdeFileService get _local => _localOverride ??= IdeFileService(p.current);

  /// Whether [doc] lives on this machine (either in a local workspace, or
  /// opened locally alongside a remote workspace).
  bool isLocalDocument(IdeDocument doc) =>
      doc.isLocal || files is! IdeHostFiles;

  /// The file service backing [doc]: this machine's for local tabs in a remote
  /// workspace, [files] otherwise.
  IdeFileService filesFor(IdeDocument doc) =>
      doc.isLocal && files is IdeHostFiles ? _local : files;

  /// Path syntax for [doc]'s host: this machine's for local tabs in a remote
  /// workspace, [paths] otherwise.
  p.Context pathsFor(IdeDocument doc) =>
      doc.isLocal && files is IdeHostFiles ? p.context : paths;

  /// Changes to the entries of a folder, as this workspace watches them
  /// (on the project's host for a remote one), for the explorer.
  Stream<void> Function(String directory) get watchFolder => _watchDirectory;
  final Map<(bool, String), StreamSubscription<void>> _watches = {};
  final Set<(bool, String)> _changedDirectories = {};
  Timer? _changesTimer;
  final Duration _tailPollInterval;
  Timer? _tailTimer;
  bool _tailReloading = false;
  Future<void> _saves = Future.value();
  String? _activeKey;
  int _selection = 0;
  bool _disposed = false;

  @override
  List<IdeDocument> get documents => List.unmodifiable(_documents);
  IdeDocument? get active =>
      _documents.where((d) => d.key == _activeKey).firstOrNull;

  @override
  String? get activePath => switch (active) {
    final document? when document.isFile && !document.isLocal => document.path,
    _ => null,
  };

  /// The open file document of [path], which its tabs share.
  IdeDocument? _existingFileDocument(String path, {bool local = false}) =>
      _documents
          .where((d) => d.path == path && d.isFile && d.isLocal == local)
          .firstOrNull;

  /// The open model of [path]'s file, which its tabs share.
  EditorDocumentModel? _fileModel(String path, {bool local = false}) =>
      _existingFileDocument(path, local: local)?.model;

  /// The open model of [path]: its tab's.
  EditorDocumentModel? modelOf(String path) =>
      _fileModel(paths.normalize(path));

  /// The document [edit], [applyEdits], [undo] and [redo] change: [path]'s
  /// file's.
  IdeDocument? _fileDocument(String path, {bool local = false}) =>
      _documents
          .where((d) => d.path == path && d.isFile && d.isLocal == local)
          .firstOrNull ??
      _documents
          .where((d) => d.path == path && !d.readOnly && d.isLocal == local)
          .firstOrNull;

  /// The normalized tab key for [path].
  String documentKey(String path, {bool local = false}) {
    final isLocal = local && files is IdeHostFiles;
    final pathContext = isLocal ? p.context : paths;
    final normalized = pathContext.normalize(pathContext.absolute(path));
    return isLocal ? '${IdeDocument.localPrefix}$normalized' : normalized;
  }

  /// Makes [doc] a normal tab, the active one when [doc] is omitted.
  /// One that is not a preview is left as it is.
  void pin([IdeDocument? doc]) {
    final target = doc ?? active;
    if (_disposed || target == null || !target.preview) return;
    target.preview = false;
    _dropPreview(target);
    notifyListeners();
  }

  /// Pins the tab for [path] when it is already open, or marks its in-flight
  /// read to open pinned so a double-click never pins another tab.
  void pinPath(String path, {bool local = false}) {
    if (_disposed) return;
    final key = documentKey(path, local: local);
    if (_documents.where((d) => d.key == key).firstOrNull case final open?) {
      pin(open);
      return;
    }
    if (_reads.containsKey(key)) _pendingPins.add(key);
  }

  /// The preview an opening preview replaces: the clean one. A dirty
  /// preview stays, even when it has not been pinned yet.
  IdeDocument? _replaceablePreview() {
    for (final doc in _documents) {
      if (doc.preview && !doc.dirty) return doc;
    }
    return null;
  }

  void _watchPreview(IdeDocument doc) {
    if (!doc.preview || _previewWatches.containsKey(doc)) return;
    _previewWatches[doc] = doc.model.changes.listen((_) {
      if (!_pinIfDirty(doc) || _disposed) return;
      // After the edit that pinned it, so the tab is rebuilt italic-free
      // without notifying from inside the editor's own listener.
      scheduleMicrotask(() {
        if (!_disposed) notifyListeners();
      });
    });
  }

  void _dropPreview(IdeDocument doc) {
    final watch = _previewWatches.remove(doc);
    if (watch != null) unawaited(watch.cancel());
  }

  /// Pins [doc] when an edit has made it dirty. False when it was not a
  /// clean preview.
  bool _pinIfDirty(IdeDocument doc) {
    if (!doc.preview || !doc.dirty) return false;
    doc.preview = false;
    _dropPreview(doc);
    return true;
  }

  /// [doc] takes [previous]'s place among the tabs (a preview replaced).
  void _replacePreview(IdeDocument previous, IdeDocument doc) {
    final index = _documents.indexOf(previous);
    if (index < 0) {
      _add(doc, select: true);
      return;
    }
    _documents.removeAt(index);
    _dropPreview(previous);
    _stopSync(previous);
    _release(previous);
    _documents.insert(index, doc);
    if (doc.preview) _watchPreview(doc);
    _startSync(doc);
    _activeKey = doc.key;
    notifyListeners();
  }

  /// Opens [path], or selects it when open. A file that cannot be read
  /// opens too, as VS Code opens one: a tab whose editor says why
  /// ([IdeDocument.openError]). With [local], reads and saves [path] on
  /// this machine even when this workspace is remote. With [preview], a
  /// file that is not open yet is a preview tab, replacing the clean
  /// preview already open; an open tab is only selected, and pinned when
  /// [preview] is false.
  Future<void> open(
    String path, {
    bool local = false,
    bool preview = false,
  }) async {
    if (_disposed) return;
    if (!local) {
      if (_virtuals?.virtualDocumentFor(path) case final source?) {
        return openVirtualDocument(source);
      }
    }
    final isLocal = local && files is IdeHostFiles;
    final pathContext = isLocal ? p.context : paths;
    path = pathContext.normalize(pathContext.absolute(path));
    final key = documentKey(path, local: local);
    _dropReveal(key);
    final request = ++_selection;
    if (_documents.where((d) => d.key == key).firstOrNull
        case final existing?) {
      if (!preview) pin(existing);
      select(key);
      return;
    }
    IdeDocument doc;
    if (_existingFileDocument(path, local: isLocal) case final existing?) {
      // Its diff tab's: the same text, encoding and history.
      doc = IdeDocument._shared(path, existing);
    } else if (FileViews.of(path) case final view?) {
      doc = IdeDocument.media(path, view: view.id, isLocal: isLocal);
    } else if (ideIsImagePath(path)) {
      doc = IdeDocument.media(path, isLocal: isLocal);
    } else {
      final read = _reads.putIfAbsent(
        key,
        () => _readFile(path, local: isLocal),
      );
      try {
        final decoded = await read;
        doc = IdeDocument(
          path,
          decoded.text,
          isLocal: isLocal,
          encoding: decoded.encoding,
          encodingGuessed: decoded.guessed,
        );
      } catch (error) {
        doc = IdeDocument.unopenable(path, error, isLocal: isLocal);
      } finally {
        if (identical(_reads[key], read)) _reads.remove(key);
      }
    }
    final pinned = _pendingPins.remove(key);
    final effectivePreview = preview && !pinned;
    if (_disposed) {
      _release(doc);
      return;
    }
    if (_documents.where((d) => d.key == doc.key).firstOrNull
        case final open?) {
      _release(doc);
      if (!effectivePreview) pin(open);
      if (request == _selection) select(open.key);
      return;
    }
    if (effectivePreview && request != _selection) {
      _release(doc);
      return;
    }
    if (effectivePreview) doc.preview = true;
    final previous = effectivePreview ? _replaceablePreview() : null;
    if (previous != null && request == _selection) {
      _replacePreview(previous, doc);
    } else {
      _add(doc, select: request == _selection);
    }
  }

  static const _maxVirtualReadAttempts = 4;

  /// Reads source into a dedicated read-only model. Failures are propagated,
  /// leaving the current editor intact rather than creating an empty tab.
  Future<void> openVirtualDocument(LspVirtualDocument source) async {
    final provider = _virtuals;
    if (_disposed || provider == null) return;
    final path = source.path;
    _dropReveal(path);
    final request = ++_selection;
    for (var attempt = 0; attempt < _maxVirtualReadAttempts; attempt++) {
      final existing = _documents.where((d) => d.key == path).firstOrNull;
      if (existing != null) {
        await _refreshSource(existing);
        if (!_disposed &&
            request == _selection &&
            _documents.contains(existing)) {
          select(path);
        }
        return;
      }
      final content = await provider.readVirtualDocument(path);
      if (_disposed) return;
      if (content.version == provider.virtualDocumentVersion(path)) {
        _add(
          IdeDocument.virtual(source, content),
          select: request == _selection,
        );
        return;
      }
    }
    throw LspSourceException(source.name);
  }

  Future<void> _refreshSource(IdeDocument doc) async {
    final provider = _virtuals;
    if (provider == null ||
        doc.virtualVersion == provider.virtualDocumentVersion(doc.path)) {
      return;
    }
    final content = await provider.readVirtualDocument(doc.path);
    if (_disposed || !_documents.contains(doc)) return;
    if (content.version != provider.virtualDocumentVersion(doc.path)) return;
    if (doc.virtualVersion == content.version) return;
    doc.virtualVersion = content.version;
    if (content.text != doc.text) {
      doc.text = content.text;
      doc.savedText = content.text;
    }
    provider.openVirtualDocument(doc.path, content);
    notifyListeners();
  }

  void _sourceChanged(String path) {
    final doc = _documents.where((d) => d.path == path).firstOrNull;
    if (_disposed || doc == null) return;
    unawaited(
      _refreshSource(doc).catchError((Object error) {
        if (!_disposed && _documents.contains(doc)) onSourceError?.call(error);
      }),
    );
  }

  /// Source previews and navigation share the opened model when current.
  /// Never pass a virtual source identity to the host file service.
  Future<String> readDocumentText(String path) async {
    final doc = _documents.where((d) => d.path == path).firstOrNull;
    if (doc != null) {
      if (doc.virtualDocument != null) await _refreshSource(doc);
      return doc.text;
    }
    if (_virtuals?.virtualDocumentFor(path) != null) {
      return (await _virtuals!.readVirtualDocument(path)).text;
    }
    return files.read(path);
  }

  /// Opens [path] as [open] does, for the workbench to reveal and select
  /// [range] in once it shows it ([takeReveal]): e.g. code the agent cited.
  Future<void> openAt(String path, LspRange range, {bool local = false}) async {
    if (_disposed) return;
    final isLocal = local && files is IdeHostFiles;
    final pathContext = isLocal ? p.context : paths;
    path = pathContext.normalize(pathContext.absolute(path));
    final key = isLocal ? '${IdeDocument.localPrefix}$path' : path;
    _reveal = (key, range);
    await open(path, local: isLocal);
    // Already the active one, opening it changed nothing to be told of.
    if (!_disposed) notifyListeners();
  }

  /// [openAt]'s, until the workbench takes it (one not built yet does as
  /// it starts) or another file is opened or selected.
  (String, LspRange)? _reveal;

  void _dropReveal(String key) {
    if (_reveal?.$1 != key) _reveal = null;
  }

  /// The range [openAt] asked for, once, while its file is the active one.
  LspRange? takeReveal() {
    if (_reveal case (final key, final range) when active?.key == key) {
      _reveal = null;
      return range;
    }
    return null;
  }

  /// Opens [paths] again as the last run left them, in order, after any
  /// tabs open already: those that cannot be read anymore are left out.
  /// [active] is selected, unless another tab was meanwhile.
  Future<void> restore(List<String> paths, {String? active}) async {
    final request = _selection;
    for (final entry in paths) {
      if (_disposed) return;
      final hasLocalPrefix = entry.startsWith(IdeDocument.localPrefix);
      final raw = hasLocalPrefix
          ? entry.substring(IdeDocument.localPrefix.length)
          : entry;
      final isLocal = hasLocalPrefix && files is IdeHostFiles;
      final pathContext = isLocal ? p.context : this.paths;
      final normal = pathContext.normalize(pathContext.absolute(raw));
      final key = isLocal ? '${IdeDocument.localPrefix}$normal' : normal;
      if (_documents.any((d) => d.key == key)) continue;
      final IdeDocument doc;
      if (FileViews.of(normal) case final view?) {
        doc = IdeDocument.media(normal, view: view.id, isLocal: isLocal);
      } else if (ideIsImagePath(normal)) {
        doc = IdeDocument.media(normal, isLocal: isLocal);
      } else if (_existingFileDocument(normal, local: isLocal)
          case final existing?) {
        doc = IdeDocument._shared(normal, existing);
      } else {
        try {
          final decoded = await _readFile(normal, local: isLocal);
          doc = IdeDocument(
            normal,
            decoded.text,
            isLocal: isLocal,
            encoding: decoded.encoding,
            encodingGuessed: decoded.guessed,
          );
        } catch (_) {
          continue;
        }
      }
      _add(doc, select: false);
    }
    if (_disposed || _selection != request) return;
    final shown =
        _documents.where((d) => d.key == active).firstOrNull ??
        _documents.firstOrNull;
    if (shown != null && _activeKey == null) select(shown.key);
  }

  /// Adds [doc] as a tab, [select]ed, unless one like it opened meanwhile.
  void _add(IdeDocument doc, {required bool select}) {
    if (_disposed) {
      _release(doc);
      return;
    }
    if (_documents.any((d) => d.key == doc.key)) {
      _release(doc);
    } else {
      _documents.add(doc);
      if (doc.preview) _watchPreview(doc);
      _startSync(doc);
    }
    if (select) _activeKey = doc.key;
    notifyListeners();
  }

  /// Puts [doc]'s tab at [index] among the others (a tab dragged).
  void moveDocument(IdeDocument doc, int index) {
    final from = _documents.indexOf(doc);
    if (from < 0) return;
    _documents
      ..removeAt(from)
      ..insert(index.clamp(0, _documents.length), doc);
    notifyListeners();
  }

  /// Opens a diff tab, or selects it: the text [original] reads against
  /// [path]'s file, or against the text [modified] reads (read-only);
  /// titled with [label]. VS Code's diff editor of a Git change.
  Future<void> openDiff(
    String path, {
    required String label,
    required Future<String> Function() original,
    Future<String> Function()? modified,
    bool local = false,
  }) async {
    if (_disposed) return;
    final isLocal = local && files is IdeHostFiles;
    final pathContext = isLocal ? p.context : paths;
    path = pathContext.normalize(pathContext.absolute(path));
    _dropReveal(path);
    final request = ++_selection;
    final prefix = isLocal ? IdeDocument.localPrefix : '';
    final key = '$prefix$path\u0000$label';
    if (_documents.where((d) => d.key == key).firstOrNull case final open?) {
      select(key);
      unawaited(open.diff?.reload());
      return;
    }
    final side = IdeDiffOriginal(original);
    final reading = side.reload();
    EditorDocumentModel model;
    var encoding = TextEncodings.utf8Id;
    var encodingGuessed = false;
    if (modified != null) {
      String text;
      try {
        text = await modified();
      } catch (_) {
        text = '';
      }
      model = EditorDocumentModel(text);
    } else if (_existingFileDocument(path, local: isLocal) case final shared?) {
      model = shared.model;
      encoding = shared.encoding;
      encodingGuessed = shared.encodingGuessed;
    } else {
      try {
        final decoded = await _readFile(path, local: isLocal);
        model = EditorDocumentModel(decoded.text);
        encoding = decoded.encoding;
        encodingGuessed = decoded.guessed;
      } catch (_) {
        side.dispose();
        // As VS Code opens a file it cannot read: its own tab says why.
        if (request == _selection) await open(path, local: isLocal);
        return;
      }
    }
    await reading;
    _add(
      IdeDocument.diff(
        path,
        model,
        label: label,
        diff: side,
        readRevision: modified,
        encoding: encoding,
        encodingGuessed: encodingGuessed,
        isLocal: isLocal,
      ),
      select: request == _selection,
    );
  }

  /// Opens [path]'s text at a revision, which [read] reads, read-only and
  /// titled with [label], or selects it. When [refresh] is true and the tab
  /// is already open, [read] is called again to update its content. When
  /// [canTail] is true, the tab supports live tail (`tail -f`) polling via
  /// [read].
  Future<void> openRevision(
    String path, {
    required String label,
    required Future<String> Function() read,
    bool refresh = false,
    bool canTail = false,
    bool local = false,
  }) async {
    if (_disposed) return;
    final isLocal = local && files is IdeHostFiles;
    final pathContext = isLocal ? p.context : paths;
    path = pathContext.normalize(pathContext.absolute(path));
    _dropReveal(path);
    final request = ++_selection;
    final prefix = isLocal ? IdeDocument.localPrefix : '';
    final key = '$prefix$path\u0000$label';
    final existing = _documents.where((d) => d.key == key).firstOrNull;
    if (existing != null) {
      if (refresh) {
        try {
          final text = await read();
          if (_disposed || !_documents.contains(existing)) return;
          if (text != existing.text) {
            existing.text = text;
            existing.savedText = text;
            notifyListeners();
          }
        } catch (_) {}
      }
      if (request == _selection) select(key);
      return;
    }
    String text;
    try {
      text = await read();
    } catch (_) {
      text = '';
    }
    _add(
      IdeDocument.revision(
        path,
        text,
        label: label,
        readRevision: read,
        canTail: canTail,
        isLocal: isLocal,
      ),
      select: request == _selection,
    );
  }

  /// Opens a diff tab comparing [doc]'s current editor text with the version
  /// now on disk, without changing [doc]'s unsaved edits.
  Future<void> compareWithDisk(IdeDocument doc, {required String label}) async {
    if (_disposed || !_documents.contains(doc) || !doc.isFile || doc.readOnly) {
      return;
    }
    Future<String> readDisk() async =>
        (await _readFile(doc.path, force: doc.forced, local: doc.isLocal)).text;
    String? initialDisk = await readDisk();
    if (_disposed || !_documents.contains(doc)) return;
    await openDiff(
      doc.path,
      label: label,
      original: () async {
        if (initialDisk case final text?) {
          initialDisk = null;
          return text;
        }
        return readDisk();
      },
      local: doc.isLocal,
    );
  }

  /// Opens a read-only tab showing [doc]'s version now on disk, leaving
  /// [doc]'s unsaved edits untouched.
  Future<void> openDiskVersion(IdeDocument doc, {required String label}) async {
    if (_disposed || !_documents.contains(doc) || !doc.isFile || doc.readOnly) {
      return;
    }
    final diskText = (await _readFile(
      doc.path,
      force: doc.forced,
      local: doc.isLocal,
    )).text;
    if (_disposed || !_documents.contains(doc)) return;
    await openRevision(
      doc.path,
      label: label,
      read: () async => diskText,
      refresh: true,
      local: doc.isLocal,
    );
  }

  /// Reads the revisions of the open diff and revision tabs again, after
  /// the repository changed, as VS Code's `git:` documents follow it.
  Future<void> reloadRevisions() async {
    for (final doc in _documents.toList()) {
      if (doc.diff case final diff?) await diff.reload();
      if (doc.readRevision case final read?) {
        final String text;
        try {
          text = await read();
        } catch (_) {
          continue;
        }
        if (_disposed || !_documents.contains(doc)) continue;
        if (text != doc.text) {
          doc.text = text;
          doc.savedText = text;
          notifyListeners();
        }
      }
    }
  }

  /// Reads an unopenable [doc] again, in its place: [force]d past the
  /// binary and size checks (Open Anyway), or as it was (Try Again).
  Future<void> reopen(IdeDocument doc, {bool force = false}) async {
    if (_disposed || doc.openError == null || !_documents.contains(doc)) {
      return;
    }
    IdeDocument replacement;
    try {
      final decoded = await _readFile(
        doc.path,
        force: force,
        local: doc.isLocal,
      );
      replacement = IdeDocument(
        doc.path,
        decoded.text,
        forced: force,
        isLocal: doc.isLocal,
        encoding: decoded.encoding,
        encodingGuessed: decoded.guessed,
      );
    } catch (error) {
      replacement = IdeDocument.unopenable(
        doc.path,
        error,
        isLocal: doc.isLocal,
      );
    }
    replacement.preview = doc.preview;
    final index = _documents.indexOf(doc);
    if (_disposed || index < 0) {
      replacement.dispose();
      return;
    }
    _dropPreview(doc);
    _documents[index] = replacement;
    _release(doc);
    if (replacement.preview) _watchPreview(replacement);
    _startSync(replacement);
    notifyListeners();
  }

  /// Re-reads [doc] from disk using [encodingId] (or auto-detection when null),
  /// matching VS Code's "Reopen with Encoding".
  Future<void> reopenWithEncoding(IdeDocument doc, String? encodingId) async {
    if (_disposed || !_documents.contains(doc) || !doc.isFile) return;
    final normalized = encodingId == null || encodingId.isEmpty
        ? null
        : TextEncodings.normalizeId(encodingId);
    FileEncodingOverrides.instance.set(doc.path, normalized);
    final decoded = await readEncodedThrough(
      filesFor(doc),
      doc.path,
      force: doc.forced,
      encoding: normalized,
      defaultEncoding: FileEncodingSettings.defaultEncoding.value,
      autoGuess: FileEncodingSettings.autoGuess.value,
    );
    if (_disposed || !_documents.contains(doc)) return;
    for (final tab in _documents) {
      if (identical(tab.model, doc.model)) {
        tab.encoding = decoded.encoding;
        tab.encodingGuessed = decoded.guessed;
      }
    }
    doc.text = decoded.text;
    doc.savedText = decoded.text;
    notifyListeners();
  }

  /// Changes [doc]'s encoding to [encodingId] and saves it to disk, matching
  /// VS Code's "Save with Encoding".
  Future<void> saveWithEncoding(IdeDocument doc, String encodingId) async {
    if (_disposed || !_documents.contains(doc) || doc.readOnly) return;
    final normalized = TextEncodings.normalizeId(encodingId);
    for (final tab in _documents) {
      if (identical(tab.model, doc.model)) {
        tab.encoding = normalized;
        tab.encodingGuessed = false;
      }
    }
    if (doc.isUntitled) {
      notifyListeners();
      await saveAs(doc);
      return;
    }
    if (!doc.isFile) return;
    FileEncodingOverrides.instance.set(
      doc.path,
      normalized == TextEncodings.utf8Id ? null : normalized,
    );
    notifyListeners();
    await save(doc, encoding: normalized);
  }

  /// Reads the open documents among [paths] again, after something else
  /// changed their files (a discard, an undone commit, an agent's edit), as
  /// VS Code reloads an editor whose file changed on disk. Documents with
  /// unsaved changes keep them; those whose file is gone are [deleted].
  @override
  Future<void> reload(Iterable<String> paths, {bool local = false}) async {
    final isLocal = local && files is IdeHostFiles;
    final pathContext = isLocal ? p.context : this.paths;
    final wanted = {for (final path in paths) pathContext.normalize(path)};
    var changed = false;
    for (final doc in _documents.toList()) {
      if (doc.isLocal != isLocal || !wanted.contains(doc.path) || !doc.isFile) {
        continue;
      }
      final DecodedFileText decoded;
      try {
        // A modified document's too, for whether its file is there: the
        // read's baseline does not let a save write over the change.
        decoded = await _readFile(
          doc.path,
          force: doc.forced || doc.tailing,
          local: doc.isLocal,
        );
      } on IdeFileNotFoundException {
        if (_disposed || !_documents.contains(doc) || doc.deleted) continue;
        doc.deleted = true;
        changed = true;
        continue;
      } catch (_) {
        continue;
      }
      if (_disposed || !_documents.contains(doc)) continue;
      if (doc.deleted) {
        doc.deleted = false;
        changed = true;
      }
      if (doc.dirty) continue;
      if (doc.encoding != decoded.encoding) {
        doc.encoding = decoded.encoding;
        doc.encodingGuessed = decoded.guessed;
        changed = true;
      }
      if (decoded.text == doc.text) continue;
      doc.text = decoded.text;
      doc.savedText = decoded.text;
      changed = true;
    }
    if (changed && !_disposed) notifyListeners();
  }

  /// Turns Notepad++-style monitoring (`tail -f`) on or off for [doc].
  /// Ignored if [doc] cannot be tailed or has unsaved changes.
  void setTailing(IdeDocument doc, bool tailing) {
    if (_disposed || !_documents.contains(doc) || !doc.canTail) return;
    if (tailing && doc.dirty) return;
    if (doc.tailing == tailing) return;
    doc.tailing = tailing;
    _syncTailPolling();
    if (tailing) {
      if (doc.readRevision != null) {
        unawaited(_reloadRevisionDocs([doc]));
      } else {
        unawaited(reload([doc.path], local: doc.isLocal));
      }
    }
    notifyListeners();
  }

  /// Toggles tail (`tail -f`) monitoring on [doc].
  void toggleTailing(IdeDocument doc) => setTailing(doc, !doc.tailing);

  /// Watches the folders of the open files, and no others.
  void _watchOpenFiles() {
    if (_disposed) return;
    _syncTailPolling();
    final directories = {
      for (final doc in _documents)
        if (doc.isFile) (doc.isLocal, pathsFor(doc).dirname(doc.path)),
    };
    for (final entry in _watches.keys.toList()) {
      if (!directories.contains(entry)) {
        unawaited(_watches.remove(entry)!.cancel());
      }
    }
    for (final entry in directories) {
      final (isLocal, directory) = entry;
      _watches[entry] ??=
          (isLocal ? _watchLocalDirectory : _watchDirectory)(directory)
              .listen((_) {
                _changedDirectories.add(entry);
                final hasTail = _documents.any(
                  (d) =>
                      d.tailing &&
                      d.isLocal == isLocal &&
                      pathsFor(d).dirname(d.path) == directory,
                );
                if (hasTail) {
                  // Throttle rather than trailing-edge debounce so continuously written
                  // log files do not starve reloads.
                  _changesTimer ??= Timer(_changesDelay, _reloadChanged);
                } else {
                  // A write comes as several events; read once they settle.
                  _changesTimer?.cancel();
                  _changesTimer = Timer(_changesDelay, _reloadChanged);
                }
              });
    }
  }

  static const _changesDelay = Duration(milliseconds: 100);

  void _reloadChanged() {
    _changesTimer = null;
    final directories = {..._changedDirectories};
    _changedDirectories.clear();
    final workspacePaths = [
      for (final doc in _documents)
        if (!doc.isLocal &&
            directories.contains((false, paths.dirname(doc.path))))
          doc.path,
    ];
    final localPaths = [
      for (final doc in _documents)
        if (doc.isLocal && directories.contains((true, p.dirname(doc.path))))
          doc.path,
    ];
    if (workspacePaths.isNotEmpty) unawaited(reload(workspacePaths));
    if (localPaths.isNotEmpty) unawaited(reload(localPaths, local: true));
  }

  void _syncTailPolling() {
    final anyTailing = !_disposed && _documents.any((d) => d.tailing);
    if (anyTailing) {
      _tailTimer ??= Timer.periodic(_tailPollInterval, (_) => _pollTailed());
    } else {
      _tailTimer?.cancel();
      _tailTimer = null;
    }
  }

  /// Re-reads the given revision documents (such as tailed LSP logs or
  /// read-only local log files) and notifies listeners if any changed.
  Future<void> _reloadRevisionDocs(Iterable<IdeDocument> docs) async {
    var changed = false;
    for (final doc in docs.toList()) {
      final read = doc.readRevision;
      if (read == null || _disposed || !_documents.contains(doc)) continue;
      final String text;
      try {
        text = await read();
      } catch (_) {
        continue;
      }
      if (_disposed || !_documents.contains(doc)) continue;
      if (text == doc.text) continue;
      doc.text = text;
      doc.savedText = text;
      changed = true;
    }
    if (changed && !_disposed) notifyListeners();
  }

  void _pollTailed() {
    if (_disposed || _tailReloading) return;
    final workspacePaths = [
      for (final doc in _documents)
        if (doc.tailing && doc.isFile && !doc.isLocal) doc.path,
    ];
    final localPaths = [
      for (final doc in _documents)
        if (doc.tailing && doc.isFile && doc.isLocal) doc.path,
    ];
    final revisionDocs = [
      for (final doc in _documents)
        if (doc.tailing && doc.readRevision != null) doc,
    ];
    if (workspacePaths.isEmpty && localPaths.isEmpty && revisionDocs.isEmpty) {
      _syncTailPolling();
      return;
    }
    _tailReloading = true;
    unawaited(
      Future.wait([
        if (workspacePaths.isNotEmpty) reload(workspacePaths),
        if (localPaths.isNotEmpty) reload(localPaths, local: true),
        if (revisionDocs.isNotEmpty) _reloadRevisionDocs(revisionDocs),
      ]).whenComplete(() {
        _tailReloading = false;
      }),
    );
  }

  /// Follows a file or folder the explorer moved from [from] to [to]: the
  /// documents in it take their new paths, and stay open.
  void moved(String from, String to) {
    if (_disposed) return;
    from = paths.normalize(from);
    to = paths.normalize(to);
    final moved = <IdeDocument>[];
    for (final (index, doc) in _documents.indexed.toList()) {
      if (doc.isLocal) continue;
      if (doc.path != from && !paths.isWithin(from, doc.path)) continue;
      final path = doc.path == from
          ? to
          : paths.join(to, paths.relative(doc.path, from: from));
      _stopSync(doc, force: true);
      _dropPreview(doc);
      final next = IdeDocument._moved(path, doc);
      FileEncodingOverrides.instance.move(doc.path, path);
      _succeeded(doc, next);
      _documents[index] = next;
      if (next.preview) _watchPreview(next);
      moved.add(next);
      if (_activeKey == doc.key) _activeKey = next.key;
    }
    for (final doc in moved) {
      _startSync(doc);
    }
    if (moved.isNotEmpty) notifyListeners();
  }

  /// The documents in [path] (a file or folder), for asking before it is
  /// deleted with unsaved changes.
  List<IdeDocument> documentsIn(String path) {
    path = paths.normalize(path);
    return [
      for (final doc in _documents)
        if (!doc.isLocal &&
            (doc.path == path || paths.isWithin(path, doc.path)))
          doc,
    ];
  }

  /// Closes the unmodified documents of a deleted file or folder; those
  /// with unsaved changes stay open, as VS Code keeps them.
  void deleted(String path) {
    for (final doc in documentsIn(path)) {
      if (!doc.dirty) close(doc);
    }
  }

  /// Selects the tab of [key] (a file's own tab's is its path; see
  /// [IdeDocument.key]).
  void select(String key) {
    if (_disposed || !_documents.any((d) => d.key == key)) return;
    _dropReveal(key);
    _selection++;
    if (_activeKey == key) return;
    _activeKey = key;
    notifyListeners();
  }

  @override
  void edit(String path, String text) {
    if (_disposed) return;
    final doc = _fileDocument(path);
    if (doc == null || doc.readOnly || doc.text == text) return;
    doc.text = text;
    notifyListeners();
  }

  /// Replaces [doc]'s text directly (unlike [edit], distinguishes local tabs
  /// from remote tabs that share the same path).
  void editDocument(IdeDocument doc, String text) {
    if (_disposed ||
        !_documents.contains(doc) ||
        doc.readOnly ||
        doc.text == text) {
      return;
    }
    doc.text = text;
    notifyListeners();
  }

  /// Publishes an edit already applied to an open document's model.
  /// Unlike [edit], this notifies even when the model already contains the edit,
  /// without replacing text or invalidating the native controller's undo history.
  void notifyDocumentChanged(IdeDocument doc) {
    if (_disposed || !_documents.contains(doc)) return;
    notifyListeners();
  }

  /// Publishes an edit typed into an open document's editor: [edits]
  /// hears of every one, this workspace's own listeners (the whole
  /// workbench rebuilds for them) only of those that change what they show
  /// of it, i.e. the document going dirty or clean again.
  void notifyDocumentEdited(IdeDocument doc) {
    if (_disposed || !_documents.contains(doc)) return;
    // An edit that dirties a preview pins it, as a double click does.
    final pinned = _pinIfDirty(doc);
    final dirty = doc.dirty;
    if (pinned || _dirtyShown[doc] != dirty) {
      notifyListeners();
      _dirtyShown[doc] = dirty;
    }
    _edits.notifyListeners();
  }

  /// Every edit [notifyDocumentEdited] publishes, whether or not this
  /// workspace notifies its own listeners of it.
  Listenable get edits => _edits;
  final _EditsNotifier _edits = _EditsNotifier();

  /// Whether each document was dirty when last edited, since this
  /// workspace last notified: an edit that leaves it so changes nothing
  /// its listeners show.
  final Map<IdeDocument, bool> _dirtyShown = {};

  @override
  void notifyListeners() {
    // Whatever changed (a save, a revert), the next edit is told again.
    _dirtyShown.clear();
    super.notifyListeners();
  }

  void applyEdits(String path, List<EditorDocumentEdit> edits) {
    if (_disposed) return;
    final doc = _fileDocument(path);
    if (doc == null || doc.readOnly) return;
    final previous = doc.text;
    doc.model.applyEdits(edits);
    if (doc.text != previous) notifyListeners();
  }

  /// Applies [edits] to [doc] directly (distinguishes local tabs from remote
  /// tabs that share the same path).
  void applyEditsToDocument(IdeDocument doc, List<EditorDocumentEdit> edits) {
    if (_disposed || !_documents.contains(doc) || doc.readOnly) return;
    final previous = doc.text;
    doc.model.applyEdits(edits);
    if (doc.text != previous) notifyListeners();
  }

  void _startSync(IdeDocument doc) {
    final sync = _sync;
    if (doc.virtualDocument != null) {
      _virtuals?.openVirtualDocument(
        doc.path,
        LspVirtualDocumentContent(doc.text, doc.virtualVersion),
      );
      return;
    }
    if (sync == null ||
        !doc.isFile ||
        doc.isLocal ||
        _syncing.containsKey(doc.model)) {
      return;
    }
    // Lent to [formatOutside]: the tab's text from now on.
    if (_lent.remove(doc.path)) sync.closeDocument(doc.path);
    sync.openDocument(doc.path, doc.text, version: doc.model.version);
    _syncing[doc.model] = doc.model.changes.listen(
      (event) => sync.changeDocument(
        doc.path,
        event.text,
        version: event.version,
        changes: [
          for (final change in event.changes)
            LspTextDocumentContentChange(
              change.text,
              range: LspRange(
                LspPosition(change.startLine, change.startCharacter),
                LspPosition(change.endLine, change.endCharacter),
              ),
            ),
        ],
      ),
    );
  }

  /// Stops syncing [doc]'s file, once no other tab has it, or [force]d.
  void _stopSync(IdeDocument doc, {bool force = false}) {
    if (!force && _documents.any((d) => identical(d.model, doc.model))) {
      return;
    }
    if (doc.virtualDocument != null) {
      _virtuals?.closeVirtualDocument(doc.path);
      return;
    }
    final subscription = _syncing.remove(doc.model);
    if (subscription == null) return;
    unawaited(subscription.cancel());
    _sync?.closeDocument(doc.path);
  }

  /// The files [formatOutside] has open with the language servers, no tab
  /// having them.
  final Set<String> _lent = {};

  /// How long [formatOutside] waits for the servers of a file to start.
  static const formatStartTimeout = Duration(seconds: 20);

  /// Formats [text], [path]'s as edited outside the IDE (beside the chat),
  /// with this workspace's language servers: the file opened with them
  /// meanwhile, unless a tab has it (with that text), and its servers
  /// waited for. [IdeFormatOutcome.edits] null where none formats it.
  Future<IdeFormatOutcome> formatOutside(
    String path,
    String text, {
    LspRange? range,
    required int tabSize,
    required bool insertSpaces,
  }) {
    path = paths.normalize(paths.absolute(path));
    // One of a file at a time: the servers have one text of it, lent by the
    // one under way; the next lends its own once that is given back.
    final previous = _formatting[path] ?? Future<void>.value();
    final next = previous.then(
      (_) => _formatOutside(
        path,
        text,
        range: range,
        tabSize: tabSize,
        insertSpaces: insertSpaces,
      ),
    );
    final done = next.then<void>((_) {}, onError: (Object _) {});
    _formatting[path] = done;
    unawaited(
      done.whenComplete(() {
        if (identical(_formatting[path], done)) _formatting.remove(path);
      }),
    );
    return next;
  }

  /// Each file's [formatOutside] under way, the next waiting for it.
  final Map<String, Future<void>> _formatting = {};

  Future<IdeFormatOutcome> _formatOutside(
    String path,
    String text, {
    LspRange? range,
    required int tabSize,
    required bool insertSpaces,
  }) async {
    final languages = this.languages;
    final sync = _sync;
    if (_disposed || languages == null || sync == null) {
      return const IdeFormatOutcome(null);
    }
    final request = range == null
        ? LanguageRequest.format
        : LanguageRequest.rangeFormat;
    bool open() => _syncing.containsKey(_fileModel(path));
    var lent = false;
    if (open()) {
      // Its tab's text is what the servers have.
      if (_fileModel(path)!.snapshot.text != text) {
        return const IdeFormatOutcome(null);
      }
    } else if (!_lent.contains(path)) {
      sync.openDocument(path, text);
      _lent.add(path);
      lent = true;
    }
    try {
      final started = DateTime.now();
      while (!languages.supports(path, request)) {
        final statuses = languages.statusFor(path);
        final waited = DateTime.now().difference(started);
        final starting = statuses.isEmpty
            // Its servers are matched to it later on another machine.
            ? waited < const Duration(seconds: 1)
            : statuses.any(
                (status) => switch (status.state) {
                  LanguageServerState.idle ||
                  LanguageServerState.starting ||
                  LanguageServerState.restarting ||
                  LanguageServerState.installing => true,
                  _ => false,
                },
              );
        if (!starting || waited > formatStartTimeout || _disposed) {
          final missing = statuses
              .where((status) => status.installable)
              .firstOrNull;
          return IdeFormatOutcome(
            null,
            missing: missing?.serverId,
            install: missing == null
                ? null
                : () => languages.install(missing.serverId, path: path),
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final edits = await languages.format(
        path,
        range: range,
        tabSize: tabSize,
        insertSpaces: insertSpaces,
      );
      // A tab opened it meanwhile, with its own text.
      if (lent && !_lent.contains(path)) return const IdeFormatOutcome(null);
      return IdeFormatOutcome(edits);
    } finally {
      if (lent && _lent.remove(path) && !_disposed) sync.closeDocument(path);
    }
  }

  /// Disposes [doc], but not the model another tab still has.
  void _release(IdeDocument doc) {
    if (_documents.any((d) => identical(d.model, doc.model))) {
      doc.diff?.dispose();
    } else {
      doc.dispose();
    }
  }

  bool undo(String path) => _historyChange(path, redo: false);
  bool redo(String path) => _historyChange(path, redo: true);

  bool _historyChange(String path, {required bool redo}) {
    if (_disposed) return false;
    final doc = _fileDocument(path);
    if (doc == null) return false;
    final changed = redo ? doc.model.redo() : doc.model.undo();
    if (changed) notifyListeners();
    return changed;
  }

  /// Asks where to save a document (Save As): a path, or null when
  /// cancelled. Without it, a new file cannot be saved.
  Future<String?> Function(IdeDocument doc)? askSavePath;

  /// Told the path of each file saved (the debugger's breakpoints verify
  /// again).
  void Function(String path)? onSaved;

  /// Keeps each file's text as it was before a save and as saved.
  IdeLocalHistory? localHistory;

  /// Opens a new file, not saved anywhere yet (`Untitled-1`), and selects
  /// it.
  IdeDocument newUntitled() {
    final names = {for (final doc in _documents) doc.path};
    var n = 1;
    while (names.contains('Untitled-$n')) {
      n++;
    }
    final doc = IdeDocument.untitled('Untitled-$n');
    _add(doc, select: true);
    return doc;
  }

  /// Saves [doc] to a path asked for ([askSavePath]; a remote project's on
  /// its host), its tab then that file's: the new document, or null when
  /// not saved.
  Future<IdeDocument?> saveAs(IdeDocument doc) async {
    if (_disposed || !_documents.contains(doc) || doc.readOnly) return null;
    final path = await askSavePath?.call(doc);
    if (path == null || _disposed || !_documents.contains(doc)) return null;
    return saveTo(doc, path);
  }

  /// Writes [doc]'s text to [path] (made if it is not there), and has its
  /// tab be that file's, in place of any other of it.
  Future<IdeDocument?> saveTo(IdeDocument doc, String path) async {
    final pathContext = pathsFor(doc);
    final service = filesFor(doc);
    path = pathContext.normalize(pathContext.absolute(path));
    final text = doc.text;
    try {
      await service.create(path);
    } on IdeFileExistsException {
      // Written over: the dialog asked.
    }
    await service.read(path, force: true);
    await writeEncodedThrough(service, path, text, encoding: doc.encoding);
    if (_disposed || !_documents.contains(doc)) return null;
    for (final other in [..._documents]) {
      if (other.isLocal == doc.isLocal &&
          other.path == path &&
          !identical(other, doc)) {
        close(other);
      }
    }
    final index = _documents.indexOf(doc);
    if (index < 0) return null;
    _stopSync(doc, force: true);
    _dropPreview(doc);
    final saved = IdeDocument._saved(path, doc)..savedText = text;
    _succeeded(doc, saved);
    _documents[index] = saved;
    if (saved.preview) _watchPreview(saved);
    if (_activeKey == doc.key) _activeKey = saved.key;
    _startSync(saved);
    if (_syncing.containsKey(saved.model)) _sync?.saveDocument(path, text);
    if (!saved.isLocal) gitAt(path)?.scheduleRefresh();
    notifyListeners();
    if (!saved.isLocal) onSaved?.call(path);
    return saved;
  }

  /// Explicitly replaces [path]'s current disk version with [doc]'s unsaved
  /// text after the caller confirmed the overwrite. Normal [save] keeps its
  /// conflict check; this method re-reads the disk baseline first and then
  /// still uses that current text as its write precondition.
  Future<void> overwriteConflict(IdeDocument doc) {
    if (_disposed || !_documents.contains(doc) || !doc.isFile || doc.readOnly) {
      return Future<void>.value();
    }
    final text = doc.text;
    final targetEncoding = doc.encoding;
    final result = _saves.then((_) async {
      if (_disposed ||
          !_documents.contains(doc) ||
          !doc.isFile ||
          doc.readOnly) {
        return;
      }
      final service = filesFor(doc);
      final current = await service.read(doc.path, force: true);
      if (_disposed ||
          !_documents.contains(doc) ||
          !doc.isFile ||
          doc.readOnly) {
        return;
      }
      unawaited(localHistory?.record(doc.path, current));
      await writeEncodedThrough(
        service,
        doc.path,
        text,
        expectedText: current,
        encoding: targetEncoding,
      );
      unawaited(localHistory?.record(doc.path, text));
      if (_disposed || !_documents.contains(doc)) return;
      doc.deleted = false;
      doc.savedText = text;
      if (_syncing.containsKey(doc.model)) _sync?.saveDocument(doc.path, text);
      if (!doc.isLocal) gitAt(doc.path)?.scheduleRefresh();
      notifyListeners();
      if (!doc.isLocal) onSaved?.call(doc.path);
    });
    _saves = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  @override
  Future<void> save(IdeDocument doc, {String? encoding}) {
    if (doc.isUntitled) return saveAs(doc);
    final text = doc.text;
    final targetEncoding = encoding ?? doc.encoding;
    final result = _saves.then((_) async {
      if (_disposed || !_documents.contains(doc) || !doc.isFile) {
        return;
      }
      final service = filesFor(doc);
      String? expectedText = doc.savedText;
      if (doc.deleted) {
        // Saving a deleted file makes it again, as VS Code's does.
        try {
          await service.create(doc.path);
          await service.read(doc.path);
          expectedText = '';
        } on IdeFileExistsException {
          // Back meanwhile: written over only if it is as it was.
        }
      }
      if (expectedText != null) {
        unawaited(localHistory?.record(doc.path, expectedText));
      }
      await writeEncodedThrough(
        service,
        doc.path,
        text,
        expectedText: expectedText,
        encoding: targetEncoding,
      );
      unawaited(localHistory?.record(doc.path, text));
      if (_disposed || !_documents.contains(doc)) return;
      doc.deleted = false;
      doc.savedText = text;
      if (_syncing.containsKey(doc.model)) _sync?.saveDocument(doc.path, text);
      if (!doc.isLocal) gitAt(doc.path)?.scheduleRefresh();
      notifyListeners();
      if (!doc.isLocal) onSaved?.call(doc.path);
    });
    _saves = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void close(IdeDocument doc) {
    if (_disposed) return;
    final index = _documents.indexOf(doc);
    if (index < 0) return;
    _selection++;
    _documents.removeAt(index);
    _dropPreview(doc);
    if (doc.isUntitled) viewStates.keep(doc.key, IdeViewState.empty);
    _stopSync(doc);
    _release(doc);
    if (_activeKey == doc.key) {
      _activeKey = _documents.isEmpty
          ? null
          : _documents[index.clamp(0, _documents.length - 1)].key;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final watch in _previewWatches.values) {
      unawaited(watch.cancel());
    }
    _previewWatches.clear();
    _pendingPins.clear();
    unawaited(_virtualChanges?.cancel());
    _changesTimer?.cancel();
    _tailTimer?.cancel();
    _tailTimer = null;
    navigation.dispose();
    for (final watch in _watches.values) {
      unawaited(watch.cancel());
    }
    _watches.clear();
    final documents = _documents.toList();
    _documents.clear();
    final models = <EditorDocumentModel>{};
    for (final doc in documents) {
      _stopSync(doc);
      doc.diff?.dispose();
      if (models.add(doc.model)) doc.model.dispose();
    }
    if (_sync case final sync?) unawaited(sync.shutdown());
    for (final MapEntry(key: git, value: listener)
        in _repositoryWatches.entries) {
      git.removeListener(listener);
    }
    _repositoryWatches.clear();
    final repositories = Set<IdeGitRepository>.identity()
      ..addAll([
        ?_git,
        ..._worktrees.values,
        ..._repositories.values.whereType<IdeGitRepository>(),
        for (final found in _found.values)
          for (final (_, git) in found) git,
      ]);
    for (final repository in repositories) {
      repository.dispose();
    }
    layout.dispose();
    notifications.dispose();
    _edits.dispose();
    super.dispose();
  }
}

class _EditsNotifier extends ChangeNotifier {
  @override
  void notifyListeners() => super.notifyListeners();
}

/// What [IdeWorkspace.formatOutside] came to.
@immutable
class IdeFormatOutcome {
  const IdeFormatOutcome(this.edits, {this.missing, this.install});

  /// The edits that format the text (none where it is formatted already);
  /// null where no language server formats it.
  final List<LspTextEdit>? edits;

  /// A server that would, not installed yet, and what installs it.
  final String? missing;
  final Future<void> Function()? install;
}
