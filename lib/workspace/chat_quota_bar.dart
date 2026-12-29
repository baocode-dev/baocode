import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat/chat_session.dart';
import '../chat/floating/floating_layer.dart';
import '../chat/panels/limit_reset_panel.dart' show resetTime;
import '../chat/widgets/hover_builder.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_menu.dart' show IdeMenuColors;
import '../kernel/agent_kernel.dart' show KernelCapability, KernelChoiceKind;
import '../kernel/kernel_types.dart' show KernelOption;
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../l10n/l10n.dart';
import '../models/codex/codex_quota_format.dart';
import '../models/codex/codex_service.dart';
import '../models/codex/codex_usage.dart';
import '../models/model_provider.dart';
import '../models/model_providers.dart';
import '../models/model_runtime.dart' show codexService;
import '../models/plugin_quota_windows.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;

/// Under the composer: its branch and, on a model of ChatGPT accounts,
/// how much quota is left: the conversation's account's, and how many
/// can take a request; a click lists them all.
///
/// Kept fresh while shown: the account a reply came from by its headers,
/// the others asked again each [CodexService.usageMaxAge], and as a
/// window of one starts over.
typedef _PluginQuotaTarget = ({
  KernelPluginManager manager,
  String pluginId,
  String? modelId,
  String? host,
});

bool _pluginHasQuota(
  KernelPluginManager manager,
  String pluginId,
  String? host,
) {
  final record = manager.findByKernelId(pluginId);
  if (record != null) {
    if (!record.enabled) return false;
    if (record.manifest.capabilities.contains(KernelCapability.quota) ||
        record.manifest.capabilities.contains(KernelCapability.accounts)) {
      return true;
    }
  }
  final canonicalId = record?.id ?? pluginId;
  return manager.quotaOf(canonicalId, host: host) != null ||
      manager.accountsOf(canonicalId, host: host) != null;
}

bool _pluginUsesAccounts(
  KernelPluginManager manager,
  String pluginId,
  String? host,
) {
  final record = manager.findByKernelId(pluginId);
  if (record != null &&
      record.enabled &&
      record.manifest.capabilities.contains(KernelCapability.accounts)) {
    return true;
  }
  return manager.accountsOf(record?.id ?? pluginId, host: host) != null;
}

class ChatQuotaBar extends StatefulWidget {
  const ChatQuotaBar({
    super.key,
    required this.session,
    required this.branch,
    this.providers,
    this.codex,
    this.plugins,
  });

  final ChatSession session;
  final Widget branch;
  final ModelProviders? providers;
  final CodexService? codex;
  final KernelPluginManager? plugins;

  @override
  State<ChatQuotaBar> createState() => _ChatQuotaBarState();
}

