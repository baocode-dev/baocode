import 'dart:math' as math;

import 'package:flutter/material.dart' show Colors;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../base/smooth_scroll.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_input.dart';
import '../ide/ide_menu.dart';
import '../ide/ide_modal.dart';
import '../kernel/plugins/plugin_status.dart'
    show
        PluginPromptFormField,
        PluginPromptFormFieldType,
        PluginPromptFormRequest,
        PluginPromptRequest;
import '../l10n/l10n.dart';
import '../settings/pages/settings_dropdown.dart';
import '../settings/pages/settings_widgets.dart'
    show
        SettingsCard,
        SettingsColors,
        SettingsSegmented,
        SettingsSwitch,
        SettingsText;
import '../theme/codicons.dart';
import '../theme/workbench_theme.dart' show themeColors;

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

/// Displays a multi-field modal form requested by a plugin via
/// `host/promptForm`.
///
/// Resolves localized labels from [request] using the ambient [Locale],
/// validates required and numeric fields inline, and returns a map of strongly
/// typed values (`String`, `num`, `bool`) or `null` when cancelled/dismissed.
Future<Map<String, Object?>?> showPluginPromptFormDialog(
  BuildContext context,
  PluginPromptFormRequest request,
) => showIdeModal<Map<String, Object?>>(
  context,
  builder: (context) => PluginPromptFormModal(request: request),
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
    final cancelText = request.cancelLabel?.resolve(locale).trim();
    final cancelLabel = (cancelText != null && cancelText.isNotEmpty)
        ? cancelText
        : l10n.commonCancel;
    final effectivePlaceholder = (placeholder != null && placeholder.isNotEmpty)
        ? placeholder
        : null;

    return IdeModal(
      title: title,
      maxWidth: 440,
      onClose: _cancel,
      actions: [
        IdeButton(label: cancelLabel, secondary: true, onPressed: _cancel),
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

/// Multi-field modal form widget backing [showPluginPromptFormDialog].
///
/// Reuses [IdeModal], [SettingsCard], [SettingsDropdown], [SettingsSegmented],
/// [SettingsSwitch], and [IdeInputBox] for consistent density and styling with
/// BaoCode's settings and plugin configuration forms.
class PluginPromptFormModal extends StatefulWidget {
  const PluginPromptFormModal({
    super.key,
    required this.request,
    this.onSubmit,
    this.onCancel,
  });

  final PluginPromptFormRequest request;
  final ValueChanged<Map<String, Object?>>? onSubmit;
  final VoidCallback? onCancel;

  @override
  State<PluginPromptFormModal> createState() => _PluginPromptFormModalState();
}

class _PluginPromptFormModalState extends State<PluginPromptFormModal> {
  final Map<String, TextEditingController> _textControllers = {};
  final Map<String, FocusNode> _focusNodes = {};
  final Map<String, GlobalKey> _fieldKeys = {};
  final Map<String, bool> _obscured = {};
  final Map<String, bool> _boolValues = {};
  final Map<String, String?> _enumValues = {};
  final Set<String> _touched = {};

  bool _submitted = false;
  bool _closed = false;
  String? _firstInputKey;

  @override
  void initState() {
    super.initState();
    for (final field in widget.request.fields) {
      _fieldKeys[field.key] = GlobalKey();
      switch (field.type) {
        case PluginPromptFormFieldType.string:
          _firstInputKey ??= field.key;
          final initial = field.defaultValue is String
              ? field.defaultValue! as String
              : '';
          _textControllers[field.key] = TextEditingController(text: initial);
          _focusNodes[field.key] = FocusNode();
          if (field.secret) _obscured[field.key] = true;
        case PluginPromptFormFieldType.number:
          _firstInputKey ??= field.key;
          final initial = switch (field.defaultValue) {
            final num n when n.isFinite => _formatNumber(n),
            _ => '',
          };
          _textControllers[field.key] = TextEditingController(text: initial);
          _focusNodes[field.key] = FocusNode();
        case PluginPromptFormFieldType.boolean:
          _boolValues[field.key] = field.defaultValue == true;
        case PluginPromptFormFieldType.enumeration:
          final initial = field.defaultValue is String
              ? field.defaultValue! as String
              : null;
          final validInitial =
              initial != null && field.options.any((o) => o.value == initial)
              ? initial
              : null;
          _enumValues[field.key] = validInitial;
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _textControllers.values) {
      controller.dispose();
    }
    for (final node in _focusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  static String _formatNumber(num value) {
    if (value is int) return '$value';
    if (value == value.truncateToDouble()) return '${value.toInt()}';
    return '$value';
  }

  String? _validateField(
    PluginPromptFormField field,
    AppLocalizations l10n,
    String locale, {
    required bool force,
  }) {
    final label = field.label.resolve(locale).trim();
    final touched = _touched.contains(field.key);
    switch (field.type) {
      case PluginPromptFormFieldType.string:
        if (!force && !_submitted && !touched) return null;
        final text = _textControllers[field.key]?.text ?? '';
        if (field.required && text.trim().isEmpty) {
          return l10n.pluginsPromptFormRequired(label);
        }
        return null;

      case PluginPromptFormFieldType.number:
        final raw = (_textControllers[field.key]?.text ?? '').trim();
        if (raw.isEmpty) {
          if (!force && !_submitted && !touched) return null;
          if (field.required) {
            return l10n.pluginsPromptFormRequired(label);
          }
          return null;
        }
        // Validate non-empty numeric values immediately so invalid digits or
        // out-of-range numbers report inline without waiting for submit.
        final parsed = num.tryParse(raw);
        if (parsed == null || !parsed.isFinite) {
          return l10n.pluginsConfigInvalidNumber(label);
        }
        if (field.integer &&
            (parsed is! int && parsed != parsed.truncateToDouble())) {
          return l10n.pluginsPromptFormInvalidInteger(label);
        }
        final min = field.min;
        final max = field.max;
        if ((min != null && parsed < min) || (max != null && parsed > max)) {
          if (min != null && max != null) {
            return l10n.pluginsPromptFormNumberRange(
              label,
              _formatNumber(min),
              _formatNumber(max),
            );
          }
          if (min != null) {
            return l10n.pluginsPromptFormNumberMin(label, _formatNumber(min));
          }
          return l10n.pluginsPromptFormNumberMax(label, _formatNumber(max!));
        }
        return null;

      case PluginPromptFormFieldType.boolean:
        return null;

      case PluginPromptFormFieldType.enumeration:
        if (!force && !_submitted && !touched) return null;
        if (field.required && _enumValues[field.key] == null) {
          return l10n.pluginsPromptFormRequired(label);
        }
        return null;
    }
  }

  void _submit() {
    if (_closed) return;
    final l10n = context.l10n;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';

    String? firstInvalidKey;
    for (final field in widget.request.fields) {
      final error = _validateField(field, l10n, locale, force: true);
      if (error != null) {
        firstInvalidKey ??= field.key;
      }
    }

    if (firstInvalidKey != null) {
      setState(() => _submitted = true);
      _focusNodes[firstInvalidKey]?.requestFocus();
      final ctx = _fieldKeys[firstInvalidKey]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.25,
          duration: const Duration(milliseconds: 140),
        );
      }
      return;
    }

    final result = <String, Object?>{};
    for (final field in widget.request.fields) {
      switch (field.type) {
        case PluginPromptFormFieldType.string:
          result[field.key] = _textControllers[field.key]?.text ?? '';
        case PluginPromptFormFieldType.number:
          final raw = (_textControllers[field.key]?.text ?? '').trim();
          if (raw.isNotEmpty) {
            final parsed = num.parse(raw);
            result[field.key] = field.integer ? parsed.toInt() : parsed;
          }
        case PluginPromptFormFieldType.boolean:
          result[field.key] = _boolValues[field.key] ?? false;
        case PluginPromptFormFieldType.enumeration:
          if (_enumValues[field.key] case final value?) {
            result[field.key] = value;
          }
      }
    }

    _closed = true;
    if (widget.onSubmit case final onSubmit?) {
      onSubmit(result);
    } else {
      Navigator.of(context).pop<Map<String, Object?>>(result);
    }
  }

  void _cancel() {
    if (_closed) return;
    _closed = true;
    if (widget.onCancel case final onCancel?) {
      onCancel();
    } else {
      Navigator.of(context).pop<Map<String, Object?>>(null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    final request = widget.request;
    final title = request.title.resolve(locale).trim();
    final message = request.message?.resolve(locale).trim();
    final confirmText = request.confirmLabel?.resolve(locale).trim();
    final confirmLabel = (confirmText != null && confirmText.isNotEmpty)
        ? confirmText
        : l10n.pluginsPromptConfirm;
    final cancelText = request.cancelLabel?.resolve(locale).trim();
    final cancelLabel = (cancelText != null && cancelText.isNotEmpty)
        ? cancelText
        : l10n.commonCancel;
    final viewportHeight = MediaQuery.sizeOf(context).height;

    return IdeModal(
      title: title,
      maxWidth: 520,
      maxHeight: math.max(260.0, viewportHeight * 0.86),
      onClose: _cancel,
      bodyPadding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      actions: [
        IdeButton(label: cancelLabel, secondary: true, onPressed: _cancel),
        IdeButton(label: confirmLabel, onPressed: _submit),
      ],
      child: SmoothScrolling(
        builder: (context, controller) => ScrollEdgeFade(
          fadeLength: 18,
          child: SingleChildScrollView(
            controller: controller,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (message != null && message.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      message,
                      style: SettingsText.description.copyWith(
                        color: SettingsColors.textSecondary,
                        fontSize: 12,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
                SettingsCard(
                  children: [
                    for (final field in request.fields)
                      KeyedSubtree(
                        key: _fieldKeys[field.key],
                        child: _buildFieldRow(context, field, l10n, locale),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFieldRow(
    BuildContext context,
    PluginPromptFormField field,
    AppLocalizations l10n,
    String locale,
  ) {
    final label = field.label.resolve(locale).trim();
    final rawDesc = field.description?.resolve(locale).trim();
    final description = (rawDesc != null && rawDesc.isNotEmpty)
        ? rawDesc
        : null;
    final rawPlaceholder = field.placeholder?.resolve(locale).trim();
    final placeholder = (rawPlaceholder != null && rawPlaceholder.isNotEmpty)
        ? rawPlaceholder
        : null;
    final error = _validateField(field, l10n, locale, force: false);

    switch (field.type) {
      case PluginPromptFormFieldType.string:
        final controller = _textControllers[field.key]!;
        final focusNode = _focusNodes[field.key]!;
        final obscured = field.secret && (_obscured[field.key] ?? true);
        final multiline = !field.secret && field.multiline;
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _PromptFieldHeading(
                label: label,
                description: description,
                required: field.required,
              ),
              const SizedBox(height: 6),
              IdeInputBox(
                controller: controller,
                focusNode: focusNode,
                placeholder: placeholder,
                semanticsLabel: label,
                fontSize: 12.5,
                lineHeight: 18,
                radius: IdeModal.buttonRadius,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                autofocus: field.key == _firstInputKey,
                obscureText: obscured,
                minLines: multiline ? 3 : 1,
                maxLines: multiline ? 5 : 1,
                validation: error == null ? null : IdeInputValidation(error),
                onChanged: (_) => setState(() => _touched.add(field.key)),
                onSubmitted: multiline ? null : (_) => _submit(),
                shortcuts: multiline
                    ? {
                        const SingleActivator(
                          LogicalKeyboardKey.enter,
                          meta: true,
                        ): _submit,
                        const SingleActivator(
                          LogicalKeyboardKey.enter,
                          control: true,
                        ): _submit,
                      }
                    : const {},
                toggles: [
                  if (field.secret)
                    IdeActionButton(
                      icon: obscured ? Codicons.eye : Codicons.eyeClosed,
                      tooltip: obscured
                          ? l10n.pluginsPromptShowSecret
                          : l10n.pluginsPromptHideSecret,
                      iconSize: 14,
                      onPressed: () =>
                          setState(() => _obscured[field.key] = !obscured),
                    ),
                ],
              ),
            ],
          ),
        );

      case PluginPromptFormFieldType.number:
        final controller = _textControllers[field.key]!;
        final focusNode = _focusNodes[field.key]!;
        final input = IdeInputBox(
          controller: controller,
          focusNode: focusNode,
          placeholder: placeholder,
          semanticsLabel: label,
          fontSize: 12.5,
          lineHeight: 18,
          radius: IdeModal.buttonRadius,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          autofocus: field.key == _firstInputKey,
          validation: error == null ? null : IdeInputValidation(error),
          onChanged: (_) => setState(() => _touched.add(field.key)),
          onSubmitted: (_) => _submit(),
        );
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 360) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PromptFieldHeading(
                      label: label,
                      description: description,
                      required: field.required,
                    ),
                    const SizedBox(height: 6),
                    input,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: error != null
                    ? CrossAxisAlignment.start
                    : CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(top: error != null ? 4 : 0),
                      child: _PromptFieldHeading(
                        label: label,
                        description: description,
                        required: field.required,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  SizedBox(width: 196, child: input),
                ],
              );
            },
          ),
        );

      case PluginPromptFormFieldType.boolean:
        final value = _boolValues[field.key] ?? false;
        void toggle(bool next) => setState(() {
          _boolValues[field.key] = next;
          _touched.add(field.key);
        });
        return HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => toggle(!value),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              color: hovered ? SettingsColors.hover : Colors.transparent,
              child: Row(
                children: [
                  Expanded(
                    child: _PromptFieldHeading(
                      label: label,
                      description: description,
                    ),
                  ),
                  const SizedBox(width: 12),
                  SettingsSwitch(
                    value: value,
                    semanticLabel: label,
                    onChanged: toggle,
                  ),
                ],
              ),
            ),
          ),
        );

      case PluginPromptFormFieldType.enumeration:
        final selected = _enumValues[field.key];
        final labels = {
          for (final opt in field.options)
            opt.value: opt.label.resolve(locale).trim(),
        };
        final canSegment =
            selected != null &&
            field.options.length >= 2 &&
            field.options.length <= 3 &&
            labels.values.every((text) => text.runes.length <= 6);
        final Widget control;
        if (canSegment) {
          control = SettingsSegmented<String>(
            value: selected,
            options: [
              for (final opt in field.options)
                (value: opt.value, label: labels[opt.value]!),
            ],
            onChanged: (next) => setState(() {
              _enumValues[field.key] = next;
              _touched.add(field.key);
            }),
          );
        } else {
          final shown = selected != null
              ? labels[selected]!
              : l10n.pluginsConfigSelectPlaceholder;
          control = SettingsDropdown(
            current: shown,
            semanticLabel: '$label: $shown',
            entries: () => [
              for (final opt in field.options)
                IdeMenuAction(
                  labels[opt.value]!,
                  checked: opt.value == selected,
                  onSelected: () => setState(() {
                    _enumValues[field.key] = opt.value;
                    _touched.add(field.key);
                  }),
                ),
            ],
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth < 360) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _PromptFieldHeading(
                          label: label,
                          description: description,
                          required: field.required,
                        ),
                        const SizedBox(height: 6),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: control,
                        ),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(
                        child: _PromptFieldHeading(
                          label: label,
                          description: description,
                          required: field.required,
                        ),
                      ),
                      const SizedBox(width: 14),
                      control,
                    ],
                  );
                },
              ),
              if (error != null) ...[
                const SizedBox(height: 5),
                Text(
                  error,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: themeColors['errorForeground'],
                  ),
                ),
              ],
            ],
          ),
        );
    }
  }
}

class _PromptFieldHeading extends StatelessWidget {
  const _PromptFieldHeading({
    required this.label,
    this.description,
    this.required = false,
  });

  final String label;
  final String? description;
  final bool required;

  @override
  Widget build(BuildContext context) {
    final labelStyle = SettingsText.label.copyWith(
      fontSize: 12.5,
      fontWeight: FontWeight.w500,
      height: 1.35,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(label, style: labelStyle)),
            if (required)
              Text(
                ' *',
                style: labelStyle.copyWith(
                  color: themeColors['errorForeground'],
                ),
              ),
          ],
        ),
        if (description case final desc?) ...[
          const SizedBox(height: 1),
          Text(
            desc,
            style: SettingsText.description.copyWith(
              fontSize: 11.5,
              height: 1.4,
              color: SettingsColors.textTertiary,
            ),
          ),
        ],
      ],
    );
  }
}
