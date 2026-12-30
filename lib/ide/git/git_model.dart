/*---------------------------------------------------------------------------------------------
 *  Copyright (c) Microsoft Corporation. All rights reserved.
 *  Licensed under the MIT License. See License.txt in the project root for license information.
 *--------------------------------------------------------------------------------------------*/

// A repository's state as VS Code's Git extension models it: the status in
// resource groups, file decorations, and the history as graph rows.
//
// Adapted from VS Code 6a598d4a13031703d483d103c1d934a36ad27971:
// extensions/git/src/repository.ts (`Resource`: letters, colors, tooltips,
// strike-through, priority, propagation; the status-to-group mapping),
// extensions/git/src/decorationProvider.ts (later groups override earlier
// ones; ignored files are dimmed), extensions/git/src/historyProvider.ts
// (`_resolveHistoryItemRefs`), extensions/git/src/git.ts (`parseGitBlame`,
// `parseRefs`) and src/vs/workbench/contrib/scm/browser/scmHistory.ts
// (`toISCMHistoryItemViewModelArray`, swimlane colors).
//
// Deviations: untracked changes are always `mixed` into Changes (VS Code's
// default); no submodule or worktree decorations.

import 'dart:ui' show Color;

import 'package:path/path.dart' as p;

import '../../l10n/app_localizations.dart';
import '../../theme/workbench_theme.dart' show themeColors;

/// `Status` of the Git extension.
enum IdeGitStatus {
  indexModified,
  indexAdded,
  indexDeleted,
  indexRenamed,
  indexCopied,
  modified,
  deleted,
  untracked,
  ignored,
  intentToAdd,
  intentToRename,
  typeChanged,
  addedByUs,
  addedByThem,
  deletedByUs,
  deletedByThem,
  bothAdded,
  bothDeleted,
  bothModified;

  bool get isConflict => switch (this) {
    addedByUs ||
    addedByThem ||
    deletedByUs ||
    deletedByThem ||
    bothAdded ||
    bothDeleted ||
    bothModified => true,
    _ => false,
  };

  /// `getStatusLetter`.
  String get letter => switch (this) {
    indexModified || modified => 'M',
    indexAdded || intentToAdd => 'A',
    indexDeleted || deleted => 'D',
    indexRenamed || intentToRename => 'R',
    typeChanged => 'T',
    untracked => 'U',
    ignored => 'I',
    indexCopied => 'C',
    _ => '!',
  };

  /// `getStatusText`: the decoration's tooltip.
  String get label => switch (this) {
    indexModified => 'Index Modified',
    modified => 'Modified',
    indexAdded => 'Index Added',
    indexDeleted => 'Index Deleted',
    deleted => 'Deleted',
    indexRenamed => 'Index Renamed',
    indexCopied => 'Index Copied',
    untracked => 'Untracked',
    ignored => 'Ignored',
    intentToAdd => 'Intent to Add',
    intentToRename => 'Intent to Rename',
    typeChanged => 'Type Changed',
    bothDeleted => 'Conflict: Both Deleted',
    addedByUs => 'Conflict: Added By Us',
    deletedByThem => 'Conflict: Deleted By Them',
    addedByThem => 'Conflict: Added By Them',
    deletedByUs => 'Conflict: Deleted By Us',
    bothAdded => 'Conflict: Both Added',
    bothModified => 'Conflict: Both Modified',
  };

  /// [label] in [l10n]'s language.
  String localizedLabel(AppLocalizations l10n) => switch (this) {
    indexModified => l10n.gitStatusIndexModified,
    modified => l10n.gitStatusModified,
    indexAdded => l10n.gitStatusIndexAdded,
    indexDeleted => l10n.gitStatusIndexDeleted,
    deleted => l10n.gitStatusDeleted,
    indexRenamed => l10n.gitStatusIndexRenamed,
    indexCopied => l10n.gitStatusIndexCopied,
    untracked => l10n.gitStatusUntracked,
    ignored => l10n.gitStatusIgnored,
    intentToAdd => l10n.gitStatusIntentToAdd,
    intentToRename => l10n.gitStatusIntentToRename,
    typeChanged => l10n.gitStatusTypeChanged,
    bothDeleted => l10n.gitStatusBothDeleted,
    addedByUs => l10n.gitStatusAddedByUs,
    deletedByThem => l10n.gitStatusDeletedByThem,
    addedByThem => l10n.gitStatusAddedByThem,
    deletedByUs => l10n.gitStatusDeletedByUs,
    bothAdded => l10n.gitStatusBothAdded,
    bothModified => l10n.gitStatusBothModified,
  };

  /// `getStatusColor`: the `gitDecoration.*` color's id.
  String get colorId => switch (this) {
    indexModified => 'gitDecoration.stageModifiedResourceForeground',
    modified || typeChanged => 'gitDecoration.modifiedResourceForeground',
    indexDeleted => 'gitDecoration.stageDeletedResourceForeground',
    deleted => 'gitDecoration.deletedResourceForeground',
    indexAdded || intentToAdd => 'gitDecoration.addedResourceForeground',
    indexCopied ||
    indexRenamed ||
    intentToRename => 'gitDecoration.renamedResourceForeground',
    untracked => 'gitDecoration.untrackedResourceForeground',
    ignored => ignoredColorId,
    _ => 'gitDecoration.conflictingResourceForeground',
  };

  /// [colorId] in the current color theme.
  Color get color => themeColors[colorId];

  /// The decoration provider's color for ignored paths.
  static const ignoredColorId = 'gitDecoration.ignoredResourceForeground';

  /// Deleted resources are struck through.
  bool get strikeThrough => switch (this) {
    deleted ||
    bothDeleted ||
    deletedByThem ||
    deletedByUs ||
    indexDeleted => true,
    _ => false,
  };

  /// Which child's color a folder takes: conflicts, then ignored, then
  /// modifications, then the rest.
  int get priority => switch (this) {
    indexModified || modified || indexCopied || typeChanged => 2,
    ignored => 3,
    _ when isConflict => 4,
    _ => 1,
  };

  /// Whether the file is gone from the working tree (a deletion "by them"
  /// leaves ours there).
  bool get fileGone => switch (this) {
    deleted || indexDeleted || deletedByUs || bothDeleted => true,
    _ => false,
  };

  /// Whether folders above show it (deletions do not).
  bool get propagates => this != deleted && this != indexDeleted;
}

/// `ResourceGroupType`, in the order the view lists them.
enum IdeGitGroup {
  merge('Merge Changes'),
  staged('Staged Changes'),
  workingTree('Changes');

  const IdeGitGroup(this.label);

  final String label;

  /// [label] in [l10n]'s language.
  String localizedLabel(AppLocalizations l10n) => switch (this) {
    merge => l10n.scmGroupMerge,
    staged => l10n.scmGroupStaged,
    workingTree => l10n.scmChanges,
  };
}

