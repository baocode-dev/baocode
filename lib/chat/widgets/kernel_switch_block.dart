import 'package:flutter/material.dart';

import '../../icons/brand_logos.dart';
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../chat_models.dart';

/// Describes one side (origin or destination) of a [KernelSwitchBlock].
///
/// Built-in endpoints are provided for the current kernels; new kernels or
/// custom ACP agents can be added with [KernelSwitchEndpoint.brand],
/// [KernelSwitchEndpoint.asset], or [KernelSwitchEndpoint.custom].
class KernelSwitchEndpoint {
  const KernelSwitchEndpoint.custom({
    required this.id,
    required this.name,
    required this.iconBuilder,
  });

  /// Creates an endpoint using a bundled monochrome [BrandLogo]
  /// (e.g. `'claude'`, `'openai'`, `'gemini'`).
  factory KernelSwitchEndpoint.brand({
    required String id,
    required String name,
    required String brand,
  }) => KernelSwitchEndpoint.custom(
    id: id,
    name: name,
    iconBuilder: (_, size, color) => BrandLogo(brand, size: size, color: color),
  );

  /// Creates an endpoint using an image asset tinted as a monochrome silhouette
  /// (e.g. `'assets/provider_logos/antigravity.png'`).
  factory KernelSwitchEndpoint.asset({
    required String id,
    required String name,
    required String assetPath,
    double sizeOffset = 1,
  }) => KernelSwitchEndpoint.custom(
    id: id,
    name: name,
    iconBuilder: (_, size, color) => Image(
      image: AssetImage(assetPath),
      width: size + sizeOffset,
      height: size + sizeOffset,
      color: color,
      colorBlendMode: BlendMode.srcIn,
      filterQuality: FilterQuality.medium,
    ),
  );

  /// Stable identifier for serialization / transcript lookup.
  final String id;

  /// Human-readable display name.
  final String name;

  /// Builds the icon for this endpoint at [size]. Built-in endpoints tint to
  /// [color]; plugin endpoints preserve original colors and use [color] as the
  /// foreground contrast reference for light/dark variants.
  final Widget Function(BuildContext context, double size, Color color)
  iconBuilder;

  Widget buildIcon(BuildContext context, {double size = 14, Color? color}) =>
      iconBuilder(context, size, color ?? AppColors.text);

  /// Claude Code (Anthropic Claude starburst mark).
  static final KernelSwitchEndpoint claudeCode = KernelSwitchEndpoint.brand(
    id: 'claude-code',
    name: 'Claude Code',
    brand: 'claude',
  );

  /// Antigravity ACP mark.
  static final KernelSwitchEndpoint antigravity = KernelSwitchEndpoint.asset(
    id: 'antigravity-acp',
    name: 'Antigravity ACP',
    assetPath: 'assets/provider_logos/antigravity.png',
  );

  /// Built-in endpoints indexed by [id].
  static final Map<String, KernelSwitchEndpoint> known = {
    claudeCode.id: claudeCode,
    antigravity.id: antigravity,
  };

  /// Looks up a known endpoint by [id], then any installed or catalog plugin
  /// via [KernelPluginManager.current], falling back to a neutral generic
  /// endpoint when an unknown id is encountered.
  static KernelSwitchEndpoint resolve(String id, {String? name}) {
    if (known[id] case final endpoint?) return endpoint;
    if (KernelPluginManager.current?.endpointOf(id) case final plugin?) {
      final builder = plugin.iconBuilder;
      return KernelSwitchEndpoint.custom(
        id: id,
        name: name ?? plugin.label,
        iconBuilder: (_, size, color) =>
            builder?.call(size, color) ??
            Icon(Icons.hub_outlined, size: size, color: color),
      );
    }
    if (id == 'antigravity') {
      return KernelSwitchEndpoint.asset(
        id: id,
        name: name ?? 'Antigravity',
        assetPath: 'assets/provider_logos/antigravity.png',
      );
    }
    return KernelSwitchEndpoint.custom(
      id: id,
      name: name ?? id,
      iconBuilder: (_, size, color) =>
          Icon(Icons.hub_outlined, size: size, color: color),
    );
  }
}

/// A compact pill shown when a conversation switches between two kernels
/// (e.g. `上下文已从 [icon] Claude Code 无损转到 [icon] Antigravity ACP`)
/// or between accounts on the same kernel. Built-in icons render monochrome;
/// plugin icons preserve their original colors via [KernelSwitchEndpoint.buildIcon].
class KernelSwitchBlock extends StatelessWidget {
  const KernelSwitchBlock({
    super.key,
    required this.from,
    required this.to,
    this.label,
    this.account,
    this.isAccountSwitch = false,
    this.accountTargetName,
  });

  /// Builds a [KernelSwitchBlock] from a [KernelSwitchItem] by resolving its
  /// serialized kernel ids through [KernelSwitchEndpoint.resolve].
  factory KernelSwitchBlock.fromItem(KernelSwitchItem item, {Key? key}) =>
      KernelSwitchBlock(
        key: key,
        from: KernelSwitchEndpoint.resolve(
          item.fromKernel,
          name: item.fromName,
        ),
        to: KernelSwitchEndpoint.resolve(item.toKernel, name: item.toName),
        account: item.account,
        isAccountSwitch: item.isAccountSwitch,
        accountTargetName: item.toName,
      );

