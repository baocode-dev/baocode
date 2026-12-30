import 'dart:async';

import 'package:flutter/material.dart' show SelectionArea;
import 'package:flutter/widgets.dart';

import '../chat/widgets/markdown_view.dart';
import '../ide/ide_spinning.dart';
import '../l10n/l10n.dart';
import '../settings/pages/settings_widgets.dart'
    show SettingsCard, SettingsColors, SettingsFolding, SettingsText;
import '../theme/codicons.dart';

/// Loads and renders a plugin's Markdown README inside a [SettingsCard].
///
/// Renders nothing when no Markdown content is available (or loading fails).
class PluginReadmeSection extends StatefulWidget {
  const PluginReadmeSection({
    super.key,
    required this.loadReadme,
    this.loadKey,
    this.title,
    this.padding = EdgeInsets.zero,
    this.collapsible = false,
    this.initiallyExpanded = true,
  });

  /// Asynchronous loader returning Markdown text, or null when unavailable.
  final Future<String?> Function() loadReadme;

  /// Cache/re-fetch key (e.g. plugin id + locale). When changed, reloads.
  final Object? loadKey;

  /// Optional heading label; defaults to `context.l10n.pluginsReadmeHeading`.
  final String? title;

  /// Outer padding applied only when Markdown content is actually rendered
  /// (so empty READMEs leave no dead vertical gap).
  final EdgeInsetsGeometry padding;

  /// Whether to render inside a collapsible [SettingsFolding] header.
  final bool collapsible;

  /// Initial open state when [collapsible] is true.
  final bool initiallyExpanded;

  @override
  State<PluginReadmeSection> createState() => _PluginReadmeSectionState();
}

class _PluginReadmeSectionState extends State<PluginReadmeSection> {
  int _generation = 0;
  bool _loading = true;
  String? _markdown;
  late bool _open = widget.initiallyExpanded;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void didUpdateWidget(PluginReadmeSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loadKey != widget.loadKey) {
      _loading = true;
      _markdown = null;
      _fetch();
    }
  }

  void _fetch() {
    final gen = ++_generation;
    unawaited(
      widget.loadReadme().then(
        (value) {
          if (!mounted || gen != _generation) return;
          final trimmed = value?.trim();
          setState(() {
            _loading = false;
            _markdown = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
          });
        },
        onError: (Object _) {
          if (!mounted || gen != _generation) return;
          setState(() {
            _loading = false;
            _markdown = null;
          });
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final heading = widget.title ?? l10n.pluginsReadmeHeading;

    if (_loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            IdeSpinning(
              Icon(
                Codicons.loading,
                size: 13,
                color: SettingsColors.textTertiary,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              l10n.pluginsReadmeLoading,
              style: SettingsText.description.copyWith(
                color: SettingsColors.textTertiary,
              ),
            ),
          ],
        ),
      );
    }

    final markdown = _markdown;
    if (markdown == null) return const SizedBox.shrink();

    final body = Padding(
      padding: const EdgeInsets.all(16),
      child: SelectionArea(
        child: MarkdownView(
          markdown,
          style: MarkdownView.baseStyle.copyWith(fontSize: 13),
        ),
      ),
    );

    final section = widget.collapsible
        ? SettingsFolding(
            title: heading,
            open: _open,
            onToggle: () => setState(() => _open = !_open),
            children: [body],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: Text(heading, style: SettingsText.heading),
              ),
              SettingsCard(children: [body]),
            ],
          );

    if (widget.padding == EdgeInsets.zero) return section;
    return Padding(padding: widget.padding, child: section);
  }
}
