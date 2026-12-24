import 'package:flutter/material.dart';

import '../../ide/ide_button.dart';
import '../../ide/ide_input.dart';
import '../../ide/ide_modal.dart';
import '../../kernel/plugins/kernel_plugin_manager.dart'
    show KernelPluginManager, pluginModelRef;
import '../../l10n/l10n.dart';
import '../../models/model_display_name.dart'
    show
        ModelDisplayNamesSetting,
        formatModelDisplayName,
        matchedDisplayNameKey;
import '../../models/model_provider.dart' show ModelProvider;
import '../../models/model_providers.dart';
import '../../theme/codicons.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import 'model_dialogs.dart' show ModelDialogFrame;

/// Result returned when the user saves [ModelDisplayNamesDialog]:
/// - [providerLabels] maps `providerId -> { modelId: newLabelOrNull }` for
///   provider models (saved directly to each `ProviderModel.label`).
/// - [displayNames] is the full `models.displayNames` map for plugin / built-in
///   models and custom rules.
typedef ModelDisplayNamesResult = ({
  Map<String, Map<String, String?>> providerLabels,
  Map<String, String> displayNames,
});

/// Opens the unified model display names editor across enabled providers,
/// enabled plugins (Antigravity/Codex/ACP), and manual custom rules.
///
/// Editing a provider model updates its own `ProviderModel.label` directly,
/// avoiding a second conflicting name field.
Future<ModelDisplayNamesResult?> showModelDisplayNamesDialog(
  BuildContext context, {
  required ModelProviders providers,
  KernelPluginManager? plugins,
  Map<String, String>? initialDisplayNames,
}) => showIdeModal<ModelDisplayNamesResult>(
  context,
  barrierDismissible: false,
  alignment: const Alignment(0, -0.45),
  builder: (context) => ModelDisplayNamesDialog(
    providers: providers,
    plugins: plugins ?? KernelPluginManager.current,
    initialDisplayNames:
        initialDisplayNames ?? ModelDisplayNamesSetting.current(),
  ),
);

/// Applies a saved [ModelDisplayNamesResult] directly to [providers]
/// (`ProviderModel.label`) and [ModelDisplayNamesSetting] (`models.displayNames`).
Future<void> applyModelDisplayNames(
  ModelDisplayNamesResult result, {
  required ModelProviders providers,
  void Function(Map<String, String>)? writeDisplayNames,
}) async {
  for (final MapEntry(key: providerId, value: changes)
      in result.providerLabels.entries) {
    final provider = providers.provider(providerId);
    if (provider == null || changes.isEmpty) continue;
    var dirty = false;
    final updatedModels = [
      for (final model in provider.models)
        if (changes.containsKey(model.id))
          () {
            final next = changes[model.id];
            if ((model.label?.trim() ?? '') != (next ?? '')) {
              dirty = true;
              return model.copyWith(label: () => next);
            }
            return model;
          }()
        else
          model,
    ];
    if (dirty) {
      await providers.save(provider.copyWith(models: updatedModels));
    }
  }
  (writeDisplayNames ?? ModelDisplayNamesSetting.write)?.call(
    result.displayNames,
  );
}

class _ModelRow {
  _ModelRow.provider({
    required this.providerId,
    required this.rawId,
    required this.title,
    required this.sourceLabel,
    required this.autoName,
    required String initialValue,
  }) : storageKey = null,
       controller = TextEditingController(text: initialValue);

  _ModelRow.plugin({
    required this.storageKey,
    required this.rawId,
    required this.title,
    required this.sourceLabel,
    required this.autoName,
    required String initialValue,
  }) : providerId = null,
       controller = TextEditingController(text: initialValue);

  /// Non-null when this row edits `ProviderModel.label` directly.
  final String? providerId;

  /// Non-null when this row writes into `models.displayNames`.
  final String? storageKey;

  final String rawId;
  final String title;
  final String sourceLabel;
  final String autoName;
  final TextEditingController controller;

  bool get isProvider => providerId != null;

  bool matchesQuery(String query) {
    if (query.isEmpty) return true;
    return title.toLowerCase().contains(query) ||
        rawId.toLowerCase().contains(query) ||
        sourceLabel.toLowerCase().contains(query) ||
        autoName.toLowerCase().contains(query) ||
        controller.text.toLowerCase().contains(query);
  }

