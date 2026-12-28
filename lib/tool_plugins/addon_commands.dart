import 'package:flutter/material.dart';

import '../kernel/kernel_types.dart';

/// A catalog add-on with a session level and explicitly invoked text skills.
/// No script or command line is loaded from a skill.
class AddonCommands {
  AddonCommands._(
    this.id,
    this.agents,
    this.levels,
    this.initial,
    this.projectMap,
    this.stop,
    this.unsupported,
    this.skills,
  );

  final String id;
  final Set<String> agents;
  final List<String> levels;
  final String initial;
  final bool projectMap;
  final Set<String> stop;
  final Map<String, String> unsupported;
  final Map<String, ({String description, String body})> skills;

  static final _word = RegExp(r'^[a-z][a-z0-9-]{0,62}$');

  static AddonCommands? parse(
    String id,
    Set<String> agents,
    Map<String, Object?>? addon,
  ) {
    if (addon case {
      'mode': {
        'levels': final List levels,
        'default': final String initial,
        'stop': final List stop,
      },
      'commands': final Map commands,
    }) {
      if (!_word.hasMatch(id) ||
          initial == 'off' ||
          !levels.contains(initial) ||
          !levels.contains('off') ||
          levels.any((v) => v is! String || !_word.hasMatch(v)) ||
          !commands.containsKey(id)) {
        return null;
      }
      final skills = <String, ({String description, String body})>{};
      for (final MapEntry(:key, :value) in commands.entries) {
        if (key is! String ||
            !_word.hasMatch(key) ||
            (key != id && !key.startsWith('$id-'))) {
          return null;
        }
        if (value case {
          'description': final String description,
          'body': final String body,
        }) {
          if (body.trim().isEmpty) return null;
          final include = value['include'];
          final extra = include == null ? null : commands[include];
          if (include != null &&
              (extra is! Map || extra['body'] is! String || include == key)) {
            return null;
          }
          skills[key] = (
            description: description,
            body: extra == null ? body : '$body\n\n$include\n${extra['body']}',
          );
        } else {
          return null;
        }
      }
      final mode = addon['mode'] as Map;
      return AddonCommands._(
        id,
        agents,
        levels.cast<String>(),
        initial,
        mode['projectMap'] == true,
        stop.whereType<String>().map((s) => s.toLowerCase()).toSet(),
        {
          if (mode['unsupported'] case final Map hints)
            for (final MapEntry(:key, :value) in hints.entries)
              if (key is String && value is String) key: value,
        },
        skills,
      );
    }
    return null;
  }

  String get instructions =>
      'Use the current $id level in DioCode reminders. When off, ignore these rules.\n\n${skills[id]!.body}';

  static final enabled = <String, AddonCommands>{};
  static String? Function(String key)? readDefault;
  static void Function(String key, String value)? saveDefault;
  String get _key => 'addons.$id.defaultMode';
  String get _default {
    final saved = readDefault?.call(_key);
    return levels.contains(saved) ? saved! : initial;
  }

  static Iterable<KernelCommand> commands(
    String agent,
    Set<String> native,
  ) sync* {
    final seen = {...native};
    for (final addon in enabled.values) {
      if (!addon.agents.contains(agent)) continue;
      for (final MapEntry(:key, :value) in addon.skills.entries) {
        if (!native.contains('${addon.id}:$key') && seen.add(key)) {
          yield KernelCommand(
            key,
            value.description,
            Icons.auto_awesome_outlined,
            argumentHint: key == addon.id
                ? '[default] [${addon.levels.join('|')}]'
                : '',
          );
        }
      }
    }
  }
}

/// Kept by one conversation, including when the user switches kernels.
class AddonSession {
  final _levels = <String, String>{
    for (final addon in AddonCommands.enabled.values) addon.id: addon._default,
  };
  bool wantsMap(String agent, Set<String> native) =>
      AddonCommands.enabled.values.any(
        (addon) =>
            addon.projectMap &&
            addon.agents.contains(agent) &&
            !native.contains(addon.id) &&
            !native.contains('${addon.id}:${addon.id}') &&
            (_levels[addon.id] ?? addon._default) != 'off',
      );

  static final _command = RegExp(
    r'^[/@$](?:([a-z][a-z0-9-]+):)?([a-z][a-z0-9-]*)(?:\s+([\s\S]*))?$',
    caseSensitive: false,
  );

  ({String text, String? note}) expand(
    String text,
    String agent,
    Set<String> native,
  ) {
    final input = text.trim();
    final match = _command.firstMatch(input);
    final notes = <String>[];
    var handled = false;
    for (final addon in AddonCommands.enabled.values) {
      final id = addon.id;
      if (!addon.agents.contains(agent)) continue;
      final nativeMode = native.contains(id) || native.contains('$id:$id');
      final stop = addon.stop.contains(input.toLowerCase());
      final name = stop ? id : match?[2]?.toLowerCase();
      final skill =
          native.contains(name) ||
              native.contains('$id:$name') ||
              (match?[1] != null && match?[1]?.toLowerCase() != id)
          ? null
          : addon.skills[name];
      var level = _levels.putIfAbsent(id, () => addon._default);
      if (!addon.levels.contains(level)) level = _levels[id] = addon._default;
      if (skill != null && !handled) {
        handled = true;
        if (name == id) {
          final args = stop ? 'off' : (match?[3] ?? '').toLowerCase().trim();
          final words = args.split(RegExp(r'\s+'));
          if (words.length == 2 &&
              words.first == 'default' &&
              addon.levels.contains(words.last)) {
            AddonCommands.saveDefault?.call(addon._key, words.last);
            notes.add(
              'Default for new conversations set to ${words.last}. Current level unchanged.',
            );
          } else if (args.isEmpty || addon.levels.contains(args)) {
            if (args.isNotEmpty) {
              level = args;
            } else if (level == 'off') {
              level = addon._default == 'off' ? addon.initial : addon._default;
            }
            _levels[id] = level;
            notes.add('Confirm the current level in one line.');
          } else {
            notes.add(
              addon.unsupported[words.first] ??
                  'Explain /$id [default] ${addon.levels.join('|')}. Do not change anything.',
            );
          }
        } else {
          notes.add(
            'One-shot skill /$name. Follow these instructions for this request only.\n${skill.body}',
          );
        }
      }
      if (!nativeMode && (level != addon.initial || skill != null)) {
        notes.insert(
          0,
          level == 'off'
              ? '${id.toUpperCase()} MODE OFF. Ignore its rules except explicitly requested one-shot skills.'
              : '${id.toUpperCase()} MODE ACTIVE — level: $level',
        );
      }
    }
    return (
      // A leading slash would trigger the CLI's own command lookup.
      text: handled && match != null ? 'DioCode command $input' : text,
      note: notes.isEmpty
          ? null
          : '<system-reminder>\n${notes.join('\n\n')}\n</system-reminder>',
    );
  }
}
