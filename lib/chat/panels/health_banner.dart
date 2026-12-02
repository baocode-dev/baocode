import 'package:flutter/material.dart';

import '../../kernel/kernel_types.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import 'interaction_panel.dart';
import 'panel_card.dart' show DockAction, DockRadius;

/// Remembers whether a conversation's error details box was opened across
/// conversation switches (resetting when the error detail changes).
final Expando<({String? detail, bool open})> _rememberedHealthDetails = Expando(
  'health banner details',
);

/// Says why the agent's runtime cannot run (not installed, not logged in,
/// crashed), with its last words and a way to try again. With no model to
/// run on, not an error: a model to set up ([onSetUpModel]).
class HealthBanner extends StatefulWidget {
  const HealthBanner({
    super.key,
    required this.health,
    required this.kernelName,
    required this.onRetry,
    this.onSetUpModel,
    this.stateKey,
  });

  final KernelHealth health;
  final String kernelName;
  final VoidCallback onRetry;
  final VoidCallback? onSetUpModel;

  /// Conversation object used to remember details open/closed across switches.
  final Object? stateKey;

  static bool shows(KernelHealth health) =>
      health.status == KernelHealthStatus.failed;

  @override
  State<HealthBanner> createState() => _HealthBannerState();
}

class _HealthBannerState extends State<HealthBanner> {
  bool _details = false;

  void _restoreDetails() {
    final detail = widget.health.detail?.trim();
    final saved = switch (widget.stateKey) {
      final key? => _rememberedHealthDetails[key],
      null => null,
    };
    _details = saved != null && saved.detail == detail && saved.open;
  }

  void _toggleDetails() {
    setState(() {
      _details = !_details;
      if (widget.stateKey case final key?) {
        _rememberedHealthDetails[key] = (
          detail: widget.health.detail?.trim(),
          open: _details,
        );
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _restoreDetails();
  }

  @override
  void didUpdateWidget(HealthBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.stateKey, widget.stateKey) ||
        oldWidget.health.detail?.trim() != widget.health.detail?.trim()) {
      _restoreDetails();
    }
  }

  @override
  Widget build(BuildContext context) {
    final health = widget.health;
    if ((health.noModel, widget.onSetUpModel) case (true, final setUp?)) {
      return _NoModel(onSetUp: setUp, note: health.noModelNote);
    }
    final detail = health.detail?.trim();
    final expanded = _details && detail != null;
    final borderRadius = BorderRadius.circular(DockRadius.interactive);
    return Container(
      decoration: BoxDecoration(
        color: themeColors['inputValidation.errorBackground'],
        borderRadius: borderRadius,
        border: Border.all(color: themeColors['inputValidation.errorBorder']),
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: DockAction.headerRowMinHeight,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 15,
                      color: themeColors['errorForeground'],
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        switch (health.missingFolder) {
                          final folder? => context.l10n.healthFolderGone(
                            folder,
                          ),
                          null =>
                            health.message ??
                                context.l10n.healthStopped(widget.kernelName),
                        },
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: DockAction.fontSize,
                        ),
                      ),
                    ),
                    if (detail != null && detail.isNotEmpty) ...[
                      PanelButton(
                        label: _details
                            ? context.l10n.healthHideDetails
                            : context.l10n.healthDetails,
                        onTap: _toggleDetails,
                      ),
                      const SizedBox(width: 6),
                    ],
                    PanelButton(
                      label: context.l10n.healthRetry,
                      primary: true,
                      onTap: widget.onRetry,
                    ),
                  ],
                ),
              ),
              if (expanded)
                Container(
                  margin: const EdgeInsets.only(top: 8),
                  constraints: const BoxConstraints(maxHeight: 160),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.code,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      detail,
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontFamily: AppFonts.mono,
                        fontFamilyFallback: AppFonts.monoFallbacks,
                        fontSize: 11.5,
                        height: 1.45,
                      ),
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

/// No model to run on yet: a model to set up, in the accent's colors.
class _NoModel extends StatelessWidget {
  const _NoModel({required this.onSetUp, this.note});

  final VoidCallback onSetUp;

  /// Said in place of [AppLocalizations.healthNoModel].
  final String? note;

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accent;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(DockRadius.interactive),
        border: Border.all(color: accent.withValues(alpha: .35)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: DockAction.headerRowMinHeight,
        ),
        child: Row(
          children: [
            Icon(Codicons.sparkle, size: 15, color: accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                note ?? context.l10n.healthNoModel,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: DockAction.fontSize,
                ),
              ),
            ),
            PanelButton(
              label: context.l10n.modelSetUp,
              primary: true,
              onTap: onSetUp,
            ),
          ],
        ),
      ),
    );
  }
}
