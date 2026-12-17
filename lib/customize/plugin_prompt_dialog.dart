import 'package:flutter/widgets.dart';

import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_input.dart';
import '../ide/ide_modal.dart';
import '../kernel/plugins/plugin_status.dart' show PluginPromptRequest;
import '../l10n/l10n.dart';
import '../settings/pages/settings_widgets.dart' show SettingsText;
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
