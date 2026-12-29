// Unified two-pane island modal for picking and managing remote hosts (Open
// Remote Project… / Open Remote File…): left sidebar on the island canvas
// searches, filters, and selects added servers, `~/.ssh/config` hosts (with
// Git hosting aliases folded by default), WSL distributions, or direct
// `user@host[:port]` targets; right `IdeModalIslandCard` embeds the structured
// SSH server editor, config summary & core picker, or inline Add Server form.

import 'dart:async';
import 'dart:math' as math;

import 'package:bao_remote/client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../channel/channel_setup.dart' show ChannelSetup;
import '../chat/widgets/hover_builder.dart';
import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_input.dart';
import '../ide/ide_list.dart';
import '../ide/ide_modal.dart';
import '../ide/ide_spinning.dart';
import '../l10n/l10n.dart';
import '../platform/app_platform.dart';
import '../settings/pages/settings_widgets.dart'
    show SettingsColors, SettingsSwitch;
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/window_controls.dart';
import 'remote_files.dart';
import 'remote_host_settings.dart';
import 'remote_location.dart';
import 'remote_status.dart' show sshErrorText;
import 'ssh_host.dart';
import 'ssh_server_form.dart';

/// Shows the unified island modal for choosing and managing remote hosts.
Future<void> showRemoteHostDialog(
  BuildContext context,
  RemoteHostPickRequest request, {
  bool channelBuild = ChannelSetup.channelBuild,
}) => showIdeModal<void>(
  context,
  alignment: const Alignment(0, -0.3),
  builder: (dialogContext) => RemoteHostDialog(
    request: request,
    onClose: () => Navigator.pop(dialogContext),
    channelBuild: channelBuild,
  ),
);

enum _HostFilter { all, saved, config, wsl }

/// Unified Master-Detail island dialog for picking and managing remote hosts.
class RemoteHostDialog extends StatefulWidget {
  const RemoteHostDialog({
    super.key,
    required this.request,
    this.onClose,
    this.channelBuild = ChannelSetup.channelBuild,
  });

  final RemoteHostPickRequest request;

  /// Closes the dialog; defaults to `Navigator.maybePop(context)`.
  final VoidCallback? onClose;

  /// Whether this is the channel build ([ChannelSetup.channelBuild]);
  /// overridable under test.
  final bool channelBuild;

  @override
  State<RemoteHostDialog> createState() => _RemoteHostDialogState();
}

class _RemoteHostDialogState extends State<RemoteHostDialog> {
  final TextEditingController _query = TextEditingController();
  final FocusNode _inputFocus = FocusNode();
  final Map<String, GlobalKey> _itemKeys = {};
  final Map<String, bool> _hasPasswordCache = {};
  GlobalKey<SshServerFormFieldsState> _formKey =
      GlobalKey<SshServerFormFieldsState>();

  _HostFilter _filter = _HostFilter.all;
  int _selectedIndex = 0;
  String? _selectedKey;
  bool _adding = false;
  String? _addPrefill;
  bool _formDirty = false;
  bool _saving = false;
  bool _closed = false;

  /// Narrow-viewport sub-view: false = host list, true = detail/form pane.
  bool _narrowDetail = false;

  static const _gitHostSuffixes = [
    'github.com',
    'gitlab.com',
    'bitbucket.org',
    'gitee.com',
    'codeup.aliyun.com',
    'ssh.dev.azure.com',
    'vs-ssh.visualstudio.com',
    'gitcode.com',
    'coding.net',
  ];

  @override
  void initState() {
    super.initState();
    widget.request.refreshListenable?.addListener(_onExternalChange);
    _syncInitialSelection();
  }