/// A changed file in a group.
class IdeGitResource {
  const IdeGitResource({
    required this.path,
    required this.status,
    required this.group,
    this.originalPath,
  });

  /// Absolute; for renames, the new path.
  final String path;

  /// A rename's or copy's source.
  final String? originalPath;
  final IdeGitStatus status;
  final IdeGitGroup group;

  @override
  bool operator ==(Object other) =>
      other is IdeGitResource &&
      other.path == path &&
      other.originalPath == originalPath &&
      other.status == status &&
      other.group == group;

  @override
  int get hashCode => Object.hash(path, originalPath, status, group);
}

/// The checked-out branch and how it stands against its upstream.
class IdeGitHead {
  const IdeGitHead({
    this.branch,
    this.upstream,
    this.ahead = 0,
    this.behind = 0,
    this.unborn = false,
  });

  /// Null when detached.
  final String? branch;
  final String? upstream;
  final int ahead;
  final int behind;

  /// No commits yet.
  final bool unborn;
}

/// How a commit is made, as JetBrains IDEs' commit options set it: by
/// [author] (`Name <email>`) rather than the one configured, signed off
/// (a `Signed-off-by` line), without running the repository's hooks.
class IdeGitCommitOptions {
  const IdeGitCommitOptions({
    this.author,
    this.signOff = false,
    this.runHooks = true,
  });

  final String? author;
  final bool signOff;
  final bool runHooks;

  List<String> get arguments => [
    if (author case final author? when author.trim().isNotEmpty)
      '--author=${author.trim()}',
    if (signOff) '--signoff',
    if (!runHooks) '--no-verify',
  ];
}

/// The folder a clone of [url] goes in, as Git names it: the URL's last
/// part, without `.git`.
String ideGitCloneFolder(String url) {
  final trimmed = url.trim().replaceAll(RegExp(r'[/\\]+$'), '');
  final last = trimmed.split(RegExp(r'[/\\:]')).last;
  return last.endsWith('.git') ? last.substring(0, last.length - 4) : last;
}

/// What an interactive rebase does with a commit.
enum IdeGitRebaseAction {
  pick,
  reword,
  edit,
  squash,
  fixup,
  drop;

  /// Whether the commit goes into the one before it.
  bool get unites => this == squash || this == fixup;
}

/// A commit ([commit], its id) in an interactive rebase's list, what is
/// done with it, and a reworded one's new [message].
class IdeGitRebaseStep {
  const IdeGitRebaseStep(this.commit, this.action, {this.message});

  final String commit;
  final IdeGitRebaseAction action;
  final String? message;
}

/// What may be wrong with a commit message, as JetBrains IDEs' commit
/// message inspections find it: a subject longer than [subjectLimit], a
/// body not set apart from it by a blank line.
enum IdeGitMessageProblem { longSubject, noBlankLine }

const ideGitSubjectLimit = 72;

List<IdeGitMessageProblem> ideGitMessageProblems(String message) {
  final lines = message.trimRight().split('\n');
  return [
    if (lines.first.trimRight().length > ideGitSubjectLimit)
      IdeGitMessageProblem.longSubject,
    if (lines.length > 1 && lines[1].trim().isNotEmpty)
      IdeGitMessageProblem.noBlankLine,
  ];
}

/// A stash (`git stash list`): [ref] (`stash@{0}`), its commit [id], when
/// it was made, the branch it was made on and what it says.
class IdeGitStash {
  const IdeGitStash({
    required this.ref,
    required this.id,
    required this.date,
    required this.message,
    this.branch,
  });

  final String ref;
  final String id;
  final DateTime date;
  final String message;
  final String? branch;
}

/// `git stash list --format=%gd%x00%H%x00%ct%x00%gs` as stashes: what
/// each says without Git's `WIP on <branch>:` or `On <branch>:`.
List<IdeGitStash> parseGitStashes(String output) {
  final subject = RegExp(r'^(?:WIP on|On) ([^:]+): (.*)$');
  final stashes = <IdeGitStash>[];
  for (final line in output.split('\n')) {
    if (line.split('\x00') case [
      final ref,
      final id,
      final time,
      final summary,
    ]) {
      final match = subject.firstMatch(summary);
      stashes.add(
        IdeGitStash(
          ref: ref,
          id: id,
          date: DateTime.fromMillisecondsSinceEpoch(
            (int.tryParse(time) ?? 0) * 1000,
          ),
          message: match == null ? summary : match[2]!,
          branch: match?[1],
        ),
      );
    }
  }
  return stashes;
}

/// How Reset Current Branch to Here leaves the changes (`git reset`):
/// staged, in the working tree, gone, or kept where the commits do not
/// touch them.
enum IdeGitResetMode { soft, mixed, hard, keep }

/// A repository's status.
class IdeGitState {
  IdeGitState({
    required this.root,
    required this.head,
    required List<IdeGitResource> resources,
    List<String> ignored = const [],
    this.didHitLimit = false,
    p.Context? pathContext,
    this.operation,
  }) : resources = List.unmodifiable(resources),
       ignored = List.unmodifiable(ignored),
       pathContext = pathContext ?? p.context;

  /// The repository's top level.
  final String root;

  /// The merge, rebase, cherry-pick or revert under way, stopped for
  /// conflicts (or an edit); null for none.
  final IdeGitOperation? operation;

  /// How the host the repository is on spells its paths.
  final p.Context pathContext;
  final IdeGitHead head;

  /// Every group's resources, in status order.
  final List<IdeGitResource> resources;

  /// Ignored paths (absolute): files, and folders ignored as a whole.
  final List<String> ignored;

  /// Whether there were more changes than were read (VS Code's
  /// `didHitLimit`): [resources] are the first of them, and [ignored] may
  /// miss some.
  final bool didHitLimit;

  /// [group]'s resources, in status order (read once).
  List<IdeGitResource> group(IdeGitGroup group) => _groups[group.index];

  late final List<List<IdeGitResource>> _groups = () {
    final groups = [for (final _ in IdeGitGroup.values) <IdeGitResource>[]];
    for (final resource in resources) {
      groups[resource.group.index].add(resource);
    }
    return [
      for (final group in groups) List<IdeGitResource>.unmodifiable(group),
    ];
  }();

  /// `setCountBadge` with `git.countBadge: all`: every resource of every
  /// group.
  int get count => resources.length;

  late final IdeGitDecorations decorations = IdeGitDecorations._(this);
}

/// A file's or folder's decoration in the explorer and tabs.
class IdeGitDecoration {
  const IdeGitDecoration({
    required this.colorId,
    required this.tooltip,
    this.letter,
    this.strikeThrough = false,
  });

  /// "Contains emphasized items": a folder's dot.
  static const folderTooltip = IdeGitDecorations._folderTooltip;

  /// Its `gitDecoration.*` color's id (a `ThemeColor`); none for an
  /// extension's decoration without one.
  final String? colorId;
  final String tooltip;

  /// The badge: a status letter, `•` for a folder with changes, or none.
  final String? letter;
  final bool strikeThrough;

