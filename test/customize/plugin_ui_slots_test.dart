import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/customize/plugin_ui_slots.dart';

void main() {
  late Directory temp;
  late String home;
  late String config;
  late String project;
  late CustomizationStore store;

  void write(String path, String text) {
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  setUp(() {
    temp = Directory.systemTemp.createTempSync('plugin_ui_slots');
    home = p.join(temp.path, 'home');
    config = p.join(home, '.claude');
    project = p.join(temp.path, 'app');
    store = CustomizationStore(configDir: config, homeDir: home);
  });

  tearDown(() => temp.deleteSync(recursive: true));

  test('parses abovePrompt toggle and button slots and ignores others', () {
    final slots = PluginUiSlot.parseAbovePrompt('speak-toggle', {
      'ui': {
        'slots': [
          {
            'slot': 'abovePrompt',
            'type': 'toggle',
            'label': {'on': 'Speak: On', 'off': 'Speak: Off'},
            'state': {
              'file': '~/.claude/switches/speak.json',
              'key': 'isOn',
              'default': true,
            },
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
            'label': 'Ping TTS',
            'action': {
              'type': 'http',
              'method': 'post',
              'url': 'http://127.0.0.1:8010/api/speak',
              'body': '{"text":"hi"}',
            },
          },
          {
            'slot': 'abovePrompt',
            'type': 'button',
            'label': 'Blocked Remote',
            'action': {'type': 'http', 'url': 'https://example.com/hook'},
          },
          {
            'slot': 'sidebar',
            'type': 'button',
            'label': 'Ignored Slot',
            'action': {'type': 'http', 'url': 'http://localhost:8010/ping'},
          },
        ],
      },
    });

    expect(slots, hasLength(2));
    expect(slots[0].kind, PluginSlotKind.toggle);
    expect(slots[0].labelFor(on: true), 'Speak: On');
    expect(slots[0].labelFor(on: false), 'Speak: Off');
    expect(slots[0].stateDefault, isTrue);

    expect(slots[1].kind, PluginSlotKind.button);
    expect(slots[1].onLabel, 'Ping TTS');
    final action = slots[1].action!;
    expect(action.method, 'POST');
    expect(action.url.toString(), 'http://127.0.0.1:8010/api/speak');
  });

  test('confines file paths to Claude config directory', () {
    final paths = p.Context(style: p.Style.posix);
    expect(
      resolvePluginConfigPath(
        '~/.claude/switches/speak.json',
        configDir: '/Users/me/.claude',
        homeDir: '/Users/me',
        paths: paths,
      ),
      '/Users/me/.claude/switches/speak.json',
    );
    expect(
      resolvePluginConfigPath(
        'switches/speak.json',
        configDir: '/Users/me/.claude',
        homeDir: '/Users/me',
        paths: paths,
      ),
      '/Users/me/.claude/switches/speak.json',
    );
    for (final escaped in [
      '~/secret.json',
      '~/.claude/../.ssh/id_rsa',
      '/etc/passwd',
      '../outside.json',
      '~/.claude/settings.json',
      'settings.local.json',
      'CLAUDE.md',
      '~/.claude/hooks/run.sh',
      '~/.claude/plugins/installed_plugins.json',
      '~/.claude/rules/evil.md',
      '~/.claude/projects/app/memory/MEMORY.md',
      '~/.claude/.claude.json',
      '~/.claude/.credentials.json',
      '~/.claude/credentials.json',
      '~/.claude/keybindings.json',
      'switches/bad\x00.json',
    ]) {
      expect(
        resolvePluginConfigPath(
          escaped,
          configDir: '/Users/me/.claude',
          homeDir: '/Users/me',
          paths: paths,
        ),
        isNull,
        reason: escaped,
      );
    }

    final winPaths = p.Context(style: p.Style.windows);
    expect(
      resolvePluginConfigPath(
        r'~\.claude\switches\speak.json',
        configDir: r'C:\Users\me\.claude',
        homeDir: r'C:\Users\me',
        paths: winPaths,
      ),
      r'C:\Users\me\.claude\switches\speak.json',
    );
    for (final winBlocked in [
      r'~\.claude\..\secret.json',
      r'settings.json.',
      r'settings.json ',
      r'settings.json::$DATA',
      r'switches\speak.json:stream',
      r'rules.\evil.md',
    ]) {
      expect(
        resolvePluginConfigPath(
          winBlocked,
          configDir: r'C:\Users\me\.claude',
          homeDir: r'C:\Users\me',
          paths: winPaths,
        ),
        isNull,
        reason: winBlocked,
      );
    }
  });

  test('sanitizes HTTP headers and validates method', () async {
    final parsed = PluginSlotAction.parse({
      'type': 'http',
      'url': 'http://127.0.0.1:8010/api/speak',
      'headers': {
        'X-Custom': 'ok',
        'Host': 'evil.example',
        '': 'empty',
        'Bad\r\nKey': 'x',
        'X-Inject': 'a\r\nb',
      },
    });
    expect(parsed, isNotNull);
    expect(parsed!.headers, {'X-Custom': 'ok'});

    final runner = PluginUiSlotRunner(store: store);
    await expectLater(
      runner.runAction(
        PluginSlotAction.http(
          Uri.parse('http://127.0.0.1:8010/api/speak'),
          'TRACE',
        ),
      ),
      throwsArgumentError,
    );
  });

  test('blocks symlink traversal and dangling links on local disk', () async {
    final outsideDir = Directory(p.join(temp.path, 'outside'))..createSync();
    final outsideFile = File(p.join(outsideDir.path, 'secret.json'))
      ..writeAsStringSync('{"isOn":true}');
    Directory(config).createSync(recursive: true);
    final settingsFile = File(p.join(config, 'settings.json'))
      ..writeAsStringSync('{}');

    // Directory symlink escaping configDir.
    Link(p.join(config, 'escaped-dir')).createSync(outsideDir.path);
    // File symlink pointing to a protected config file.
    final switchesDir = Directory(p.join(config, 'switches'))..createSync();
    Link(p.join(switchesDir.path, 'to-settings.json'))
        .createSync(settingsFile.path);
    // Dangling symlink pointing outside configDir.
    Link(p.join(switchesDir.path, 'dangling.json'))
        .createSync(p.join(outsideDir.path, 'new.json'));
    // File symlink pointing outside configDir for toggle read.
    Link(p.join(switchesDir.path, 'to-secret.json'))
        .createSync(outsideFile.path);
    // Safe symlink within configDir to a non-protected file.
    final stateDir = Directory(p.join(config, 'state'))..createSync();
    final safeTarget = File(p.join(stateDir.path, 'speak.json'))
      ..writeAsStringSync('{"isOn":false}');
    Link(p.join(switchesDir.path, 'safe-link.json'))
        .createSync(safeTarget.path);

    final runner = PluginUiSlotRunner(store: store);

    for (final blocked in [
      'escaped-dir/pwn.json',
      'switches/to-settings.json',
      'switches/dangling.json',
      'switches/to-secret.json',
    ]) {
      await expectLater(
        runner.runAction(PluginSlotAction.writeFile(blocked, '{"bad":true}')),
        throwsArgumentError,
        reason: blocked,
      );
    }

    // Dangling symlink must not have created a file outside configDir.
    expect(File(p.join(outsideDir.path, 'new.json')).existsSync(), isFalse);
    expect(settingsFile.readAsStringSync(), '{}');

    // Reading toggle state through an escaping symlink falls back to default.
    const escapedSlot = PluginUiSlot(
      'test',
      PluginSlotKind.toggle,
      'On',
      'Off',
      stateFile: 'switches/to-secret.json',
      stateKey: 'isOn',
    );
    expect(await runner.readToggleState(escapedSlot), isFalse);

    // Safe symlink within configDir is permitted.
    await runner.runAction(
      const PluginSlotAction.writeFile(
        'switches/safe-link.json',
        '{"isOn":true}',
      ),
    );
    expect(safeTarget.readAsStringSync(), '{"isOn":true}');

    // Symlinked ~/.claude configDir itself is permitted.
    final realConfig = Directory(p.join(temp.path, 'dotfiles', 'claude'))
      ..createSync(recursive: true);
    final linkedConfigPath = p.join(temp.path, 'linked-claude');
    Link(linkedConfigPath).createSync(realConfig.path);
    final linkedRunner = PluginUiSlotRunner(
      store: CustomizationStore(configDir: linkedConfigPath, homeDir: home),
    );
    await linkedRunner.runAction(
      const PluginSlotAction.writeFile('switches/speak.json', '{"isOn":true}'),
    );
    expect(
      File(p.join(realConfig.path, 'switches', 'speak.json'))
          .readAsStringSync(),
      '{"isOn":true}',
    );
  });

  test('allows only loopback HTTP(S) URIs', () {
    for (final allowed in [
      'http://127.0.0.1:8010/api/speak',
      'http://localhost:8770/ping',
      'https://[::1]:8443/hook',
    ]) {
      expect(isLoopbackHttpUri(Uri.parse(allowed)), isTrue, reason: allowed);
    }
    for (final blocked in [
      'https://example.com/api',
      'http://192.168.1.10/api',
      'file:///Users/me/.claude/settings.json',
    ]) {
      expect(isLoopbackHttpUri(Uri.parse(blocked)), isFalse, reason: blocked);
    }
  });

  test(
    'loads enabled plugin slots, toggles file state, and runs HTTP',
    () async {
      final enabledRoot = p.join(config, 'plugins', 'cache', 'speak');
      final disabledRoot = p.join(config, 'plugins', 'cache', 'muted');
      write(
        p.join(config, 'settings.json'),
        jsonEncode({
          'enabledPlugins': {'speak@local': true, 'muted@local': false},
        }),
      );
      write(
        p.join(config, 'plugins', 'installed_plugins.json'),
        jsonEncode({
          'version': 2,
          'plugins': {
            'speak@local': [
              {'installPath': enabledRoot},
            ],
            'muted@local': [
              {'installPath': disabledRoot},
            ],
          },
        }),
      );
      write(
        p.join(enabledRoot, '.claude-plugin', 'plugin.json'),
        jsonEncode({
          'name': 'speak',
          'ui': {
            'slots': [
              {
                'slot': 'abovePrompt',
                'type': 'toggle',
                'label': {'on': 'Speak: On', 'off': 'Speak: Off'},
                'state': {
                  'file': '~/.claude/switches/speak.json',
                  'key': 'isOn',
                },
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
                'label': 'Stop',
                'action': {
                  'type': 'http',
                  'method': 'POST',
                  'url': 'http://127.0.0.1:8010/api/stop',
                },
              },
            ],
          },
        }),
      );
      write(
        p.join(disabledRoot, '.claude-plugin', 'plugin.json'),
        jsonEncode({
          'name': 'muted',
          'ui': {
            'slots': [
              {
                'slot': 'abovePrompt',
                'type': 'button',
                'label': 'Should Not Load',
                'action': {
                  'type': 'http',
                  'url': 'http://127.0.0.1:8010/ignored',
                },
              },
            ],
          },
        }),
      );

      final called = <String>[];
      final runner = PluginUiSlotRunner(
        store: store,
        sendHttp: (url, {method = 'POST', headers = const {}, body}) async {
          called.add('$method $url');
        },
      );

      final slots = await runner.loadAbovePrompt(project: project);
      expect(slots, hasLength(2));
      expect(await runner.readToggleState(slots[0]), isFalse);

      await runner.runAction(slots[0].onAction!);
      expect(await runner.readToggleState(slots[0]), isTrue);

      await runner.runAction(slots[0].offAction!);
      expect(await runner.readToggleState(slots[0]), isFalse);

      await runner.runAction(slots[1].action!);
      expect(called, ['POST http://127.0.0.1:8010/api/stop']);

      await expectLater(
        runner.runAction(
          const PluginSlotAction.writeFile('~/escape.json', '{}'),
        ),
        throwsArgumentError,
      );
    },
  );
}
