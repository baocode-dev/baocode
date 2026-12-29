import 'package:flutter/material.dart';

import '../../customize/customization_store.dart';
import '../../customize/customizations.dart';
import '../../customize/customize_view.dart';
import '../../workspace/workspace.dart';

/// Claude Code's customizations, as a settings page: skills, subagents,
/// commands and rules edited in place, the other files (MCP servers, hooks,
/// plugins) shown and edited whole. The same view as Customize beside the
/// chat (⌘⇧K, or the sidebar's), reached here from the settings' search too.
class CustomizeSettingsPage extends StatelessWidget {
  const CustomizeSettingsPage({
    super.key,
    required this.customizations,
    this.workspace,
    this.kind = CustomizationKind.skills,
    this.pluginId,
  });

  /// Claude Code's customizations; none where there are no files (the web).
  final CustomizationStore? customizations;

  /// The projects whose customizations show beside the user's.
  final Workspace? workspace;

  /// Initial category selected in [CustomizeView].
  final CustomizationKind kind;

  /// Optional plugin id to pre-select when [kind] is
  /// [CustomizationKind.plugins].
  final String? pluginId;

  /// Signs in to the MCP server [name] on the local conversation shown, as
  /// the `/mcp` panel does: the page to open, if any.
  Future<Uri?> _authenticateMcpServer(String name) async {
    final thread = workspace?.current;
    if (thread == null || thread.project.host != null) return null;
    return thread.session.authenticateMcpServer(name);
  }

  @override
  Widget build(BuildContext context) {
    final store = customizations ?? CustomizationStore();
    final projects = workspace?.projects ?? const <Project>[];
    return CustomizeView(
      store: store,
      projects: projects,
      project: projects.firstOrNull,
      showTitleBar: false,
      kind: kind,
      pluginId: pluginId,
      onClose: () {},
      onSignInMcp: workspace == null ? null : _authenticateMcpServer,
    );
  }
}
