import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../icons/brand_logos.dart';
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../selection/chat_selection.dart';
import 'hover_builder.dart';
import 'shimmer_text.dart';

/// Direction of an inter-agent or peer message relative to the viewed session.
enum AgentMessageDirection {
  /// Message sent by the current agent/coordinator (`↗`).
  outbound,

  /// Message received from another agent, member, or session (`↙`).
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
  /// `'antigravity-acp'`, `'human'`, or a plugin kernel id / display label).
  final String? kernelId;
  final bool outbound;
  final double size;
  final String? tooltip;

  static const defaultSize = 14.0;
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
        child: _buildIcon(
          raw: raw,
          normalized: normalized,
          fg: fg,
          size: size,
        ),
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
      'antigravity-acp' => Image(
        image: const AssetImage('assets/provider_logos/antigravity.png'),
        width: size,
        height: size,
        filterQuality: FilterQuality.medium,
      ),
      'codex' => BrandLogo('openai', size: glyphSize, color: fg),
      'gemini' => BrandLogo('gemini', size: glyphSize, color: fg),
      'deepseek' => BrandLogo('deepseek', size: glyphSize, color: fg),
      'qwen' => BrandLogo('qwen', size: glyphSize, color: fg),
      'kimi' => BrandLogo('kimi', size: glyphSize, color: fg),
      _ => ClaudeColorLogo(size: size),
    };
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

/// Unified plain-text collapsible step row matching BaoCode's native
/// `StepHeader` / `ThinkingSection` grammar (zero bubble, zero card frame):
///
/// ```
/// ↗ [icon] 右搏  deepseek-v4.1-flash · XHigh  左搏第二轮 (#15) 只跑了…  ›
/// ```
///
/// Clicking toggles the full message body (and clickable file pills, if any)
/// beneath a subtle 1.5px left hairline while preserving drag text selection.
class AgentMessageBlock extends StatefulWidget {
  const AgentMessageBlock({
    super.key,
    required this.direction,
    required this.preview,
    this.peerName,
    this.modelBadge,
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

  final AgentMessageDirection direction;

  /// Pure single-line message text shown on the header line.
  final String preview;

  /// Peer / target / sender name shown beside the colored kernel icon.
  final String? peerName;

  /// Compact model version and thinking effort label (e.g.
  /// `deepseek-v4.1-flash · XHigh`) displayed faintly beside [peerName].
  final String? modelBadge;

  /// Optional key placed on the clickable step header row.
  final Key? headerKey;

  /// Kernel/agent id used to resolve the bare colored kernel/plugin icon.
  final String? kernelId;
  final String? avatarTooltip;
  final String? semanticsLabel;

  /// Shimmers the preview while an outbound message is still sending.
  final bool running;

  /// Controlled expansion state. When null, expansion is managed locally.
  final bool? expanded;

  /// Controlled toggle callback. When null, toggling updates local state.
  final VoidCallback? onToggle;

  /// Optional timestamp widget rendered quietly after the header.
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

  @override
  Widget build(BuildContext context) {
    final isOutbound = widget.direction == AgentMessageDirection.outbound;
    final expanded = _isExpanded;
    final peer = widget.peerName?.trim() ?? '';
    final badge = widget.modelBadge?.trim() ?? '';
    final dirGlyph = isOutbound ? '↗' : '↙';

    Widget header = HoverBuilder(
      cursor: _hasBody ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, hovered) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ChatKernelAvatar(
                kernelId: widget.kernelId,
                outbound: isOutbound,
                size: 13.5,
                tooltip: widget.avatarTooltip,
              ),
              const SizedBox(width: 4),
              ChatUnselectable(
                child: SizedBox(
                  width: 14,
                  child: Text(
                    dirGlyph,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: hovered
                          ? AppColors.textMuted
                          : AppColors.textFaint,
                      fontSize: 11.5,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
              if (peer.isNotEmpty) ...[
                const SizedBox(width: 5),
                Text(
                  peer,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: 13,
                    height: 1.35,
                  ),
                ),
              ],
              if (widget.preview.isNotEmpty) ...[
                const SizedBox(width: 7),
                Flexible(
                  child: widget.running
                      ? ShimmerText(
                          widget.preview,
                          ellipsis: true,
                          padding: EdgeInsets.zero,
                          style: const TextStyle(fontSize: 13, height: 1.35),
                        )
                      : Text(
                          widget.preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 13,
                            height: 1.35,
                          ),
                        ),
                ),
              ],
              if (badge.isNotEmpty) ...[
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 230),
                  child: Text(
                    badge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppFonts.uiCodeStyle(11).copyWith(
                      color: AppColors.textFaint,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
              if (_hasBody) ...[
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
              if (widget.trailingTime != null) ...[
                const SizedBox(width: 8),
                ChatUnselectable(child: widget.trailingTime!),
              ],
            ],
          ),
        );
      },
    );

    if (_hasBody) {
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
