import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../channel/channel_setup.dart' show ChannelSetup;
import '../../customize/customizations.dart' show CustomizationKind;
import '../../customize/customize_opener.dart' show CustomizeOpener;
import '../../icons/brand_logos.dart' show ClaudeColorLogo;
import '../../kernel/agent_kernel.dart';
import '../../kernel/kernel_types.dart';
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../kernel/plugins/plugin_icon.dart' show buildPluginIcon;
import '../../l10n/l10n.dart';
import '../../models/model_provider.dart'
    show ProviderProtocol, builtinProviderId, parseModelRef;
import '../../models/model_providers.dart';
import '../../models/model_runtime.dart' show codexService;
import '../../models/model_welcome.dart';
import '../../remote/remote_location.dart';
import '../../settings/settings_dialog.dart'
    show SettingsOpener, SettingsSection;
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../chat_session.dart';
import '../floating/floating_placement.dart';
import '../resume_after_reset.dart';
import '../widgets/hover_builder.dart';
import '../widgets/kernel_switch_block.dart' show KernelSwitchEndpoint;
import 'composer_picker.dart';

/// User-defined order of the model picker's left source rail
/// (`chat.modelPickerRailOrder` in settings.json): `_builtin` for the session's
/// primary kernel, plus enabled plugin IDs. Any rail not listed stays after the
/// saved ones in its default order.
abstract final class ModelPickerRailOrderSetting {
  static const settingKey = 'chat.modelPickerRailOrder';

  static List<String> parse(Object? value) {
    if (value is! List) return const [];
    final seen = <String>{};
    return [
      for (final entry in value)
        if (entry is String && entry.isNotEmpty && seen.add(entry)) entry,
    ];
  }

  /// Merges a newly ordered subset of [visibleIds] into [saved], keeping any
  /// temporarily hidden or disabled rails in their existing slots.
  static List<String> merge(List<String> saved, List<String> visibleIds) {
    final visibleSeen = <String>{};
    final visible = [
      for (final id in visibleIds)
        if (id.isNotEmpty && visibleSeen.add(id)) id,
    ];
    final savedSeen = <String>{};
    var cursor = 0;
    return [
      for (final id in saved)
        if (id.isNotEmpty && savedSeen.add(id))
          if (visibleSeen.contains(id)) visible[cursor++] else id,
      ...visible.sublist(cursor),
    ];
  }

  static List<String> Function() current = () => const [];
  static Listenable? changes;
  static void Function(List<String> order)? write;
}

/// Custom trigger builder for [SessionModelPicker], receiving the resolved
/// selection [label], optional leading [iconBuilder], and interaction state.
typedef SessionModelTriggerBuilder = Widget Function(
  BuildContext context,
  String label,
  Widget Function(double size, Color color)? iconBuilder,
  bool hovered,
  bool open,
);

/// The pill that picks [session]'s model, each model's settings (its
/// effort, its context) beside it: the composer's, and the one a plan is
/// started with. When two or more kernels have models available on the session
/// (the session's primary kernel such as Claude Code plus enabled agent
/// plugins), a left rail switches between them; a single kernel stays a
/// single-pane model list. With no model to run on, one that sets a model up
/// ([showModelWelcome]); nothing where the kernel picks no model.
///
/// When [onDraftSelected] is provided, the picker operates in non-mutating
/// draft mode (e.g. inside the schedule editor): it displays [draftModelId]
/// and [draftEffortId], reports picks via [onDraftSelected] without mutating
/// [session], and omits live-session-only toggles and navigation footers.
class SessionModelPicker extends StatefulWidget {
  const SessionModelPicker({
    super.key,
    required this.session,
    this.pickerKey,
    this.tooltip,
    this.tapRegionGroupId,
    this.focusNode,
    this.draftModelId,
    this.draftEffortId,
    this.onDraftSelected,
    this.triggerBuilder,
    this.menuPlacement = const (
      side: FloatingSide.top,
      align: FloatingAlign.start,
    ),
  });

  final ChatSession session;

  /// The picker's own, to open it from a keybinding.
  final GlobalKey<ComposerPickerState>? pickerKey;

  /// See [ComposerPicker.tooltip], [ComposerPicker.tapRegionGroupId] and
  /// [ComposerPicker.focusNode].
  final String? tooltip;
  final Object? tapRegionGroupId;
  final FocusNode? focusNode;

