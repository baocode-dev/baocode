import 'dart:async';

import '../bots/bots.dart';
import '../customize/customization_store.dart';
import '../notifications/attention_host.dart';
import '../update/version.dart';
import '../workspace/workspace.dart';
import 'desktop_v3_runtime.dart';
import 'link_host.dart';
import 'link_platform_io.dart';

void attachDesktopV3Runtime({
  required Workspace workspace,
  required LinkHost linkHost,
  CustomizationStore? customizations,
  Bots? bots,
}) {
  final platform = linkHost.platform;
  if (platform is! IoLinkPlatform) return;
  final runtime = DesktopV3Runtime(
    workspace: workspace,
    linkHost: linkHost,
    customizations: customizations,
    bots: bots,
    policyDiskStore: MeshPolicyDiskStore(MeshPolicyDiskStore.defaultPath()),
    appVersion: appVersionString,
  );
  linkHost.meshSettings = runtime;
  platform.onIrohNodeBound = (identity, node) {
    if (runtime.isDisposed) return;
    runtime.attachLinkNode(identity, node);
  };
  platform.onIrohNodeClosed = (node) => unawaited(runtime.detachLinkNode(node));
  runtime.bindAttentionHost(ChannelAttentionHost.instance);
  unawaited(runtime.initialize());
}
