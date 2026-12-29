import 'package:flutter/material.dart';

import '../chat/widgets/hover_builder.dart';
import '../icons/brand_logos.dart' show BrandLogo;
import '../ide/ide_button.dart';
import '../ide/ide_modal.dart';
import '../ide/ide_switch.dart';
import '../l10n/l10n.dart';
import '../models/model_provider.dart';
import '../settings/pages/model_dialogs.dart' show ModelCheckbox;
import '../settings/pages/settings_widgets.dart'
    show SettingsCard, SettingsColors, SettingsText;
import '../theme/codicons.dart';

/// Display descriptor for a configured provider in plugin model-proxy consent
/// and detail access controls.
@immutable
class PluginModelProxyProviderOption {
  const PluginModelProxyProviderOption({
    required this.id,
    required this.name,
    required this.detail,
    this.brandLogo,
    this.icon = Codicons.cloud,
    this.isAccountPool = false,
  });

  final String id;
  final String name;

  /// Compact secondary summary, e.g. `OpenAI · 4 个模型` or `Codex 账号池 · 2 个账号`.
  final String detail;

  /// Optional asset name for [BrandLogo].
  final String? brandLogo;

  /// Fallback Codicon used when [brandLogo] is null.
  final IconData icon;

  /// Whether this provider uses a pooled account login (Codex / Antigravity).
  final bool isAccountPool;

  /// Friendly protocol display label for a [ProviderProtocol] enum value.
  static String protocolLabel(ProviderProtocol protocol) => switch (protocol) {
    ProviderProtocol.anthropic => 'Anthropic',
    ProviderProtocol.openaiChat => 'OpenAI Chat',
    ProviderProtocol.openaiResponses => 'OpenAI Responses',
    ProviderProtocol.gemini => 'Gemini',
    ProviderProtocol.codex => 'Codex',
    ProviderProtocol.antigravity => 'Antigravity',
  };

  /// Friendly protocol display label for a protocol enum name or serialized id.
  static String protocolLabelOf(String protocol) {
    final parsed = ProviderProtocol.values
        .where((p) => p.name == protocol || p.id == protocol)
        .firstOrNull;
    return parsed != null ? protocolLabel(parsed) : protocol;
  }

  /// Builds a display descriptor from a configured [ModelProvider] using [l10n].
  static PluginModelProxyProviderOption fromProvider(
    AppLocalizations l10n,
    ModelProvider provider,
  ) {
    final isPool = provider.protocol.usesAccounts;
    final label = protocolLabel(provider.protocol);
    final detail = isPool
        ? l10n.pluginsModelProxyAccountPool(
            label,
            provider.accounts.where((a) => a.enabled).length,
          )
        : '$label · ${l10n.pluginsModelProxyModelCount(provider.models.where((m) => m.enabled).length)}';
    return PluginModelProxyProviderOption(
      id: provider.id,
      name: provider.name,
      detail: detail,
      icon: isPool ? Codicons.account : Codicons.server,
      isAccountPool: isPool,
    );
  }
}

/// First-time consent dialog shown when a plugin declaring `usesAppModels`
/// requests access to BaoCode's local model proxy.
///
/// Returns the selected provider IDs on approval, or `null` when denied or
/// dismissed.
class PluginModelProxyConsentModal extends StatefulWidget {
  const PluginModelProxyConsentModal({
    super.key,
    required this.pluginLabel,
    required this.providers,
    this.initialSelected = const {},
    this.title,
    this.description,
    this.denyLabel,
    this.allowLabel,
    this.emptyLabel,
    this.onDeny,
    this.onAllow,
  });

  final String pluginLabel;
  final List<PluginModelProxyProviderOption> providers;

  /// Initial checked provider IDs (defaults to empty for safe opt-in).
  final Set<String> initialSelected;

  final String? title;
  final String? description;
  final String? denyLabel;
  final String Function(int count)? allowLabel;
  final String? emptyLabel;
  final VoidCallback? onDeny;
  final ValueChanged<Set<String>>? onAllow;

