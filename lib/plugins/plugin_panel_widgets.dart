import 'dart:async';
import 'dart:convert';

import 'package:bao_editor/monaco/flutter/editor_surface_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../chat/floating/floating_placement.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../icons/brand_logos.dart';
import '../ide/ide_code_editor.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_menu.dart';
import '../ide/ide_modal.dart';
import '../ide/ide_switch.dart';
import '../l10n/l10n.dart';
import '../settings/pages/settings_dropdown.dart';
import '../settings/pages/settings_widgets.dart';
import '../sidebar/sidebar.dart' show SidebarIconButton;
import '../sidebar/sidebar_menu.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/workspace_page_header.dart';
import 'plugin_catalog.dart';
import 'plugin_models.dart';

/// Shared responsive [SliverGrid] delegate for all minimalist plugin cards:
/// adapts to 2, 3, 4+ columns with a clean single-row 68px pill profile.
const kPluginCardGridDelegate = SliverGridDelegateWithMaxCrossAxisExtent(
  maxCrossAxisExtent: 380,
  mainAxisExtent: 68,
  crossAxisSpacing: 10,
  mainAxisSpacing: 10,
);

/// Category palette & label shown in the bottom-left footer of every card.
enum PluginCardCategory {
  agent,
  model,
  interceptor,
  skill,
  mcp,
  subagent,
  rule,
  memory,
  command,
  hook,
}

extension PluginCardCategoryStyle on PluginCardCategory {
  Color get accentColor => switch (this) {
    PluginCardCategory.agent => const Color(0xFFF47067),
    PluginCardCategory.model => const Color(0xFF58A6FF),
    PluginCardCategory.interceptor => const Color(0xFFA371F7),
    PluginCardCategory.skill => const Color(0xFFE3B341),
    PluginCardCategory.mcp => const Color(0xFF39C5CF),
    PluginCardCategory.subagent => const Color(0xFF79C0FF),
    PluginCardCategory.rule => const Color(0xFFD2A8FF),
    PluginCardCategory.memory => const Color(0xFF7EE787),
    PluginCardCategory.command => const Color(0xFFFFA657),
    PluginCardCategory.hook => const Color(0xFFF778BA),
  };

  IconData get icon => switch (this) {
    PluginCardCategory.agent => Codicons.terminal,
    PluginCardCategory.model => Codicons.radioTower,
    PluginCardCategory.interceptor => Codicons.link,
    PluginCardCategory.skill => Codicons.zap,
    PluginCardCategory.mcp => Codicons.server,
    PluginCardCategory.subagent => Codicons.hubot,
    PluginCardCategory.rule => Codicons.law,
    PluginCardCategory.memory => Codicons.book,
    PluginCardCategory.command => Codicons.terminalCmd,
    PluginCardCategory.hook => Codicons.link,
  };

  String label(AppLocalizations l10n) => switch (this) {
    PluginCardCategory.agent => 'Agent',
    PluginCardCategory.model => l10n.pluginsBadgeModel,
    PluginCardCategory.interceptor => l10n.pluginsBadgeInterceptor,
    PluginCardCategory.skill => l10n.pluginsBadgeSkill,
    PluginCardCategory.mcp => l10n.customizeKindMcps,
    PluginCardCategory.subagent => l10n.customizeKindSubagents,
    PluginCardCategory.rule => l10n.customizeKindRules,
    PluginCardCategory.memory => l10n.customizeKindMemory,
    PluginCardCategory.command => l10n.customizeKindCommands,
    PluginCardCategory.hook => l10n.customizeKindHooks,
  };
}

PluginCardCategory categoryForManagedPlugin(ManagedPlugin plugin) {
  if (plugin.kernels.isNotEmpty) return PluginCardCategory.agent;
  if (plugin.modelProviders.isNotEmpty) return PluginCardCategory.model;
  if (plugin.modelInterceptors.isNotEmpty) return PluginCardCategory.interceptor;
  return PluginCardCategory.agent;
}

PluginCardCategory categoryForCatalogCapability(CatalogCapability cap) =>
    switch (cap) {
      CatalogCapability.kernel => PluginCardCategory.agent,
      CatalogCapability.model => PluginCardCategory.model,
      CatalogCapability.interceptor => PluginCardCategory.interceptor,
      CatalogCapability.skill => PluginCardCategory.skill,
    };

/// Resolves a fallback [IconData] for headers and menus.
IconData resolvePluginIcon(
  String? icon, {
  CatalogCapability? capability,
  ManagedPlugin? plugin,
}) {
  switch (icon?.trim().toLowerCase()) {
    case 'sparkle':
      return Codicons.sparkle;
    case 'bolt' || 'zap':
      return Codicons.zap;
    case 'terminal':
      return Codicons.terminal;
    case 'radio-tower' || 'radiotower':
      return Codicons.radioTower;
    case 'hubot' || 'bot':
      return Codicons.hubot;
    case 'server':
      return Codicons.server;
    case 'plug':
      return Codicons.plug;
  }
  if (capability != null) {
    return categoryForCatalogCapability(capability).icon;
  }
  if (plugin != null) {
    return categoryForManagedPlugin(plugin).icon;
  }
  return Codicons.package;
}

