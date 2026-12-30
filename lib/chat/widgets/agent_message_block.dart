import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../icons/brand_logos.dart';
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../models/model_brand.dart';
import '../../models/model_provider.dart' show parseModelRef;
import '../../orchestrator/orchestrator_board.dart'
    show formatOrchestratorEffortLabel, formatOrchestratorShortModel;
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../message_times.dart';
import '../selection/chat_selection.dart';
import 'hover_builder.dart';
import 'code_citation.dart' show MarkdownSnapshotScope;
import 'shimmer_text.dart';

/// Direction of an inter-agent or peer message relative to the viewed session.
enum AgentMessageDirection {
  /// Message sent by the current agent/coordinator (`↗`).
  outbound,

  /// Message received from another agent, member, or session (`↙`).
  inbound,
}

/// Provides the viewed conversation's active kernel id, model/effort badge,
/// and optional per-peer roster kernels & model/effort badges so outbound and
/// inbound [AgentMessageBlock]s and [ChatKernelAvatar]s resolve accurate
/// metadata automatically.
class ChatKernelScope extends InheritedWidget {
  const ChatKernelScope({
    super.key,
    required this.kernelId,
    this.peerKernels = const {},
    this.modelBadge,
    this.peerModels = const {},
    required super.child,
  });

  final String? kernelId;

  /// Map of normalized peer name (lowercased, without leading `@`) or session
  /// id to that peer's kernel/model id from the live swarm or orchestrator
  /// roster.
  final Map<String, String> peerKernels;

  /// Compact model & thinking effort label for the viewed session itself
  /// (e.g. `gemini-4-neon · XHigh`).
  final String? modelBadge;

  /// Map of normalized peer name (lowercased, without leading `@`) or session
  /// id to that peer's formatted model & thinking effort label.
  final Map<String, String> peerModels;

  static String? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatKernelScope>()?.kernelId;

  static String? maybeModelBadgeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatKernelScope>()?.modelBadge;

  /// Looks up a peer's specific kernel/model id from the nearest
  /// [ChatKernelScope] roster map (stripping a leading `@`, case-insensitive).
  static String? maybePeerKernelOf(BuildContext context, String peerName) {
    final scope = context.dependOnInheritedWidgetOfExactType<ChatKernelScope>();
    if (scope == null || scope.peerKernels.isEmpty) return null;
    final key = normalizePeerKey(peerName);
    if (key.isEmpty) return null;
    return scope.peerKernels[key];
  }

  /// Looks up a peer's formatted model & effort label from the nearest
  /// [ChatKernelScope] roster map (stripping a leading `@`, case-insensitive).
  static String? maybePeerModelOf(BuildContext context, String peerName) {
    final scope = context.dependOnInheritedWidgetOfExactType<ChatKernelScope>();
    if (scope == null || scope.peerModels.isEmpty) return null;
    final key = normalizePeerKey(peerName);
    if (key.isEmpty) return null;
    return scope.peerModels[key];
  }

  /// Normalizes a peer/member display name (`@core-bus` -> `core-bus`).
  static String normalizePeerKey(String name) {
    final trimmed = name.trim();
    final bare = trimmed.startsWith('@')
        ? trimmed.substring(1).trim()
        : trimmed;
    return bare.toLowerCase();
  }

  @override
  bool updateShouldNotify(ChatKernelScope oldWidget) =>
      oldWidget.kernelId != kernelId ||
      oldWidget.modelBadge != modelBadge ||
      !mapEquals(oldWidget.peerKernels, peerKernels) ||
      !mapEquals(oldWidget.peerModels, peerModels);
}

/// Bare native colored kernel/plugin icon rendered inline on plain-text
/// communication & contract step rows (zero circular background frame).
class ChatKernelAvatar extends StatelessWidget {
  const ChatKernelAvatar({
    super.key,
    this.kernelId,
    required this.outbound,
    this.size = defaultSize,
    this.tooltip,
  });

  /// Kernel or agent identifier (e.g. `'claude-code'`, `'codex'`,
  /// `'antigravity-acp'`, `'@plugin:antigravity/gemini-4-neon-xhigh'`,
  /// `'@provider/deepseek-v4.1-flash'`, `'human'`, or a plugin kernel id /
  /// display label).
  final String? kernelId;
  final bool outbound;
  final double size;
  final String? tooltip;

  static const defaultSize = 14.0;
  static const _usersIcon = 'assets/icons/ph-users-three.svg';
  static final _openaiWordPattern = RegExp(
    r'(^|[/_.: -])(?:gpt|chatgpt|o[134])(?:$|[-_.: ])',
  );

