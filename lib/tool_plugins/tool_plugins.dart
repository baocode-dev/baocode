import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../feature_plugins.dart';
import '../kernel/claude_code/claude_launch_additions.dart';
import '../kernel/claude_code/claude_settings_guard_stub.dart'
    if (dart.library.io) '../kernel/claude_code/claude_settings_guard_io.dart'
    show readClaudeSettingsFile;
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../l10n/l10n.dart';
import 'addon_commands.dart';
import 'tool_runtime.dart';
import 'tool_spec.dart';

// The remote protocol only permits the proxy's native pre-command hook.
bool _hasCommandHook(ToolSpec spec) => switch (spec.hooks['PreToolUse']) {
  [{'matcher': 'Bash', 'hooks': [{'command': final String command}]}] =>
    spec.hooks.length == 1 && command == '${spec.binary} hook claude',
  _ => false,
};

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
      if (entry.tool?['remote'] == 'rewrite' &&
          entry.id == spec.binary &&
          spec.repository.endsWith('/${entry.id}') &&
          _hasCommandHook(spec)) {
        ToolPlugins.remoteTools[entry.id] = spec;
      }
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
        ToolPlugins.remoteTools.remove(entry.id);
        timer.cancel();
        runtime.cancel();
        ClaudeLaunchAdditions.unregister(entry.id);
      };
    },
  );
}

/// What an add-on's entry in the catalog says: a plugin of an agent's own,
/// which that agent loads from its repository on GitHub ([source]); or words
/// that each of [agents] is told ([instructions]).
typedef _Addon = ({
  Set<String> agents,
  String? source,
  String? instructions,
  AddonCommands? commands,
});

/// An add-on the plugins catalog lists ([entry], a [CatalogEntryType.addon])
/// as one of the Plugins page's Features. Off until the user turns it on: it
/// changes what agents do, and a [source] is downloaded and run. On, the
/// Claude Code sessions started on this machine are told [instructions], but
/// for a user whose own settings ([claudeSettings]) run it already; the other
/// agents are told by [ToolPlugins].
FeaturePlugin _addonFeature(
  CatalogEntry entry,
  _Addon addon,
  Future<String?> Function() claudeSettings, {
  Widget Function(double size, Color color)? iconBuilder,
}) {
  String locale(BuildContext context) =>
      Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
  return FeaturePlugin(
    id: entry.id,
    icon: Icons.extension_rounded,
    iconBuilder: iconBuilder,
    builtIn: false,
    activationSource: addon.source?.toLowerCase(),
    label: (context) => entry.labelFor(locale(context)),
    description: (context) => entry.descriptionFor(locale(context)),
    start: () {
      final text = addon.instructions;
      if (addon.commands case final commands?) {
        AddonCommands.enabled[entry.id] = commands;
      }
      if (text == null || !addon.agents.contains('claude-code')) {
        return () => AddonCommands.enabled.remove(entry.id);
      }
      var own = false;
      Future<void> look() async =>
          own = claudeRuns(entry.id, await claudeSettings());
      unawaited(look());
      ClaudeLaunchAdditions.register(entry.id, () {
        // For the next session: put there, or taken out, since.
        unawaited(look());
        return own ? null : ClaudeLaunchAddition(instructions: text);
      });
      return () {
        AddonCommands.enabled.remove(entry.id);
        ClaudeLaunchAdditions.unregister(entry.id);
      };
    },
  );
}

/// Whether Claude Code's own [settings] run the plugin [id]: one installed
/// from a marketplace, or whose hooks another manager wrote into them.
bool claudeRuns(String id, String? settings) {
  final Object? json;
  try {
    json = jsonDecode(settings ?? '');
  } on FormatException {
    return false;
  }
  if (json is! Map) return false;
  final enabled = json['enabledPlugins'];
  if (enabled is Map &&
      enabled.entries.any(
        (plugin) => '${plugin.key}'.startsWith('$id@') && plugin.value == true,
      )) {
    return true;
  }
  if (json['hooks'] case {'PreToolUse': final List groups}) {
    for (final group in groups.whereType<Map>()) {
      if (group['hooks'] case final List hooks) {
        if (hooks.whereType<Map>().any(
          (hook) => hook['command'] == '$id hook claude',
        )) {
          return true;
        }
      }
    }
  }
  return RegExp('[/\\\\]plugins[/\\\\]+${RegExp.escape(id)}(?![\\w-])')
      .hasMatch(jsonEncode(json['hooks']));
}