/// Neutral monochrome rounded-rectangle icon badge (`36×36` by default)
/// displaying a brand mark or a clean single-tone category glyph.
class PluginCardAvatar extends StatelessWidget {
  const PluginCardAvatar({
    super.key,
    required this.id,
    required this.category,
    this.iconSlug,
    this.dimmed = false,
    this.size = 36,
  });

  final String id;
  final PluginCardCategory category;
  final String? iconSlug;
  final bool dimmed;
  final double size;

  static const _brandByKey = <String, (String, Color?)>{
    'claude-code': ('claudecode', Color(0xFFD97757)),
    'claudecode': ('claudecode', Color(0xFFD97757)),
    'claude': ('claude', Color(0xFFD97757)),
    'anthropic': ('anthropic', Color(0xFFD97757)),
    'codex': ('openai', Color(0xFF10A37F)),
    'openai': ('openai', Color(0xFF10A37F)),
    'gemini': ('gemini', Color(0xFF4F8EF7)),
    'google': ('google', Color(0xFF4F8EF7)),
    'kimi': ('kimi', null),
    'moonshot': ('moonshot', null),
    'deepseek': ('deepseek', Color(0xFF4D6BFE)),
    'qwen': ('qwen', Color(0xFF818CF8)),
    'zhipu': ('zhipu', Color(0xFF3B82F6)),
    'minimax': ('minimax', Color(0xFFF43F5E)),
    'doubao': ('doubao', Color(0xFF38BDF8)),
    'xai': ('xai', null),
    'mistral': ('mistral', Color(0xFFFB923C)),
    'githubcopilot': ('githubcopilot', null),
    'copilot': ('githubcopilot', null),
    'openrouter': ('openrouter', Color(0xFFA78BFA)),
    'ollama': ('ollama', null),
    'vercel': ('vercel', null),
    'meta': ('meta', Color(0xFF3B82F6)),
    'magpie': ('magpie', Color(0xFF34D399)),
  };

  (String, Color?)? _matchBrand() {
    final normalizedId = id.trim().toLowerCase();
    final slug = iconSlug?.trim().toLowerCase();
    if (slug != null && _brandByKey.containsKey(slug)) {
      return _brandByKey[slug];
    }
    if (_brandByKey.containsKey(normalizedId)) {
      return _brandByKey[normalizedId];
    }
    for (final entry in _brandByKey.entries) {
      if (normalizedId.startsWith('${entry.key}-') ||
          normalizedId.endsWith('-${entry.key}')) {
        return entry.value;
      }
    }
    if (slug != null && BrandLogos.names.containsKey(slug)) {
      return (slug, null);
    }
    if (BrandLogos.names.containsKey(normalizedId)) {
      return (normalizedId, null);
    }
    return null;
  }

  bool get _isAntigravity {
    final normalizedId = id.trim().toLowerCase();
    final slug = iconSlug?.trim().toLowerCase();
    return normalizedId.contains('antigravity') ||
        normalizedId == 'agy' ||
        slug == 'antigravity';
  }

  bool get _isBaoCode {
    final normalizedId = id.trim().toLowerCase();
    final slug = iconSlug?.trim().toLowerCase();
    return normalizedId == 'baocode' ||
        normalizedId.startsWith('baocode-') ||
        slug == 'baocode';
  }

  String? _vectorAssetForSlugOrCategory() {
    switch (iconSlug?.trim().toLowerCase()) {
      case 'sparkle':
        return 'assets/icons/ph-sparkle.svg';
      case 'bolt' || 'zap':
        return 'assets/icons/lucide-zap.svg';
      case 'terminal':
        return 'assets/icons/ph-terminal-window.svg';
      case 'hubot' || 'bot':
        return 'assets/icons/ph-users-three.svg';
      case 'globe':
        return 'assets/icons/ph-globe-simple.svg';
    }
    return switch (category) {
      PluginCardCategory.mcp => 'assets/icons/mcp.svg',
      PluginCardCategory.skill => 'assets/icons/ph-sparkle.svg',
      PluginCardCategory.agent => 'assets/icons/ph-terminal-window.svg',
      PluginCardCategory.subagent => 'assets/icons/ph-users-three.svg',
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = themeColors['editor.foreground'];
    final tileBg = fg.withValues(alpha: fg.a * (isDark ? 0.075 : 0.06));
    final glyphColor = SettingsColors.textSecondary;
    final radius = (size * 0.28).clamp(6.0, 10.0);

    Widget glyph;
    if (_isAntigravity) {
      glyph = Image.asset(
        'assets/provider_logos/antigravity.png',
        width: size * 0.56,
        height: size * 0.56,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) =>
            Icon(Codicons.sparkle, size: size * 0.5, color: glyphColor),
      );
    } else if (_isBaoCode) {
      glyph = BaoCodeLogo(size: size * 0.54, color: glyphColor);
    } else if (_matchBrand() case (final brand, final brandColor)) {
      glyph = BrandLogo(
        brand,
        size: size * 0.54,
        color: brandColor ?? glyphColor,
      );
    } else if (_vectorAssetForSlugOrCategory() case final assetPath?) {
      glyph = SvgPicture.asset(
        assetPath,
        width: size * 0.5,
        height: size * 0.5,
        colorFilter: ColorFilter.mode(glyphColor, BlendMode.srcIn),
      );
    } else {
      final resolved = resolvePluginIcon(iconSlug);
      glyph = Icon(
        resolved == Codicons.package ? category.icon : resolved,
        size: size * 0.48,
        color: glyphColor,
      );
    }

    return Opacity(
      opacity: dimmed ? 0.45 : 1.0,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: tileBg,
          borderRadius: BorderRadius.circular(radius),
        ),
        alignment: Alignment.center,
        child: glyph,
      ),
    );
  }
}