  void dispose() => controller.dispose();
}

class _CustomRuleRow {
  _CustomRuleRow({String key = '', String value = ''})
    : keyController = TextEditingController(text: key),
      valueController = TextEditingController(text: value);

  final TextEditingController keyController;
  final TextEditingController valueController;

  void dispose() {
    keyController.dispose();
    valueController.dispose();
  }
}

class ModelDisplayNamesDialog extends StatefulWidget {
  const ModelDisplayNamesDialog({
    super.key,
    required this.providers,
    required this.initialDisplayNames,
    this.plugins,
  });

  final ModelProviders providers;
  final KernelPluginManager? plugins;
  final Map<String, String> initialDisplayNames;

  @override
  State<ModelDisplayNamesDialog> createState() =>
      _ModelDisplayNamesDialogState();
}

class _ModelDisplayNamesDialogState extends State<ModelDisplayNamesDialog> {
  final TextEditingController _search = TextEditingController();
  late final List<_ModelRow> _rows;
  late final List<_CustomRuleRow> _custom;

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));

    final initialMap = widget.initialDisplayNames;
    final claimedKeys = <String>{};
    final rows = <_ModelRow>[];

    for (final ModelProvider provider in widget.providers.enabled) {
      for (final model in provider.enabledModels) {
        final currentLabel = model.label?.trim() ?? '';
        rows.add(
          _ModelRow.provider(
            providerId: provider.id,
            rawId: model.id,
            title: currentLabel.isNotEmpty ? currentLabel : model.id,
            sourceLabel: provider.name,
            autoName: formatModelDisplayName(model.id, id: model.id),
            initialValue: currentLabel,
          ),
        );
      }
    }

    if (widget.plugins case final plugins?) {
      final seenRefs = <String>{};
      for (final plugin in plugins.enabledPlugins) {
        for (final model in plugins.cachedModelsOf(plugin.id)) {
          final ref = pluginModelRef(plugin.id, model.id);
          if (!seenRefs.add(ref)) continue;
          final matchedKey = matchedDisplayNameKey(
            initialMap,
            ref,
            model.label,
          );
          final isDirect =
              matchedKey != null && !claimedKeys.contains(matchedKey);
          if (isDirect) claimedKeys.add(matchedKey);
          rows.add(
            _ModelRow.plugin(
              storageKey: isDirect ? matchedKey : ref,
              rawId: model.id,
              title: model.label,
              sourceLabel: plugin.manifest.label,
              autoName: formatModelDisplayName(model.label, id: ref),
              initialValue: isDirect ? (initialMap[matchedKey] ?? '') : '',
            ),
          );
        }
      }
    }

    _rows = rows;
    _custom = [
      for (final MapEntry(:key, :value) in initialMap.entries)
        if (!claimedKeys.contains(key))
          _CustomRuleRow(key: key, value: value),
    ];
  }

  @override
  void dispose() {
    _search.dispose();
    for (final row in _rows) {
      row.dispose();
    }
    for (final row in _custom) {
      row.dispose();
    }
    super.dispose();
  }

  bool get _hasAnyValue =>
      _rows.any((row) => row.controller.text.trim().isNotEmpty) ||
      _custom.any(
        (row) =>
            row.keyController.text.trim().isNotEmpty ||
            row.valueController.text.trim().isNotEmpty,
      );

  void _addCustomRule() {
    setState(() => _custom.add(_CustomRuleRow()));
  }

  void _removeCustomRule(_CustomRuleRow row) {
    setState(() {
      _custom.remove(row);
      row.dispose();
    });
  }

  void _resetAll() {
    setState(() {
      for (final row in _rows) {
        row.controller.clear();
      }
      for (final row in _custom) {
        row.dispose();
      }
      _custom.clear();
    });
  }

  void _save() {
    final providerLabels = <String, Map<String, String?>>{};
    final displayNames = <String, String>{};
    for (final row in _rows) {
      final value = row.controller.text.trim();
      if (row.isProvider) {
        (providerLabels[row.providerId!] ??= {})[row.rawId] =
            value.isEmpty ? null : value;
      } else if (value.isNotEmpty) {
        displayNames[row.storageKey!] = value;
      }
    }
    for (final row in _custom) {
      final key = row.keyController.text.trim();
      final value = row.valueController.text.trim();
      if (key.isNotEmpty && value.isNotEmpty) {
        displayNames[key] = value;
      }
    }
    Navigator.pop<ModelDisplayNamesResult>(context, (
      providerLabels: providerLabels,
      displayNames: Map<String, String>.unmodifiable(displayNames),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    final fg = colors['editorWidget.foreground'];
    final muted = colors['descriptionForeground'];
    final border = colors['panel.border'];
    final query = _search.text.trim().toLowerCase();
    final filtered = [
      for (final row in _rows)
        if (row.matchesQuery(query)) row,
    ];

    return ModelDialogFrame(
      title: l10n.modelsDisplayNames,
      maxWidth: 620,
      actions: [
        IdeButton(label: l10n.modelsSave, onPressed: _save),
        IdeButton(
          label: l10n.commonCancel,
          secondary: true,
          onPressed: () => Navigator.pop(context),
        ),
        if (_hasAnyValue)
          IdeButton(
            label: l10n.modelsDisplayNamesResetAll,
            secondary: true,
            onPressed: _resetAll,
          ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.modelsDisplayNamesDescription,
            style: TextStyle(fontSize: 12, height: 18 / 12, color: muted),
          ),
          if (_rows.length > 4) ...[
            const SizedBox(height: 10),
            IdeInputBox(
              controller: _search,
              placeholder: l10n.modelsDisplayNamesSearch,
              semanticsLabel: l10n.modelsDisplayNamesSearch,
            ),
          ],
          const SizedBox(height: 10),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_rows.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        l10n.modelsDisplayNamesEmpty,
                        style: TextStyle(fontSize: 12, color: muted),
                      ),
                    )
                  else
                    for (var i = 0; i < filtered.length; i++) ...[
                      if (i > 0)
                        Divider(height: 1, thickness: 1, color: border),
                      _buildModelRow(filtered[i], fg: fg, muted: muted),
                    ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.modelsDisplayNamesCustomHeading,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: fg,
                          ),
                        ),
                      ),
                      IdeButton(
                        label: l10n.modelsDisplayNamesAddRule,
                        icon: Codicons.add,
                        secondary: true,
                        onPressed: _addCustomRule,
                      ),
                    ],
                  ),
                  if (_custom.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    for (final row in _custom)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: _buildCustomRow(row, l10n: l10n, muted: muted),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildModelRow(
    _ModelRow row, {
    required Color fg,
    required Color muted,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                row.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: fg),
              ),
              Text(
                '${row.sourceLabel} · ${row.rawId}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: muted),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 180,
          child: IdeInputBox(
            controller: row.controller,
            placeholder: row.autoName,
            semanticsLabel: row.rawId,
            onChanged: (_) => setState(() {}),
          ),
        ),
        SizedBox(
          width: 28,
          child: row.controller.text.trim().isNotEmpty
              ? IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 24,
                    height: 24,
                  ),
                  iconSize: 14,
                  color: muted,
                  icon: const Icon(Codicons.close),
                  onPressed: () => setState(() => row.controller.clear()),
                )
              : null,
        ),
      ],
    ),
  );

  Widget _buildCustomRow(
    _CustomRuleRow row, {
    required AppLocalizations l10n,
    required Color muted,
  }) => Row(
    children: [
      Expanded(
        child: IdeInputBox(
          controller: row.keyController,
          placeholder: l10n.modelsDisplayNamesKeyPlaceholder,
          semanticsLabel: l10n.modelsDisplayNamesKeyPlaceholder,
          onChanged: (_) => setState(() {}),
        ),
      ),
      const SizedBox(width: 8),
      SizedBox(
        width: 180,
        child: IdeInputBox(
          controller: row.valueController,
          placeholder: l10n.modelsDisplayNamesValuePlaceholder,
          semanticsLabel: l10n.modelsDisplayNamesValuePlaceholder,
          onChanged: (_) => setState(() {}),
        ),
      ),
      SizedBox(
        width: 28,
        child: IconButton(
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 24, height: 24),
          iconSize: 14,
          color: muted,
          icon: const Icon(Codicons.trash),
          onPressed: () => _removeCustomRule(row),
        ),
      ),
    ],
  );
}