  /// Draft selection state for non-mutating reuse (e.g. schedule creation).
  final String? draftModelId;
  final String? draftEffortId;
  final void Function(String? modelId, String? effortId)? onDraftSelected;

  /// Optional custom trigger widget replacing the compact composer pill.
  final SessionModelTriggerBuilder? triggerBuilder;

  /// Preferred placement of the floating menu relative to the trigger.
  final FloatingPlacement menuPlacement;

  @override
  State<SessionModelPicker> createState() => _SessionModelPickerState();
}

class _SessionModelPickerState extends State<SessionModelPicker> {
  static const _builtinRailId = '_builtin';
  static const _draftDefaultOptionId = '__baocode_draft_default__';

  bool _menuOpen = false;
  String? _viewedRailId;
  String _searchQuery = '';
  List<String>? _optimisticRailOrder;
  List<String>? _savedOrderAtReorder;

  // Memoized partition of model options and rail items so streaming rebuilds
  // do not re-scan hundreds of plugin models or rebuild icon closures.
  List<KernelOption>? _cachedOptions;
  List<InstalledPluginRecord>? _cachedEnabledPlugins;
  List<String>? _cachedRailOrder;
  String? _cachedLocale;
  Object? _cachedKernel;
  KernelPluginManager? _cachedManager;
  _PickerPartition? _cachedPartition;

  static bool _samePluginRecords(
    List<InstalledPluginRecord>? a,
    List<InstalledPluginRecord> b,
  ) {
    if (identical(a, b)) return true;
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  _PickerPartition _partition(
    List<KernelOption> options,
    List<InstalledPluginRecord> enabledPlugins,
    List<String> railOrder,
    String locale,
    KernelPluginManager? manager,
  ) {
    final kernel = _session.kernel;
    final cached = _cachedPartition;
    if (cached != null &&
        identical(options, _cachedOptions) &&
        locale == _cachedLocale &&
        identical(kernel, _cachedKernel) &&
        identical(manager, _cachedManager) &&
        _samePluginRecords(_cachedEnabledPlugins, enabledPlugins) &&
        listEquals(_cachedRailOrder, railOrder)) {
      return cached;
    }
    final builtinOptions = <KernelOption>[];
    final pluginOptions = <String, List<KernelOption>>{};
    for (final option in options) {
      final pluginId =
          parsePluginGroupId(option.group?.id) ??
          parsePluginModelRef(option.id)?.pluginId;
      if (pluginId == null) {
        builtinOptions.add(option);
      } else {
        (pluginOptions[pluginId] ??= []).add(option);
      }
    }
    final primaryEndpoint = KernelSwitchEndpoint.resolve(
      kernel.id,
      name: kernel.label,
    );
    var railItems = <ComposerPickerRailItem>[
      if (builtinOptions.isNotEmpty)
        ComposerPickerRailItem(
          id: _builtinRailId,
          label: primaryEndpoint.name,
          icon: kernel.icon,
          iconBuilder: (size, _) => kernel.id == 'claude-code'
              ? ClaudeColorLogo(size: size)
              : primaryEndpoint.buildIcon(
                  context,
                  size: size,
                  color: AppColors.textPrimary,
                ),
        ),
      for (final plugin in enabledPlugins)
        if (pluginOptions[plugin.id]?.isNotEmpty ?? false)
          ComposerPickerRailItem(
            id: plugin.id,
            label: plugin.manifest.labelFor(locale),
            icon: Icons.hub_outlined,
            iconBuilder: _foregroundPluginIcon(
              buildPluginIcon(
                plugin.manifest.icon,
                packageDir: manager?.installDirOf(plugin.id),
              ),
            ),
          ),
    ];
    if (railOrder.isNotEmpty && railItems.length >= 2) {
      final byId = {for (final item in railItems) item.id: item};
      final seen = <String>{};
      railItems = [
        for (final id in railOrder)
          if (byId[id] case final item? when seen.add(id)) item,
        for (final item in railItems)
          if (seen.add(item.id)) item,
      ];
    }
    final partition = _PickerPartition(
      builtinOptions: builtinOptions,
      pluginOptions: pluginOptions,
      railItems: railItems,
      railIds: {for (final item in railItems) item.id},
    );
    _cachedOptions = options;
    _cachedEnabledPlugins = enabledPlugins;
    _cachedRailOrder = railOrder;
    _cachedLocale = locale;
    _cachedKernel = kernel;
    _cachedManager = manager;
    return _cachedPartition = partition;
  }

  ChatSession get _session => widget.session;

  @override
  void didUpdateWidget(covariant SessionModelPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      _menuOpen = false;
      _viewedRailId = null;
      _searchQuery = '';
      _optimisticRailOrder = null;
      _savedOrderAtReorder = null;
    }
  }