/// Minimalist single-row rounded card (`68px` tall) for [kPluginCardGridDelegate]:
/// borderless soft fill, left glyph, single-line title + single-line muted
/// description, and a single understated right control.
class PluginSurfaceCard extends StatelessWidget {
  const PluginSurfaceCard({
    super.key,
    required this.avatarId,
    required this.title,
    required this.description,
    required this.category,
    this.iconSlug,
    this.inlineMeta,
    this.trailing,
    this.errorLine,
    this.dimmed = false,
    this.onTap,
    this.menu,
  });

  final String avatarId;
  final String title;
  final String description;
  final PluginCardCategory category;
  final String? iconSlug;
  final Widget? inlineMeta;
  final Widget? trailing;
  final String? errorLine;
  final bool dimmed;
  final VoidCallback? onTap;
  final List<SidebarMenuItem> Function()? menu;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = themeColors['editor.foreground'];
    final cardBg = fg.withValues(alpha: fg.a * (isDark ? 0.05 : 0.042));
    final cardHoverBg = fg.withValues(alpha: fg.a * (isDark ? 0.085 : 0.072));
    final contrastBorder = themeColors.get('contrastBorder');
    final hasError = errorLine != null && errorLine!.isNotEmpty;
    final secondLine = hasError ? errorLine! : description.trim();

    Widget buildBody(bool hovered, SidebarMenuState? menuState) {
      final active = hovered || (menuState?.isOpen ?? false);
      final titleText = Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: dimmed
              ? SettingsColors.textTertiary
              : SettingsColors.textPrimary,
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          height: 1.25,
        ),
      );

      return AnimatedContainer(
        duration: const Duration(milliseconds: 110),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: active ? cardHoverBg : cardBg,
          borderRadius: BorderRadius.circular(14),
          border: contrastBorder == null ? null : Border.all(color: contrastBorder),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            PluginCardAvatar(
              id: avatarId,
              category: category,
              iconSlug: iconSlug,
              dimmed: dimmed,
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (inlineMeta case final meta?)
                    Row(
                      children: [
                        Flexible(child: titleText),
                        const SizedBox(width: 8),
                        Flexible(child: meta),
                      ],
                    )
                  else
                    titleText,
                  if (secondLine.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      secondLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: hasError
                            ? themeColors['errorForeground']
                            : dimmed
                            ? SettingsColors.textQuaternary
                            : SettingsColors.textTertiary,
                        fontSize: 12,
                        height: 1.25,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing case final trailing?) ...[
              const SizedBox(width: 12),
              trailing,
            ],
          ],
        ),
      );
    }

    final menuBuilder = menu;
    if (menuBuilder == null) {
      return HoverBuilder(
        cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: buildBody(hovered, null),
        ),
      );
    }

    return SidebarMenu(
      items: menuBuilder,
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      builder: (context, menuState) => HoverBuilder(
        cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          onSecondaryTapUp: (details) => menuState.open(details.globalPosition),
          child: buildBody(hovered, menuState),
        ),
      ),
    );
  }
}

/// Minimal borderless trailing icon action (`+`, `↻`, `✓`) inside a card.
class PluginCardTrailingIcon extends StatelessWidget {
  const PluginCardTrailingIcon({
    super.key,
    required this.icon,
    this.tooltip,
    this.onTap,
  });

  final IconData icon;
  final String? tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final button = Semantics(
      button: enabled,
      label: tooltip,
      child: HoverBuilder(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hovered && enabled
                  ? SettingsColors.hover
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              icon,
              size: 18,
              color: !enabled
                  ? SettingsColors.textQuaternary
                  : hovered
                  ? SettingsColors.textPrimary
                  : SettingsColors.iconTertiary,
            ),
          ),
        ),
      ),
    );
    if (tooltip case final tip? when tip.isNotEmpty && enabled) {
      return IdeHover(message: tip, child: button);
    }
    return button;
  }
}

/// Compact toolbar pill button (`+ 新建`, `安装本地目录...`).
class PluginCardPillButton extends StatelessWidget {
  const PluginCardPillButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return HoverBuilder(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: hovered && enabled ? AppColors.hover : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: enabled ? AppColors.borderStrong : AppColors.partBorder,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 13,
                  color: enabled ? AppColors.textPrimary : AppColors.textMuted,
                ),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  color: enabled ? AppColors.textPrimary : AppColors.textMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Monospace metadata item (`v0.1.0`) used in plugin detail headers.
class PluginFooterMetaText extends StatelessWidget {
  const PluginFooterMetaText(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      color: AppColors.textFaint,
      fontSize: 11,
      fontFamily: AppFonts.mono,
      fontFamilyFallback: AppFonts.monoFallbacks,
    ),
  );
}