  /// Whether [raw] resolves to a known kernel/model brand or installed plugin
  /// icon (as opposed to an opaque internal placeholder).
  static bool isRecognizedKernel(String? raw) {
    final normalized = _normalizeKernel(raw);
    if (normalized == null) return false;
    if (normalized == 'human' ||
        normalized == 'all' ||
        normalized == 'claude-code' ||
        normalized == 'antigravity-acp' ||
        normalized == 'codex' ||
        (normalized != 'claude' && BrandLogos.names.containsKey(normalized))) {
      return true;
    }
    return _pluginIconBuilder(raw: raw, normalized: normalized) != null;
  }

  @override
  Widget build(BuildContext context) {
    final raw = kernelId?.trim().isNotEmpty == true
        ? kernelId!.trim()
        : ChatKernelScope.maybeOf(context)?.trim();
    final normalized = _normalizeKernel(raw);
    final fg = AppColors.textPrimary;

    Widget icon = SizedBox.square(
      dimension: size,
      child: Center(
        child: _buildIcon(raw: raw, normalized: normalized, fg: fg, size: size),
      ),
    );
    if (tooltip != null &&
        tooltip!.trim().isNotEmpty &&
        !MarkdownSnapshotScope.active(context)) {
      icon = Tooltip(message: tooltip!, child: icon);
    }
    return ChatUnselectable(child: icon);
  }

  static String? _normalizeKernel(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower == '人工介入' || lower == 'human' || lower == 'user') {
      return 'human';
    }
    if (lower == 'all' || lower == '全员') return 'all';

    // Handle plugin-routed refs (`@plugin:<pluginId>/<modelId>`) FIRST so the
    // plugin id takes precedence over the model family (e.g.
    // `@plugin:antigravity/gemini-4-neon-xhigh` or
    // `@plugin:antigravity/claude-opus-4-6` -> `'antigravity-acp'`).
    if (parsePluginModelRef(trimmed) case final pluginRef?) {
      final pluginId = pluginRef.pluginId.trim();
      return _matchKnownBrand(pluginId) ?? pluginId;
    }

    // Handle provider-routed refs (`@<provider>/<model>`), preferring the
    // model's maker first (e.g. `@provider/deepseek-v4.1-flash` -> `'deepseek'`),
    // then falling back to the provider id.
    if (parseModelRef(trimmed) case final modelRef?) {
      return _matchKnownBrand(modelRef.model) ??
          _matchKnownBrand(modelRef.provider) ??
          modelRef.provider;
    }

