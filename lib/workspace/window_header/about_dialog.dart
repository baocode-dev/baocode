import 'package:flutter/material.dart';

import '../../chat/panels/interaction_panel.dart';
import '../../ide/ide_modal.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../update/version.dart';

/// The app's icon, as the Dock and the taskbar show it.
const aboutIconAsset = 'assets/branding/app_icon.png';

/// Help → About: what the app is, and which build this is.
Future<void> showAboutBaoCode(BuildContext context) => showIdeModal<void>(
  context,
  builder: (context) => const _AboutBaoCodeDialog(),
);

class _AboutBaoCodeDialog extends StatelessWidget {
  const _AboutBaoCodeDialog();

  @override
  Widget build(BuildContext context) {
    return IdeModal(
      maxWidth: 380,
      bodyPadding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Image.asset(
                aboutIconAsset,
                width: 28,
                height: 28,
                filterQuality: FilterQuality.medium,
              ),
              const SizedBox(width: 10),
              Text(
                'BaoCode',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                currentAppVersion.marketing,
                style: TextStyle(
                  color: AppColors.textFaint,
                  fontSize: 12,
                  fontFamily: AppFonts.mono,
                  fontFamilyFallback: AppFonts.monoFallbacks,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            context.l10n.aboutDescription,
            style: TextStyle(
              color: AppColors.textMuted,
              fontSize: 12,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 18),
          Align(
            alignment: Alignment.centerRight,
            child: PanelButton(
              label: context.l10n.commonClose,
              primary: true,
              onTap: () => Navigator.of(context).pop(),
            ),
          ),
        ],
      ),
    );
  }
}