/// Minimalist card representing a discovered runtime plugin (`ManagedPlugin`).
class ManagedPluginCard extends StatelessWidget {
  const ManagedPluginCard({
    super.key,
    required this.plugin,
    required this.onOpen,
    required this.onToggle,
    required this.menu,
  });

  final ManagedPlugin plugin;
  final VoidCallback onOpen;
  final ValueChanged<bool> onToggle;
  final List<SidebarMenuItem> Function() menu;

  @override
  Widget build(BuildContext context) {
    final category = categoryForManagedPlugin(plugin);
    return PluginSurfaceCard(
      avatarId: plugin.id,
      title: plugin.name,
      description: plugin.description ?? '',
      category: category,
      iconSlug: plugin.icon,
      dimmed: !plugin.enabled,
      onTap: onOpen,
      menu: menu,
      trailing: IdeSwitch(
        height: 15,
        value: plugin.enabled,
        semanticLabel: plugin.name,
        onChanged: onToggle,
      ),
    );
  }
}

/// Plugin detail page whose `configSchema` renders directly with BaoCode's
/// native [SettingsColumn], [SettingsGroup], [SettingsCard], [SettingsRow],
/// [SettingsSwitchRow], [SettingsTextField], [SettingsSegmented],
/// [SettingsSlider], and [SettingsDropdown] widgets.
class ManagedPluginDetailView extends StatefulWidget {
  const ManagedPluginDetailView({
    super.key,
    required this.plugin,
    required this.controller,
    required this.onBack,
    required this.menu,
    this.initialShowManifest = false,
    this.readManifestText,
  });

  final ManagedPlugin plugin;
  final PluginController controller;
  final VoidCallback onBack;
  final List<SidebarMenuItem> Function() menu;
  final bool initialShowManifest;
  final Future<String?> Function(String path)? readManifestText;

  @override
  State<ManagedPluginDetailView> createState() =>
      _ManagedPluginDetailViewState();
}

class _ManagedPluginDetailViewState extends State<ManagedPluginDetailView> {
  late bool _showManifest = widget.initialShowManifest;
  final _manifestEditor = EditorSurfaceController();
  final _manifestFocus = FocusNode(debugLabel: 'plugin manifest viewer');
  bool _manifestLoaded = false;
  Object? _error;

  ManagedPlugin get _plugin => widget.plugin;

  @override
  void initState() {
    super.initState();
    if (_showManifest) {
      unawaited(_ensureManifestLoaded());
    }
  }

