import 'package:flutter/widgets.dart';

import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_input.dart';
import '../ide/ide_menu.dart';
import '../ide/ide_modal.dart';
import '../kernel/plugins/plugin_manifest.dart'
    show LocalizedText, PluginConfigField, PluginConfigFieldType;
import '../kernel/plugins/plugin_status.dart'
    show PluginPromptFormRequest, PluginPromptRequest;
import '../l10n/l10n.dart';
import '../settings/pages/settings_dropdown.dart';
import '../settings/pages/settings_widgets.dart'
    show SettingsSwitchRow, SettingsText;
import '../theme/codicons.dart';

/// Displays a modal input dialog requested by a plugin via `host/promptInput`.
///
/// Resolves localized labels from [request] using the ambient [Locale],
/// supports masked secret input and [PluginPromptRequest.defaultValue], submits
/// on Enter, and returns the entered string or `null` when cancelled/dismissed.
Future<String?> showPluginPromptDialog(
  BuildContext context,
  PluginPromptRequest request,
) => showIdeModal<String>(
  context,
  builder: (context) => _PluginPromptModal(request: request),
);

class _PluginPromptModal extends StatefulWidget {
  const _PluginPromptModal({required this.request});

  final PluginPromptRequest request;

  @override
  State<_PluginPromptModal> createState() => _PluginPromptModalState();
}

