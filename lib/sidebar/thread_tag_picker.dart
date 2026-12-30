import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat/floating/floating_placement.dart';
import '../chat/floating/floating_registry.dart';
import '../chat/widgets/hover_builder.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_menu.dart' show IdeMenuColors;
import '../l10n/l10n.dart';
import '../platform/app_platform.dart';
import '../theme/app_theme.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/thread_tag.dart';
import '../workspace/workspace.dart';
import 'thread_tag_view.dart';

/// Popover for creating, toggling, editing, and deleting conversation tags,
/// modeled on [ProjectIconPicker] for surface, palette dots, keyboard flow,
/// and anchoring.
class ThreadTagPicker extends StatefulWidget {
  const ThreadTagPicker({
    super.key,
    required this.workspace,
    required this.targets,
    required this.onClose,
    this.closeOnCreate = false,
    this.initialEditingTagId,
    this.onDisposed,
  });

  final Workspace workspace;
  final List<AgentThread> targets;
  final VoidCallback onClose;

  /// When true (opened from "Add Tag…" / "New Tag…"), submitting a new tag
  /// creates it, attaches it to [targets], and closes the popover immediately.
  final bool closeOnCreate;

  /// If non-null, opens directly into editing the matching existing tag.
  final String? initialEditingTagId;

  /// Called when the widget disposes (closed, or its overlay tore down).
  final VoidCallback? onDisposed;

  /// Taps in [TapRegion]s of this group do not dismiss the popover.
  static final Object tapRegion = Object();

  static OverlayEntry? _entry;
  static List<AgentThread>? _shownFor;
  static final Object _owner = Object();

  /// Whether the picker is currently shown for [thread].
  static bool showsFor(AgentThread thread) =>
      _shownFor?.any((target) => identical(target, thread)) ?? false;

  /// Opens the tag picker anchored to [anchor] (global) for [targets].
  static void open(
    BuildContext context, {
    required Workspace workspace,
    required List<AgentThread> targets,
    required Rect anchor,
    bool closeOnCreate = false,
    String? editingTagId,
  }) {
    if (targets.isEmpty) return;
    close();
    final overlay = Overlay.of(context);
    late final OverlayEntry entry;
    void gone() {
      if (!identical(_entry, entry)) return;
      _entry = null;
      _shownFor = null;
      FloatingRegistry.closePopover(_owner);
    }

    entry = _entry = OverlayEntry(
      builder: (context) => _PickerLayout(
        anchor: anchor,
        child: TapRegion(
          groupId: tapRegion,
          onTapOutside: (_) => close(),
          child: ThreadTagPicker(
            workspace: workspace,
            targets: targets,
            closeOnCreate: closeOnCreate,
            initialEditingTagId: editingTagId,
            onClose: close,
            onDisposed: gone,
          ),
        ),
      ),
    );
    _shownFor = List.unmodifiable(targets);
    overlay.insert(entry);
    FloatingRegistry.openPopover(_owner, close);
  }

  static void close() {
    final entry = _entry;
    if (entry == null) return;
    _entry = null;
    _shownFor = null;
    FloatingRegistry.closePopover(_owner);
    entry
      ..remove()
      ..dispose();
  }

  static const width = 280.0;
  static const _listMaxHeight = 196.0;
  static const _maxLabelLength = 32;

  @override
  State<ThreadTagPicker> createState() => _ThreadTagPickerState();
}

/// Places the picker under its anchor, or above when there is no room, inside
/// the overlay (matching [ProjectIconPicker]'s placement).
class _PickerLayout extends StatelessWidget {
  const _PickerLayout({required this.anchor, required this.child});

  final Rect anchor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final overlay = context.findAncestorRenderObjectOfType<RenderBox>();
    final origin = overlay != null && overlay.hasSize
        ? overlay.localToGlobal(Offset.zero)
        : Offset.zero;
    return CustomSingleChildLayout(
      delegate: _Below(anchor.shift(-origin), top: _titleBar - origin.dy),
      child: child,
    );
  }

  static double get _titleBar => AppPlatform.isMacOS
      ? AppMetrics.titleBarHeight
      : AppPlatform.isWindows
      ? AppMetrics.headerHeight
      : 0;
}