  @override
  void didUpdateWidget(ManagedPluginDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.plugin.manifestPath != widget.plugin.manifestPath) {
      _manifestLoaded = false;
      if (_showManifest) unawaited(_ensureManifestLoaded());
    }
  }

  @override
  void dispose() {
    _manifestEditor.dispose();
    _manifestFocus.dispose();
    super.dispose();
  }

  Future<void> _ensureManifestLoaded() async {
    if (_manifestLoaded) return;
    String? raw;
    try {
      raw = await widget.readManifestText?.call(_plugin.manifestPath);
    } on Object {
      raw = null;
    }
    raw ??= const JsonEncoder.withIndent('  ').convert({
      'id': _plugin.id,
      'name': _plugin.name,
      'version': _plugin.version,
      if (_plugin.description != null) 'description': _plugin.description,
      if (_plugin.icon != null) 'icon': _plugin.icon,
      'main': _plugin.main,
      'contributes': {
        if (_plugin.kernels.isNotEmpty) 'kernels': _plugin.kernels,
        if (_plugin.modelProviders.isNotEmpty)
          'modelProviders': _plugin.modelProviders,
        if (_plugin.modelInterceptors.isNotEmpty)
          'modelInterceptors': _plugin.modelInterceptors,
      },
      if (_plugin.configSchema.isNotEmpty) 'configSchema': _plugin.configSchema,
      if (_plugin.defaultConfig.isNotEmpty)
        'defaultConfig': _plugin.defaultConfig,
    });
    if (!mounted) return;
    _manifestEditor.document.replaceText('$raw\n');
    _manifestEditor.syncFromDocument();
    _manifestEditor.detectIndentation();
    setState(() => _manifestLoaded = true);
  }

  List<_SchemaPropertySpec> _extractProperties() {
    final out = <_SchemaPropertySpec>[];
    final seen = <String>{};
    final props = _plugin.configSchema['properties'];
    if (props is Map) {
      for (final entry in props.entries) {
        final key = '${entry.key}';
        seen.add(key);
        final spec = entry.value is Map
            ? <String, Object?>{
                for (final kv in (entry.value as Map).entries)
                  '${kv.key}': kv.value,
              }
            : const <String, Object?>{};
        final defaultVal = _plugin.defaultConfig.containsKey(key)
            ? _plugin.defaultConfig[key]
            : spec['default'];
        out.add(_SchemaPropertySpec.fromJson(key, spec, defaultVal));
      }
    }
    for (final entry in _plugin.defaultConfig.entries) {
      if (!seen.add(entry.key)) continue;
      out.add(
        _SchemaPropertySpec.fromJson(entry.key, const {}, entry.value),
      );
    }
    return out;
  }

  Future<void> _setField(String key, Object? value) async {
    try {
      setState(() => _error = null);
      await widget.controller.setPluginConfigField(_plugin.id, key, value);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<void> _resetDefaults() async {
    try {
      setState(() => _error = null);
      await widget.controller.resetPluginConfig(_plugin.id);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    return WorkspaceWidthBuilder(
      builder: (context, side, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(side, 10, side, 6),
            child: SizedBox(
              height: 30,
              child: Row(
                children: [
                  SidebarIconButton(
                    icon: Codicons.arrowLeft,
                    tooltip: l10n.customizeBack,
                    onTap: widget.onBack,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SelectableText(
                      _showManifest ? _plugin.manifestPath : _plugin.rootDir,
                      maxLines: 1,
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (_plugin.hasUserOverrides && !_showManifest) ...[
                    PluginActionButton(
                      label: l10n.pluginsResetDefaults,
                      onTap: () => unawaited(_resetDefaults()),
                    ),
                    const SizedBox(width: 8),
                  ],
                  PluginHeaderSvgButton(
                    asset: _showManifest
                        ? 'assets/icons/lucide-eye.svg'
                        : 'assets/icons/lucide-code-xml.svg',
                    tooltip: _showManifest
                        ? l10n.pluginsTabConfig
                        : l10n.pluginsViewManifest,
                    onTap: () {
                      final next = !_showManifest;
                      setState(() => _showManifest = next);
                      if (next) unawaited(_ensureManifestLoaded());
                    },
                  ),
                  const SizedBox(width: 6),
                  SettingsSwitch(
                    value: _plugin.enabled,
                    semanticLabel: _plugin.name,
                    onChanged: (enabled) => unawaited(
                      widget.controller.setPluginEnabled(_plugin.id, enabled),
                    ),
                  ),
                  const SizedBox(width: 6),
                  SidebarMenu(
                    items: widget.menu,
                    placement: (
                      side: FloatingSide.bottom,
                      align: FloatingAlign.end,
                    ),
                    builder: (context, menu) => SidebarIconButton(
                      icon: Icons.more_horiz_rounded,
                      tooltip: l10n.sidebarMoreActions,
                      onTap: menu.open,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_error case final error?)
            Padding(
              padding: EdgeInsets.fromLTRB(side + 32, 0, side, 8),
              child: Text(
                l10n.customizeSaveFailed('$error'),
                style: TextStyle(
                  color: colors['errorForeground'],
                  fontSize: 12,
                ),
              ),
            ),
          Expanded(
            child: ScrollEdgeFade(
              fadeLength: 28,
              child: _showManifest
                  ? Padding(
                      padding: EdgeInsets.fromLTRB(side, 8, side, 20),
                      child: IdeCodeEditor(
                        controller: _manifestEditor,
                        path: _plugin.manifestPath,
                        focusNode: _manifestFocus,
                        readOnly: true,
                        background: Colors.transparent,
                        glyphMargin: false,
                      ),
                    )
                  : _buildNativeSettingsForm(l10n),
            ),
          ),
        ],
      ),
    );
  }

  /// Renders `plugin.configSchema` directly onto BaoCode's native
  /// [SettingsColumn] / [SettingsGroup] / [SettingsCard] / [SettingsRow]
  /// form architecture.
  Widget _buildNativeSettingsForm(AppLocalizations l10n) {
    final properties = _extractProperties();
    final grouped = <String?, List<_SchemaPropertySpec>>{};
    for (final prop in properties) {
      (grouped[prop.group] ??= []).add(prop);
    }

    return SettingsColumn(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(_plugin.name, style: SettingsText.title),
                  ),
                  const SizedBox(width: 8),
                  PluginFooterMetaText('v${_plugin.version}'),
                ],
              ),
              if (_plugin.description case final desc? when desc.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(desc, style: SettingsText.lead),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (properties.isEmpty)
          SettingsCard(
            children: [
              SettingsRow(
                label: l10n.pluginsTabConfig,
                description: l10n.pluginsNoConfigFields,
              ),
            ],
          )
        else
          for (final (i, entry) in grouped.entries.indexed) ...[
            if (i > 0) const SizedBox(height: 20),
            if (entry.key case final groupTitle? when groupTitle.isNotEmpty)
              SettingsGroup(
                title: groupTitle,
                children: [
                  for (final spec in entry.value)
                    _buildSchemaSettingRow(l10n, spec),
                ],
              )
            else
              SettingsCard(
                children: [
                  for (final spec in entry.value)
                    _buildSchemaSettingRow(l10n, spec),
                ],
              ),
          ],
      ],
    );
  }

  Widget _buildSchemaSettingRow(
    AppLocalizations l10n,
    _SchemaPropertySpec spec,
  ) {
    final effective = _plugin.effectiveConfig.containsKey(spec.key)
        ? _plugin.effectiveConfig[spec.key]
        : spec.defaultValue;
    final label = spec.title ?? spec.key;
    final desc = spec.description.isEmpty ? null : spec.description;

    // 1. Boolean -> SettingsSwitchRow (whole row clickable).
    if (spec.type == _SchemaFieldType.boolean) {
      final value = effective is bool ? effective : spec.defaultValue == true;
      return SettingsSwitchRow(
        key: ValueKey('${_plugin.id}:${spec.key}'),
        label: label,
        description: desc,
        value: value,
        onChanged: (next) => unawaited(_setField(spec.key, next)),
      );
    }

    // 2. Enum choices -> SettingsSegmented (<= 3) or SettingsDropdown (> 3).
    if (spec.enumValues case final choices? when choices.isNotEmpty) {
      final current = effective ?? choices.first.value;
      if (choices.length <= 3) {
        return SettingsRow(
          key: ValueKey('${_plugin.id}:${spec.key}'),
          label: label,
          description: desc,
          trailing: SettingsSegmented<Object>(
            value: current,
            options: [
              for (final c in choices) (value: c.value, label: c.label),
            ],
            onChanged: (next) => unawaited(_setField(spec.key, next)),
          ),
        );
      }
      final activeLabel = choices
          .firstWhere((c) => c.value == current, orElse: () => choices.first)
          .label;
      return SettingsRow(
        key: ValueKey('${_plugin.id}:${spec.key}'),
        label: label,
        description: desc,
        trailing: SettingsDropdown(
          current: activeLabel,
          semanticLabel: label,
          entries: () => [
            for (final c in choices)
              IdeMenuAction(
                c.label,
                checked: c.value == current,
                onSelected: () => unawaited(_setField(spec.key, c.value)),
              ),
          ],
        ),
      );
    }

    // 3. Small discrete integer range -> SettingsSlider.
    if (spec.type == _SchemaFieldType.integer &&
        spec.minimum != null &&
        spec.maximum != null) {
      final min = spec.minimum!.round();
      final max = spec.maximum!.round();
      final count = max - min + 1;
      if (count >= 2 && count <= 11) {
        final curInt = (effective is num ? effective.round() : min).clamp(
          min,
          max,
        );
        return SettingsRow(
          key: ValueKey('${_plugin.id}:${spec.key}'),
          label: label,
          description: desc,
          trailing: SettingsSlider(
            step: curInt - min,
            count: count,
            label: '$curInt',
            semanticLabel: label,
            onChanged: (step) => unawaited(_setField(spec.key, min + step)),
          ),
        );
      }
    }

    // 4. Number / String / String Array -> SettingsTextField (saves on Enter or blur).
    final isNumber =
        spec.type == _SchemaFieldType.number ||
        spec.type == _SchemaFieldType.integer;
    final isArray = spec.type == _SchemaFieldType.stringArray;
    final formattedValue = _formatFieldValue(effective);
    final hintText = isArray
        ? (_formatFieldValue(spec.defaultValue).isNotEmpty
              ? _formatFieldValue(spec.defaultValue)
              : l10n.pluginsConfigArrayHint)
        : _formatFieldValue(spec.defaultValue);

    return SettingsRow(
      key: ValueKey('${_plugin.id}:${spec.key}'),
      label: label,
      description: desc,
      trailing: SettingsTextField(
        value: formattedValue,
        hint: hintText.isEmpty ? null : hintText,
        width: isNumber ? 140 : 230,
        semanticLabel: label,
        onSubmitted: (typed) {
          if (isNumber) {
            if (typed.isEmpty) {
              unawaited(_setField(spec.key, null));
              return;
            }
            final parsed = spec.type == _SchemaFieldType.integer
                ? int.tryParse(typed)
                : (int.tryParse(typed) ?? double.tryParse(typed));
            if (parsed != null) {
              unawaited(_setField(spec.key, parsed));
            }
          } else if (isArray) {
            final list = typed.isEmpty
                ? const <String>[]
                : [
                    for (final part in typed.split(','))
                      if (part.trim().isNotEmpty) part.trim(),
                  ];
            unawaited(_setField(spec.key, list));
          } else {
            unawaited(_setField(spec.key, typed.isEmpty ? null : typed));
          }
        },
      ),
    );
  }

  static String _formatFieldValue(Object? value) {
    if (value == null) return '';
    if (value is List) return value.map((e) => '$e').join(', ');
    return '$value';
  }
}

enum _SchemaFieldType { boolean, integer, number, string, stringArray }

class _SchemaPropertySpec {
  const _SchemaPropertySpec({
    required this.key,
    required this.type,
    this.title,
    this.description = '',
    this.group,
    this.defaultValue,
    this.enumValues,
    this.minimum,
    this.maximum,
  });

  final String key;
  final _SchemaFieldType type;
  final String? title;
  final String description;
  final String? group;
  final Object? defaultValue;
  final List<({Object value, String label})>? enumValues;
  final num? minimum;
  final num? maximum;

  factory _SchemaPropertySpec.fromJson(
    String key,
    Map<String, Object?> spec,
    Object? defaultVal,
  ) {
    final rawType = (spec['type'] as String?)?.trim().toLowerCase();
    final type = switch (rawType) {
      'boolean' => _SchemaFieldType.boolean,
      'integer' => _SchemaFieldType.integer,
      'number' => _SchemaFieldType.number,
      'array' => _SchemaFieldType.stringArray,
      'string' => _SchemaFieldType.string,
      _ =>
        defaultVal is bool
            ? _SchemaFieldType.boolean
            : defaultVal is int
            ? _SchemaFieldType.integer
            : defaultVal is num
            ? _SchemaFieldType.number
            : defaultVal is List
            ? _SchemaFieldType.stringArray
            : _SchemaFieldType.string,
    };

    List<({Object value, String label})>? enums;
    if (spec['enum'] case final List<Object?> rawEnums
        when rawEnums.isNotEmpty) {
      final rawLabels = spec['enumLabels'] ?? spec['x-enumLabels'];
      final labels = rawLabels is List ? rawLabels : null;
      final parsed = <({Object value, String label})>[];
      for (final (i, item) in rawEnums.indexed) {
        if (item == null) continue;
        final lbl =
            labels != null && i < labels.length && labels[i] is String
            ? (labels[i] as String).trim()
            : '$item';
        parsed.add((value: item, label: lbl));
      }
      if (parsed.isNotEmpty) enums = parsed;
    }

    final titleRaw = (spec['title'] as String?)?.trim();
    final groupRaw = ((spec['x-group'] ?? spec['group']) as String?)?.trim();
    return _SchemaPropertySpec(
      key: key,
      type: type,
      title: titleRaw == null || titleRaw.isEmpty ? null : titleRaw,
      description: (spec['description'] as String?)?.trim() ?? '',
      group: groupRaw == null || groupRaw.isEmpty ? null : groupRaw,
      defaultValue: defaultVal,
      enumValues: enums,
      minimum: spec['minimum'] is num ? spec['minimum'] as num : null,
      maximum: spec['maximum'] is num ? spec['maximum'] as num : null,
    );
  }
}

/// Builds the Official BaoCode Plugin Repository header bar and card list for
/// embedding directly inside [CustomizeView]'s [CustomScrollView] + [SliverGrid].
class OfficialRegistryHeader extends StatelessWidget {
  const OfficialRegistryHeader({
    super.key,
    required this.registryUrl,
    required this.loading,
    required this.error,
    required this.onInstallLocal,
    required this.onConfigureSource,
    required this.onRefreshCatalog,
  });

  final String? registryUrl;
  final bool loading;
  final Object? error;
  final VoidCallback onInstallLocal;
  final VoidCallback onConfigureSource;
  final VoidCallback onRefreshCatalog;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = colors['editor.foreground'];
    final cardBg = fg.withValues(alpha: fg.a * (isDark ? 0.05 : 0.042));
    final contrastBorder = colors.get('contrastBorder');
    final source = registryUrl;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(14),
            border: contrastBorder == null
                ? null
                : Border.all(color: contrastBorder),
          ),
          child: Row(
            children: [
              Icon(Codicons.verified, size: 15, color: AppColors.added),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.pluginsOfficialTitle,
                      style: TextStyle(
                        color: SettingsColors.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      source == null
                          ? l10n.pluginsOfficialPendingBody
                          : l10n.pluginsOfficialConnectedBody(source),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: SettingsColors.textTertiary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              PluginCardPillButton(
                label: l10n.pluginsInstallLocal,
                icon: Icons.download_rounded,
                onTap: onInstallLocal,
              ),
              const SizedBox(width: 6),
              PluginCardPillButton(
                label: l10n.pluginsRegistryConfigure,
                icon: Codicons.repo,
                onTap: onConfigureSource,
              ),
              if (source != null && !loading) ...[
                const SizedBox(width: 4),
                SidebarIconButton(
                  icon: Codicons.refresh,
                  tooltip: l10n.pluginsReload,
                  size: 22,
                  onTap: onRefreshCatalog,
                ),
              ],
            ],
          ),
        ),
        if (error case final err?) ...[
          const SizedBox(height: 8),
          Text(
            l10n.customizeLoadFailed('$err'),
            style: TextStyle(color: colors['errorForeground'], fontSize: 11.5),
          ),
        ],
      ],
    );
  }
}

