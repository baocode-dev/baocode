import '../bots/bots.dart';
import '../customize/customization_store.dart';
import '../workspace/workspace.dart';
import 'desktop_v3_bootstrap_stub.dart'
    if (dart.library.io) 'desktop_v3_bootstrap_io.dart'
    as impl;
import 'link_host.dart';

/// Attaches the desktop Protocol v3 / `#1130` Mesh runtime to [linkHost] on
/// native platforms (no-op on the web).
void attachDesktopV3Runtime({
  required Workspace workspace,
  required LinkHost linkHost,
  CustomizationStore? customizations,
  Bots? bots,
}) => impl.attachDesktopV3Runtime(
  workspace: workspace,
  linkHost: linkHost,
  customizations: customizations,
  bots: bots,
);