    return _matchKnownBrand(trimmed) ?? trimmed;
  }

  static String? _matchKnownBrand(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    // Check Antigravity before Claude/Gemini so labels like
    // `antigravity-gemini` or `Antigravity (Claude Opus)` stay Antigravity.
    if (lower.contains('antigravity') || lower == 'agy') {
      return 'antigravity-acp';
    }
    if (lower.contains('claude') || lower.contains('anthropic')) {
      return 'claude-code';
    }
    if (lower.contains('codex') ||
        lower.contains('openai') ||
        _openaiWordPattern.hasMatch(lower)) {
      return 'codex';
    }
    if (lower.contains('gemini')) return 'gemini';
    if (lower.contains('deepseek')) return 'deepseek';
    if (lower.contains('qwen') ||
        lower.contains('qwq') ||
        lower.contains('qvq')) {
      return 'qwen';
    }
    if (lower.contains('kimi') || lower.contains('moonshot')) return 'kimi';
    if (lower.contains('glm') ||
        lower.contains('zhipu') ||
        lower.contains('codegeex')) {
      return 'zhipu';
    }
    if (lower.contains('minimax') || lower.contains('abab')) return 'minimax';

    final brand = ModelBrand.ofModel(trimmed);
    if (brand != null) {
      if (brand == 'claude' || brand == 'anthropic') return 'claude-code';
      if (brand == 'openai') return 'codex';
      if (BrandLogos.names.containsKey(brand)) return brand;
    }
    return null;
  }

  static Widget Function(double, Color)? _pluginIconBuilder({
    required String? raw,
    required String? normalized,
  }) {
    final manager = KernelPluginManager.current;
    if (manager == null) return null;
    final pluginRef = parsePluginModelRef(raw);
    final candidates = <String>[
      if (pluginRef != null) pluginRef.pluginId,
      if (raw != null && raw.isNotEmpty) raw,
      if (normalized != null && normalized != raw) normalized,
      if (normalized == 'antigravity-acp') 'antigravity',
    ];
    for (final candidate in candidates) {
      final endpoint = manager.endpointOf(candidate);
      if (endpoint?.iconBuilder case final custom?) {
        return custom;
      }
    }
    final lookup = (pluginRef?.pluginId ?? raw)?.toLowerCase();
    if (lookup != null && lookup.isNotEmpty) {
      for (final record in manager.installed) {
        if (record.id.toLowerCase() == lookup ||
            record.manifest.label.toLowerCase() == lookup ||
            record.manifest.label.toLowerCase().contains(lookup)) {
          if (manager.endpointOf(record.id)?.iconBuilder case final custom?) {
            return custom;
          }
        }
      }
      for (final entry in manager.catalog) {
        if (entry.id.toLowerCase() == lookup ||
            entry.label.toLowerCase() == lookup ||
            entry.label.toLowerCase().contains(lookup)) {
          if (manager.endpointOf(entry.id)?.iconBuilder case final custom?) {
            return custom;
          }
        }
      }
    }
    return null;
  }

  static Widget _buildIcon({
    required String? raw,
    required String? normalized,
    required Color fg,
    required double size,
  }) {
    final glyphSize = size * 0.92;
    if (normalized == 'human') {
      return Icon(Codicons.account, size: glyphSize, color: fg);
    }
    if (normalized == 'all') {
      return SvgPicture.asset(
        _usersIcon,
        width: glyphSize,
        height: glyphSize,
        colorFilter: ColorFilter.mode(AppColors.textMuted, BlendMode.srcIn),
      );
    }
    if (normalized == 'claude-code') {
      return ClaudeColorLogo(size: size);
    }

    // Check installed & catalog plugin icons first so Codex / Antigravity /
    // custom ACP plugins render their real native colored icons.
    if (_pluginIconBuilder(raw: raw, normalized: normalized)
        case final custom?) {
      return custom(size, fg);
    }

    if (normalized == 'antigravity-acp') {
      return Image(
        image: const AssetImage('assets/provider_logos/antigravity.png'),
        width: size,
        height: size,
        filterQuality: FilterQuality.medium,
      );
    }
    if (normalized == 'codex') {
      return BrandLogo('openai', size: glyphSize, color: fg);
    }
    if (normalized != null &&
        normalized != 'claude' &&
        BrandLogos.names.containsKey(normalized)) {
      return BrandLogo(normalized, size: glyphSize, color: fg);
    }

    // Neutral muted fallback for unknown/unspecified kernels — never render
    // Claude's orange starburst for non-Claude or unknown kernels.
    return Icon(Codicons.sparkle, size: glyphSize, color: AppColors.textMuted);
  }
}

/// Extracts a clean, single-line plain-text summary from Markdown or raw text
/// so collapsed message step rows read crisply without raw formatting tokens.
String extractMessagePreview(String text) {
  final lines = text.split('\n');
  final pieces = <String>[];
  for (final raw in lines) {
    final cleaned = raw
        .trim()
        .replaceFirst(RegExp(r'^(?:#{1,6}\s+|[-*•>]\s+)'), '')
        .replaceAll('**', '')
        .replaceAll('__', '')
        .replaceAll('`', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isNotEmpty) {
      pieces.add(cleaned);
      if (pieces.join(' ').length >= 160) break;
    }
  }
  return pieces.join(' ');
}

final RegExp _trailingEffortSuffixPattern = RegExp(
  r'[-_ ](xhigh|high|medium|med|low|minimal|max|ultra|persistent|none)$',
  caseSensitive: false,
);

/// Splits a raw model/badge string and optional effort into clean display
/// `(model, effort)` components, stripping `@plugin:<id>/` & `@<provider>/`
/// prefixes as well as inline `·` separators or native `-xhigh` suffixes.
({String model, String effort}) splitAgentModelAndEffort(
  String? rawModel, [
  String? rawEffort,
]) {
  var model = rawModel?.trim() ?? '';
  var effort = rawEffort?.trim() ?? '';
  if (model.contains('·')) {
    final parts = model.split('·');
    model = parts.first.trim();
    if (effort.isEmpty && parts.length > 1) {
      effort = parts.sublist(1).join(' ').trim();
    }
  }
  model = formatOrchestratorShortModel(model);
  if (model.toLowerCase() == 'default') model = '';
  if (effort.isEmpty && model.isNotEmpty) {
    final match = _trailingEffortSuffixPattern.firstMatch(model);
    if (match != null && match.start > 0) {
      effort = match.group(1) ?? '';
      model = model.substring(0, match.start).trim();
    }
  }
  final normalizedEffort = effort.isEmpty
      ? ''
      : formatOrchestratorEffortLabel(effort);
  return (model: model, effort: normalizedEffort);
}

