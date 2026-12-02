// The modal dialog for picking a remote host (Open Remote Project… /
// Open Remote File…): search or type `user@host[:port]` directly, add a new
// SSH server, or connect to an existing added host, `~/.ssh/config` host, or
// WSL distribution. Matches `SshServerForm` and `SshSettingsPage` styling.

import 'dart:math' as math;

import 'package:bao_remote/client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_input.dart';
import '../ide/ide_list.dart';
import '../ide/ide_motion.dart';
import '../ide/ide_spinning.dart';
import '../l10n/l10n.dart';
import '../settings/pages/settings_widgets.dart' show SettingsColors;
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/window_controls.dart';
import 'remote_files.dart';
import 'remote_location.dart';
import 'ssh_host.dart';

/// Shows the centered remote host picker dialog for [request].
Future<void> showRemoteHostDialog(
  BuildContext context,
  RemoteHostPickRequest request,
) => showGeneralDialog<void>(
  context: context,
  barrierDismissible: true,
  barrierLabel: context.l10n.commonDismiss,
  barrierColor: const Color(0x80000000),
  transitionDuration: IdeMotion.livelyOf(context)
      ? IdeMotion.enterDuration
      : Duration.zero,
  transitionBuilder: IdeMotion.livelyOf(context)
      ? (context, animation, _, child) => IdeMotion.enter(animation, child)
      : null,
  pageBuilder: (dialogContext, _, _) => RemoteHostDialog(
    request: request,
    onClose: () => Navigator.pop(dialogContext),
  ),
);

/// Centered modal dialog for choosing an existing remote host or adding a new
/// SSH server.
class RemoteHostDialog extends StatefulWidget {
  const RemoteHostDialog({super.key, required this.request, this.onClose});

  final RemoteHostPickRequest request;

  /// Closes the dialog; defaults to `Navigator.maybePop(context)`.
  final VoidCallback? onClose;

  @override
  State<RemoteHostDialog> createState() => _RemoteHostDialogState();
}

class _RemoteHostDialogState extends State<RemoteHostDialog> {
  final TextEditingController _query = TextEditingController();
  final FocusNode _inputFocus = FocusNode();
  final Map<String, GlobalKey> _itemKeys = {};
  int _selectedIndex = 0;
  bool _closed = false;

  @override
  void dispose() {
    _query.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  String get _typed => _query.text.trim();

  void _close() {
    if (_closed) return;
    _closed = true;
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose();
    } else {
      Navigator.maybePop(context);
    }
  }

  void _pick(String host) {
    if (_closed) return;
    _close();
    widget.request.onPick(host);
  }

  void _add() {
    if (_closed) return;
    final onAdd = widget.request.onAdd;
    if (onAdd == null) return;
    final typed = _typed;
    _close();
    onAdd(typed.isEmpty ? null : typed);
  }

  void _edit(String host) {
    if (_closed) return;
    final onEdit = widget.request.onEdit;
    if (onEdit == null) return;
    _close();
    onEdit(host);
  }

  List<RemoteHostEntry> _filter(List<RemoteHostEntry> entries, String query) {
    if (query.isEmpty) return entries;
    final lower = query.toLowerCase();
    return [
      for (final entry in entries)
        if (entry.label.toLowerCase().contains(lower) ||
            entry.address.toLowerCase().contains(lower) ||
            entry.host.toLowerCase().contains(lower))
          entry,
    ];
  }

  ({
    bool showDirectConnect,
    bool showInvalidHost,
    List<RemoteHostEntry> added,
    List<RemoteHostEntry> config,
    List<RemoteHostEntry> wsl,
    List<({String host, String key})> items,
  })
  _computeVisible() {
    final request = widget.request;
    final typed = _typed;
    final added = _filter(request.added, typed);
    final config = _filter(request.config, typed);
    final wsl = _filter(request.wsl, typed);
    final isKnown =
        typed.isNotEmpty &&
        (request.knownHosts.contains(typed) ||
            request.added.any(
              (e) => !RemoteLocation.isWsl(e.host) && e.address == typed,
            ));
    final validTyped = typed.isNotEmpty && SshTarget.isValid(typed);
    final showDirectConnect = typed.isNotEmpty && !isKnown && validTyped;
    final hasMatches = added.isNotEmpty || config.isNotEmpty || wsl.isNotEmpty;
    final showInvalidHost =
        typed.isNotEmpty && !isKnown && !validTyped && !hasMatches;
    final items = <({String host, String key})>[
      for (final entry in added) (host: entry.host, key: 'added:${entry.host}'),
      for (final entry in config)
        (host: entry.host, key: 'config:${entry.host}'),
      for (final entry in wsl) (host: entry.host, key: 'wsl:${entry.host}'),
      if (showDirectConnect) (host: typed, key: '__direct__'),
    ];
    return (
      showDirectConnect: showDirectConnect,
      showInvalidHost: showInvalidHost,
      added: added,
      config: config,
      wsl: wsl,
      items: items,
    );
  }