  /// [colorId] in the current color theme.
  Color? get color => switch (colorId) {
    final id? => themeColors.get(id),
    null => null,
  };

  /// [other]'s over this one where it has them, as `asDecoration` merges
  /// providers': the first color, the letters and tooltips joined.
  IdeGitDecoration merge(IdeGitDecoration? other) {
    if (other == null) return this;
    final letters = [?letter, ?other.letter];
    final dots = letters.where((l) => l == '•').length;
    return IdeGitDecoration(
      colorId: colorId ?? other.colorId,
      tooltip: {
        for (final t in [tooltip, other.tooltip])
          if (t.trim().isNotEmpty) t,
      }.join(' • '),
      // Two dots are one.
      letter: letters.isEmpty
          ? null
          : dots == letters.length
          ? '•'
          : letters.where((l) => l != '•').join(', '),
      strikeThrough: strikeThrough || other.strikeThrough,
    );
  }

  /// [tooltip] in [l10n]'s language.
  String localizedTooltip(AppLocalizations l10n) {
    if (tooltip == IdeGitDecorations._ignoredDecoration.tooltip) {
      return l10n.gitIgnoredInGit;
    }
    if (tooltip == IdeGitDecorations._folderTooltip) {
      return l10n.gitContainsEmphasizedItems;
    }
    for (final status in IdeGitStatus.values) {
      if (status.label == tooltip) return status.localizedLabel(l10n);
    }
    return tooltip;
  }
}

/// The decorations of a repository's paths: a changed file's letter and
/// color (the working tree's over the index's, merges over both), a dot in
/// the color of a folder's most important change, and the ignored color for
/// ignored paths and everything under them.
class IdeGitDecorations {
  IdeGitDecorations._(IdeGitState state) : _paths = state.pathContext {
    for (final group in [
      IdeGitGroup.staged,
      IdeGitGroup.workingTree,
      IdeGitGroup.merge,
    ]) {
      for (final resource in state.resources) {
        if (resource.group == group) _files[resource.path] = resource.status;
      }
    }
    final root = state.root;
    for (final MapEntry(key: path, value: status) in _files.entries) {
      if (!status.propagates || !ideGitIsWithin(root, path, _paths)) continue;
      var folder = ideGitDirname(path, _paths);
      while (true) {
        final current = _folders[folder];
        // A folder's is its folders' too: from here up, they have it.
        if (current != null && current.priority >= status.priority) break;
        _folders[folder] = status;
        // Up to the root, which is as long only when it is the root.
        if (folder.length <= root.length) break;
        folder = ideGitDirname(folder, _paths);
      }
    }
    for (final ignored in state.ignored) {
      _ignored.add(_paths.normalize(ignored));
    }
  }

  final p.Context _paths;

  final Map<String, IdeGitStatus> _files = {};
  final Map<String, IdeGitStatus> _folders = {};
  final Set<String> _ignored = {};

  static const _ignoredDecoration = IdeGitDecoration(
    colorId: IdeGitStatus.ignoredColorId,
    tooltip: 'Ignored in Git',
  );

  static const _folderTooltip = 'Contains emphasized items';

  bool _isIgnored(String path) {
    var current = path;
    while (true) {
      if (_ignored.contains(current)) return true;
      // Each row's walk, each build: without package:path's parsing.
      final parent = ideGitDirname(current, _paths);
      if (parent == current) return false;
      current = parent;
    }
  }

  /// Whether [path] is ignored, or in an ignored folder.
  bool ignores(String path) => _isIgnored(_paths.normalize(path));

  /// A file's decoration.
  IdeGitDecoration? file(String path) {
    final normalized = _paths.normalize(path);
    final status = _files[normalized];
    if (status != null) {
      return IdeGitDecoration(
        colorId: status.colorId,
        tooltip: status.label,
        letter: status.letter,
        strikeThrough: status.strikeThrough,
      );
    }
    return _isIgnored(normalized) ? _ignoredDecoration : null;
  }

  /// A folder's decoration: ignored, or a dot for the changes inside.
  IdeGitDecoration? folder(String path) {
    final normalized = _paths.normalize(path);
    if (_isIgnored(normalized)) return _ignoredDecoration;
    final status = _folders[normalized];
    if (status == null) return null;
    return IdeGitDecoration(
      colorId: status.colorId,
      tooltip: _folderTooltip,
      letter: '•',
    );
  }
}

/// [p.dirname] of a status's path (normalized, absolute), as [paths] (the
/// local ones by default) spell it: for POSIX's without package:path's
/// parsing, which its tens of thousands of paths, each walked up, would
/// make a frame's work.
String ideGitDirname(String path, [p.Context? paths]) {
  final context = paths ?? p.context;
  if (context.style == p.Style.posix && !path.endsWith('/')) {
    final slash = path.lastIndexOf('/');
    if (slash > 0) return path.substring(0, slash);
  }
  return context.dirname(path);
}

/// [p.basename] of a status's path, as [ideGitDirname].
String ideGitBasename(String path, [p.Context? paths]) {
  final context = paths ?? p.context;
  return context.style == p.Style.posix && !path.endsWith('/')
      ? path.substring(path.lastIndexOf('/') + 1)
      : context.basename(path);
}

/// [p.isWithin] for a status's paths under [root], as [ideGitDirname].
bool ideGitIsWithin(String root, String path, [p.Context? paths]) {
  final context = paths ?? p.context;
  if (context.style == p.Style.posix) {
    final prefix = root.endsWith('/') ? root : '$root/';
    if (path.length > prefix.length && path.startsWith(prefix)) return true;
  }
  return context.isWithin(root, path);
}

