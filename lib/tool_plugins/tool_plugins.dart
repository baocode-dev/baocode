import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../feature_plugins.dart';
import '../kernel/claude_code/claude_launch_additions.dart';
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../l10n/l10n.dart';
import 'tool_runtime.dart';
import 'tool_spec.dart';

/// A tool the plugins catalog lists ([entry], a [CatalogEntryType.tool]) as
/// one of the Plugins page's Features: on, the Claude Code sessions started
/// on this machine find the [runtime]'s executable first on their `PATH`,
/// run [spec]'s hooks and are told [spec]'s instructions, and the tool
/// follows its upstream's releases; off, they start as they are and nothing
/// is said. Off until the user turns it on: it downloads and runs a program.
/// The user's own copy of the tool, if they set one up, is not touched.
FeaturePlugin toolFeature(
  CatalogEntry entry,
  ToolSpec spec,
  ToolRuntime runtime, {
  Widget Function(double size, Color color)? iconBuilder,
}) {
  String locale(BuildContext context) =>
      Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
  return FeaturePlugin(
    id: entry.id,
    icon: Icons.terminal_rounded,
    iconBuilder: iconBuilder,
    builtIn: false,
    activationSource: '${spec.repository}|${spec.binary}',
    label: (context) => entry.labelFor(locale(context)),
    description: (context) {
      final l10n = context.l10n;
      final name = entry.labelFor(locale(context));
      final hint = entry.descriptionFor(locale(context));
      return switch (runtime.version) {
        final version? => 'v$version · $hint',
        null when runtime.downloading => l10n.toolPluginDownloading(name),
        null when runtime.error != null => l10n.toolPluginFailed(name),
        null => hint,
      };
    },
    changes: runtime,
    start: () {
      ClaudeLaunchAdditions.register(
        entry.id,
        () => switch (runtime.folder) {
          final folder? => ClaudeLaunchAddition(
            path: folder,
            hooks: spec.hooks,
            instructions: spec.instructions,
          ),
          // None kept yet: a hook without it would fail each command.
          null => null,
        },
      );
      unawaited(runtime.follow());
      final timer = Timer.periodic(
        const Duration(hours: 6),
        (_) => unawaited(runtime.follow()),
      );
      return () {
        timer.cancel();
        runtime.cancel();
        ClaudeLaunchAdditions.unregister(entry.id);
      };
    },
  );
}

/// Another agent's own plugin the plugins catalog lists ([entry], a
/// [CatalogEntryType.addon]): on, that agent loads it from its repository
/// ([source]). Off until the user turns it on: the agent downloads and runs
/// it. Nothing of it is here: [ToolPlugins] tells the agent.
FeaturePlugin addonFeature(
  CatalogEntry entry,
  String source, {
  Widget Function(double size, Color color)? iconBuilder,
}) {
  String locale(BuildContext context) =>
      Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
  return FeaturePlugin(
    id: entry.id,
    icon: Icons.extension_rounded,
    iconBuilder: iconBuilder,
    builtIn: false,
    activationSource: source.toLowerCase(),
    label: (context) => entry.labelFor(locale(context)),
    description: (context) => entry.descriptionFor(locale(context)),
    start: () => () {},
  );
}

/// Whose add-on an entry of the catalog is, and its repository on GitHub.
typedef _Addon = ({String kernel, String source});

/// Keeps the [FeaturePlugins] the tools and the add-ons the catalog of
/// [manager] lists, as it is loaded and downloaded again: one that came is
/// registered, one that changed takes its place, one that went is forgotten.
/// Nothing here names one: what they are is the catalog's to say.
class ToolPlugins {
  ToolPlugins(this.manager, {ToolRuntime Function(String, ToolSpec)? runtime})
    : _runtime = runtime ?? ToolRuntime.of {
    manager.addListener(sync);
    FeaturePlugins.changes.addListener(_tellAgents);
    sync();
  }

  final KernelPluginManager manager;
  final ToolRuntime Function(String id, ToolSpec spec) _runtime;

  /// Each one registered, by id, as the catalog had it then.
  final Map<String, String> _registered = {};

  /// The add-ons among them.
  final Map<String, _Addon> _addons = {};

  static final _repository = RegExp(
    r'^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$',
  );

  static _Addon? _addonOf(CatalogEntry entry) => switch (entry.addon) {
    {'kernel': final String kernel, 'source': final String source}
        when _repository.hasMatch(source) =>
      (kernel: kernel, source: source),
    _ => null,
  };

  bool _syncing = false;

  void sync() {
    _syncing = true;
    final listed = <String>{};
    for (final entry in manager.listings) {
      if (entry.type != CatalogEntryType.tool &&
          entry.type != CatalogEntryType.addon) {
        continue;
      }
      final spec = ToolSpec.parse(entry.tool);
      final addon = _addonOf(entry);
      if (spec == null && addon == null) {
        debugPrint('The catalog\'s ${entry.id} is not one: not offered');
        continue;
      }
      // An id a part of the app has stays that part's.
      if (!_registered.containsKey(entry.id) &&
          FeaturePlugins.all.any((plugin) => plugin.id == entry.id)) {
        continue;
      }
      // Only the first valid definition owns the tool and its timer.
      if (!listed.add(entry.id)) continue;
      // The icon too: its file is there only once it was downloaded.
      final icon = manager.catalogIconOf(entry);
      final seen = '${jsonEncode(entry.toJson())}${icon != null}';
      if (_registered[entry.id] == seen) continue;
      _registered[entry.id] = seen;
      _addons.remove(entry.id);
      if (addon != null) _addons[entry.id] = addon;
      FeaturePlugins.register(
        spec != null
            ? toolFeature(
                entry,
                spec,
                _runtime(entry.id, spec),
                iconBuilder: icon,
              )
            : addonFeature(entry, addon!.source, iconBuilder: icon),
      );
    }
    for (final id in _registered.keys.toSet().difference(listed)) {
      _registered.remove(id);
      _addons.remove(id);
      FeaturePlugins.unregister(id);
    }
    _syncing = false;
    _tellAgents();
  }

  /// Gives each agent here its add-ons that are on, as its plugin's setting
  /// `addons` (id to repository): loading them is the plugin's.
  void _tellAgents() {
    // Until all of the catalog is read, one that is on may not be known yet.
    if (_syncing || !manager.initialized) return;
    for (final record in manager.installed) {
      final on = {
        for (final MapEntry(key: id, value: addon) in _addons.entries)
          if (addon.kernel == record.id && FeaturePlugins.isOn(id))
            id: addon.source,
      };
      final told = manager.configOf(record.id)['addons'];
      if (mapEquals(
        told is Map ? told.cast<String, Object?>() : const {},
        on,
      )) {
        continue;
      }
      unawaited(
        manager.updateConfig(record.id, {'addons': on.isEmpty ? null : on}),
      );
    }
  }

  void dispose() {
    manager.removeListener(sync);
    FeaturePlugins.changes.removeListener(_tellAgents);
    for (final id in _registered.keys.toList()) {
      FeaturePlugins.unregister(id);
    }
    _registered.clear();
    _addons.clear();
  }
}