  @override
  void didUpdateWidget(RemoteHostDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.refreshListenable !=
        widget.request.refreshListenable) {
      oldWidget.request.refreshListenable?.removeListener(_onExternalChange);
      widget.request.refreshListenable?.addListener(_onExternalChange);
    }
  }

  @override
  void dispose() {
    widget.request.refreshListenable?.removeListener(_onExternalChange);
    _query.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _onExternalChange() {
    if (mounted) setState(() {});
  }

  void _syncInitialSelection() {
    final visible = _computeVisible();
    if (visible.items.isNotEmpty) {
      _selectedKey = visible.items.first.key;
      _selectedIndex = 0;
      _prefetchPassword(visible.items.first.entry);
    }
  }

  String get _typed => _query.text.trim();

  List<RemoteHostEntry> get _allAdded =>
      widget.request.loadAdded?.call() ?? widget.request.added;

  List<RemoteHostEntry> get _allConfig =>
      widget.request.loadConfig?.call() ?? widget.request.config;

  List<RemoteHostEntry> get _allWsl =>
      widget.request.loadWsl?.call() ?? widget.request.wsl;

  Set<String> get _allKnownHosts => {
    ...widget.request.knownHosts,
    for (final e in _allAdded) e.host,
    for (final e in _allConfig) e.host,
    for (final e in _allWsl) e.host,
  };

  bool get _isEmptyAll =>
      _allAdded.isEmpty && _allConfig.isEmpty && _allWsl.isEmpty;

  bool get _canInlineManage => widget.request.onSaveServer != null;

  bool get _canAdd => _canInlineManage || widget.request.onAdd != null;

  static bool _isGitHost(RemoteHostEntry entry) {
    final user = entry.configInfo?.user?.toLowerCase();
    if (user == 'git') return true;
    final hostName = entry.configInfo?.hostName?.toLowerCase() ?? '';
    if (hostName.startsWith('git.')) return true;
    final candidates = [
      entry.host.toLowerCase(),
      entry.label.toLowerCase(),
      hostName,
    ];
    for (final raw in candidates) {
      if (raw.isEmpty) continue;
      if (raw.startsWith('git.')) return true;
      for (final suffix in _gitHostSuffixes) {
        if (raw == suffix || raw.endsWith('.$suffix')) return true;
      }
    }
    return false;
  }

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

  void _startAdd({String? prefill}) {
    if (_closed) return;
    final target = prefill ?? (_typed.isEmpty ? null : _typed);
    if (!_canInlineManage) {
      final onAdd = widget.request.onAdd;
      if (onAdd == null) return;
      _close();
      onAdd(target);
      return;
    }
    setState(() {
      _adding = true;
      _addPrefill = target;
      _formDirty = false;
      _formKey = GlobalKey<SshServerFormFieldsState>();
      _narrowDetail = true;
    });
  }

  void _cancelAdd() {
    setState(() {
      _adding = false;
      _addPrefill = null;
      _formDirty = false;
      _formKey = GlobalKey<SshServerFormFieldsState>();
      _narrowDetail = false;
    });
    _inputFocus.requestFocus();
  }

  void _legacyEdit(String host) {
    if (_closed) return;
    final onEdit = widget.request.onEdit;
    if (onEdit == null) return;
    _close();
    onEdit(host);
  }

  Future<void> _saveForm({required bool connect}) async {
    if (_saving || _closed) return;
    final onSave = widget.request.onSaveServer;
    if (onSave == null) return;
    final result = _formKey.currentState?.validateAndBuild(connect: connect);
    if (result == null) return;
    setState(() => _saving = true);
    String? savedHost;
    try {
      savedHost = await onSave(result);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    if (!mounted || _closed || savedHost == null) return;
    if (result.password != null) {
      _hasPasswordCache[savedHost] = true;
    } else if (result.server.auth != SshAuth.password) {
      _hasPasswordCache[savedHost] = false;
    }
    if (connect) {
      _pick(savedHost);
      return;
    }
    setState(() {
      _adding = false;
      _addPrefill = null;
      _formDirty = false;
      _selectedKey = 'added:$savedHost';
      _formKey = GlobalKey<SshServerFormFieldsState>();
      if (_filter == _HostFilter.config || _filter == _HostFilter.wsl) {
        _filter = _HostFilter.all;
      }
    });
  }

  Future<void> _removeHost(String host) async {
    final onRemove = widget.request.onRemove;
    if (onRemove == null || _closed) return;
    final removed = await onRemove(host);
    if (!mounted || !removed) return;
    _hasPasswordCache.remove(host);
    setState(() {
      _formDirty = false;
      _formKey = GlobalKey<SshServerFormFieldsState>();
      _narrowDetail = false;
      final visible = _computeVisible();
      if (visible.items.isEmpty) {
        _selectedKey = null;
        _selectedIndex = 0;
      } else {
        final next = _selectedIndex.clamp(0, visible.items.length - 1);
        _selectedIndex = next;
        _selectedKey = visible.items[next].key;
        _prefetchPassword(visible.items[next].entry);
      }
    });
  }

  Future<void> _disconnectHost(String host) async {
    if (_closed) return;
    if (widget.request.onDisconnect case final onDisconnect?) {
      await onDisconnect(host);
    } else {
      await _liveHost(widget.request.hosts, host)?.close();
    }
  }

  void _prefetchPassword(RemoteHostEntry? entry) {
    if (entry == null || !entry.editable) return;
    final hasPasswordOf = widget.request.hasPasswordOf;
    if (hasPasswordOf == null || _hasPasswordCache.containsKey(entry.host)) {
      return;
    }
    unawaited(
      hasPasswordOf(entry.host)
          .then((has) {
            if (!mounted) return;
            setState(() => _hasPasswordCache[entry.host] = has);
          })
          .catchError((Object _) {}),
    );
  }

  List<RemoteHostEntry> _filterEntries(
    List<RemoteHostEntry> entries,
    String query,
  ) {
    if (query.isEmpty) return entries;
    final lower = query.toLowerCase();
    return [
      for (final entry in entries)
        if (entry.label.toLowerCase().contains(lower) ||
            entry.address.toLowerCase().contains(lower) ||
            entry.host.toLowerCase().contains(lower) ||
            (entry.configInfo?.hostName?.toLowerCase().contains(lower) ??
                false))
          entry,
    ];
  }

  _VisibleHosts _computeVisible() {
    final typed = _typed;
    final searching = typed.isNotEmpty;
    final rawAdded = _allAdded;
    final rawConfig = _allConfig;
    final rawWsl = _allWsl;

    final added = (_filter == _HostFilter.all || _filter == _HostFilter.saved)
        ? _filterEntries(rawAdded, typed)
        : const <RemoteHostEntry>[];
    final configMatched =
        (_filter == _HostFilter.all || _filter == _HostFilter.config)
        ? _filterEntries(rawConfig, typed)
        : const <RemoteHostEntry>[];
    final wsl = (_filter == _HostFilter.all || _filter == _HostFilter.wsl)
        ? _filterEntries(rawWsl, typed)
        : const <RemoteHostEntry>[];

    final visibleConfig = searching
        ? configMatched
        : [
            for (final entry in configMatched)
              if (!_isGitHost(entry)) entry,
          ];

    final knownHosts = _allKnownHosts;
    final isKnown =
        searching &&
        (knownHosts.contains(typed) ||
            rawAdded.any(
              (e) => !RemoteLocation.isWsl(e.host) && e.address == typed,
            ));
    final validTyped = searching && SshTarget.isValid(typed);
    final showDirectConnect = searching && !isKnown && validTyped;
    final hasMatches =
        added.isNotEmpty || visibleConfig.isNotEmpty || wsl.isNotEmpty;
    final showInvalidHost = searching && !isKnown && !validTyped && !hasMatches;

    final items = <_SelectableHost>[
      for (final entry in added)
        _SelectableHost(
          host: entry.host,
          key: 'added:${entry.host}',
          entry: entry,
          isAdded: true,
        ),
      for (final entry in visibleConfig)
        _SelectableHost(
          host: entry.host,
          key: 'config:${entry.host}',
          entry: entry,
          isAdded: false,
        ),
      for (final entry in wsl)
        _SelectableHost(
          host: entry.host,
          key: 'wsl:${entry.host}',
          entry: entry,
          isAdded: false,
        ),
      if (showDirectConnect)
        _SelectableHost(
          host: typed,
          key: '__direct__',
          entry: null,
          isAdded: false,
        ),
    ];

    return _VisibleHosts(
      added: added,
      config: visibleConfig,
      wsl: wsl,
      showDirectConnect: showDirectConnect,
      showInvalidHost: showInvalidHost,
      items: items,
    );
  }

  int _resolveSelectedIndex(_VisibleHosts visible) {
    if (visible.items.isEmpty) return -1;
    if (_selectedKey case final key?) {
      final idx = visible.items.indexWhere((item) => item.key == key);
      if (idx >= 0) return idx;
    }
    return _selectedIndex.clamp(0, visible.items.length - 1);
  }

  GlobalKey _keyFor(String id) =>
      _itemKeys.putIfAbsent(id, () => GlobalKey(debugLabel: id));

  void _selectItem(
    _SelectableHost item,
    int index, {
    bool openNarrowDetail = false,
  }) {
    final changed = _adding || _selectedKey != item.key;
    setState(() {
      _adding = false;
      _addPrefill = null;
      _selectedIndex = index;
      _selectedKey = item.key;
      if (changed) {
        _formDirty = false;
        _formKey = GlobalKey<SshServerFormFieldsState>();
      }
      if (openNarrowDetail) _narrowDetail = true;
    });
    _prefetchPassword(item.entry);
  }

  void _moveSelection(int delta) {
    final visible = _computeVisible();
    final count = visible.items.length;
    if (count == 0) return;
    final current = _resolveSelectedIndex(visible).clamp(0, count - 1);
    final next = (current + delta + count) % count;
    final target = visible.items[next];
    _selectItem(target, next);
    final policy = next > current
        ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
        : ScrollPositionAlignmentPolicy.keepVisibleAtStart;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final itemContext = _itemKeys[target.key]?.currentContext;
      if (itemContext != null) {
        Scrollable.ensureVisible(
          itemContext,
          alignmentPolicy: policy,
          duration: const Duration(milliseconds: 100),
        );
      }
    });
  }

  Future<void> _activateSelected() async {
    if (_query.value.isComposingRangeValid) return;
    if (_adding) {
      await _saveForm(connect: true);
      return;
    }
    final visible = _computeVisible();
    final index = _resolveSelectedIndex(visible);
    if (index < 0) return;
    final item = visible.items[index];
    if (_canInlineManage &&
        item.entry != null &&
        item.entry!.editable &&
        _formDirty) {
      await _saveForm(connect: true);
      return;
    }
    _pick(item.host);
  }

  void _queryChanged(String _) {
    setState(() {
      _adding = false;
      _selectedIndex = 0;
      _selectedKey = null;
      _formDirty = false;
      _formKey = GlobalKey<SshServerFormFieldsState>();
    });
    final visible = _computeVisible();
    if (visible.items.isNotEmpty) {
      _selectedKey = visible.items.first.key;
      _prefetchPassword(visible.items.first.entry);
    }
  }

  void _clearQuery() {
    _query.clear();
    _queryChanged('');
    _inputFocus.requestFocus();
  }

  void _handleEscape() {
    if (_adding && !_isEmptyAll) {
      _cancelAdd();
      return;
    }
    if (_narrowDetail) {
      setState(() => _narrowDetail = false);
      return;
    }
    _close();
  }

  /// Looks up a live [SshHost] without creating an idle entry in [hosts].
  static SshHost? _liveHost(SshHosts hosts, String host) {
    for (final item in hosts.hosts) {
      if (item.host == host) return item;
    }
    return null;
  }

  List<String> get _jumpChoices {
    final selectedHost = _adding ? null : _selectedHostId;
    return [
      for (final h in _allKnownHosts)
        if (!RemoteLocation.isWsl(h) && h != selectedHost) h,
    ];
  }

  String? get _selectedHostId {
    final visible = _computeVisible();
    final index = _resolveSelectedIndex(visible);
    return index >= 0 ? visible.items[index].host : null;
  }

  String _labelOf(String host) =>
      widget.request.labelOf?.call(host) ?? RemoteLocation.hostName(host);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final request = widget.request;
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 600;
    final width = wide
        ? math.min(780.0, math.max(580.0, size.width - 32))
        : math.min(500.0, math.max(280.0, size.width - 32));
    final maxHeight = math.min(
      560.0,
      math.max(
        340.0,
        size.height - math.max(48.0, (WindowControls.headerInset + 8) / .3),
      ),
    );

    final visible = _computeVisible();
    final selectedIndex = _resolveSelectedIndex(visible);
    final selectedItem = selectedIndex >= 0
        ? visible.items[selectedIndex]
        : null;

    final inputShortcuts = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
          _moveSelection(1),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
          _moveSelection(-1),
      const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
    };

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveSelection(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveSelection(-1),
        const SingleActivator(LogicalKeyboardKey.enter): () =>
            unawaited(_activateSelected()),
        const SingleActivator(LogicalKeyboardKey.numpadEnter): () =>
            unawaited(_activateSelected()),
        if (_canAdd)
          SingleActivator(
            LogicalKeyboardKey.keyN,
            meta: AppPlatform.isMacOS,
            control: !AppPlatform.isMacOS,
          ): () =>
              _startAdd(),
      },
      child: FocusScope(
        autofocus: true,
        child: ListenableBuilder(
          listenable: request.hosts,
          builder: (context, _) => IdeModal(
            width: width,
            height: wide ? maxHeight : null,
            maxHeight: maxHeight,
            alignment: const Alignment(0, -0.3),
            island: true,
            title: request.title,
            onClose: _close,
            handleEscape: false,
            autofocusScope: false,
            bodyPadding: wide
                ? const EdgeInsets.fromLTRB(10, 2, 12, 12)
                : const EdgeInsets.fromLTRB(12, 2, 12, 12),
            child: wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 244,
                        child: _buildSidebar(
                          context,
                          l10n,
                          visible,
                          selectedIndex,
                          inputShortcuts,
                          wide: true,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: IdeModalIslandCard(
                          child: _buildDetailPane(
                            context,
                            l10n,
                            visible,
                            selectedItem,
                            wide: true,
                          ),
                        ),
                      ),
                    ],
                  )
                : _narrowDetail
                ? IdeModalIslandCard(
                    child: _buildDetailPane(
                      context,
                      l10n,
                      visible,
                      selectedItem,
                      wide: false,
                    ),
                  )
                : _buildNarrowList(
                    context,
                    l10n,
                    visible,
                    selectedIndex,
                    selectedItem,
                    inputShortcuts,
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebar(
    BuildContext context,
    AppLocalizations l10n,
    _VisibleHosts visible,
    int selectedIndex,
    Map<ShortcutActivator, VoidCallback> inputShortcuts, {
    required bool wide,
  }) {
    final hasAdded = _allAdded.isNotEmpty;
    final hasConfig = _allConfig.any((entry) => !_isGitHost(entry));
    final hasWsl = _allWsl.isNotEmpty;
    final sourceCount =
        (hasAdded ? 1 : 0) + (hasConfig ? 1 : 0) + (hasWsl ? 1 : 0);
    final showFilters = sourceCount >= 2 || _filter != _HostFilter.all;

    var offset = 0;
    final addedStart = offset;
    offset += visible.added.length;
    final configStart = offset;
    offset += visible.config.length;
    final wslStart = offset;
    offset += visible.wsl.length;
    final directIndex = visible.showDirectConnect ? offset : -1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 2),
          child: Row(
            children: [
              Expanded(
                child: IdeInputBox(
                  controller: _query,
                  focusNode: _inputFocus,
                  autofocus: true,
                  placeholder: widget.request.placeholder,
                  semanticsLabel: widget.request.placeholder,
                  radius: IdeModal.buttonRadius,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  togglesInset: 3,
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
                  onSubmitted: (_) => unawaited(_activateSelected()),
                ),
              ),
              if (_canAdd) ...[
                const SizedBox(width: 4),
                IdeActionButton(
                  icon: Codicons.add,
                  tooltip: l10n.sshServerAddTitle,
                  size: 28,
                  iconSize: 15,
                  onPressed: _startAdd,
                ),
              ],
            ],
          ),
        ),
        if (showFilters) ...[
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _FilterChip(
                  label: l10n.paletteFilterAll,
                  selected: _filter == _HostFilter.all,
                  onTap: () => _setFilter(_HostFilter.all),
                ),
                if (hasAdded || _filter == _HostFilter.saved) ...[
                  const SizedBox(width: 4),
                  _FilterChip(
                    label: l10n.remoteAddedHosts,
                    selected: _filter == _HostFilter.saved,
                    onTap: () => _setFilter(_HostFilter.saved),
                  ),
                ],
                if (hasConfig || _filter == _HostFilter.config) ...[
                  const SizedBox(width: 4),
                  _FilterChip(
                    label: l10n.remoteFilterConfig,
                    selected: _filter == _HostFilter.config,
                    onTap: () => _setFilter(_HostFilter.config),
                  ),
                ],
                if (hasWsl || _filter == _HostFilter.wsl) ...[
                  const SizedBox(width: 4),
                  _FilterChip(
                    label: 'WSL',
                    selected: _filter == _HostFilter.wsl,
                    onTap: () => _setFilter(_HostFilter.wsl),
                  ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 8),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(right: 2, bottom: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (visible.added.isNotEmpty) ...[
                  _SectionHeading(l10n.remoteAddedHosts),
                  for (final (i, entry) in visible.added.indexed)
                    _SidebarHostRow(
                      key: _keyFor('added:${entry.host}'),
                      entry: entry,
                      liveHost: _liveHost(widget.request.hosts, entry.host),
                      selected: !_adding && selectedIndex == addedStart + i,
                      onTap: () => _selectItem(
                        visible.items[addedStart + i],
                        addedStart + i,
                      ),
                      onDoubleTap: () => _pick(entry.host),
                    ),
                ],
                if (visible.config.isNotEmpty) ...[
                  if (visible.added.isNotEmpty) const SizedBox(height: 10),
                  const _SectionHeading('~/.ssh/config'),
                  for (final (i, entry) in visible.config.indexed)
                    _SidebarHostRow(
                      key: _keyFor('config:${entry.host}'),
                      entry: entry,
                      liveHost: _liveHost(widget.request.hosts, entry.host),
                      selected: !_adding && selectedIndex == configStart + i,
                      onTap: () => _selectItem(
                        visible.items[configStart + i],
                        configStart + i,
                      ),
                      onDoubleTap: () => _pick(entry.host),
                    ),
                ],
                if (visible.wsl.isNotEmpty) ...[
                  if (visible.added.isNotEmpty || visible.config.isNotEmpty)
                    const SizedBox(height: 10),
                  const _SectionHeading('WSL'),
                  for (final (i, entry) in visible.wsl.indexed)
                    _SidebarHostRow(
                      key: _keyFor('wsl:${entry.host}'),
                      entry: entry,
                      liveHost: _liveHost(widget.request.hosts, entry.host),
                      selected: !_adding && selectedIndex == wslStart + i,
                      onTap: () => _selectItem(
                        visible.items[wslStart + i],
                        wslStart + i,
                      ),
                      onDoubleTap: () => _pick(entry.host),
                    ),
                ],
                if (visible.showDirectConnect) ...[
                  if (visible.added.isNotEmpty ||
                      visible.config.isNotEmpty ||
                      visible.wsl.isNotEmpty)
                    const SizedBox(height: 10),
                  _DirectConnectRow(
                    key: _keyFor('__direct__'),
                    target: _typed,
                    selected: !_adding && selectedIndex == directIndex,
                    onTap: () => _pick(_typed),
                  ),
                ],
                if (!visible.showDirectConnect &&
                    visible.items.isEmpty &&
                    !_isEmptyAll)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
                    child: Text(
                      l10n.remoteNoMatchingHosts,
                      style: TextStyle(
                        fontSize: 12,
                        color: SettingsColors.textTertiary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (widget.request.onOpenConfig case final onOpenConfig?) ...[
          const SizedBox(height: 6),
          _OpenConfigLink(label: l10n.remoteOpenSshConfig, onTap: onOpenConfig),
        ],
      ],
    );
  }

  Widget _buildNarrowList(
    BuildContext context,
    AppLocalizations l10n,
    _VisibleHosts visible,
    int selectedIndex,
    _SelectableHost? selectedItem,
    Map<ShortcutActivator, VoidCallback> inputShortcuts,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SizedBox(
            height: 340,
            child: _buildSidebar(
              context,
              l10n,
              visible,
              selectedIndex,
              inputShortcuts,
              wide: false,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            if (selectedItem?.entry != null)
              IdeButton(
                label: l10n.remoteEditServer,
                secondary: true,
                radius: IdeModal.buttonRadius,
                padding: IdeModal.buttonPadding,
                onPressed: () {
                  final entry = selectedItem!.entry!;
                  if (!_canInlineManage && entry.editable) {
                    _legacyEdit(entry.host);
                  } else {
                    setState(() => _narrowDetail = true);
                  }
                },
              ),
            const Spacer(),
            IdeButton(
              label: l10n.commonCancel,
              secondary: true,
              radius: IdeModal.buttonRadius,
              padding: IdeModal.buttonPadding,
              onPressed: _close,
            ),
            const SizedBox(width: 8),
            IdeButton(
              label: l10n.sshSettingsConnect,
              radius: IdeModal.buttonRadius,
              padding: IdeModal.buttonPadding,
              onPressed: selectedItem == null
                  ? null
                  : () => _pick(selectedItem.host),
            ),
          ],
        ),
      ],
    );
  }

  void _setFilter(_HostFilter filter) {
    if (_filter == filter) return;
    setState(() {
      _filter = filter;
      _adding = false;
      _selectedIndex = 0;
      _selectedKey = null;
      _formDirty = false;
      _formKey = GlobalKey<SshServerFormFieldsState>();
    });
    final visible = _computeVisible();
    if (visible.items.isNotEmpty) {
      _selectedKey = visible.items.first.key;
      _prefetchPassword(visible.items.first.entry);
    }
  }

  Widget _buildDetailPane(
    BuildContext context,
    AppLocalizations l10n,
    _VisibleHosts visible,
    _SelectableHost? selectedItem, {
    required bool wide,
  }) {
    if (_adding) {
      return _buildAddPane(context, l10n, wide: wide);
    }
    if (_typed.isEmpty && _isEmptyAll) {
      return _buildEmptyPane(
        context,
        icon: Codicons.remote,
        message: l10n.remoteNoHosts,
        action: _canAdd
            ? IdeButton(
                icon: Codicons.add,
                label: l10n.sshServerAddTitle,
                radius: IdeModal.buttonRadius,
                padding: IdeModal.buttonPadding,
                onPressed: _startAdd,
              )
            : null,
        footerAction: IdeButton(
          label: l10n.sshSettingsConnect,
          radius: IdeModal.buttonRadius,
          padding: IdeModal.buttonPadding,
          onPressed: null,
        ),
      );
    }
    if (visible.showInvalidHost) {
      return _buildEmptyPane(
        context,
        icon: Codicons.warning,
        iconColor: themeColors['editorWarning.foreground'],
        title: l10n.remoteNoMatchingHosts,
        message: l10n.remoteInvalidHost,
        footerAction: IdeButton(
          label: l10n.sshSettingsConnect,
          radius: IdeModal.buttonRadius,
          padding: IdeModal.buttonPadding,
          onPressed: null,
        ),
      );
    }
    if (selectedItem == null) {
      return _buildEmptyPane(
        context,
        icon: Codicons.remote,
        message: l10n.remoteNoMatchingHosts,
        footerAction: IdeButton(
          label: l10n.sshSettingsConnect,
          radius: IdeModal.buttonRadius,
          padding: IdeModal.buttonPadding,
          onPressed: null,
        ),
      );
    }
    if (selectedItem.entry == null) {
      return _buildDirectConnectPane(
        context,
        l10n,
        selectedItem.host,
        wide: wide,
      );
    }
    final entry = selectedItem.entry!;
    if (_canInlineManage && entry.editable) {
      return _buildEditableServerPane(
        context,
        l10n,
        entry,
        isAdded: selectedItem.isAdded,
        wide: wide,
      );
    }
    return _buildSummaryPane(
      context,
      l10n,
      entry,
      isAdded: selectedItem.isAdded,
      wide: wide,
    );
  }

  Widget _buildAddPane(
    BuildContext context,
    AppLocalizations l10n, {
    required bool wide,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DetailHeader(
          leading: !wide
              ? IdeActionButton(
                  icon: Codicons.arrowLeft,
                  tooltip: l10n.commonCancel,
                  size: 24,
                  iconSize: 14,
                  onPressed: _cancelAdd,
                )
              : null,
          title: l10n.sshServerAddTitle,
          trailing: [
            if (!_isEmptyAll && wide)
              _GhostTextAction(label: l10n.commonCancel, onTap: _cancelAdd),
          ],
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: SshServerFormFields(
              key: _formKey,
              address: _addPrefill,
              channelBuild: widget.channelBuild,
              jumps: _jumpChoices,
              labelOf: _labelOf,
              autofocusHost: true,
              onSubmit: () => unawaited(_saveForm(connect: true)),
              onDirtyChanged: (dirty) {
                if (mounted && dirty != _formDirty) {
                  setState(() => _formDirty = dirty);
                }
              },
            ),
          ),
        ),
        _DetailFooter(
          leading: Text(
            l10n.sshServerAddSubtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: SettingsColors.textTertiary,
            ),
          ),
          actions: [
            IdeButton(
              label: l10n.sshServerSave,
              secondary: true,
              radius: IdeModal.buttonRadius,
              padding: IdeModal.buttonPadding,
              onPressed: _saving
                  ? null
                  : () => unawaited(_saveForm(connect: false)),
            ),
            IdeButton(
              label: l10n.sshServerSaveConnect,
              radius: IdeModal.buttonRadius,
              padding: IdeModal.buttonPadding,
              onPressed: _saving
                  ? null
                  : () => unawaited(_saveForm(connect: true)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildEditableServerPane(
    BuildContext context,
    AppLocalizations l10n,
    RemoteHostEntry entry, {
    required bool isAdded,
    required bool wide,
  }) {
    final live = _liveHost(widget.request.hosts, entry.host);
    final isActive =
        live != null &&
        (live.state == SshHostState.connected ||
            live.state == SshHostState.connecting ||
            live.state == SshHostState.reconnecting);
    final hasPassword = _hasPasswordCache[entry.host] ?? false;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DetailHeader(
          leading: !wide
              ? IdeActionButton(
                  icon: Codicons.arrowLeft,
                  tooltip: l10n.settingsBack,
                  size: 24,
                  iconSize: 14,
                  onPressed: () => setState(() => _narrowDetail = false),
                )
              : _StatusDot(host: live),
          title: entry.label,
          statusText: _statusLabel(l10n, live),
          trailing: [
            if (isActive)
              _GhostTextAction(
                label: l10n.sshSettingsDisconnect,
                onTap: () => unawaited(_disconnectHost(entry.host)),
              ),
            if (isAdded && widget.request.onRemove != null)
              IdeActionButton(
                icon: Codicons.trash,
                tooltip: l10n.sidebarRemove,
                size: 26,
                iconSize: 14,
                onPressed: () => unawaited(_removeHost(entry.host)),
              ),
          ],
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (live?.error case final error?) ...[
                  _ErrorBanner(error: error),
                  const SizedBox(height: 12),
                ],
                SshServerFormFields(
                  key: _formKey,
                  host: entry.host,
                  server: entry.server,
                  name: entry.label == entry.host ? null : entry.label,
                  hasPassword: hasPassword,
                  showClaudeModels: RemoteHostSettings.instance
                      .showClaudeModels(entry.host),
                  channelBuild: widget.channelBuild,
                  jumps: _jumpChoices,
                  labelOf: _labelOf,
                  autofocusHost: false,
                  onSubmit: () => unawaited(_activateSelected()),
                  onDirtyChanged: (dirty) {
                    if (mounted && dirty != _formDirty) {
                      setState(() => _formDirty = dirty);
                    }
                  },
                ),
              ],
            ),
          ),
        ),
        _DetailFooter(
          leading: Text(
            l10n.remoteDialogShortcutHint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: SettingsColors.textTertiary,
            ),
          ),
          actions: [
            IdeButton(
              label: l10n.sshServerSave,
              secondary: true,
              radius: IdeModal.buttonRadius,
              padding: IdeModal.buttonPadding,
              onPressed: _formDirty && !_saving
                  ? () => unawaited(_saveForm(connect: false))
                  : null,
            ),
            IdeButton(
              label: _formDirty
                  ? l10n.sshServerSaveConnect
                  : l10n.sshSettingsConnect,
              radius: IdeModal.buttonRadius,
              padding: IdeModal.buttonPadding,
              onPressed: _saving
                  ? null
                  : () => _formDirty
                        ? unawaited(_saveForm(connect: true))
                        : _pick(entry.host),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSummaryPane(
    BuildContext context,
    AppLocalizations l10n,
    RemoteHostEntry entry, {
    required bool isAdded,
    required bool wide,
  }) {
    final live = _liveHost(widget.request.hosts, entry.host);
    final isWsl = RemoteLocation.isWsl(entry.host);
    final isActive =
        live != null &&
        (live.state == SshHostState.connected ||
            live.state == SshHostState.connecting ||
            live.state == SshHostState.reconnecting);
    final info = entry.configInfo;
    final coreOf = widget.request.coreOf;
    final onCoreChanged = widget.request.onCoreChanged;
    final currentCore = (!isWsl && coreOf != null) ? coreOf(entry.host) : null;

    final sourceLabel = isWsl
        ? l10n.remoteSourceWsl
        : entry.isConfig
        ? l10n.remoteSourceConfig
        : l10n.remoteAddedHosts;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DetailHeader(
          leading: !wide
              ? IdeActionButton(
                  icon: Codicons.arrowLeft,
                  tooltip: l10n.settingsBack,
                  size: 24,
                  iconSize: 14,
                  onPressed: () => setState(() => _narrowDetail = false),
                )
              : _StatusDot(host: live),
          title: entry.label,
          statusText: _statusLabel(l10n, live) ?? sourceLabel,
          trailing: [
            if (isActive)
              _GhostTextAction(
                label: l10n.sshSettingsDisconnect,
                onTap: () => unawaited(_disconnectHost(entry.host)),
              ),
            if (entry.editable &&
                !_canInlineManage &&
                widget.request.onEdit != null)
              IdeActionButton(
                icon: Codicons.edit,
                tooltip: l10n.remoteEditServer,
                size: 26,
                iconSize: 14,
                onPressed: () => _legacyEdit(entry.host),
              ),
            if (isAdded && widget.request.onRemove != null)
              IdeActionButton(
                icon: Codicons.trash,
                tooltip: l10n.sidebarRemove,
                size: 26,
                iconSize: 14,
                onPressed: () => unawaited(_removeHost(entry.host)),
              ),
          ],
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (live?.error case final error?) ...[
                  _ErrorBanner(error: error),
                  const SizedBox(height: 12),
                ],
                _InfoGrid(
                  rows: [
                    (l10n.sshServerHost, info?.hostName ?? entry.address),
                    if (info?.port case final port?) (l10n.sshServerPort, port),
                    if (info?.user case final user?) (l10n.sshServerUser, user),
                    if (info?.proxyJump case final jump?)
                      (l10n.sshServerJump, jump),
                    if (info?.identityFile case final key?)
                      (l10n.sshServerAuthKey, key),
                  ],
                ),
                const SizedBox(height: 12),
                SshServerHint(
                  isWsl ? l10n.remoteWslHint : l10n.remoteConfigManagedHint,
                  top: 0,
                ),
                if (currentCore != null && onCoreChanged != null) ...[
                  const SizedBox(height: 18),
                  SshServerField(
                    label: l10n.sshServerCore,
                    trailing: SshServerSegments<SshCore>(
                      value: currentCore,
                      options: [
                        (SshCore.auto, l10n.sshServerCoreAuto),
                        (
                          SshCore.builtin,
                          l10n.generalSettingsClaudeCoreBuiltin,
                        ),
                        (SshCore.cli, l10n.generalSettingsClaudeCoreCli),
                      ],
                      onChanged: (core) {
                        onCoreChanged(entry.host, core);
                        setState(() {});
                      },
                    ),
                    child: SshServerHint(switch (currentCore) {
                      SshCore.auto => l10n.sshServerCoreAutoHint,
                      SshCore.builtin => l10n.sshServerCoreBuiltinHint,
                      SshCore.cli => l10n.sshServerCoreCliHint,
                    }, top: 0),
                  ),
                ],
                if (!widget.channelBuild &&
                    (currentCore ?? entry.server?.core) != SshCore.builtin) ...[
                  const SizedBox(height: 16),
                  SshServerField(
                    label: l10n.remoteBuiltinModels,
                    trailing: Padding(
                      padding: const EdgeInsets.only(left: 12),
                      child: SettingsSwitch(
                        value: RemoteHostSettings.instance.showClaudeModels(
                          entry.host,
                        ),
                        semanticLabel: l10n.remoteBuiltinModels,
                        onChanged: (on) {
                          RemoteHostSettings.instance.setShowClaudeModels(
                            entry.host,
                            on,
                          );
                          setState(() {});
                        },
                      ),
                    ),
                    child: SshServerHint(
                      l10n.remoteBuiltinModelsDetail,
                      top: 0,
                    ),
                  ),
                ],
                if (entry.isConfig && widget.request.onOpenConfig != null) ...[
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: IdeButton(
                      label: l10n.remoteOpenSshConfig,
                      secondary: true,
                      radius: IdeModal.buttonRadius,
                      padding: IdeModal.buttonPadding,
                      onPressed: widget.request.onOpenConfig,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        _DetailFooter(
          leading: Text(
            l10n.remoteDialogShortcutHint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: SettingsColors.textTertiary,
            ),
          ),
          actions: [
            IdeButton(
              label: l10n.sshSettingsConnect,
              radius: IdeModal.buttonRadius,
              padding: IdeModal.buttonPadding,
              onPressed: () => _pick(entry.host),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDirectConnectPane(
    BuildContext context,
    AppLocalizations l10n,
    String target, {
    required bool wide,
  }) {
    final split = splitAddress(target);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DetailHeader(
          leading: !wide
              ? IdeActionButton(
                  icon: Codicons.arrowLeft,
                  tooltip: l10n.settingsBack,
                  size: 24,
                  iconSize: 14,
                  onPressed: () => setState(() => _narrowDetail = false),
                )
              : Icon(
                  Codicons.plug,
                  size: 15,
                  color: SettingsColors.textSecondary,
                ),
          title: l10n.remoteConnectTo(target),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _InfoGrid(
                  rows: [
                    (l10n.sshServerHost, split.host),
                    if (split.port case final port?)
                      (l10n.sshServerPort, '$port'),
                    if (split.user case final user?) (l10n.sshServerUser, user),
                  ],
                ),
                const SizedBox(height: 10),
                SshServerHint(l10n.remoteDirectConnectSubtitle, top: 0),
              ],
            ),
          ),
        ),
        _DetailFooter(
          leading: Text(
            l10n.remoteDialogShortcutHint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: SettingsColors.textTertiary,
            ),
          ),
          actions: [
            if (_canAdd)
              IdeButton(
                label: l10n.sshServerAddTitle,
                secondary: true,
                radius: IdeModal.buttonRadius,
                padding: IdeModal.buttonPadding,
                onPressed: () => _startAdd(prefill: target),
              ),
            IdeButton(
              label: l10n.sshSettingsConnect,
              radius: IdeModal.buttonRadius,
              padding: IdeModal.buttonPadding,
              onPressed: () => _pick(target),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildEmptyPane(
    BuildContext context, {
    required IconData icon,
    Color? iconColor,
    String? title,
    required String message,
    Widget? action,
    Widget? footerAction,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: 24,
                    color: iconColor ?? SettingsColors.textTertiary,
                  ),
                  if (title != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: SettingsColors.textPrimary,
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: SettingsColors.textSecondary,
                    ),
                  ),
                  if (action != null) ...[const SizedBox(height: 14), action],
                ],
              ),
            ),
          ),
        ),
        if (footerAction != null) _DetailFooter(actions: [footerAction]),
      ],
    );
  }

  static String? _statusLabel(AppLocalizations l10n, SshHost? live) {
    if (live == null) return null;
    return switch (live.state) {
      SshHostState.idle => null,
      SshHostState.connected => l10n.sidebarHostConnected,
      SshHostState.connecting ||
      SshHostState.reconnecting => l10n.sidebarHostConnecting,
      SshHostState.failed => l10n.sidebarHostDisconnected,
    };
  }
}

class _SelectableHost {
  const _SelectableHost({
    required this.host,
    required this.key,
    required this.entry,
    required this.isAdded,
  });

  final String host;
  final String key;
  final RemoteHostEntry? entry;
  final bool isAdded;
}

class _VisibleHosts {
  const _VisibleHosts({
    required this.added,
    required this.config,
    required this.wsl,
    required this.showDirectConnect,
    required this.showInvalidHost,
    required this.items,
  });

  final List<RemoteHostEntry> added;
  final List<RemoteHostEntry> config;
  final List<RemoteHostEntry> wsl;
  final bool showDirectConnect;
  final bool showInvalidHost;
  final List<_SelectableHost> items;
}

/// Compact horizontal filter chip matching SearchPalette's filter bar.
class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: label,
    child: HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: OpticalControlSurface(
          tier: selected
              ? OpticalControlTier.chip
              : OpticalControlTier.menuTrigger,
          borderRadius: BorderRadius.circular(6),
          hovered: hovered,
          selected: selected,
          softPillHover: true,
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          fallbackDecoration: BoxDecoration(
            color: selected
                ? themeColors['toolbar.activeBackground']
                : hovered
                ? AppColors.hover
                : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: selected || (ThemeSurfaceStyle.current != null && hovered)
                  ? AppColors.textPrimary
                  : AppColors.textMuted,
            ),
          ),
        ),
      ),
    ),
  );
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
    child: Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: SettingsColors.textTertiary,
      ),
    ),
  );
}