/// Builds minimalist grid card widgets for the Official Repository / Plugins tab:
/// installed & built-in runtime plugins with switches, legacy local plugins,
/// plus uninstalled official catalog entries with a minimalist `+` action.
List<Widget> buildOfficialRegistryCards({
  required BuildContext context,
  required List<ManagedPlugin> managedPlugins,
  required List<Widget> legacyPluginCards,
  required Set<String> installedSkillNames,
  required List<OfficialCatalogEntry> catalogEntries,
  required Set<String> installingIds,
  required String query,
  required ValueChanged<OfficialCatalogEntry> onInstallEntry,
  required ValueChanged<ManagedPlugin> onOpenPlugin,
  required void Function(ManagedPlugin plugin, bool enabled) onTogglePlugin,
  required List<SidebarMenuItem> Function(ManagedPlugin plugin) pluginMenu,
}) {
  final l10n = context.l10n;
  bool matches(String name, String description, String id) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return name.toLowerCase().contains(q) ||
        description.toLowerCase().contains(q) ||
        id.toLowerCase().contains(q);
  }

  final installedRuntimeIds = {for (final p in managedPlugins) p.id};
  final filteredCatalog = [
    for (final entry in catalogEntries)
      if (matches(entry.name, entry.description, entry.id) &&
          !(entry.kind == CatalogPluginKind.runtime &&
              installedRuntimeIds.contains(entry.id)))
        entry,
  ];

  return [
    for (final plugin in managedPlugins)
      ManagedPluginCard(
        plugin: plugin,
        onOpen: () => onOpenPlugin(plugin),
        onToggle: (enabled) => onTogglePlugin(plugin, enabled),
        menu: () => pluginMenu(plugin),
      ),
    ...legacyPluginCards,
    for (final entry in filteredCatalog)
      () {
        final isInstalled = entry.kind == CatalogPluginKind.skill
            ? installedSkillNames.contains(entry.id) ||
                  installedSkillNames.contains(entry.name)
            : installedRuntimeIds.contains(entry.id);
        final isInstalling = installingIds.contains(entry.id);
        return PluginSurfaceCard(
          avatarId: entry.id,
          title: entry.name,
          description: entry.description,
          category: categoryForCatalogCapability(entry.capability),
          iconSlug: entry.icon,
          trailing: isInstalling
              ? SizedBox(
                  width: 28,
                  height: 28,
                  child: Center(
                    child: SizedBox.square(
                      dimension: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.6,
                        color: SettingsColors.iconTertiary,
                      ),
                    ),
                  ),
                )
              : PluginCardTrailingIcon(
                  icon: isInstalled ? Codicons.refresh : Icons.add_rounded,
                  tooltip: isInstalled
                      ? l10n.pluginsActionUpdate
                      : l10n.pluginsActionInstall,
                  onTap: () => onInstallEntry(entry),
                ),
        );
      }(),
  ];
}

