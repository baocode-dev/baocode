import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../base/smooth_scroll.dart';
import '../../ide/git/git_model.dart';
import '../../ide/git/scm_tree.dart';
import '../../ide/ide_hover.dart';
import '../../ide/ide_list.dart';
import '../../ide/ide_menu.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/material_file_icons.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../chat_models.dart';

/// The files an agent changed, as the Source Control view's tree shows a
/// group's changes (see scm_tree.dart): by folder, a chain of folders
/// with nothing else in them in one row, folders first, with each file's
/// status letter and its lines added and removed. Hovered, a file or a
/// folder offers Undo and Keep; a click opens the file's changes.
///
/// At most [maxRows] rows show, or as many as [height] holds; the rest
/// scroll, built as they come into view.
class ChangeTree extends StatefulWidget {
  const ChangeTree({
    super.key,
    required this.root,
    required this.changes,
    this.paths,
    this.maxRows = defaultMaxRows,
    this.height,
    this.onOpen,
    this.onKeep,
    this.onUndo,
    this.fileActions,
  });

  /// The project's directory: the tree's top.
  final String root;
  final List<FileChange> changes;

  /// How [root] and [changes]' paths are spelled (a remote project's
  /// host's way); this machine's when null.
  final p.Context? paths;
  final int maxRows;

  /// How high it is, as dragged (see [maxHeight]); null for [maxRows]
  /// rows.
  final double? height;

  final ValueChanged<FileChange>? onOpen;
  final ValueChanged<List<FileChange>>? onKeep;

  /// Null when files cannot be undone one by one.
  final ValueChanged<List<FileChange>>? onUndo;

  /// What else a file's menu offers, after opening its changes: the ways
  /// to open it, its path.
  final List<List<IdeMenuEntry>> Function(FileChange file)? fileActions;

  static const defaultMaxRows = 7;

  /// The highest it goes for [rows] rows: all of them, within 0.6 of the
  /// window's height.
  static double maxHeight(BuildContext context, int rows) => math.max(
    IdeListColors.rowHeight,
    math.min(
      rows * IdeListColors.rowHeight,
      MediaQuery.sizeOf(context).height * 0.6,
    ),
  );

  /// How many rows [changes] take under [root], every folder open.
  static int rowCount(
    String root,
    List<FileChange> changes, {
    p.Context? paths,
  }) {
    if (changes.isEmpty) return 0;
    var count = 0;
    void add(List<IdeScmTreeNode> nodes) {
      for (final node in nodes) {
        count++;
        if (node is IdeScmTreeFolder) add(node.children);
      }
    }

    add(
      ideScmTree(root, [
        for (final change in changes)
          IdeGitResource(
            path: change.path,
            status: IdeGitStatus.modified,
            group: IdeGitGroup.workingTree,
          ),
      ], paths: paths),
    );
    return count;
  }

  @override
  State<ChangeTree> createState() => ChangeTreeState();
}

sealed class _Row {
  const _Row(this.depth);

  final int depth;
}

final class _FolderRow extends _Row {
  const _FolderRow(this.folder, super.depth, this.changes);

  final IdeScmTreeFolder folder;
  final List<FileChange> changes;
}

final class _FileRow extends _Row {
  const _FileRow(this.change, this.status, super.depth);

  final FileChange change;
  final IdeGitStatus status;
}

class ChangeTreeState extends State<ChangeTree> {
  /// The rows it shows now, closed folders' files left out.
  int get rowCount => _rows.length;

  /// How high [maxRows] rows of them are.
  double get defaultHeight =>
      math.min(_rows.length, widget.maxRows) * IdeListColors.rowHeight;

  /// The folders closed, by path.
  final Set<String> _collapsed = {};
  List<_Row> _rows = const [];
  final _scroll = SmoothScrollController();

