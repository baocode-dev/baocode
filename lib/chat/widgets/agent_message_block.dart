import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../icons/brand_logos.dart';
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../selection/chat_selection.dart';
import 'shimmer_text.dart';
import 'user_message_bubble.dart';

/// Direction of an inter-agent or peer message relative to the viewed session.
enum AgentMessageDirection {
  /// Message sent by the current agent/coordinator (left-aligned with its own
  /// stream, bare colored kernel icon on the top-left).
  outbound,

  /// Message received from another agent, member, or session (right-aligned
  /// like incoming user bubbles, bare colored sender kernel icon on the
  /// top-right).
  inbound,
}

/// Provides the viewed conversation's active kernel id so outbound and inbound
/// [AgentMessageBlock]s automatically render the real kernel/plugin icon.
class ChatKernelScope extends InheritedWidget {
  const ChatKernelScope({
    super.key,
    required this.kernelId,
    required super.child,
  });

  final String? kernelId;

  static String? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatKernelScope>()?.kernelId;

  @override
  bool updateShouldNotify(ChatKernelScope oldWidget) =>
      oldWidget.kernelId != kernelId;
}

/// Bare native colored kernel/plugin icon anchored at the top beside a message
/// bubble (zero circular background frame).
class ChatKernelAvatar extends StatelessWidget {
  const ChatKernelAvatar({
    super.key,
    this.kernelId,
    required this.outbound,
    this.tooltip,
  });

  /// Kernel or agent identifier (e.g. `'claude-code'`, `'codex'`,
  /// `'antigravity-acp'`, `'human'`, or a plugin kernel id / display label).
  final String? kernelId;
  final bool outbound;
  final String? tooltip;

  static const size = 18.0;
  static const _usersIcon = 'assets/icons/ph-users-three.svg';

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
        child: _buildIcon(raw: raw, normalized: normalized, fg: fg),
      ),
    );
    if (tooltip != null && tooltip!.trim().isNotEmpty) {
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
    if (lower == 'all') return 'all';
    if (lower.contains('claude') || lower.contains('anthropic')) {
      return 'claude-code';
    }
    if (lower.contains('codex') ||
        lower.contains('openai') ||
        lower.startsWith('gpt-') ||
        lower.startsWith('o1') ||
        lower.startsWith('o3') ||
        lower.startsWith('o4')) {
      return 'codex';
    }
    if (lower.contains('antigravity') || lower == 'agy') {
      return 'antigravity-acp';
    }
    if (lower.contains('gemini')) return 'gemini';
    if (lower.contains('deepseek')) return 'deepseek';
    if (lower.contains('qwen')) return 'qwen';
    if (lower.contains('kimi') || lower.contains('moonshot')) return 'kimi';
    return trimmed;
  }

  static Widget _buildIcon({
    required String? raw,
    required String? normalized,
    required Color fg,
  }) {
    if (normalized == 'human') {
      return Icon(Codicons.account, size: 16, color: fg);
    }
    if (normalized == 'all') {
      return SvgPicture.asset(
        _usersIcon,
        width: 16,
        height: 16,
        colorFilter: ColorFilter.mode(AppColors.textMuted, BlendMode.srcIn),
      );
    }
    if (normalized == 'claude-code') {
      return const ClaudeColorLogo(size: size);
    }

    // Check installed & catalog plugin icons first so Codex / Antigravity /
    // custom ACP plugins render their real native colored icons.
    final manager = KernelPluginManager.current;
    if (manager != null) {
      final candidates = <String>[
        if (raw != null && raw.isNotEmpty) raw,
        if (normalized != null && normalized != raw) normalized,
        if (normalized == 'antigravity-acp') 'antigravity',
      ];
      for (final candidate in candidates) {
        final endpoint = manager.endpointOf(candidate);
        if (endpoint?.iconBuilder case final custom?) {
          return custom(size, fg);
        }
      }
      final lowerRaw = raw?.toLowerCase();
      if (lowerRaw != null && lowerRaw.isNotEmpty) {
        for (final record in manager.installed) {
          if (record.id.toLowerCase() == lowerRaw ||
              record.manifest.label.toLowerCase() == lowerRaw ||
              record.manifest.label.toLowerCase().contains(lowerRaw)) {
            if (manager.endpointOf(record.id)?.iconBuilder
                case final custom?) {
              return custom(size, fg);
            }
          }
        }
        for (final entry in manager.catalog) {
          if (entry.id.toLowerCase() == lowerRaw ||
              entry.label.toLowerCase() == lowerRaw ||
              entry.label.toLowerCase().contains(lowerRaw)) {
            if (manager.endpointOf(entry.id)?.iconBuilder case final custom?) {
              return custom(size, fg);
            }
          }
        }
      }
    }

    return switch (normalized) {
      'antigravity-acp' => const Image(
        image: AssetImage('assets/provider_logos/antigravity.png'),
        width: size,
        height: size,
        filterQuality: FilterQuality.medium,
      ),
      'codex' => BrandLogo('openai', size: 16.5, color: fg),
      'gemini' => BrandLogo('gemini', size: 16.5, color: fg),
      'deepseek' => BrandLogo('deepseek', size: 16.5, color: fg),
      'qwen' => BrandLogo('qwen', size: 16.5, color: fg),
      'kimi' => BrandLogo('kimi', size: 16.5, color: fg),
      _ => const ClaudeColorLogo(size: size),
    };
  }
}

