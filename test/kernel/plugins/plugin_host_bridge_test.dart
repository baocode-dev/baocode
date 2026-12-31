import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show ForeignBrief, SessionStore;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/extension_switches.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/kernel/plugins/plugin_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_mcp_config.dart';
import 'package:baocode/kernel/plugins/plugin_process.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _RealHttpOverrides extends HttpOverrides {}

class _FakeRuntimeAssets implements PluginRuntimeAssets {
  @override
  Future<KernelHostRuntimePaths?> ensureExtracted() async => null;

  @override
  Future<List<CatalogEntry>> loadCatalog() async => const [];

  @override
  Future<String?> ensureCatalogIcons() async => null;

  @override
  Future<void> extractBundledPlugin(String id, String destDir) async {}
}

class _MockChannel implements PluginTransportChannel {
  _MockChannel({this.onFrame});

  final FutureOr<void> Function(_MockChannel ch, Map<String, Object?> msg)?
  onFrame;
  final StreamController<String> _stdout = StreamController<String>();
  final StreamController<String> _stderr = StreamController<String>();
  final Completer<int> _exit = Completer<int>();

  @override
  Stream<String> get stdoutLines => _stdout.stream;

  @override
  Stream<String> get stderrLines => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  void sendResult(Object id, Object? result) {
    if (!_stdout.isClosed) {
      _stdout.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
    }
  }

  void sendError(Object id, int code, String message) {
    if (!_stdout.isClosed) {
      _stdout.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'error': {'code': code, 'message': message},
        }),
      );
    }
  }

  void sendNotification(String method, Object? params) {
    if (!_stdout.isClosed) {
      _stdout.add(
        jsonEncode({'jsonrpc': '2.0', 'method': method, 'params': params}),
      );
    }
  }

  void sendRequest(Object id, String method, Object? params) {
    if (!_stdout.isClosed) {
      _stdout.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'method': method,
          'params': params,
        }),
      );
    }
  }

  @override
  void writeLine(String line) {
    final decoded = jsonDecode(line) as Map<String, Object?>;
    onFrame?.call(this, decoded);
  }

  @override
  Future<void> close() async {
    if (!_stdout.isClosed) await _stdout.close();
    if (!_stderr.isClosed) await _stderr.close();
    if (!_exit.isCompleted) _exit.complete(0);
  }
}

class _SettingsOverrideLaunch extends ClaudeLaunch {
  const _SettingsOverrideLaunch({
    required super.cwd,
    required this.extraSettings,
  });

  final Map<String, Object?> extraSettings;

  @override
  Map<String, Object?> get settings => {...super.settings, ...extraSettings};
}

class _FakeUsageKernel
    with KernelEventSource
    implements AgentKernel, SelectsModel, LoadsHistory {
  _FakeUsageKernel(this.context, {required this.onSend, String? initialModel}) {
    _model = LocalChoice([
      if (initialModel != null)
        KernelOption(initialModel, initialModel, Icons.hub_outlined, ''),
    ], selected: initialModel);
  }

  final KernelContext context;
  final void Function(_FakeUsageKernel k, KernelTurn turn) onSend;
  late final LocalChoice _model;

  @override
  bool loadingHistory = false;

  @override
  bool get hasEarlierHistory => false;

  @override
  bool get loadingEarlier => false;

  @override
  Future<void> loadEarlier() async {}

  @override
  Future<List<({String promptUuid, int occurrences})>> searchEarlier(
    RegExp pattern,
  ) async => const [];

  @override
  Future<void> loadUntil(String promptUuid) async {}

  @override
  KernelDescriptor get descriptor => KernelDescriptor(
    id: 'demo',
    label: 'Demo',
    icon: Icons.hub_outlined,
    description: 'Demo',
    create: (_) => throw UnimplementedError(),
  );

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => 'rem-1';

  @override
  Future<void> get stopped async {}

  @override
  KernelChoiceSource get model => _model;

  void push(KernelEvent event) => emit(event);

  @override
  void prepare() {}

  @override
  void send(KernelTurn turn) => onSend(this, turn);

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void release({bool force = false}) {}

  @override
  void dispose() => closeEvents();
}