  bool get _isDraft => widget.onDraftSelected != null;

  KernelOption _draftDefaultOption(AppLocalizations l10n) => KernelOption(
    _draftDefaultOptionId,
    l10n.schedulesModelDefault,
    Codicons.sparkle,
    '',
  );

  static String _humanizeDraftEffort(String raw) {
    final lower = raw.trim().toLowerCase();
    return switch (lower) {
      'xhigh' => 'XHigh',
      'low' => 'Low',
      'medium' => 'Medium',
      'high' => 'High',
      'max' => 'Max',
      _ => raw.isEmpty ? '' : '${raw[0].toUpperCase()}${raw.substring(1)}',
    };
  }

  /// Resolves the selected option in live or draft mode.
  ///
  /// In draft mode:
  /// - `draftModelId == null` (or blank) selects the synthetic workspace
  ///   default option rather than the live session's current model.
  /// - A non-empty `draftModelId` missing from [model.options] returns a
  ///   synthetic option preserving the exact saved ID instead of spoofing the
  ///   live session's selected model.
  KernelOption _effectiveSelected(KernelChoice model, AppLocalizations l10n) {
    if (!_isDraft) return model.selected;
    final wanted = widget.draftModelId?.trim() ?? '';
    if (wanted.isEmpty) return _draftDefaultOption(l10n);
    final lower = wanted.toLowerCase();
    return model.options.where((o) => o.id == wanted).firstOrNull ??
        model.options.where((o) => o.id.toLowerCase() == lower).firstOrNull ??
        KernelOption(wanted, wanted, Icons.help_outline_rounded, '');
  }

  bool _isKnownDraftModel(KernelChoice model, String modelId) {
    if (modelId == _draftDefaultOptionId) return false;
    final lower = modelId.toLowerCase();
    return model.options.any((o) => o.id.toLowerCase() == lower);
  }

  List<ModelSettingChoice> _draftSettingsFor(
    String modelId,
    KernelOption activeSelected,
  ) {
    if (modelId == _draftDefaultOptionId) return const [];
    final onDraft = widget.onDraftSelected!;
    final draftEffort = widget.draftEffortId?.trim().toLowerCase();
    final isActive =
        activeSelected.id != _draftDefaultOptionId &&
        modelId.toLowerCase() == activeSelected.id.toLowerCase();
    final out = <ModelSettingChoice>[];
    for (final setting in _session.modelSettings(modelId)) {
      if (setting.kind != KernelChoiceKind.effort) continue;
      // Never masquerade the live session's current effort as the draft's
      // persisted effort when draftEffortId is unset or unmatched.
      KernelOption? selected;
      if (isActive && draftEffort != null && draftEffort.isNotEmpty) {
        selected = setting.options
            .where((o) => o.id.toLowerCase() == draftEffort)
            .firstOrNull;
      }
      out.add(
        ModelSettingChoice(
          kind: setting.kind,
          options: setting.options,
          selected: selected,
          toggle: setting.toggle,
          onSelected: (effortOption) => onDraft(modelId, effortOption.id),
        ),
      );
    }
    return out;
  }

  void _selectDraftModel(KernelOption option) {
    final onDraft = widget.onDraftSelected!;
    if (option.id == _draftDefaultOptionId) {
      onDraft(null, null);
      return;
    }
    final effortSetting = _session
        .modelSettings(option.id)
        .where((s) => s.kind == KernelChoiceKind.effort)
        .firstOrNull;
    String? nextEffort;
    if (effortSetting != null) {
      final current = widget.draftEffortId?.trim().toLowerCase();
      final preserved = current == null || current.isEmpty
          ? null
          : effortSetting.options
                .where((o) => o.id.toLowerCase() == current)
                .firstOrNull;
      nextEffort = preserved?.id;
    }
    onDraft(option.id, nextEffort);
  }

