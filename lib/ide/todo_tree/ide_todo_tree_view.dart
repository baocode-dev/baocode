import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../base/smooth_scroll.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/material_file_icons.dart';
import '../../theme/workbench_theme.dart';
import '../../workspace/islands.dart';
import '../host_paths.dart';
import '../ide_hover.dart';
import '../ide_input.dart';
import '../ide_list.dart';
import '../ide_menu.dart';
import '../ide_panes.dart';
import '../lsp/lsp_protocol.dart';
import 'todo_tag.dart';
import 'todo_tree_controller.dart';

/// Compact IDE sidebar view listing comment tags (TODO, FIXME, BUG, …) grouped
/// by file or by tag with counts, live filter, inline custom-tag editor, and
/// jump-to-line navigation.
class IdeTodoTreeView extends StatefulWidget {
  const IdeTodoTreeView({
    super.key,
    required this.controller,
    required this.root,
    this.roots = const [],
    required this.onOpen,
    this.onUpdateTags,
    this.onResetTags,
    this.background,
    this.titleBorder,
  });

  final TodoTreeController controller;
  final String root;
  final List<String> roots;

  /// Opens [path] at [range]; [focusEditor] moves keyboard focus to the editor.
  final Future<void> Function(
    String path,
    LspRange range, {
    required bool focusEditor,
  })
  onOpen;

  /// Persists a custom tag list (falls back to [TodoTreeController.setTags]).
  final ValueChanged<List<String>>? onUpdateTags;

  /// Restores the default tag list.
  final VoidCallback? onResetTags;

  final Color? background;
  final Color? titleBorder;

  @override
  State<IdeTodoTreeView> createState() => IdeTodoTreeViewState();
}

