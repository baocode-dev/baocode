import 'dart:async';
import 'dart:convert';

import 'package:baocode/chat/panels/plugin_slot_bar.dart';
import 'package:baocode/customize/customization_disk.dart';
import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/customize/plugin_ui_slots.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _MemoryDisk implements CustomizationDisk {
  _MemoryDisk({required this.config, required this.home});

  final String config;
  final String home;
  final Map<String, String> files = {};

  @override
  bool get isLocal => false;

  @override
  p.Context get paths => p.Context(style: p.Style.posix);

  @override
  Future<String> configDir() async => config;

  @override
  Future<String?> homeDir() async => home;

  @override
  Future<String?> read(String path) async => files[paths.normalize(path)];

  @override
  Future<List<({String path, bool directory})>> children(
    String directory,
  ) async => const [];

  @override
  Future<bool?> isDirectory(String path) async =>
      files.containsKey(paths.normalize(path)) ? false : null;

  @override
  Future<void> write(String path, String text) async {
    files[paths.normalize(path)] = text;
  }

  @override
  Future<void> delete(String path) async {
    files.remove(paths.normalize(path));
  }
}

void main() {
  const home = '/home/me';
  const config = '/home/me/.claude';
  const project = '/home/me/app';
  late _MemoryDisk disk;
  late CustomizationStore store;

  setUp(() {
    disk = _MemoryDisk(config: config, home: home);
    store = CustomizationStore(configDir: config, homeDir: home, disk: disk);

    const pluginRoot = '$config/plugins/cache/speak';
    disk.files['$config/settings.json'] = jsonEncode({
      'enabledPlugins': {'speak@local': true},
    });
    disk.files['$config/plugins/installed_plugins.json'] = jsonEncode({
      'version': 2,
      'plugins': {
        'speak@local': [
          {'installPath': pluginRoot},
        ],
      },
    });
    disk.files['$pluginRoot/.claude-plugin/plugin.json'] = jsonEncode({
      'name': 'speak',
      'ui': {
        'slots': [
          {
            'slot': 'abovePrompt',
            'type': 'toggle',
            'label': {'on': 'Speak: On', 'off': 'Speak: Off'},
            'state': {'file': '~/.claude/switches/speak.json', 'key': 'isOn'},
            'on': {
              'type': 'writeFile',
              'file': '~/.claude/switches/speak.json',
              'content': '{"isOn":true}',
            },
            'off': {
              'type': 'writeFile',
              'file': '~/.claude/switches/speak.json',
              'content': '{"isOn":false}',
            },
          },
          {
            'slot': 'abovePrompt',
            'type': 'button',
            'label': 'Very Long Plugin Button Label That Should Ellipsize',
            'action': {'type': 'http', 'url': 'http://127.0.0.1:8010/api/stop'},
          },
        ],
      },
    });
  });

  testWidgets('toggles state and syncs sibling PluginSlotBar instances', (
    tester,
  ) async {
    final runnerA = PluginUiSlotRunner(store: store);
    final runnerB = PluginUiSlotRunner(store: store);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              PluginSlotBar(
                key: const ValueKey('barA'),
                project: project,
                runner: runnerA,
              ),
              PluginSlotBar(
                key: const ValueKey('barB'),
                project: project,
                runner: runnerB,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Speak: Off'), findsNWidgets(2));
    expect(find.textContaining('Speak: On'), findsNothing);

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('barA')),
        matching: find.textContaining('Speak: Off'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Speak: On'), findsNWidgets(2));
    expect(find.textContaining('Speak: Off'), findsNothing);
    expect(disk.files['$config/switches/speak.json'], '{"isOn":true}');
  });

  testWidgets('respects maxWidth without horizontal overflow', (tester) async {
    final runner = PluginUiSlotRunner(store: store);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              const Expanded(child: SizedBox()),
              PluginSlotBar(project: project, runner: runner, maxWidth: 120),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final size = tester.getSize(find.byType(PluginSlotBar));
    expect(size.width, lessThanOrEqualTo(124)); // 120 + right padding 4

    // Zero maxWidth hides the bar cleanly.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginSlotBar(project: project, runner: runner, maxWidth: 0),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Speak: Off'), findsNothing);
  });

  testWidgets('disposing during in-flight action does not throw', (
    tester,
  ) async {
    final blocker = Completer<void>();
    final runner = PluginUiSlotRunner(
      store: store,
      sendHttp: (url, {method = 'POST', headers = const {}, body}) =>
          blocker.future,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginSlotBar(project: project, runner: runner),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('Very Long Plugin Button'));
    await tester.pump();

    // Unmount while HTTP call is still pending.
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    blocker.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });
}