class _Below extends SingleChildLayoutDelegate {
  const _Below(this.anchor, {required double top}) : top = top < 0 ? 0 : top;

  final Rect anchor;
  final double top;
  static const _margin = 8.0;

  EdgeInsets get _insets =>
      const EdgeInsets.all(_margin).copyWith(top: top + _margin);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(_insets.deflateSize(constraints.biggest));

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      computeFloatingPosition(
        anchor: anchor,
        size: childSize,
        bounds: _insets.deflateRect(Offset.zero & size),
        placement: (side: FloatingSide.bottom, align: FloatingAlign.start),
        gap: 4,
      ).offset;

  @override
  bool shouldRelayout(_Below oldDelegate) =>
      oldDelegate.anchor != anchor || oldDelegate.top != top;
}

class _ThreadTagPickerState extends State<ThreadTagPicker> {
  final TextEditingController _label = TextEditingController();
  late final FocusNode _labelFocus = FocusNode(onKeyEvent: _key);
  final ScrollController _scroll = ScrollController();

  String? _color;
  String? _editingId;

  /// Right-click context menu on an existing tag row: position and tag.
  ({Offset at, ThreadTag tag})? _menu;

  Workspace get _workspace => widget.workspace;

  List<AgentThread> get _liveTargets {
    final live = _workspace.threads.toSet();
    return [
      for (final target in widget.targets)
        if (live.contains(target)) target,
    ];
  }

  @override
  void initState() {
    super.initState();
    final initialEdit = widget.initialEditingTagId;
    if (initialEdit != null) {
      final tag = _workspace.threadTags
          .where((t) => t.id == initialEdit)
          .firstOrNull;
      if (tag != null) {
        _editingId = tag.id;
        _color = tag.color;
        _label.text = tag.label;
      }
    }
    if (_editingId == null) {
      _color = _nextSuggestedColor();
    }
    _label.addListener(_labelChanged);
    _workspace.addListener(_workspaceChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _labelFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    widget.onDisposed?.call();
    _workspace.removeListener(_workspaceChanged);
    _label.removeListener(_labelChanged);
    _label.dispose();
    _labelFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _labelChanged() => setState(() {});

  void _workspaceChanged() {
    if (!mounted) return;
    if (_liveTargets.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onClose();
      });
      return;
    }
    if (_editingId != null &&
        !_workspace.threadTags.any((tag) => tag.id == _editingId)) {
      _editingId = null;
      _label.clear();
      _color = _nextSuggestedColor();
    }
    if (_menu != null &&
        !_workspace.threadTags.any((tag) => tag.id == _menu!.tag.id)) {
      _menu = null;
    }
    setState(() {});
  }

