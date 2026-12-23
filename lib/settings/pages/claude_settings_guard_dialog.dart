import 'dart:async';

import 'package:flutter/material.dart';

import '../../ide/ide_button.dart';
import '../../kernel/claude_code/claude_settings_guard.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import 'model_dialogs.dart';
import 'settings_widgets.dart';

/// Shows a dialog warning the user that `~/.claude/settings.json` contains
/// external takeover or override entries, guiding them to manage upstreams in
/// BaoCode's Settings → Models instead, and letting them explicitly restore
/// defaults (with a `.bak` backup) or ignore.
///
/// Never modifies the file unless the user clicks Restore Defaults.
/// Returns true if defaults were restored.
Future<bool> showClaudeSettingsGuardDialog(
  BuildContext context, {
  ClaudeSettingsGuard? guard,
  VoidCallback? onOpenModels,
}) async {
  final target = guard ?? ClaudeSettingsGuard.current;
  final audit = target.audit;
  if (audit == null || !audit.hasOverrides) return false;
  final restored = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: false,
    barrierLabel: context.l10n.commonDismiss,
    barrierColor: const Color(0x80000000),
    transitionDuration: Duration.zero,
    pageBuilder: (context, _, _) => _ClaudeSettingsGuardDialog(
      guard: target,
      audit: audit,
      onOpenModels: onOpenModels,
    ),
  );
  return restored == true;
}

class _ClaudeSettingsGuardDialog extends StatefulWidget {
  const _ClaudeSettingsGuardDialog({
    required this.guard,
    required this.audit,
    this.onOpenModels,
  });

  final ClaudeSettingsGuard guard;
  final ClaudeSettingsAudit audit;
  final VoidCallback? onOpenModels;

  @override
  State<_ClaudeSettingsGuardDialog> createState() =>
      _ClaudeSettingsGuardDialogState();
}