/// Formats model name + optional thinking effort as a clean single badge
/// string (used in [ChatKernelScope.peerModels] & [ChatKernelScope.modelBadge]).
String formatAgentModelAndEffort(String? rawModel, [String? rawEffort]) {
  final (:model, :effort) = splitAgentModelAndEffort(rawModel, rawEffort);
  if (model.isEmpty) return effort;
  if (effort.isEmpty) return model;
  return '$model · $effort';
}

/// Unified plain-text collapsible step row matching BaoCode's native
/// `StepHeader` grammar (no leading icon, zero bubble, zero card frame):
///
/// ```
/// 收到信息  [kernel] 总览与消息板 ↙  18:39  ›
/// 发出信息  [kernel] 总览与消息板 ↗  18:31  ›
/// ```
///
/// Clicking anywhere on the row (including the timestamp) toggles the full
/// message body (and switches [sentAt] from compact to full timestamp)
/// beneath a subtle 1.5px left hairline while preserving drag text selection.
class AgentMessageBlock extends StatefulWidget {
  const AgentMessageBlock({
    super.key,
    required this.direction,
    this.preview = '',
    this.peerName,
    this.modelBadge,
    this.effortLabel,
    this.headerKey,
    this.kernelId,
    this.avatarTooltip,
    this.semanticsLabel,
    this.running = false,
    this.expanded,
    this.onToggle,
    this.sentAt,
    this.trailingTime,
    this.trailingAction,
    this.bodyBuilder,
    this.files = const [],
  });

  final AgentMessageDirection direction;

  /// Optional legacy summary text (not shown on the collapsed header line;
  /// clicking expands [bodyBuilder] with the full message).
  final String preview;

  /// Peer / target / sender name shown muted beside the kernel icon.
  final String? peerName;

  /// Optional model/effort metadata retained for compatibility/tooltips.
  final String? modelBadge;

  /// Optional explicit thinking effort level retained for compatibility.
  final String? effortLabel;

  /// Optional key placed on the clickable step header row.
  final Key? headerKey;

  /// Kernel/agent id used to resolve the weakened inline kernel/plugin icon.
  final String? kernelId;
  final String? avatarTooltip;
  final String? semanticsLabel;

  /// Shimmers the header line while an outbound message is still sending.
  final bool running;

  /// Controlled expansion state. When null, expansion is managed locally.
  final bool? expanded;

  /// Controlled toggle callback. When null, toggling updates local state.
  final VoidCallback? onToggle;

  /// Optional timestamp shown quietly after [peerName] when
  /// [MessageTimes.shown] is on: compact while collapsed, full when expanded
  /// (non-interactive so tapping anywhere on the row toggles expansion).
  final DateTime? sentAt;

  /// Optional custom timestamp widget rendered quietly after [peerName].
  final Widget? trailingTime;

  /// Optional trailing action (e.g. `Answer` when a linked session waits).
  final Widget? trailingAction;

  /// Full expanded body rendered beneath a subtle left hairline when open.
  final WidgetBuilder? bodyBuilder;

  /// Clickable file pills shown below the body when expanded.
  final List<Widget> files;

  @override
  State<AgentMessageBlock> createState() => _AgentMessageBlockState();
}

class _AgentMessageBlockState extends State<AgentMessageBlock> {
  bool _localExpanded = false;
  Offset? _pointerDown;

  bool get _isExpanded => widget.expanded ?? _localExpanded;
  bool get _hasBody => widget.bodyBuilder != null || widget.files.isNotEmpty;

  void _toggle() {
    if (!_hasBody) return;
    if (widget.onToggle case final external?) {
      external();
    } else {
      setState(() => _localExpanded = !_localExpanded);
    }
  }

  static String _directionLabel(BuildContext context, bool isOutbound) {
    final lang =
        Localizations.maybeLocaleOf(context)?.languageCode.toLowerCase() ??
        'zh';
    if (lang == 'zh') return isOutbound ? '发出信息' : '收到信息';
    if (lang == 'vi') return isOutbound ? 'Gửi tin' : 'Nhận tin';
    return isOutbound ? 'Sent message' : 'Received message';
  }