  /// Picks the first unused chromatic color in [ThreadTag.palette] so creating
  /// multiple tags yields distinct colors automatically.
  String? _nextSuggestedColor() {
    final used = {for (final tag in _workspace.threadTags) tag.color};
    for (final color in ThreadTag.palette) {
      if (color != null && !used.contains(color)) return color;
    }
    return ThreadTag.palette.first;
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (_menu != null) {
        setState(() => _menu = null);
      } else if (_editingId != null) {
        _cancelEdit();
      } else {
        widget.onClose();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _submit();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _submit() {
    final editingId = _editingId;
    if (editingId != null) {
      _workspace.updateThreadTag(editingId, label: _label.text, color: _color);
      setState(() {
        _editingId = null;
        _label.clear();
        _color = _nextSuggestedColor();
      });
      _labelFocus.requestFocus();
      return;
    }
    final targets = _liveTargets;
    _workspace.createThreadTag(
      label: _label.text,
      color: _color,
      attachTo: targets,
    );
    if (widget.closeOnCreate) {
      widget.onClose();
      return;
    }
    setState(() {
      _label.clear();
      _color = _nextSuggestedColor();
    });
    _labelFocus.requestFocus();
  }

  void _startEdit(ThreadTag tag) {
    setState(() {
      _menu = null;
      _editingId = tag.id;
      _color = tag.color;
      _label.value = TextEditingValue(
        text: tag.label,
        selection: TextSelection(baseOffset: 0, extentOffset: tag.label.length),
      );
    });
    _labelFocus.requestFocus();
  }

  void _cancelEdit() {
    setState(() {
      _editingId = null;
      _label.clear();
      _color = _nextSuggestedColor();
    });
    _labelFocus.requestFocus();
  }

  void _toggleTag(ThreadTag tag) {
    final targets = _liveTargets;
    if (targets.isEmpty) return;
    final allHave = targets.every(
      (thread) => _workspace.hasThreadTag(thread, tag.id),
    );
    _workspace.setThreadTagAll(targets, tag.id, !allHave);
    _labelFocus.requestFocus();
  }

  void _deleteTag(ThreadTag tag) {
    setState(() => _menu = null);
    _workspace.deleteThreadTag(tag.id);
    _labelFocus.requestFocus();
  }

  void _clearTags() {
    final targets = _liveTargets;
    if (targets.isEmpty) return;
    _workspace.clearThreadTags(targets);
  }

  void _openRowMenu(ThreadTag tag, Offset globalPosition) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final at = box.globalToLocal(globalPosition);
    setState(
      () => _menu = (
        at: Offset(at.dx, math.min(at.dy, math.max(8, box.size.height - 68))),
        tag: tag,
      ),
    );
  }

  // --- Building ------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    final tags = _workspace.threadTags;
    final targets = _liveTargets;
    final anyAttached = targets.any(
      (thread) => _workspace.tagsOf(thread).isNotEmpty,
    );

    final panel = OpticalDialogSurface.wrap(
      width: ThreadTagPicker.width,
      borderRadius: BorderRadius.circular(10),
      showTopAura: false,
      shadows: ThemeSurfaceStyle.current?.menuShadows,
      fallbackDecoration: BoxDecoration(
        color: colors['menu.background'],
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors['menu.border']),
        boxShadow: [
          BoxShadow(
            color: colors['widget.shadow'],
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(l10n, anyAttached: anyAttached),
          _buildEditor(l10n),
          if (tags.isNotEmpty) _buildTagList(l10n, tags, targets),
          _buildFooter(l10n),
        ],
      ),
    );

    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          children: [
            panel,
            if (_menu case final menu?) ..._buildRowMenu(l10n, menu),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(AppLocalizations l10n, {required bool anyAttached}) {
    final editing = _editingId != null;
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: themeColors['menu.border'])),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              editing ? l10n.tagPickerEditTitle : l10n.tagPickerTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.text,
              ),
            ),
          ),
          if (editing)
            _HeaderTextButton(label: l10n.commonCancel, onTap: _cancelEdit)
          else if (anyAttached)
            _HeaderTextButton(label: l10n.tagPickerClear, onTap: _clearTags),
        ],
      ),
    );
  }

  Widget _buildEditor(AppLocalizations l10n) {
    final colors = themeColors;
    final optical = ThemeSurfaceStyle.current != null;
    final editing = _editingId != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: ListenableBuilder(
                  listenable: _labelFocus,
                  builder: (_, child) => OpticalInputSurface.wrap(
                    focused: _labelFocus.hasFocus,
                    height: 28,
                    child: child!,
                  ),
                  child: TextField(
                    controller: _label,
                    focusNode: _labelFocus,
                    inputFormatters: [
                      LengthLimitingTextInputFormatter(
                        ThreadTagPicker._maxLabelLength,
                      ),
                    ],
                    style: TextStyle(
                      color: colors['input.foreground'],
                      fontSize: 12.5,
                    ),
                    cursorColor: AppColors.text,
                    cursorHeight: 14,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: l10n.tagPickerNameHint,
                      hintStyle: TextStyle(
                        color: colors['input.placeholderForeground'],
                        fontSize: 12,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 7,
                      ),
                      filled: !optical,
                      fillColor: optical ? null : colors['input.background'],
                      border: optical ? InputBorder.none : null,
                      enabledBorder: optical
                          ? InputBorder.none
                          : OutlineInputBorder(
                              borderRadius: BorderRadius.circular(6),
                              borderSide: BorderSide(
                                color: AppColors.borderStrong,
                              ),
                            ),
                      focusedBorder: optical
                          ? InputBorder.none
                          : OutlineInputBorder(
                              borderRadius: BorderRadius.circular(6),
                              borderSide: BorderSide(
                                color: colors['focusBorder'],
                              ),
                            ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _ActionPillButton(
                label: editing ? l10n.commonSave : l10n.tagPickerAdd,
                onTap: _submit,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final colorId in ThreadTag.palette)
                _ColorDot(
                  color: threadTagColor(colorId),
                  label: threadTagColorName(colorId, l10n),
                  selected: colorId == _color,
                  onTap: () {
                    setState(() => _color = colorId);
                    _labelFocus.requestFocus();
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTagList(
    AppLocalizations l10n,
    List<ThreadTag> tags,
    List<AgentThread> targets,
  ) {
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: themeColors['menu.border'])),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
            child: Text(
              l10n.tagPickerExisting,
              style: TextStyle(
                color: AppColors.textMuted,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxHeight: ThreadTagPicker._listMaxHeight,
            ),
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final tag in tags)
                    _TagRow(
                      tag: tag,
                      l10n: l10n,
                      checked:
                          targets.isNotEmpty &&
                          targets.every(
                            (thread) => _workspace.hasThreadTag(thread, tag.id),
                          ),
                      partial:
                          targets.length > 1 &&
                          targets.any(
                            (thread) => _workspace.hasThreadTag(thread, tag.id),
                          ) &&
                          !targets.every(
                            (thread) => _workspace.hasThreadTag(thread, tag.id),
                          ),
                      editing: tag.id == _editingId,
                      onToggle: () => _toggleTag(tag),
                      onEdit: () => _startEdit(tag),
                      onDelete: () => _deleteTag(tag),
                      onSecondaryTap: (pos) => _openRowMenu(tag, pos),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(AppLocalizations l10n) {
    final preview = ThreadTag(id: '', label: _label.text.trim(), color: _color);
    final colorName = threadTagColorName(_color, l10n);
    final caption = preview.isColorOnly
        ? '$colorName · ${l10n.tagPickerColorDot}'
        : colorName;
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: themeColors['menu.border'])),
      ),
      child: Row(
        children: [
          ThreadTagChip(tag: preview, maxLabelWidth: 156),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppColors.textMuted, fontSize: 11.5),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildRowMenu(
    AppLocalizations l10n,
    ({Offset at, ThreadTag tag}) menu,
  ) {
    final colors = themeColors;
    const menuWidth = 148.0;
    return [
      Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _menu = null),
          onSecondaryTap: () => setState(() => _menu = null),
        ),
      ),
      Positioned(
        left: math.min(menu.at.dx, ThreadTagPicker.width - menuWidth - 4),
        top: menu.at.dy,
        child: OpticalDialogSurface.wrap(
          width: menuWidth,
          padding: const EdgeInsets.all(4),
          borderRadius: BorderRadius.circular(8),
          showTopHighlight: false,
          showTopAura: false,
          fallbackDecoration: BoxDecoration(
            color: colors['menu.background'],
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: colors['menu.border']),
            boxShadow: [
              BoxShadow(color: colors['widget.shadow'], blurRadius: 12),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _InlineMenuAction(
                icon: Icons.edit_outlined,
                label: l10n.tagPickerEdit,
                color: IdeMenuColors.foreground,
                onTap: () => _startEdit(menu.tag),
              ),
              _InlineMenuAction(
                icon: Icons.delete_outline_rounded,
                label: l10n.commonDelete,
                color: colors['errorForeground'],
                onTap: () => _deleteTag(menu.tag),
              ),
            ],
          ),
        ),
      ),
    ];
  }
}