/// Compact flat host row sitting directly on the left island canvas.
/// Uses timestamp-based double-click detection so single-click selection
/// updates the right island pane with zero 300ms gesture-arena lag.
class _SidebarHostRow extends StatefulWidget {
  const _SidebarHostRow({
    super.key,
    required this.entry,
    required this.liveHost,
    required this.selected,
    required this.onTap,
    required this.onDoubleTap,
  });

  final RemoteHostEntry entry;
  final SshHost? liveHost;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;

  @override
  State<_SidebarHostRow> createState() => _SidebarHostRowState();
}

class _SidebarHostRowState extends State<_SidebarHostRow> {
  DateTime? _lastTap;

  void _handleTap() {
    final now = DateTime.now();
    final previous = _lastTap;
    if (previous != null &&
        now.difference(previous) <= const Duration(milliseconds: 350)) {
      _lastTap = null;
      widget.onDoubleTap();
      return;
    }
    _lastTap = now;
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final selected = widget.selected;
    final foreground = selected
        ? IdeListColors.activeSelectionForeground
        : SettingsColors.textPrimary;
    final muted = selected
        ? IdeListColors.activeSelectionForeground.withValues(alpha: 0.72)
        : SettingsColors.textSecondary;
    final showAddress = entry.address != entry.label;

    return Semantics(
      button: true,
      selected: selected,
      label: entry.label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _handleTap,
          child: OpticalControlSurface(
            tier: OpticalControlTier.row,
            hovered: hovered,
            selected: selected,
            showLeftSelectionArc: selected,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            borderRadius: BorderRadius.circular(6),
            fallbackDecoration: BoxDecoration(
              color: selected
                  ? IdeListColors.activeSelection
                  : hovered
                  ? IdeListColors.hover
                  : null,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              crossAxisAlignment: showAddress
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: showAddress ? 3 : 0),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: Center(
                      child: entry.icon ?? _StatusDot(host: widget.liveHost),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        entry.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 16 / 12.5,
                          fontWeight: selected
                              ? FontWeight.w500
                              : FontWeight.w400,
                          color: foreground,
                        ),
                      ),
                      if (showAddress)
                        Text(
                          entry.address,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            height: 14 / 11,
                            color: muted,
                          ),
                        ),
                    ],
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

class _DirectConnectRow extends StatelessWidget {
  const _DirectConnectRow({
    super.key,
    required this.target,
    required this.selected,
    required this.onTap,
  });

