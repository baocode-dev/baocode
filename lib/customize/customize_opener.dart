import 'package:flutter/widgets.dart';

import 'customizations.dart';

/// Opens the Customize view on [kind], optionally focusing [pluginId].
typedef CustomizeOpenCallback = void Function(
  CustomizationKind kind, {
  String? pluginId,
});

/// Opens the Customize view for widgets beneath it (e.g. the model picker's
/// plugin management actions): the window's workbench.
class CustomizeOpener extends InheritedWidget {
  const CustomizeOpener({super.key, required this.open, required super.child});

  final CustomizeOpenCallback open;

  static CustomizeOpenCallback? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<CustomizeOpener>()?.open;

  // Read when used, not built with.
  @override
  bool updateShouldNotify(CustomizeOpener oldWidget) => false;
}