  /// The model's non-default settings joined by ` · ` (empty when none).
  List<String> _settingLabels(String modelId, {KernelOption? activeSelected}) {
    if (_isDraft && activeSelected != null) {
      final rawEffort = widget.draftEffortId?.trim() ?? '';
      if (rawEffort.isEmpty) return const [];
      if (modelId == _draftDefaultOptionId) {
        return [_humanizeDraftEffort(rawEffort)];
      }
      final matched = _draftSettingsFor(
        modelId,
        activeSelected,
      ).map((s) => s.selected?.label).whereType<String>().toList();
      if (matched.isNotEmpty) return matched;
      return [_humanizeDraftEffort(rawEffort)];
    }
    return [
      for (final setting in _session.modelSettings(modelId))
        if (setting.selected case final selected?
            when setting.kind != KernelChoiceKind.context ||
                selected != setting.options.first)
          selected.label,
    ];
  }

  /// The model with its settings, e.g. "Opus · 1M · High": the context
  /// only when it is not the standard one; its upstream before it only
  /// when another upstream has a model of its name. The one answering in
  /// its place ([fallback]) in its stead.
  String _label(
    KernelOption model,
    List<KernelOption> options, {
    String? fallback,
    KernelOption? activeSelected,
  }) => [
    if (fallback == null)
      if (model.group case final group?
          when options.any(
            (other) =>
                other.label == model.label && other.group?.id != group.id,
          ))
        group.label,
    fallback ?? model.label,
    ..._settingLabels(model.id, activeSelected: activeSelected),
  ].join(' · ');

  /// Beside a model of the account's plan, last: whether an agent stopped
  /// at its usage limit goes on by itself once it resets. Not where it
  /// cannot be set.
  ModelSettingChoice? _resumeAfterLimit(BuildContext context, String model) {
    final write = ResumeAfterResetSetting.write;
    if (write == null || !_session.continuesAfterLimit(model)) return null;
    final on = KernelOption(
      'on',
      context.l10n.resumeAfterLimitToggle,
      Icons.schedule_send_rounded,
      '',
    );
    final enabled = ResumeAfterResetSetting.current();
    return ModelSettingChoice(
      kind: null,
      options: [on],
      selected: enabled ? on : null,
      toggle: true,
      onSelected: (_) => write(!enabled),
    );
  }

  /// Beside a model of ChatGPT accounts, last: whether an account out of
  /// quota uses up a reset credit of its own by itself.
  ModelSettingChoice? _autoResetCredits(BuildContext context, String model) {
    final providers = ModelProviders.current;
    final provider = providers.provider(parseModelRef(model)?.provider);
    // Reset credits are ChatGPT's.
    if (provider == null || provider.protocol != ProviderProtocol.codex) {
      return null;
    }
    final on = KernelOption(
      'on',
      context.l10n.autoResetCreditsToggle,
      Icons.restart_alt_rounded,
      '',
    );
    final enabled = provider.autoResetCredits;
    return ModelSettingChoice(
      kind: null,
      options: [on],
      selected: enabled ? on : null,
      toggle: true,
      onSelected: (_) => unawaited(() async {
        final now = providers.provider(provider.id) ?? provider;
        await providers.save(now.copyWith(autoResetCredits: !enabled));
        // Turned on: one out of quota already uses its credit now.
        if (!enabled) {
          await codexService.refreshUsage(
            providers.provider(provider.id) ?? now,
          );
        }
      }()),
    );
  }

  /// Forwards the theme's foreground color instead of the picker's muted idle
  /// color so plugin icons pick their dark/light SVG variant accurately while
  /// keeping colorful SVGs in their original colors.
  Widget Function(double size, Color color)? _foregroundPluginIcon(
    Widget Function(double size, Color color)? builder,
  ) {
    if (builder == null) return null;
    return (size, _) => builder(size, AppColors.textPrimary);
  }

  String? get _cwd => _session.kernelContext.cwd ?? _session.root;

