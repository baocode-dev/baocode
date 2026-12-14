// Shared layout metrics, width-constrained page builder (consuming
// `ChatWidth.current`), search field, and unified search+filter header shared
// across full-page workspace views (Plugins / Customize, Stash, and their
// detail views).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../chat/chat_width.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/workbench_theme.dart' show themeColors;

/// Shared spacing and sizing constants for full-page workspace views
/// (Plugins, Stash, and their detail pages) so their headers, search bars,
/// filter rows, and centered reading columns line up identically.
abstract final class WorkspacePageMetrics {
  static const topPadding = 16.0;
  static const headerBottomGap = 10.0;
  static const searchToFiltersGap = 10.0;
  static const searchHeight = 34.0;
  static const searchRadius = 17.0;
  static const minInset = 24.0;
  static const narrowInset = 16.0;
  static const narrowBreakpoint = 560.0;

  /// Symmetric horizontal padding that centers content within [maxWidth]
  /// (from [ChatWidth.current]) while keeping scrollbars flush on the card
  /// edge.
  static double sideInset(
    double availableWidth,
    double maxWidth, {
    double? minInset,
  }) {
    final floor =
        minInset ??
        (availableWidth < narrowBreakpoint
            ? narrowInset
            : WorkspacePageMetrics.minInset);
    if (maxWidth.isInfinite) return floor;
    return math.max(floor, (availableWidth - maxWidth) / 2);
  }
}

/// Rebuilds with the current symmetric horizontal [side] inset derived from
/// [ChatWidth.current] and the available viewport width.
class WorkspaceWidthBuilder extends StatelessWidget {
  const WorkspaceWidthBuilder({
    super.key,
    this.minInset,
    required this.builder,
  });

  final double? minInset;
  final Widget Function(BuildContext context, double side, double available)
  builder;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
    valueListenable: ChatWidth.current,
    builder: (context, maxWidth, _) => LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        final side = WorkspacePageMetrics.sideInset(
          available,
          maxWidth,
          minInset: minInset,
        );
        return builder(context, side, available);
      },
    ),
  );
}

/// Unified pill-shaped search input used by both Plugins and Stash pages.
class WorkspaceSearchField extends StatelessWidget {
  const WorkspaceSearchField({
    super.key,
    required this.controller,
    required this.placeholder,
    this.onSubmit,
  });

  final TextEditingController controller;
  final String placeholder;
  final VoidCallback? onSubmit;

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) => SizedBox(
        height: WorkspacePageMetrics.searchHeight,
        child: TextField(
          controller: controller,
          onSubmitted: onSubmit == null ? null : (_) => onSubmit!(),
          style: TextStyle(color: colors['input.foreground'], fontSize: 13),
          cursorColor: AppColors.text,
          cursorHeight: 15,
          decoration: InputDecoration(
            isDense: true,
            hintText: placeholder,
            hintStyle: TextStyle(
              color: colors['input.placeholderForeground'],
              fontSize: 13,
            ),
            prefixIcon: Icon(
              Codicons.search,
              size: 14,
              color: AppColors.textFaint,
            ),
            prefixIconConstraints: const BoxConstraints(minWidth: 34),
            suffixIcon: value.text.isEmpty
                ? null
                : MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: controller.clear,
                      child: Icon(
                        Codicons.close,
                        size: 13,
                        color: AppColors.textFaint,
                      ),
                    ),
                  ),
            suffixIconConstraints: const BoxConstraints(
              minWidth: 30,
              minHeight: 30,
            ),
            contentPadding: const EdgeInsets.symmetric(vertical: 9),
            filled: true,
            fillColor: colors['input.background'],
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(
                WorkspacePageMetrics.searchRadius,
              ),
              borderSide: BorderSide(color: AppColors.borderStrong),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(
                WorkspacePageMetrics.searchRadius,
              ),
              borderSide: BorderSide(color: colors['focusBorder']),
            ),
          ),
        ),
      ),
    );
  }
}

/// Unified top search + filter + utility actions header shared by Plugins and
/// Stash pages, aligned cleanly to [sideInset] (from [WorkspaceWidthBuilder]).
class WorkspaceSearchHeader extends StatelessWidget {
  const WorkspaceSearchHeader({
    super.key,
    required this.controller,
    required this.placeholder,
    required this.filters,
    required this.sideInset,
    this.onSubmit,
    this.searchTrailing = const [],
    this.filterTrailing,
    this.below = const [],
  });

  final TextEditingController controller;
  final String placeholder;
  final Widget filters;
  final double sideInset;
  final VoidCallback? onSubmit;
  final List<Widget> searchTrailing;
  final Widget? filterTrailing;
  final List<Widget> below;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      sideInset,
      WorkspacePageMetrics.topPadding,
      sideInset,
      WorkspacePageMetrics.headerBottomGap,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: WorkspaceSearchField(
                controller: controller,
                placeholder: placeholder,
                onSubmit: onSubmit,
              ),
            ),
            for (final widget in searchTrailing) widget,
          ],
        ),
        const SizedBox(height: WorkspacePageMetrics.searchToFiltersGap),
        if (filterTrailing case final trailing?)
          LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 520) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    filters,
                    const SizedBox(height: 6),
                    Align(alignment: Alignment.centerRight, child: trailing),
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: filters),
                  const SizedBox(width: 8),
                  trailing,
                ],
              );
            },
          )
        else
          filters,
        ...below,
      ],
    ),
  );
}

/// Debounces search input from a [TextEditingController], ignoring active IME
/// composition (e.g. pinyin before commit) while flushing clears immediately.
class SearchQueryDebouncer {
  SearchQueryDebouncer(
    this.controller, {
    required this.onChanged,
    this.delay = const Duration(milliseconds: 180),
  }) : _applied = controller.text {
    controller.addListener(_onValue);
  }

  final TextEditingController controller;
  final VoidCallback onChanged;
  final Duration delay;

  Timer? _timer;
  String _applied;

  /// The committed, debounced query text used for filtering.
  String get text => _applied;

  void _onValue() {
    final value = controller.value;
    // Do not filter half-typed pinyin/kana while the IME is composing.
    if (value.composing.isValid && !value.composing.isCollapsed) return;
    final next = value.text;
    if (next == _applied) {
      _timer?.cancel();
      return;
    }
    _timer?.cancel();
    if (next.trim().isEmpty) {
      _applied = next;
      onChanged();
      return;
    }
    _timer = Timer(delay, () {
      _applied = next;
      onChanged();
    });
  }

  /// Applies the current controller text immediately (e.g. on Enter).
  void flush() {
    _timer?.cancel();
    final next = controller.text;
    if (next == _applied) return;
    _applied = next;
    onChanged();
  }

  /// Clears both the controller and the debounced query without firing
  /// [onChanged] (for programmatic resets inside an existing `setState`).
  void clear() {
    _timer?.cancel();
    _applied = '';
    controller.clear();
  }

  void dispose() {
    _timer?.cancel();
    controller.removeListener(_onValue);
  }
}