/// Extracts a clean, single-line plain-text summary from Markdown or raw text
/// so collapsed message bubbles read crisply without raw formatting tokens.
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

/// Unified pure-content single-line rounded bubble matching
/// [UserMessageBubble]'s exact surface, optical depth, border, and typography
/// without a tail.
///
/// - Bare colored kernel/plugin icon anchored at top (`outbound` left-aligned,
///   `inbound` right-aligned).
/// - Zero header/footer metadata chrome and zero hover style shift.
/// - Collapsed by default to one line of pure message text; clicking toggles
///   in-place to the full pure message body (and attached file pills, if any)
///   while preserving drag text selection.
class AgentMessageBlock extends StatefulWidget {
  const AgentMessageBlock({
    super.key,
    required this.direction,
    required this.preview,
    this.headerKey,
    this.kernelId,
    this.avatarTooltip,
    this.semanticsLabel,
    this.running = false,
    this.expanded,
    this.onToggle,
    this.trailingTime,
    this.trailingAction,
    this.bodyBuilder,
    this.files = const [],
  });

  static const bubbleRadius = 10.0;

  final AgentMessageDirection direction;

  /// Pure single-line message text shown when collapsed.
  final String preview;

  /// Optional key placed on the clickable bubble body.
  final Key? headerKey;

  /// Kernel/agent id used to resolve the bare colored kernel/plugin icon.
  final String? kernelId;
  final String? avatarTooltip;
  final String? semanticsLabel;

  /// Shimmers the preview while an outbound message is still sending.
  final bool running;

  /// Controlled expansion state. When null, expansion is managed locally.
  final bool? expanded;
  final VoidCallback? onToggle;

  /// Optional timestamp widget rendered quietly when `MessageTimes.shown` is on.
  final Widget? trailingTime;

  /// Optional inline action rendered when a linked session waits on the user.
  final Widget? trailingAction;

  /// Builds the full pure message body when expanded in place.
  final WidgetBuilder? bodyBuilder;

  /// Optional clickable file-diff pills shown directly under the expanded body.
  final List<Widget> files;

  bool get _canExpand => bodyBuilder != null || files.isNotEmpty;

  @override
  State<AgentMessageBlock> createState() => _AgentMessageBlockState();
}

class _AgentMessageBlockState extends State<AgentMessageBlock> {
  bool _localExpanded = false;
  Offset? _pressedAt;
  bool _pressOnChild = false;

  bool get _isExpanded => widget.expanded ?? _localExpanded;