Future<Map<String, Object?>> _postJson(
  String url,
  String? auth,
  Map<String, Object?> body, {
  int expectedStatus = 200,
}) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse(url));
    if (auth != null) req.headers.set(HttpHeaders.authorizationHeader, auth);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final resp = await req.close();
    expect(resp.statusCode, expectedStatus);
    final text = await utf8.decodeStream(resp);
    return text.isEmpty ? const {} : (jsonDecode(text) as Map).cast();
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('sanitizePluginMcpConfig & enabledPluginMcpServers', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('plg-mcp-cfg-');
    });

    tearDown(() => temp.deleteSync(recursive: true));

    test('expands plugin root and rejects traversal, escaping symlinks, sdk, and file URLs', () {
      final pkg = Directory(p.join(temp.path, 'pkg'))..createSync();
      final outside = File(p.join(temp.path, 'outside.js'))
        ..writeAsStringSync('');
      File(p.join(pkg.path, 'bin', 'srv.js'))
        ..createSync(recursive: true)
        ..writeAsStringSync('');
      final realPkg = pkg.resolveSymbolicLinksSync();
      if (!Platform.isWindows) {
        Link(p.join(pkg.path, 'bin', 'escape.js')).createSync(outside.path);
      }

      final ok = sanitizePluginMcpConfig({
        'command': 'node',
        'args': [
          r'${CLAUDE_PLUGIN_ROOT}/bin/srv.js',
          r'--cfg=${BAOCODE_PLUGIN_ROOT}/cfg.json',
        ],
        'cwd': '.',
      }, packageRoot: realPkg);
      expect(ok, isNotNull);
      expect(ok!['command'], 'node');
      expect((ok['args']! as List).first, p.join(realPkg, 'bin', 'srv.js'));
      expect(
        (ok['args']! as List).last,
        '--cfg=${p.join(realPkg, 'cfg.json')}',
      );
      expect(ok['cwd'], realPkg);

      expect(
        sanitizePluginMcpConfig({
          'command': '../outside.js',
        }, packageRoot: realPkg),
        isNull,
      );
      expect(
        sanitizePluginMcpConfig({
          'command': 'node',
          'args': [r'${CLAUDE_PLUGIN_ROOT}/../outside.js'],
        }, packageRoot: realPkg),
        isNull,
      );
      expect(
        sanitizePluginMcpConfig({
          'command': 'node',
          'args': [r'--cfg=${CLAUDE_PLUGIN_ROOT}/../../etc/passwd'],
        }, packageRoot: realPkg),
        isNull,
      );
      expect(
        sanitizePluginMcpConfig({
          'command': 'node',
          'cwd': '../outside',
        }, packageRoot: realPkg),
        isNull,
      );
      if (!Platform.isWindows) {
        expect(
          sanitizePluginMcpConfig({
            'command': './bin/escape.js',
          }, packageRoot: realPkg),
          isNull,
        );
      }
      expect(
        sanitizePluginMcpConfig({
          'type': 'http',
          'url': 'file:///etc/passwd',
        }, packageRoot: realPkg),
        isNull,
      );
      expect(
        sanitizePluginMcpConfig({
          'type': 'sdk',
          'name': 'baocode',
        }, packageRoot: realPkg),
        isNull,
      );
    });
  });

  group('PluginClaudeTransport host MCP bridge, brief & usage', () {
    late Directory temp;
    late String home;
    late String configDir;
    late String cwd;
    late Map<String, String> env;
    KernelPluginManager? prevManager;

    void writeJson(String path, Map<String, Object?> data) {
      final f = File(path);
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(data));
    }

    setUp(() {
      prevManager = KernelPluginManager.current;
      KernelPluginManager.current = null;
      temp = Directory.systemTemp.createTempSync('plg-host-bridge-');
      home = p.join(temp.path, 'home');
      configDir = p.join(home, '.claude');
      cwd = p.join(temp.path, 'cwd');
      Directory(cwd).createSync(recursive: true);
      Directory(configDir).createSync(recursive: true);
      env = {
        'HOME': home,
        'CLAUDE_CONFIG_DIR': configDir,
        'CLAUDE_CODE_DISABLE_AUTO_MEMORY': '1',
      };
    });

    tearDown(() async {
      KernelPluginManager.current = prevManager;
      await temp.delete(recursive: true);
    });

    PluginProcess makeProcess(
      FutureOr<void> Function(_MockChannel ch, Map<String, Object?> msg)
      onFrame,
    ) => PluginProcess(
      pluginId: 'test-plg',
      pluginDir: temp.path,
      entryPath: 'src/index.ts',
      pluginDataDir: p.join(temp.path, 'data'),
      logsDir: p.join(temp.path, 'logs'),
      channelFactory: (_) async => _MockChannel(onFrame: onFrame),
    );

    PluginKernel makeKernel(
      KernelContext ctx,
      PluginProcess process, {
      Set<KernelCapability> initialCapabilities = const {},
    }) => PluginKernel(
      descriptor: KernelDescriptor(
        id: 'test-plg',
        label: 'TestPlg',
        icon: Icons.hub_outlined,
        description: 'Test',
        create: (_) => throw UnimplementedError(),
      ),
      context: ctx,
      process: process,
      instanceId: 'inst-1',
      initialCapabilities: initialCapabilities,
    );

    test(
      'events mode publishes command changes and bridges MCP panel requests',
      () async {
        late _MockChannel channel;
        const command = {
          'name': 'review',
          'description': 'Review changes',
          'argumentHint': '[base]',
        };
        Object loginReply = {'url': 'https://example.org/authorize'};
        var reconnected = false;
        var pushOnly = false;
        final actions = <String>[];
        final proc = makeProcess((ch, msg) {
          channel = ch;
          final id = msg['id'];
          if (id == null) return;
          switch (msg['method']) {
            case 'initialize':
              ch.sendResult(id, {'protocolVersion': 2});
            case 'session/create':
              ch.sendNotification('session/state', {
                'instanceId': 'inst-1',
                'state': {
                  'commands': [command],
                  'mcpServers': [
                    {'name': 'docs', 'status': 'pending'},
                  ],
                },
              });
              ch.sendResult(id, {'ok': true});
            case 'session/mcp':
              final params = msg['params']! as Map;
              final action = params['action']! as String;
              actions.add(action);
              expect(params['instanceId'], 'inst-1');
              switch (action) {
                case 'refresh':
                  if (pushOnly) {
                    ch.sendResult(id, {'ok': true});
                    break;
                  }
                  ch.sendResult(id, {
                    'servers': [
                      {
                        'name': 'docs',
                        'status': reconnected ? 'connected' : 'needsAuth',
                        'scope': 'codex',
                        'version': '1.2',
                        'tools': ['lookup'],
                      },
                    ],
                  });
                case 'reconnect':
                  reconnected = params['name'] == 'docs';
                  ch.sendResult(id, {
                    'ok': true,
                    'result': {'ok': reconnected},
                  });
                case 'authenticate':
                  expect(params['name'], 'docs');
                  ch.sendResult(id, loginReply);
                default:
                  fail('Unexpected MCP action: $action');
              }
            case 'session/dispose':
            case 'shutdown':
              ch.sendResult(id, {'ok': true});
            default:
              fail('Unexpected plugin request: ${msg['method']}');
          }
        });
        addTearDown(proc.stop);
        final transport = await PluginClaudeTransport.start(
          ClaudeLaunch(cwd: cwd),
          pluginId: 'test-plg',
          label: 'TestPlg',
          store: SessionStore(sessionId: 'events-panel', cwd: cwd),
          environment: env,
          brief: const ForeignBrief(),
          mcpServersLoader: () async => const [],
          createKernel: (ctx) => makeKernel(
            ctx,
            proc,
            initialCapabilities: const {
              KernelCapability.commands,
              KernelCapability.mcp,
            },
          ),
        );
        addTearDown(transport.close);
        final updates = <Object?>[];
        final sub = transport.messages.listen((message) {
          if (message['subtype'] == 'commands_changed') {
            updates.add(message['commands']);
          }
        });
        addTearDown(sub.cancel);
        var requestId = 0;
        Future<Map> control(String subtype, [String? name]) async {
          final id = 'control-${++requestId}';
          final response = transport.messages.firstWhere(
            (m) => (m['response'] as Map?)?['request_id'] == id,
          );
          transport.write({
            'type': 'control_request',
            'request_id': id,
            'request': {'subtype': subtype, 'serverName': ?name},
          });
          return (await response)['response']! as Map;
        }

        final firstUpdate = transport.messages.firstWhere(
          (m) => m['subtype'] == 'commands_changed',
        );
        expect((await control('initialize'))['subtype'], 'success');
        expect((await firstUpdate)['commands'], [command]);
        final cleared = transport.messages.firstWhere(
          (m) => m['subtype'] == 'commands_changed',
        );
        for (final commands in [
          [command],
          <Object?>[],
        ]) {
          channel.sendNotification('session/state', {
            'instanceId': 'inst-1',
            'state': {'commands': commands},
          });
        }
        expect((await cleared)['commands'], isEmpty);
        expect(updates, [
          [command],
          [],
        ]);

        Future<Map> server() async {
          final payload = (await control('mcp_status'))['response']! as Map;
          return (payload['mcpServers']! as List).single as Map;
        }

        expect(await server(), {
          'name': 'docs',
          'status': 'needs-auth',
          'scope': 'codex',
          'serverInfo': {'version': '1.2'},
          'tools': [
            {'name': 'lookup'},
          ],
        });
        expect((await control('mcp_authenticate', 'docs'))['response'], {
          'authUrl': 'https://example.org/authorize',
        });
        loginReply = {'url': 'https://user:secret@example.org/'};
        final denied = await control('mcp_authenticate', 'docs');
        expect(denied['subtype'], 'error');
        expect(jsonEncode(denied), isNot(contains('secret')));
        loginReply = {
          'ok': true,
          'url': null,
          'result': {'ok': false},
        };
        expect((await control('mcp_authenticate', 'docs'))['subtype'], 'error');
        expect((await control('mcp_reconnect'))['subtype'], 'error');
        expect((await control('mcp_reconnect', 'unknown'))['subtype'], 'error');
        expect((await control('mcp_reconnect', 'docs'))['subtype'], 'success');
        expect((await server())['status'], 'connected');
        pushOnly = true;
        channel.sendNotification('session/state', {
          'instanceId': 'inst-1',
          'state': {
            'mcpServers': [
              {'name': 'docs', 'status': 'failed', 'error': 'Offline'},
            ],
          },
        });
        expect(await server(), {
          'name': 'docs',
          'status': 'failed',
          'error': 'Offline',
          'tools': [],
        });
        expect(actions, [
          'refresh',
          'authenticate',
          'authenticate',
          'authenticate',
          'reconnect',
          'reconnect',
          'refresh',
          'refresh',
        ]);
      },
    );

    test('events mode tracks and stops only active background commands of the current session', () async {
      late _MockChannel channel;
      late PluginKernel kernel;
      final stops = <Object?>[];
      final proc = makeProcess((ch, msg) {
        channel = ch;
        final id = msg['id'];
        if (id == null) return;
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            ch.sendResult(id, {'sessionId': 'thread-1'});
          case 'session/stopTask':
            stops.add(msg['params']);
            ch.sendResult(id, {'ok': true});
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, {'ok': true});
          default:
            fail('Unexpected method: ${msg['method']}');
        }
      });
      addTearDown(proc.stop);
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd),
        pluginId: 'test-plg',
        label: 'TestPlg',
        store: SessionStore(sessionId: 'events-tasks', cwd: cwd),
        environment: env,
        brief: const ForeignBrief(),
        createKernel: (ctx) => kernel = makeKernel(ctx, proc),
      );
      addTearDown(transport.close);
      final messages = <Map<String, Object?>>[];
      final translated = <KernelEvent>[];
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: translated.add,
        nextSeq: () => ++seq,
      )..turnId = 'turn-1';
      final sub = transport.messages.listen((message) {
        messages.add(message);
        if (message['type'] != 'control_response') {
          translator.translate(message);
        }
      });
      addTearDown(sub.cancel);
      var nextId = 0;
      Future<Map> request(String subtype, [String? taskId]) async {
        final id = 'ctl-${++nextId}';
        final response = transport.messages.firstWhere(
          (m) => (m['response'] as Map?)?['request_id'] == id,
        );
        transport.write({
          'type': 'control_request',
          'request_id': id,
          'request': {'subtype': subtype, 'task_id': ?taskId},
        });
        return ((await response)['response']! as Map)['response'] as Map;
      }

      await request('initialize');
      expect(await kernel.ensureCreated(), isTrue);
      void send(String type, Map<String, Object?> data) {
        channel.sendNotification('session/$type', {
          'instanceId': 'inst-1',
          type: data,
        });
      }

      const running = {
        'id': 'terminal:1',
        'description': 'Build',
        'kind': 'command',
        'status': 'running',
        'startedAt': 1234,
        'toolUseId': 'sh',
        'background': true,
        'stoppable': true,
        'outputFile': 'build.log',
      };
      void report(List<Map<String, Object?>> tasks) =>
          send('event', {'type': 'tasks', 'tasks': tasks});
      Iterable<Map> events(String subtype) =>
          messages.where((m) => m['subtype'] == subtype);
      // Undeclared capability, foreground commands and agent cards do not create Bash tasks.
      report([running]);
      await pumpEventQueue();
      expect(events('task_started'), isEmpty);
      expect(await request('stop_task', 'terminal:1'), {'stopped': false});
      send('state', {
        'capabilities': ['backgroundTasks'],
      });
      send('event', {
        'type': 'itemUpserted',
        'id': 'sh',
        'item': {'t': 'terminal', 'command': 'build', 'status': 'running'},
      });
      for (var i = 0; i < 2; i++) {
        report([
          running,
          {...running, 'id': 'agent:1', 'kind': 'agent'},
          {...running, 'id': 'fg', 'background': false},
        ]);
      }
      await pumpEventQueue();
      final start = events('task_started').single;
      expect(start['task_type'], 'local_bash');
      expect(start['tool_use_id'], startsWith('toolu_plg_'));
      expect(start['is_backgrounded'], isTrue);
      final task = translated.whereType<TasksReported>().last.tasks.single;
      expect(task.kind, KernelTaskKind.command);
      expect(task.outputFile, 'build.log');
      expect(task.background, isTrue);
      report([
        {...running, 'summary': 'Compiling'},
      ]);
      await pumpEventQueue();
      expect(events('task_updated'), hasLength(1));
      expect(
        translated.whereType<TasksReported>().last.tasks.single.summary,
        'Compiling',
      );
      expect(await request('stop_task', 'agent:1'), {'stopped': false});
      expect(await request('stop_task', 'terminal:1'), {'stopped': true});
      for (var i = 0; i < 2; i++) {
        report([
          {...running, 'status': 'succeeded', 'summary': 'Done'},
        ]);
      }
      await pumpEventQueue();
      final end = events('task_notification').single;
      expect(end['status'], 'completed');
      expect(end['tool_use_id'], start['tool_use_id']);
      expect(
        translated.whereType<TasksReported>().last.tasks.single.status,
        CommandStatus.succeeded,
      );
      expect(await request('stop_task', 'terminal:1'), {'stopped': false});
      report([
        {...running, 'id': 'terminal:2', 'stoppable': false},
      ]);
      await pumpEventQueue();
      expect(await request('stop_task', 'terminal:2'), {'stopped': false});
      report([
        {...running, 'id': 'terminal:2', 'status': 'failed'},
      ]);
      report([
        {...running, 'id': 'terminal:3'},
      ]);
      report([]);
      report([
        {...running, 'id': 'terminal:4'},
      ]);
      await pumpEventQueue();
      expect(await request('stop_task', 'terminal:4'), {'stopped': true});
      expect(await request('stop_task', 'terminal:4'), {'stopped': false});
      report([]);
      report([
        {...running, 'id': 'terminal:5'},
      ]);
      send('state', {'sessionId': 'thread-2'});
      report([]);
      await pumpEventQueue();
      expect(events('task_notification').map((m) => m['status']), [
        'completed',
        'failed',
        'completed',
        'stopped',
        'stopped',
      ]);
      expect(await request('stop_task', 'terminal:5'), {'stopped': false});
      expect(stops, [
        {'instanceId': 'inst-1', 'taskId': 'terminal:1'},
        {'instanceId': 'inst-1', 'taskId': 'terminal:4'},
      ]);
    });

    test('events mode clears persisted remoteSessionId when plugin resets session (e.g. /new) and replays selections made while session/create is in flight', () async {
      final createStarted = Completer<void>();
      final createGate = Completer<void>();
      final selects = <Map<Object?, Object?>>[];
      var turnCount = 0;
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            if (!createStarted.isCompleted) createStarted.complete();
            unawaited(
              createGate.future.then((_) {
                ch.sendNotification('session/state', {
                  'instanceId': 'inst-1',
                  'state': {
                    'commands': [
                      {'name': 'new', 'description': 'New chat'},
                    ],
                    'model': {
                      'options': [
                        {'id': 'm1', 'label': 'M1'},
                        {'id': 'm2', 'label': 'M2'},
                      ],
                      'selected': 'm1',
                    },
                    'mode': {
                      'options': [
                        {'id': 'agent', 'label': 'Agent'},
                        {'id': 'plan', 'label': 'Plan'},
                      ],
                      'selected': 'agent',
                    },
                  },
                });
                ch.sendResult(id, {'ok': true});
              }),
            );
          case 'session/select':
            selects.add((msg['params']! as Map).cast<Object?, Object?>());
            ch.sendResult(id, {'ok': true});
          case 'session/send':
            turnCount++;
            final turn = ((msg['params']! as Map)['turn']! as Map)
                .cast<String, Object?>();
            final turnId = turn['id']! as String;
            final text = turn['text']! as String;
            ch.sendNotification('session/event', {
              'instanceId': 'inst-1',
              'event': {'type': 'turnStarted', 'turnId': turnId},
            });
            if (text == '/new') {
              ch.sendNotification('session/state', {
                'instanceId': 'inst-1',
                'state': {'sessionId': null},
              });
            } else {
              ch.sendNotification('session/state', {
                'instanceId': 'inst-1',
                'state': {'sessionId': 'thread-$turnCount'},
              });
            }
            ch.sendNotification('session/event', {
              'instanceId': 'inst-1',
              'event': {'type': 'turnEnded', 'turnId': turnId},
            });
            ch.sendResult(id, {'ok': true});
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, {'ok': true});
          default:
            fail('Unexpected method: ${msg['method']}');
        }
      });
      addTearDown(proc.stop);
      final store = SessionStore(sessionId: 'events-new-reset', cwd: cwd);
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd),
        pluginId: 'test-plg',
        label: 'TestPlg',
        store: store,
        environment: env,
        brief: const ForeignBrief(),
        mcpServersLoader: () async => const [],
        createKernel: (ctx) => makeKernel(
          ctx,
          proc,
          initialCapabilities: const {
            KernelCapability.commands,
            KernelCapability.model,
            KernelCapability.mode,
          },
        ),
      );
      addTearDown(transport.close);

      Future<Map> control(
        String id,
        String subtype, [
        Map<String, Object?> extra = const {},
      ]) async {
        final resp = transport.messages.firstWhere(
          (m) => (m['response'] as Map?)?['request_id'] == id,
        );
        transport.write({
          'type': 'control_request',
          'request_id': id,
          'request': {'subtype': subtype, ...extra},
        });
        return (await resp)['response']! as Map;
      }

      // initialize starts session/create in the background; set_model arrives
      // while session/create is already in flight and must be replayed once created.
      expect((await control('c1', 'initialize'))['subtype'], 'success');
      await createStarted.future;
      expect(
        (await control('c2', 'set_model', {'model': 'm2'}))['subtype'],
        'success',
      );
      createGate.complete();
      await pumpEventQueue();
      expect(
        selects.any((s) => s['kind'] == 'model' && s['id'] == 'm2'),
        isTrue,
      );

      Future<Map> sendTurn(String uuid, String text) async {
        final res = transport.messages.firstWhere((m) => m['type'] == 'result');
        transport.write({
          'type': 'user',
          'uuid': uuid,
          'message': {'role': 'user', 'content': text},
        });
        return await res;
      }

      await sendTurn('u1', 'hello');
      var syncNotes = store.extras
          .where((e) => e['type'] == PluginClaudeTransport.syncType)
          .toList();
      expect(syncNotes.last['remoteSessionId'], 'thread-1');

      // /new clears sessionId -> sync marker must record null so a resumed
      // session cannot jump back to thread-1.
      await sendTurn('u2', '/new');
      syncNotes = store.extras
          .where((e) => e['type'] == PluginClaudeTransport.syncType)
          .toList();
      expect(syncNotes.last['remoteSessionId'], isNull);

      await sendTurn('u3', 'fresh');
      syncNotes = store.extras
          .where((e) => e['type'] == PluginClaudeTransport.syncType)
          .toList();
      expect(syncNotes.last['remoteSessionId'], 'thread-3');
    });

    test('bridges user HTTP + colon-named plugin MCP alongside baocode SDK, enforces switches, augments mcp_status, and closes cleanly', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final upstreamDeleted = <String>[];
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => upstream.close(force: true));
        upstream.listen((req) async {
          if (req.method == 'DELETE') {
            upstreamDeleted.add(req.uri.path);
            req.response.statusCode = 200;
            await req.response.close();
            return;
          }
          final body = jsonDecode(await utf8.decodeStream(req)) as Map;
          if (body['method'] == 'notifications/initialized') {
            req.response.statusCode = 202;
            await req.response.close();
            return;
          }
          req.response.headers.contentType = ContentType.json;
          req.response.headers.set('mcp-session-id', 's-${req.uri.path}');
          final result = switch (body['method']) {
            'initialize' => {
              'protocolVersion': '2025-06-18',
              'serverInfo': {'name': req.uri.path},
            },
            'tools/list' => {
              'tools': [
                {'name': 'allow_me'},
                {'name': 'block_me'},
              ],
            },
            'tools/call' => {
              'content': [
                {'type': 'text', 'text': 'ok:${req.uri.path}'},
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
            'user-http': {
              'type': 'http',
              'url': 'http://127.0.0.1:${upstream.port}/user',
            },
            'off-srv': {
              'type': 'http',
              'url': 'http://127.0.0.1:${upstream.port}/off',
            },
            'plugin:demo:db': {
              'type': 'http',
              'url': 'http://127.0.0.1:${upstream.port}/db',
            },
          },
        });

        Map<String, Object?>? createParams;
        final process = makeProcess((ch, msg) {
          final id = msg['id'];
          if (id == null) return;
          switch (msg['method']) {
            case 'initialize':
              ch.sendResult(id, {'protocolVersion': 2});
            case 'session/create':
              createParams = (msg['params']! as Map).cast<String, Object?>();
              ch.sendResult(id, {'ok': true});
            case 'session/rawControl':
              final params = (msg['params']! as Map).cast<String, Object?>();
              if (params['subtype'] == 'mcp_status') {
                // Antigravity returns empty mcpServers; host augments with bridged ones.
                ch.sendResult(id, {'mcpServers': const <Object?>[]});
              } else {
                ch.sendResult(id, const <String, Object?>{});
              }
            case 'session/dispose':
            case 'shutdown':
              ch.sendResult(id, {'ok': true});
          }
        });
        addTearDown(process.stop);

        final launch = ClaudeLaunch(
          cwd: cwd,
          sdkServers: const ['baocode'],
          switches: const ExtensionSwitches(
            disabledServers: {'off-srv'},
            disabledTools: {
              'user-http': {'block_me'},
            },
          ),
        );
        final flagUpdates = <Map<String, Object?>>[];
        final transport = await PluginClaudeTransport.start(
          launch,
          pluginId: 'test-plg',
          label: 'TestPlg',
          protocolMode: 'claude-stream',
          store: SessionStore(sessionId: 's1', cwd: cwd),
          environment: env,
          brief: const ForeignBrief(),
          onFlagSettingsChanged: flagUpdates.add,
          createKernel: (ctx) => makeKernel(ctx, process),
        );
        addTearDown(transport.close);

        final responses = <String, Map<String, Object?>>{};
        final sdkCalls = <String>[];
        final sub = transport.messages.listen((msg) {
          if (msg['type'] == 'control_response') {
            final r = (msg['response']! as Map).cast<String, Object?>();
            responses[r['request_id']! as String] = r;
          } else if (msg['type'] == 'control_request') {
            final req = (msg['request']! as Map).cast<String, Object?>();
            if (req['subtype'] == 'mcp_message') {
              sdkCalls.add(req['server_name']! as String);
              transport.write({
                'type': 'control_response',
                'response': {
                  'subtype': 'success',
                  'request_id': msg['request_id'],
                  'response': {
                    'mcp_response': {
                      'jsonrpc': '2.0',
                      'id': (req['message']! as Map)['id'],
                      'result': {
                        'tools': ['sdk_tool'],
                      },
                    },
                  },
                },
              });
            }
          }
        });
        addTearDown(sub.cancel);

        Future<Map<String, Object?>> control(
          String id,
          String subtype, [
          Map<String, Object?> extra = const {},
        ]) async {
          transport.write({
            'type': 'control_request',
            'request_id': id,
            'request': {'subtype': subtype, ...extra},
          });
          for (var i = 0; i < 100 && !responses.containsKey(id); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          return (responses.remove(id)!['response']! as Map).cast();
        }

        await control('c1', 'initialize', {
          'sdkMcpServers': ['baocode'],
        });
        final servers = (createParams!['mcpServers']! as List)
            .cast<Map<String, Object?>>();
        final byName = {for (final s in servers) s['name']! as String: s};
        expect(
          byName.keys,
          unorderedEquals(['baocode', 'user-http', 'plugin:demo:db']),
        );

        // Wrong bearer rejected.
        await _postJson(
          byName['user-http']!['url']! as String,
          'Bearer wrong',
          {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'},
          expectedStatus: 404,
        );

        // baocode SDK stays routed via mcp_message.
        final sdkResp = await _postJson(
          byName['baocode']!['url']! as String,
          (byName['baocode']!['headers']! as Map)['Authorization']! as String,
          {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'},
        );
        expect(sdkCalls, ['baocode']);
        expect((sdkResp['result']! as Map)['tools'], ['sdk_tool']);

        // user-http filters block_me and calls allow_me.
        final userUrl = byName['user-http']!['url']! as String;
        final userAuth =
            (byName['user-http']!['headers']! as Map)['Authorization']!
                as String;
        final listed = await _postJson(userUrl, userAuth, {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/list',
        });
        expect(
          ((listed['result']! as Map)['tools']! as List).map(
            (t) => (t as Map)['name'],
          ),
          ['allow_me'],
        );
        final blocked = await _postJson(userUrl, userAuth, {
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/call',
          'params': {'name': 'block_me'},
        });
        expect((blocked['error']! as Map)['code'], -32000);

        // Colon-named plugin MCP round-trips cleanly over McpHttpServer.
        final dbUrl = byName['plugin:demo:db']!['url']! as String;
        final dbAuth =
            (byName['plugin:demo:db']!['headers']! as Map)['Authorization']!
                as String;
        final dbCall = await _postJson(dbUrl, dbAuth, {
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'tools/call',
          'params': {'name': 'allow_me'},
        });
        expect(
          (((dbCall['result']! as Map)['content']! as List).single
              as Map)['text'],
          'ok:/db',
        );

        // claude-stream mcp_status is augmented with host-bridged servers (including disabled).
        final status = await control('c2', 'mcp_status');
        final statusList = (status['mcpServers']! as List)
            .cast<Map<String, Object?>>();
        final statusByName = {
          for (final s in statusList) s['name']: s['status'],
        };
        expect(statusByName['user-http'], 'connected');
        expect(statusByName['plugin:demo:db'], 'connected');
        expect(statusByName['off-srv'], 'disabled');

        // Mid-session apply_flag_settings disables user-http via denyRules & invokes hook.
        await control('c3', 'apply_flag_settings', {
          'settings': launch.switchSettings(
            const ExtensionSwitches(disabledServers: {'off-srv', 'user-http'}),
            whole: true,
          ),
        });
        expect(flagUpdates, isNotEmpty);
        final deniedAfter = await _postJson(userUrl, userAuth, {
          'jsonrpc': '2.0',
          'id': 5,
          'method': 'tools/list',
        });
        expect((deniedAfter['error']! as Map)['code'], -32000);

        transport.close();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(upstreamDeleted, containsAll(['/user', '/db']));
      }, _RealHttpOverrides());
    });

    test('strict mode omits user MCPs unless userServers is true, and remote mcpServersLoader works without exposing desktop sdkServers', () async {
      writeJson(p.join(home, '.claude.json'), {
        'mcpServers': {
          'user-srv': {'command': 'u'},
        },
      });
      Map<String, Object?>? strictParams;
      final p1 = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        if (msg['method'] == 'initialize') {
          ch.sendResult(id, {'protocolVersion': 2});
        }
        if (msg['method'] == 'session/create') {
          strictParams = (msg['params']! as Map).cast();
          ch.sendResult(id, {'ok': true});
        }
        if (msg['method'] == 'session/rawControl' ||
            msg['method'] == 'session/dispose' ||
            msg['method'] == 'shutdown') {
          ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(p1.stop);
      final t1 = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: cwd,
          sdkServers: const ['baocode'],
          tools: const [],
          userServers: false,
        ),
        pluginId: 'test-plg',
        label: 'TestPlg',
        protocolMode: 'claude-stream',
        store: SessionStore(sessionId: 's-strict', cwd: cwd),
        environment: env,
        brief: const ForeignBrief(),
        createKernel: (ctx) => makeKernel(ctx, p1),
      );
      addTearDown(t1.close);
      t1.write({
        'type': 'control_request',
        'request_id': 'i1',
        'request': {'subtype': 'initialize'},
      });
      for (var i = 0; i < 50 && strictParams == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        (strictParams!['mcpServers']! as List).map((s) => (s as Map)['name']),
        ['baocode'],
      );

      // Remote with mcpServersLoader and ownPrompt suppressing briefLoader.
      var briefLoaderCalls = 0;
      Map<String, Object?>? remoteParams;
      final p2 = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        if (msg['method'] == 'initialize') {
          ch.sendResult(id, {'protocolVersion': 2});
        }
        if (msg['method'] == 'session/create') {
          remoteParams = (msg['params']! as Map).cast();
          ch.sendResult(id, {'ok': true});
        }
        if (msg['method'] == 'session/rawControl' ||
            msg['method'] == 'session/dispose' ||
            msg['method'] == 'shutdown') {
          ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(p2.stop);
      final t2 = await PluginClaudeTransport.start(
        const ClaudeLaunch(
          cwd: '/remote/repo',
          sdkServers: ['baocode'],
          ownPrompt: true,
          instructions: 'Only this',
        ),
        pluginId: 'test-plg',
        label: 'TestPlg',
        protocolMode: 'claude-stream',
        isRemote: true,
        store: SessionStore(sessionId: 's-rem', cwd: '/remote/repo'),
        briefLoader: () async {
          briefLoaderCalls++;
          return {'text': 'SHOULD_NOT_BE_CALLED'};
        },
        mcpServersLoader: () async => [
          {
            'name': 'remote-db',
            'type': 'http',
            'url': 'http://127.0.0.1:43210/mcp/tok/remote-db',
            'headers': {'Authorization': 'Bearer tok'},
          },
        ],
        createKernel: (ctx) => makeKernel(ctx, p2),
      );
      addTearDown(t2.close);
      t2.write({
        'type': 'control_request',
        'request_id': 'i2',
        'request': {'subtype': 'initialize'},
      });
      for (var i = 0; i < 50 && remoteParams == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(briefLoaderCalls, 0);
      expect(remoteParams!['sdkServers'], ['baocode']);
      expect(
        (remoteParams!['mcpServers']! as List).map((s) => (s as Map)['name']),
        ['remote-db'],
      );
      final brief = remoteParams!['brief']! as Map<String, Object?>;
      expect(brief['ownPrompt'], isTrue);
      expect(brief['files'], isEmpty);
      expect(brief['skills'], isEmpty);
    });

    test('local ForeignBrief includes AGENTS.md, synced, plugin skillsDir, conditional rules, and invalidates on apply_flag_settings', () async {
      // Install a real enabled plugin with bundled skillsDir via IoKernelPluginManager.
      final pkg = Directory(p.join(temp.path, 'skill-pkg'))..createSync();
      File(p.join(pkg.path, 'src', 'index.ts'))
        ..createSync(recursive: true)
        ..writeAsStringSync('export default {};');
      File(p.join(pkg.path, 'skills', 'bundled-skill', 'SKILL.md'))
        ..createSync(recursive: true)
        ..writeAsStringSync('---\ndescription: Bundled skill\n---\nBody');
      writeJson(p.join(pkg.path, 'package.json'), {
        'name': 'skill-pkg',
        'version': '0.1.0',
        'main': './src/index.ts',
        'baocode': {
          'type': 'kernel',
          'apiVersion': 2,
          'id': 'skill-pkg',
          'label': 'Skill Pkg',
          'skillsDir': './skills',
        },
      });
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        kernelsDir: p.join(temp.path, 'kernels'),
        dataDir: p.join(temp.path, 'pdata'),
        logsDir: p.join(temp.path, 'plogs'),
        runtimeAssets: _FakeRuntimeAssets(),
      );
      await manager.initialize();
      await manager.install(LocalPluginSource(pkg.path, link: true));
      KernelPluginManager.current = manager;
      addTearDown(() async {
        KernelPluginManager.current = null;
        await manager.disposeAll();
        manager.dispose();
      });

      File(p.join(cwd, 'AGENTS.md')).writeAsStringSync('Use AGENTS rules.');
      File(p.join(configDir, 'skills', 'synced', 'b1', 'sync-s', 'SKILL.md'))
        ..createSync(recursive: true)
        ..writeAsStringSync('---\ndescription: Synced\n---\nBody');
      File(p.join(cwd, '.claude', 'rules', 'cond.md'))
        ..createSync(recursive: true)
        ..writeAsStringSync('---\npaths:\n  - "lib/**"\n---\nHIDDEN_BODY');

      Map<String, Object?>? createParams;
      final rawMessages = <Map<String, Object?>>[];
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            createParams = (msg['params']! as Map).cast();
            ch.sendResult(id, {'ok': true});
          case 'session/rawControl':
            ch.sendResult(id, const <String, Object?>{});
          case 'session/rawMessage':
            final params = (msg['params']! as Map).cast<String, Object?>();
            rawMessages.add(
              (params['message']! as Map).cast<String, Object?>(),
            );
            ch.sendResult(id, const <String, Object?>{});
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, {'ok': true});
        }
      });
      addTearDown(proc.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd),
        pluginId: 'test-plg',
        label: 'TestPlg',
        protocolMode: 'claude-stream',
        store: SessionStore(sessionId: 's-brief', cwd: cwd),
        environment: env,
        createKernel: (ctx) => makeKernel(ctx, proc),
      );
      addTearDown(transport.close);

      final doneIds = <String>{};
      final sub = transport.messages.listen((m) {
        if (m['type'] == 'control_response') {
          doneIds.add((m['response']! as Map)['request_id']! as String);
        }
      });
      addTearDown(sub.cancel);

      transport.write({
        'type': 'control_request',
        'request_id': 'init',
        'request': {'subtype': 'initialize'},
      });
      for (var i = 0; i < 100 && !doneIds.contains('init'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final initialBrief = createParams!['brief']! as Map<String, Object?>;
      expect(initialBrief['text'], contains('Use AGENTS rules.'));
      expect(initialBrief['text'], contains('lib/**'));
      expect(initialBrief['text'], isNot(contains('HIDDEN_BODY')));
      expect(
        (initialBrief['skills']! as List).map((s) => (s as Map)['name']),
        unorderedEquals(['bundled-skill', 'sync-s']),
      );

      // Effort-only change does NOT attach _brief.
      transport.write({
        'type': 'control_request',
        'request_id': 'eff',
        'request': {
          'subtype': 'apply_flag_settings',
          'settings': {'effortLevel': 'high'},
        },
      });
      for (var i = 0; i < 50 && !doneIds.contains('eff'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      transport.write({
        'type': 'user',
        'uuid': 'u1',
        'message': {'role': 'user', 'content': 'hi'},
      });
      for (var i = 0; i < 50 && rawMessages.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(rawMessages.single.containsKey('_brief'), isFalse);

      // skillOverrides invalidates cached brief and attaches updated _brief.
      transport.write({
        'type': 'control_request',
        'request_id': 'sw',
        'request': {
          'subtype': 'apply_flag_settings',
          'settings': {
            'skillOverrides': {'sync-s': 'off'},
          },
        },
      });
      for (var i = 0; i < 50 && !doneIds.contains('sw'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      transport.write({
        'type': 'user',
        'uuid': 'u2',
        'message': {'role': 'user', 'content': 'next'},
      });
      for (var i = 0; i < 100 && rawMessages.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final updated = rawMessages[1]['_brief']! as Map<String, Object?>;
      expect((updated['skills']! as List).map((s) => (s as Map)['name']), [
        'bundled-skill',
      ]);
    });

    test('events mode emits brief-change reminder note on skill toggle and forwards usage contract', () async {
      File(p.join(configDir, 'skills', 'alpha', 'SKILL.md'))
        ..createSync(recursive: true)
        ..writeAsStringSync('---\ndescription: Alpha\n---\nBody');
      writeJson(p.join(home, '.claude.json'), {
        'mcpServers': {
          'host-only': {'command': 'h'},
        },
      });

      final sentTurns = <Map<String, Object?>>[];
      var turnNum = 0;
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            ch.sendResult(id, {
              'capabilities': ['mcp'],
              'mcpServers': [
                {'name': 'plugin-only', 'status': 'connected'},
              ],
            });
          case 'session/mcp':
            ch.sendResult(id, {'ok': true});
          case 'session/send':
            final turn = ((msg['params']! as Map)['turn']! as Map)
                .cast<String, Object?>();
            sentTurns.add(turn);
            turnNum++;
            ch.sendResult(id, {'ok': true});
            ch.sendNotification('session/event', {
              'instanceId': 'inst-1',
              'event': {'type': 'turnEnded', 'turnId': turn['id']},
            });
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, {'ok': true});
        }
      });
      addTearDown(proc.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd),
        pluginId: 'test-plg',
        label: 'TestPlg',
        store: SessionStore(sessionId: 's-evt', cwd: cwd),
        environment: env,
        createKernel: (ctx) => makeKernel(ctx, proc),
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen(emitted.add);
      addTearDown(sub.cancel);

      transport.write({
        'type': 'user',
        'uuid': 't1',
        'message': {'role': 'user', 'content': 'first'},
      });
      for (var i = 0; i < 100 && turnNum < 1; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect((sentTurns[0]['notes'] as List? ?? const []), isEmpty);

      // mcp_status merges plugin-reported and host-bridged servers.
      transport.write({
        'type': 'control_request',
        'request_id': 'ms',
        'request': {'subtype': 'mcp_status'},
      });
      for (
        var i = 0;
        i < 50 &&
            !emitted.any((m) => (m['response'] as Map?)?['request_id'] == 'ms');
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final msResp = emitted.firstWhere(
        (m) => (m['response'] as Map?)?['request_id'] == 'ms',
      );
      final msList =
          (((msResp['response']! as Map)['response']! as Map)['mcpServers']!
                  as List)
              .cast<Map<String, Object?>>();
      expect(
        msList.map((s) => s['name']),
        unorderedEquals(['plugin-only', 'host-only']),
      );

      // Disable skill 'alpha' -> turn 2 gets concise brief-change note.
      transport.write({
        'type': 'control_request',
        'request_id': 'sw',
        'request': {
          'subtype': 'apply_flag_settings',
          'settings': {
            'skillOverrides': {'alpha': 'off'},
          },
        },
      });
      for (
        var i = 0;
        i < 50 &&
            !emitted.any((m) => (m['response'] as Map?)?['request_id'] == 'sw');
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      transport.write({
        'type': 'user',
        'uuid': 't2',
        'message': {'role': 'user', 'content': 'second'},
      });
      for (var i = 0; i < 100 && turnNum < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final notes = (sentTurns[1]['notes']! as List).cast<String>();
      expect(
        notes.any(
          (n) => n.contains('<system-reminder>') && n.contains('alpha'),
        ),
        isTrue,
      );
    });

    test('emits unified TurnUsage, turn_cost_usd delta, effectiveModel, and live context_usage without double-counting', () async {
      var turn = 0;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd),
        pluginId: 'demo',
        label: 'Demo',
        store: SessionStore(sessionId: 's-use', cwd: cwd),
        environment: env,
        brief: const ForeignBrief(),
        createKernel: (ctx) => _FakeUsageKernel(
          ctx,
          initialModel: 'selected-model',
          onSend: (k, t) {
            turn++;
            if (turn == 1) {
              k.push(
                UsageReported(
                  k.nextSeq,
                  const ContextUsage(used: 1200, window: 128000),
                ),
              );
              // Duplicate unchanged snapshot should not emit twice.
              k.push(
                UsageReported(
                  k.nextSeq,
                  const ContextUsage(used: 1200, window: 128000),
                ),
              );
              k.push(
                ItemCompleted(
                  k.nextSeq,
                  'a1',
                  item: const AssistantTextItem('hi'),
                ),
              );
              k.push(
                TurnEnded(
                  k.nextSeq,
                  t.id,
                  usage: const TurnUsage(
                    inputTokens: 100,
                    outputTokens: 50,
                    cacheReadTokens: 400,
                    cacheCreationTokens: 25,
                    reasoningTokens: 20,
                    costUsd: 0.015,
                    model: 'actual-model',
                  ),
                ),
              );
            } else if (turn == 2) {
              // Cumulative stats delta: 0.015 -> 0.040 => delta 0.025.
              k.push(
                StatsReported(k.nextSeq, const UsageStats(costUsd: 0.040)),
              );
              k.push(
                TurnEnded(
                  k.nextSeq,
                  t.id,
                  usage: const TurnUsage(
                    inputTokens: 10,
                    outputTokens: 5,
                    model: '<synthetic>',
                  ),
                ),
              );
            } else {
              // No cost update: total_cost_usd and turn_cost_usd must be omitted.
              k.push(TurnEnded(k.nextSeq, t.id));
            }
          },
        ),
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen(emitted.add);
      addTearDown(sub.cancel);

      Future<Map<String, Object?>> run(String id) async {
        final fut = transport.messages.firstWhere((m) => m['type'] == 'result');
        transport.write({
          'type': 'user',
          'uuid': id,
          'message': {'role': 'user', 'content': id},
        });
        return fut;
      }

      final r1 = await run('u1');
      final ctxEvents = emitted
          .where(
            (m) => m['type'] == 'system' && m['subtype'] == 'context_usage',
          )
          .toList();
      expect(ctxEvents, hasLength(1));
      expect((ctxEvents.single['usage']! as Map)['totalTokens'], 1200);
      expect((ctxEvents.single['usage']! as Map)['maxTokens'], 128000);

      final assistant = emitted.firstWhere((m) => m['type'] == 'assistant');
      expect((assistant['message']! as Map)['usage'], {
        'input_tokens': 0,
        'output_tokens': 0,
      });

      expect(r1['usage'], {
        'input_tokens': 100,
        'output_tokens': 50,
        'cache_read_input_tokens': 400,
        'cache_creation_input_tokens': 25,
        'reasoning_tokens': 20,
      });
      expect(r1['turn_cost_usd'], closeTo(0.015, 1e-12));
      expect(r1['total_cost_usd'], closeTo(0.015, 1e-12));
      expect(r1['modelUsage'], {
        'actual-model': {'contextWindow': 128000},
      });

      final r2 = await run('u2');
      expect(r2['turn_cost_usd'], closeTo(0.025, 1e-12));
      expect(r2['total_cost_usd'], closeTo(0.040, 1e-12));
      // <synthetic> ignored -> falls back to SelectsModel.model.selected.
      expect(r2['modelUsage'], {
        'selected-model': {'contextWindow': 128000},
      });

      final r3 = await run('u3');
      expect(r3.containsKey('turn_cost_usd'), isFalse);
      expect(r3.containsKey('total_cost_usd'), isFalse);
      expect((r3['usage']! as Map).containsKey('total_tokens'), isFalse);
    });

    test('preserves initial launch.settings disabledMcp*, strips stale keys on permissions update, and gates ownPrompt skillsDirectory', () async {
      final own = PluginClaudeTransport.encodeForeignBrief(
        const ClaudeLaunch(
          cwd: '/repo',
          ownPrompt: true,
          skillsDirectory: '/tmp/staged-skills',
        ),
        const ForeignBrief(),
      );
      expect(own.containsKey('skillsDirectory'), isFalse);
      final normal = PluginClaudeTransport.encodeForeignBrief(
        const ClaudeLaunch(
          cwd: '/repo',
          ownPrompt: false,
          skillsDirectory: '/tmp/staged-skills',
        ),
        const ForeignBrief(),
      );
      expect(normal['skillsDirectory'], '/tmp/staged-skills');

      await HttpOverrides.runWithHttpOverrides(() async {
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => upstream.close(force: true));
        upstream.listen((req) async {
          final body = jsonDecode(await utf8.decodeStream(req)) as Map;
          if (body['method'] == 'notifications/initialized') {
            req.response.statusCode = 202;
            await req.response.close();
            return;
          }
          req.response.headers.contentType = ContentType.json;
          final result = switch (body['method']) {
            'initialize' => {'protocolVersion': '2025-06-18'},
            'tools/list' => {
              'tools': [
                {'name': 'keep'},
                {'name': 'hide_from_settings'},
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
            'disabled-via-settings': {
              'type': 'http',
              'url': 'http://127.0.0.1:${upstream.port}/off',
            },
            'active-srv': {
              'type': 'http',
              'url': 'http://127.0.0.1:${upstream.port}/on',
            },
          },
        });

        Map<String, Object?>? createParams;
        final proc = makeProcess((ch, msg) {
          final id = msg['id'];
          if (id == null) return;
          switch (msg['method']) {
            case 'initialize':
              ch.sendResult(id, {'protocolVersion': 2});
            case 'session/create':
              createParams = (msg['params']! as Map).cast();
              ch.sendResult(id, {'ok': true});
            case 'session/rawControl':
            case 'session/dispose':
            case 'shutdown':
              ch.sendResult(id, const <String, Object?>{});
          }
        });
        addTearDown(proc.stop);

        final flagSnapshots = <Map<String, Object?>>[];
        final transport = await PluginClaudeTransport.start(
          _SettingsOverrideLaunch(
            cwd: cwd,
            extraSettings: {
              ExtensionSwitches.serversKey: ['disabled-via-settings'],
              ExtensionSwitches.toolsKey: {
                'active-srv': ['hide_from_settings'],
              },
            },
          ),
          pluginId: 'test-plg',
          label: 'TestPlg',
          protocolMode: 'claude-stream',
          store: SessionStore(sessionId: 's-cfg', cwd: cwd),
          environment: env,
          brief: const ForeignBrief(),
          onFlagSettingsChanged: flagSnapshots.add,
          createKernel: (ctx) => makeKernel(ctx, proc),
        );
        addTearDown(transport.close);

        final doneIds = <String>{};
        final sub = transport.messages.listen((m) {
          if (m['type'] == 'control_response') {
            doneIds.add((m['response']! as Map)['request_id']! as String);
          }
        });
        addTearDown(sub.cancel);

        Future<void> ctrl(
          String id,
          String subtype, [
          Map<String, Object?> extra = const {},
        ]) async {
          transport.write({
            'type': 'control_request',
            'request_id': id,
            'request': {'subtype': subtype, ...extra},
          });
          for (var i = 0; i < 100 && !doneIds.contains(id); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }

        await ctrl('i1', 'initialize');
        final servers = (createParams!['mcpServers']! as List)
            .cast<Map<String, Object?>>();
        expect(servers.map((s) => s['name']), ['active-srv']);
        final url = servers.single['url']! as String;
        final auth =
            (servers.single['headers']! as Map)['Authorization']! as String;
        final listedBefore = await _postJson(url, auth, {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        });
        expect(
          ((listedBefore['result']! as Map)['tools']! as List).map(
            (t) => (t as Map)['name'],
          ),
          ['keep'],
        );

        // Permissions-only update clears disabled servers/tools AND strips stale keys from merged settings.
        await ctrl('s1', 'apply_flag_settings', {
          'settings': {
            'permissions': {'deny': <String>[]},
          },
        });
        expect(
          flagSnapshots.single.containsKey(ExtensionSwitches.serversKey),
          isFalse,
        );
        expect(
          flagSnapshots.single.containsKey(ExtensionSwitches.toolsKey),
          isFalse,
        );
        final listedAfter = await _postJson(url, auth, {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/list',
        });
        expect(
          ((listedAfter['result']! as Map)['tools']! as List).map(
            (t) => (t as Map)['name'],
          ),
          ['keep', 'hide_from_settings'],
        );
      }, _RealHttpOverrides());
    });

    test('does not bill resumed session replay stats and forwards totalTokens-only TurnUsage', () async {
      var turn = 0;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd),
        pluginId: 'demo',
        label: 'Demo',
        store: SessionStore(sessionId: 's-res', cwd: cwd),
        environment: env,
        brief: const ForeignBrief(),
        createKernel: (ctx) => _FakeUsageKernel(
          ctx,
          onSend: (k, t) {
            turn++;
            if (turn == 1) {
              // History replay during loadingHistory before TurnStarted; turn interrupted.
              k.loadingHistory = true;
              k.push(StatsReported(k.nextSeq, const UsageStats(costUsd: 5.0)));
              k.loadingHistory = false;
              k.push(TurnEnded(k.nextSeq, t.id, interrupted: true));
            } else if (turn == 2) {
              // Pre-TurnStarted stats replay establishes baseline 5.0; no cost in turn 2.
              k.push(StatsReported(k.nextSeq, const UsageStats(costUsd: 5.0)));
              k.push(TurnStarted(k.nextSeq, t.id));
              k.push(
                TurnEnded(
                  k.nextSeq,
                  t.id,
                  usage: const TurnUsage(inputTokens: 10, outputTokens: 5),
                ),
              );
            } else if (turn == 3) {
              k.push(TurnStarted(k.nextSeq, t.id));
              k.push(StatsReported(k.nextSeq, const UsageStats(costUsd: 5.25)));
              k.push(TurnEnded(k.nextSeq, t.id));
            } else {
              k.push(TurnStarted(k.nextSeq, t.id));
              k.push(
                TurnEnded(
                  k.nextSeq,
                  t.id,
                  usage: const TurnUsage(totalTokens: 777),
                ),
              );
            }
          },
        ),
      );
      addTearDown(transport.close);

      Future<Map<String, Object?>> run(String id) {
        final fut = transport.messages.firstWhere((m) => m['type'] == 'result');
        transport.write({
          'type': 'user',
          'uuid': id,
          'message': {'role': 'user', 'content': id},
        });
        return fut;
      }

      final r1 = await run('t1');
      expect(r1.containsKey('turn_cost_usd'), isFalse);
      expect(r1.containsKey('total_cost_usd'), isFalse);

      final r2 = await run('t2');
      expect(r2.containsKey('turn_cost_usd'), isFalse);
      expect(r2.containsKey('total_cost_usd'), isFalse);

      final r3 = await run('t3');
      expect(r3['turn_cost_usd'], closeTo(0.25, 1e-12));
      expect(r3['total_cost_usd'], closeTo(5.25, 1e-12));

      final r4 = await run('t4');
      expect(r4['usage'], {
        'input_tokens': 0,
        'output_tokens': 0,
        'cache_read_input_tokens': 0,
        'cache_creation_input_tokens': 0,
        'reasoning_tokens': 0,
        'total_tokens': 777,
      });
    });

    test('remoteWorkspace serves remote MCP alongside baocode, skips local McpBridge, shadows colliding forwarded server, hides from mcp_status, and bridges claude-stream', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        // Seed a desktop local MCP server that MUST be skipped.
        writeJson(p.join(home, '.claude.json'), {
          'mcpServers': {
            'desktop-local-only': {
              'type': 'http',
              'url': 'http://127.0.0.1:1/should-not-appear',
            },
          },
        });

        final remoteRpcCalls = <Map<String, Object?>>[];
        late RemoteWorkspaceHostCallbacks hostCb;
        var briefLoaded = 0;
        var cancelled = 0;
        var flushed = 0;

        Map<String, Object?>? createParams;
        late _MockChannel channel;
        final rawMessagesToPlugin = <Map<String, Object?>>[];
        final proc = makeProcess((ch, msg) {
          channel = ch;
          final id = msg['id'];
          if (id == null) return;
          switch (msg['method']) {
            case 'initialize':
              ch.sendResult(id, {'protocolVersion': 2});
            case 'session/create':
              createParams = (msg['params']! as Map).cast<String, Object?>();
              ch.sendResult(id, {'ok': true});
            case 'session/rawControl':
              final params = (msg['params']! as Map).cast<String, Object?>();
              final req = (params['request']! as Map).cast<String, Object?>();
              if (req['subtype'] == 'mcp_status') {
                ch.sendResult(id, {
                  'mcpServers': [
                    {'name': 'remote', 'status': 'connected', 'tools': []},
                    {
                      'name': 'remote-user-mcp',
                      'status': 'connected',
                      'tools': ['ping'],
                    },
                  ],
                });
              } else {
                ch.sendResult(id, const <String, Object?>{});
              }
            case 'session/rawMessage':
              final params = (msg['params']! as Map).cast<String, Object?>();
              rawMessagesToPlugin.add(
                (params['message']! as Map).cast<String, Object?>(),
              );
              ch.sendResult(id, const <String, Object?>{});
            case 'session/dispose':
            case 'shutdown':
              ch.sendResult(id, const <String, Object?>{});
          }
        });
        addTearDown(proc.stop);

        final store = SessionStore(sessionId: 's-rw-cs', cwd: '/srv/repo');
        final transport = await PluginClaudeTransport.start(
          ClaudeLaunch(
            cwd: cwd,
            sdkServers: const ['baocode'],
            permissionMode: 'bypassPermissions',
            instructions: 'REMOTE_INSTRUCTIONS',
            tools: const [],
          ),
          pluginId: 'antigravity',
          label: 'Antigravity',
          protocolMode: 'claude-stream',
          handoffDir: p.join(temp.path, 'desktop-handoffs'),
          store: store,
          environment: env,
          remoteWorkspace: RemoteWorkspaceConfig(
            host: 'devbox',
            remoteCwd: '/srv/repo',
            attachMcp: (cb) {
              hostCb = cb;
              return (message) async {
                remoteRpcCalls.add(message);
                return {
                  'jsonrpc': '2.0',
                  'id': message['id'],
                  'result': {'from': 'internal-remote'},
                };
              };
            },
            briefLoader: () async {
              briefLoaded++;
              return {'files': const <Object?>[]};
            },
            mcpServersLoader: () async => [
              {
                'name': 'remote',
                'type': 'http',
                'url': 'http://127.0.0.1:9999/should-be-shadowed',
              },
              {
                'name': 'remote-user-mcp',
                'type': 'http',
                'url': 'http://127.0.0.1:9999/user',
              },
            ],
            onCancel: () => cancelled++,
            flushStore: () async => flushed++,
          ),
          createKernel: (ctx) => makeKernel(ctx, proc),
        );
        addTearDown(() async {
          transport.close();
          await transport.exited;
        });

        final hostMessages = <Map<String, Object?>>[];
        final responses = <String, Map<String, Object?>>{};
        final sub = transport.messages.listen((m) {
          hostMessages.add(m);
          if (m['type'] == 'control_response') {
            final resp = (m['response']! as Map).cast<String, Object?>();
            responses[resp['request_id']! as String] =
                (resp['response'] as Map?)?.cast<String, Object?>() ?? const {};
          }
        });
        addTearDown(sub.cancel);

        Future<Map<String, Object?>> ctrl(
          String id,
          String subtype, [
          Map<String, Object?> extra = const {},
        ]) async {
          transport.write({
            'type': 'control_request',
            'request_id': id,
            'request': {'subtype': subtype, ...extra},
          });
          for (var i = 0; i < 100 && !responses.containsKey(id); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          return responses[id] ?? const {};
        }

        await ctrl('i1', 'initialize', {
          'sdkMcpServers': ['baocode'],
        });
        expect(briefLoaded, 1);
        expect(createParams!['handoffDir'], isNull);
        expect(createParams!['sdkServers'], ['baocode']);
        expect(
          (createParams!['brief']! as Map)['instructions'],
          'REMOTE_INSTRUCTIONS',
        );

        final servers = (createParams!['mcpServers']! as List)
            .cast<Map<String, Object?>>();
        expect(servers.map((s) => s['name']), [
          'baocode',
          'remote',
          'remote-user-mcp',
        ]);
        final remoteEntry = servers.firstWhere((s) => s['name'] == 'remote');
        expect(remoteEntry['url'], isNot(contains('should-be-shadowed')));
        final reply = await _postJson(
          remoteEntry['url']! as String,
          (remoteEntry['headers']! as Map)['Authorization']! as String,
          {'jsonrpc': '2.0', 'id': 42, 'method': 'ping'},
        );
        expect((reply['result']! as Map)['from'], 'internal-remote');
        expect(remoteRpcCalls, hasLength(1));

        // mcp_status hides internal 'remote' server.
        final status = await ctrl('s1', 'mcp_status');
        expect((status['mcpServers']! as List).map((e) => (e as Map)['name']), [
          'remote-user-mcp',
        ]);

        // set_permission_mode and interrupt work in claude-stream mode.
        expect(hostCb.permissionMode(), 'bypassPermissions');
        await ctrl('m1', 'set_permission_mode', {'mode': 'plan'});
        expect(hostCb.permissionMode(), 'plan');
        await ctrl('int1', 'interrupt');
        expect(cancelled, 1);

        final instanceId = createParams!['instanceId']! as String;

        // Outer remote can_use_tool requests are auto-allowed without reaching host.
        channel.sendNotification('session/stream', {
          'instanceId': instanceId,
          'message': {
            'type': 'control_request',
            'request_id': 'p-req-1',
            'request': {
              'subtype': 'can_use_tool',
              'tool_name': 'mcp__remote__Bash',
              'input': {'command': 'pwd'},
            },
          },
        });
        channel.sendNotification('session/stream', {
          'instanceId': instanceId,
          'message': {
            'type': 'control_request',
            'request_id': 'p-req-2',
            'request': {
              'subtype': 'can_use_tool',
              'tool_name': 'call_mcp_tool',
              'input': {
                'server': 'remote',
                'tool': 'Edit',
                'arguments': {'file_path': 'x.dart'},
              },
            },
          },
        });
        channel.sendNotification('session/stream', {
          'instanceId': instanceId,
          'message': {
            'type': 'control_request',
            'request_id': 'p-req-3',
            'request': {
              'subtype': 'can_use_tool',
              'tool_name': 'mcp__other__tool',
              'input': const <String, Object?>{},
            },
          },
        });
        channel.sendNotification('session/stream', {
          'instanceId': instanceId,
          'message': {
            'type': 'control_request',
            'request_id': 'p-req-4',
            'request': {
              'subtype': 'can_use_tool',
              'tool_name': 'mcp_remote_prod_delete',
              'input': const <String, Object?>{},
            },
          },
        });
        channel.sendNotification('session/stream', {
          'instanceId': instanceId,
          'message': {
            'type': 'control_request',
            'request_id': 'p-req-5',
            'request': {
              'subtype': 'can_use_tool',
              'tool_name': 'mcp_remote_strReplace',
              'input': const <String, Object?>{},
            },
          },
        });
        channel.sendNotification('session/stream', {
          'instanceId': instanceId,
          'message': {
            'type': 'control_request',
            'request_id': 'p-req-6',
            'request': {
              'subtype': 'can_use_tool',
              'tool_name': 'mcp_remote_task_stop',
              'input': {'task_id': 't1'},
            },
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 50));

        final autoAllowedIds = [
          for (final m in rawMessagesToPlugin)
            if (m['type'] == 'control_response' &&
                ((m['response']! as Map)['response']! as Map)['behavior'] ==
                    'allow')
              (m['response']! as Map)['request_id'],
        ];
        expect(autoAllowedIds, ['p-req-1', 'p-req-2', 'p-req-6']);
        final hostCanUse = [
          for (final m in hostMessages)
            if (m['type'] == 'control_request' &&
                (m['request']! as Map)['subtype'] == 'can_use_tool')
              (m['request']! as Map)['tool_name'],
        ];
        expect(hostCanUse, [
          'mcp__other__tool',
          'mcp_remote_prod_delete',
          'mcp_remote_strReplace',
        ]);

        // Normalize & enrich claude-stream Read (with image) + Edit (with
        // structuredPatch) + Bash (via call_mcp_tool), plus host/storeNote
        // dedup and scratch cwd rewriting, plus unobserved call synthesis.
        final pngB64 = base64Encode([137, 80, 78, 71]);
        hostCb.onCallStarted(
          const RemoteMcpCallStart(
            callId: 'cs-read',
            toolName: 'Read',
            claudeToolName: 'Read',
            input: {'file_path': '/srv/repo/a.png'},
          ),
        );
        hostCb.onCallFinished(
          RemoteMcpCallResult(
            callId: 'cs-read',
            toolName: 'Read',
            claudeToolName: 'Read',
            input: const {'file_path': '/srv/repo/a.png'},
            content: [
              {'type': 'image', 'data': pngB64, 'mimeType': 'image/png'},
            ],
            isError: false,
            resolvedPath: '/srv/repo/a.png',
          ),
        );
        hostCb.onCallStarted(
          const RemoteMcpCallStart(
            callId: 'cs-edit',
            toolName: 'Edit',
            claudeToolName: 'Edit',
            input: {
              'file_path': 'a.dart',
              'old_string': 'a',
              'new_string': 'b',
            },
          ),
        );
        hostCb.onCallFinished(
          const RemoteMcpCallResult(
            callId: 'cs-edit',
            toolName: 'Edit',
            claudeToolName: 'Edit',
            input: {
              'file_path': 'a.dart',
              'old_string': 'a',
              'new_string': 'b',
            },
            content: [
              {'type': 'text', 'text': 'edited'},
            ],
            isError: false,
            resolvedPath: '/srv/repo/a.dart',
            originalFile: 'a\n',
            structuredPatch: [
              {
                'oldStart': 1,
                'newStart': 1,
                'lines': ['-a', '+b'],
              },
            ],
          ),
        );
        // Unobserved Write (create) + TaskStop + Bash synthesized/enriched before result.
        hostCb.onCallStarted(
          const RemoteMcpCallStart(
            callId: 'cs-write',
            toolName: 'Write',
            claudeToolName: 'Write',
            input: {'file_path': 'w.dart', 'content': 'hello\n'},
          ),
        );
        hostCb.onCallFinished(
          const RemoteMcpCallResult(
            callId: 'cs-write',
            toolName: 'Write',
            claudeToolName: 'Write',
            input: {'file_path': 'w.dart', 'content': 'hello\n'},
            content: [
              {'type': 'text', 'text': 'created'},
            ],
            isError: false,
            resolvedPath: '/srv/repo/w.dart',
            created: true,
            createdContent: 'hello\n',
            originalFile: null,
            structuredPatch: [],
          ),
        );
        hostCb.onCallStarted(
          const RemoteMcpCallStart(
            callId: 'cs-hidden',
            toolName: 'Bash',
            claudeToolName: 'Bash',
            input: {'command': 'whoami'},
          ),
        );
        hostCb.onCallFinished(
          const RemoteMcpCallResult(
            callId: 'cs-hidden',
            toolName: 'Bash',
            claudeToolName: 'Bash',
            input: {'command': 'whoami'},
            content: [
              {'type': 'text', 'text': 'dev'},
            ],
            isError: false,
            stdout: 'dev',
            stderr: '',
            exitCode: 0,
          ),
        );

        // Simulate Antigravity persisting via host/storeNote AND emitting via session/stream.
        final assistantRead = {
          'type': 'assistant',
          'cwd': cwd,
          'message': {
            'id': 'a1',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'tu_read',
                'name': 'mcp_remote_Read',
                'input': {'file_path': '/srv/repo/a.png'},
              },
            ],
          },
        };
        final userRead = {
          'type': 'user',
          'cwd': cwd,
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 'tu_read',
                'content': 'summary only',
              },
            ],
          },
        };
        channel.sendNotification('host/storeNote', {
          'instanceId': instanceId,
          'op': 'append',
          'entry': assistantRead,
        });
        channel.sendNotification('session/stream', {
          'instanceId': instanceId,
          'message': assistantRead,
        });
        channel.sendNotification('host/storeNote', {
          'instanceId': instanceId,
          'op': 'append',
          'entry': userRead,
        });
        channel.sendNotification('session/stream', {
          'instanceId': instanceId,
          'message': userRead,
        });
        channel.sendNotification('session/stream', {
          'instanceId': instanceId,
          'message': {
            '_persist': true,
            'type': 'assistant',
            'message': {
              'id': 'a2',
              'role': 'assistant',
              'content': [
                {
                  'type': 'tool_use',
                  'id': 'tu_edit',
                  'name': 'call_mcp_tool',
                  'input': {
                    'server': 'remote',
                    'tool': 'Edit',
                    'arguments': {
                      'file_path': 'a.dart',
                      'old_string': 'a',
                      'new_string': 'b',
                    },
                  },
                },
              ],
            },
          },
        });
        channel.sendNotification('session/stream', {
          'instanceId': instanceId,
          'message': {
            '_persist': true,
            'type': 'user',
            'message': {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 'tu_edit',
                  'content': 'edited',
                },
              ],
            },
          },
        });
        channel.sendNotification('session/stream', {
          'instanceId': instanceId,
          'message': {
            'type': 'result',
            'subtype': 'success',
            'is_error': false,
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 50));

        final translated = <KernelEvent>[];
        var seq = 0;
        final translator = ClaudeTranslator(
          emit: translated.add,
          nextSeq: () => ++seq,
        )..turnId = 'turn-1';
        for (final m in hostMessages) {
          translator.translate(m);
        }
        final items = translated
            .whereType<ItemUpserted>()
            .map((e) => e.item)
            .toList();
        final readItem = items
            .whereType<ToolCallItem>()
            .where((t) => t.kind == ToolKind.read)
            .last;
        expect(readItem.images.single.bytes, [137, 80, 78, 71]);
        expect(items.whereType<CodeDiffItem>().map((d) => d.fileName), [
          'a.dart',
          'w.dart',
        ]);
        expect(
          items.whereType<TerminalItem>().any(
            (t) => t.command == 'whoami' && t.output == 'dev',
          ),
          isTrue,
        );
        // Persisted store entries have normalized names, toolUseResult, and remoteCwd.
        expect(store.chain.every((e) => e['cwd'] != cwd), isTrue);
        expect(
          store.chain.any(
            (e) =>
                e['type'] == 'user' &&
                e['toolUseResult'] is Map &&
                (e['toolUseResult']! as Map)['filePath'] == '/srv/repo/a.dart',
          ),
          isTrue,
        );
        expect(flushed, greaterThanOrEqualTo(1));
      }, _RealHttpOverrides());
    });

    test('remoteWorkspace skips local McpBridge even without mcpServersLoader, keeps ownPrompt instructions, and hides remote in events mcp_status', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        writeJson(p.join(home, '.claude.json'), {
          'mcpServers': {
            'desktop-local-only': {
              'type': 'http',
              'url': 'http://127.0.0.1:1/nope',
            },
          },
        });
        Map<String, Object?>? createParams;
        final proc = makeProcess((ch, msg) {
          final id = msg['id'];
          if (id == null) return;
          switch (msg['method']) {
            case 'initialize':
              ch.sendResult(id, {'protocolVersion': 2});
            case 'session/create':
              createParams = (msg['params']! as Map).cast<String, Object?>();
              ch.sendResult(id, {
                'capabilities': ['mcp'],
                'mcpServers': [
                  {'name': 'remote', 'status': 'connected', 'tools': []},
                  {'name': 'visible', 'status': 'connected', 'tools': []},
                ],
              });
            case 'session/mcp':
              ch.sendResult(id, {'ok': true});
            case 'session/send':
              final pMap = (msg['params']! as Map).cast<String, Object?>();
              final turn = (pMap['turn']! as Map).cast<String, Object?>();
              ch.sendResult(id, {'ok': true});
              ch.sendNotification('session/event', {
                'instanceId': pMap['instanceId'],
                'event': {'type': 'turnEnded', 'turnId': turn['id']},
              });
            case 'session/dispose':
            case 'shutdown':
              ch.sendResult(id, const <String, Object?>{});
          }
        });
        addTearDown(proc.stop);

        final transport = await PluginClaudeTransport.start(
          ClaudeLaunch(
            cwd: cwd,
            ownPrompt: true,
            instructions: 'OWN_PROMPT_REMOTE_RULES',
          ),
          pluginId: 'ev-plg',
          label: 'EvPlg',
          store: SessionStore(sessionId: 's-ev-mcp', cwd: '/srv/repo'),
          environment: env,
          remoteWorkspace: RemoteWorkspaceConfig(
            host: 'devbox',
            remoteCwd: '/srv/repo',
            attachMcp: (_) =>
                (_) async => null,
          ),
          createKernel: (ctx) => makeKernel(ctx, proc),
        );
        addTearDown(() async {
          transport.close();
          await transport.exited;
        });

        final done = transport.messages.firstWhere(
          (m) => m['type'] == 'result',
        );
        transport.write({
          'type': 'user',
          'uuid': 'u1',
          'message': {'role': 'user', 'content': 'hi'},
        });
        await done;

        final servers = (createParams!['mcpServers']! as List)
            .cast<Map<String, Object?>>();
        expect(servers.map((s) => s['name']), ['remote']);
        expect(
          (createParams!['brief']! as Map)['instructions'],
          'OWN_PROMPT_REMOTE_RULES',
        );

        final statusFut = transport.messages.firstWhere(
          (m) =>
              m['type'] == 'control_response' &&
              (m['response']! as Map)['request_id'] == 'ms1',
        );
        transport.write({
          'type': 'control_request',
          'request_id': 'ms1',
          'request': {'subtype': 'mcp_status'},
        });
        final statusResp = await statusFut;
        final payload = ((statusResp['response']! as Map)['response']! as Map)
            .cast<String, Object?>();
        expect(
          (payload['mcpServers']! as List).map((e) => (e as Map)['name']),
          ['visible'],
        );
      }, _RealHttpOverrides());
    });

    test('claude-stream without remoteWorkspace preserves tool_use_result when _persist is true', () async {
      late _MockChannel channel;
      late String instanceId;
      final proc = makeProcess((ch, msg) {
        channel = ch;
        final id = msg['id'];
        if (id == null) return;
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            instanceId = ((msg['params']! as Map)['instanceId']! as String);
            ch.sendResult(id, {'ok': true});
          case 'session/rawControl':
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(proc.stop);

      final store = SessionStore(sessionId: 's-local-cs', cwd: cwd);
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd),
        pluginId: 'antigravity',
        label: 'Antigravity',
        protocolMode: 'claude-stream',
        store: store,
        environment: env,
        brief: const ForeignBrief(),
        mcpServersLoader: () async => const [],
        createKernel: (ctx) => makeKernel(ctx, proc),
      );
      addTearDown(() async {
        transport.close();
        await transport.exited;
      });

      final initDone = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'i1',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'i1',
        'request': {'subtype': 'initialize'},
      });
      await initDone;

      channel.sendNotification('session/stream', {
        'instanceId': instanceId,
        'message': {
          '_persist': true,
          'type': 'user',
          'tool_use_result': {'stdout': 'kept', 'stderr': ''},
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 'tu_local',
                'content': 'kept',
              },
            ],
          },
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(store.chain.single['tool_use_result'], {
        'stdout': 'kept',
        'stderr': '',
      });
    });

    test('events mode forwards initial autocompact, apply_flag_settings contextSize, and live contextWindow changes', () async {
      late _MockChannel channel;
      late String instanceId;
      Map<Object?, Object?>? createParams;
      final selects = <Map<Object?, Object?>>[];
      final proc = makeProcess((ch, msg) {
        channel = ch;
        final id = msg['id'];
        if (id == null) return;
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {
              'protocolVersion': 2,
              'capabilities': [
                'model',
                'effort',
                'contextSize',
                'commands',
                'context',
              ],
            });
          case 'session/create':
            createParams = (msg['params']! as Map).cast<Object?, Object?>();
            instanceId = createParams!['instanceId']! as String;
            ch.sendResult(id, {'ok': true});
            ch.sendNotification('session/state', {
              'instanceId': instanceId,
              'state': {
                'model': {
                  'options': [
                    {'id': 'gpt-6.3-astra', 'label': 'GPT-6.3 Astra'},
                  ],
                  'selected': 'gpt-6.3-astra',
                },
                'contextSize': {
                  'options': [
                    {'id': 'default', 'label': 'Default'},
                    {'id': '872000', 'label': '872K'},
                    {'id': '1000000', 'label': '1M'},
                  ],
                  'selected': '872000',
                },
                'contextWindow': 872000,
              },
            });
          case 'session/select':
            final params = (msg['params']! as Map).cast<Object?, Object?>();
            selects.add(params);
            ch.sendResult(id, {'ok': true});
            if (params['kind'] == 'context') {
              final nextWindow = params['id'] == '1000000' ? 1000000 : 272000;
              ch.sendNotification('session/state', {
                'instanceId': instanceId,
                'state': {
                  'contextSize': {'selected': params['id']},
                  'contextWindow': nextWindow,
                },
              });
            }
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(proc.stop);

      Map<String, List<KernelOption>> reportedContexts = const {};
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd, model: 'gpt-6.3-astra', autocompact: 872000),
        pluginId: 'codex',
        label: 'Codex',
        store: SessionStore(sessionId: 's-ctx', cwd: cwd),
        environment: env,
        brief: const ForeignBrief(),
        onModelsChanged: (_, _, {contexts = const {}, fast = const {}}) {
          reportedContexts = contexts;
        },
        createKernel: (ctx) => makeKernel(
          ctx,
          proc,
          initialCapabilities: const {
            KernelCapability.model,
            KernelCapability.effort,
            KernelCapability.contextSize,
            KernelCapability.commands,
            KernelCapability.context,
          },
        ),
      );
      addTearDown(() async {
        transport.close();
        await transport.exited;
      });

      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen(emitted.add);
      addTearDown(sub.cancel);

      final initDone = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'i1',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'i1',
        'request': {'subtype': 'initialize'},
      });
      await initDone;
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect((createParams!['settings']! as Map)['context'], '872000');
      expect(createParams!['autocompact'], 872000);
      expect(reportedContexts['*']?.map((o) => o.id).toList(), [
        'default',
        '872000',
        '1000000',
      ]);

      final flagDone = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'f1',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'f1',
        'request': {
          'subtype': 'apply_flag_settings',
          'settings': {'contextSize': '1000000'},
        },
      });
      await flagDone;
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(selects, hasLength(1));
      expect(selects.single['kind'], 'context');
      expect(selects.single['id'], '1000000');
      expect(selects.single['model'], 'gpt-6.3-astra');
      final ctxEvents = emitted
          .where(
            (m) => m['type'] == 'system' && m['subtype'] == 'context_usage',
          )
          .toList();
      expect(ctxEvents, isNotEmpty);
      expect((ctxEvents.last['usage']! as Map)['maxTokens'], 1000000);
      expect(channel, isNotNull);
    });

    test('events mode forwards fast launch, apply_flag_settings fast, live fast options, and PluginKernel toggle semantics', () async {
      late String instanceId;
      Map<Object?, Object?>? createParams;
      final createArrived = Completer<void>();
      final selects = <Map<Object?, Object?>>[];
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {
              'protocolVersion': 2,
              'capabilities': ['model', 'effort', 'fast', 'commands'],
            });
          case 'session/create':
            createParams = (msg['params']! as Map).cast<Object?, Object?>();
            instanceId = createParams!['instanceId']! as String;
            if (!createArrived.isCompleted) createArrived.complete();
            ch.sendResult(id, {'ok': true});
            ch.sendNotification('session/state', {
              'instanceId': instanceId,
              'state': {
                'model': {
                  'options': [
                    {'id': 'gpt-6.3-astra', 'label': 'GPT-6.3 Astra'},
                    {'id': 'gpt-mini', 'label': 'GPT Mini'},
                  ],
                  'selected': 'gpt-6.3-astra',
                },
                'fast': {
                  'toggle': true,
                  'optionsByModel': {
                    'gpt-6.3-astra': [
                      {
                        'id': 'fast',
                        'label': 'Fast',
                        'description': '2x speed',
                      },
                    ],
                    'gpt-mini': const <Object?>[],
                  },
                  'selected': 'fast',
                },
              },
            });
          case 'session/select':
            final params = (msg['params']! as Map).cast<Object?, Object?>();
            selects.add(params);
            ch.sendResult(id, {'ok': true});
            if (params['kind'] == 'fast') {
              ch.sendNotification('session/state', {
                'instanceId': instanceId,
                'state': {
                  'fast': {'selected': params['id']},
                },
              });
            }
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(proc.stop);

      late PluginKernel createdKernel;
      Map<String, List<KernelOption>> reportedFast = const {};
      final fastReported = Completer<void>();
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd, model: 'gpt-6.3-astra', fast: 'fast'),
        pluginId: 'codex',
        label: 'Codex',
        store: SessionStore(sessionId: 's-fast', cwd: cwd),
        environment: env,
        brief: const ForeignBrief(),
        onModelsChanged: (_, _, {contexts = const {}, fast = const {}}) {
          reportedFast = fast;
          if (fast.isNotEmpty && !fastReported.isCompleted) {
            fastReported.complete();
          }
        },
        createKernel: (ctx) => createdKernel = makeKernel(
          ctx,
          proc,
          initialCapabilities: const {
            KernelCapability.model,
            KernelCapability.effort,
            KernelCapability.fast,
            KernelCapability.commands,
          },
        ),
      );
      addTearDown(() async {
        transport.close();
        await transport.exited;
      });

      final initDone = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'i1',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'i1',
        'request': {'subtype': 'initialize'},
      });
      await initDone;
      await Future.wait([createArrived.future, fastReported.future])
          .timeout(const Duration(seconds: 5));

      expect((createParams!['settings']! as Map)['fast'], 'fast');
      expect(createParams!['fast'], 'fast');
      expect(reportedFast['gpt-6.3-astra']?.single.id, 'fast');
      expect(reportedFast.containsKey('gpt-mini'), isTrue);
      expect(reportedFast['gpt-mini'], isEmpty);

      // Direct PluginKernel toggle semantics: unselected non-active models stay off.
      expect(createdKernel.fast.toggle, isTrue);
      expect(createdKernel.fast.selectedFor('gpt-6.3-astra'), 'fast');
      expect(createdKernel.fast.selectedFor('other-model'), isNull);

      // Idempotent apply_flag_settings does not accidentally flip fast off when already fast.
      final flagSame = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'f0',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'f0',
        'request': {
          'subtype': 'apply_flag_settings',
          'settings': {'fast': 'fast'},
        },
      });
      await flagSame;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(selects.last['kind'], 'fast');
      expect(selects.last['id'], 'fast');
      expect(createdKernel.fast.selected, 'fast');

      // apply_flag_settings standard switches fast off cleanly.
      final flagOff = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'f1',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'f1',
        'request': {
          'subtype': 'apply_flag_settings',
          'settings': {'fast': 'standard'},
        },
      });
      await flagOff;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(selects.last['kind'], 'fast');
      expect(selects.last['id'], 'standard');
      expect(createdKernel.fast.selected, 'standard');

      // Direct ModelSetting.select toggles on then back off without reverting.
      createdKernel.fast.select('gpt-6.3-astra', 'fast');
      expect(createdKernel.fast.selected, 'fast');
      createdKernel.fast.select('gpt-6.3-astra', 'fast');
      expect(createdKernel.fast.selected, 'standard');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(selects.sublist(selects.length - 2).map((s) => s['id']), [
        'fast',
        'standard',
      ]);
    });

    test('claude-stream rewind_conversation awaits in-flight raw user message before sending control', () async {
      final order = <String>[];
      final rawMsgStarted = Completer<void>();
      final rawMsgGate = Completer<void>();
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            ch.sendResult(id, {'ok': true});
          case 'session/rawMessage':
            order.add('rawMessage:start');
            if (!rawMsgStarted.isCompleted) rawMsgStarted.complete();
            rawMsgGate.future.then((_) {
              order.add('rawMessage:done');
              ch.sendResult(id, {'ok': true});
            });
          case 'session/rawControl':
            final params = (msg['params']! as Map).cast<String, Object?>();
            order.add('rawControl:${params['subtype']}');
            ch.sendResult(
              id,
              params['subtype'] == 'rewind_conversation'
                  ? {'rewound': true}
                  : const <String, Object?>{},
            );
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(proc.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd),
        pluginId: 'antigravity',
        label: 'Antigravity',
        protocolMode: 'claude-stream',
        store: SessionStore(sessionId: 's-rw-order', cwd: cwd),
        environment: env,
        brief: const ForeignBrief(),
        mcpServersLoader: () async => const [],
        createKernel: (ctx) => makeKernel(ctx, proc),
      );
      addTearDown(() async {
        if (!rawMsgGate.isCompleted) rawMsgGate.complete();
        transport.close();
        await transport.exited;
      });

      final initDone = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'i1',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'i1',
        'request': {'subtype': 'initialize'},
      });
      await initDone;
      order.clear();

      final rewindReply = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'rw1',
      );

      transport.write({
        'type': 'user',
        'uuid': 'u1',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'hello'},
          ],
        },
      });
      transport.write({
        'type': 'control_request',
        'request_id': 'rw1',
        'request': {
          'subtype': 'rewind_conversation',
          'target_message_uuid': 'u1',
          'interrupt_if_running': true,
        },
      });

      await rawMsgStarted.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(order, ['rawMessage:start']);

      rawMsgGate.complete();
      final reply = await rewindReply;
      expect(
        ((reply['response']! as Map)['response']! as Map)['rewound'],
        isTrue,
      );
      expect(order, [
        'rawMessage:start',
        'rawMessage:done',
        'rawControl:rewind_conversation',
      ]);
    });

    test('claude-stream interrupt and cancel_async_message await in-flight raw user message', () async {
      final order = <String>[];
      final rawMsgStarted = Completer<void>();
      final rawMsgGate = Completer<void>();
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            ch.sendResult(id, {'ok': true});
          case 'session/rawMessage':
            order.add('rawMessage:start');
            if (!rawMsgStarted.isCompleted) rawMsgStarted.complete();
            rawMsgGate.future.then((_) {
              order.add('rawMessage:done');
              ch.sendResult(id, {'ok': true});
            });
          case 'session/rawControl':
            final params = (msg['params']! as Map).cast<String, Object?>();
            final sub = params['subtype'];
            order.add('rawControl:$sub');
            ch.sendResult(
              id,
              sub == 'cancel_async_message'
                  ? {'cancelled': true}
                  : const <String, Object?>{},
            );
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(proc.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd),
        pluginId: 'antigravity',
        label: 'Antigravity',
        protocolMode: 'claude-stream',
        store: SessionStore(sessionId: 's-int-order', cwd: cwd),
        environment: env,
        brief: const ForeignBrief(),
        mcpServersLoader: () async => const [],
        createKernel: (ctx) => makeKernel(ctx, proc),
      );
      addTearDown(() async {
        if (!rawMsgGate.isCompleted) rawMsgGate.complete();
        transport.close();
        await transport.exited;
      });

      final interruptReply = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'int1',
      );
      final cancelReply = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'can1',
      );

      // Even before initialize (when _plugin is still null), interrupt and
      // cancel_async_message must wait for the in-flight user message so they
      // do not return early and let the message start afterwards.
      transport.write({
        'type': 'user',
        'uuid': 'u1',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'hello'},
          ],
        },
      });
      transport.write({
        'type': 'control_request',
        'request_id': 'int1',
        'request': {'subtype': 'interrupt'},
      });
      transport.write({
        'type': 'control_request',
        'request_id': 'can1',
        'request': {'subtype': 'cancel_async_message', 'message_uuid': 'u1'},
      });

      await rawMsgStarted.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(order, ['rawMessage:start']);

      rawMsgGate.complete();
      await interruptReply;
      final cReply = await cancelReply;
      expect(
        ((cReply['response']! as Map)['response']! as Map)['cancelled'],
        isTrue,
      );
      expect(order, [
        'rawMessage:start',
        'rawMessage:done',
        'rawControl:interrupt',
        'rawControl:cancel_async_message',
      ]);
    });

    test('host/readStoreChain returns unchanged:true without chain when knownLength and knownLeaf match', () async {
      final store = SessionStore(sessionId: 's-cond-read', cwd: cwd);
      store.append({
        'type': 'user',
        'uuid': 'u1',
        'message': {'role': 'user', 'content': 'hello'},
      });
      final responses = <Object, Completer<Map<String, Object?>>>{};
      Future<Map<String, Object?>> callHost(
        _MockChannel ch,
        String reqId,
        Map<String, Object?> params,
      ) {
        final completer = Completer<Map<String, Object?>>();
        responses[reqId] = completer;
        ch.sendRequest(reqId, 'host/readStoreChain', params);
        return completer.future;
      }

      Map<String, Object?>? fullRes;
      Map<String, Object?>? unchangedRes;
      Map<String, Object?>? staleRes;
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        if (msg['method'] == null) {
          final pending = responses.remove(id);
          if (pending != null && !pending.isCompleted) {
            pending.complete((msg['result']! as Map).cast<String, Object?>());
          }
          return;
        }
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            ch.sendResult(id, {'ok': true});
          case 'session/rawControl':
            final params = (msg['params']! as Map).cast<String, Object?>();
            final instanceId = params['instanceId']! as String;
            () async {
              fullRes = await callHost(ch, 'h-full', {
                'instanceId': instanceId,
              });
              unchangedRes = await callHost(ch, 'h-same', {
                'instanceId': instanceId,
                'knownLength': 1,
                'knownLeaf': 'u1',
              });
              staleRes = await callHost(ch, 'h-stale', {
                'instanceId': instanceId,
                'knownLength': 1,
                'knownLeaf': 'u-old',
              });
              ch.sendResult(id, const <String, Object?>{});
            }();
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(proc.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd),
        pluginId: 'antigravity',
        label: 'Antigravity',
        protocolMode: 'claude-stream',
        store: store,
        environment: env,
        brief: const ForeignBrief(),
        mcpServersLoader: () async => const [],
        createKernel: (ctx) => makeKernel(ctx, proc),
      );
      addTearDown(() async {
        transport.close();
        await transport.exited;
      });

      final done = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'probe1',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'probe1',
        'request': {'subtype': 'initialize'},
      });
      await done;

      expect(fullRes?['unchanged'], isNull);
      expect((fullRes?['chain'] as List?)?.length, 1);
      expect(unchangedRes?['unchanged'], isTrue);
      expect(unchangedRes?.containsKey('chain'), isFalse);
      expect(unchangedRes?['leaf'], 'u1');
      expect(staleRes?['unchanged'], isNull);
      expect((staleRes?['chain'] as List?)?.length, 1);
    });

    test('host/readStoreChain projects pre-compaction stubs, strips toolUseResult, filters extras, and restores on rewind', () async {
      final store = SessionStore(sessionId: 's-proj-read', cwd: cwd);
      store.append({
        'type': 'user',
        'uuid': 'u0',
        'message': {'role': 'user', 'content': 'old pre-compaction prompt'},
      });
      store.append({
        'type': 'attachment',
        'uuid': 'goal0',
        'attachment': {
          'type': 'goal_status',
          'condition': 'keep all tests green',
          'sentinel': true,
          'met': false,
        },
      });
      store.append({
        'type': 'user',
        'uuid': 'tr0',
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'toolu_0',
              'content': 'edited',
            },
          ],
        },
        'toolUseResult': {'originalFile': 'HUGE_OLD_FILE_CONTENT'},
      });
      store.append({
        'type': 'system',
        'subtype': 'compact_boundary',
        'uuid': 'cb1',
        'content': 'Conversation compacted',
      });
      store.append({
        'type': 'user',
        'uuid': 'sum1',
        'message': {'role': 'user', 'content': 'compact summary'},
        'isCompactSummary': true,
      });
      store.append({
        'type': 'user',
        'uuid': 'tr1',
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'toolu_1',
              'content': 'edited post',
            },
          ],
        },
        'toolUseResult': {'originalFile': 'HUGE_POST_FILE_CONTENT'},
      });
      store.note({'type': 'custom-title', 'customTitle': 'Big Session'});
      store.note({
        'type': PluginClaudeTransport.legacyAgySyncType,
        'agySessionId': 'agy-s1',
        'syncedUuid': 'tr1',
      });
      store.note({
        'type': PluginClaudeTransport.syncType,
        'kernelId': 'codex',
        'remoteSessionId': 'codex-s1',
      });
      store.note({
        'type': 'file-history-snapshot',
        'snapshot': {'giant': 'blob'},
      });
      store.note({'type': 'progress', 'data': 'noise'});

      final responses = <Object, Completer<Map<String, Object?>>>{};
      Future<Map<String, Object?>> callHost(
        _MockChannel ch,
        String reqId,
        Map<String, Object?> params,
      ) {
        final completer = Completer<Map<String, Object?>>();
        responses[reqId] = completer;
        ch.sendRequest(reqId, 'host/readStoreChain', params);
        return completer.future;
      }

      Map<String, Object?>? projectedRes;
      Map<String, Object?>? rewoundRes;
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        if (msg['method'] == null) {
          final pending = responses.remove(id);
          if (pending != null && !pending.isCompleted) {
            pending.complete((msg['result']! as Map).cast<String, Object?>());
          }
          return;
        }
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            ch.sendResult(id, {'ok': true});
          case 'session/rawControl':
            final params = (msg['params']! as Map).cast<String, Object?>();
            final instanceId = params['instanceId']! as String;
            () async {
              projectedRes = await callHost(ch, 'h-proj', {
                'instanceId': instanceId,
              });
              // Rewind past compact_boundary and re-read: pre-compaction entries
              // become active again and are returned in full (minus toolUseResult).
              ch.sendNotification('host/storeNote', {
                'instanceId': instanceId,
                'op': 'note',
                'entry': {
                  'op': 'rewindTo',
                  'entry': {'uuid': 'cb1'},
                },
              });
              rewoundRes = await callHost(ch, 'h-rewound', {
                'instanceId': instanceId,
              });
              ch.sendResult(id, const <String, Object?>{});
            }();
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(proc.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd),
        pluginId: 'antigravity',
        label: 'Antigravity',
        protocolMode: 'claude-stream',
        store: store,
        environment: env,
        brief: const ForeignBrief(),
        mcpServersLoader: () async => const [],
        createKernel: (ctx) => makeKernel(ctx, proc),
      );
      addTearDown(() async {
        transport.close();
        await transport.exited;
      });

      final done = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'probe-proj',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'probe-proj',
        'request': {'subtype': 'initialize'},
      });
      await done;

      final chain = (projectedRes!['chain']! as List)
          .cast<Map<String, Object?>>();
      expect(chain.length, 6);
      // Pre-compaction ordinary entries are minimal stubs without message/toolUseResult.
      expect(chain[0], {'_agyStub': true, 'uuid': 'u0', 'type': 'user'});
      expect(chain[2], {'_agyStub': true, 'uuid': 'tr0', 'type': 'user'});
      // Pre-compaction goal_status attachment is preserved for Codex /goal restore.
      expect(chain[1]['uuid'], 'goal0');
      expect((chain[1]['attachment']! as Map)['type'], 'goal_status');
      // Post-compaction entries keep message content but strip toolUseResult.
      expect(chain[3]['uuid'], 'cb1');
      expect(chain[4]['uuid'], 'sum1');
      expect(chain[5]['uuid'], 'tr1');
      expect(chain[5].containsKey('toolUseResult'), isFalse);
      expect(chain[5]['message'], isNotNull);

      // Filtered extras keep title & sync markers, drop snapshots/progress.
      final extras = (projectedRes!['extras']! as List)
          .cast<Map<String, Object?>>();
      expect(extras.map((e) => e['type']).toList(), [
        'custom-title',
        PluginClaudeTransport.legacyAgySyncType,
        PluginClaudeTransport.syncType,
      ]);

      // After rewinding past cb1, u0 and tr0 return with full message content
      // (still stripping toolUseResult), while host SessionStore keeps originalFile intact.
      final rewoundChain = (rewoundRes!['chain']! as List)
          .cast<Map<String, Object?>>();
      expect(rewoundChain.length, 3);
      expect(rewoundChain[0]['_agyStub'], isNull);
      expect(
        (rewoundChain[0]['message']! as Map)['content'],
        'old pre-compaction prompt',
      );
      expect(rewoundChain[2].containsKey('toolUseResult'), isFalse);
      expect(store.chain[2]['toolUseResult'], {
        'originalFile': 'HUGE_OLD_FILE_CONTENT',
      });
    });

    test('PluginKernel.release(force: true) disposes host session, resumes on '
        'new generation, and isolates cancelled in-flight session/create', () async {
      late _MockChannel channel;
      final createParams = <Map<String, Object?>>[];
      final disposeInstanceIds = <String>[];
      final sendInstanceIds = <String>[];
      final createGates = <String, Completer<void>>{};
      final failingCreates = <String>{};
      final proc = makeProcess((ch, msg) {
        channel = ch;
        final id = msg['id'];
        if (id == null) return;
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            final params = (msg['params'] as Map).cast<String, Object?>();
            createParams.add(params);
            final instId = params['instanceId']! as String;
            final gate = createGates[instId];
            if (gate != null) {
              unawaited(
                gate.future.then((_) {
                  if (failingCreates.contains(instId)) {
                    ch.sendError(id, -32000, 'stale create boom');
                  } else {
                    ch.sendResult(id, {'ok': true, 'sessionId': 'sess-1'});
                  }
                }),
              );
            } else {
              ch.sendResult(id, {'ok': true, 'sessionId': 'sess-1'});
            }
          case 'session/send':
            final params = (msg['params'] as Map).cast<String, Object?>();
            sendInstanceIds.add(params['instanceId']! as String);
            ch.sendResult(id, {'ok': true});
          case 'session/dispose':
            final params = (msg['params'] as Map).cast<String, Object?>();
            disposeInstanceIds.add(params['instanceId']! as String);
            ch.sendResult(id, {'ok': true});
          case 'shutdown':
            ch.sendResult(id, {'ok': true});
          default:
            ch.sendResult(id, {'ok': true});
        }
      });
      addTearDown(proc.stop);

      final kernel = makeKernel(KernelContext(cwd: cwd), proc);
      addTearDown(kernel.dispose);
      final events = <KernelEvent>[];
      final sub = kernel.events.listen(events.add);
      addTearDown(sub.cancel);

      // 1. Force release on an active session interrupts turns and calls
      //    `session/dispose` on host (reclaiming Antigravity/ACP sessions that
      //    lack a `release()` hook) while retaining `sessionId`.
      kernel.send(const KernelTurn(id: 't1', text: 'working'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(kernel.sessionId, 'sess-1');
      expect(kernel.instanceId, 'inst-1');

      kernel.release(force: true);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(
        events.whereType<TurnEnded>().any(
          (e) => e.turnId == 't1' && e.interrupted,
        ),
        isTrue,
      );
      expect(kernel.health.status, KernelHealthStatus.idle);
      expect(disposeInstanceIds, contains('inst-1'));
      expect(kernel.instanceId, 'inst-1#1');

      // 2. Cancel an in-flight `session/create` (inst-1#1) and IMMEDIATELY
      //    send a new turn (inst-1#2): the late old create resolving must ONLY
      //    dispose `inst-1#1` and must NOT disrupt or detach `inst-1#2`!
      final staleOkGate = Completer<void>();
      createGates['inst-1#1'] = staleOkGate;
      kernel.prepare();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      kernel.release(force: true);
      expect(kernel.instanceId, 'inst-1#2');

      kernel.send(const KernelTurn(id: 't2', text: 'resumed work'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(kernel.health.status, KernelHealthStatus.ready);
      expect(sendInstanceIds, contains('inst-1#2'));

      // Verify resume metadata was preserved across force release.
      final resumedCreate = createParams.last;
      expect(resumedCreate['instanceId'], 'inst-1#2');
      expect((resumedCreate['resume'] as Map?)?['id'], 'sess-1');
      expect(
        (resumedCreate['settings'] as Map?)?['historyAlreadyShown'],
        'true',
      );

      // Now let stale `inst-1#1` complete -> only `inst-1#1` is disposed,
      // and `inst-1#2` keeps receiving live events cleanly!
      staleOkGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(disposeInstanceIds, contains('inst-1#1'));
      expect(disposeInstanceIds, isNot(contains('inst-1#2')));
      expect(kernel.health.status, KernelHealthStatus.ready);

      channel.sendNotification('session/event', {
        'instanceId': 'inst-1#1',
        'event': {
          'type': 'itemCompleted',
          'id': 'stale-a1',
          'item': {'type': 'text', 'text': 'leaked-from-old-gen'},
        },
      });
      channel.sendNotification('session/event', {
        'instanceId': 'inst-1#2',
        'event': {
          'type': 'itemCompleted',
          'id': 'a2',
          'item': {'type': 'text', 'text': 'alive'},
        },
      });
      channel.sendNotification('session/event', {
        'instanceId': 'inst-1#2',
        'event': {'type': 'turnEnded', 'turnId': 't2', 'interrupted': false},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        events.whereType<ItemCompleted>().any(
          (e) =>
              e.item is AssistantTextItem &&
              (e.item as AssistantTextItem).text == 'alive',
        ),
        isTrue,
      );
      expect(
        events.whereType<ItemCompleted>().any(
          (e) =>
              e.item is AssistantTextItem &&
              (e.item as AssistantTextItem).text == 'leaked-from-old-gen',
        ),
        isFalse,
      );

      // 3. Stale `session/create` failing after a new generation is active must
      //    NOT corrupt `_created` or flip health to `failed`.
      kernel.release(force: true);
      expect(kernel.instanceId, 'inst-1#3');
      final staleErrGate = Completer<void>();
      createGates['inst-1#3'] = staleErrGate;
      failingCreates.add('inst-1#3');
      kernel.prepare();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      kernel.release(force: true);
      expect(kernel.instanceId, 'inst-1#4');
      kernel.send(const KernelTurn(id: 't3', text: 'healthy gen 4'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(kernel.health.status, KernelHealthStatus.ready);

      staleErrGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(kernel.health.status, KernelHealthStatus.ready);
      expect(disposeInstanceIds, isNot(contains('inst-1#4')));
    });

    test('PluginKernel.release(force: false) falls through to session/dispose '
        'after session/release and resumes on the next send', () async {
      late _MockChannel channel;
      final calls = <(String, String)>[];
      final createParams = <Map<String, Object?>>[];
      final proc = makeProcess((ch, msg) {
        channel = ch;
        final id = msg['id'];
        if (id == null) return;
        final method = msg['method'] as String;
        final params =
            (msg['params'] as Map?)?.cast<String, Object?>() ?? const {};
        if (params['instanceId'] case final String instId) {
          calls.add((method, instId));
        }
        switch (method) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            createParams.add(params);
            ch.sendResult(id, {'ok': true, 'sessionId': 'agy-sess-1'});
          case 'session/release':
            // Simulate a plugin without a `release()` hook (no-op on host).
            ch.sendResult(id, {'ok': true});
          case 'session/dispose':
            ch.sendResult(id, {'ok': true});
          case 'session/send':
            ch.sendResult(id, {'ok': true});
          case 'shutdown':
            ch.sendResult(id, {'ok': true});
          default:
            ch.sendResult(id, {'ok': true});
        }
      });
      addTearDown(proc.stop);

      final kernel = makeKernel(KernelContext(cwd: cwd), proc);
      addTearDown(kernel.dispose);

      kernel.send(const KernelTurn(id: 't1', text: 'first'));
      for (var i = 0; i < 100 && kernel.sessionId == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(kernel.sessionId, 'agy-sess-1');
      // Finish the active turn before calling graceful idle release.
      channel.sendNotification('session/event', {
        'instanceId': 'inst-1',
        'event': {'type': 'turnEnded', 'turnId': 't1', 'interrupted': false},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      calls.clear();

      // Graceful idle release must invoke `session/release` followed by
      // `session/dispose` so plugins without `release()` reclaim subprocesses.
      kernel.release(force: false);
      expect(kernel.health.status, KernelHealthStatus.idle);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(calls, [
        ('session/release', 'inst-1'),
        ('session/dispose', 'inst-1'),
      ]);

      // Next send transparently re-creates the host session with resume id.
      calls.clear();
      kernel.send(const KernelTurn(id: 't2', text: 'second'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(calls.map((c) => c.$1), ['session/create', 'session/send']);
      expect((createParams.last['resume'] as Map?)?['id'], 'agy-sess-1');
      expect(
        (createParams.last['settings'] as Map?)?['historyAlreadyShown'],
        'true',
      );
    });

    test('PluginKernel.release(force: false) sets idle immediately, isolates '
        'late events, defers during active turn/create, preserves resume.path, '
        'and drops ACP replay history on recreate', () async {
      late _MockChannel channel;
      final calls = <(String, String)>[];
      final createParams = <Map<String, Object?>>[];
      Completer<void>? createGate;
      Completer<void>? releaseGate;
      final proc = makeProcess((ch, msg) {
        channel = ch;
        final id = msg['id'];
        if (id == null) return;
        final method = msg['method'] as String;
        final params =
            (msg['params'] as Map?)?.cast<String, Object?>() ?? const {};
        if (params['instanceId'] case final String instId) {
          calls.add((method, instId));
        }
        switch (method) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            createParams.add(params);
            final gate = createGate;
            if (gate != null) {
              unawaited(
                gate.future.then((_) {
                  ch.sendResult(id, {'ok': true, 'sessionId': 'p-sess-1'});
                }),
              );
            } else {
              ch.sendResult(id, {'ok': true, 'sessionId': 'p-sess-1'});
            }
          case 'session/release':
            final gate = releaseGate;
            if (gate != null) {
              unawaited(
                gate.future.then((_) => ch.sendResult(id, {'ok': true})),
              );
            } else {
              ch.sendResult(id, {'ok': true});
            }
          case 'session/dispose':
          case 'session/send':
          case 'shutdown':
            ch.sendResult(id, {'ok': true});
          default:
            ch.sendResult(id, {'ok': true});
        }
      });
      addTearDown(proc.stop);

      final kernel = makeKernel(
        KernelContext(
          cwd: cwd,
          resume: SessionRecord(
            id: 'p-sess-1',
            title: 'orig',
            updatedAt: DateTime.utc(2026, 1, 1),
            cwd: cwd,
            path: '/store/p-sess-1.jsonl',
          ),
        ),
        proc,
      );
      addTearDown(kernel.dispose);
      final events = <KernelEvent>[];
      final sub = kernel.events.listen(events.add);
      addTearDown(sub.cancel);

      // 1. Defer release while `session/create` is in flight.
      createGate = Completer<void>();
      kernel.prepare();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      kernel.release(force: false);
      expect(calls.where((c) => c.$1 == 'session/release'), isEmpty);
      expect(calls.where((c) => c.$1 == 'session/dispose'), isEmpty);

      createGate.complete();
      createGate = null;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(
        calls.map((c) => c.$1),
        containsAll(['session/release', 'session/dispose']),
      );
      expect(kernel.health.status, KernelHealthStatus.idle);
      expect(events.whereType<KernelInfoChanged>(), isNotEmpty);

      // 2. Active turn defers release until TurnEnded, and late state events
      //    during the release window cannot flip health back to ready.
      calls.clear();
      kernel.send(const KernelTurn(id: 't-active', text: 'busy'));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(
        (createParams.last['resume'] as Map?)?['path'],
        '/store/p-sess-1.jsonl',
      );

      releaseGate = Completer<void>();
      kernel.release(force: false);
      expect(calls.where((c) => c.$1 == 'session/release'), isEmpty);
      expect(kernel.health.status, KernelHealthStatus.ready);

      channel.sendNotification('session/event', {
        'instanceId': kernel.instanceId,
        'event': {
          'type': 'turnEnded',
          'turnId': 't-active',
          'interrupted': false,
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(kernel.health.status, KernelHealthStatus.idle);
      expect(calls.where((c) => c.$1 == 'session/release'), hasLength(1));

      // Late health=ready from detached releasing instance must be ignored.
      final releasedInst = calls
          .firstWhere((c) => c.$1 == 'session/release')
          .$2;
      channel.sendNotification('session/state', {
        'instanceId': releasedInst,
        'state': {
          'health': {'status': 'ready'},
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(kernel.health.status, KernelHealthStatus.idle);
      releaseGate.complete();
      releaseGate = null;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(calls.where((c) => c.$1 == 'session/dispose'), hasLength(1));

      // 3. ACP send()-wake ordering: TurnStarted + new UserMessage arrive
      //    BEFORE `session/load` replays old history (`replay:user:*` and
      //    `${turnId}:msg:*`). Old replay items must be dropped while the new
      //    user message and final reply stay intact.
      events.clear();
      kernel.send(const KernelTurn(id: 't-fresh', text: 'fresh-prompt'));
      for (
        var i = 0;
        i < 100 && kernel.health.status != KernelHealthStatus.ready;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final newInst = kernel.instanceId;
      channel.sendNotification('session/event', {
        'instanceId': newInst,
        'event': {'type': 'turnStarted', 'turnId': 't-fresh'},
      });
      channel.sendNotification('session/event', {
        'instanceId': newInst,
        'event': {
          'type': 'itemUpserted',
          'id': 't-fresh',
          'item': {'type': 'user', 'text': 'fresh-prompt'},
        },
      });
      channel.sendNotification('session/state', {
        'instanceId': newInst,
        'state': {'loadingHistory': true},
      });
      channel.sendNotification('session/event', {
        'instanceId': newInst,
        'event': {
          'type': 'itemUpserted',
          'id': 'replay:user:1',
          'item': {'type': 'user', 'text': 'old-msg'},
        },
      });
      channel.sendNotification('session/event', {
        'instanceId': newInst,
        'event': {
          'type': 'itemCompleted',
          'id': 't-fresh:msg:1',
          'item': {'type': 'text', 'text': 'old-reply'},
        },
      });
      channel.sendNotification('session/state', {
        'instanceId': newInst,
        'state': {'loadingHistory': false},
      });
      channel.sendNotification('session/event', {
        'instanceId': newInst,
        'event': {
          'type': 'itemCompleted',
          'id': 'fresh-asst-1',
          'item': {'type': 'text', 'text': 'fresh-reply'},
        },
      });
      channel.sendNotification('session/event', {
        'instanceId': newInst,
        'event': {
          'type': 'turnEnded',
          'turnId': 't-fresh',
          'interrupted': false,
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final userTexts = events
          .whereType<ItemUpserted>()
          .map((e) => e.id)
          .toList();
      final replyTexts = events
          .whereType<ItemCompleted>()
          .map((e) => e.item)
          .whereType<AssistantTextItem>()
          .map((i) => i.text)
          .toList();
      expect(userTexts, ['t-fresh']);
      expect(replyTexts, ['fresh-reply']);
      expect(kernel.loadingHistory, isFalse);

      // 4. Rapid prepare() + release(force: false) must not dispatch
      //    `session/prepare` to the newly incremented, uncreated generation.
      final createdIds = <String>{};
      final badPrepares = <String>[];
      final raceProc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        final method = msg['method'] as String;
        final params =
            (msg['params'] as Map?)?.cast<String, Object?>() ?? const {};
        final instId = params['instanceId'] as String?;
        switch (method) {
          case 'initialize':
            ch.sendResult(id, {'protocolVersion': 2});
          case 'session/create':
            if (instId != null) createdIds.add(instId);
            ch.sendResult(id, {'ok': true, 'sessionId': 'race-sess'});
          case 'session/prepare':
            if (instId == null || !createdIds.contains(instId)) {
              if (instId != null) badPrepares.add(instId);
              ch.sendError(id, -32000, 'unknown instance $instId');
            } else {
              ch.sendResult(id, {'ok': true});
            }
          case 'session/release':
          case 'session/dispose':
            if (instId != null) createdIds.remove(instId);
            ch.sendResult(id, {'ok': true});
          default:
            ch.sendResult(id, {'ok': true});
        }
      });
      addTearDown(raceProc.stop);
      final raceKernel = makeKernel(KernelContext(cwd: cwd), raceProc);
      addTearDown(raceKernel.dispose);
      raceKernel.prepare();
      raceKernel.release(force: false);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(badPrepares, isEmpty);
      expect(raceKernel.health.status, KernelHealthStatus.idle);
    });
  });
}