  @override
  void initState() {
    super.initState();
    _layOut();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ChangeTree oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.changes, widget.changes) ||
        oldWidget.root != widget.root ||
        oldWidget.paths != widget.paths) {
      _layOut();
    }
  }

  /// The letter and color the Source Control view would give it.
  static IdeGitStatus _status(FileChange change) => change.conflict
      ? IdeGitStatus.bothModified
      : switch (change.kind) {
          FileChangeKind.added => IdeGitStatus.indexAdded,
          FileChangeKind.modified => IdeGitStatus.modified,
          FileChangeKind.deleted => IdeGitStatus.deleted,
        };

  p.Context get _paths => widget.paths ?? p.context;

  void _layOut() {
    final byPath = {for (final change in widget.changes) change.path: change};
    final rows = <_Row>[];
    void add(List<IdeScmTreeNode> nodes, int depth) {
      for (final node in nodes) {
        switch (node) {
          case IdeScmTreeFolder():
            rows.add(
              _FolderRow(node, depth, [
                for (final resource in node.resources) byPath[resource.path]!,
              ]),
            );
            if (!_collapsed.contains(node.path)) add(node.children, depth + 1);
          case IdeScmTreeFile(:final resource):
            rows.add(_FileRow(byPath[resource.path]!, resource.status, depth));
        }
      }
    }

    add(
      ideScmTree(widget.root, [
        for (final change in widget.changes)
          IdeGitResource(
            path: change.path,
            status: _status(change),
            group: IdeGitGroup.workingTree,
          ),
      ], paths: widget.paths),
      1,
    );
    _rows = rows;
  }

  void _toggle(String folder) => setState(() {
    if (!_collapsed.remove(folder)) _collapsed.add(folder);
    _layOut();
  });

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    if (rows.isEmpty) return const SizedBox.shrink();

    final styled = ThemeSurfaceStyle.current != null;
    final rowHeight = IdeListColors.rowHeight;
    return SizedBox(
      height: (widget.height ?? defaultHeight).clamp(
        rowHeight,
        ChangeTree.maxHeight(context, rows.length),
      ),
      child: ListView.builder(
        controller: _scroll,
        padding: styled
            ? const EdgeInsets.symmetric(horizontal: 2)
            : EdgeInsets.zero,
        itemExtent: rowHeight,
        itemCount: rows.length,
        itemBuilder: (context, index) => switch (rows[index]) {
          final _FolderRow row => _folderRow(row),
          final _FileRow row => _fileRow(row),
        },
      ),
    );
  }

  /// Undo and Keep for [changes], those that can be.
  List<Widget> _actions(List<FileChange> changes) {
    final l10n = context.l10n;
    final undoable = [
      for (final change in changes)
        if (change.tracked) change,
    ];
    return [
      if ((widget.onUndo, undoable) case (final undo?, [_, ...]))
        IdeActionButton(
          icon: Codicons.discard,
          tooltip: l10n.stripUndo,
          size: 20,
          onPressed: () => undo(undoable),
        ),
      if (widget.onKeep case final keep?)
        IdeActionButton(
          icon: Codicons.check,
          tooltip: l10n.stripKeep,
          size: 20,
          onPressed: () => keep(changes),
        ),
    ];
  }

  void _showMenu(
    Offset position,
    List<FileChange> changes, {
    FileChange? file,
  }) {
    final l10n = context.l10n;
    final undoable = [
      for (final change in changes)
        if (change.tracked) change,
    ];
    unawaited(
      showIdeMenu(
        context,
        position: position,
        entries: ideMenuGroups([
          [
            if ((widget.onOpen, file) case (final open?, final file?))
              IdeMenuAction(l10n.scmOpenChanges, onSelected: () => open(file)),
          ],
          if ((widget.fileActions, file) case (final actions?, final file?))
            ...actions(file),
          [
            if ((widget.onUndo, undoable) case (final undo?, [_, ...]))
              IdeMenuAction(l10n.stripUndo, onSelected: () => undo(undoable)),
            if (widget.onKeep case final keep?)
              IdeMenuAction(l10n.stripKeep, onSelected: () => keep(changes)),
          ],
        ]),
      ),
    );
  }

  Widget _folderRow(_FolderRow row) {
    final folder = row.folder;
    final collapsed = _collapsed.contains(folder.path);
    return IdeListRow(
      key: ValueKey('folder:${folder.path}'),
      tooltip: _paths.relative(folder.path, from: widget.root),
      enableHoverRim: false,
      onTap: () => _toggle(folder.path),
      onContextMenu: (position) => _showMenu(position, row.changes),
      builder: (context, hovered) => Padding(
        padding: EdgeInsets.only(
          left: 8.0 + (row.depth - 1) * IdeListColors.indent,
          right: 8,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 22,
              child: Transform.translate(
                offset: const Offset(3, 0),
                child: Icon(
                  collapsed ? Codicons.chevronRight : Codicons.chevronDown,
                  size: 16,
                  color: IdeListColors.foreground,
                ),
              ),
            ),
            FolderIcon(folder.path, expanded: !collapsed),
            const SizedBox(width: 6),
            Expanded(
              child: IdeResourceLabel(
                name: folder.label,
                actions: [if (hovered) ..._actions(row.changes)],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fileRow(_FileRow row) {
    final change = row.change;
    final l10n = context.l10n;
    final kind = switch (change.kind) {
      FileChangeKind.added => l10n.stripChangeAdded,
      FileChangeKind.modified => l10n.stripChangeModified,
      FileChangeKind.deleted => l10n.stripChangeDeleted,
    };
    final note = change.conflict
        ? l10n.stripChangeConflict
        : !change.tracked
        ? l10n.stripChangeUntracked
        : null;
    final relative = _paths.isWithin(widget.root, change.path)
        ? _paths.relative(change.path, from: widget.root)
        : change.path;
    final open = widget.onOpen;
    return IdeListRow(
      key: ValueKey(change.path),
      tooltip: ['$relative • $kind', ?note].join('\n'),
      enableHoverRim: false,
      onTap: open == null ? null : () => open(change),
      onContextMenu: (position) => _showMenu(position, [change], file: change),
      builder: (context, hovered) => Padding(
        padding: EdgeInsets.only(
          left: 8.0 + (row.depth - 1) * IdeListColors.indent + 22,
          right: 8,
        ),
        child: Row(
          children: [
            FileIcon(change.path),
            const SizedBox(width: 6),
            Expanded(
              child: IdeResourceLabel(
                name: _paths.basename(change.path),
                strikeThrough: row.status.strikeThrough,
                letter: row.status.letter,
                letterColor: row.status.color,
                actions: [
                  if (hovered) ..._actions([change]),
                  // What the tooltip says, hinted at while it can show.
                  if (hovered && note != null && !change.conflict)
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Icon(
                        Codicons.info,
                        size: 13,
                        color: IdeListColors.description,
                      ),
                    ),
                  _LineCounts(change),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// `+added -removed`, leaving out a count of none.
class _LineCounts extends StatelessWidget {
  const _LineCounts(this.change);

  final FileChange change;

  @override
  Widget build(BuildContext context) {
    if (change.binary || (change.added == 0 && change.removed == 0)) {
      return const SizedBox.shrink();
    }
    TextStyle style(String color) => TextStyle(
      color: themeColors[color],
      fontFamily: AppFonts.mono,
      fontFamilyFallback: AppFonts.monoFallbacks,
      fontSize: 11,
    );
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (change.added > 0)
            Text('+${change.added}', style: style('chat.linesAddedForeground')),
          if (change.added > 0 && change.removed > 0) const SizedBox(width: 4),
          if (change.removed > 0)
            Text(
              '-${change.removed}',
              style: style('chat.linesRemovedForeground'),
            ),
        ],
      ),
    );
  }
}