  void _handleToggle() {
    if (!widget._canExpand) return;
    if (widget.onToggle case final toggle?) {
      toggle();
    } else {
      setState(() => _localExpanded = !_localExpanded);
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    final primary =
        event.kind != PointerDeviceKind.mouse ||
        event.buttons == kPrimaryMouseButton;
    final onChild = _pressOnChild;
    _pressOnChild = false;
    _pressedAt =
        primary && !onChild && !HardwareKeyboard.instance.isShiftPressed
        ? event.position
        : null;
  }

  void _onPointerUp(PointerUpEvent event) {
    final pressed = _pressedAt;
    _pressedAt = null;
    if (pressed == null) return;
    final slop = event.kind == PointerDeviceKind.mouse ? 4.0 : kTouchSlop;
    if ((event.position - pressed).distance <= slop) {
      _handleToggle();
    }
  }

  @override
  Widget build(BuildContext context) {
    final outbound = widget.direction == AgentMessageDirection.outbound;
    final alignRight = !outbound;
    final open = _isExpanded && widget._canExpand;
    final canExpand = widget._canExpand;

    final avatar = Padding(
      padding: const EdgeInsets.only(top: 10),
      child: ChatKernelAvatar(
        kernelId: widget.kernelId,
        outbound: outbound,
        tooltip: widget.avatarTooltip,
      ),
    );

    final decoration = UserMessageBubble.plainDecoration(
      radius: AgentMessageBlock.bubbleRadius,
    );

    return Semantics(
      container: true,
      label: widget.semanticsLabel,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxRowW = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 760.0;
            const avatarGap = 8.0;
            final maxBubbleW = math.max(
              120.0,
              (maxRowW - ChatKernelAvatar.size - avatarGap) * 0.85,
            );

            final bubble = ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxBubbleW),
              child: MouseRegion(
                cursor: canExpand
                    ? SystemMouseCursors.click
                    : MouseCursor.defer,
                child: Listener(
                  key: widget.headerKey,
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: canExpand ? _onPointerDown : null,
                  onPointerUp: canExpand ? _onPointerUp : null,
                  onPointerCancel: (_) => _pressedAt = null,
                  child: DecoratedBox(
                    decoration: decoration,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8.5, 12, 9),
                      child: open
                          ? _buildExpandedContent(context)
                          : _buildCollapsedContent(),
                    ),
                  ),
                ),
              ),
            );

            return Align(
              alignment: alignRight
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: alignRight
                    ? [
                        Flexible(child: bubble),
                        const SizedBox(width: avatarGap),
                        avatar,
                      ]
                    : [
                        avatar,
                        const SizedBox(width: avatarGap),
                        Flexible(child: bubble),
                      ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildCollapsedContent() {
    final textWidget = widget.running
        ? ShimmerText(
            widget.preview,
            ellipsis: false,
            padding: EdgeInsets.zero,
            style: const TextStyle(fontSize: 13.5, height: 1.45),
          )
        : Text(
            widget.preview,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 13.5,
              height: 1.45,
            ),
          );

    if (widget.trailingTime == null && widget.trailingAction == null) {
      return textWidget;
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Flexible(child: textWidget),
        if (widget.trailingTime case final time?) ...[
          const SizedBox(width: 8),
          time,
        ],
        if (widget.trailingAction case final action?) ...[
          const SizedBox(width: 8),
          Listener(
            onPointerDown: (_) => _pressOnChild = true,
            child: action,
          ),
        ],
      ],
    );
  }

  Widget _buildExpandedContent(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.bodyBuilder case final buildBody?)
          buildBody(context)
        else
          Text(
            widget.preview,
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 13.5,
              height: 1.5,
            ),
          ),
        if (widget.files.isNotEmpty) ...[
          const SizedBox(height: 8),
          Listener(
            onPointerDown: (_) => _pressOnChild = true,
            child: Wrap(spacing: 6, runSpacing: 5, children: widget.files),
          ),
        ],
        if (widget.trailingTime != null || widget.trailingAction != null) ...[
          const SizedBox(height: 6),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?widget.trailingTime,
              if (widget.trailingTime != null && widget.trailingAction != null)
                const SizedBox(width: 8),
              if (widget.trailingAction case final action?)
                Listener(
                  onPointerDown: (_) => _pressOnChild = true,
                  child: action,
                ),
            ],
          ),
        ],
      ],
    );
  }
}
