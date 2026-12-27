import 'package:flutter/foundation.dart';

import 'claude_code_transport.dart' show ClaudeLaunch;

/// What a feature adds to each Claude Code session started on this machine
/// (not to one on another machine, which has none of its files).
@immutable
class ClaudeLaunchAddition {
  const ClaudeLaunchAddition({
    this.path,
    this.hooks = const {},
    this.instructions,
    this.skills,
  });

  /// A folder put first on the session's `PATH`: what is in it is found
  /// before the user's own of that name.
  final String? path;

  /// Hooks as Claude Code's settings have them (each event's matchers), run
  /// beside the user's own.
  final Map<String, List<Map<String, Object?>>> hooks;

  /// What the agent is told, after the session's own instructions.
  final String? instructions;

  /// A folder whose `.claude/skills` the session has too: the feature's own,
  /// so that none is written among the user's.
  final String? skills;
}

/// The [ClaudeLaunchAddition]s of what registered one, each asked for as a
/// session starts. What has one registers it, and nothing here names it.
final class ClaudeLaunchAdditions {
  static final Map<String, ClaudeLaunchAddition? Function()> _of = {};

  /// [of] is asked at each start: null for nothing to add just then.
  static void register(String id, ClaudeLaunchAddition? Function() of) =>
      _of[id] = of;

  static void unregister(String id) => _of.remove(id);

  // Hooks, instructions and PATH must agree even if a download finishes
  // or a tool is switched off while we await the settings and prompt files.
  ClaudeLaunchAdditions.snapshot()
    : _all = _of.values.map((of) => of()).nonNulls.toList(growable: false);

  final List<ClaudeLaunchAddition> _all;

  /// [settings] (a launch's flag settings) with the hooks added to them;
  /// null when there are none to add.
  Map<String, Object?>? settings(Map<String, Object?> settings) {
    final additions = _all.where((addition) => addition.hooks.isNotEmpty);
    if (additions.isEmpty) return null;
    final hooks = <String, List<Object?>>{};
    void add(Object? event, Object? matchers) {
      if (event is String && matchers is List) {
        (hooks[event] ??= []).addAll(matchers);
      }
    }

    if (settings['hooks'] case final Map<Object?, Object?> own) {
      own.forEach(add);
    }
    for (final addition in additions) {
      addition.hooks.forEach(add);
    }
    return {...settings, 'hooks': hooks};
  }

  /// [launch] with what the features tell the agent after its own
  /// instructions, and their skills; [launch] itself when they have neither,
  /// or its prompt is all its own.
  ClaudeLaunch told(ClaudeLaunch launch) {
    final notes = [for (final addition in _all) ?addition.instructions];
    // shortcut: one folder, the first's; a list once two features have skills.
    final skills = [for (final addition in _all) ?addition.skills].firstOrNull;
    if (notes.isEmpty && skills == null || launch.ownPrompt) return launch;
    return launch.copyWith(
      skillsDirectory: skills,
      instructions: notes.isEmpty
          ? null
          : [
              if (launch.instructions case final own? when own.isNotEmpty) own,
              ...notes,
            ].join('\n\n'),
    );
  }

  /// The `PATH` of a session started with [environment], the folders first;
  /// nothing when there are none.
  Map<String, String> environment(
    Map<String, String> environment, {
    required bool windows,
  }) {
    final folders = [for (final addition in _all) ?addition.path];
    if (folders.isEmpty) return const {};
    // Windows names it `Path`.
    final name = environment.keys.firstWhere(
      (key) => key.toUpperCase() == 'PATH',
      orElse: () => 'PATH',
    );
    return {
      name: [...folders, ?environment[name]].join(windows ? ';' : ':'),
    };
  }
}