  static String _cleanPeerName(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.startsWith('@') && trimmed.length > 1) {
      return trimmed.substring(1).trim();
    }
    return trimmed;
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = MarkdownSnapshotScope.active(context);
    final isOutbound = widget.direction == AgentMessageDirection.outbound;
    final expanded = _isExpanded;
    final peer = _cleanPeerName(widget.peerName);
    final verb = _directionLabel(context, isOutbound);
    final plainSummary = peer.isEmpty ? verb : '$verb $peer';

    Widget header = HoverBuilder(
      cursor: !snapshot && _hasBody
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      builder: (context, hovered) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (widget.running) ...[
                Flexible(
                  child: ShimmerText(
                    plainSummary,
                    ellipsis: true,
                    padding: EdgeInsets.zero,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                const SizedBox(width: 4),
                ChatUnselectable(
                  child: Icon(
                    isOutbound
                        ? Icons.north_east_rounded
                        : Icons.south_west_rounded,
                    size: 13,
                    color: AppColors.textMuted,
                  ),
                ),
              ] else ...[
                Text(
                  verb,
                  maxLines: 1,
                  style: TextStyle(color: AppColors.text, fontSize: 13),
                ),
                const SizedBox(width: 6),
                Opacity(
                  opacity: 0.72,
                  child: ChatKernelAvatar(
                    kernelId: widget.kernelId,
                    outbound: isOutbound,
                    size: 12.5,
                    tooltip: widget.avatarTooltip,
                  ),
                ),
                if (peer.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      peer,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                ChatUnselectable(
                  child: Icon(
                    isOutbound
                        ? Icons.north_east_rounded
                        : Icons.south_west_rounded,
                    size: 13,
                    color: AppColors.textMuted,
                  ),
                ),
                if (widget.sentAt case final at?)
                  ListenableBuilder(
                    listenable: MessageTimes.shown,
                    builder: (context, _) {
                      if (!MessageTimes.shown.value) {
                        return const SizedBox.shrink();
                      }
                      final label = expanded
                          ? MessageTimes.formatFull(at)
                          : MessageTimes.formatShort(at);
                      return Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: ChatUnselectable(
                          child: Text(
                            label,
                            style: TextStyle(
                              color: AppColors.textFaint,
                              fontSize: 11.5,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  )
                else if (widget.trailingTime != null) ...[
                  const SizedBox(width: 6),
                  ChatUnselectable(child: widget.trailingTime!),
                ],
              ],
              if (_hasBody && (!snapshot || expanded)) ...[
                const SizedBox(width: 2),
                ChatUnselectable(
                  child: Opacity(
                    opacity: hovered || expanded ? 1 : 0,
                    child: AnimatedRotation(
                      turns: expanded ? 0.25 : 0,
                      duration: const Duration(milliseconds: 150),
                      child: Icon(
                        Icons.chevron_right_rounded,
                        size: 15,
                        color: hovered ? AppColors.text : AppColors.textMuted,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );

    if (_hasBody && !snapshot) {
      // Plain click listener (4px slop, ignores Shift-click) so drag text
      // selection still works cleanly without toggling.
      header = Listener(
        key: widget.headerKey,
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          _pointerDown =
              event.buttons == kPrimaryButton &&
                  !HardwareKeyboard.instance.isShiftPressed
              ? event.position
              : null;
        },
        onPointerMove: (event) {
          final down = _pointerDown;
          if (down != null && (event.position - down).distance > 4) {
            _pointerDown = null;
          }
        },
        onPointerUp: (_) {
          if (_pointerDown == null) return;
          _pointerDown = null;
          _toggle();
        },
        onPointerCancel: (_) => _pointerDown = null,
        child: header,
      );
    } else if (widget.headerKey != null) {
      header = KeyedSubtree(key: widget.headerKey, child: header);
    }

    Widget headerRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: header),
        if (widget.trailingAction != null) ...[
          const SizedBox(width: 10),
          ChatUnselectable(child: widget.trailingAction!),
        ],
      ],
    );

    Widget block = SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          headerRow,
          if (expanded && _hasBody)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 3, bottom: 7, left: 1),
              padding: const EdgeInsets.only(left: 12),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: AppColors.textPrimary.withValues(alpha: 0.10),
                    width: 1.5,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.bodyBuilder != null) widget.bodyBuilder!(context),
                  if (widget.files.isNotEmpty) ...[
                    if (widget.bodyBuilder != null) const SizedBox(height: 6),
                    Wrap(spacing: 6, runSpacing: 5, children: widget.files),
                  ],
                ],
              ),
            ),
        ],
      ),
    );

    if (widget.semanticsLabel case final label? when label.isNotEmpty) {
      block = Semantics(container: true, label: label, child: block);
    }
    return block;
  }
}