/// Dialog for configuring or clearing `plugins.registryUrl`.
class RegistrySourceDialog extends StatefulWidget {
  const RegistrySourceDialog({super.key, this.initialUrl});

  final String? initialUrl;

  @override
  State<RegistrySourceDialog> createState() => _RegistrySourceDialogState();
}

class _RegistrySourceDialogState extends State<RegistrySourceDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialUrl ?? '',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    return IdeModal(
      maxWidth: 460,
      title: l10n.pluginsRegistryDialogTitle,
      footerLeading: (widget.initialUrl ?? '').isNotEmpty
          ? PluginActionButton(
              label: l10n.pluginsRegistryClear,
              onTap: () => Navigator.pop(context, ''),
            )
          : null,
      actions: [
        PluginActionButton(
          label: l10n.commonCancel,
          onTap: () => Navigator.pop(context),
        ),
        PluginActionButton(
          label: l10n.customizeSave,
          primary: true,
          onTap: () => Navigator.pop(context, _controller.text.trim()),
        ),
      ],
      child: TextField(
        controller: _controller,
        autofocus: true,
        autocorrect: false,
        onSubmitted: (value) => Navigator.pop(context, value.trim()),
        style: TextStyle(
          color: colors['input.foreground'],
          fontSize: 12.5,
          fontFamily: AppFonts.mono,
          fontFamilyFallback: AppFonts.monoFallbacks,
        ),
        cursorColor: AppColors.text,
        decoration: InputDecoration(
          isDense: true,
          hintText: l10n.pluginsRegistryHint,
          hintStyle: TextStyle(
            color: colors['input.placeholderForeground'],
            fontSize: 12,
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 9,
          ),
          filled: true,
          fillColor: colors['input.background'],
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(6),
            borderSide: BorderSide(color: AppColors.borderStrong),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(6),
            borderSide: BorderSide(color: colors['focusBorder']),
          ),
        ),
      ),
    );
  }
}