class IdeTodoTreeViewState extends State<IdeTodoTreeView>
    with IdeKeyboardList<IdeTodoTreeView> {
  final FocusNode _filterFocus = FocusNode(debugLabel: 'todo filter');
  final FocusNode _tagsFocus = FocusNode(debugLabel: 'todo tags');
  final FocusNode _listFocus = FocusNode(debugLabel: 'todo list');
  final TextEditingController _filterController = TextEditingController();
  final TextEditingController _tagsController = TextEditingController();
  final ScrollController _scroll = SmoothScrollController();

  bool _editingTags = false;
  TodoTreeSelection? _revealed;
  List<String>? _lastSyncedTags;
  Timer? _filterDebounceTimer;
  bool? _tickerEnabled;

  /// Debounce threshold for live typing in large Todo sets so keystrokes stay
  /// instant on small workspaces and silky smooth on 10,000+ item trees.
  static const _filterDebounceThreshold = 250;
  static const _filterDebounceDelay = Duration(milliseconds: 80);

  TodoTreeController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _filterController.text = _controller.filter;
    _lastSyncedTags = _controller.tags;
    _tagsController.text = _controller.tags.join(', ');
    _controller.addListener(_changed);
    _listFocus.addListener(_focusChanged);
    _revealed = _controller.selected;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final active = _tickerEnabled ?? true;
      _controller.setVisible(active);
      if (active) {
        _controller.ensureScanned(widget.root, roots: widget.roots);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    if (_tickerEnabled == active) return;
    final previous = _tickerEnabled;
    _tickerEnabled = active;
    if (previous != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final current = _tickerEnabled ?? true;
        _controller.setVisible(current);
        if (current) {
          _controller.ensureScanned(widget.root, roots: widget.roots);
        }
      });
    }
  }

  @override
  void didUpdateWidget(IdeTodoTreeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _filterDebounceTimer?.cancel();
      _filterDebounceTimer = null;
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      _filterController.text = widget.controller.filter;
      _lastSyncedTags = widget.controller.tags;
      _tagsController.text = widget.controller.tags.join(', ');
    }
    if (oldWidget.root != widget.root ||
        !_sameStrings(oldWidget.roots, widget.roots)) {
      if (_tickerEnabled ?? true) {
        _controller.ensureScanned(widget.root, roots: widget.roots);
      } else {
        _controller.setScope(widget.root, widget.roots);
      }
    }
  }

  @override
  void dispose() {
    _filterDebounceTimer?.cancel();
    _filterDebounceTimer = null;
    _controller.removeListener(_changed);
    _listFocus.removeListener(_focusChanged);
    _filterFocus.dispose();
    _tagsFocus.dispose();
    _listFocus.dispose();
    _filterController.dispose();
    _tagsController.dispose();
    _scroll.dispose();
    super.dispose();
  }

  static bool _sameStrings(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _focusChanged() {
    if (mounted) setState(() {});
  }

  void _changed() {
    if (!mounted) return;
    if (!_editingTags && !identical(_lastSyncedTags, _controller.tags)) {
      _lastSyncedTags = _controller.tags;
      final formatted = _controller.tags.join(', ');
      if (_tagsController.text != formatted) _tagsController.text = formatted;
    }
    setState(() {});
    final sel = _controller.selected;
    if (sel != _revealed) {
      _revealed = sel;
      final index = _controller.selectedIndex;
      if (index >= 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) ideRevealRow(_scroll, index);
        });
      }
    }
  }

  void _onFilterChanged(String value) {
    _filterDebounceTimer?.cancel();
    _filterDebounceTimer = null;
    if (value.isEmpty || _controller.totalCount <= _filterDebounceThreshold) {
      _controller.filter = value;
      return;
    }
    // Keep the clear-button toggle responsive immediately without running a
    // full filter pass until typing settles.
    setState(() {});
    _filterDebounceTimer = Timer(_filterDebounceDelay, () {
      _filterDebounceTimer = null;
      if (!mounted) return;
      _controller.filter = _filterController.text;
    });
  }

  void _toggleTagsEditor() {
    setState(() {
      _editingTags = !_editingTags;
      if (_editingTags) {
        _tagsController.text = _controller.tags.join(', ');
      }
    });
    if (_editingTags) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _tagsFocus.requestFocus();
        _tagsController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _tagsController.text.length,
        );
      });
    }
  }

  void _applyTags() {
    final parsed = parseTodoTagInput(_tagsController.text);
    if (widget.onUpdateTags case final update?) {
      update(parsed);
    } else {
      _controller.setTags(parsed);
    }
    _tagsController.text = parsed.join(', ');
    setState(() => _editingTags = false);
  }

  void _resetTags() {
    if (widget.onResetTags case final reset?) {
      reset();
    } else {
      _controller.setTags(defaultTodoTags);
    }
    _tagsController.text = defaultTodoTags.join(', ');
    setState(() => _editingTags = false);
  }

  Future<void> _openItem(TodoItem item, {required bool focusEditor}) =>
      widget.onOpen(
        item.path,
        LspRange(
          LspPosition(item.line, item.tagStart),
          LspPosition(item.line, item.tagEnd),
        ),
        focusEditor: focusEditor,
      );

  // --- IdeKeyboardList -----------------------------------------------------

  @override
  bool get listHasFocus => _listFocus.hasFocus;

  @override
  int get listLength => _controller.rows.length;

  @override
  int get listFocusedIndex => _controller.selectedIndex;

  @override
  int get listPageSize => ideRowsPerPage(_scroll);

  @override
  void listFocusAt(int index) {
    final rows = _controller.rows;
    if (index < 0 || index >= rows.length) return;
    _listFocus.requestFocus();
    _controller.select(rows[index]);
    ideRevealRow(_scroll, index);
  }

  @override
  void listSelect() {
    final index = _controller.selectedIndex;
    final rows = _controller.rows;
    if (index < 0 || index >= rows.length) return;
    switch (rows[index]) {
      case TodoTreeGroupRow(:final id):
        _controller.toggleGroup(id);
      case TodoTreeItemRow(:final item):
        unawaited(_openItem(item, focusEditor: true));
    }
  }

  @override
  void listExpand() {
    final index = _controller.selectedIndex;
    final rows = _controller.rows;
    if (index < 0 || index >= rows.length) return;
    switch (rows[index]) {
      case TodoTreeGroupRow(:final id, :final expanded):
        if (!expanded) {
          _controller.toggleGroup(id);
        } else if (index + 1 < rows.length) {
          listFocusAt(index + 1);
        }
      case TodoTreeItemRow():
        break;
    }
  }

  @override
  void listCollapse() {
    final index = _controller.selectedIndex;
    final rows = _controller.rows;
    if (index < 0 || index >= rows.length) return;
    switch (rows[index]) {
      case TodoTreeGroupRow(:final id, :final expanded):
        if (expanded) _controller.toggleGroup(id);
      case TodoTreeItemRow(:final groupId):
        final parentIndex = _controller.groupRowIndex(groupId);
        if (parentIndex >= 0) listFocusAt(parentIndex);
    }
  }

  @override
  void listCollapseAll() => _controller.collapseAll();

  @override
  bool listTreeKey(String key) {
    final index = _controller.selectedIndex;
    final rows = _controller.rows;
    if (index < 0 || index >= rows.length) return false;
    return switch (rows[index]) {
      TodoTreeGroupRow(:final expanded) => switch (key) {
        'treeElementCanCollapse' => expanded,
        'treeElementCanExpand' => !expanded,
        'treeElementHasChild' => true,
        _ => false,
      },
      TodoTreeItemRow() => key == 'treeElementHasParent',
    };
  }

  // --- Widgets -------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final controller = _controller;
    final byFile = controller.groupMode == TodoGroupMode.byFile;
    final rows = controller.rows;
    final anyExpanded = controller.anyExpanded;
    final isDark = themeColors.dark;

    return ColoredBox(
      color:
          widget.background ??
          Islands.underOr(context, AppColors.sidebarSurface),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IdeViewTitle(
            l10n.todoTreeTitle,
            border: widget.titleBorder,
            actions: [
              IdePaneAction(
                key: const ValueKey('todoTree.toggleGroup'),
                icon: byFile ? Codicons.groupByRefType : Codicons.files,
                tooltip: byFile
                    ? l10n.todoTreeGroupByTag
                    : l10n.todoTreeGroupByFile,
                onPressed: () => controller.groupMode = byFile
                    ? TodoGroupMode.byTag
                    : TodoGroupMode.byFile,
              ),
              IdePaneAction(
                key: const ValueKey('todoTree.collapseAll'),
                icon: anyExpanded ? Codicons.collapseAll : Codicons.expandAll,
                tooltip: anyExpanded
                    ? l10n.commonCollapseAll
                    : l10n.commonExpandAll,
                onPressed: rows.isEmpty ? null : controller.toggleCollapseAll,
              ),
              IdePaneAction(
                key: const ValueKey('todoTree.refresh'),
                icon: Codicons.refresh,
                tooltip: l10n.commonRefresh,
                spinning: controller.scanning,
                onPressed: () =>
                    controller.scan(widget.root, roots: widget.roots),
              ),
              IdePaneAction(
                key: const ValueKey('todoTree.configureTags'),
                icon: Codicons.tag,
                tooltip: l10n.todoTreeConfigureTags,
                onPressed: _toggleTagsEditor,
              ),
            ],
          ),
          SizedBox(
            height: 2,
            child: controller.scanning
                ? LinearProgressIndicator(
                    minHeight: 2,
                    backgroundColor: Colors.transparent,
                    color: themeColors['progressBar.background'],
                  )
                : null,
          ),
          _filterBar(l10n),
          if (_editingTags) _tagsEditor(l10n),
          _statusLine(l10n),
          Expanded(
            child: _tree(rows, isDark: isDark, l10n: l10n),
          ),
        ],
      ),
    );
  }

  Widget _filterBar(AppLocalizations l10n) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
    child: IdeInputBox(
      controller: _filterController,
      focusNode: _filterFocus,
      placeholder: l10n.todoTreeFilterPlaceholder,
      semanticsLabel: l10n.todoTreeFilterPlaceholder,
      padding: const EdgeInsets.fromLTRB(6, 3, 2, 3),
      onChanged: _onFilterChanged,
      toggles: [
        if (_filterController.text.isNotEmpty)
          IdeActionButton(
            icon: Codicons.close,
            tooltip: l10n.todoTreeClearFilter,
            size: 18,
            onPressed: () {
              _filterDebounceTimer?.cancel();
              _filterDebounceTimer = null;
              _filterController.clear();
              _controller.filter = '';
            },
          ),
      ],
    ),
  );

  Widget _tagsEditor(AppLocalizations l10n) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: Text(
            l10n.todoTreeTagsLabel,
            style: TextStyle(
              fontSize: 11,
              color: themeColors['descriptionForeground'],
            ),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: IdeInputBox(
                controller: _tagsController,
                focusNode: _tagsFocus,
                placeholder: defaultTodoTags.join(', '),
                semanticsLabel: l10n.todoTreeTagsLabel,
                padding: const EdgeInsets.fromLTRB(6, 3, 2, 3),
                onSubmitted: (_) => _applyTags(),
                shortcuts: {
                  const SingleActivator(LogicalKeyboardKey.escape): () =>
                      setState(() => _editingTags = false),
                },
              ),
            ),
            const SizedBox(width: 2),
            IdeActionButton(
              key: const ValueKey('todoTree.applyTags'),
              icon: Codicons.check,
              tooltip: l10n.todoTreeApplyTags,
              size: 22,
              onPressed: _applyTags,
            ),
            IdeActionButton(
              key: const ValueKey('todoTree.resetTags'),
              icon: Codicons.discard,
              tooltip: l10n.todoTreeResetTags,
              size: 22,
              onPressed: _resetTags,
            ),
          ],
        ),
      ],
    ),
  );

  Widget _statusLine(AppLocalizations l10n) {
    final controller = _controller;
    if (controller.error case final error?) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
        child: Text(
          error,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, color: IdeListColors.errorForeground),
        ),
      );
    }
    if (!controller.hasScanned || controller.totalCount == 0) {
      return const SizedBox.shrink();
    }
    final items = controller.visibleItemCount;
    final groups = controller.visibleGroupCount;
    final summary = controller.groupMode == TodoGroupMode.byFile
        ? l10n.todoTreeSummaryFiles(items, groups)
        : l10n.todoTreeSummaryTags(items, groups);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Text(
        controller.limitHit ? '$summary · ${l10n.todoTreeLimitHit}' : summary,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
          color: themeColors['descriptionForeground'],
        ),
      ),
    );
  }

  Widget _tree(
    List<TodoTreeRow> rows, {
    required bool isDark,
    required AppLocalizations l10n,
  }) {
    final controller = _controller;
    if (rows.isEmpty) {
      if (controller.scanning) return const SizedBox.shrink();
      final message = controller.filter.trim().isNotEmpty
          ? l10n.todoTreeNoMatches
          : controller.excludes.isNotEmpty
          ? l10n.todoTreeEmptyExcluded
          : l10n.todoTreeEmpty;
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
        child: Text(
          message,
          style: TextStyle(
            fontSize: 12,
            color: themeColors['descriptionForeground'],
          ),
        ),
      );
    }

    final selectedIndex = controller.selectedIndex;
    final focused = _listFocus.hasFocus;

    return Focus(
      focusNode: _listFocus,
      child: ListView.builder(
        controller: _scroll,
        itemExtent: IdeListColors.rowHeight,
        itemCount: rows.length,
        itemBuilder: (context, index) {
          final row = rows[index];
          final selected = index == selectedIndex;
          void select() {
            _listFocus.requestFocus();
            controller.select(row);
          }

          return switch (row) {
            TodoTreeGroupRow() => _GroupRow(
              key: ValueKey(('todo-group', controller.groupMode, row.id)),
              row: row,
              isDark: isDark,
              selected: selected,
              focused: focused,
              onTap: () {
                select();
                controller.toggleGroup(row.id);
              },
              onContextMenu: row.filePath == null
                  ? null
                  : (position) {
                      select();
                      unawaited(_showFileMenu(position, row.filePath!));
                    },
            ),
            TodoTreeItemRow(:final item, :final showFile) => _ItemRow(
              key: ValueKey(('todo-item', item.path, item.line, item.tagStart)),
              item: item,
              showFile: showFile,
              isDark: isDark,
              selected: selected,
              focused: focused,
              onTap: () {
                select();
                unawaited(_openItem(item, focusEditor: false));
              },
              onDoubleTap: () {
                select();
                unawaited(_openItem(item, focusEditor: true));
              },
              onContextMenu: (position) {
                select();
                unawaited(_showItemMenu(position, item));
              },
            ),
          };
        },
      ),
    );
  }

  Future<void> _showFileMenu(Offset position, String path) {
    final l10n = context.l10n;
    final parentDir = _controller.parentSubdirectoryOf(path);
    return showIdeMenu(
      context,
      position: position,
      entries: ideMenuGroups([
        [
          IdeMenuAction(
            l10n.todoTreeIgnore,
            onSelected: () => _controller.setPathExcluded(
              path,
              isDirectory: false,
              excluded: true,
            ),
          ),
          if (parentDir != null)
            IdeMenuAction(
              l10n.todoTreeIgnoreFolder(hostBasename(parentDir)),
              onSelected: () => _controller.setPathExcluded(
                parentDir,
                isDirectory: true,
                excluded: true,
              ),
            ),
        ],
        [
          IdeMenuAction(
            l10n.tabCopyPath,
            onSelected: () =>
                unawaited(Clipboard.setData(ClipboardData(text: path))),
          ),
        ],
      ]),
    );
  }

  Future<void> _showItemMenu(Offset position, TodoItem item) => showIdeMenu(
    context,
    position: position,
    entries: [
      IdeMenuAction(
        context.l10n.commonCopy,
        onSelected: () => unawaited(
          Clipboard.setData(
            ClipboardData(
              text:
                  '${_controller.relativeFileOf(item.path)}:${item.line + 1}: ${item.lineText.trim()}',
            ),
          ),
        ),
      ),
      IdeMenuAction(
        context.l10n.tabCopyPath,
        onSelected: () =>
            unawaited(Clipboard.setData(ClipboardData(text: item.path))),
      ),
    ],
  );
}