  /// Opens this consent modal above [context] and returns the approved provider
  /// IDs, or `null` when denied or closed.
  static Future<Set<String>?> show(
    BuildContext context, {
    required String pluginLabel,
    required List<PluginModelProxyProviderOption> providers,
    Set<String> initialSelected = const {},
    String? title,
    String? description,
    String? denyLabel,
    String Function(int count)? allowLabel,
    String? emptyLabel,
  }) => showIdeModal<Set<String>>(
    context,
    builder: (context) => PluginModelProxyConsentModal(
      pluginLabel: pluginLabel,
      providers: providers,
      initialSelected: initialSelected,
      title: title,
      description: description,
      denyLabel: denyLabel,
      allowLabel: allowLabel,
      emptyLabel: emptyLabel,
      onDeny: () => Navigator.of(context).pop(null),
      onAllow: (selected) => Navigator.of(context).pop(selected),
    ),
  );

  @override
  State<PluginModelProxyConsentModal> createState() =>
      _PluginModelProxyConsentModalState();
}

class _PluginModelProxyConsentModalState
    extends State<PluginModelProxyConsentModal> {
  late final Set<String> _selected = {
    for (final id in widget.initialSelected)
      if (widget.providers.any((p) => p.id == id)) id,
  };

  void _toggle(String id, bool checked) {
    setState(() {
      if (checked) {
        _selected.add(id);
      } else {
        _selected.remove(id);
      }
    });
  }

  void _deny() {
    if (widget.onDeny case final onDeny?) {
      onDeny();
    } else {
      Navigator.of(context).maybePop(null);
    }
  }

  void _allow() {
    if (_selected.isEmpty) return;
    final picked = Set<String>.unmodifiable(_selected);
    if (widget.onAllow case final onAllow?) {
      onAllow(picked);
    } else {
      Navigator.of(context).maybePop(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final count = _selected.length;
    final title =
        widget.title ?? l10n.pluginsModelProxyTitle(widget.pluginLabel);
    final description = widget.description ?? l10n.pluginsModelProxyDescription;
    final denyLabel = widget.denyLabel ?? l10n.pluginsModelProxyDeny;
    final allowText =
        widget.allowLabel?.call(count) ?? l10n.pluginsModelProxyAllow(count);
    final emptyLabel = widget.emptyLabel ?? l10n.pluginsModelProxyEmpty;

    return IdeModal(
      maxWidth: 444,
      title: title,
      onClose: _deny,
      bodyPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      actions: [
        IdeButton(label: denyLabel, secondary: true, onPressed: _deny),
        IdeButton(label: allowText, onPressed: count == 0 ? null : _allow),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            description,
            style: SettingsText.description.copyWith(
              color: SettingsColors.textSecondary,
              fontSize: 12,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 12),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: SingleChildScrollView(
              child: SettingsCard(
                children: widget.providers.isEmpty
                    ? [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                          child: Text(
                            emptyLabel,
                            style: SettingsText.description.copyWith(
                              color: SettingsColors.textTertiary,
                            ),
                          ),
                        ),
                      ]
                    : [
                        for (final provider in widget.providers)
                          _ConsentProviderRow(
                            provider: provider,
                            checked: _selected.contains(provider.id),
                            onChanged: (checked) =>
                                _toggle(provider.id, checked),
                          ),
                      ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConsentProviderRow extends StatelessWidget {
  const _ConsentProviderRow({
    required this.provider,
    required this.checked,
    required this.onChanged,
  });

  final PluginModelProxyProviderOption provider;
  final bool checked;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(!checked),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          color: hovered ? SettingsColors.hover : Colors.transparent,
          child: Row(
            children: [
              ModelCheckbox(
                checked: checked,
                onChanged: onChanged,
                semanticLabel: provider.name,
              ),
              const SizedBox(width: 10),
              _ProviderMark(provider: provider),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  provider.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SettingsText.label.copyWith(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                flex: 0,
                child: Text(
                  provider.detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SettingsText.description.copyWith(
                    fontSize: 11.5,
                    color: SettingsColors.textTertiary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact detail-page section controlling which configured providers a plugin
/// declaring `usesAppModels` may reach through BaoCode's local model proxy.
///
/// Follows the `SettingsGroup` + `SettingsCard` pattern with no status dots or
/// badges: a subtle `撤销全部` action appears in the heading only when at least
/// one provider is authorized.
class PluginModelProxySection extends StatelessWidget {
  const PluginModelProxySection({
    super.key,
    required this.providers,
    required this.allowedProviderIds,
    required this.onToggleProvider,
    required this.onRevokeAll,
    this.heading,
    this.revokeLabel,
    this.footnote,
    this.emptyLabel,
  });

  final List<PluginModelProxyProviderOption> providers;
  final Set<String> allowedProviderIds;
  final void Function(String providerId, bool allowed) onToggleProvider;
  final VoidCallback onRevokeAll;

  final String? heading;
  final String? revokeLabel;
  final String? footnote;
  final String? emptyLabel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final hasAccess = providers.any((p) => allowedProviderIds.contains(p.id));
    final headingText = heading ?? l10n.pluginsModelProxyHeading;
    final revokeText = revokeLabel ?? l10n.pluginsModelProxyRevokeAll;
    final footnoteText = footnote ?? l10n.pluginsModelProxyFootnote;
    final emptyText = emptyLabel ?? l10n.pluginsModelProxyEmpty;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 4, 8),
            child: Row(
              children: [
                Expanded(child: Text(headingText, style: SettingsText.heading)),
                if (hasAccess)
                  _QuietTextAction(label: revokeText, onTap: onRevokeAll),
              ],
            ),
          ),
          SettingsCard(
            children: providers.isEmpty
                ? [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      child: Text(
                        emptyText,
                        style: SettingsText.description.copyWith(
                          color: SettingsColors.textTertiary,
                        ),
                      ),
                    ),
                  ]
                : [
                    for (final provider in providers)
                      _DetailProviderSwitchRow(
                        provider: provider,
                        value: allowedProviderIds.contains(provider.id),
                        onChanged: (value) =>
                            onToggleProvider(provider.id, value),
                      ),
                  ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
            child: Text(
              footnoteText,
              style: SettingsText.description.copyWith(
                fontSize: 11.5,
                height: 1.4,
                color: SettingsColors.textTertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailProviderSwitchRow extends StatelessWidget {
  const _DetailProviderSwitchRow({
    required this.provider,
    required this.value,
    required this.onChanged,
  });

  final PluginModelProxyProviderOption provider;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(!value),
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          color: hovered ? SettingsColors.hover : Colors.transparent,
          child: Row(
            children: [
              _ProviderMark(provider: provider),
              const SizedBox(width: 9),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        provider.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SettingsText.label.copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      flex: 0,
                      child: Text(
                        provider.detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SettingsText.description.copyWith(
                          fontSize: 11.5,
                          color: SettingsColors.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              IdeSwitch(
                value: value,
                semanticLabel: provider.name,
                onChanged: onChanged,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProviderMark extends StatelessWidget {
  const _ProviderMark({required this.provider});

  final PluginModelProxyProviderOption provider;

  @override
  Widget build(BuildContext context) {
    final color = SettingsColors.textSecondary;
    if (provider.brandLogo case final brand?) {
      return SizedBox(
        width: 15,
        height: 15,
        child: Center(child: BrandLogo(brand, size: 14, color: color)),
      );
    }
    return Icon(provider.icon, size: 15, color: color);
  }
}

class _QuietTextAction extends StatelessWidget {
  const _QuietTextAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Text(
              label,
              style: SettingsText.description.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: hovered
                    ? SettingsColors.textPrimary
                    : SettingsColors.textTertiary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