  final String target;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final foreground = selected
        ? IdeListColors.activeSelectionForeground
        : SettingsColors.textPrimary;
    final muted = selected
        ? IdeListColors.activeSelectionForeground.withValues(alpha: 0.72)
        : SettingsColors.textSecondary;

    return Semantics(
      button: true,
      selected: selected,
      label: l10n.remoteConnectTo(target),
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: OpticalControlSurface(
            tier: OpticalControlTier.row,
            hovered: hovered,
            selected: selected,
            showLeftSelectionArc: selected,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            borderRadius: BorderRadius.circular(6),
            fallbackDecoration: BoxDecoration(
              color: selected
                  ? IdeListColors.activeSelection
                  : hovered
                  ? IdeListColors.hover
                  : null,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              children: [
                Icon(Codicons.plug, size: 14, color: foreground),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.remoteConnectTo(target),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: foreground,
                        ),
                      ),
                      Text(
                        l10n.remoteDirectConnectSubtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: muted),
                      ),
                    ],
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

class _OpenConfigLink extends StatelessWidget {
  const _OpenConfigLink({required this.label, required this.onTap});

  final String label;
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
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        borderRadius: BorderRadius.circular(6),
        fallbackDecoration: BoxDecoration(
          color: hovered ? IdeListColors.hover : null,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          children: [
            Icon(
              Codicons.fileCode,
              size: 13,
              color: hovered
                  ? SettingsColors.textPrimary
                  : SettingsColors.textSecondary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: hovered
                      ? SettingsColors.textPrimary
                      : SettingsColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.host});

  final SshHost? host;

  @override
  Widget build(BuildContext context) {
    final live = host;
    if (live == null) {
      return Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: SettingsColors.textTertiary.withValues(
              alpha: SettingsColors.textTertiary.a * 0.7,
            ),
            width: 1.2,
          ),
        ),
      );
    }
    return switch (live.state) {
      SshHostState.idle => Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: SettingsColors.textTertiary.withValues(
              alpha: SettingsColors.textTertiary.a * 0.7,
            ),
            width: 1.2,
          ),
        ),
      ),
      SshHostState.connecting || SshHostState.reconnecting => IdeSpinning(
        Icon(
          Codicons.loading,
          size: 12,
          color: themeColors['descriptionForeground'],
        ),
      ),
      SshHostState.connected => Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: themeColors['testing.iconPassed'],
        ),
      ),
      SshHostState.failed => Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: live.error != null
              ? themeColors['errorForeground']
              : SettingsColors.textTertiary.withValues(
                  alpha: SettingsColors.textTertiary.a * 0.6,
                ),
        ),
      ),
    };
  }
}