  GlobalKey _keyFor(String id) =>
      _itemKeys.putIfAbsent(id, () => GlobalKey(debugLabel: id));

  void _moveSelection(int delta) {
    final visible = _computeVisible();
    final count = visible.items.length;
    if (count == 0) return;
    final current = _selectedIndex.clamp(0, count - 1);
    final next = (current + delta + count) % count;
    setState(() => _selectedIndex = next);
    final keyId = visible.items[next].key;
    final policy = next > current
        ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
        : ScrollPositionAlignmentPolicy.keepVisibleAtStart;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final itemContext = _itemKeys[keyId]?.currentContext;
      if (itemContext != null) {
        Scrollable.ensureVisible(
          itemContext,
          alignmentPolicy: policy,
          duration: const Duration(milliseconds: 100),
        );
      }
    });
  }

  void _activateSelected() {
    if (_query.value.isComposingRangeValid) return;
    final visible = _computeVisible();
    if (visible.items.isEmpty) return;
    final index = _selectedIndex.clamp(0, visible.items.length - 1);
    _pick(visible.items[index].host);
  }

  void _queryChanged(String _) {
    setState(() => _selectedIndex = 0);
  }

  void _clearQuery() {
    _query.clear();
    setState(() => _selectedIndex = 0);
    _inputFocus.requestFocus();
  }

  /// Looks up a live [SshHost] without creating an idle entry in [hosts].
  static SshHost? _liveHost(SshHosts hosts, String host) {
    for (final item in hosts.hosts) {
      if (item.host == host) return item;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final request = widget.request;
    final colors = themeColors;
    final border = colors.get('widget.border');
    final shadow = colors.get('widget.shadow');
    final foreground = colors['editorWidget.foreground'];
    final size = MediaQuery.sizeOf(context);
    final width = math.min(540.0, math.max(280.0, size.width - 32));
    final maxHeight = math.min(
      620.0,
      math.max(
        240.0,
        size.height - math.max(48.0, (WindowControls.headerInset + 8) / .3),
      ),
    );
    final visible = _computeVisible();
    final selectedIndex = visible.items.isEmpty
        ? -1
        : _selectedIndex.clamp(0, visible.items.length - 1);
    final selectedTarget = selectedIndex >= 0
        ? visible.items[selectedIndex].host
        : null;
    final showEmptyState = _typed.isEmpty && request.isEmpty;
    final showTopAddButton = request.onAdd != null && !showEmptyState;
    final narrow = width < 400;

    var selectableOffset = 0;
    final addedStart = selectableOffset;
    selectableOffset += visible.added.length;
    final configStart = selectableOffset;
    selectableOffset += visible.config.length;
    final wslStart = selectableOffset;
    selectableOffset += visible.wsl.length;
    final directIndex = visible.showDirectConnect ? selectableOffset : -1;
    final hasHostSections =
        visible.added.isNotEmpty ||
        visible.config.isNotEmpty ||
        visible.wsl.isNotEmpty;

    final inputShortcuts = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
          _moveSelection(1),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
          _moveSelection(-1),
      const SingleActivator(LogicalKeyboardKey.escape): _close,
    };

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveSelection(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveSelection(-1),
        const SingleActivator(LogicalKeyboardKey.enter): _activateSelected,
        const SingleActivator(LogicalKeyboardKey.numpadEnter):
            _activateSelected,
      },
      child: FocusScope(
        autofocus: true,
        child: Align(
          alignment: const Alignment(0, -0.35),
          child: Material(
            type: MaterialType.transparency,
            child: OpticalDialogSurface.wrap(
              width: width,
              constraints: BoxConstraints(maxHeight: maxHeight),
              borderRadius: BorderRadius.circular(12),
              fallback: (child) => Container(
                width: width,
                constraints: BoxConstraints(maxHeight: maxHeight),
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: colors['editorWidget.background'],
                  border: border == null ? null : Border.all(color: border),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    const BoxShadow(
                      color: Color(0x40000000),
                      blurRadius: 32,
                      offset: Offset(0, 12),
                    ),
                    if (shadow != null) BoxShadow(color: shadow, blurRadius: 8),
                  ],
                ),
                child: child,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Header(
                    title: request.title,
                    subtitle: request.subtitle,
                    foreground: foreground,
                    onClose: _close,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                    child: _TopBar(
                      narrow: narrow,
                      input: IdeInputBox(
                        controller: _query,
                        focusNode: _inputFocus,
                        autofocus: true,
                        placeholder: request.placeholder,
                        semanticsLabel: request.placeholder,
                        radius: 6,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        togglesInset: 4,
                        toggles: [
                          if (_query.text.isNotEmpty)
                            IdeActionButton(
                              icon: Codicons.close,
                              tooltip: l10n.remoteClearSearch,
                              size: 20,
                              iconSize: 13,
                              onPressed: _clearQuery,
                            ),
                        ],
                        shortcuts: inputShortcuts,
                        onChanged: _queryChanged,
                        onSubmitted: (_) => _activateSelected(),
                      ),
                      addButton: showTopAddButton
                          ? IdeButton(
                              icon: Codicons.add,
                              label: l10n.sshServerAddTitle,
                              expand: narrow,
                              radius: 6,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              onPressed: _add,
                            )
                          : null,
                    ),
                  ),
                  Flexible(
                    child: ListenableBuilder(
                      listenable: request.hosts,
                      builder: (context, _) => SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (showEmptyState)
                              _EmptyStateCard(
                                icon: Codicons.remote,
                                message: l10n.remoteNoHosts,
                                action: request.onAdd != null
                                    ? IdeButton(
                                        icon: Codicons.add,
                                        label: l10n.sshServerAddTitle,
                                        radius: 6,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 7,
                                        ),
                                        onPressed: _add,
                                      )
                                    : null,
                              )
                            else if (visible.showInvalidHost)
                              _EmptyStateCard(
                                icon: Codicons.warning,
                                iconColor: colors['editorWarning.foreground'],
                                title: l10n.remoteNoMatchingHosts,
                                message: l10n.remoteInvalidHost,
                              ),
                            if (visible.added.isNotEmpty) ...[
                              _HostSection(
                                title: l10n.remoteAddedHosts,
                                children: [
                                  for (final (i, entry)
                                      in visible.added.indexed)
                                    _HostRow(
                                      key: _keyFor('added:${entry.host}'),
                                      entry: entry,
                                      liveHost: _liveHost(
                                        request.hosts,
                                        entry.host,
                                      ),
                                      selected: selectedIndex == addedStart + i,
                                      onTap: () => _pick(entry.host),
                                      onEdit:
                                          entry.editable &&
                                              request.onEdit != null
                                          ? () => _edit(entry.host)
                                          : null,
                                    ),
                                ],
                              ),
                              if (visible.config.isNotEmpty ||
                                  visible.wsl.isNotEmpty)
                                const SizedBox(height: 14),
                            ],
                            if (visible.config.isNotEmpty) ...[
                              _HostSection(
                                title: '~/.ssh/config',
                                children: [
                                  for (final (i, entry)
                                      in visible.config.indexed)
                                    _HostRow(
                                      key: _keyFor('config:${entry.host}'),
                                      entry: entry,
                                      liveHost: _liveHost(
                                        request.hosts,
                                        entry.host,
                                      ),
                                      selected:
                                          selectedIndex == configStart + i,
                                      onTap: () => _pick(entry.host),
                                    ),
                                ],
                              ),
                              if (visible.wsl.isNotEmpty)
                                const SizedBox(height: 14),
                            ],
                            if (visible.wsl.isNotEmpty)
                              _HostSection(
                                title: 'WSL',
                                children: [
                                  for (final (i, entry) in visible.wsl.indexed)
                                    _HostRow(
                                      key: _keyFor('wsl:${entry.host}'),
                                      entry: entry,
                                      liveHost: _liveHost(
                                        request.hosts,
                                        entry.host,
                                      ),
                                      selected: selectedIndex == wslStart + i,
                                      onTap: () => _pick(entry.host),
                                    ),
                                ],
                              ),
                            if (visible.showDirectConnect) ...[
                              if (hasHostSections) const SizedBox(height: 14),
                              _DirectConnectCard(
                                key: _keyFor('__direct__'),
                                target: _typed,
                                selected: selectedIndex == directIndex,
                                onTap: () => _pick(_typed),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                    decoration: BoxDecoration(
                      color: colors.get('sideBar.background'),
                      border: border == null
                          ? null
                          : Border(top: BorderSide(color: border)),
                    ),
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        IdeButton(
                          label: l10n.commonCancel,
                          secondary: true,
                          onPressed: _close,
                        ),
                        IdeButton(
                          label: l10n.sshSettingsConnect,
                          onPressed: selectedTarget == null
                              ? null
                              : () => _pick(selectedTarget),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Dialog header matching `SshServerForm._Header`: accent icon badge, title,
/// subtitle, and close button.
class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.subtitle,
    required this.foreground,
    required this.onClose,
  });

  final String title;
  final String subtitle;
  final Color foreground;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final accent = IdeButtonColors.background;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 12, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(Codicons.remote, size: 18, color: accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    height: 18 / 15,
                    fontWeight: FontWeight.w600,
                    color: foreground,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 16 / 12,
                    color: themeColors['descriptionForeground'],
                  ),
                ),
              ],
            ),
          ),
          IdeActionButton(
            icon: Codicons.close,
            tooltip: context.l10n.dialogCloseDialog,
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

/// Search box + optional primary Add SSH Server button, stacking on very narrow
/// viewports to avoid overflow.
class _TopBar extends StatelessWidget {
  const _TopBar({required this.narrow, required this.input, this.addButton});

  final bool narrow;
  final Widget input;
  final Widget? addButton;

  @override
  Widget build(BuildContext context) {
    final add = addButton;
    if (add == null) return input;
    if (narrow) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [input, const SizedBox(height: 8), add],
      );
    }
    return Row(
      children: [
        Expanded(child: input),
        const SizedBox(width: 10),
        add,
      ],
    );
  }
}

/// Highlighted card for connecting directly to a typed `user@host[:port]`.
class _DirectConnectCard extends StatefulWidget {
  const _DirectConnectCard({
    super.key,
    required this.target,
    required this.selected,
    required this.onTap,
  });

  final String target;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_DirectConnectCard> createState() => _DirectConnectCardState();
}

class _DirectConnectCardState extends State<_DirectConnectCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final accent = IdeButtonColors.background;
    final foreground = widget.selected
        ? IdeListColors.activeSelectionForeground
        : themeColors['editorWidget.foreground'];
    final subtitleColor = widget.selected
        ? IdeListColors.activeSelectionForeground.withValues(alpha: 0.78)
        : themeColors['descriptionForeground'];
    final background = widget.selected
        ? IdeListColors.activeSelection
        : _hover
        ? IdeListColors.hover
        : accent.withValues(alpha: 0.08);
    final borderColor = widget.selected
        ? accent.withValues(alpha: 0.55)
        : accent.withValues(alpha: 0.28);

    return Semantics(
      button: true,
      selected: widget.selected,
      label: l10n.remoteConnectTo(widget.target),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: widget.selected
                        ? foreground.withValues(alpha: 0.14)
                        : accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Icon(
                    Codicons.plug,
                    size: 16,
                    color: widget.selected ? foreground : accent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.remoteConnectTo(widget.target),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 17 / 13,
                          fontWeight: FontWeight.w500,
                          color: foreground,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        l10n.remoteDirectConnectSubtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 15 / 11.5,
                          color: subtitleColor,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Codicons.arrowRight, size: 14, color: subtitleColor),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Grouped host card with section title and subtle dividers between rows.
class _HostSection extends StatelessWidget {
  const _HostSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final borderColor =
        themeColors.get('contrastBorder') ?? SettingsColors.stroke;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              height: 15 / 11.5,
              fontWeight: FontWeight.w600,
              color: themeColors['descriptionForeground'],
            ),
          ),
        ),
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: SettingsColors.card,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderColor),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, child) in children.indexed) ...[
                if (i > 0)
                  Container(
                    height: 1,
                    margin: const EdgeInsets.symmetric(horizontal: 12),
                    color: SettingsColors.divider,
                  ),
                child,
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// One host row inside a [_HostSection] card.
class _HostRow extends StatefulWidget {
  const _HostRow({
    super.key,
    required this.entry,
    required this.liveHost,
    required this.selected,
    required this.onTap,
    this.onEdit,
  });

  final RemoteHostEntry entry;
  final SshHost? liveHost;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onEdit;

  @override
  State<_HostRow> createState() => _HostRowState();
}

class _HostRowState extends State<_HostRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final entry = widget.entry;
    final selected = widget.selected;
    final foreground = selected
        ? IdeListColors.activeSelectionForeground
        : themeColors['editorWidget.foreground'];
    final muted = selected
        ? IdeListColors.activeSelectionForeground.withValues(alpha: 0.78)
        : themeColors['descriptionForeground'];
    final background = selected
        ? IdeListColors.activeSelection
        : _hover
        ? IdeListColors.hover
        : null;
    final showAddress = entry.address != entry.label;
    final live = widget.liveHost;
    final statusBadge = live == null
        ? null
        : _HostStatusBadge(host: live, selected: selected);

    final iconWidget =
        entry.icon ??
        Icon(
          RemoteLocation.isWsl(entry.host)
              ? Codicons.terminalLinux
              : Codicons.remote,
          size: 16,
          color: foreground,
        );

    return Semantics(
      button: true,
      selected: selected,
      label: entry.label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            color: background,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: foreground.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: iconWidget,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 17 / 13,
                          fontWeight: FontWeight.w500,
                          color: foreground,
                        ),
                      ),
                      if (showAddress) ...[
                        const SizedBox(height: 1),
                        Text(
                          entry.address,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 15 / 11.5,
                            color: muted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (statusBadge != null) ...[
                  const SizedBox(width: 8),
                  statusBadge,
                ],
                if (widget.onEdit case final onEdit?) ...[
                  const SizedBox(width: 6),
                  IdeActionButton(
                    icon: Codicons.edit,
                    tooltip: l10n.remoteEditServer,
                    size: 26,
                    iconSize: 14,
                    color: selected ? foreground : null,
                    onPressed: onEdit,
                  ),
                ],
                const SizedBox(width: 4),
                Icon(Codicons.chevronRight, size: 14, color: muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact live connection state badge for an active [SshHost].
class _HostStatusBadge extends StatelessWidget {
  const _HostStatusBadge({required this.host, required this.selected});

  final SshHost host;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = host.state;
    if (state == SshHostState.idle) return const SizedBox.shrink();

    final Color color;
    final String label;
    final bool spinning;
    switch (state) {
      case SshHostState.connected:
        color = themeColors['charts.green'];
        label = l10n.sidebarHostConnected;
        spinning = false;
      case SshHostState.reconnecting when host.down:
        color = themeColors['errorForeground'];
        label = l10n.sidebarHostDown;
        spinning = false;
      case SshHostState.connecting || SshHostState.reconnecting:
        color = themeColors['charts.yellow'];
        label = l10n.sidebarHostConnecting;
        spinning = true;
      case SshHostState.failed:
        color = themeColors['errorForeground'];
        label = l10n.sidebarHostDisconnected;
        spinning = false;
      case SshHostState.idle:
        return const SizedBox.shrink();
    }

    final textColor = selected
        ? IdeListColors.activeSelectionForeground
        : color;
    final pillColor = selected
        ? IdeListColors.activeSelectionForeground.withValues(alpha: 0.14)
        : color.withValues(alpha: 0.12);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: pillColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (spinning)
            IdeSpinning(Icon(Codicons.loading, size: 11, color: textColor))
          else
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? textColor : color,
              ),
            ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              height: 14 / 11,
              fontWeight: FontWeight.w500,
              color: textColor,
            ),
          ),
        ],
      ),
    );
  }
}

/// Centered card shown when there are no hosts yet or when no host matches an
/// invalid query.
class _EmptyStateCard extends StatelessWidget {
  const _EmptyStateCard({
    required this.icon,
    required this.message,
    this.title,
    this.iconColor,
    this.action,
  });

  final IconData icon;
  final Color? iconColor;
  final String? title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final borderColor =
        themeColors.get('contrastBorder') ?? SettingsColors.stroke;
    final foreground = themeColors['editorWidget.foreground'];
    final muted = themeColors['descriptionForeground'];
    final resolvedIconColor = iconColor ?? muted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 26),
      decoration: BoxDecoration(
        color: SettingsColors.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: resolvedIconColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 20, color: resolvedIconColor),
          ),
          if (title case final title?) ...[
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: foreground,
              ),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, height: 17 / 12, color: muted),
          ),
          if (action case final action?) ...[
            const SizedBox(height: 14),
            action,
          ],
        ],
      ),
    );
  }
}