/// `git status -z --porcelain=v1 --branch` (with ignored entries) as
/// resources in groups, like `Repository.updateModelState`.
/// [truncated]: the output stops at a record's end, after which there were
/// more ([IdeGitState.didHitLimit]); a rename's record cut from its source
/// is left out.
IdeGitState parseGitStatus(
  String root,
  String output, {
  bool truncated = false,
  p.Context? pathContext,
  IdeGitOperation? operation,
}) {
  final paths = pathContext ?? p.context;
  var head = const IdeGitHead();
  final resources = <IdeGitResource>[];
  final ignored = <String>[];
  var offset = 0;
  String field() {
    final end = output.indexOf('\x00', offset);
    if (end < 0) throw const FormatException('Unterminated Git status record');
    final value = output.substring(offset, end);
    offset = end + 1;
    return value;
  }

  // Git's paths are relative, `/`-separated and normalized but for an
  // ignored folder's trailing slash: on POSIX, joined as they are.
  final posix = paths.style == p.Style.posix && paths.isAbsolute(root);
  final prefix = root.endsWith('/') ? root : '$root/';
  String absolute(String relative) {
    if (posix) {
      final end = relative.endsWith('/')
          ? relative.length - 1
          : relative.length;
      return end == 0
          ? paths.normalize(root)
          : prefix + relative.substring(0, end);
    }
    return paths.normalize(
      paths.join(root, paths.joinAll(relative.split('/'))),
    );
  }

  while (offset < output.length) {
    final record = field();
    if (record.startsWith('## ')) {
      head = _parseBranchLine(record.substring(3));
      continue;
    }
    if (record.length < 4 || record[2] != ' ') {
      throw const FormatException('Invalid Git status record');
    }
    final x = record[0];
    final y = record[1];
    final relative = record.substring(3);
    String? original;
    if (x == 'R' || x == 'C') {
      if (truncated && output.indexOf('\x00', offset) < 0) break;
      original = field();
    }
    final path = absolute(relative);
    final originalPath = original == null ? null : absolute(original);
    void add(IdeGitStatus status, IdeGitGroup group) => resources.add(
      IdeGitResource(
        path: path,
        status: status,
        group: group,
        originalPath: originalPath,
      ),
    );

    switch (x + y) {
      case '??':
        add(IdeGitStatus.untracked, IdeGitGroup.workingTree);
        continue;
      case '!!':
        ignored.add(path);
        continue;
      case 'DD':
        add(IdeGitStatus.bothDeleted, IdeGitGroup.merge);
        continue;
      case 'AU':
        add(IdeGitStatus.addedByUs, IdeGitGroup.merge);
        continue;
      case 'UD':
        add(IdeGitStatus.deletedByThem, IdeGitGroup.merge);
        continue;
      case 'UA':
        add(IdeGitStatus.addedByThem, IdeGitGroup.merge);
        continue;
      case 'DU':
        add(IdeGitStatus.deletedByUs, IdeGitGroup.merge);
        continue;
      case 'AA':
        add(IdeGitStatus.bothAdded, IdeGitGroup.merge);
        continue;
      case 'UU':
        add(IdeGitStatus.bothModified, IdeGitGroup.merge);
        continue;
    }
    switch (x) {
      case 'M':
        add(IdeGitStatus.indexModified, IdeGitGroup.staged);
      case 'A':
        add(IdeGitStatus.indexAdded, IdeGitGroup.staged);
      case 'D':
        add(IdeGitStatus.indexDeleted, IdeGitGroup.staged);
      case 'R':
        add(IdeGitStatus.indexRenamed, IdeGitGroup.staged);
      case 'C':
        add(IdeGitStatus.indexCopied, IdeGitGroup.staged);
    }
    switch (y) {
      case 'M':
        add(IdeGitStatus.modified, IdeGitGroup.workingTree);
      case 'D':
        add(IdeGitStatus.deleted, IdeGitGroup.workingTree);
      case 'A':
        add(IdeGitStatus.intentToAdd, IdeGitGroup.workingTree);
      case 'R':
        add(IdeGitStatus.intentToRename, IdeGitGroup.workingTree);
      case 'T':
        add(IdeGitStatus.typeChanged, IdeGitGroup.workingTree);
    }
  }
  return IdeGitState(
    root: root,
    head: head,
    resources: resources,
    ignored: ignored,
    didHitLimit: truncated,
    pathContext: paths,
    operation: operation,
  );
}

/// `main...origin/main [ahead 1, behind 2]`, `No commits yet on main`,
/// `HEAD (no branch)`.
IdeGitHead _parseBranchLine(String line) {
  const unborn = 'No commits yet on ';
  const initial = 'Initial commit on ';
  for (final prefix in [unborn, initial]) {
    if (line.startsWith(prefix)) {
      // With its upstream too, when it has one and it still exists
      // (`main...origin/main`).
      final head = _parseBranchLine(line.substring(prefix.length));
      return IdeGitHead(
        branch: head.branch,
        upstream: head.upstream,
        ahead: head.ahead,
        behind: head.behind,
        unborn: true,
      );
    }
  }
  if (line.startsWith('HEAD (no branch)')) return const IdeGitHead();
  var rest = line;
  var ahead = 0;
  var behind = 0;
  var gone = false;
  final bracket = rest.indexOf(' [');
  if (bracket >= 0 && rest.endsWith(']')) {
    final counts = rest.substring(bracket + 2, rest.length - 1);
    if (counts.trim() == 'gone') gone = true;
    for (final part in counts.split(', ')) {
      if (part.startsWith('ahead ')) {
        ahead = int.tryParse(part.substring(6)) ?? 0;
      }
      if (part.startsWith('behind ')) {
        behind = int.tryParse(part.substring(7)) ?? 0;
      }
    }
    rest = rest.substring(0, bracket);
  }
  final dots = rest.indexOf('...');
  return dots < 0
      ? IdeGitHead(branch: rest)
      : IdeGitHead(
          branch: rest.substring(0, dots),
          upstream: gone ? null : rest.substring(dots + 3),
          ahead: ahead,
          behind: behind,
        );
}

/// What a reference is, for its icon.
enum IdeGitRefKind { head, branch, remote, tag }

/// A branch, remote branch or tag pointing at a commit; as `git
/// for-each-ref` lists it ([parseGitRefs]), with that commit.
class IdeGitRef {
  const IdeGitRef(
    this.id,
    this.name,
    this.kind, {
    this.remote,
    this.commit,
    this.details,
    this.ahead,
    this.behind,
    this.upstream,
  });

  /// `refs/heads/main`.
  final String id;

  /// `main`; `origin/main` for a remote branch.
  final String name;
  final IdeGitRefKind kind;

  /// A remote branch's remote: `origin`.
  final String? remote;

  /// The commit it points at (a tag's commit, not the tag).
  final String? commit;

  /// Its commit's subject, author and date (upstream `commitDetails`).
  final ({String subject, String author, DateTime date})? details;

  /// How far a branch is ahead of and behind its upstream; null when it has
  /// none or is level with it.
  final int? ahead;
  final int? behind;

  /// A branch's upstream: `origin/main`; null when it has none or the
  /// remote branch is gone.
  final String? upstream;
}

/// The `git for-each-ref` format [parseGitRefs] reads (upstream
/// `REFS_WITH_DETAILS_FORMAT` and the upstream's tracking). The dates are
/// `raw` (`<seconds> <zone>`), not upstream's `unix`, which Gits before 2.9
/// do not know (#311).
const ideGitRefsFormat =
    '%(refname)%00%(objectname)%00%(*objectname)%00%(parent)%00%(*parent)'
    '%00%(authorname)%00%(*authorname)%00%(committerdate:raw)'
    '%00%(*committerdate:raw)%00%(subject)%00%(*subject)%00%(upstream:track)'
    '%00%(upstream:short)';

final _gitRefStatusRegex = RegExp(
  r'\[(?:ahead ([0-9]+))?[,\s]*(?:behind ([0-9]+))?]|\[gone]',
);

bool _isSha1Hex(String value) {
  if (value.length != 40) return false;
  for (var i = 0; i < 40; i++) {
    final c = value.codeUnitAt(i);
    final hex = (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66);
    if (!hex) return false;
  }
  return true;
}