class _PluginPromptModalState extends State<_PluginPromptModal> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.request.defaultValue ?? '',
  );
  late bool _obscure = widget.request.secret;
  bool _closed = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_closed) return;
    _closed = true;
    Navigator.of(context).pop<String>(_controller.text);
  }

  void _cancel() {
    if (_closed) return;
    _closed = true;
    Navigator.of(context).pop<String>(null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    final request = widget.request;
    final title = request.title.resolve(locale).trim();
    final message = request.message?.resolve(locale).trim();
    final placeholder = request.placeholder?.resolve(locale).trim();
    final confirmText = request.confirmLabel?.resolve(locale).trim();
    final confirmLabel = (confirmText != null && confirmText.isNotEmpty)
        ? confirmText
        : l10n.pluginsPromptConfirm;
    final effectivePlaceholder = (placeholder != null && placeholder.isNotEmpty)
        ? placeholder
        : null;

    return IdeModal(
      title: title,
      maxWidth: 440,
      onClose: _cancel,
      actions: [
        IdeButton(
          label: l10n.commonCancel,
          secondary: true,
          onPressed: _cancel,
        ),
        IdeButton(label: confirmLabel, onPressed: _submit),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (message != null && message.isNotEmpty) ...[
            Text(message, style: SettingsText.description),
            const SizedBox(height: 10),
          ],
          IdeInputBox(
            controller: _controller,
            placeholder: effectivePlaceholder,
            semanticsLabel: effectivePlaceholder ?? title,
            obscureText: _obscure,
            autofocus: true,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            onSubmitted: (_) => _submit(),
            toggles: [
              if (request.secret)
                IdeActionButton(
                  icon: _obscure ? Codicons.eye : Codicons.eyeClosed,
                  tooltip: _obscure
                      ? l10n.pluginsPromptShowSecret
                      : l10n.pluginsPromptHideSecret,
                  iconSize: 14,
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Displays a multi-field modal form requested by a plugin via `host/promptForm`.
Future<Map<String, Object>?> showPluginPromptFormDialog(
  BuildContext context,
  PluginPromptFormRequest request,
) => showIdeModal<Map<String, Object>>(
  context,
  builder: (_) => _PluginPromptFormModal(request),
);

class _PluginPromptFormModal extends StatefulWidget {
  const _PluginPromptFormModal(this.request);
  final PluginPromptFormRequest request;
  @override
  State<_PluginPromptFormModal> createState() => _PluginPromptFormModalState();
}

class _PluginPromptFormModalState extends State<_PluginPromptFormModal> {
  final _controllers = <String, TextEditingController>{};
  final _revealed = <String>{};
  final _values = <String, Object>{};
  final _errors = <String, String>{};
  bool _closed = false;

  String get _locale =>
      Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';

  String? _resolve(LocalizedText? text, String locale) =>
      switch (text?.resolve(locale).trim()) {
        final value? when value.isNotEmpty => value,
        _ => null,
      };

  @override
  void initState() {
    super.initState();
    for (final field in widget.request.fields) {
      if (field.type == PluginConfigFieldType.boolean) {
        _values[field.key] = field.defaultValue == true;
      } else if (field.type == PluginConfigFieldType.enumeration) {
        _values[field.key] = field.defaultValue ?? field.enumValues.first;
      } else {
        _controllers[field.key] = TextEditingController(
          text: '${field.defaultValue ?? ''}',
        );
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _close([Map<String, Object>? values]) {
    if (_closed) return;
    _closed = true;
    Navigator.of(context).pop<Map<String, Object>>(values);
  }

  void _submit() {
    final l10n = context.l10n;
    final errors = <String, String>{};
    final result = <String, Object>{};
    for (final field in widget.request.fields) {
      final label = field.titleFor(_locale).trim();
      final controller = _controllers[field.key];
      if (controller == null) {
        result[field.key] = _values[field.key]!;
      } else if (field.type == PluginConfigFieldType.string) {
        if (field.required && controller.text.trim().isEmpty) {
          errors[field.key] = l10n.pluginsPromptRequired(label);
        } else {
          result[field.key] = controller.text;
        }
      } else {
        final raw = controller.text.trim();
        final parsed = num.tryParse(raw);
        if (raw.isEmpty && field.required) {
          errors[field.key] = l10n.pluginsPromptRequired(label);
        } else if (raw.isNotEmpty && (parsed == null || !parsed.isFinite)) {
          errors[field.key] = l10n.pluginsConfigInvalidNumber(label);
        } else if (parsed != null) {
          result[field.key] = parsed;
        }
      }
    }
    if (errors.isEmpty) return _close(result);
    setState(
      () => _errors
        ..clear()
        ..addAll(errors),
    );
  }

  Widget _buildField(PluginConfigField field, String locale, bool autofocus) {
    final l10n = context.l10n;
    final rawLabel = field.titleFor(locale).trim();
    final label = field.required ? '$rawLabel *' : rawLabel;
    final description = field.descriptionFor(locale);
    if (field.type == PluginConfigFieldType.boolean) {
      return SettingsSwitchRow(
        label: label,
        description: description,
        value: _values[field.key] == true,
        onChanged: (v) => setState(() => _values[field.key] = v),
      );
    }
    final multiline = widget.request.multilineKeys.contains(field.key);
    final masked = field.secret && !multiline;
    final obscured = masked && !_revealed.contains(field.key);
    final error = _errors[field.key];
    final selected = _values[field.key] as String?;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        Text(label, style: SettingsText.label),
        if (description case final text? when text.isNotEmpty)
          Text(text, style: SettingsText.description),
        if (field.type == PluginConfigFieldType.enumeration)
          Align(
            alignment: Alignment.centerLeft,
            child: SettingsDropdown(
              current: field.enumLabelFor(selected!, locale),
              semanticLabel: rawLabel,
              entries: () => [
                for (final option in field.enumValues)
                  IdeMenuAction(
                    field.enumLabelFor(option, locale),
                    checked: option == selected,
                    onSelected: () =>
                        setState(() => _values[field.key] = option),
                  ),
              ],
            ),
          )
        else
          IdeInputBox(
            controller: _controllers[field.key]!,
            placeholder: field.placeholderFor(locale),
            semanticsLabel: rawLabel,
            minLines: multiline ? 3 : 1,
            maxLines: multiline ? 5 : 1,
            obscureText: obscured,
            autofocus: autofocus,
            validation: error == null ? null : IdeInputValidation(error),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            onChanged: (_) {
              if (_errors.remove(field.key) != null) setState(() {});
            },
            onSubmitted: multiline ? null : (_) => _submit(),
            toggles: [
              if (masked)
                IdeActionButton(
                  icon: obscured ? Codicons.eye : Codicons.eyeClosed,
                  tooltip: obscured
                      ? l10n.pluginsPromptShowSecret
                      : l10n.pluginsPromptHideSecret,
                  iconSize: 14,
                  onPressed: () => setState(() {
                    if (!_revealed.remove(field.key)) _revealed.add(field.key);
                  }),
                ),
            ],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = _locale;
    final request = widget.request;
    final message = _resolve(request.message, locale);
    final cancel = _resolve(request.cancelLabel, locale) ?? l10n.commonCancel;
    final confirm =
        _resolve(request.confirmLabel, locale) ?? l10n.pluginsPromptConfirm;
    final firstInput = request.fields.indexWhere(
      (f) => _controllers.containsKey(f.key),
    );
    return IdeModal(
      title: request.title.resolve(locale).trim(),
      maxWidth: 460,
      onClose: _close,
      actions: [
        IdeButton(label: cancel, secondary: true, onPressed: _close),
        IdeButton(label: confirm, onPressed: _submit),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              if (message != null)
                Text(message, style: SettingsText.description),
              for (final (i, f) in request.fields.indexed)
                _buildField(f, locale, i == firstInput),
            ],
          ),
        ),
      ),
    );
  }
}
