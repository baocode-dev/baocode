import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../base/give_way_row.dart';
import '../chat/widgets/hover_builder.dart';
import '../ide/ide_modal.dart';
import '../l10n/l10n.dart';
import '../platform/app_platform.dart';
import '../sidebar/sidebar.dart' show relativeTime;
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/window_controls.dart';
import 'stash_actions.dart' show stashProjectLabel;
import 'stash_controller.dart';
import 'stash_note.dart';
import 'stash_settings.dart';

enum _StatusFilter { all, open, done }

/// Quick Open search palette for the floating Stash panel, matching the main
/// chat window's [SearchPalette] modal shell and keyboard navigation.
Future<void> showStashSearchPalette(
  BuildContext context, {
  required StashController controller,
  required ValueChanged<int> onPick,
}) {
  int? picked;
  return showIdeModal<void>(
    context,
    alignment: Alignment.topCenter,
    builder: (context) => _StashSearchPalette(
      controller: controller,
      onPick: (id) {
        picked = id;
        Navigator.of(context).pop();
      },
    ),
  ).then((_) {
    if (picked case final id?) onPick(id);
  });
}

class _StashSearchPalette extends StatefulWidget {
  const _StashSearchPalette({required this.controller, required this.onPick});

  final StashController controller;
  final ValueChanged<int> onPick;

  static const maxWidth = 520.0;
  static const rowHeight = 32.0;

  @override
  State<_StashSearchPalette> createState() => _StashSearchPaletteState();
}

class _StashSearchPaletteState extends State<_StashSearchPalette> {
  final TextEditingController _query = TextEditingController();
  final FocusNode _input = FocusNode(debugLabel: 'stash search palette');
  final ScrollController _scroll = ScrollController();

  _StatusFilter _filter = _StatusFilter.all;
  int _selected = 0;
  List<StashNote> _results = const [];

  @override
  void initState() {
    super.initState();
    _query.addListener(() {
      setState(() => _selected = 0);
    });
  }

  @override
  void dispose() {
    _query.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  List<StashNote> _computeResults() {
    final store = widget.controller.store;
    final among = store.notes.where(
      (note) => switch (_filter) {
        _StatusFilter.all => true,
        _StatusFilter.open => note.status != StashStatus.done,
        _StatusFilter.done => note.status == StashStatus.done,
      },
    );
    final q = _query.text.trim();
    if (q.isNotEmpty) return store.search(q, among: among);
    return store.sorted(among, StashSort.updated);
  }

  void _move(int delta) {
    if (_results.isEmpty) return;
    setState(() {
      _selected = (_selected + delta) % _results.length;
      if (_selected < 0) _selected += _results.length;
    });
    _reveal();
  }

  void _cycleFilter(int delta) {
    const all = _StatusFilter.values;
    final next = (all.indexOf(_filter) + delta) % all.length;
    setState(() {
      _filter = all[next < 0 ? next + all.length : next];
      _selected = 0;
    });
  }

  void _reveal() {
    if (!_scroll.hasClients) return;
    final top = _selected * _StashSearchPalette.rowHeight;
    final height = _StashSearchPalette.rowHeight;
    final position = _scroll.position;
    if (top < position.pixels) {
      _scroll.jumpTo(top);
    } else if (top + height > position.pixels + position.viewportDimension) {
      _scroll.jumpTo(top + height - position.viewportDimension + 4);
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    final command = AppPlatform.isMacOS
        ? keyboard.isMetaPressed
        : keyboard.isControlPressed;
    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        (keyboard.isControlPressed && key == LogicalKeyboardKey.keyN)) {
      _move(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        (keyboard.isControlPressed && key == LogicalKeyboardKey.keyP)) {
      _move(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (_results.isNotEmpty && _selected < _results.length) {
        widget.onPick(_results[_selected].id);
      }
      return KeyEventResult.handled;
    }
    if (command && key == LogicalKeyboardKey.bracketLeft) {
      _cycleFilter(-1);
      return KeyEventResult.handled;
    }
    if (command && key == LogicalKeyboardKey.bracketRight) {
      _cycleFilter(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String? _projectLabel(StashNote note) {
    final project = note.project;
    if (project == null) return null;
    for (final known in widget.controller.workspace.projects) {
      if (known.path == project) {
        return stashProjectLabel(widget.controller.workspace, known);
      }
    }
    return p.basename(project);
  }

  String _filterLabel(AppLocalizations l10n, _StatusFilter filter) =>
      switch (filter) {
        _StatusFilter.all => l10n.stashFilterAnyStatus,
        _StatusFilter.open => l10n.stashFilterOpen,
        _StatusFilter.done => l10n.stashStatusDone,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    _results = _computeResults();
    if (_selected >= _results.length) {
      _selected = math.max(0, _results.length - 1);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.min(
          _StashSearchPalette.maxWidth,
          math.max(260.0, constraints.maxWidth - 32),
        );
        final maxListHeight = math.max(
          100.0,
          math.min(340.0, constraints.maxHeight * 0.56),
        );
        return Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: EdgeInsets.only(
              top: math.max(
                WindowControls.headerInset + 10,
                math.min(48.0, constraints.maxHeight * 0.08),
              ),
            ),
            child: Focus(
              onKeyEvent: _onKey,
              child: IdeModalSurface(
                borderRadius: IdeModal.cornerRadius,
                child: SizedBox(
                  width: width,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildInput(l10n),
                      _buildFilters(l10n),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: maxListHeight),
                        child: _buildList(l10n),
                      ),
                      _buildFooter(l10n),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildInput(AppLocalizations l10n) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
    child: TextField(
      key: const ValueKey('stash-search-palette-input'),
      controller: _query,
      focusNode: _input,
      autofocus: true,
      autocorrect: false,
      enableSuggestions: false,
      cursorColor: AppColors.text,
      cursorHeight: 17,
      style: TextStyle(color: AppColors.textPrimary, fontSize: 15),
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        hintText: l10n.stashSearchPlaceholder,
        hintStyle: TextStyle(color: AppColors.textFaint, fontSize: 15),
        contentPadding: const EdgeInsets.symmetric(vertical: 6),
      ),
    ),
  );

  Widget _buildFilters(AppLocalizations l10n) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
    child: Row(
      children: [
        for (final filter in _StatusFilter.values)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: _PaletteFilterChip(
              label: _filterLabel(l10n, filter),
              selected: filter == _filter,
              onTap: () {
                setState(() {
                  _filter = filter;
                  _selected = 0;
                });
                _input.requestFocus();
              },
            ),
          ),
      ],
    ),
  );

  Widget _buildList(AppLocalizations l10n) {
    if (_results.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
        child: Text(
          l10n.stashNoMatch,
          style: TextStyle(color: AppColors.textFaint, fontSize: 12.5),
        ),
      );
    }
    final store = widget.controller.store;
    final now = DateTime.now();
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: ListView.builder(
        controller: _scroll,
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 6),
        itemExtent: _StashSearchPalette.rowHeight,
        itemCount: _results.length,
        itemBuilder: (context, index) {
          final note = _results[index];
          final headline = store.headline(note);
          final title = note.isDraft
              ? l10n.stashDraft
              : headline.isEmpty
              ? l10n.stashNew
              : headline;
          final project = _projectLabel(note);
          final done = note.status == StashStatus.done;
          final selected = index == _selected;
          final meta = [
            note.tag,
            ?project,
            relativeTime(note.updated, now, l10n),
          ].join(' · ');
          return _StashPaletteRow(
            title: title,
            meta: meta,
            pinned: note.pinned,
            done: done,
            selected: selected,
            onHover: () {
              if (_selected != index) setState(() => _selected = index);
            },
            onTap: () => widget.onPick(note.id),
          );
        },
      ),
    );
  }

  Widget _buildFooter(AppLocalizations l10n) {
    final command = AppPlatform.isMacOS ? '⌘' : 'Ctrl+';
    final style = TextStyle(color: AppColors.textFaint, fontSize: 11.5);
    Widget hint(List<String> keys, String label) => Padding(
      padding: const EdgeInsets.only(right: 14),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final key in keys) ...[
            Text(key, style: style.copyWith(color: AppColors.textMuted)),
            const SizedBox(width: 4),
          ],
          Text(label, style: style),
        ],
      ),
    );
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.partBorder)),
      ),
      child: GiveWayRow(
        children: [
          GiveWay(priority: 2, hint(['↑↓'], l10n.paletteHintSelect)),
          GiveWay(priority: 1, hint(['↵'], l10n.paletteHintOpen)),
          GiveWay(
            priority: 0,
            hint(['$command[', '$command]'], l10n.paletteHintChangeFilter),
          ),
        ],
      ),
    );
  }
}