class _DetailHeader extends StatelessWidget {
  const _DetailHeader({
    this.leading,
    required this.title,
    this.statusText,
    this.trailing = const [],
  });

  final Widget? leading;
  final String title;
  final String? statusText;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) => Container(
    height: 42,
    padding: const EdgeInsets.fromLTRB(16, 0, 14, 0),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: IdeModal.dividerColor)),
    ),
    child: Row(
      children: [
        if (leading case final leading?) ...[leading, const SizedBox(width: 8)],
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: SettingsColors.textPrimary,
                  ),
                ),
              ),
              if (statusText case final status? when status.isNotEmpty) ...[
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: SettingsColors.textTertiary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (trailing.isNotEmpty) const SizedBox(width: 8),
        for (final (i, widget) in trailing.indexed) ...[
          if (i > 0) const SizedBox(width: 4),
          widget,
        ],
      ],
    ),
  );
}

class _DetailFooter extends StatelessWidget {
  const _DetailFooter({this.leading, required this.actions});

  final Widget? leading;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(16, 10, 14, 10),
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: IdeModal.dividerColor)),
    ),
    child: Row(
      children: [
        if (leading case final leading?) Expanded(child: leading),
        if (leading == null) const Spacer(),
        const SizedBox(width: 12),
        for (final (i, action) in actions.indexed) ...[
          if (i > 0) const SizedBox(width: 8),
          action,
        ],
      ],
    ),
  );
}

