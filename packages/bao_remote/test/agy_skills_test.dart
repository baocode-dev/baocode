import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/acp.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _FakeAgent implements AcpTransport {
  _FakeAgent(this.onRequest);

  final Future<Object?> Function(_FakeAgent agent, String method, Map params)
  onRequest;
  final _out = StreamController<Map<String, Object?>>.broadcast();
  final _exit = Completer<AcpExit>();
  final Map<int, Completer<Object?>> _asked = {};
  int _next = 1000;

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<AcpExit> get exited => _exit.future;

  @override
  void write(Map<String, Object?> message) {
    if (message['method'] case final String method) {
      final params = message['params'] as Map? ?? const {};
      final id = message['id'];
      if (id == null) {
        unawaited(onRequest(this, method, params));
        return;
      }
      unawaited(
        onRequest(this, method, params).then(
          (result) => _send({'jsonrpc': '2.0', 'id': id, 'result': result}),
          onError: (Object error) => _send({
            'jsonrpc': '2.0',
            'id': id,
            'error': {'code': -32603, 'message': '$error'},
          }),
        ),
      );
      return;
    }
    if (message['id'] case final int id) {
      _asked.remove(id)?.complete(message['result']);
    }
  }

  void _send(Map<String, Object?> message) {
    if (!_out.isClosed) _out.add(message);
  }

  void say(String session, Map<String, Object?> update) => _send({
    'jsonrpc': '2.0',
    'method': 'session/update',
    'params': {'sessionId': session, 'update': update},
  });

  Future<Object?> ask(String method, Map<String, Object?> params) {
    final id = ++_next;
    final done = _asked[id] = Completer();
    _send({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params});
    return done.future;
  }

  @override
  void close() {
    if (_exit.isCompleted) return;
    _exit.complete(const AcpExit(0));
    unawaited(_out.close());
  }
}

class _FakeRuntime implements AgyRuntime {
  _FakeRuntime(this.agent);

  final _FakeAgent Function() agent;

  @override
  Future<String?> version() async => '1.5.14';

  @override
  Future<AcpTransport> start(String cwd) async => agent();

  @override
  Future<void> deleteSession(String sessionId) async {}

  @override
  void warm() {}

  @override
  Future<String> latestVersion() async => '1.5.14';

  @override
  Future<void> install({void Function(double progress)? onProgress}) async {}

  @override
  Future<List<AgyModel>> models({bool refresh = false}) async => const [];

  @override
  List<AgyModel>? get cachedModels => null;

  @override
  String? get signedInAccount => null;

  @override
  AgyQuota? get cachedQuota => null;

  @override
  Future<AgyQuota> quota({bool refresh = false}) async =>
      AgyQuota(groups: const [], fetchedAt: DateTime.now());

  @override
  Future<void> signIn({Future<void>? cancel}) async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<void> stopAll() async {}
}