/// Parses `git for-each-ref --format=<ideGitRefsFormat>` (upstream
/// `parseRefs`): the local branches, remote branches and tags, an annotated
/// tag's details its commit's.
List<IdeGitRef> parseGitRefs(String output) {
  final refs = <IdeGitRef>[];
  var start = 0;
  final length = output.length;
  while (start < length) {
    var end = output.indexOf('\n', start);
    if (end < 0) end = length;
    var lineEnd = end;
    if (lineEnd > start && output.codeUnitAt(lineEnd - 1) == 0x0D) {
      lineEnd--;
    }
    final line = output.substring(start, lineEnd);
    start = end + 1;
    if (!line.startsWith('refs/')) continue;

    final nul1 = line.indexOf('\x00');
    if (nul1 < 0) continue;
    final ref = line.substring(0, nul1);
    final nul2 = line.indexOf('\x00', nul1 + 1);
    if (nul2 < 0) continue;
    final commit = line.substring(nul1 + 1, nul2);
    if (!_isSha1Hex(commit)) continue;

    final nul3 = line.indexOf('\x00', nul2 + 1);
    final tagField = nul3 < 0
        ? line.substring(nul2 + 1)
        : line.substring(nul2 + 1, nul3);
    String? tagCommit;
    if (tagField.isNotEmpty) {
      if (!_isSha1Hex(tagField)) continue;
      tagCommit = tagField;
    }

    final details = nul3 < 0
        ? const <String>[]
        : line.substring(nul3 + 1).split('\x00');
    String field(int index) => index < details.length ? details[index] : '';
    String either(int tagged, int own) =>
        field(tagged).isNotEmpty ? field(tagged) : field(own);
    final parents = either(1, 0);
    final author = either(3, 2);
    final date = either(5, 4);
    final subject = either(7, 6);
    final status = field(8);
    final upstream = field(9);
    final gone = status.trim() == '[gone]';
    final commitDetails =
        parents.isNotEmpty &&
            subject.isNotEmpty &&
            author.isNotEmpty &&
            date.isNotEmpty
        ? (
            subject: subject,
            author: author,
            date: DateTime.fromMillisecondsSinceEpoch(
              (int.tryParse(date.split(' ').first) ?? 0) * 1000,
            ),
          )
        : null;
    if (ref.startsWith('refs/heads/')) {
      final name = ref.substring('refs/heads/'.length);
      if (name.isEmpty || name.contains(' ')) continue;
      final track = status.isEmpty
          ? null
          : _gitRefStatusRegex.firstMatch(status);
      refs.add(
        IdeGitRef(
          ref,
          name,
          IdeGitRefKind.branch,
          commit: commit,
          details: commitDetails,
          ahead: gone || status.isEmpty
              ? null
              : int.tryParse(track?[1] ?? '') ?? 0,
          behind: gone || status.isEmpty
              ? null
              : int.tryParse(track?[2] ?? '') ?? 0,
          upstream: gone || upstream.isEmpty ? null : upstream,
        ),
      );
    } else if (ref.startsWith('refs/remotes/')) {
      final rest = ref.substring('refs/remotes/'.length);
      final slash = rest.indexOf('/');
      if (slash <= 0 || slash + 1 >= rest.length) continue;
      final remote = rest.substring(0, slash);
      final branch = rest.substring(slash + 1);
      if (branch.contains(' ')) continue;
      refs.add(
        IdeGitRef(
          ref,
          '$remote/$branch',
          IdeGitRefKind.remote,
          remote: remote,
          commit: commit,
          details: commitDetails,
        ),
      );
    } else if (ref.startsWith('refs/tags/')) {
      final name = ref.substring('refs/tags/'.length);
      if (name.isEmpty || name.contains(' ')) continue;
      refs.add(
        IdeGitRef(
          ref,
          name,
          IdeGitRefKind.tag,
          commit: tagCommit ?? commit,
          details: commitDetails,
        ),
      );
    }
  }
  return refs;
}

/// One commit of `git log`.
class IdeGitCommit {
  const IdeGitCommit({
    required this.id,
    required this.parentIds,
    required this.subject,
    required this.message,
    required this.author,
    required this.authorEmail,
    required this.date,
    this.references = const [],
  });

  final String id;
  final List<String> parentIds;
  final String subject;
  final String message;
  final String author;
  final String authorEmail;
  final DateTime date;
  final List<IdeGitRef> references;

  String get shortId => id.length > 7 ? id.substring(0, 7) : id;
}

/// The `git log` format [parseGitLog] reads: fields split by U+001F,
/// commits ended by U+001E.
const ideGitLogFormat = '%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%B%x1e';

/// Parses `git log --decorate=full --format=<ideGitLogFormat>`.
List<IdeGitCommit> parseGitLog(String output) {
  final commits = <IdeGitCommit>[];
  for (var record in output.split('\x1e')) {
    record = record.replaceFirst(RegExp(r'^\s+'), '');
    if (record.isEmpty) continue;
    final fields = record.split('\x1f');
    if (fields.length < 7) throw const FormatException('Invalid Git log');
    final message = fields.sublist(6).join('\x1f').trimRight();
    final newline = message.indexOf('\n');
    commits.add(
      IdeGitCommit(
        id: fields[0],
        parentIds: fields[1].isEmpty ? const [] : fields[1].split(' '),
        author: fields[2],
        authorEmail: fields[3],
        date: DateTime.fromMillisecondsSinceEpoch(
          (int.tryParse(fields[4]) ?? 0) * 1000,
        ),
        references: _parseRefs(fields[5]),
        subject: newline < 0 ? message : message.substring(0, newline),
        message: message,
      ),
    );
  }
  return commits;
}

/// Which commits the log shows: [text] in their messages (terms split by
/// `|`, any of them, case ignored), by [author], since [since]; those that
/// changed [paths] (files or folders), or [lines] of a file.
class IdeGitLogFilter {
  const IdeGitLogFilter({
    this.text = '',
    this.author,
    this.since,
    this.paths = const [],
    this.lines,
  });

  final String text;
  final String? author;
  final DateTime? since;

  /// Absolute paths; the commits that changed any of them.
  final List<String> paths;

  /// A file's lines, from 1 (`git log -L`): the commits that changed
  /// them, [paths] aside.
  final IdeGitLogLines? lines;

  /// The message's terms.
  List<String> get terms => [
    for (final term in text.split('|'))
      if (term.trim().isNotEmpty) term.trim(),
  ];

  /// Whether some commits are left out such that the lanes do not join
  /// up; by [paths] they do (Git rewrites the parents past the others).
  bool get narrowed =>
      terms.isNotEmpty || author != null || since != null || lines != null;

  /// Whether some commits are left out.
  bool get filtered => narrowed || paths.isNotEmpty;