class _GhostTextAction extends StatelessWidget {
  const _GhostTextAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: OpticalControlSurface(
        tier: OpticalControlTier.ghost,
        hovered: hovered,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        borderRadius: BorderRadius.circular(5),
        fallbackDecoration: BoxDecoration(
          color: hovered ? SettingsColors.hover : null,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: hovered
                ? SettingsColors.textPrimary
                : SettingsColors.textSecondary,
          ),
        ),
      ),
    ),
  );
}

class _InfoGrid extends StatelessWidget {
  const _InfoGrid({required this.rows});

  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: AppColors.background,
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: IdeModal.dividerColor),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, (label, value)) in rows.indexed) ...[
          if (i > 0) Container(height: 1, color: IdeModal.dividerColor),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                SizedBox(
                  width: 96,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: SettingsColors.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SelectableText(
                    value,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: SettingsColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    ),
  );
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.error});

  final Object error;

  @override
  Widget build(BuildContext context) {
    final (summary, detail) = sshErrorText(error, context.l10n);
    final text = summary ?? detail ?? '$error';
    final errorColor = themeColors['errorForeground'];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: errorColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: errorColor.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Codicons.error, size: 14, color: errorColor),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12, height: 1.4, color: errorColor),
            ),
          ),
        ],
      ),
    );
  }
}