  void _maybeRefreshPlugin(String railId) {
    if (railId == _builtinRailId) return;
    final manager = KernelPluginManager.current;
    if (manager == null ||
        manager.hasLoadedModels(railId) ||
        manager.isLoadingModels(railId)) {
      return;
    }
    final cwd = _cwd;
    unawaited(
      manager.refreshPluginModels(
        railId,
        cwd: cwd != null && RemoteLocation.isRemote(cwd) ? null : cwd,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // Re-subscribe when the active plugin manager instance is installed or
    // replaced (e.g. during startup or in tests).
    listenable: KernelPluginManager.currentChanges,
    builder: (context, _) => ListenableBuilder(
      // Its switches turned, as settings.json says; plus plugin catalog/model
      // updates while the menu is open.
      listenable: Listenable.merge([
        ?ResumeAfterResetSetting.changes,
        ?ModelPickerRailOrderSetting.changes,
        ModelProviders.current,
        ?KernelPluginManager.current,
      ]),
      builder: (context, _) => _build(context),
    ),
  );

  Widget _build(BuildContext context) {
    final model = _session.models;
    final l10n = context.l10n;
    if (model == null) {
      if (!_session.health.noModel) return const SizedBox.shrink();
      return _SetUpPill(
        label: l10n.modelSetUp,
        onTap: () => unawaited(showModelWelcome(context)),
      );
    }

    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    final manager = KernelPluginManager.current;
    final enabledPlugins =
        manager?.enabledPlugins ?? const <InstalledPluginRecord>[];
    final savedRailOrder = ModelPickerRailOrderSetting.current();
    if (_optimisticRailOrder != null &&
        (listEquals(savedRailOrder, _optimisticRailOrder) ||
            (_savedOrderAtReorder != null &&
                !listEquals(savedRailOrder, _savedOrderAtReorder)))) {
      _optimisticRailOrder = null;
      _savedOrderAtReorder = null;
    }
    final railOrder = _optimisticRailOrder ?? savedRailOrder;
    final partition = _partition(
      model.options,
      enabledPlugins,
      railOrder,
      locale,
      manager,
    );
    final builtinOptions = partition.builtinOptions;
    final pluginOptions = partition.pluginOptions;
    final railItems = partition.railItems;
    final hasRail = railItems.length >= 2;
    final railIds = partition.railIds;

    final selectedOption = _effectiveSelected(model, l10n);
    final isDraftDefault =
        _isDraft && selectedOption.id == _draftDefaultOptionId;
    final isUnknownDraftModel =
        _isDraft &&
        !isDraftDefault &&
        !_isKnownDraftModel(model, selectedOption.id);
    final selectedRef = isDraftDefault || isUnknownDraftModel
        ? null
        : parsePluginModelRef(selectedOption.id);
    final activeRailId = isDraftDefault || isUnknownDraftModel
        ? _builtinRailId
        : (selectedRef?.pluginId ?? _builtinRailId);
    final fallbackRailId = railIds.contains(activeRailId)
        ? activeRailId
        : (railItems.firstOrNull?.id ?? _builtinRailId);
    final viewedRailId = _menuOpen && railIds.contains(_viewedRailId)
        ? _viewedRailId!
        : fallbackRailId;

    // Another answering in the picked one's place: its name, cautioned,
    // the picked one a click away (suppressed in non-mutating draft mode).
    final fallback = _isDraft ? null : _session.fallbackModel;
    final picked = selectedOption.label;

    final String pillLabel;
    Widget Function(double size, Color color)? pillIconBuilder;
    if (isDraftDefault || isUnknownDraftModel) {
      pillLabel = [
        selectedOption.label,
        ..._settingLabels(selectedOption.id, activeSelected: selectedOption),
      ].join(' · ');
      pillIconBuilder = null;
    } else if (selectedRef != null) {
      final plugin = manager?.installedById(selectedRef.pluginId);
      if (selectedRef.modelId == pluginDefaultModelId) {
        final pluginLabel =
            plugin?.manifest.labelFor(locale) ??
            selectedOption.group?.label ??
            selectedRef.pluginId;
        pillLabel = [
          fallback ?? pluginLabel,
          ..._settingLabels(selectedOption.id, activeSelected: selectedOption),
        ].join(' · ');
      } else {
        pillLabel = _label(
          selectedOption,
          pluginOptions[selectedRef.pluginId] ?? const [],
          fallback: fallback,
          activeSelected: selectedOption,
        );
      }
      pillIconBuilder = _foregroundPluginIcon(
        plugin == null
            ? selectedOption.group?.iconBuilder
            : buildPluginIcon(
                    plugin.manifest.icon,
                    packageDir: manager?.installDirOf(plugin.id),
                  ) ??
                  selectedOption.group?.iconBuilder,
      );
    } else {
      pillLabel = _label(
        selectedOption,
        hasRail ? builtinOptions : model.options,
        fallback: fallback,
        activeSelected: selectedOption,
      );
    }

    final builtinFooters = _isDraft
        ? const <ComposerPickerFooter>[]
        : <ComposerPickerFooter>[
            if (fallback != null)
              (
                label: l10n.modelsFallbackSwitchBack(picked),
                icon: Icons.undo_rounded,
                onTap: _session.endModelFallback,
              ),
            if (SettingsOpener.maybeOf(context) case final open?)
              (
                label: ChannelSetup.channelBuild
                    ? l10n.channelAccountTitle
                    : l10n.modelsManage,
                icon: Icons.tune_rounded,
                onTap: () => open(SettingsSection.models),
              ),
          ];

    final ValueChanged<KernelOption> selectOption = _isDraft
        ? _selectDraftModel
        : model.onSelected;

    final List<KernelOption> paneOptions;
    final bool alwaysShowGroups;
    final Widget? headerNotice;
    final List<ComposerPickerFooter> footers;
    final ValueChanged<KernelOption> onSelected;
    final searchingAll = hasRail && _searchQuery.trim().isNotEmpty;

    if (searchingAll) {
      paneOptions = [
        for (final item in railItems)
          if (item.id == _builtinRailId)
            ...builtinOptions
          else
            ...?pluginOptions[item.id],
      ];
      alwaysShowGroups = paneOptions.any((option) => option.group != null);
      headerNotice = null;
      footers = builtinFooters;
      onSelected = selectOption;
    } else if (viewedRailId == _builtinRailId) {
      paneOptions = hasRail ? builtinOptions : model.options;
      alwaysShowGroups = paneOptions.any(
        (option) =>
            option.group != null && option.group!.id != builtinProviderId,
      );
      headerNotice = null;
      footers = builtinFooters;
      onSelected = selectOption;
    } else {
      final pluginId = viewedRailId;
      final rawOptions = pluginOptions[pluginId] ?? const [];
      final singleDefault =
          rawOptions.length == 1 &&
          parsePluginModelRef(rawOptions.first.id)?.modelId ==
              pluginDefaultModelId;
      if (singleDefault) {
        final raw = rawOptions.first;
        paneOptions = [
          KernelOption(
            raw.id,
            l10n.modelPickerDefaultModel,
            raw.icon,
            raw.description,
            caution: raw.caution,
            iconBuilder: raw.iconBuilder,
            group: raw.group,
          ),
        ];
        onSelected = (option) =>
            selectOption(option.id == raw.id ? raw : option);
      } else {
        paneOptions = rawOptions;
        onSelected = selectOption;
      }
      alwaysShowGroups = paneOptions.any(
        (o) => parsePluginSubGroupId(o.group?.id) != null,
      );
      headerNotice = _buildPluginNotice(context, manager, pluginId);
      footers = _isDraft
          ? const <ComposerPickerFooter>[]
          : [
              if (CustomizeOpener.maybeOf(context) case final open?)
                (
                  label: l10n.modelPickerConfigurePlugin,
                  icon: Icons.tune_rounded,
                  onTap: () =>
                      open(CustomizationKind.plugins, pluginId: pluginId),
                ),
            ];
    }

    final railFooters = _isDraft
        ? const <ComposerPickerFooter>[]
        : <ComposerPickerFooter>[
            if (hasRail)
              if (CustomizeOpener.maybeOf(context) case final open?)
                (
                  label: l10n.modelPickerManagePlugins,
                  icon: Codicons.package,
                  onTap: () => open(CustomizationKind.plugins),
                ),
          ];

    final effectivePaneOptions = _isDraft
        ? [_draftDefaultOption(l10n), ...paneOptions]
        : paneOptions;

    return ComposerPicker(
      key: widget.pickerKey,
      resetScope: widget.session,
      options: effectivePaneOptions,
      selected: selectedOption,
      label: pillLabel,
      pillIconBuilder: pillIconBuilder,
      foreground: fallback == null ? null : AppColors.caution,
      // Each its name alone, one line; its maker's logo and its upstream's
      // heading tell the rest.
      describes: false,
      settingsOf: (option) {
        if (_isDraft) {
          return _draftSettingsFor(option.id, selectedOption);
        }
        final isPlugin = parsePluginModelRef(option.id) != null;
        return [
          ..._session.modelSettings(option.id),
          if (!isPlugin) ?_resumeAfterLimit(context, option.id),
          if (!isPlugin) ?_autoResetCredits(context, option.id),
        ];
      },
      triggerBuilder: widget.triggerBuilder == null
          ? null
          : (context, hovered, open) => widget.triggerBuilder!(
              context,
              pillLabel,
              isDraftDefault || isUnknownDraftModel
                  ? null
                  : (pillIconBuilder ?? selectedOption.iconBuilder),
              hovered,
              open,
            ),
      menuPlacement: widget.menuPlacement,
      tooltip: fallback == null
          ? widget.tooltip
          : l10n.modelsFallbackHint(picked, fallback),
      headerNotice: headerNotice,
      menuWidth: 340,
      railWidth: 180,
      searchPlaceholder: l10n.modelsSearch,
      onQueryChanged: hasRail
          ? (query) {
              if (_searchQuery == query) return;
              setState(() => _searchQuery = query);
            }
          : null,
      alwaysShowGroups: alwaysShowGroups,
      footers: footers,
      railItems: hasRail ? railItems : const [],
      activeRailId: hasRail && !_isDraft && railIds.contains(activeRailId)
          ? activeRailId
          : null,
      viewedRailId: hasRail ? viewedRailId : null,
      onRailViewed: hasRail
          ? (id) {
              if (_viewedRailId == id && _searchQuery.isEmpty) return;
              setState(() {
                _viewedRailId = id;
                _searchQuery = '';
              });
              _maybeRefreshPlugin(id);
            }
          : null,
      onRailReordered: hasRail && !_isDraft
          ? (visibleIds) {
              final saved = ModelPickerRailOrderSetting.current();
              final merged = ModelPickerRailOrderSetting.merge(
                _optimisticRailOrder ?? saved,
                visibleIds,
              );
              setState(() {
                _optimisticRailOrder = merged;
                _savedOrderAtReorder = saved;
              });
              ModelPickerRailOrderSetting.write?.call(merged);
            }
          : null,
      railFooters: railFooters,
      onMenuOpenChanged: (open) {
        if (hasRail) {
          setState(() {
            _menuOpen = open;
            _viewedRailId = open ? fallbackRailId : null;
            _searchQuery = '';
          });
        } else {
          _menuOpen = open;
          if (!open) _viewedRailId = null;
          _searchQuery = '';
        }
        if (open) _maybeRefreshPlugin(fallbackRailId);
      },
      tapRegionGroupId: widget.tapRegionGroupId,
      focusNode: widget.focusNode,
      onSelected: onSelected,
    );
  }

  Widget? _buildPluginNotice(
    BuildContext context,
    KernelPluginManager? manager,
    String pluginId,
  ) {
    if (manager == null) return null;
    if (manager.isLoadingModels(pluginId)) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 11,
              child: CircularProgressIndicator(
                strokeWidth: 1.5,
                color: AppColors.textFaint,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                context.l10n.modelPickerLoadingModels,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
              ),
            ),
          ],
        ),
      );
    }
    if (manager.modelLoadError(pluginId) case final error?
        when error.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                Icons.warning_amber_rounded,
                size: 13,
                color: AppColors.caution,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                error,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppColors.textFaint, fontSize: 11),
              ),
            ),
          ],
        ),
      );
    }
    return null;
  }
}

/// In the model's place while there is none: as its pill, in the accent,
/// a click away from setting one up.
class _SetUpPill extends StatelessWidget {
  const _SetUpPill({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accent;
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: OpticalControlSurface(
          tier: OpticalControlTier.chip,
          hovered: hovered,
          selected: true,
          semanticTint: accent,
          height: 22,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          borderRadius: BorderRadius.circular(11),
          fallbackDecoration: BoxDecoration(
            color: accent.withValues(alpha: hovered ? .2 : .12),
            border: Border.all(color: accent.withValues(alpha: .4)),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Codicons.sparkle, size: 13, color: accent),
              const SizedBox(width: 4),
              Text(label, style: TextStyle(color: accent, fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }
}

class _PickerPartition {
  const _PickerPartition({
    required this.builtinOptions,
    required this.pluginOptions,
    required this.railItems,
    required this.railIds,
  });

  final List<KernelOption> builtinOptions;
  final Map<String, List<KernelOption>> pluginOptions;
  final List<ComposerPickerRailItem> railItems;
  final Set<String> railIds;
}