  /// `git log`'s options for it but the paths and lines.
  List<String> get arguments {
    String two(int value) => value.toString().padLeft(2, '0');
    return [
      if (terms.isNotEmpty || author != null) ...['-i', '--fixed-strings'],
      for (final term in terms) '--grep=$term',
      if (author case final author?) '--author=$author',
      if (since case final since?)
        '--since=${since.year}-${two(since.month)}-${two(since.day)} '
            '${two(since.hour)}:${two(since.minute)}:${two(since.second)}',
      if (paths.isNotEmpty && lines == null) '--parents',
    ];
  }

  IdeGitLogFilter copyWith({
    String? text,
    String? Function()? author,
    DateTime? Function()? since,
    List<String>? paths,
    IdeGitLogLines? Function()? lines,
  }) => IdeGitLogFilter(
    text: text ?? this.text,
    author: author == null ? this.author : author(),
    since: since == null ? this.since : since(),
    paths: paths ?? this.paths,
    lines: lines == null ? this.lines : lines(),
  );

  @override
  bool operator ==(Object other) =>
      other is IdeGitLogFilter &&
      other.text == text &&
      other.author == author &&
      other.since == since &&
      other.lines == lines &&
      other.paths.length == paths.length &&
      Iterable<int>.generate(paths.length)
          .every((index) => other.paths[index] == paths[index]);

  @override
  int get hashCode =>
      Object.hash(text, author, since, lines, Object.hashAll(paths));
}

/// Lines [start] to [end] (from 1) of the file at [path].
typedef IdeGitLogLines = ({String path, int start, int end});

/// Parses `git show --numstat -z`: each file's added and deleted lines, by
/// its path (the new one of a rename) as [resolve] makes it of Git's; null
/// counts for a binary file.
Map<String, ({int? added, int? deleted})> parseGitNumstat(
  String output,
  String Function(String relative) resolve,
) {
  final stats = <String, ({int? added, int? deleted})>{};
  final fields = output.split('\x00');
  for (var i = 0; i < fields.length; i++) {
    final field = fields[i].replaceFirst(RegExp(r'^\s+'), '');
    final parts = field.split('\t');
    if (parts.length < 3) continue;
    final counts = (
      added: int.tryParse(parts[0]),
      deleted: int.tryParse(parts[1]),
    );
    if (parts[2].isNotEmpty) {
      stats[resolve(parts[2])] = counts;
    } else if (i + 2 < fields.length) {
      // A rename or copy: its old path, then its new one.
      stats[resolve(fields[i + 2])] = counts;
      i += 2;
    }
  }
  return stats;
}

/// `_resolveHistoryItemRefs`: HEAD's branch first, then the rest in
/// VS Code's order (branches, remotes, tags).
List<IdeGitRef> _parseRefs(String decorations) {
  final refs = <IdeGitRef>[];
  if (decorations.trim().isEmpty) return refs;
  for (final ref in decorations.split(', ')) {
    if (ref == 'refs/remotes/origin/HEAD') continue;
    if (ref.startsWith('HEAD -> refs/heads/')) {
      refs.add(
        IdeGitRef(
          ref.substring('HEAD -> '.length),
          ref.substring('HEAD -> refs/heads/'.length),
          IdeGitRefKind.head,
        ),
      );
    } else if (ref.startsWith('refs/heads/')) {
      refs.add(
        IdeGitRef(
          ref,
          ref.substring('refs/heads/'.length),
          IdeGitRefKind.branch,
        ),
      );
    } else if (ref.startsWith('refs/remotes/')) {
      refs.add(
        IdeGitRef(
          ref,
          ref.substring('refs/remotes/'.length),
          IdeGitRefKind.remote,
        ),
      );
    } else if (ref.startsWith('tag: refs/tags/')) {
      refs.add(
        IdeGitRef(
          ref.substring('tag: '.length),
          ref.substring('tag: refs/tags/'.length),
          IdeGitRefKind.tag,
        ),
      );
    }
  }
  refs.sort((a, b) => a.kind.index - b.kind.index);
  return refs;
}

/// The commit `git blame` gives the working tree's lines no commit has.
const ideGitUncommittedHash = '0000000000000000000000000000000000000000';

/// A commit's lines in a file's `git blame` (`BlameInformation`).
class IdeGitBlameInformation {
  IdeGitBlameInformation({
    required this.hash,
    required this.ranges,
    this.subject,
    this.authorName,
    this.authorEmail,
    this.authorDate,
  });

  final String hash;
  final String? subject;
  final String? authorName;
  final String? authorEmail;
  final DateTime? authorDate;

  /// One-based, the end included.
  final List<({int startLineNumber, int endLineNumber})> ranges;

  /// Lines not committed yet ([ideGitUncommittedHash]).
  bool get uncommitted => hash == ideGitUncommittedHash;
}

/// Parses `git blame --incremental` (`parseGitBlame`): a commit's
/// properties come with its first range only.
List<IdeGitBlameInformation> parseGitBlame(String data) {
  final commitRegex = RegExp('^[0-9a-f]{40}');
  final blameInformation = <String, IdeGitBlameInformation>{};

  String? commitHash;
  String? authorName;
  String? authorEmail;
  DateTime? authorTime;
  String? message;
  int? startLineNumber;
  int? endLineNumber;

  for (final line in data.split(RegExp(r'\r?\n'))) {
    // Commit
    if (commitHash == null && commitRegex.hasMatch(line)) {
      final segments = line.split(' ');
      commitHash = line.substring(0, 40);
      final start = segments.length > 3 ? int.tryParse(segments[2]) : null;
      final count = segments.length > 3 ? int.tryParse(segments[3]) : null;
      startLineNumber = start;
      endLineNumber = start == null || count == null ? null : start + count - 1;
    }
    if (commitHash == null) continue;

    // Commit properties
    if (line.startsWith('author ')) {
      authorName = line.substring('author '.length);
    } else if (line.startsWith('author-mail ')) {
      final mail = line.substring('author-mail '.length);
      authorEmail = mail.startsWith('<') && mail.endsWith('>')
          ? mail.substring(1, mail.length - 1)
          : mail;
    } else if (line.startsWith('author-time ')) {
      final seconds = int.tryParse(line.substring('author-time '.length));
      authorTime = seconds == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    } else if (line.startsWith('summary ')) {
      message = line.substring('summary '.length);
    }

    // Commit end
    if (startLineNumber != null &&
        startLineNumber > 0 &&
        endLineNumber != null &&
        endLineNumber >= startLineNumber &&
        line.startsWith('filename ')) {
      final range = (
        startLineNumber: startLineNumber,
        endLineNumber: endLineNumber,
      );
      if (blameInformation[commitHash] case final existing?) {
        existing.ranges.add(range);
      } else {
        blameInformation[commitHash] = IdeGitBlameInformation(
          hash: commitHash,
          authorName: authorName,
          authorEmail: authorEmail,
          authorDate: authorTime,
          subject: message,
          ranges: [range],
        );
      }
      commitHash = authorName = authorEmail = message = null;
      authorTime = null;
      startLineNumber = endLineNumber = null;
    }
  }

  return blameInformation.values.toList();
}