class _ChatQuotaBarState extends State<ChatQuotaBar>
    with WidgetsBindingObserver {
  late ModelProviders _providers;
  late CodexService _codex;
  KernelPluginManager? _plugins;
  Listenable? _pluginQuotaChanges;

  /// The provider of the model picked, when its accounts are shown.
  String? _providerId;

  /// The plugin (`<pluginId>\u0000<host>`) picked, when its quota is shown.
  String? _pluginKey;
  String? _modelId;
  Timer? _poll;
  Timer? _reset;
  bool _hidden = false;
  final ValueNotifier<bool> _refreshing = ValueNotifier<bool>(false);
  int _refreshingCount = 0;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listen();
  }

  void _listen() {
    _providers = widget.providers ?? ModelProviders.current;
    _codex = widget.codex ?? codexService;
    widget.session.addListener(_sessionChanged);
    _providers.addListener(_providersChanged);
    _codex.addListener(_quotaChanged);
    KernelPluginManager.currentChanges.addListener(_currentPluginsChanged);
    _attachPlugins(widget.plugins ?? KernelPluginManager.current);
    _providerId = _provider?.id;
    _pluginKey = _pluginKeyOf(_pluginTarget);
    _modelId = _model;
    _watch();
  }

  void _attachPlugins(KernelPluginManager? next) {
    if (identical(_plugins, next)) return;
    _detachPlugins();
    _plugins = next;
    if (next == null) return;
    next.addListener(_pluginsChanged);
    _pluginQuotaChanges = next.quotaChanges;
    _pluginQuotaChanges!.addListener(_quotaChanged);
  }

  void _detachPlugins() {
    _plugins?.removeListener(_pluginsChanged);
    _pluginQuotaChanges?.removeListener(_quotaChanged);
    _plugins = null;
    _pluginQuotaChanges = null;
  }

  void _unlisten(ChatSession session) {
    session.removeListener(_sessionChanged);
    _providers.removeListener(_providersChanged);
    _codex.removeListener(_quotaChanged);
    KernelPluginManager.currentChanges.removeListener(_currentPluginsChanged);
    _detachPlugins();
  }

  @override
  void didUpdateWidget(ChatQuotaBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session ||
        oldWidget.providers != widget.providers ||
        oldWidget.codex != widget.codex ||
        oldWidget.plugins != widget.plugins) {
      _unlisten(oldWidget.session);
      _listen();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _unlisten(widget.session);
    _poll?.cancel();
    _reset?.cancel();
    _refreshing.dispose();
    super.dispose();
  }

  /// The provider of the model picked, when it has quota shown here
  /// (ChatGPT or Antigravity Cloud Code accounts).
  ModelProvider? get _provider {
    final raw = widget.session.selected(KernelChoiceKind.model);
    if (parsePluginModelRef(raw) != null) return null;
    final ref = parseModelRef(raw);
    return switch (_providers.provider(ref?.provider)) {
      final provider?
          when provider.protocol.usesAccounts && provider.accounts.isNotEmpty =>
        provider,
      _ => null,
    };
  }

  /// The plugin of the model picked, when it supports or reports quota.
  _PluginQuotaTarget? get _pluginTarget {
    final manager = _plugins;
    if (manager == null) return null;
    final ref = parsePluginModelRef(
      widget.session.selected(KernelChoiceKind.model),
    );
    if (ref == null) return null;
    // Plugins run locally on desktop even for remote SSH/WSL projects.
    const String? host = null;
    final record = manager.findByKernelId(ref.pluginId);
    final canonicalId = record?.id ?? ref.pluginId;
    if (!_pluginHasQuota(manager, canonicalId, host)) return null;
    return (
      manager: manager,
      pluginId: canonicalId,
      modelId: ref.modelId,
      host: host,
    );
  }

  static String? _pluginKeyOf(_PluginQuotaTarget? target) =>
      target == null ? null : '${target.pluginId}\u0000${target.host ?? ''}';

  /// The model picked, by its id at its provider or plugin.
  String? get _model {
    final raw = widget.session.selected(KernelChoiceKind.model);
    if (parsePluginModelRef(raw) case final ref?) return ref.modelId;
    return parseModelRef(raw)?.model;
  }

  /// The session tells of each streamed word: only another provider, plugin, or
  /// model picked matters here (the windows shown are the model's, where
  /// an account's quota is of some); the account a reply took, the quota
  /// tells.
  void _sessionChanged() {
    final id = _provider?.id;
    final pluginKey = _pluginKeyOf(_pluginTarget);
    final model = _model;
    if (id == _providerId && pluginKey == _pluginKey && model == _modelId) {
      return;
    }
    _modelId = model;
    if (id == _providerId && pluginKey == _pluginKey) {
      setState(() {});
      return;
    }
    _providerId = id;
    _pluginKey = pluginKey;
    setState(() {});
    _watch();
  }

  /// An account added or taken out of use: its quota asked for.
  void _providersChanged() {
    _providerId = _provider?.id;
    setState(() {});
    _watch();
  }

  void _currentPluginsChanged() {
    if (widget.plugins != null || !mounted) return;
    _attachPlugins(KernelPluginManager.current);
    _pluginsChanged();
  }

  void _pluginsChanged() {
    final nextKey = _pluginKeyOf(_pluginTarget);
    final changedTarget = nextKey != _pluginKey;
    _pluginKey = nextKey;
    if (mounted) setState(() {});
    if (changedTarget) _watch();
  }

  /// One learned may start over at another time.
  void _quotaChanged() {
    if (!mounted) return;
    setState(() {});
    _watch(ask: false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final hidden =
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if (hidden == _hidden) return;
    _hidden = hidden;
    _watch();
  }

  /// Asks for the quota not known or old ([ask]), and times the next
  /// asking: every [CodexService.usageMaxAge], and as the first window
  /// starts over. None while the app is hidden.
  void _watch({bool ask = true}) {
    final provider = _provider;
    final plugin = provider == null ? _pluginTarget : null;
    if ((provider == null && plugin == null) || _hidden) {
      _poll?.cancel();
      _poll = null;
      _reset?.cancel();
      _reset = null;
      return;
    }
    if (ask) {
      if (provider != null) {
        unawaited(_refreshProvider(provider));
      } else if (plugin != null) {
        final key = _pluginKeyOf(plugin);
        // Defer out of initState/didUpdateWidget/listener ticks because
        // KernelPluginManager.refreshPluginQuota notifies synchronously.
        scheduleMicrotask(() {
          if (!mounted || _hidden || _pluginKeyOf(_pluginTarget) != key) return;
          unawaited(_refreshPlugin(plugin));
        });
      }
    }
    _poll ??= Timer.periodic(CodexService.usageMaxAge, (_) {
      if (_provider case final p?) {
        unawaited(_refreshProvider(p));
      } else if (_pluginTarget case final t?) {
        unawaited(_refreshPlugin(t));
      }
    });
    _reset?.cancel();
    _reset = null;
    final now = DateTime.now();
    DateTime? next;
    if (plugin != null) {
      final accounts = plugin.manager.accountsOf(
        plugin.pluginId,
        host: plugin.host,
      );
      if (accounts != null && accounts.accounts.isNotEmpty) {
        for (final account in accounts.accounts) {
          final acctQuota = account.quotaSnapshot;
          for (final at in [
            ?account.limitedUntilDateTime,
            for (final window
                in acctQuota == null
                    ? const <CodexWindow>[]
                    : pluginQuotaWindows(acctQuota))
              ?window.resetsAt,
          ]) {
            if (at.isAfter(now) && (next == null || at.isBefore(next))) {
              next = at;
            }
          }
        }
      } else {
        final quota = plugin.manager.quotaOf(
          plugin.pluginId,
          host: plugin.host,
        );
        for (final window
            in quota == null
                ? const <CodexWindow>[]
                : pluginQuotaWindows(quota)) {
          if (window.resetsAt case final at?
              when at.isAfter(now) && (next == null || at.isBefore(next))) {
            next = at;
          }
        }
      }
    } else if (provider != null) {
      for (final account in provider.accounts) {
        for (final at in [
          ?_codex.limitedUntil(provider.id, account.id),
          for (final window
              in _codex.usage(provider.id, account.id)?.windows ??
                  const <CodexWindow>[])
            ?window.resetsAt,
        ]) {
          if (at.isAfter(now) && (next == null || at.isBefore(next))) next = at;
        }
      }
    }
    // Further on, the poll is there first.
    if (next != null && next.difference(now) < CodexService.usageMaxAge) {
      _reset = Timer(next.difference(now) + const Duration(seconds: 2), () {
        _reset = null;
        if (!mounted) return;
        setState(() {});
        _watch();
      });
    }
  }

  Future<void> _refreshPlugin(
    _PluginQuotaTarget plugin, {
    bool force = false,
  }) async {
    if (_pluginUsesAccounts(plugin.manager, plugin.pluginId, plugin.host)) {
      await plugin.manager
          .refreshPluginAccounts(
            plugin.pluginId,
            refresh: force,
            host: plugin.host,
          )
          .catchError((Object error) {
            debugPrint(
              'Accounts of plugin ${plugin.pluginId} not asked: $error',
            );
            return null;
          });
      return;
    }
    await plugin.manager
        .refreshPluginQuota(plugin.pluginId, force: force, host: plugin.host)
        .catchError((Object error) {
          debugPrint('Quota of plugin ${plugin.pluginId} not asked: $error');
          return null;
        });
  }

  Future<void> _refreshProvider(
    ModelProvider provider, {
    bool force = false,
  }) async {
    await _codex.refreshUsage(provider, force: force).catchError((
      Object error,
    ) {
      // Each account's failure is kept as its error.
      debugPrint('Quota of ${provider.name} not asked: $error');
    });
  }

  Future<void> _refreshManual(
    ModelProvider? provider,
    _PluginQuotaTarget? plugin,
  ) async {
    if (provider == null && plugin == null) return;
    _refreshingCount++;
    if (!_disposed) _refreshing.value = true;
    try {
      if (provider != null) {
        await _refreshProvider(provider, force: true);
      } else if (plugin != null) {
        await _refreshPlugin(plugin, force: true);
      }
    } finally {
      _refreshingCount--;
      if (!_disposed) _refreshing.value = _refreshingCount > 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = _provider;
    final plugin = provider == null ? _pluginTarget : null;
    if (provider == null && plugin == null) return widget.branch;
    final sessionOptions =
        widget.session.models?.options ?? const <KernelOption>[];
    return LayoutBuilder(
      builder: (context, constraints) => Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 4,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.min(240, constraints.maxWidth),
            ),
            child: widget.branch,
          ),
          Padding(
            padding: const EdgeInsets.only(left: 2),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth - 2),
              child: _QuotaPill(
                provider: provider,
                plugin: plugin,
                codex: _codex,
                session: widget.session.sessionId,
                model: _model,
                rawModel: widget.session.selected(KernelChoiceKind.model),
                sessionOptions: sessionOptions,
                refreshing: _refreshing,
                onRefresh: () => _refreshManual(provider, plugin),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// How much the conversation's account has left; a click lists them all.
class _QuotaPill extends StatefulWidget {
  const _QuotaPill({
    required this.provider,
    required this.plugin,
    required this.codex,
    required this.session,
    required this.model,
    required this.rawModel,
    required this.sessionOptions,
    required this.refreshing,
    required this.onRefresh,
  });

  final ModelProvider? provider;
  final _PluginQuotaTarget? plugin;
  final CodexService codex;
  final String? session;

  /// The model picked: where an account's quota is of some models
  /// (Antigravity's groups), only those it draws on show.
  final String? model;
  final String? rawModel;
  final List<KernelOption> sessionOptions;
  final ValueListenable<bool> refreshing;
  final Future<void> Function() onRefresh;

  @override
  State<_QuotaPill> createState() => _QuotaPillState();
}

class _QuotaPillState extends State<_QuotaPill> {
  final _tapRegion = Object();
  final _focus = FocusNode(skipTraversal: true);
  bool _open = false;

  void _setOpen(bool open) {
    if (_open == open) return;
    setState(() => _open = open);
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  /// Each account's short name: its address's before the @, numbered
  /// where two are alike.
  static Map<String, String> _names(List<ProviderAccount> accounts) {
    String short(ProviderAccount account) {
      final name = account.displayName.split('@').first;
      return name.characters.length > 16
          ? '${name.characters.take(15)}…'
          : name;
    }

    final names = [for (final account in accounts) short(account)];
    return {
      for (final (index, account) in accounts.indexed)
        account.id: names.where((name) => name == names[index]).length > 1
            ? '${names[index]} (${index + 1})'
            : names[index],
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    final provider = widget.provider;
    final plugin = widget.plugin;
    final codex = widget.codex;
    final now = DateTime.now();
    final String heading;
    final String label;
    final bool warn;
    if (plugin != null) {
      final manager = plugin.manager;
      final record = manager.findByKernelId(plugin.pluginId);
      heading =
          record?.manifest.labelFor(locale) ??
          manager.endpointOf(plugin.pluginId)?.label ??
          plugin.pluginId;
      final options = <KernelOption>[
        ...manager.cachedModelsOf(plugin.pluginId, host: plugin.host),
        ...widget.sessionOptions,
      ];
      final accountsSnap = manager.accountsOf(
        plugin.pluginId,
        host: plugin.host,
      );
      if (accountsSnap != null && accountsSnap.accounts.isNotEmpty) {
        final inUse = [
          for (final account in accountsSnap.accounts)
            if (account.enabled &&
                account.status != PluginAccountStatus.signedOut)
              account,
        ];
        DateTime? untilFor(PluginAccountInfo account) {
          final acctQuota = account.quotaSnapshot;
          final w = acctQuota == null
              ? const <CodexWindow>[]
              : pluginQuotaWindowsFor(
                  acctQuota,
                  widget.rawModel ?? widget.model,
                  options: options,
                  locale: locale,
                );
          final wu = pluginQuotaLimitedUntil(w, now);
          final eu = account.limitedUntilDateTime;
          if (eu != null && eu.isAfter(now)) {
            return wu == null || eu.isAfter(wu) ? eu : wu;
          }
          return wu;
        }

        final free = inUse.where((a) => untilFor(a) == null).length;
        DateTime? back;
        if (inUse.isNotEmpty && free == 0) {
          for (final a in inUse) {
            final u = untilFor(a);
            if (u != null && (back == null || u.isBefore(back))) back = u;
          }
        }
        final current =
            accountsSnap.activeAccount ??
            (inUse.isNotEmpty ? inUse.first : null);
        if (back != null) {
          warn = true;
          label = l10n.quotaBarAllOut(
            resetTime(back.toLocal(), l10n, now: now),
          );
        } else if (current == null) {
          warn = true;
          label = l10n.quotaBarNone;
        } else {
          final acctQuota = current.quotaSnapshot;
          final windows = acctQuota == null
              ? const <CodexWindow>[]
              : pluginQuotaWindowsFor(
                  acctQuota,
                  widget.rawModel ?? widget.model,
                  options: options,
                  locale: locale,
                );
          final codexUsage = acctQuota == null
              ? null
              : pluginQuotaToCodexUsage(acctQuota, locale: locale, now: now);
          final shortLabel = current.label.characters.length > 16
              ? '${current.label.characters.take(15)}…'
              : current.label;
          label = [
            if (accountsSnap.accounts.length > 1) shortLabel,
            if (codexUsage == null || windows.isEmpty)
              l10n.modelsAccountQuotaUnknown
            else
              for (final (i, window) in windows.indexed)
                l10n.quotaBarWindowLeft(
                  quotaLabelBeforeText(
                    l10n,
                    _windowName(l10n, codexUsage, window, i),
                  ),
                  window.leftPercent.round(),
                ),
            if (inUse.length > 1) l10n.quotaBarAvailable(free, inUse.length),
          ].join(' · ');
          warn = windows.any((window) => window.usedPercent >= 90);
        }
      } else {
        final quota = manager.quotaOf(plugin.pluginId, host: plugin.host);
        final windows = quota == null
            ? const <CodexWindow>[]
            : pluginQuotaWindowsFor(
                quota,
                widget.rawModel ?? widget.model,
                options: options,
                locale: locale,
              );
        final until = pluginQuotaLimitedUntil(windows, now);
        if (until != null) {
          warn = true;
          label = l10n.quotaBarBackAt(
            resetTime(until.toLocal(), l10n, now: now),
          );
        } else if (quota == null || windows.isEmpty) {
          warn = false;
          label = l10n.modelsAccountQuotaUnknown;
        } else {
          final codexUsage = pluginQuotaToCodexUsage(
            quota,
            locale: locale,
            now: now,
          );
          label = [
            for (final (i, window) in windows.indexed)
              l10n.quotaBarWindowLeft(
                quotaLabelBeforeText(
                  l10n,
                  _windowName(l10n, codexUsage, window, i),
                ),
                window.leftPercent.round(),
              ),
          ].join(' · ');
          warn = windows.any((window) => window.usedPercent >= 90);
        }
      }
    } else {
      final activeProvider = provider!;
      heading = activeProvider.name;
      final inUse = [
        for (final account in activeProvider.accounts)
          if (account.enabled &&
              !codex.signedOut(activeProvider.id, account.id))
            account,
      ];
      final free = inUse
          .where(
            (account) =>
                codex.limitedUntilFor(
                  activeProvider.id,
                  account.id,
                  model: widget.model,
                ) ==
                null,
          )
          .length;
      final current = codex.accountForModel(
        activeProvider,
        session: widget.session,
        model: widget.model,
      );
      final back = codex.backAtFor(activeProvider, model: widget.model);
      final usage = current == null
          ? null
          : codex.usage(activeProvider.id, current.id);
      if (back != null) {
        warn = true;
        label = l10n.quotaBarAllOut(resetTime(back.toLocal(), l10n, now: now));
      } else if (current == null) {
        warn = true;
        label = l10n.quotaBarNone;
      } else {
        label = [
          if (activeProvider.accounts.length > 1)
            ?_names(activeProvider.accounts)[current.id],
          if (usage == null || usage.windows.isEmpty)
            l10n.modelsAccountQuotaUnknown
          else
            for (final (i, window) in usage.windowsFor(widget.model).indexed)
              l10n.quotaBarWindowLeft(
                quotaLabelBeforeText(l10n, _windowName(l10n, usage, window, i)),
                window.leftPercent.round(),
              ),
          if (inUse.length > 1) l10n.quotaBarAvailable(free, inUse.length),
        ].join(' · ');
        warn = (usage?.windowsFor(widget.model) ?? const <CodexWindow>[]).any(
          (window) => window.usedPercent >= 90,
        );
      }
    }
    final color = warn ? AppColors.caution : AppColors.textFaint;
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    Widget pill = HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => OpticalControlSurface(
        tier: OpticalControlTier.menuTrigger,
        hovered: hovered,
        selected: _open,
        height: 22,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        borderRadius: BorderRadius.circular(11),
        fallbackDecoration: BoxDecoration(
          color: _open
              ? colors['toolbar.activeBackground']
              : hovered
              ? colors['toolbar.hoverBackground']
              : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              warn ? Codicons.warning : Codicons.dashboard,
              size: 13,
              color: !warn && style != null && (_open || hovered)
                  ? AppColors.textPrimary
                  : color,
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: !warn && style != null && (_open || hovered)
                      ? AppColors.textPrimary
                      : color,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    pill = FocusableActionDetector(
      focusNode: _focus,
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      actions: {
        DismissIntent: CallbackAction<DismissIntent>(
          onInvoke: (_) {
            _setOpen(false);
            return null;
          },
        ),
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          _focus.requestFocus();
          _setOpen(!_open);
        },
        child: Semantics(
          button: true,
          label: '$heading: $label',
          excludeSemantics: true,
          child: pill,
        ),
      ),
    );
    return FloatingLayer(
      visible: _open,
      tapRegionGroupId: _tapRegion,
      onTapOutside: () => _setOpen(false),
      builder: (context) => _QuotaPanel(
        provider: provider,
        plugin: plugin,
        codex: codex,
        session: widget.session,
        model: widget.model,
        rawModel: widget.rawModel,
        sessionOptions: widget.sessionOptions,
        refreshing: widget.refreshing,
        onRefresh: widget.onRefresh,
      ),
      child: TapRegion(groupId: _tapRegion, child: pill),
    );
  }
}

/// [window]'s name, the [index]th of [usage]'s shown: as long as it is,
/// and of what; else the shorter or the longer.
String _windowName(
  AppLocalizations l10n,
  CodexUsage usage,
  CodexWindow window,
  int index,
) => quotaWindowLabel(
  l10n,
  window,
  fallback: identical(window, usage.secondary) || index > 0
      ? l10n.modelsQuotaLongWindow
      : l10n.modelsQuotaShortWindow,
);

/// Each account, how much of each window it has left and when that
/// starts over; the conversation's marked.
class _QuotaPanel extends StatelessWidget {
  const _QuotaPanel({
    required this.provider,
    required this.plugin,
    required this.codex,
    required this.session,
    required this.model,
    required this.rawModel,
    required this.sessionOptions,
    required this.refreshing,
    required this.onRefresh,
  });

  final ModelProvider? provider;
  final _PluginQuotaTarget? plugin;
  final CodexService codex;
  final String? session;
  final String? model;
  final String? rawModel;
  final List<KernelOption> sessionOptions;
  final ValueListenable<bool> refreshing;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    final plugin = this.plugin;
    final listenable = plugin != null
        ? Listenable.merge([
            plugin.manager,
            plugin.manager.quotaChanges,
            refreshing,
          ])
        : Listenable.merge([codex, refreshing]);
    // Its quota as it comes: in the overlay, it is not built again with
    // the pill.
    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) {
        final String heading;
        final String? current;
        String? pluginAccount;
        CodexUsage? pluginUsage;
        String? pluginError;
        DateTime? pluginLimited;
        PluginAccountsSnapshot? pluginAccounts;
        List<KernelOption> pluginOptions = const [];
        if (plugin != null) {
          final manager = plugin.manager;
          final record = manager.findByKernelId(plugin.pluginId);
          heading =
              record?.manifest.labelFor(locale) ??
              manager.endpointOf(plugin.pluginId)?.label ??
              plugin.pluginId;
          pluginOptions = <KernelOption>[
            ...manager.cachedModelsOf(plugin.pluginId, host: plugin.host),
            ...sessionOptions,
          ];
          pluginAccounts = manager.accountsOf(
            plugin.pluginId,
            host: plugin.host,
          );
          current = pluginAccounts?.activeAccount?.id;
          if (pluginAccounts == null || pluginAccounts.accounts.isEmpty) {
            final quota = manager.quotaOf(plugin.pluginId, host: plugin.host);
            pluginUsage = quota == null
                ? null
                : pluginQuotaToCodexUsage(quota, locale: locale);
            final rawEmail =
                quota?.account?.trim() ??
                manager
                    .statusOf(plugin.pluginId, host: plugin.host)
                    ?.account
                    ?.trim();
            pluginAccount = rawEmail != null && rawEmail.isNotEmpty
                ? maskPluginAccount(rawEmail)
                : heading;
            pluginError = manager.quotaError(
              plugin.pluginId,
              host: plugin.host,
            );
            pluginLimited = quota == null
                ? null
                : pluginQuotaLimitedUntil(
                    pluginQuotaWindowsFor(
                      quota,
                      rawModel ?? model,
                      options: pluginOptions,
                      locale: locale,
                    ),
                    DateTime.now(),
                  );
          }
        } else {
          final activeProvider = provider!;
          heading = activeProvider.name;
          current = codex
              .accountForModel(activeProvider, session: session, model: model)
              ?.id;
        }
        final entries =
            <
              ({
                Key? key,
                ProviderAccount account,
                bool current,
                CodexUsage? usage,
                String? error,
                DateTime? limitedUntil,
              })
            >[];
        if (plugin != null &&
            pluginAccounts != null &&
            pluginAccounts.accounts.isNotEmpty) {
          for (final account in pluginAccounts.accounts) {
            final acctQuota = account.quotaSnapshot;
            final acctUsage = acctQuota == null
                ? null
                : pluginQuotaToCodexUsage(acctQuota, locale: locale);
            final now = DateTime.now();
            final wu = acctQuota == null
                ? null
                : pluginQuotaLimitedUntil(
                    pluginQuotaWindowsFor(
                      acctQuota,
                      rawModel ?? model,
                      options: pluginOptions,
                      locale: locale,
                    ),
                    now,
                  );
            final eu = account.limitedUntilDateTime;
            final limited =
                eu != null && eu.isAfter(now) && (wu == null || eu.isAfter(wu))
                ? eu
                : wu;
            entries.add((
              key: ValueKey('plugin:${plugin.pluginId}:${account.id}'),
              account: ProviderAccount(
                id: account.id,
                email: maskPluginAccount(account.label),
                plan: account.plan,
                enabled:
                    account.enabled &&
                    account.status != PluginAccountStatus.signedOut,
              ),
              current: account.id == current,
              usage: acctUsage,
              error: account.error,
              limitedUntil: limited,
            ));
          }
        } else if (plugin != null) {
          entries.add((
            key: null,
            account: ProviderAccount(
              id: 'plugin:${plugin.pluginId}',
              email: pluginAccount ?? heading,
            ),
            current: false,
            usage: pluginUsage,
            error: pluginError,
            limitedUntil: pluginLimited,
          ));
        } else {
          for (final account in provider!.accounts) {
            entries.add((
              key: ValueKey(account.id),
              account: account,
              current: account.id == current,
              usage: codex.usage(provider!.id, account.id),
              error: codex.error(provider!.id, account.id),
              limitedUntil: codex.limitedUntilFor(
                provider!.id,
                account.id,
                model: model,
              ),
            ));
          }
        }
        final hasNamedWindows =
            provider?.protocol == ProviderProtocol.antigravity ||
            entries.any(
              (entry) =>
                  entry.usage?.windows.any((w) => w.name != null) ?? false,
            );
        final labelWidth = hasNamedWindows ? 128.0 : 56.0;
        final panelWidth = hasNamedWindows ? 424.0 : 352.0;
        return OpticalDialogSurface.wrap(
          width: panelWidth,
          constraints: const BoxConstraints(maxHeight: 420),
          borderRadius: BorderRadius.circular(8),
          showTopHighlight: false,
          showTopAura: false,
          enableHoverRim: true,
          shadows: ThemeSurfaceStyle.current?.menuShadows,
          fallbackDecoration: BoxDecoration(
            color: IdeMenuColors.background,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: IdeMenuColors.border),
            boxShadow: themeColors.highContrast ? null : IdeHoverColors.shadow,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 6, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        heading,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.text,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IdeActionButton(
                      icon: Codicons.refresh,
                      tooltip: l10n.quotaBarRefresh,
                      iconSize: 14,
                      spinning:
                          refreshing.value ||
                          (plugin != null &&
                              (plugin.manager.isLoadingAccounts(
                                    plugin.pluginId,
                                    host: plugin.host,
                                  ) ||
                                  plugin.manager.isLoadingQuota(
                                    plugin.pluginId,
                                    host: plugin.host,
                                  ))),
                      onPressed: onRefresh,
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final entry in entries)
                        _AccountQuota(
                          key: entry.key,
                          account: entry.account,
                          current: entry.current,
                          usage: entry.usage,
                          error: entry.error,
                          limitedUntil: entry.limitedUntil,
                          labelWidth: labelWidth,
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _AccountQuota extends StatelessWidget {
  const _AccountQuota({
    super.key,
    required this.account,
    required this.current,
    required this.usage,
    required this.error,
    required this.limitedUntil,
    required this.labelWidth,
  });

  final ProviderAccount account;
  final bool current;
  final CodexUsage? usage;
  final String? error;
  final DateTime? limitedUntil;
  final double labelWidth;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final now = DateTime.now();
    final usage = this.usage;
    final faint = TextStyle(color: AppColors.textFaint, fontSize: 11);
    final states = [
      if (!account.enabled) l10n.modelsAccountDisabled,
      if (limitedUntil case final until?)
        l10n.quotaBarBackAt(resetTime(until.toLocal(), l10n, now: now)),
    ];
    return Opacity(
      opacity: account.enabled ? 1 : 0.6,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Flexible(
                  child: Text(
                    account.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: AppColors.text, fontSize: 12),
                  ),
                ),
                if (current) ...[
                  const SizedBox(width: 6),
                  Text(
                    l10n.quotaBarThisChat,
                    style: TextStyle(color: AppColors.accent, fontSize: 11),
                  ),
                ],
                if (usage?.plan ?? account.plan case final plan?) ...[
                  const SizedBox(width: 6),
                  Text(plan, style: faint),
                ],
              ],
            ),
            if (states.isNotEmpty)
              Text(
                states.join(' · '),
                style: TextStyle(color: AppColors.caution, fontSize: 11),
              ),
            if (usage == null || usage.windows.isEmpty)
              Text(l10n.modelsAccountQuotaUnknown, style: faint)
            else
              for (final (i, window) in usage.windows.indexed)
                _WindowLine(
                  name: _windowName(l10n, usage, window, i),
                  window: window,
                  labelWidth: labelWidth,
                ),
            if (error case final error?)
              Text(
                error,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: themeColors['errorForeground'],
                  fontSize: 11,
                ),
              ),
            if (usage != null)
              Text(
                l10n.modelsQuotaLastUpdated(
                  resetTime(usage.at.toLocal(), l10n, now: now),
                ),
                style: faint,
              ),
          ],
        ),
      ),
    );
  }
}

/// A window: a bar of what is used, how much, and when it starts over.
class _WindowLine extends StatelessWidget {
  const _WindowLine({
    required this.name,
    required this.window,
    required this.labelWidth,
  });

  final String name;
  final CodexWindow window;
  final double labelWidth;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final used = window.usedPercent.clamp(0.0, 100.0);
    final color = used >= 90
        ? themeColors['errorForeground']
        : used >= 70
        ? AppColors.caution
        : AppColors.added;
    final style = TextStyle(color: AppColors.textMuted, fontSize: 11);
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        children: [
          SizedBox(
            width: labelWidth,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            width: 64,
            height: 4,
            alignment: AlignmentDirectional.centerStart,
            decoration: BoxDecoration(
              color: AppColors.textFaint.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(2),
            ),
            child: FractionallySizedBox(
              widthFactor: used / 100,
              child: Container(
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              [
                l10n.modelsQuotaUsed(used.round()),
                if (window.resetsAt case final at?)
                  quotaResets(l10n, at, DateTime.now()),
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