class _ClaudeSettingsGuardDialogState
    extends State<_ClaudeSettingsGuardDialog> {
  bool _restoring = false;
  String? _error;

  Future<void> _restore() async {
    if (_restoring) return;
    setState(() {
      _restoring = true;
      _error = null;
    });
    try {
      await widget.guard.restoreDefaults();
      if (mounted) Navigator.pop(context, true);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _restoring = false;
        _error = '$error';
      });
    }
  }

  Future<void> _ignore() async {
    if (_restoring) return;
    await widget.guard.dismiss();
    if (mounted) Navigator.pop(context, false);
  }

  void _openModels() {
    if (_restoring) return;
    Navigator.pop(context, false);
    widget.onOpenModels?.call();
  }

  String _kindLabel(
    AppLocalizations l10n,
    ClaudeSettingsOverrideKind kind,
  ) => switch (kind) {
    ClaudeSettingsOverrideKind.gateway => l10n.claudeSettingsGuardKindGateway,
    ClaudeSettingsOverrideKind.model => l10n.claudeSettingsGuardKindModel,
    ClaudeSettingsOverrideKind.behavior => l10n.claudeSettingsGuardKindBehavior,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    final audit = widget.audit;
    final warningColor = colors['editorWarning.foreground'];

    final fileOverrides = audit.fileOverrides;
    final envOverrides = audit.environmentOverrides;

    return ModelDialogFrame(
      title: l10n.claudeSettingsGuardTitle,
      maxWidth: 560,
      actions: [
        if (widget.onOpenModels != null)
          IdeButton(
            label: l10n.claudeSettingsGuardOpenModels,
            secondary: true,
            onPressed: _restoring ? null : _openModels,
          ),
        IdeButton(
          label: l10n.claudeSettingsGuardIgnore,
          secondary: fileOverrides.isNotEmpty,
          onPressed: _restoring ? null : () => unawaited(_ignore()),
        ),
        if (fileOverrides.isNotEmpty)
          IdeButton(
            label: l10n.claudeSettingsGuardRestore,
            spinning: _restoring,
            onPressed: _restoring ? null : () => unawaited(_restore()),
          ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Codicons.warning, size: 16, color: warningColor),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.claudeSettingsGuardLead,
                  style: SettingsText.description,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (fileOverrides.isNotEmpty) ...[
                      if (audit.path.isNotEmpty) ...[
                        _sourceHeader(context, audit.path, mono: true),
                        const SizedBox(height: 8),
                      ],
                      _overrideList(context, l10n, fileOverrides),
                    ],
                    if (fileOverrides.isNotEmpty && envOverrides.isNotEmpty)
                      const SizedBox(height: 12),
                    if (envOverrides.isNotEmpty) ...[
                      _sourceHeader(context, l10n.claudeSettingsGuardEnvTitle),
                      const SizedBox(height: 8),
                      _overrideList(context, l10n, envOverrides),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            audit.suspectedSource != null
                ? l10n.claudeSettingsGuardSourceNote(audit.suspectedSource!)
                : l10n.claudeSettingsGuardGuidance,
            style: SettingsText.description.copyWith(
              color: SettingsColors.textPrimary,
            ),
          ),
          if (fileOverrides.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              l10n.claudeSettingsGuardBackupNote,
              style: SettingsText.description.copyWith(
                fontSize: 11.5,
                color: SettingsColors.textTertiary,
              ),
            ),
          ],
          if (envOverrides.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              l10n.claudeSettingsGuardEnvNote,
              style: SettingsText.description.copyWith(
                fontSize: 11.5,
                color: SettingsColors.textTertiary,
              ),
            ),
          ],
          if (_error case final error?) ...[
            const SizedBox(height: 10),
            Text(
              l10n.claudeSettingsGuardRestoreFailed(error),
              style: SettingsText.description.copyWith(
                color: colors['errorForeground'],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _sourceHeader(
    BuildContext context,
    String text, {
    bool mono = false,
  }) => OpticalHoverRim.card(
    borderRadius: BorderRadius.circular(6),
    frosted: true,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    fallbackDecoration: BoxDecoration(
      color: SettingsColors.card,
      borderRadius: BorderRadius.circular(6),
      border: ThemeSurfaceStyle.subtleOutlineBorder(
        context,
        fallback: SettingsColors.stroke,
      ),
    ),
    child: SelectableText(
      text,
      maxLines: 1,
      style: (mono ? SettingsText.path : SettingsText.description).copyWith(
        fontSize: 11.5,
        color: SettingsColors.textSecondary,
      ),
    ),
  );

  Widget _overrideList(
    BuildContext context,
    AppLocalizations l10n,
    List<ClaudeSettingsOverride> overrides,
  ) => OpticalHoverRim.card(
    borderRadius: BorderRadius.circular(8),
    frosted: true,
    showInnerTopHighlight: true,
    padding: const EdgeInsets.symmetric(vertical: 4),
    fallbackDecoration: BoxDecoration(
      color: SettingsColors.card,
      borderRadius: BorderRadius.circular(8),
      border: ThemeSurfaceStyle.subtleOutlineBorder(
        context,
        fallback: SettingsColors.stroke,
      ),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, item) in overrides.indexed) ...[
          if (i > 0)
            Divider(
              height: 1,
              thickness: 1,
              color:
                  ThemeSurfaceStyle.current?.cardHeaderDividerColor ??
                  SettingsColors.divider,
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.displayKey,
                        style: TextStyle(
                          fontFamily: AppFonts.mono,
                          fontFamilyFallback: AppFonts.monoFallbacks,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: SettingsColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        item.preview,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: AppFonts.mono,
                          fontFamilyFallback: AppFonts.monoFallbacks,
                          fontSize: 11,
                          color: SettingsColors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: SettingsColors.hover,
                    borderRadius: BorderRadius.circular(4),
                    border: ThemeSurfaceStyle.subtleOutlineBorder(
                      context,
                      fallback: SettingsColors.stroke,
                    ),
                  ),
                  child: Text(
                    _kindLabel(l10n, item.kind),
                    style: TextStyle(
                      fontSize: 10.5,
                      color: SettingsColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    ),
  );
}