/// The graph's color ids (`ColorIdentifier`s), resolved when drawn.
abstract final class IdeGraphColors {
  static const ref = 'scmGraph.historyItemRefColor';
  static const remoteRef = 'scmGraph.historyItemRemoteRefColor';
  static const baseRef = 'scmGraph.historyItemBaseRefColor';

  /// `colorRegistry`: `scmGraph.foreground1` to `5`, taken in turn by other
  /// lanes.
  static const lanes = [
    'scmGraph.foreground1',
    'scmGraph.foreground2',
    'scmGraph.foreground3',
    'scmGraph.foreground4',
    'scmGraph.foreground5',
  ];
}

/// A lane going through a row: the commit it leads to and its color's id.
class IdeGraphLane {
  const IdeGraphLane(this.id, this.color);

  final String id;
  final String color;

  @override
  bool operator ==(Object other) =>
      other is IdeGraphLane && other.id == id && other.color == color;

  @override
  int get hashCode => Object.hash(id, color);

  @override
  String toString() => 'IdeGraphLane($id, $color)';
}

/// `ISCMHistoryItemViewModel['kind']`.
enum IdeGraphRowKind { head, node, incomingChanges, outgoingChanges }

/// A commit's row of the graph: the lanes coming in from above and going
/// out below.
class IdeGraphRow {
  const IdeGraphRow({
    required this.commit,
    required this.kind,
    required this.inputLanes,
    required this.outputLanes,
    this.referenceColors = const {},
  });

  final IdeGitCommit commit;
  final IdeGraphRowKind kind;
  final List<IdeGraphLane> inputLanes;
  final List<IdeGraphLane> outputLanes;

  /// The color ids of [IdeGitCommit.references] that have one, by ref id.
  final Map<String, String> referenceColors;

  /// `getHistoryItemIndex`: the lane of the commit's circle.
  int get circleIndex {
    final index = inputLanes.indexWhere((lane) => lane.id == commit.id);
    return index < 0 ? inputLanes.length : index;
  }

  /// The circle's color id: its lane's below, else above, else the ref
  /// color.
  String get circleColor {
    final index = circleIndex;
    if (index < outputLanes.length) return outputLanes[index].color;
    if (index < inputLanes.length) return inputLanes[index].color;
    return IdeGraphColors.ref;
  }
}

/// Synthetic commit ids of the incoming and outgoing changes rows.
const ideIncomingChangesId = 'scm-graph-incoming-changes';
const ideOutgoingChangesId = 'scm-graph-outgoing-changes';

/// `toISCMHistoryItemViewModelArray`: lays [commits] (newest first, in
/// topological order) out in lanes. [headRef] (`refs/heads/main`), its
/// [remoteRef] and [baseRef] get the ref colors; other lanes take the graph
/// colors in turn. With [mergeBase], rows for the incoming and outgoing
/// changes are added as VS Code adds them.
List<IdeGraphRow> ideGraphRows(
  List<IdeGitCommit> commits, {
  String? headRef,
  String? headRevision,
  String? remoteRef,
  String? remoteRevision,
  String? baseRef,
  String? mergeBase,
  String? remoteName,
  String? headName,
}) {
  final colorMap = <String, String>{
    ?headRef: IdeGraphColors.ref,
    ?remoteRef: IdeGraphColors.remoteRef,
    ?baseRef: IdeGraphColors.baseRef,
  };
  String? labelColor(IdeGitCommit commit) {
    if (commit.id == ideIncomingChangesId) return IdeGraphColors.remoteRef;
    if (commit.id == ideOutgoingChangesId) return IdeGraphColors.ref;
    for (final ref in commit.references) {
      final color = colorMap[ref.id];
      if (color != null) return color;
    }
    return null;
  }

  var colorIndex = -1;
  final rows = <IdeGraphRow>[];
  for (final commit in commits) {
    final kind = commit.id == headRevision
        ? IdeGraphRowKind.head
        : IdeGraphRowKind.node;
    final input = rows.isEmpty
        ? <IdeGraphLane>[]
        : List<IdeGraphLane>.of(rows.last.outputLanes);
    final output = <IdeGraphLane>[];
    var firstParentAdded = false;
    if (commit.parentIds.isNotEmpty) {
      for (final lane in input) {
        if (lane.id == commit.id) {
          if (!firstParentAdded) {
            output.add(
              IdeGraphLane(
                commit.parentIds.first,
                labelColor(commit) ?? lane.color,
              ),
            );
            firstParentAdded = true;
          }
          continue;
        }
        output.add(lane);
      }
    }
    for (var i = firstParentAdded ? 1 : 0; i < commit.parentIds.length; i++) {
      String? color;
      if (i == 0) {
        color = labelColor(commit);
      } else {
        final parent = commits.where((c) => c.id == commit.parentIds[i]);
        color = parent.isEmpty ? null : labelColor(parent.first);
      }
      if (color == null) {
        colorIndex = (colorIndex + 1) % IdeGraphColors.lanes.length;
        color = IdeGraphColors.lanes[colorIndex];
      }
      output.add(IdeGraphLane(commit.parentIds[i], color));
    }
    final circleIndex = () {
      final index = input.indexWhere((lane) => lane.id == commit.id);
      return index < 0 ? input.length : index;
    }();
    final referenceColors = <String, String>{};
    for (final ref in commit.references) {
      final color = colorMap[ref.id];
      if (color != null) {
        referenceColors[ref.id] = color;
      } else if (ref.kind == IdeGitRefKind.head) {
        // `colorMap.has(ref.id)` with no color: the circle's.
        referenceColors[ref.id] = circleIndex < output.length
            ? output[circleIndex].color
            : circleIndex < input.length
            ? input[circleIndex].color
            : IdeGraphColors.ref;
      }
    }
    rows.add(
      IdeGraphRow(
        commit: commit,
        kind: kind,
        inputLanes: input,
        outputLanes: output,
        referenceColors: referenceColors,
      ),
    );
  }
  _addIncomingOutgoing(
    rows,
    headRevision: headRevision,
    remoteRevision: remoteRevision,
    mergeBase: mergeBase,
    remoteName: remoteName,
    headName: headName,
  );
  return rows;
}