class _PaletteFilterChip extends StatelessWidget {
  const _PaletteFilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: OpticalControlSurface(
        tier: OpticalControlTier.chip,
        softPillHover: true,
        hovered: hovered,
        selected: selected,
        height: 22,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: Alignment.center,
        borderRadius: BorderRadius.circular(5),
        fallbackDecoration: BoxDecoration(
          color: selected
              ? themeColors['list.activeSelectionBackground']
              : hovered
              ? AppColors.hover
              : Colors.transparent,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: selected
                ? themeColors['list.activeSelectionForeground']
                : hovered
                ? AppColors.text
                : AppColors.textMuted,
          ),
        ),
      ),
    ),
  );
}

class _StashPaletteRow extends StatelessWidget {
  const _StashPaletteRow({
    required this.title,
    required this.meta,
    required this.pinned,
    required this.done,
    required this.selected,
    required this.onHover,
    required this.onTap,
  });

  final String title;
  final String meta;
  final bool pinned;
  final bool done;
  final bool selected;
  final VoidCallback onHover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final activeBg = themeColors['list.activeSelectionBackground'];
    final activeFg = themeColors['list.activeSelectionForeground'];
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHover(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: OpticalControlSurface(
          tier: OpticalControlTier.row,
          selected: selected,
          showLeftSelectionArc: selected,
          margin: const EdgeInsets.symmetric(horizontal: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          borderRadius: BorderRadius.circular(6),
          fallbackDecoration: BoxDecoration(
            color: selected ? activeBg : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Opacity(
            opacity: done ? 0.55 : 1,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? activeFg : AppColors.text,
                      fontSize: 13,
                      decoration: done ? TextDecoration.lineThrough : null,
                    ),
                  ),
                ),
                if (pinned)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Icon(
                      Codicons.pinned,
                      size: 12,
                      color: selected
                          ? activeFg.withValues(alpha: 0.8)
                          : AppColors.textFaint,
                    ),
                  ),
                const SizedBox(width: 8),
                Text(
                  meta,
                  maxLines: 1,
                  style: TextStyle(
                    color: selected
                        ? activeFg.withValues(alpha: 0.75)
                        : AppColors.textFaint,
                    fontSize: 11.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
