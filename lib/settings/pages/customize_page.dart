import 'package:flutter/material.dart';

import '../../customize/customization_store.dart';
import '../../customize/customizations.dart';
import '../../customize/customize_view.dart';
import '../../plugins/plugin_models.dart';
import '../../workspace/workspace.dart';

/// Unified Plugins & agent extensions page in Settings: built-in and installed
/// runtime plugins, official plugin catalog, skills, MCP servers, subagents,
/// rules, memory, commands, and hooks.
class CustomizeSettingsPage extends StatelessWidget {
  const CustomizeSettingsPage({
    super.key,
    required this.customizations,
    this.workspace,
    this.plugins,
  });

  /// File-backed customizations (skills, MCPs, rules…); none on the web.
  final CustomizationStore? customizations;

  /// The projects whose extensions show beside the user's.
  final Workspace? workspace;

  /// Optional runtime plugin controller override (for tests).
  final PluginController? plugins;

  @override
  Widget build(BuildContext context) {
    final store = customizations ?? CustomizationStore();
    final projects = workspace?.projects ?? const <Project>[];
    return CustomizeView(
      store: store,
      plugins: plugins,
      projects: projects,
      project: projects.firstOrNull,
      showTitleBar: false,
      kind: CustomizationKind.plugins,
      onClose: () {},
    );
  }
}