/// `addIncomingOutgoingChangesHistoryItems`.
void _addIncomingOutgoing(
  List<IdeGraphRow> rows, {
  String? headRevision,
  String? remoteRevision,
  String? mergeBase,
  String? remoteName,
  String? headName,
}) {
  if (headRevision == remoteRevision || mergeBase == null || rows.isEmpty) {
    return;
  }
  IdeGitCommit synthetic(
    String id,
    String parent,
    String subject,
    String? by,
  ) => IdeGitCommit(
    id: id,
    parentIds: [parent],
    subject: subject,
    message: '',
    author: by ?? '',
    authorEmail: '',
    date: DateTime.fromMillisecondsSinceEpoch(0),
  );

  // Incoming changes: between the lanes that lead to the merge base.
  if (remoteRevision != null && remoteRevision != mergeBase) {
    final before = rows.lastIndexWhere(
      (row) => row.outputLanes.any((lane) => lane.id == mergeBase),
    );
    final after = rows.indexWhere((row) => row.commit.id == mergeBase);
    if (before >= 0 && after >= 0) {
      final merged =
          rows[before].commit.parentIds.length == 2 &&
          rows[before].commit.parentIds.contains(mergeBase);
      if (!merged) {
        List<IdeGraphLane> redirect(List<IdeGraphLane> lanes) => [
          for (final lane in lanes)
            lane.id == mergeBase && lane.color == IdeGraphColors.remoteRef
                ? IdeGraphLane(ideIncomingChangesId, lane.color)
                : lane,
        ];
        final previous = rows[before];
        rows[before] = IdeGraphRow(
          commit: previous.commit,
          kind: previous.kind,
          inputLanes: redirect(previous.inputLanes),
          outputLanes: redirect(previous.outputLanes),
          referenceColors: previous.referenceColors,
        );
        rows.insert(
          after,
          IdeGraphRow(
            commit: synthetic(
              ideIncomingChangesId,
              mergeBase,
              'Incoming Changes',
              remoteName,
            ),
            kind: IdeGraphRowKind.incomingChanges,
            inputLanes: List.of(rows[before].outputLanes),
            outputLanes: List.of(rows[after].inputLanes),
          ),
        );
      }
    }
  }

  // Outgoing changes: above HEAD, on a lane of its own.
  if (headRevision != null && headRevision != mergeBase) {
    final index = rows.indexWhere(
      (row) =>
          row.kind == IdeGraphRowKind.head && row.commit.id == headRevision,
    );
    if (index >= 0) {
      final input = List<IdeGraphLane>.of(rows[index].inputLanes);
      rows.insert(
        index,
        IdeGraphRow(
          commit: synthetic(
            ideOutgoingChangesId,
            headRevision,
            'Outgoing Changes',
            headName,
          ),
          kind: IdeGraphRowKind.outgoingChanges,
          inputLanes: input,
          outputLanes: [
            ...input,
            IdeGraphLane(headRevision, IdeGraphColors.ref),
          ],
        ),
      );
      final head = rows[index + 1];
      rows[index + 1] = IdeGraphRow(
        commit: head.commit,
        kind: head.kind,
        inputLanes: [
          ...head.inputLanes,
          IdeGraphLane(headRevision, IdeGraphColors.ref),
        ],
        outputLanes: head.outputLanes,
        referenceColors: head.referenceColors,
      );
    }
  }
}

/// One of a repository's working trees (`git worktree list`): where it is,
/// the commit it is at, the branch checked out there (none when detached),
/// and whether it is the repository's own, its first ([main]).
class IdeGitWorktree {
  const IdeGitWorktree({
    required this.path,
    this.head,
    this.branch,
    this.main = false,
    this.bare = false,
    this.locked = false,
    this.prunable = false,
  });

  final String path;
  final String? head;

  /// The branch's short name (`feat/x`); null when detached.
  final String? branch;
  final bool main;
  final bool bare;
  final bool locked;

  /// Gone from the disk: `git worktree prune` would forget it.
  final bool prunable;

  @override
  bool operator ==(Object other) =>
      other is IdeGitWorktree &&
      other.path == path &&
      other.head == head &&
      other.branch == branch &&
      other.main == main &&
      other.bare == bare &&
      other.locked == locked &&
      other.prunable == prunable;

  @override
  int get hashCode =>
      Object.hash(path, head, branch, main, bare, locked, prunable);

  @override
  String toString() => 'IdeGitWorktree($path, ${branch ?? head})';
}

/// `git worktree list --porcelain`: a record of `key value` lines each,
/// a blank line between; the first the repository's own. [normalize]
/// spells each path as the host does.
List<IdeGitWorktree> parseGitWorktrees(
  String output, {
  String Function(String path)? normalize,
}) {
  final worktrees = <IdeGitWorktree>[];
  for (final record in output.replaceAll('\r\n', '\n').split('\n\n')) {
    String? path;
    String? head;
    String? branch;
    var bare = false;
    var locked = false;
    var prunable = false;
    for (final line in record.split('\n')) {
      final space = line.indexOf(' ');
      final key = space < 0 ? line : line.substring(0, space);
      final value = space < 0 ? '' : line.substring(space + 1);
      switch (key) {
        case 'worktree':
          path = value;
        case 'HEAD':
          head = value;
        case 'branch':
          branch = value.startsWith('refs/heads/')
              ? value.substring('refs/heads/'.length)
              : value;
        case 'bare':
          bare = true;
        case 'locked':
          locked = true;
        case 'prunable':
          prunable = true;
      }
    }
    if (path == null || path.isEmpty) continue;
    worktrees.add(
      IdeGitWorktree(
        path: normalize?.call(path) ?? path,
        head: head,
        branch: branch,
        main: worktrees.isEmpty,
        bare: bare,
        locked: locked,
        prunable: prunable,
      ),
    );
  }
  return worktrees;
}

/// The worktree of [worktrees] that has [path] (itself, or a file under
/// it): the innermost, as one may be inside another's folder; null for
/// none.
IdeGitWorktree? ideWorktreeOf(
  String path,
  List<IdeGitWorktree> worktrees,
  p.Context paths,
) {
  IdeGitWorktree? found;
  for (final worktree in worktrees) {
    if (worktree.bare) continue;
    if (!paths.equals(worktree.path, path) &&
        !paths.isWithin(worktree.path, path)) {
      continue;
    }
    if (found == null || worktree.path.length > found.path.length) {
      found = worktree;
    }
  }
  return found;
}

/// A branch not deleted for its commits merged nowhere else (`git branch
/// -d`'s "not fully merged"): deleted only once confirmed.
class IdeGitNotMergedException implements Exception {
  const IdeGitNotMergedException(this.branch);

  final String branch;

  @override
  String toString() => 'The branch $branch is not fully merged.';
}

/// An operation Git stopped in the middle of, by the pseudo-ref it leaves
/// ([ref]): JetBrains IDEs' banner over the changes offers to go on with it
/// or abort it.
enum IdeGitOperation {
  merge('MERGE_HEAD', 'merge'),
  rebase('REBASE_HEAD', 'rebase'),
  cherryPick('CHERRY_PICK_HEAD', 'cherry-pick'),
  revert('REVERT_HEAD', 'revert');

  const IdeGitOperation(this.ref, this.command);

  /// The pseudo-ref it leaves while under way.
  final String ref;

  /// The Git command that continues, aborts or skips it.
  final String command;

  /// Whether a commit of it can be skipped (`--skip`): a merge's cannot.
  bool get skips => this != merge;
}