/// Keeps the [FeaturePlugins] the tools and the add-ons the catalog of
/// [manager] lists, as it is loaded and downloaded again: one that came is
/// registered, one that changed takes its place, one that went is forgotten.
/// Nothing here names one: what they are is the catalog's to say.
class ToolPlugins {
  /// A host uses its own installed copy, independent of desktop downloads.
  static final remoteTools = <String, ToolSpec>{};

  ToolPlugins(
    this.manager, {
    ToolRuntime Function(String, ToolSpec)? runtime,
    Future<String?> Function()? claudeSettings,
  }) : _runtime = runtime ?? ToolRuntime.of,
       _claudeSettings =
           claudeSettings ??
           (() async => (await readClaudeSettingsFile())?.text) {
    manager.addListener(sync);
    FeaturePlugins.changes.addListener(_tellAgents);
    sync();
  }

  final KernelPluginManager manager;
  final ToolRuntime Function(String id, ToolSpec spec) _runtime;
  final Future<String?> Function() _claudeSettings;

  /// Each one registered, by id, as the catalog had it then.
  final Map<String, String> _registered = {};

  /// The add-ons and the tools among them.
  final Map<String, _Addon> _addons = {};
  final Map<String, ({ToolSpec spec, ToolRuntime runtime})> _tools = {};

  static final _repository = RegExp(
    r'^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$',
  );

  static _Addon? _addonOf(CatalogEntry entry) {
    switch (entry.addon) {
      case {'kernel': final String kernel, 'source': final String source}
          when _repository.hasMatch(source):
        return (
          agents: {kernel},
          source: source,
          instructions: null,
          commands: null,
        );
      case {'agents': final List agents, 'instructions': final String text}
          when text.trim().isNotEmpty:
        final ids = agents.whereType<String>().toSet();
        final commands = AddonCommands.parse(entry.id, ids, entry.addon);
        return (
          agents: ids,
          source: null,
          instructions: commands?.instructions ?? text.trim(),
          commands: commands,
        );
      default:
        return null;
    }
  }

  void _forget(String id) {
    _addons.remove(id);
    _tools.remove(id)?.runtime.removeListener(_tellAgents);
  }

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
      _forget(entry.id);
      if (spec != null) {
        final runtime = _runtime(entry.id, spec);
        // Once it is downloaded, the agents can have it.
        runtime.addListener(_tellAgents);
        _tools[entry.id] = (spec: spec, runtime: runtime);
        FeaturePlugins.register(
          toolFeature(entry, spec, runtime, iconBuilder: icon),
        );
      } else {
        _addons[entry.id] = addon!;
        FeaturePlugins.register(
          _addonFeature(entry, addon, _claudeSettings, iconBuilder: icon),
        );
      }
    }
    for (final id in _registered.keys.toSet().difference(listed)) {
      _registered.remove(id);
      _forget(id);
      FeaturePlugins.unregister(id);
    }
    _syncing = false;
    _tellAgents();
  }

  /// Gives each agent here what is on for it, as its plugin's setting
  /// `addons`: an add-on's repository or words, a tool's folder, hooks and
  /// words. Making use of it is the plugin's.
  void _tellAgents() {
    // Until all of the catalog is read, one that is on may not be known yet.
    if (_syncing || !manager.initialized) return;
    for (final record in manager.installed) {
      final on = {
        for (final MapEntry(key: id, value: addon) in _addons.entries)
          if (addon.agents.contains(record.id) && FeaturePlugins.isOn(id))
            id: addon.source ?? {'instructions': addon.instructions},
        for (final MapEntry(key: id, value: tool) in _tools.entries)
          if ((tool.spec.agents[record.id], tool.runtime.folder)
              case (final hooks?, final folder?) when FeaturePlugins.isOn(id))
            id: {
              'path': folder,
              'hooks': hooks,
              'instructions': ?tool.spec.instructions,
            },
      };
      final told = manager.configOf(record.id)['addons'];
      if (jsonEncode(told ?? const <String, Object?>{}) == jsonEncode(on)) {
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
    _registered.keys.toList().forEach(_forget);
    _registered.clear();
  }
}