/// Toolbar SVG icon button matching [SidebarIconButton]'s exact `24×24` metrics.
class PluginHeaderSvgButton extends StatelessWidget {
  const PluginHeaderSvgButton({
    super.key,
    required this.asset,
    required this.tooltip,
    required this.onTap,
    this.size = 24,
  });

  final String asset;
  final String tooltip;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: tooltip,
    excludeFromSemantics: true,
    child: Semantics(
      button: true,
      label: tooltip,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hovered
                  ? themeColors['toolbar.hoverBackground']
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
            ),
            child: SvgPicture.asset(
              asset,
              width: 15,
              height: 15,
              colorFilter: ColorFilter.mode(
                hovered ? AppColors.text : AppColors.textMuted,
                BlendMode.srcIn,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Shared compact button matching BaoCode's workbench button theme.
class PluginActionButton extends StatelessWidget {
  const PluginActionButton({
    super.key,
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  final String label;
  final VoidCallback? onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    final enabled = onTap != null;
    return HoverBuilder(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, hovered) => GestureDetector(
        onTap: onTap,
        child: Opacity(
          opacity: enabled ? 1 : 0.5,
          child: Container(
            height: 24,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors[switch ((primary, hovered && enabled)) {
                (true, true) => 'button.hoverBackground',
                (true, false) => 'button.background',
                (false, true) => 'button.secondaryHoverBackground',
                (false, false) => 'button.secondaryBackground',
              }],
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: colors[primary
                    ? 'button.foreground'
                    : 'button.secondaryForeground'],
                fontSize: 12,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