void main() {
  late Directory home;
  late String cwd;

  setUp(() {
    AgyTransportCore.resetCachedBriefs();
    AgyTransportCore.resetCachedCommands();
    home = Directory.systemTemp.createTempSync('agy-skills-');
    cwd = p.join(home.path, 'project');
    Directory(cwd).createSync();
  });

  tearDown(() {
    home.deleteSync(recursive: true);
  });

  void writeFile(String path, String content) {
    final file = File(path)..parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }

  test(r'expands disable-model-invocation skills (symlinks, $ARGUMENTS, .claude/commands), excludes user-invocable: false, preserves built-ins, and updates on apply_flag_settings', () async {
    // 1. Model + user skill referenced by implement.
    writeFile(
      p.join(home.path, '.claude', 'skills', 'tdd', 'SKILL.md'),
      '---\n'
      'name: tdd\n'
      'description: Test-driven development\n'
      '---\n'
      'Write a failing test first.\n',
    );

    // 2. disable-model-invocation: true via symlinked folder (no $ARGUMENTS).
    final libImplement = Directory(p.join(home.path, 'lib', 'implement'))
      ..createSync(recursive: true);
    writeFile(
      p.join(libImplement.path, 'SKILL.md'),
      '---\n'
      'name: implement\n'
      'description: Implement from a spec\n'
      'argument-hint: <ticket>\n'
      'disable-model-invocation: true\n'
      '---\n'
      'Call the Skill tool with "tdd" and build it.\n',
    );
    Link(p.join(home.path, '.claude', 'skills', 'implement'))
        .createSync(libImplement.path);

    // 3. disable-model-invocation: true with $ARGUMENTS placeholder.
    writeFile(
      p.join(cwd, '.claude', 'skills', 'to-spec', 'SKILL.md'),
      '---\n'
      'name: to-spec\n'
      'description: Turn notes into a spec\n'
      'argument-hint: <topic>\n'
      'disable-model-invocation: true\n'
      '---\n'
      'Draft a spec for \$ARGUMENTS now.\n',
    );

    // 4. user-invocable: false (model-only).
    writeFile(
      p.join(home.path, '.claude', 'skills', 'shadcn-vue', 'SKILL.md'),
      '---\n'
      'name: shadcn-vue\n'
      'description: Vue UI component guidance\n'
      'user-invocable: false\n'
      '---\n'
      'Compose shadcn-vue primitives.\n',
    );

    // 5. Custom command under .claude/commands.
    writeFile(
      p.join(cwd, '.claude', 'commands', 'fix.md'),
      '---\n'
      'description: Fix an issue\n'
      'argument-hint: <id>\n'
      '---\n'
      'Fix issue #\$1 carefully.\n',
    );

    // 6. Skill colliding with Antigravity built-in /grill-me.
    writeFile(
      p.join(home.path, '.claude', 'skills', 'grill-me', 'SKILL.md'),
      '---\n'
      'name: grill-me\n'
      'description: User custom grill skill\n'
      'disable-model-invocation: true\n'
      '---\n'
      'USER_CUSTOM_GRILL_BODY\n',
    );

    String? appendedPrompt;
    final receivedPrompts = <List<Map<String, Object?>>>[];
    final runtime = _FakeRuntime(
      () => _FakeAgent((agent, method, params) async {
        switch (method) {
          case 'initialize':
            return {'protocolVersion': 1};
          case 'session/new':
            appendedPrompt =
                ((((params['_meta'] as Map?)?['antigravity']
                            as Map?)?['systemPrompt']
                        as Map?)?['append'])
                    as String?;
            agent.say('agy-skill-sess', {
              'sessionUpdate': 'available_commands_update',
              'availableCommands': [
                {'name': 'plan', 'description': 'Built-in plan'},
                {'name': 'grill-me', 'description': 'Built-in grill-me'},
              ],
            });
            return {'sessionId': 'agy-skill-sess'};
          case 'session/set_config_option':
            return {};
          case 'session/prompt':
            final session = params['sessionId'] as String;
            final prompt = (params['prompt'] as List)
                .cast<Map<Object?, Object?>>()
                .map((b) => b.cast<String, Object?>())
                .toList();
            receivedPrompts.add(prompt);
            agent.say(session, {
              'sessionUpdate': 'agent_message_chunk',
              'content': {'type': 'text', 'text': 'ok'},
            });
            return {'stopReason': 'end_turn'};
        }
        return {};
      }),
    );

    final transport = await AgyTransportCore.start(
      AgyLaunchOptions(
        cwd: cwd,
        model: 'gemini-4-neon',
        baseEnvironment: {
          'HOME': home.path,
          'CLAUDE_CONFIG_DIR': p.join(home.path, '.claude'),
        },
      ),
      runtime: runtime,
    );

    final seen = <Map<String, Object?>>[];
    var resultCount = 0;
    transport.messages.listen((m) {
      seen.add(m);
      if (m['type'] == 'result') resultCount++;
    });

    Future<Map<String, Object?>> control(
      String id,
      Map<String, Object?> request,
    ) async {
      transport.write({
        'type': 'control_request',
        'request_id': id,
        'request': request,
      });
      while (!seen.any(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response'] as Map?)?['request_id'] == id,
      )) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return seen.lastWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response'] as Map?)?['request_id'] == id,
      );
    }

    Future<void> sendContent(
      List<Map<String, Object?>> content, {
      required String uuid,
    }) async {
      final target = resultCount + 1;
      transport.write({
        'type': 'user',
        'uuid': uuid,
        'message': {'role': 'user', 'content': content},
      });
      while (resultCount < target) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    Future<void> sendText(String text, {required String uuid}) => sendContent([
      {'type': 'text', 'text': text},
    ], uuid: uuid);

    // 1. Initialize menu: includes disable-model-invocation skills + commands
    //    with argumentHint, excludes user-invocable: false, keeps agy built-in
    //    for colliding grill-me.
    final initResp = await control('init-1', {'subtype': 'initialize'});
    final initCmds =
        (((initResp['response'] as Map)['response'] as Map)['commands'] as List)
            .cast<Map>();
    final initByName = {for (final c in initCmds) c['name']: c};
    expect(
      initByName.keys,
      containsAll(['implement', 'to-spec', 'tdd', 'fix']),
    );
    expect(initByName.keys, isNot(contains('shadcn-vue')));
    expect(initByName['implement']!['argumentHint'], '<ticket>');
    expect(initByName['implement']!['builtin'], isFalse);
    expect(initByName['fix']!['argumentHint'], '<id>');
    expect(initByName['grill-me']!['builtin'], isTrue);
    expect(
      initByName['grill-me']!['description'],
      isNot(contains('User custom grill skill')),
    );

    // 2. /implement with image + reminder expands symlinked SKILL.md while
    //    keeping it filtered out of systemPrompt # Skills.
    await sendContent([
      {'type': 'text', 'text': '[Image #1]'},
      {
        'type': 'image',
        'source': {'type': 'base64', 'media_type': 'image/png', 'data': 'AAAA'},
      },
      {
        'type': 'text',
        'text': '<system-reminder>Keep concise</system-reminder>',
      },
      {'type': 'text', 'text': '/implement [Image #1] ticket #42'},
    ], uuid: 'u-implement');

    expect(appendedPrompt, isNotNull);
    expect(appendedPrompt, contains('- tdd:'));
    expect(appendedPrompt, contains('- shadcn-vue:'));
    expect(appendedPrompt, isNot(contains('- implement:')));
    expect(appendedPrompt, isNot(contains('- to-spec:')));
    expect(appendedPrompt, contains('Skill tool'));

    final implementPrompt = receivedPrompts[0];
    expect(implementPrompt[0], {'type': 'text', 'text': '[Image #1]'});
    expect(implementPrompt[1]['type'], 'image');
    expect(implementPrompt[2], {
      'type': 'text',
      'text': '<system-reminder>Keep concise</system-reminder>',
    });
    final expandedImplement = implementPrompt[3]['text']! as String;
    expect(
      expandedImplement,
      contains('<command-name>/implement</command-name>'),
    );
    expect(
      expandedImplement,
      contains('<command-args>[Image #1] ticket #42</command-args>'),
    );
    expect(
      expandedImplement,
      contains(
        'Base directory for this skill: '
        '${p.join(home.path, '.claude', 'skills', 'implement')}',
      ),
    );
    expect(
      expandedImplement,
      contains('Call the Skill tool with "tdd" and build it.'),
    );
    expect(expandedImplement, contains('ARGUMENTS: [Image #1] ticket #42'));

    // Replay emitted to UI stays the original user text.
    final replayed = seen.lastWhere(
      (m) => m['type'] == 'user' && m['uuid'] == 'u-implement',
    );
    expect(
      jsonEncode(replayed['message']),
      contains('/implement [Image #1] ticket #42'),
    );
    expect(
      jsonEncode(replayed['message']),
      isNot(contains('Base directory for this skill')),
    );

    // 3. Skill with $ARGUMENTS expands inline without trailing ARGUMENTS.
    await sendText('/to-spec pricing \$100', uuid: 'u-spec');
    final specText = receivedPrompts[1].single['text']! as String;
    expect(specText, contains('<command-name>/to-spec</command-name>'));
    expect(specText, contains('Draft a spec for pricing \$100 now.'));
    expect(specText, isNot(contains('ARGUMENTS: pricing')));

    // 4. .claude/commands/fix.md expands positional $1 without Base directory.
    await sendText('/fix 77', uuid: 'u-fix');
    final fixText = receivedPrompts[2].single['text']! as String;
    expect(fixText, contains('<command-name>/fix</command-name>'));
    expect(fixText, contains('Fix issue #77 carefully.'));
    expect(fixText, isNot(contains('Base directory for this skill')));

    // 5. user-invocable: false is NOT expanded.
    await sendText('/shadcn-vue button', uuid: 'u-shadcn');
    expect(receivedPrompts[3], [
      {'type': 'text', 'text': '/shadcn-vue button'},
    ]);

    // 6. Antigravity built-in /grill-me is NOT swallowed by user skill.
    await sendContent([
      {
        'type': 'text',
        'text': '<system-reminder>Reply suggestions</system-reminder>',
      },
      {'type': 'text', 'text': '/grill-me auth architecture'},
    ], uuid: 'u-grill');
    expect(receivedPrompts[4], [
      {'type': 'text', 'text': '/grill-me auth architecture'},
      {
        'type': 'text',
        'text': '\n<system-reminder>Reply suggestions</system-reminder>',
      },
    ]);

    // 7. Live apply_flag_settings disables `implement`: updates menu and
    //    stops expansion; re-enabling restores both.
    final changesBefore = seen
        .where(
          (m) => m['type'] == 'system' && m['subtype'] == 'commands_changed',
        )
        .length;
    await control('disable-1', {
      'subtype': 'apply_flag_settings',
      'settings': {
        'skillOverrides': {'implement': 'off'},
      },
    });
    final changesAfter = seen
        .where(
          (m) => m['type'] == 'system' && m['subtype'] == 'commands_changed',
        )
        .toList();
    expect(changesAfter.length, greaterThan(changesBefore));
    final updatedNames = (changesAfter.last['commands'] as List)
        .cast<Map>()
        .map((c) => c['name'])
        .toSet();
    expect(updatedNames, isNot(contains('implement')));
    expect(updatedNames, contains('to-spec'));

    await sendText('/implement ticket #99', uuid: 'u-disabled');
    expect(receivedPrompts[5], [
      {'type': 'text', 'text': '/implement ticket #99'},
    ]);

    await control('enable-1', {
      'subtype': 'apply_flag_settings',
      'settings': {'skillOverrides': <String, String>{}},
    });
    await sendText('/implement ticket #100', uuid: 'u-reenabled');
    expect(
      receivedPrompts[6].single['text']! as String,
      contains('Call the Skill tool with "tdd" and build it.'),
    );

    transport.close();
  });

  test('mid-turn steer (priority: now) also expands disable-model-invocation skills', () async {
    writeFile(
      p.join(home.path, '.claude', 'skills', 'implement', 'SKILL.md'),
      '---\n'
      'name: implement\n'
      'description: Implement from a spec\n'
      'disable-model-invocation: true\n'
      '---\n'
      'Build \$ARGUMENTS carefully.\n',
    );

    final firstPrompt = Completer<Object?>();
    final received = <String>[];
    final runtime = _FakeRuntime(
      () => _FakeAgent((agent, method, params) async {
        switch (method) {
          case 'initialize':
            return {'protocolVersion': 1};
          case 'session/new':
            return {'sessionId': 'agy-steer-sess'};
          case 'session/set_config_option':
            return {};
          case 'session/prompt':
            final session = params['sessionId'] as String;
            final text =
                ((params['prompt'] as List).last as Map)['text'] as String;
            received.add(text);
            if (received.length == 1) {
              return firstPrompt.future;
            }
            agent.say(session, {
              'sessionUpdate': 'agent_message_chunk',
              'content': {'type': 'text', 'text': 'done'},
            });
            return {'stopReason': 'end_turn'};
        }
        return {};
      }),
    );

    final transport = await AgyTransportCore.start(
      AgyLaunchOptions(
        cwd: cwd,
        model: 'gemini-4-neon',
        baseEnvironment: {
          'HOME': home.path,
          'CLAUDE_CONFIG_DIR': p.join(home.path, '.claude'),
        },
      ),
      runtime: runtime,
    );

    var resultCount = 0;
    transport.messages.listen((m) {
      if (m['type'] == 'result') resultCount++;
    });

    transport.write({
      'type': 'user',
      'uuid': 'u-1',
      'message': {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'first turn'},
        ],
      },
    });
    while (received.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    // Steer a disable-model-invocation skill into the active turn.
    transport.write({
      'type': 'user',
      'uuid': 'u-2',
      'priority': 'now',
      'message': {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': '/implement oauth'},
        ],
      },
    });
    while (received.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    firstPrompt.complete({'stopReason': 'cancelled'});
    while (resultCount < 1) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    expect(received[1], contains('<command-name>/implement</command-name>'));
    expect(received[1], contains('Build oauth carefully.'));
    transport.close();
  });
}
