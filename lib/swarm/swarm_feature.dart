import 'dart:async';

import 'package:path/path.dart' as p;

import '../chat/panels/chat_dock_panels.dart';
import '../chat/side_panel/side_panel_pages.dart';
import '../feature_plugins.dart';
import '../kernel/claude_code/claude_launch_additions.dart';
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../l10n/l10n.dart';
import '../models/magpie_stub.dart'
    if (dart.library.io) '../models/magpie_io.dart'
    as magpie;
import '../platform/data_dir.dart';
import '../theme/codicons.dart';
import '../workspace/workspace.dart';
import 'swarm_files.dart';
import 'swarm_launch_card.dart';
import 'swarm_panel.dart';
import 'swarm_policy.dart';
import 'swarm_runtime.dart';
import 'swarm_texts.dart';
import 'swarm_tools.dart';

/// Swarms as one of the Plugins page's Features (docs/swarm-plugin.md): on,
/// `/swarm` for the conversations started from then on, their tools and a
/// page of each conversation's side panel; off, none of the three, those at
/// work stopped and all they said kept. Off until the user turns it on, as
/// it costs them. Its texts and limits are the plugins catalog's
/// ([plugins]), where it has them.
FeaturePlugin swarmFeature(
  Workspace workspace, {
  KernelPluginManager? plugins,
  SwarmFiles? files,
}) => FeaturePlugin(
  id: SwarmRuntime.feature,
  icon: Codicons.organization,
  label: (context) => context.l10n.swarmTitle,
  description: (context) => context.l10n.swarmFeatureHint,
  builtIn: false,
  start: () {
    final kept =
        files ?? SwarmFiles(p.join(DataDirectory.current.stateDir, 'swarm'));
    SwarmPolicy policy() => SwarmPolicy.of(
      plugins?.listings
          .where(
            (entry) =>
                entry.type == CatalogEntryType.feature &&
                entry.id == SwarmRuntime.feature,
          )
          .firstOrNull
          ?.feature,
    );
    final runtime = SwarmRuntime(
      workspace,
      files: kept,
      policy: policy,
      groups: magpie.readMagpieGroups,
      confirmBeforeLaunch: true,
    );
    SwarmTools.register(runtime);
    SidePanelPages.register(_page(runtime));
    ChatDockPanels.register(
      ChatDockPanel(
        id: SwarmRuntime.feature,
        changes: runtime,
        build: (_, session) => switch (runtime.draftOf(session.sessionId)) {
          (final swarm, _) => SwarmLaunchCard(
            runtime: runtime,
            swarm: swarm,
            compact: true,
            dismissible: true,
          ),
          null => null,
        },
      ),
    );

    String? written;
    String? folder;
    Future<void> writeSkill() async {
      final text = SwarmTexts.skill(policy().coordinator);
      if (text == written) return;
      written = text;
      folder = await kept.writeSkill(text);
    }

    void follow() => unawaited(writeSkill());
    plugins?.addListener(follow);
    follow();
    ClaudeLaunchAdditions.register(
      SwarmRuntime.feature,
      () => folder == null ? null : ClaudeLaunchAddition(skills: folder),
    );
    unawaited(runtime.start());
    return () {
      plugins?.removeListener(follow);
      ClaudeLaunchAdditions.unregister(SwarmRuntime.feature);
      ChatDockPanels.unregister(SwarmRuntime.feature);
      SidePanelPages.unregister(SwarmRuntime.feature);
      SwarmTools.unregister();
      runtime.dispose();
    };
  },
);

SidePanelPage _page(SwarmRuntime runtime) => SidePanelPage(
  id: SwarmRuntime.feature,
  icon: Codicons.organization,
  label: (context) => context.l10n.swarmTitle,
  offeredFor: (session) => switch (session.kernelContext.cwd) {
    final cwd? => runtime.runsIn(cwd),
    null => false,
  },
  count: (session) => switch (runtime.memberOf(session.sessionId)) {
    (final swarm, _) => switch (swarm.board.liveWorkers
        .where((member) => !member.asleep)
        .length) {
      final working when working > 0 => working,
      _ => switch (swarm.draft) {
        final draft? when !draft.launched => draft.activeWorkers.length,
        _ => 0,
      },
    },
    null => 0,
  },
  changes: runtime,
  build: (_, host) => SwarmPanel(runtime: runtime, host: host),
);
