import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:bao_agent/src/mcp/transports.dart';
import 'package:bao_agent/src/util/json.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _RealHttpOverrides extends HttpOverrides {}

class _FakeTransport extends McpTransport {
  _FakeTransport({required this.onSend, this.onStart});

  final Future<void> Function(_FakeTransport self, Map<String, Object?> msg)
  onSend;
  final Future<void> Function()? onStart;

  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();
  final List<Map<String, Object?>> sent = [];
  int startCount = 0;
  int closeCount = 0;

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  void emit(Map<String, Object?> msg) {
    if (!_messages.isClosed) _messages.add(msg);
  }

  void closeStream() {
    if (!_messages.isClosed) unawaited(_messages.close());
  }

  @override
  Future<void> start() async {
    startCount++;
    if (onStart != null) await onStart!();
  }

  @override
  Future<void> send(Map<String, Object?> message) async {
    sent.add(message);
    await onSend(this, message);
  }

  @override
  Future<void> close() async {
    closeCount++;
    if (!_messages.isClosed) await _messages.close();
  }
}

void main() {
  group('ForeignBrief extensions', () {
    late Directory root;
    late String home;
    late String configDir;
    late String cwd;
    late Map<String, String> env;

    void write(String path, String content) {
      final file = File(path);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    }

    setUp(() {
      root = Directory.systemTemp.createTempSync('fb-ext-');
      home = p.join(root.path, 'home');
      configDir = p.join(home, '.claude');
      cwd = p.join(root.path, 'repo');
      Directory(cwd).createSync(recursive: true);
      Directory(configDir).createSync(recursive: true);
      env = {
        'HOME': home,
        'CLAUDE_CONFIG_DIR': configDir,
        'CLAUDE_CODE_DISABLE_AUTO_MEMORY': '1',
      };
    });

    tearDown(() => root.deleteSync(recursive: true));

    test('default flags preserve legacy behavior', () {
      write(p.join(cwd, 'AGENTS.md'), 'Agents fallback.');
      write(
        p.join(configDir, 'skills', 'synced', 'org', 'sync-one', 'SKILL.md'),
        '---\ndescription: Synced skill\n---\nBody',
      );
      write(
        p.join(cwd, '.claude', 'rules', 'dart.md'),
        '---\npaths:\n  - "**/*.dart"\n---\nUse const.',
      );
      final brief = ForeignBrief.of(
        environment: env,
        cwd: cwd,
        prepareAutoMemory: false,
      );
      expect(brief.files, isEmpty);
      expect(brief.skills, isEmpty);
      expect(brief.text, isNull);
    });

    test('includeAgentsMd falls back only when CLAUDE.md is absent', () {
      write(p.join(cwd, 'AGENTS.md'), 'Root agents.');
      write(p.join(cwd, '.claude', 'AGENTS.md'), 'Nested agents.');
      final fallback = ForeignBrief.of(
        environment: env,
        cwd: cwd,
        prepareAutoMemory: false,
        includeAgentsMd: true,
      );
      expect(fallback.files.map((f) => p.relative(f.path, from: cwd)), [
        'AGENTS.md',
        p.join('.claude', 'AGENTS.md'),
      ]);
      expect(
        fallback.text,
        allOf(contains('Root agents.'), contains('Nested agents.')),
      );

      write(p.join(cwd, 'CLAUDE.md'), 'Primary claude.');
      final suppressed = ForeignBrief.of(
        environment: env,
        cwd: cwd,
        prepareAutoMemory: false,
        includeAgentsMd: true,
      );
      expect(suppressed.files.map((f) => p.relative(f.path, from: cwd)), [
        'CLAUDE.md',
      ]);
      expect(suppressed.text, isNot(contains('Root agents.')));
    });

    test('includeSyncedSkills and extraSkillDirs deduplicate and honor skillOverrides', () {
      write(
        p.join(cwd, '.claude', 'skills', 'Deploy', 'SKILL.md'),
        '---\nname: Deploy\ndescription: Project deploy\n---\nBody',
      );
      write(
        p.join(configDir, 'skills', 'user-only', 'SKILL.md'),
        '---\ndescription: User skill\n---\nBody',
      );
      write(
        p.join(configDir, 'skills', 'synced', 'team', 'user-only', 'SKILL.md'),
        '---\ndescription: Synced shadow\n---\nBody',
      );
      write(
        p.join(configDir, 'skills', 'synced', 'team', 'sync-tool', 'SKILL.md'),
        '---\ndescription: Synced tool\n---\nBody',
      );
      write(
        p.join(configDir, 'skills', 'synced', '.hidden', 'ignored', 'SKILL.md'),
        '---\ndescription: Hidden\n---\nBody',
      );

      final extraDir = p.join(root.path, 'plugin-skills');
      write(
        p.join(extraDir, 'deploy', 'SKILL.md'),
        '---\nname: deploy\ndescription: Plugin duplicate\n---\nBody',
      );
      write(
        p.join(extraDir, 'plugin-helper', 'SKILL.md'),
        '---\ndescription: Plugin helper\n---\nBody',
      );
      write(
        p.join(extraDir, 'turned-off', 'SKILL.md'),
        '---\ndescription: Disabled skill\n---\nBody',
      );
      if (!Platform.isWindows) {
        Link(p.join(extraDir, 'linked-dup'))
            .createSync(p.join(configDir, 'skills', 'user-only'));
      }

      final brief = ForeignBrief.of(
        environment: env,
        cwd: cwd,
        prepareAutoMemory: false,
        includeSyncedSkills: true,
        extraSkillDirs: [extraDir],
        flagSettings: const {
          'skillOverrides': {'turned-off': 'off', 'sync-tool': 'on'},
        },
      );
      final byName = {for (final s in brief.skills) s.name: s.text};
      expect(
        byName.keys,
        unorderedEquals(['Deploy', 'user-only', 'sync-tool', 'plugin-helper']),
      );
      expect(byName['Deploy'], contains('Project deploy'));
      expect(byName['user-only'], contains('User skill'));
      expect(byName['sync-tool'], contains('Synced tool'));
      expect(byName['plugin-helper'], contains('Plugin helper'));
    });

    test(
      'includeConditionalRules emits concise pointer without inline body',
      () {
        write(
          p.join(cwd, '.claude', 'rules', 'always.md'),
          'Always inline body.',
        );
        write(
          p.join(cwd, '.claude', 'rules', 'ts.md'),
          '---\nglobs:\n  - "src/**/*.ts"\n  - "src/**/*.tsx"\n---\nSECRET_CONDITIONAL_BODY',
        );
        final brief = ForeignBrief.of(
          environment: env,
          cwd: cwd,
          prepareAutoMemory: false,
          includeConditionalRules: true,
        );
        expect(brief.files, hasLength(2));
        expect(brief.text, contains('Always inline body.'));
        expect(brief.text, contains('ts.md'));
        expect(brief.text, contains('src/**/*.ts, src/**/*.tsx'));
        expect(brief.text, contains('conditional rule'));
        expect(brief.text, isNot(contains('SECRET_CONDITIONAL_BODY')));
      },
    );

    test('separates model-disabled skills, user-invocable-only overrides, user-invocable: false skills, and commands', () {
      write(
        p.join(cwd, '.claude', 'skills', 'normal', 'SKILL.md'),
        '---\ndescription: Normal skill\nargument-hint: "[topic]"\n---\nNormal body',
      );
      write(
        p.join(cwd, '.claude', 'skills', 'release', 'SKILL.md'),
        '---\ndescription: Release build\ndisable-model-invocation: true\nargument-hint: "<version>"\n---\nRelease \$ARGUMENTS',
      );
      write(
        p.join(cwd, '.claude', 'skills', 'hidden-slash', 'SKILL.md'),
        '---\ndescription: Model only\nuser-invocable: false\n---\nHidden body',
      );
      write(
        p.join(cwd, '.claude', 'skills', 'manual-override', 'SKILL.md'),
        '---\ndescription: Manual via override\n---\nOverride body',
      );
      write(
        p.join(cwd, '.claude', 'skills', 'disabled-override', 'SKILL.md'),
        '---\ndescription: Turned off\n---\nOff body',
      );
      write(
        p.join(cwd, '.claude', 'commands', 'review.md'),
        '---\ndescription: Review diff\nargument-hint: "[branch]"\n---\nReview \$1',
      );

      final brief = ForeignBrief.of(
        environment: env,
        cwd: cwd,
        prepareAutoMemory: false,
        flagSettings: const {
          'skillOverrides': {
            'manual-override': 'user-invocable-only',
            'disabled-override': 'off',
          },
        },
      );

      // Model-invocable skills only (no disable-model-invocation, user-invocable-only, or commands).
      expect(
        brief.skills.map((s) => s.name),
        unorderedEquals(['normal', 'hidden-slash']),
      );
      expect(brief.text, contains('normal'));
      expect(brief.text, contains('hidden-slash'));
      expect(brief.text, isNot(contains('release')));
      expect(brief.text, isNot(contains('manual-override')));
      expect(brief.text, isNot(contains('review')));

      // User-invocable commands list includes disable-model-invocation: true,
      // user-invocable-only, and .claude/commands, while excluding user-invocable: false and off.
      final byName = {for (final c in brief.commands) c.name: c};
      expect(
        byName.keys,
        unorderedEquals(['normal', 'release', 'manual-override', 'review']),
      );
      expect(byName['release']!.description, 'Release build');
      expect(byName['release']!.argumentHint, '<version>');
      expect(byName['release']!.isSkill, isTrue);
      expect(
        byName['release']!.path,
        p.join(cwd, '.claude', 'skills', 'release', 'SKILL.md'),
      );
      expect(byName['review']!.description, 'Review diff');
      expect(byName['review']!.argumentHint, '[branch]');
      expect(byName['review']!.isSkill, isFalse);
    });

    test('discovers skills when a plugin or extraSkillDir points directly at SKILL.md', () {
      final pluginRoot = p.join(root.path, 'plugins', 'direct-pack');
      write(
        p.join(pluginRoot, '.claude-plugin', 'plugin.json'),
        jsonEncode({
          'name': 'direct-pack',
          'skills': ['./implement', './nested-skills'],
        }),
      );
      write(
        p.join(pluginRoot, 'implement', 'SKILL.md'),
        '---\nname: implement\ndescription: Implement task\ndisable-model-invocation: true\n---\nRun implement',
      );
      write(
        p.join(pluginRoot, 'implement', 'references', 'SKILL.md'),
        '---\nname: nested-ref\ndescription: Should not be scanned\n---\nIgnored',
      );
      write(
        p.join(pluginRoot, 'nested-skills', 'plan', 'SKILL.md'),
        '---\nname: plan\ndescription: Plan task\n---\nRun plan',
      );
      write(
        p.join(configDir, 'plugins', 'installed_plugins.json'),
        jsonEncode({
          'version': 2,
          'plugins': {
            'direct-pack@local': [
              {'scope': 'user', 'installPath': pluginRoot},
            ],
          },
        }),
      );
      write(
        p.join(configDir, 'settings.json'),
        jsonEncode({
          'enabledPlugins': {'direct-pack@local': true},
        }),
      );

      final directExtra = p.join(root.path, 'extra-direct-skill');
      write(
        p.join(directExtra, 'SKILL.md'),
        '---\nname: solo-extra\ndescription: Direct extra skill\n---\nSolo body',
      );

      final brief = ForeignBrief.of(
        environment: env,
        cwd: cwd,
        prepareAutoMemory: false,
        extraSkillDirs: [directExtra],
      );

      expect(
        brief.skills.map((s) => s.name),
        unorderedEquals(['direct-pack:plan', 'solo-extra']),
      );
      expect(
        brief.commands.map((c) => c.name),
        unorderedEquals([
          'direct-pack:implement',
          'direct-pack:plan',
          'solo-extra',
        ]),
      );
      expect(brief.commands.any((c) => c.name.contains('nested-ref')), isFalse);
    });
  });

  group('McpBridge', () {
    late Directory root;
    late String home;
    late String configDir;
    late String cwd;
    late Map<String, String> env;

    void writeJson(String path, Map<String, Object?> data) {
      final file = File(path);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode(data));
    }

    setUp(() {
      root = Directory.systemTemp.createTempSync('mcp-bridge-');
      home = p.join(root.path, 'home');
      configDir = p.join(home, '.claude');
      cwd = p.join(root.path, 'work');
      Directory(cwd).createSync(recursive: true);
      Directory(configDir).createSync(recursive: true);
      env = {
        'HOME': home,
        'CLAUDE_CONFIG_DIR': configDir,
        'PATH': Platform.environment['PATH'] ?? '',
      };
    });

    tearDown(() => root.deleteSync(recursive: true));

    test('discovers all sources, respects disabledMcpjsonServers, disabledMcpServers, and strictMcpConfig', () async {
      final pluginRoot = p.join(root.path, 'claude-plugin-demo');
      writeJson(p.join(pluginRoot, '.claude-plugin', 'plugin.json'), {
        'name': 'demo',
        'mcpServers': {
          'db': {'command': r'${CLAUDE_PLUGIN_ROOT}/bin/db'},
        },
      });
      writeJson(p.join(configDir, 'plugins', 'installed_plugins.json'), {
        'plugins': {
          'demo@market': {'installPath': pluginRoot},
        },
      });
      writeJson(p.join(configDir, 'settings.json'), {
        'enabledPlugins': {'demo@market': true},
      });
      writeJson(p.join(home, '.claude.json'), {
        'mcpServers': {
          'user-srv': {'command': 'u'},
          'proj-disabled': {'command': 'pd'},
        },
        'projects': {
          cwd: {
            'mcpServers': {
              'local-srv': {'command': 'l'},
            },
            'disabledMcpjsonServers': ['rejected-shared'],
            'disabledMcpServers': ['proj-disabled'],
          },
        },
      });
      writeJson(p.join(cwd, '.mcp.json'), {
        'mcpServers': {
          'shared-srv': {'command': 's'},
          'rejected-shared': {'command': 'r'},
        },
      });

      final bridge = McpBridge.discover(
        environment: env,
        cwd: cwd,
        flagSettings: {
          'mcpServers': {
            'flag-srv': {'command': 'f'},
            'sdk-ignored': {'type': 'sdk', 'name': 'baocode'},
          },
        },
        extraServers: {
          'plugin:bao:extra': {'command': 'e'},
        },
      );
      addTearDown(bridge.close);

      expect(
        bridge.serverNames,
        unorderedEquals([
          'user-srv',
          'proj-disabled',
          'shared-srv',
          'local-srv',
          'flag-srv',
          'plugin:demo:db',
          'plugin:bao:extra',
        ]),
      );
      expect(bridge.enabledServerNames, isNot(contains('proj-disabled')));
      expect(bridge.isServerDisabled('proj-disabled'), isTrue);

      final strict = McpBridge.discover(
        environment: env,
        cwd: cwd,
        strictMcpConfig: true,
        flagSettings: {
          'mcpServers': {
            'flag-only': {'command': 'f'},
          },
        },
        extraServers: {
          'plugin:bao:extra': {'command': 'e'},
        },
      );
      addTearDown(strict.close);
      expect(strict.serverNames, ['flag-only']);
    });

    test('lazily connects, filters disabled tools, caches initialize, and handles mid-session toggles', () async {
      writeJson(p.join(home, '.claude.json'), {
        'mcpServers': {
          'plugin:alpha:one': {'command': 'fake'},
          'two': {'command': 'fake'},
        },
        'projects': {
          cwd: {
            'disabledMcpServers': ['two'],
          },
        },
      });

      final created = <String, _FakeTransport>{};
      final calls = <String>[];
      final bridge = McpBridge.discover(
        environment: env,
        cwd: cwd,
        disabledTools: const {
          'plugin:alpha:one': {'secret_tool'},
        },
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              final t = _FakeTransport(
                onSend: (self, msg) async {
                  final id = msg['id'];
                  final method = msg['method'] as String?;
                  if (method == 'initialize') {
                    self.emit({
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'protocolVersion': '2025-06-18',
                        'serverInfo': {'name': server.name, 'version': '1.2'},
                        'capabilities': {'tools': <String, Object?>{}},
                      },
                    });
                  } else if (method == 'tools/list') {
                    self.emit({
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'tools': [
                          {'name': 'ok_tool', 'description': 'ok'},
                          {'name': 'secret_tool', 'description': 'no'},
                        ],
                      },
                    });
                  } else if (method == 'tools/call') {
                    final tool = (msg['params']! as Map)['name'] as String;
                    calls.add(tool);
                    self.emit({
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'content': [
                          {'type': 'text', 'text': 'ran $tool'},
                        ],
                      },
                    });
                  }
                },
              );
              created[server.name] = t;
              return t;
            },
      );
      addTearDown(bridge.close);

      // Nothing started lazily during discovery.
      expect(created, isEmpty);
      expect(bridge.enabledServerNames, ['plugin:alpha:one']);

      // Disabled tool call rejected without starting transport.
      final denied = await bridge.handleMessage('plugin:alpha:one', {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': 'secret_tool', 'arguments': <String, Object?>{}},
      });
      expect((denied!['error']! as Map)['code'], -32000);
      expect(created, isEmpty);

      // First tools/list triggers lazy initialize + notifications/initialized + tools/list.
      final listed = await bridge.handleMessage('plugin:alpha:one', {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/list',
      });
      final tools = (listed!['result']! as Map)['tools']! as List;
      expect(tools.map((t) => (t as Map)['name']), ['ok_tool']);
      final transport = created['plugin:alpha:one']!;
      expect(transport.sent.map((m) => m['method']), [
        'initialize',
        'notifications/initialized',
        'tools/list',
      ]);

      // Repeated initialize uses cached initResult; duplicate initialized swallowed.
      final reinit = await bridge.handleMessage('plugin:alpha:one', {
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-06-18'},
      });
      expect(
        ((reinit!['result']! as Map)['serverInfo']! as Map)['version'],
        '1.2',
      );
      final notif = await bridge.handleMessage('plugin:alpha:one', {
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      });
      expect(notif, isNull);
      expect(transport.sent, hasLength(3));

      // Status omits disabled tools.
      final statusOne = bridge.statuses().firstWhere(
        (s) => s['name'] == 'plugin:alpha:one',
      );
      expect(statusOne['status'], 'connected');
      expect((statusOne['tools']! as List).map((t) => (t as Map)['name']), [
        'ok_tool',
      ]);

      // Mid-session applyFlagSettings via normalized permissions.deny disables server & closes it.
      bridge.applyFlagSettings({
        'permissions': {
          'deny': ['mcp__plugin_alpha_one'],
        },
      });
      await Future<void>.delayed(Duration.zero);
      expect(transport.closeCount, 1);
      final afterDisable = await bridge.handleMessage('plugin:alpha:one', {
        'jsonrpc': '2.0',
        'id': 4,
        'method': 'tools/call',
        'params': {'name': 'ok_tool', 'arguments': <String, Object?>{}},
      });
      expect((afterDisable!['error']! as Map)['code'], -32000);

      // Clearing permissions re-enables plugin:alpha:one and secret_tool, while keeping project-disabled 'two' off.
      bridge.applyFlagSettings({
        'permissions': {'deny': <String>[]},
      });
      expect(bridge.isServerDisabled('two'), isTrue);
      expect(bridge.isServerDisabled('plugin:alpha:one'), isFalse);
      final callRes = await bridge.handleMessage('plugin:alpha:one', {
        'jsonrpc': '2.0',
        'id': 5,
        'method': 'tools/call',
        'params': {'name': 'secret_tool', 'arguments': <String, Object?>{}},
      });
      expect(callRes!['error'], isNull);
      expect(calls, ['secret_tool']);
    });

    test('isolates broken/slow/401 servers and redacts secrets from errors and statuses', () async {
      writeJson(p.join(home, '.claude.json'), {
        'mcpServers': {
          'broken': {
            'type': 'http',
            'url':
                'https://user:pass99@example.com/mcp?api_key=query_secret_123',
            'headers': {'Authorization': 'Bearer top_secret_token_xyz'},
            'env': {'MY_KEY': 'env_secret_value_789'},
          },
          'slow': {'command': 'slow'},
          'unauth': {'type': 'http', 'url': 'https://auth.example.com/mcp'},
          'healthy': {'command': 'ok'},
        },
      });

      final bridge = McpBridge.discover(
        environment: env,
        cwd: cwd,
        connectTimeout: const Duration(milliseconds: 60),
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              if (server.name == 'broken') {
                return _FakeTransport(
                  onStart: () async => throw StateError(
                    'boom Bearer top_secret_token_xyz env_secret_value_789 '
                    'https://user:pass99@example.com?api_key=query_secret_123',
                  ),
                  onSend: (_, _) async {},
                );
              }
              if (server.name == 'slow') {
                return _FakeTransport(
                  onStart: () =>
                      Future<void>.delayed(const Duration(seconds: 5)),
                  onSend: (_, _) async {},
                );
              }
              if (server.name == 'unauth') {
                return _FakeTransport(
                  onStart: () async => throw McpUnauthorized(
                    Uri.parse('https://auth.example.com/mcp'),
                  ),
                  onSend: (_, _) async {},
                );
              }
              return _FakeTransport(
                onSend: (self, msg) async {
                  if (msg['method'] == 'initialize') {
                    self.emit({
                      'jsonrpc': '2.0',
                      'id': msg['id'],
                      'result': <String, Object?>{},
                    });
                  } else if (msg['method'] == 'tools/list') {
                    self.emit({
                      'jsonrpc': '2.0',
                      'id': msg['id'],
                      'result': {
                        'tools': [
                          {'name': 'ping'},
                        ],
                      },
                    });
                  }
                },
              );
            },
      );
      addTearDown(bridge.close);

      final brokenResp = await bridge.handleMessage('broken', {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/list',
      });
      final brokenErr = (brokenResp!['error']! as Map)['message']! as String;
      expect(brokenErr, isNot(contains('top_secret_token_xyz')));
      expect(brokenErr, isNot(contains('env_secret_value_789')));
      expect(brokenErr, isNot(contains('pass99')));
      expect(brokenErr, isNot(contains('query_secret_123')));
      expect(brokenErr, contains('[REDACTED]'));

      final brokenStatus = bridge.statuses().firstWhere(
        (s) => s['name'] == 'broken',
      );
      expect(brokenStatus['status'], 'failed');
      final cfg = brokenStatus['config']! as Map<String, Object?>;
      expect(cfg['url'], 'https://example.com/mcp');
      expect(cfg.containsKey('headers'), isFalse);
      expect(cfg.containsKey('env'), isFalse);

      final slowResp = await bridge.handleMessage('slow', {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/list',
      });
      expect(slowResp!['error'], isNotNull);

      final unauthResp = await bridge.handleMessage('unauth', {
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/list',
      });
      expect((unauthResp!['error']! as Map)['code'], 401);
      expect(
        bridge.statuses().firstWhere((s) => s['name'] == 'unauth')['status'],
        'needs-auth',
      );

      final healthyResp = await bridge.handleMessage('healthy', {
        'jsonrpc': '2.0',
        'id': 4,
        'method': 'tools/list',
      });
      expect(
        ((healthyResp!['result']! as Map)['tools']! as List),
        hasLength(1),
      );

      await bridge.close();
      final afterClose = await bridge.handleMessage('healthy', {
        'jsonrpc': '2.0',
        'id': 5,
        'method': 'tools/list',
      });
      expect((afterClose!['error']! as Map)['code'], -32000);
    });

    test('strips provider API keys from flagSettings.env for stdio and HTTP servers', () async {
      writeJson(p.join(home, '.claude.json'), {
        'mcpServers': {
          'echo': {
            'command': 'fake',
            'env': {
              'LEAKED': r'${ANTHROPIC_API_KEY:-none}',
              'KEEP': r'${USER_VAR}',
            },
          },
        },
      });
      Map<String, String>? capturedCmdEnv;
      Map<String, String>? capturedEnv;
      final bridge = McpBridge.discover(
        environment: {...env, 'USER_VAR': 'hello'},
        cwd: cwd,
        flagSettings: const {
          'env': {
            'ANTHROPIC_API_KEY': 'sk-provider-secret',
            'ANTHROPIC_AUTH_TOKEN': 'tok-provider-secret',
          },
        },
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              capturedEnv = environment;
              capturedCmdEnv = commandEnvironment;
              return _FakeTransport(
                onSend: (self, msg) async {
                  self.emit({
                    'jsonrpc': '2.0',
                    'id': msg['id'],
                    'result': <String, Object?>{},
                  });
                },
              );
            },
      );
      addTearDown(bridge.close);
      await bridge.handleMessage('echo', {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
      });
      expect(capturedCmdEnv!.containsKey('ANTHROPIC_API_KEY'), isFalse);
      expect(capturedCmdEnv!.containsKey('ANTHROPIC_AUTH_TOKEN'), isFalse);
      expect(capturedEnv!.containsKey('ANTHROPIC_API_KEY'), isFalse);
      expect(capturedCmdEnv!['USER_VAR'], 'hello');
    });

    test('bridges a real Streamable HTTP MCP server end-to-end', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        var deleted = false;
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => upstream.close(force: true));
        upstream.listen((req) async {
          if (req.method == 'DELETE') {
            deleted = true;
            req.response.statusCode = 200;
            await req.response.close();
            return;
          }
          final body = jsonDecode(await utf8.decodeStream(req)) as Map;
          final method = body['method'];
          if (method == 'notifications/initialized') {
            req.response.statusCode = 202;
            await req.response.close();
            return;
          }
          req.response.headers.contentType = ContentType.json;
          req.response.headers.set('mcp-session-id', 'up-1');
          final result = switch (method) {
            'initialize' => {
              'protocolVersion': '2025-06-18',
              'serverInfo': {'name': 'up'},
            },
            'tools/list' => {
              'tools': [
                {'name': 'add'},
                {'name': 'drop'},
              ],
            },
            'tools/call' => {
              'content': [
                {'type': 'text', 'text': 'sum=3'},
              ],
            },
            _ => <String, Object?>{},
          };
          req.response.write(
            jsonEncode({'jsonrpc': '2.0', 'id': body['id'], 'result': result}),
          );
          await req.response.close();
        });

        writeJson(p.join(home, '.claude.json'), {
          'mcpServers': {
            'remote-http': {
              'type': 'http',
              'url': 'http://127.0.0.1:${upstream.port}/mcp',
            },
          },
        });
        final bridge = McpBridge.discover(
          environment: env,
          cwd: cwd,
          disabledTools: const {
            'remote-http': {'drop'},
          },
        );
        final list = await bridge.handleMessage('remote-http', {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        });
        expect(
          ((list!['result']! as Map)['tools']! as List).map(
            (t) => (t as Map)['name'],
          ),
          ['add'],
        );
        final call = await bridge.handleMessage('remote-http', {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': {
            'name': 'add',
            'arguments': {'a': 1, 'b': 2},
          },
        });
        expect(
          (((call!['result']! as Map)['content']! as List).single
              as Map)['text'],
          'sum=3',
        );
        await bridge.close();
        expect(deleted, isTrue);
      }, _RealHttpOverrides());
    });

    test('bridges a real stdio MCP server end-to-end', () async {
      final script = File(p.join(root.path, 'mcp_stdio.sh'))
        ..writeAsStringSync(r'''#!/bin/sh
while IFS= read -r line; do
  case "$line" in
    *'"initialize"'*)
      printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18","serverInfo":{"name":"sh-mcp"}}}'
      ;;
    *'"tools/list"'*)
      printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"hello"}]}}'
      ;;
  esac
done
''');
      Process.runSync('chmod', ['+x', script.path]);
      writeJson(p.join(home, '.claude.json'), {
        'mcpServers': {
          'stdio-srv': {
            'command': '/bin/sh',
            'args': [script.path],
          },
        },
      });
      final bridge = McpBridge.discover(environment: env, cwd: cwd);
      addTearDown(bridge.close);
      final list = await bridge.handleMessage('stdio-srv', {
        'jsonrpc': '2.0',
        'id': 42,
        'method': 'tools/list',
      });
      expect(list!['id'], 42);
      expect(
        ((list['result']! as Map)['tools']! as List).map(
          (t) => (t as Map)['name'],
        ),
        ['hello'],
      );
      await bridge.close();
    }, skip: Platform.isWindows);

    test(
      'says at once what a server said last time, and asks it anew behind that',
      () async {
        void setUpServer(String command) =>
            writeJson(p.join(home, '.claude.json'), {
              'mcpServers': {
                'slow': {
                  'command': command,
                  'env': {'KEY': r'${TOOL_KEY}'},
                },
              },
            });
        setUpServer('fake');
        final memory = Directory(p.join(root.path, 'memory'));
        var ready = Completer<void>()..complete();
        var tools = ['old', 'hidden'];
        final asked = <Object?>[];
        late _FakeTransport transport;
        McpBridge open({String? project, String token = 'old-key'}) {
          final bridge = McpBridge.discover(
            environment: {...env, 'TOOL_KEY': token},
            cwd: project ?? cwd,
            memoryDir: memory.path,
            disabledTools: const {
              'slow': {'hidden'},
            },
            transportFactory:
                (
                  server, {
                  required environment,
                  required commandEnvironment,
                  required cwd,
                  oauth,
                }) => transport = _FakeTransport(
                  onStart: () => ready.future,
                  onSend: (self, msg) async {
                    if (msg['id'] == null) return;
                    final params = asMap(msg['params']);
                    asked.add(msg['method']);
                    self.emit({
                      'jsonrpc': '2.0',
                      'id': msg['id'],
                      'result': switch (msg['method']) {
                        'initialize' => {
                          'protocolVersion': params['protocolVersion'],
                          'instructions': 'Ask me nicely.',
                        },
                        // In two pages.
                        'tools/list' when params['cursor'] == null => {
                          'tools': [
                            {'name': tools.first},
                          ],
                          'nextCursor': 'more',
                        },
                        'tools/list' => {
                          'tools': [
                            for (final name in tools.skip(1)) {'name': name},
                          ],
                        },
                        _ => {'content': <Object?>[]},
                      },
                    });
                  },
                ),
          );
          addTearDown(bridge.close);
          return bridge;
        }

        Future<Map<String, Object?>?> ask(
          McpBridge bridge,
          String method, [
          Map<String, Object?>? params,
        ]) => bridge.handleMessage('slow', {
          'jsonrpc': '2.0',
          'id': 1,
          'method': method,
          'params': ?params,
        });
        Future<Map<String, Object?>?> greet(McpBridge bridge) =>
            ask(bridge, 'initialize', {'protocolVersion': '2025-11-25'});
        Future<List<Object?>> toolsOf(
          McpBridge bridge, [
          String? cursor,
        ]) async => [
          for (final tool
              in asMap(
                    (await ask(bridge, 'tools/list', {
                      'cursor': ?cursor,
                    }))!['result'],
                  )['tools']!
                  as List)
            (tool as Map)['name'],
        ];
        Future<void> kept(String tool) async {
          for (var i = 0; i < 200; i++) {
            if (memory.existsSync() &&
                memory
                    .listSync(recursive: true)
                    .whereType<File>()
                    .any(
                      (f) =>
                          f.path.endsWith('slow.json') &&
                          f.readAsStringSync().contains('"$tool"'),
                    )) {
              return;
            }
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          fail('$tool was not remembered');
        }

        // Met for the first time, it is waited for. An agent halfway through
        // its tools goes on with the server's own pages.
        final first = open();
        await greet(first);
        await kept('hidden');
        final cache = memory.listSync(recursive: true).whereType<File>().single;
        expect(cache.readAsStringSync(), isNot(contains('old-key')));
        expect(await toolsOf(first, 'more'), isEmpty);

        // The next conversation has it at once, though it is not up yet.
        ready = Completer<void>();
        tools = ['new'];
        asked.clear();
        final second = open();
        expect(
          asMap((await greet(second))!['result'])['instructions'],
          'Ask me nicely.',
        );
        expect(await toolsOf(second), ['old']);
        expect(second.statuses().single['status'], 'pending');
        expect(asked, isEmpty);

        // Nor does a notification wait for it, which it gets once it is up.
        expect(
          await second.handleMessage('slow', {
            'jsonrpc': '2.0',
            'method': 'notifications/roots/list_changed',
          }),
          isNull,
        );

        // A call waits for the server, which was started meanwhile.
        final call = ask(second, 'tools/call', {'name': 'old'});
        ready.complete();
        expect((await call)!['error'], isNull);
        expect(
          transport.sent.map((m) => m['method']),
          containsAllInOrder([
            'notifications/roots/list_changed',
            'tools/call',
          ]),
        );
        await kept('new');
        expect(await toolsOf(second), ['new']);

        // It says they are others now: asked, not remembered.
        tools = ['newest'];
        transport.emit({
          'jsonrpc': '2.0',
          'method': 'notifications/tools/list_changed',
        });
        await Future<void>.delayed(Duration.zero);
        expect(await toolsOf(second), ['newest']);
        await kept('newest');

        // In a protocol it was not asked in, or set up another way, it is new.
        ready = Completer<void>();
        final other = ask(open(), 'initialize', {
          'protocolVersion': '2024-11-05',
        });
        final differentProject = greet(
          open(project: p.join(root.path, 'other')),
        );
        final differentKey = greet(open(token: 'new-key'));
        setUpServer('another');
        final another = greet(open());
        var answered = 0;
        final pending = [other, another, differentProject, differentKey];
        for (final reply in pending) {
          unawaited(reply.then((_) => answered++));
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(answered, 0);
        ready.complete();
        await Future.wait(pending);
      },
    );

    test(
      'offers the older handshake alone, without starting the server',
      () async {
        writeJson(p.join(home, '.claude.json'), {
          'mcpServers': {
            'any': {'command': 'fake'},
          },
        });
        final bridge = McpBridge.discover(
          environment: env,
          cwd: cwd,
          transportFactory: (
            server, {
            required environment,
            required commandEnvironment,
            required cwd,
            oauth,
          }) => fail('started'),
        );
        addTearDown(bridge.close);
        final reply = await bridge.handleMessage('any', {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'server/discover',
        });
        expect((reply!['error']! as Map)['code'], -32601);
      },
    );

    test('serializes concurrent cold-server calls until initialize completes', () async {
      writeJson(p.join(home, '.claude.json'), {
        'mcpServers': {
          'cold': {'command': 'fake'},
        },
      });
      final startGate = Completer<void>();
      final initGate = Completer<void>();
      Object? initId;
      var startCalls = 0;
      late _FakeTransport transport;
      final bridge = McpBridge.discover(
        environment: env,
        cwd: cwd,
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              transport = _FakeTransport(
                onStart: () async {
                  startCalls++;
                  await startGate.future;
                },
                onSend: (self, msg) async {
                  final method = msg['method'];
                  if (method == 'initialize') {
                    initId = msg['id'];
                    await initGate.future;
                    self.emit({
                      'jsonrpc': '2.0',
                      'id': initId,
                      'result': {
                        'protocolVersion': '2025-06-18',
                        'serverInfo': {'name': 'cold', 'version': '9.9'},
                      },
                    });
                  } else if (method == 'tools/list') {
                    self.emit({
                      'jsonrpc': '2.0',
                      'id': msg['id'],
                      'result': {
                        'tools': [
                          {'name': 'ready_tool'},
                        ],
                      },
                    });
                  }
                },
              );
              return transport;
            },
      );
      addTearDown(bridge.close);

      // Fire initialize, tools/list, and a second initialize concurrently while
      // transport.start() is still pending.
      final fInit1 = bridge.handleMessage('cold', {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
      });
      final fList = bridge.handleMessage('cold', {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/list',
      });
      final fInit2 = bridge.handleMessage('cold', {
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'initialize',
      });
      await Future<void>.delayed(Duration.zero);
      expect(startCalls, 1);
      expect(transport.sent, isEmpty);

      // Release start(); initialize is now in flight, tools/list must still wait.
      startGate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(transport.sent.map((m) => m['method']), ['initialize']);

      // Release initialize; all three callers must succeed with full initResult.
      initGate.complete();
      final results = await Future.wait([fInit1, fList, fInit2]);
      expect(
        ((results[0]!['result']! as Map)['serverInfo']! as Map)['version'],
        '9.9',
      );
      expect(
        ((results[2]!['result']! as Map)['serverInfo']! as Map)['version'],
        '9.9',
      );
      expect(
        ((results[1]!['result']! as Map)['tools']! as List).map(
          (t) => (t as Map)['name'],
        ),
        ['ready_tool'],
      );
      expect(transport.sent.map((m) => m['method']), [
        'initialize',
        'notifications/initialized',
        'tools/list',
      ]);
      expect(startCalls, 1);
    });
  });
}