Color _selectedForeground({required bool focused}) =>
    themeColors.get(
      focused
          ? 'list.activeSelectionForeground'
          : 'list.inactiveSelectionForeground',
    ) ??
    themeColors['sideBar.foreground'];

class _TagPill extends StatelessWidget {
  const _TagPill(this.tag, {required this.isDark});

  final String tag;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final style = todoTagStyleFor(tag, isDark: isDark);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: style.background,
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        tag,
        style: TextStyle(
          fontSize: 10,
          height: 1.15,
          fontWeight: FontWeight.w600,
          color: style.foreground,
        ),
      ),
    );
  }
}

class _GroupRow extends StatelessWidget {
  const _GroupRow({
    super.key,
    required this.row,
    required this.isDark,
    required this.selected,
    required this.focused,
    required this.onTap,
    this.onContextMenu,
  });

  final TodoTreeGroupRow row;
  final bool isDark;
  final bool selected;
  final bool focused;
  final VoidCallback onTap;
  final ValueChanged<Offset>? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final nameColor = selected ? _selectedForeground(focused: focused) : null;
    return IdeListRow(
      selected: selected,
      focused: focused,
      onTap: onTap,
      onContextMenu: onContextMenu,
      tooltip: row.filePath,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Row(
          children: [
            Icon(
              row.expanded ? Codicons.chevronDown : Codicons.chevronRight,
              size: 16,
              color: themeColors['sideBar.foreground'],
            ),
            const SizedBox(width: 2),
            if (row.filePath case final path?) ...[
              FileIcon(path, size: 16),
              const SizedBox(width: 5),
              Expanded(
                child: IdeResourceLabel(
                  name: row.label,
                  description: row.description,
                  nameColor: nameColor,
                ),
              ),
            ] else if (row.tag case final tag?) ...[
              _TagPill(tag, isDark: isDark),
              const Spacer(),
            ],
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: IdeCountBadge(row.count),
            ),
          ],
        ),
      ),
    );
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({
    super.key,
    required this.item,
    required this.showFile,
    required this.isDark,
    required this.selected,
    required this.focused,
    required this.onTap,
    required this.onDoubleTap,
    required this.onContextMenu,
  });

  final TodoItem item;
  final bool showFile;
  final bool isDark;
  final bool selected;
  final bool focused;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final ValueChanged<Offset> onContextMenu;

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    final fg = selected
        ? _selectedForeground(focused: focused)
        : colors['sideBar.foreground'];
    final muted = selected
        ? fg.withValues(alpha: 0.8)
        : IdeListColors.description;
    final summary = item.displaySummary;

    return IdeListRow(
      selected: selected,
      focused: focused,
      onTap: onTap,
      onDoubleTap: onDoubleTap,
      onContextMenu: onContextMenu,
      tooltip: item.tooltipText,
      builder: (context, _) => Stack(
        children: [
          Positioned(
            left: 12,
            top: 0,
            bottom: 0,
            width: 1,
            child: ColoredBox(color: colors['tree.inactiveIndentGuidesStroke']),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 22, right: 10),
            child: Row(
              children: [
                if (showFile) ...[
                  FileIcon(item.path, size: 14),
                  const SizedBox(width: 4),
                  Text(
                    '${item.basename}:${item.line + 1}',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(fontSize: 12, color: muted),
                  ),
                  const SizedBox(width: 6),
                ] else ...[
                  _TagPill(item.tag, isDark: isDark),
                  const SizedBox(width: 5),
                  Text(
                    '${item.line + 1}',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 11,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: muted,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Text(
                    summary,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: fg),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