  static const _fromToken = '\uE000';
  static const _toToken = '\uE001';
  static final _tokenPattern = RegExp('[$_fromToken$_toToken]');

  static String _accountTargetLabel(
    KernelSwitchEndpoint endpoint, {
    String? override,
  }) {
    if (override != null && override.trim().isNotEmpty) return override.trim();
    return endpoint.id == KernelSwitchEndpoint.antigravity.id
        ? 'Antigravity'
        : endpoint.name;
  }

  /// Plain text rendered for [item], matching what copying the widget yields.
  static String plainText(KernelSwitchItem item, {AppLocalizations? l10n}) {
    final strings = l10n ?? englishLocalizations;
    final origin = KernelSwitchEndpoint.resolve(
      item.fromKernel,
      name: item.fromName,
    );
    final target = KernelSwitchEndpoint.resolve(
      item.toKernel,
      name: item.toName,
    );
    if (item.isAccountSwitch) {
      final name = _accountTargetLabel(target, override: item.toName);
      final account = item.account?.trim();
      return account != null && account.isNotEmpty
          ? strings.noticeAccountSwitch(name, account)
          : strings.noticeAccountSwitchUnknown(name);
    }
    return strings.noticeKernelSwitch(origin.name, target.name);
  }

  /// Kernel handing off the conversation.
  final KernelSwitchEndpoint from;

  /// Kernel taking over the conversation.
  final KernelSwitchEndpoint to;

  /// Optional custom message rendered inside the pill.
  /// Defaults to the localized `noticeKernelSwitch` or `noticeAccountSwitch`
  /// string.
  final String? label;

  /// Masked account identifier when [isAccountSwitch] is true.
  final String? account;

  /// Whether this divider represents an account switch within the same kernel.
  final bool isAccountSwitch;

  /// Optional display name override for [to] in account-switch labels.
  final String? accountTargetName;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mutedStyle = TextStyle(
      fontSize: 12,
      height: 1.35,
      color: AppColors.textMuted,
    );
    final emphasisColor = AppColors.text.withValues(alpha: 0.88);
    final emphasisStyle = mutedStyle.copyWith(
      color: emphasisColor,
      fontWeight: FontWeight.w500,
    );

    final Widget content;
    if (label case final custom?) {
      content = Text.rich(
        TextSpan(
          style: mutedStyle,
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(right: 5),
                child: to.buildIcon(context, size: 14, color: emphasisColor),
              ),
            ),
            TextSpan(text: custom),
          ],
        ),
        textAlign: TextAlign.center,
      );
    } else if (isAccountSwitch) {
      final name = _accountTargetLabel(to, override: accountTargetName);
      final acct = account?.trim();
      final template = acct != null && acct.isNotEmpty
          ? l10n.noticeAccountSwitch(_toToken, acct)
          : l10n.noticeAccountSwitchUnknown(_toToken);
      content = Text.rich(
        TextSpan(
          style: mutedStyle,
          children: _interpolate(
            template,
            onTo: () => _EndpointSpan(
              endpoint: to,
              displayName: name,
              iconColor: emphasisColor,
              textStyle: emphasisStyle,
            ),
          ),
        ),
        textAlign: TextAlign.center,
      );
    } else {
      final template = l10n.noticeKernelSwitch(_fromToken, _toToken);
      content = Text.rich(
        TextSpan(
          style: mutedStyle,
          children: _interpolate(
            template,
            onFrom: () => _EndpointSpan(
              endpoint: from,
              displayName: from.name,
              iconColor: emphasisColor,
              textStyle: emphasisStyle,
            ),
            onTo: () => _EndpointSpan(
              endpoint: to,
              displayName: to.name,
              iconColor: emphasisColor,
              textStyle: emphasisStyle,
            ),
          ),
        ),
        textAlign: TextAlign.center,
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: AppColors.bubbleFill,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: AppColors.partBorder),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
            child: content,
          ),
        ),
      ),
    );
  }

  List<InlineSpan> _interpolate(
    String template, {
    Widget Function()? onFrom,
    Widget Function()? onTo,
  }) {
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final match in _tokenPattern.allMatches(template)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: template.substring(cursor, match.start)));
      }
      final token = match.group(0);
      final builder = token == _fromToken ? onFrom : onTo;
      if (builder != null) {
        spans.add(
          WidgetSpan(alignment: PlaceholderAlignment.middle, child: builder()),
        );
      }
      cursor = match.end;
    }
    if (cursor < template.length) {
      spans.add(TextSpan(text: template.substring(cursor)));
    }
    return spans;
  }
}

/// Inline `[icon] name` group kept together inside a sentence.
class _EndpointSpan extends StatelessWidget {
  const _EndpointSpan({
    required this.endpoint,
    required this.displayName,
    required this.iconColor,
    required this.textStyle,
  });

  final KernelSwitchEndpoint endpoint;
  final String displayName;
  final Color iconColor;
  final TextStyle textStyle;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        endpoint.buildIcon(context, size: 14, color: iconColor),
        const SizedBox(width: 4),
        Text(displayName, style: textStyle),
      ],
    );
  }
}
