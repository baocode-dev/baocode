import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// The chat input's bubble, with an accent border while editing.
class ComposerSurface extends StatelessWidget {
  const ComposerSurface({
    super.key,
    required this.focused,
    required this.child,
  });

  final bool focused;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: const Duration(milliseconds: 150),
    decoration: BoxDecoration(
      color: AppColors.bubbleFill,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: AppColors.bubbleBorder(focused: focused)),
    ),
    child: child,
  );
}