class _TagRow extends StatelessWidget {
  const _TagRow({
    required this.tag,
    required this.l10n,
    required this.checked,
    required this.partial,
    required this.editing,
    required this.onToggle,
    required this.onEdit,
    required this.onDelete,
    required this.onSecondaryTap,
  });

  final ThreadTag tag;
  final AppLocalizations l10n;
  final bool checked;
  final bool partial;
  final bool editing;
  final VoidCallback onToggle;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final ValueChanged<Offset> onSecondaryTap;

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    final checkColor = style != null ? style.selectedTimeColor : AppColors.text;
    return Semantics(
      button: true,
      selected: checked,
      label: threadTagDisplayLabel(tag, l10n),
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onToggle,
          onSecondaryTapUp: (details) => onSecondaryTap(details.globalPosition),
          child: Container(
            height: 28,
            margin: const EdgeInsets.symmetric(vertical: 1),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: hovered
                  ? themeColors['toolbar.hoverBackground']
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
              border: editing
                  ? Border.all(color: themeColors['focusBorder'])
                  : null,
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 16,
                  child: checked
                      ? Icon(Icons.check_rounded, size: 13, color: checkColor)
                      : partial
                      ? Icon(Icons.remove_rounded, size: 13, color: checkColor)
                      : null,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Row(
                    children: [
                      if (tag.isColorOnly) ...[
                        ThreadTagChip(tag: tag),
                        const SizedBox(width: 7),
                        Flexible(
                          child: Text(
                            threadTagColorName(tag.color, l10n),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: hovered
                                  ? AppColors.text
                                  : AppColors.textMuted,
                            ),
                          ),
                        ),
                      ] else
                        Flexible(
                          child: ThreadTagChip(tag: tag, maxLabelWidth: 146),
                        ),
                    ],
                  ),
                ),
                _RowIconButton(
                  icon: Icons.edit_outlined,
                  label: l10n.tagPickerEdit,
                  subtle: !hovered && !editing,
                  onTap: onEdit,
                ),
                if (hovered || editing) ...[
                  const SizedBox(width: 2),
                  _RowIconButton(
                    icon: Icons.delete_outline_rounded,
                    label: l10n.commonDelete,
                    destructive: true,
                    onTap: onDelete,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RowIconButton extends StatelessWidget {
  const _RowIconButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
    this.subtle = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool destructive;
  final bool subtle;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: label,
    excludeFromSemantics: true,
    child: Semantics(
      button: true,
      label: label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hovered
                  ? themeColors['toolbar.activeBackground']
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Icon(
              icon,
              size: 13,
              color: destructive && hovered
                  ? themeColors['errorForeground']
                  : hovered
                  ? AppColors.text
                  : subtle
                  ? AppColors.textFaint
                  : AppColors.textMuted,
            ),
          ),
        ),
      ),
    ),
  );
}

class _InlineMenuAction extends StatelessWidget {
  const _InlineMenuAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: OpticalControlSurface(
        tier: OpticalControlTier.row,
        hovered: hovered,
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        borderRadius: BorderRadius.circular(4),
        fallbackDecoration: BoxDecoration(
          color: hovered
              ? IdeMenuColors.selectionBackground
              : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: color, fontSize: 12.5),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _HeaderTextButton extends StatelessWidget {
  const _HeaderTextButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        onTap: onTap,
        child: Container(
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: hovered
                ? themeColors['toolbar.hoverBackground']
                : Colors.transparent,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Text(
            label,
            style: TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
        ),
      ),
    ),
  );
}

class _ActionPillButton extends StatelessWidget {
  const _ActionPillButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: hovered
                ? themeColors['toolbar.activeBackground']
                : themeColors['toolbar.hoverBackground'],
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: AppColors.borderStrong),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: AppColors.text,
            ),
          ),
        ),
      ),
    ),
  );
}

/// Color swatch dot matching [ProjectIconPicker]'s `_ColorDot` dimensions and
/// focus ring.
class _ColorDot extends StatelessWidget {
  const _ColorDot({
    required this.color,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: label,
    excludeFromSemantics: true,
    child: Semantics(
      button: true,
      selected: selected,
      label: label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: selected
                    ? themeColors['focusBorder']
                    : Colors.transparent,
                width: 1.5,
              ),
            ),
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
          ),
        ),
      ),
    ),
  );
}
