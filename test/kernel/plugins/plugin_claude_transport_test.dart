import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart' show AgentPaths, SessionStore;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/widgets/kernel_switch_block.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_registry.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/kernel/plugins/plugin_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_process.dart';
import 'package:baocode/kernel/queued_messages.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:baocode/models/model_providers.dart' show ModelProviders;
import 'package:baocode/remote/remote_plugin_setup_card.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _RealHttpOverrides extends HttpOverrides {}

class _ObservedPluginProcess extends PluginProcess {
  _ObservedPluginProcess({
    required super.pluginId,
    required super.pluginDir,
    required super.entryPath,
    required super.pluginDataDir,
    required super.logsDir,
    required super.channelFactory,
  });

  Future<Object?>? firstRecovery;

  @override
  Future<Object?> request(
    String method, [
    Object? params,
    Duration? timeout,
    Future<void>? cancel,
  ]) {
    final response = super.request(method, params, timeout, cancel);
    if (method == 'session/mcp') {
      if (params case {
        'action': 'reconnect',
        'hostBindingId': final String _,
      }) {
        firstRecovery ??= response;
      }
    }
    return response;
  }
}

class _FakePluginKernel
    with KernelEventSource
    implements
        AgentKernel,
        DynamicCapabilities,
        SelectsModel,
        SelectsMode,
        SelectsPermission,
        SelectsEffort,
        AcceptsImages,
        ProvidesCommands,
        RenamesSession,
        ManagesMcpServers {
  _FakePluginKernel(
    this.context, {
    Set<KernelCapability>? capabilities,
    List<KernelOption> models = const [],
    List<KernelOption> permissions = const [],
    List<KernelOption> modes = const [],
    List<KernelOption> efforts = const [],
    this.onSend,
  }) : _capabilities =
           capabilities ??
           {
             KernelCapability.model,
             KernelCapability.mode,
             KernelCapability.permission,
             KernelCapability.effort,
             KernelCapability.images,
             KernelCapability.commands,
             KernelCapability.rename,
             KernelCapability.mcp,
           },
       _sessionId = context.resume?.id {
    _model.options = models;
    _permission.options = permissions;
    _mode.options = modes;
    _effort = _FakeModelSetting(
      efforts,
      (m, id) => selectedEfforts.add((m, id)),
    );
  }

  final KernelContext context;
  final Set<KernelCapability> _capabilities;
  final void Function(_FakePluginKernel kernel, KernelTurn turn)? onSend;

  final List<KernelTurn> sentTurns = [];
  final List<(String, InteractionAnswer)> answers = [];
  final List<String> selectedModels = [];
  final List<String> selectedPermissions = [];
  final List<String> selectedModes = [];
  final List<(String, String)> selectedEfforts = [];
  final List<String> renamedTo = [];
  final List<String> authenticatedMcpServers = [];
  bool cancelled = false;
  bool disposed = false;
  String? _sessionId;
  KernelHealth _health = KernelHealth.ready;

  late final LocalChoice _model = LocalChoice(
    const [],
    selected: context.settings['model'],
    onChanged: selectedModels.add,
  );
  late final LocalChoice _mode = LocalChoice(
    const [],
    selected: context.settings['mode'],
    onChanged: selectedModes.add,
  );
  late final LocalChoice _permission = LocalChoice(
    const [],
    selected: context.settings['permission'],
    onChanged: selectedPermissions.add,
  );
  late final _FakeModelSetting _effort;

  set remoteSessionId(String? value) {
    _sessionId = value;
    emitInfoChanged();
  }

  void setModels(List<KernelOption> options) {
    _model.options = options;
    emitInfoChanged();
  }

  void setHealth(KernelHealth health) {
    _health = health;
    emitInfoChanged();
  }

  void push(KernelEvent event) => emit(event);

  @override
  KernelDescriptor get descriptor => KernelDescriptor(
    id: 'demo',
    label: 'Demo Plugin',
    icon: Icons.hub_outlined,
    description: 'Demo',
    create: (_) => this,
  );

  @override
  Set<KernelCapability> get capabilities => _capabilities;

  @override
  KernelHealth get health => _health;

  @override
  String? get sessionId => _sessionId;

  @override
  void prepare() {}

  @override
  void send(KernelTurn turn) {
    sentTurns.add(turn);
    onSend?.call(this, turn);
  }

  @override
  void answer(String requestId, InteractionAnswer answer) =>
      answers.add((requestId, answer));

  @override
  void cancel() => cancelled = true;

  @override
  void restart() {}

  @override
  void release({bool force = false}) {}

  @override
  void dispose() {
    disposed = true;
    closeEvents();
  }

  @override
  Future<void> get stopped async {}

  @override
  KernelChoiceSource get model => _model;

  @override
  KernelChoiceSource get mode => _mode;

  @override
  KernelChoiceSource get permission => _permission;

  @override
  ModelSetting get effort => _effort;

  @override
  List<KernelCommand> get commands => const [
    KernelCommand('ping', 'Ping plugin', Icons.terminal_rounded),
  ];

  @override
  void rename(String title) => renamedTo.add(title);

  @override
  List<McpServer>? get mcpServers => const [
    McpServer(name: 'docs', status: McpServerStatus.connected, tools: ['read']),
  ];

  @override
  void refreshMcpServers() {}
  @override
  void setMcpServerEnabled(String name, bool enabled) {}
  @override
  void reconnectMcpServer(String name) {}
  @override
  Future<Uri?> authenticateMcpServer(String name) async {
    authenticatedMcpServers.add(name);
    return null;
  }
}

class _FakeModelSetting implements ModelSetting {
  _FakeModelSetting(this._options, this._onSelect);
  final List<KernelOption> _options;
  final void Function(String model, String id) _onSelect;
  String? _selected;

  @override
  bool get toggle => false;
  @override
  List<KernelOption> optionsFor(String model) => _options;
  @override
  String? get selected => _selected;
  @override
  String? selectedFor(String model) => _selected;
  @override
  void select(String model, String id) {
    _selected = id;
    _onSelect(model, id);
  }
}

class _StubTransport implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final List<Map<String, Object?>> written = [];

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    if (message['type'] != 'control_request') return;
    final req = message['request'] as Map;
    final payload = req['subtype'] == 'initialize'
        ? const <String, Object?>{
            'commands': <Object?>[],
            'models': [
              {'value': 'sonnet', 'displayName': 'Sonnet', 'description': ''},
            ],
            'current_permission_mode': 'default',
          }
        : const <String, Object?>{};
    _out.add({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': message['request_id'],
        'response': payload,
      },
    });
  }

  void modeReport(String mode) {
    _out.add({'type': 'system', 'subtype': 'status', 'permissionMode': mode});
  }

  void completeTurn(String id, String text, {String? kernelId}) {
    _out.add({
      'type': 'assistant',
      'uuid': 'a-$id',
      'kernelId': ?kernelId,
      'message': {
        'id': 'msg-$id',
        'role': 'assistant',
        'model': 'sonnet',
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    });
    _out.add({
      'type': 'result',
      'subtype': 'success',
      'is_error': false,
      'duration_ms': 10,
    });
  }

  @override
  void close() {
    if (!_out.isClosed) _out.close();
  }

  @override
  Future<void> get exited => _out.done;
}

class _FakePluginManager extends KernelPluginManager {
  _FakePluginManager({
    this.installed = const [],
    this.catalog = const [],
    Map<String, List<KernelOption>> models = const {},
    Map<String, Map<String, List<KernelOption>>> efforts = const {},
    Map<String, Map<String, List<KernelOption>>> contexts = const {},
  }) : _models = Map.of(models),
       _efforts = Map.of(efforts),
       _contexts = Map.of(contexts);

  @override
  List<InstalledPluginRecord> installed;
  @override
  final List<CatalogEntry> catalog;
  final Map<String, List<KernelOption>> _models;
  final Map<String, Map<String, List<KernelOption>>> _efforts;
  final Map<String, Map<String, List<KernelOption>>> _contexts;

  void setModels(
    String pluginId,
    List<KernelOption> models, [
    Map<String, List<KernelOption>> efforts = const {},
    Map<String, List<KernelOption>> contexts = const {},
  ]) {
    _models[pluginId] = models;
    if (efforts.isNotEmpty) _efforts[pluginId] = efforts;
    if (contexts.isNotEmpty) _contexts[pluginId] = contexts;
    notifyListeners();
  }

  @override
  List<KernelOption> cachedModelsOf(String pluginId, {String? host}) =>
      _models[pluginId] ?? const [];

  @override
  Map<String, List<KernelOption>> cachedEffortsOf(
    String pluginId, {
    String? host,
  }) => _efforts[pluginId] ?? const {};

  @override
  Map<String, List<KernelOption>> cachedContextsOf(
    String pluginId, {
    String? host,
  }) => _contexts[pluginId] ?? const {};

  @override
  Map<String, PluginCliProbe> get cliProbes => const {};
  @override
  bool get initialized => true;
  @override
  BunRuntime get bun => BunRuntime.instance;
  @override
  Future<void> initialize() async {}
  @override
  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  }) => throw UnimplementedError();
  @override
  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  }) => throw UnimplementedError();
  @override
  Future<void> uninstall(String id, {bool deleteData = false}) async {}
  @override
  Future<void> setEnabled(String id, bool enabled) async {}
  @override
  Future<void> reload(String id) async {}
  @override
  Map<String, Object?> configOf(String id) => const {};
  @override
  Future<Map<String, String>> secretsOf(String id) async => const {};
  @override
  Future<void> updateConfig(String id, Map<String, Object?> values) async {}
  @override
  Future<PluginHealthCheck> checkHealth(String id) async =>
      const PluginHealthCheck(status: KernelHealthStatus.ready);
  @override
  Future<void> probeClis() async {}
  @override
  Future<String> readLogs(String id) async => '';
  @override
  String? installDirOf(String id) => null;
  @override
  Future<void> disposeAll() async {}
}

InstalledPluginRecord _record(
  String id, {
  String label = 'Demo',
  bool enabled = true,
  PluginIconSpec? icon,
}) => InstalledPluginRecord(
  id: id,
  name: id,
  version: '1.0.0',
  source: 'bundled:$id',
  enabled: enabled,
  installedAt: DateTime.utc(2026),
  manifest: KernelPluginManifest(
    id: id,
    name: id,
    version: '1.0.0',
    label: label,
    description: '$label plugin',
    entry: 'index.ts',
    icon: icon,
    capabilities: const {KernelCapability.model, KernelCapability.effort},
    platforms: const [],
    configSchema: const [],
    hasRuntimeDependencies: false,
  ),
);

void main() {
  group('plugin_model_ref', () {
    test('encodes and parses plugin model refs including nested slashes', () {
      expect(pluginModelRef('codex'), '@plugin:codex/default');
      expect(
        pluginModelRef('pi', 'anthropic/claude-4'),
        '@plugin:pi/anthropic/claude-4',
      );
      expect(parsePluginModelRef('@plugin:codex/gpt-5'), (
        pluginId: 'codex',
        modelId: 'gpt-5',
      ));
      expect(parsePluginModelRef('@plugin:pi/anthropic/claude-4'), (
        pluginId: 'pi',
        modelId: 'anthropic/claude-4',
      ));
      expect(parsePluginModelRef(null), isNull);
      expect(parsePluginModelRef('sonnet'), isNull);
      expect(parsePluginModelRef('@openai/gpt-5'), isNull);
      expect(parsePluginModelRef('@plugin:/gpt-5'), isNull);
      expect(parsePluginModelRef('@plugin:codex/'), isNull);
      expect(parsePluginModelRef('@plugin:codex'), isNull);
    });

    test('encodes and parses plugin group ids', () {
      expect(pluginGroupId('codex'), 'plugin:codex');
      expect(pluginGroupId('codex', ''), 'plugin:codex');
      expect(pluginGroupId('codex', 'openai'), 'plugin:codex/openai');
      expect(parsePluginGroupId('plugin:codex'), 'codex');
      expect(parsePluginGroupId('plugin:codex/openai'), 'codex');
      expect(parsePluginGroupId('plugin:/openai'), isNull);
      expect(parsePluginGroupId('plugin:'), isNull);
      expect(parsePluginGroupId('claude-code'), isNull);
      expect(parsePluginGroupId(null), isNull);
      expect(parsePluginSubGroupId('plugin:codex/openai'), 'openai');
      expect(parsePluginSubGroupId('plugin:codex/a/b'), 'a/b');
      expect(parsePluginSubGroupId('plugin:codex/'), isNull);
      expect(parsePluginSubGroupId('plugin:codex'), isNull);
      expect(parsePluginSubGroupId('claude-code'), isNull);
      expect(parsePluginSubGroupId(null), isNull);
    });
  });

  group('PluginClaudeTransport', () {
    for (final outcome in [
      'success',
      'recovering',
      'cancelled-recovery-failed',
      'cancelled-recovery-succeeded',
      'owner-changed-recovery',
      'denied',
      'exchange',
      'registration',
      'reload',
      'reload-toggle',
      'reload-toggle-failed',
      'reload-other',
      'reload-denied',
      'disable',
      'close',
      'native',
      'native-only',
    ]) {
      test(
        outcome == 'success'
            ? 'authorizes a host-owned HTTP MCP at its upstream issuer'
            : 'MCP authorization handles $outcome without changing ownership',
        () => HttpOverrides.runWithHttpOverrides(() async {
          final temp = Directory.systemTemp.createTempSync('plg-mcp-auth-');
          addTearDown(() => temp.deleteSync(recursive: true));
          final issuer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => issuer.close(force: true));
          final origin = 'http://127.0.0.1:${issuer.port}';
          if (outcome != 'native-only') {
            File(p.join(temp.path, '.mcp.json')).writeAsStringSync(
              jsonEncode({
                'mcpServers': {
                  'secure': {'type': 'http', 'url': '$origin/mcp'},
                },
              }),
            );
          }
          final requestedPaths = <String>[];
          final protectedCalls = <String>[];
          final tokenRequested = Completer<void>();
          final tokenGate = Completer<void>();
          Map<String, String>? tokenForm;
          issuer.listen((request) async {
            requestedPaths.add(request.uri.path);
            final body = await utf8.decodeStream(request);
            Object result;
            switch (request.uri.path) {
              case '/resource-discovery':
                result = {
                  'resource': '$origin/mcp',
                  'authorization_servers': ['$origin/issuer'],
                };
              case '/.well-known/oauth-authorization-server/issuer':
                result = {
                  'authorization_endpoint': '$origin/issuer/authorize',
                  'token_endpoint': '$origin/token',
                  'registration_endpoint': '$origin/register',
                };
              case '/register':
                if (outcome == 'registration') {
                  request.response.statusCode = 400;
                }
                result = {'client_id': 'bridge-client'};
              case '/token':
                tokenForm = Uri.splitQueryString(body);
                if (!tokenRequested.isCompleted) tokenRequested.complete();
                await tokenGate.future;
                if (outcome == 'exchange') request.response.statusCode = 400;
                result = {'access_token': 'fixture-token', 'expires_in': 3600};
              case '/mcp':
                if (request.headers.value(HttpHeaders.authorizationHeader) !=
                    'Bearer fixture-token') {
                  request.response.statusCode = 401;
                  request.response.headers.set(
                    HttpHeaders.wwwAuthenticateHeader,
                    'Bearer resource_metadata="$origin/resource-discovery"',
                  );
                  await request.response.close();
                  return;
                }
                if (request.method == 'DELETE') {
                  await request.response.close();
                  return;
                }
                final message = jsonDecode(body) as Map;
                final method = message['method'] as String;
                protectedCalls.add(method);
                if (!message.containsKey('id')) {
                  request.response.statusCode = 202;
                  await request.response.close();
                  return;
                }
                result = {
                  'jsonrpc': '2.0',
                  'id': message['id'],
                  'result': switch (method) {
                    'initialize' => {
                      'protocolVersion': '2025-06-18',
                      'serverInfo': {'name': 'secure'},
                      'capabilities': {'tools': <String, Object?>{}},
                    },
                    'tools/list' => {
                      'tools': [
                        {
                          'name': 'read',
                          'inputSchema': {'type': 'object'},
                        },
                      ],
                    },
                    'tools/call' => {
                      'content': [
                        {'type': 'text', 'text': 'authorized'},
                      ],
                    },
                    _ => <String, Object?>{},
                  },
                };
              default:
                request.response.statusCode = 404;
                result = <String, Object?>{};
            }
            request.response.headers.contentType = ContentType.json;
            request.response.write(jsonEncode(result));
            await request.response.close();
          });
          final client = HttpClient();
          addTearDown(() => client.close(force: true));
          Map? endpoint;
          var sequence = 0;
          Future<Map> mcp(String method) async {
            final request = await client.postUrl(
              Uri.parse(endpoint!['url'] as String),
            );
            (endpoint!['headers'] as Map).forEach(
              (key, value) => request.headers.set(key as String, value),
            );
            request.headers.contentType = ContentType.json;
            request.write(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': ++sequence,
                'method': method,
                if (method == 'tools/call')
                  'params': {'name': 'read', 'arguments': <String, Object?>{}},
              }),
            );
            return jsonDecode(await utf8.decodeStream(await request.close()))
                as Map;
          }

          final native = outcome.startsWith('native');
          final actions = <String>[];
          final consumerRestored = Completer<void>();
          final recovering = Completer<void>();
          final recoveryGate = Completer<void>();
          var sessionCreates = 0;
          var reconnectCalls = 0;
          var consumerTools = <String>[];
          var rejectReload = outcome.startsWith('reload');
          Map<String, Object?> status() => {
            'name': 'secure',
            'scope': native ? 'codex' : 'host',
            'status': consumerTools.isEmpty ? 'needsAuth' : 'connected',
            'tools': [
              for (final name in consumerTools) {'name': name},
            ],
          };
          final process = _ObservedPluginProcess(
            pluginId: 'codex',
            pluginDir: temp.path,
            entryPath: 'index.ts',
            pluginDataDir: p.join(temp.path, 'data'),
            logsDir: p.join(temp.path, 'logs'),
            channelFactory: (_) async => _InMemChannel((ch, message) async {
              final id = message['id'];
              if (id == null) return;
              final params = message['params'] as Map?;
              switch (message['method']) {
                case 'initialize':
                  ch.sendResult(id, {
                    'protocolVersion': 2,
                    'capabilities': ['mcp', 'mcpServers'],
                  });
                case 'session/create':
                  sessionCreates++;
                  endpoint = (params?['mcpServers'] as List?)
                      ?.cast<Map>()
                      .where((e) => e['name'] == 'secure')
                      .firstOrNull;
                  if (!native) {
                    final initial = await mcp('tools/list');
                    expect(initial['error'], isNotNull);
                  }
                  ch.sendResult(id, {
                    'sessionId': 'same-chat',
                    'state': {
                      'mcpServers': [status()],
                    },
                  });
                case 'session/mcp':
                  final action = params!['action'] as String;
                  actions.add(action);
                  if (action == 'authenticate') {
                    ch.sendResult(
                      id,
                      native
                          ? {
                              'ok': true,
                              'url': 'https://native.example/authorize',
                              'result': {
                                'url': 'https://native.example/authorize',
                              },
                            }
                          : {
                              'ok': true,
                              'url': null,
                              'result': {
                                'hostServer': 'secure',
                                'hostBindingId': 'host-binding',
                              },
                            },
                    );
                  } else if (action == 'setEnabled') {
                    expect(params['name'], 'other-native');
                    expect(params['enabled'], false);
                    if (outcome == 'reload-toggle-failed') {
                      ch.sendResult(id, {
                        'ok': true,
                        'result': {'ok': false},
                      });
                      return;
                    }
                    final list = await mcp('tools/list');
                    consumerTools = [
                      for (final tool
                          in (list['result'] as Map)['tools'] as List)
                        (tool as Map)['name'] as String,
                    ];
                    final call = await mcp('tools/call');
                    expect((call['result'] as Map)['content'], [
                      containsPair('text', 'authorized'),
                    ]);
                    ch.sendResult(id, {
                      'ok': true,
                      'servers': [status()],
                      'result': {'ok': true},
                    });
                  } else if (action == 'reconnect') {
                    final reconnectNumber = ++reconnectCalls;
                    if (params.containsKey('hostBindingId')) {
                      expect(params['hostBindingId'], 'host-binding');
                    }
                    if (outcome == 'owner-changed-recovery') {
                      recovering.complete();
                      await recoveryGate.future;
                      ch.sendResult(id, {
                        'ok': true,
                        'result': {'bindingChanged': true},
                      });
                      return;
                    }
                    if (outcome == 'recovering' ||
                        (outcome.startsWith('cancelled-') &&
                            reconnectNumber == 1)) {
                      recovering.complete();
                      await recoveryGate.future;
                    }
                    if (outcome.startsWith('cancelled-')) {
                      if (reconnectNumber == 1) {
                        ch.sendResult(id, {
                          'ok': true,
                          'result': {
                            'ok': outcome.endsWith('succeeded'),
                            if (outcome.endsWith('succeeded')) ...{
                              'scope': 'all',
                              'reloadedAll': true,
                            },
                          },
                        });
                        return;
                      }
                      if (outcome.endsWith('succeeded')) {
                        ch.sendResult(id, {
                          'ok': true,
                          'result': {'ok': false},
                        });
                        return;
                      }
                    }
                    if (rejectReload) {
                      rejectReload = false;
                      ch.sendResult(id, {
                        'ok': true,
                        'result': {'ok': false},
                      });
                      return;
                    }
                    final list = await mcp('tools/list');
                    consumerTools = [
                      for (final tool
                          in (list['result'] as Map)['tools'] as List)
                        (tool as Map)['name'] as String,
                    ];
                    final call = await mcp('tools/call');
                    expect((call['result'] as Map)['content'], [
                      containsPair('text', 'authorized'),
                    ]);
                    consumerRestored.complete();
                    ch.sendResult(id, {
                      'ok': true,
                      'servers': [status()],
                      'result': {
                        'ok': true,
                        'scope': 'all',
                        'reloadedAll': true,
                      },
                    });
                  } else {
                    ch.sendResult(id, {
                      'ok': true,
                      'servers': [status()],
                    });
                  }
                default:
                  ch.sendResult(id, <String, Object?>{});
              }
            }),
          );
          addTearDown(process.stop);
          final transport = await PluginClaudeTransport.start(
            ClaudeLaunch(cwd: temp.path, pluginId: 'codex'),
            pluginId: 'codex',
            label: 'Codex',
            store: SessionStore(
              sessionId: 'mcp-auth',
              cwd: temp.path,
              file: p.join(temp.path, 'session.jsonl'),
            ),
            environment: {
              'HOME': temp.path,
              'CLAUDE_CONFIG_DIR': p.join(temp.path, '.claude'),
            },
            createKernel: (ctx) => PluginKernel(
              descriptor: KernelDescriptor(
                id: 'codex',
                label: 'Codex',
                icon: Icons.terminal,
                description: 'fixture',
                create: (_) => throw UnimplementedError(),
              ),
              context: ctx,
              process: process,
              initialCapabilities: const {
                KernelCapability.mcp,
                KernelCapability.mcpServers,
              },
            ),
          );
          addTearDown(transport.close);
          final statusEvents = <Map<String, Object?>>[];
          final statusSub = transport.messages
              .where(
                (message) =>
                    message['type'] == 'system' &&
                    message['subtype'] == 'mcp_status',
              )
              .listen(statusEvents.add);
          addTearDown(statusSub.cancel);
          var controlId = 0;
          Future<Map> control(
            String subtype, [
            Map<String, Object?> fields = const {},
          ]) async {
            final id = 'auth-${controlId++}';
            final response = transport.messages.firstWhere(
              (message) => (message['response'] as Map?)?['request_id'] == id,
            );
            transport.write({
              'type': 'control_request',
              'request_id': id,
              'request': {'subtype': subtype, ...fields},
            });
            return (await response.timeout(
                  const Duration(seconds: 5),
                ))['response']
                as Map;
          }

          await control('initialize');
          final startupCompletion = outcome == 'registration'
              ? transport.messages.firstWhere(
                  (message) =>
                      message['type'] == 'system' &&
                      message['subtype'] == 'mcp_status',
                )
              : null;
          final reply = await control('mcp_authenticate', {
            'serverName': 'secure',
          });
          if (startupCompletion != null) {
            expect(reply['subtype'], 'error');
            final state = await startupCompletion.timeout(
              const Duration(seconds: 5),
            );
            final server = (state['mcpServers'] as List).cast<Map>().single;
            expect(server['status'], 'needs-auth');
            expect(server['error'], 'MCP sign-in failed');
            expect(actions.where((a) => a == 'reconnect'), isEmpty);
            return;
          }
          expect(reply['subtype'], 'success');
          final url = Uri.parse(
            (reply['response'] as Map)['authUrl'] as String,
          );
          if (native) {
            expect(url.toString(), 'https://native.example/authorize');
            expect(requestedPaths, isEmpty);
            expect(actions, ['authenticate']);
            return;
          }
          expect(url.origin, origin);
          expect(url.path, '/issuer/authorize');
          expect(url.queryParameters['resource'], '$origin/mcp');
          expect(requestedPaths, contains('/resource-discovery'));
          expect(requestedPaths, contains('/register'));
          if (outcome == 'success') {
            final duplicate = await control('mcp_authenticate', {
              'serverName': 'secure',
            });
            expect(duplicate['subtype'], 'error');
          }
          final completion =
              outcome == 'disable' ||
                  outcome == 'close' ||
                  outcome == 'owner-changed-recovery'
              ? null
              : transport.messages.firstWhere(
                  (message) =>
                      message['type'] == 'system' &&
                      message['subtype'] == 'mcp_status',
                );
          final callback = Uri.parse(url.queryParameters['redirect_uri']!)
              .replace(
                queryParameters: {
                  if (outcome == 'denied')
                    'error': 'access_denied'
                  else
                    'code': 'good-code',
                  'state': url.queryParameters['state'],
                },
              );
          await (await (await client.getUrl(callback)).close()).drain<void>();
          if (outcome != 'denied') {
            await tokenRequested.future.timeout(const Duration(seconds: 5));
          }
          Future<void>? callbackClosed;
          if (outcome == 'close' || outcome == 'disable') {
            final redirect = Uri.parse(url.queryParameters['redirect_uri']!);
            final socket = await Socket.connect(redirect.host, redirect.port);
            addTearDown(socket.destroy);
            callbackClosed = socket.drain<void>().catchError((Object _) {});
            socket.write(
              'GET /completion-barrier HTTP/1.1\r\nHost: localhost\r\n\r\n',
            );
          }
          if (outcome == 'close') {
            transport.close();
          } else if (outcome == 'disable') {
            await control('apply_flag_settings', {
              'settings': {
                'claudeCode.disabledMcpServers': ['secure'],
              },
            });
          }
          tokenGate.complete();
          if (outcome == 'owner-changed-recovery') {
            await recovering.future.timeout(const Duration(seconds: 5));
            final toggled = await control('mcp_toggle', {
              'serverName': 'other-native',
              'enabled': false,
            });
            expect(toggled['subtype'], 'success');
            expect(consumerTools, ['read']);
            final before = (await control('mcp_status'))['response'] as Map;
            expect(
              (before['mcpServers'] as List).cast<Map>().single['status'],
              'connected',
            );
            final count = statusEvents.length;
            recoveryGate.complete();
            await process.firstRecovery!.timeout(const Duration(seconds: 5));
            await Future<void>(() {});
            expect(statusEvents, hasLength(count));
            final after = (await control('mcp_status'))['response'] as Map;
            final current = (after['mcpServers'] as List).cast<Map>().single;
            expect(current['status'], 'connected');
            expect(current['error'], isNull);
            return;
          }
          if (outcome.startsWith('cancelled-')) {
            await recovering.future.timeout(const Duration(seconds: 5));
            await control('apply_flag_settings', {
              'settings': {
                'claudeCode.disabledMcpServers': ['secure'],
              },
            });
            await control('apply_flag_settings', {
              'settings': {'claudeCode.disabledMcpServers': <String>[]},
            });
            final retry = await control('mcp_authenticate', {
              'serverName': 'secure',
            });
            expect(retry['subtype'], 'success');
            final retryUrl = Uri.parse(
              (retry['response'] as Map)['authUrl'] as String,
            );
            final callback =
                Uri.parse(retryUrl.queryParameters['redirect_uri']!).replace(
                  queryParameters: {
                    'code': 'good-code',
                    'state': retryUrl.queryParameters['state']!,
                  },
                );
            await (await (await client.getUrl(callback)).close()).drain<void>();
            final current =
                (await completion!.timeout(
                      const Duration(seconds: 5),
                    ))['mcpServers']
                    as List;
            final currentServer = current.cast<Map>().single;
            expect(
              currentServer['status'],
              outcome.endsWith('failed') ? 'connected' : 'failed',
            );
            if (outcome.endsWith('succeeded')) {
              expect(currentServer['error'], 'MCP tool rediscovery failed');
            }
            final count = statusEvents.length;
            recoveryGate.complete();
            await process.firstRecovery!.timeout(const Duration(seconds: 5));
            // The cancelled continuation only checks its attempt after this
            // response. Drain that microtask chain before checking for events.
            await Future<void>(() {});
            expect(statusEvents, hasLength(count));
            final refreshed = (await control('mcp_status'))['response'] as Map;
            final currentState = (refreshed['mcpServers'] as List)
                .cast<Map>()
                .single;
            expect(currentState['status'], currentServer['status']);
            expect(currentState['error'], currentServer['error']);
            return;
          }
          if (outcome == 'recovering') {
            await recovering.future.timeout(const Duration(seconds: 5));
            final duplicate = await control('mcp_authenticate', {
              'serverName': 'secure',
            });
            expect(duplicate['subtype'], 'error');
            recoveryGate.complete();
          }
          if (outcome == 'close' || outcome == 'disable') {
            // The callback closes after consuming the token response and before
            // notifying the bridge. Its closed socket is the terminal signal.
            await callbackClosed!.timeout(const Duration(seconds: 5));
            await Future<void>(() {});
            expect(actions.where((a) => a == 'reconnect'), isEmpty);
            expect(protectedCalls, isEmpty);
            return;
          }
          final finalState = await completion!.timeout(
            const Duration(seconds: 5),
          );
          final server = (finalState['mcpServers'] as List).cast<Map>().single;
          if (outcome == 'success' || outcome == 'recovering') {
            await consumerRestored.future.timeout(const Duration(seconds: 5));
            expect(server['status'], 'connected');
            expect(consumerTools, ['read']);
            expect(
              protectedCalls,
              containsAll(['initialize', 'tools/list', 'tools/call']),
            );
            expect(tokenForm!['resource'], '$origin/mcp');
            expect(tokenForm!['code_verifier'], isNotEmpty);
            expect(sessionCreates, 1);
          } else if (outcome.startsWith('reload')) {
            expect(server['status'], 'failed');
            expect(server['error'], 'MCP tool rediscovery failed');
            expect(consumerTools, isEmpty);
            expect(protectedCalls, contains('initialize'));
            if (outcome.startsWith('reload-toggle') ||
                outcome == 'reload-other') {
              final failedToggle = outcome == 'reload-toggle-failed';
              final reply = outcome == 'reload-other'
                  ? await control('mcp_reconnect', {
                      'serverName': 'other-native',
                    })
                  : await control('mcp_toggle', {
                      'serverName': 'other-native',
                      'enabled': false,
                    });
              expect(reply['subtype'], failedToggle ? 'error' : 'success');
              final refreshed =
                  (await control('mcp_status'))['response'] as Map;
              final current = (refreshed['mcpServers'] as List)
                  .cast<Map>()
                  .single;
              expect(current['status'], failedToggle ? 'failed' : 'connected');
              expect(
                current['error'],
                failedToggle ? 'MCP tool rediscovery failed' : isNull,
              );
              expect(consumerTools, failedToggle ? isEmpty : ['read']);
              return;
            }
            if (outcome == 'reload-denied') {
              final retry = await control('mcp_authenticate', {
                'serverName': 'secure',
              });
              expect(retry['subtype'], 'success');
              final retryUrl = Uri.parse(
                (retry['response'] as Map)['authUrl'] as String,
              );
              final denied = transport.messages.firstWhere(
                (message) =>
                    message['type'] == 'system' &&
                    message['subtype'] == 'mcp_status',
              );
              final callback =
                  Uri.parse(retryUrl.queryParameters['redirect_uri']!).replace(
                    queryParameters: {
                      'error': 'access_denied',
                      'state': retryUrl.queryParameters['state']!,
                    },
                  );
              await (await (await client.getUrl(
                callback,
              )).close()).drain<void>();
              final deniedState = await denied.timeout(
                const Duration(seconds: 5),
              );
              final failed = (deniedState['mcpServers'] as List)
                  .cast<Map>()
                  .single;
              expect(failed['status'], 'needs-auth');
              expect(failed['error'], 'MCP sign-in failed');
              expect(actions.where((a) => a == 'reconnect'), hasLength(1));
              return;
            }
            expect(
              (await control('mcp_reconnect', {
                'serverName': 'secure',
              }))['subtype'],
              'success',
            );
            final refreshed = (await control('mcp_status'))['response'] as Map;
            final recovered = (refreshed['mcpServers'] as List)
                .cast<Map>()
                .single;
            expect(recovered['error'], isNull);
            expect(recovered['status'], 'connected');
          } else {
            expect(server['status'], 'needs-auth');
            expect(server['error'], 'MCP sign-in failed');
            expect(actions.where((a) => a == 'reconnect'), isEmpty);
            expect(protectedCalls, isEmpty);
          }
        }, _RealHttpOverrides()),
      );
    }

    test('streams exact event sequence without duplicate ClaudeTranslator items, omits thinking from SessionStore, and writes sync marker', () async {
      final temp = Directory.systemTemp.createTempSync('plg-transport-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final sessionFile = p.join(temp.path, 'sess-1.jsonl');
      final store = SessionStore(
        sessionId: 'sess-1',
        cwd: temp.path,
        file: sessionFile,
      );

      final reportedModels = <List<KernelOption>>[];
      late _FakePluginKernel fake;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: temp.path,
          resume: 'sess-1',
          pluginId: 'demo',
          model: 'm1',
        ),
        pluginId: 'demo',
        label: 'Demo',
        store: store,
        handoffDir: p.join(temp.path, 'handoff'),
        onModelsChanged: (models, _, {contexts = const {}, fast = const {}}) =>
            reportedModels.add(models),
        createKernel: (ctx) {
          fake = _FakePluginKernel(
            ctx,
            onSend: (k, turn) {
              k.remoteSessionId = 'remote-42';
              k.setModels(const [
                KernelOption('m1', 'Model 1', Icons.hub_outlined, ''),
              ]);
              k.push(
                ItemUpserted(k.nextSeq, 'u1', UserMessageItem(text: turn.text)),
              );
              k.push(
                ItemUpserted(
                  k.nextSeq,
                  'th1',
                  const ThinkingItem(text: '', tokens: 0),
                  streaming: true,
                ),
              );
              k.push(TextDelta(k.nextSeq, 'th1', 0, 'pondering'));
              k.push(ItemCompleted(k.nextSeq, 'th1'));
              k.push(
                ItemUpserted(
                  k.nextSeq,
                  'txt1',
                  const AssistantTextItem(''),
                  streaming: true,
                ),
              );
              k.push(TextDelta(k.nextSeq, 'txt1', 0, 'Hello '));
              k.push(TextDelta(k.nextSeq, 'txt1', 3, 'lo world'));
              k.push(
                ItemCompleted(
                  k.nextSeq,
                  'txt1',
                  item: const AssistantTextItem('Hello world'),
                ),
              );
              k.push(
                ItemUpserted(
                  k.nextSeq,
                  'cmd1',
                  const TerminalItem(
                    command: 'echo hi',
                    output: '',
                    status: CommandStatus.running,
                  ),
                ),
              );
              k.push(
                ItemCompleted(
                  k.nextSeq,
                  'cmd1',
                  item: const TerminalItem(
                    command: 'echo hi',
                    output: 'hi\n',
                    status: CommandStatus.succeeded,
                  ),
                ),
              );
              k.push(
                TurnEnded(
                  k.nextSeq,
                  turn.id,
                  usage: const TurnUsage(inputTokens: 12, outputTokens: 8),
                ),
              );
            },
          );
          return fake;
        },
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      var seq = 0;
      final translated = <KernelEvent>[];
      final translator = ClaudeTranslator(
        emit: translated.add,
        nextSeq: () => ++seq,
      )..turnId = 'turn-1';
      final sub = transport.messages.listen((msg) {
        emitted.add(msg);
        translator.translate(msg);
      });
      addTearDown(sub.cancel);

      final done = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 'turn-1',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Say hi'},
          ],
        },
      });
      final result = await done;
      await Future<void>.delayed(Duration.zero);
      expect(result['subtype'], 'success');
      expect(result['is_error'], isFalse);

      // Verify exact stream_event sequence for the assistant text message.
      final textStreamEvents = emitted
          .where((m) => m['type'] == 'stream_event')
          .map((m) => (m['event'] as Map)['type'])
          .toList();
      expect(
        textStreamEvents,
        containsAllInOrder([
          'message_start',
          'content_block_start',
          'content_block_delta',
          'content_block_stop',
          'message_delta',
          'message_stop',
        ]),
      );

      // Assistant message has explicit kernelId and matches streamed id.
      final assistantText = emitted.firstWhere(
        (m) =>
            m['type'] == 'assistant' &&
            ((m['message'] as Map)['content'] as List).any(
              (b) => (b as Map)['type'] == 'text',
            ),
      );
      expect(assistantText['kernelId'], 'demo');
      expect(ClaudeTranslator.kernelIdOf(assistantText), 'demo');

      // Only one AssistantTextItem id emitted (no duplicate from stream + final).
      final textItemIds = <String>{
        for (final e in translated)
          if (e is ItemUpserted && e.item is AssistantTextItem)
            e.id
          else if (e is ItemCompleted && e.item is AssistantTextItem)
            e.id,
      };
      expect(textItemIds, hasLength(1));

      // Verify deduplicated text content ("Hello world", not "Hello lo world").
      final persisted = [
        for (final line in File(sessionFile).readAsLinesSync())
          jsonDecode(line) as Map<String, Object?>,
      ];
      final persistedAssistantText = persisted.where(
        (e) =>
            e['type'] == 'assistant' &&
            ((e['message'] as Map)['content'] as List).any(
              (b) => (b as Map)['type'] == 'text',
            ),
      );
      expect(persistedAssistantText, hasLength(1));
      expect(persistedAssistantText.single['kernelId'], 'demo');
      expect(
        (((persistedAssistantText.single['message'] as Map)['content'] as List)
                .single
            as Map)['text'],
        'Hello world',
      );
      // Thinking is NOT persisted to SessionStore.
      final persistedThinking = persisted.where(
        (e) =>
            e['type'] == 'assistant' &&
            ((e['message'] as Map)['content'] as List).any(
              (b) => (b as Map)['type'] == 'thinking',
            ),
      );
      expect(persistedThinking, isEmpty);
      // tool_use & tool_result persisted.
      expect(
        persisted.any(
          (e) =>
              e['type'] == 'user' &&
              ((e['message'] as Map)['content'] as List).any(
                (b) => (b as Map)['type'] == 'tool_result',
              ),
        ),
        isTrue,
      );
      // kernel-session note written with remoteSessionId & syncedUuid.
      final syncNote = persisted.lastWhere(
        (e) => e['type'] == PluginClaudeTransport.syncType,
      );
      expect(syncNote['kernelId'], 'demo');
      expect(syncNote['remoteSessionId'], 'remote-42');
      expect(syncNote['syncedUuid'], store.leaf);
      expect(reportedModels, isNotEmpty);
      expect(reportedModels.last.single.id, 'm1');
      // No handoff note on an empty initial session.
      expect(fake.sentTurns.single.notes, isEmpty);
    });

    test('plugin diffs keep numbered hunks live and on replay', () async {
      final temp = Directory.systemTemp.createTempSync('plg-diff-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final file = p.join(temp.path, 'diff.jsonl');
      const edit = CodeDiffItem(
        directory: '/project/src',
        fileName: 'task.rs',
        lines: [
          DiffLine(DiffLineType.context, 9, 'fn run() {'),
          DiffLine(DiffLineType.removed, 10, '    old();'),
          DiffLine(DiffLineType.added, 10, '    new();'),
          DiffLine(DiffLineType.added, 11, ''),
          DiffLine(DiffLineType.context, 12, '}'),
          DiffLine(DiffLineType.removed, 40, 'obsolete();'),
          DiffLine(DiffLineType.added, 41, 'replacement();'),
        ],
      );
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, resume: 'diff', pluginId: 'demo'),
        pluginId: 'demo',
        label: 'Demo',
        store: SessionStore(sessionId: 'diff', cwd: temp.path, file: file),
        handoffDir: p.join(temp.path, 'handoff'),
        createKernel: (ctx) => _FakePluginKernel(
          ctx,
          onSend: (k, turn) {
            k.push(ItemUpserted(k.nextSeq, 'edit', edit));
            k.push(ItemCompleted(k.nextSeq, 'edit', item: edit));
            k.push(TurnEnded(k.nextSeq, turn.id));
          },
        ),
      );
      addTearDown(transport.close);
      final live = transport.messages
          .takeWhile((m) => m['type'] != 'result')
          .toList();
      transport.write({
        'type': 'user',
        'uuid': 'turn-diff',
        'message': {'role': 'user', 'content': 'Edit task.rs'},
      });

      void check(
        Iterable<Map<String, Object?>> messages, {
        required bool replay,
      }) {
        final events = <KernelEvent>[];
        var seq = 0;
        final translator = ClaudeTranslator(
          emit: events.add,
          nextSeq: () => ++seq,
        )..replaying = replay;
        for (final message in messages) {
          translator.translate(message);
        }
        final diff = events
            .whereType<ItemUpserted>()
            .map((e) => e.item)
            .whereType<CodeDiffItem>()
            .single;
        expect(diff.path, edit.path);
        expect((diff.added, diff.removed), (3, 2));
        expect(
          diff.lines.map((l) => (l.type, l.lineNumber, l.text)),
          edit.lines.map((l) => (l.type, l.lineNumber, l.text)),
        );
        expect(events.whereType<FileEdited>(), hasLength(replay ? 0 : 1));
      }

      check(await live, replay: false);
      check(
        File(file)
            .readAsLinesSync()
            .map((s) => jsonDecode(s) as Map<String, Object?>),
        replay: true,
      );
    });

    test('performs lossless incremental handoff across Claude <-> Plugin switches and resumes remoteSessionId', () async {
      final temp = Directory.systemTemp.createTempSync('plg-handoff-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final sessionFile = p.join(temp.path, 'sess-h.jsonl');
      final handoffDir = p.join(temp.path, 'handoff');

      // Turn 1 performed on Claude Code.
      final claudeStore = SessionStore(
        sessionId: 'sess-h',
        cwd: temp.path,
        file: sessionFile,
      );
      claudeStore.append({
        'type': 'user',
        'uuid': 'u-1',
        'message': {'role': 'user', 'content': 'Original question'},
      });
      claudeStore.append({
        'type': 'assistant',
        'uuid': 'a-1',
        'message': {
          'id': 'msg_c_1',
          'role': 'assistant',
          'model': 'claude-sonnet-4-6',
          'content': [
            {'type': 'text', 'text': 'Claude answer 1'},
          ],
        },
      });

      // Switch to plugin -> Turn 2.
      final store1 = await SessionStore.resumeAsync(
        sessionId: 'sess-h',
        cwd: temp.path,
        file: sessionFile,
      );
      late _FakePluginKernel fake1;
      final t1 = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, resume: 'sess-h', pluginId: 'demo'),
        pluginId: 'demo',
        label: 'Demo',
        store: store1,
        handoffDir: handoffDir,
        createKernel: (ctx) {
          fake1 = _FakePluginKernel(
            ctx,
            onSend: (k, turn) {
              k.remoteSessionId = 'plg-thread-1';
              k.push(
                ItemUpserted(
                  k.nextSeq,
                  'r-${turn.id}',
                  const AssistantTextItem('Plugin reply'),
                ),
              );
              k.push(TurnEnded(k.nextSeq, turn.id));
            },
          );
          return fake1;
        },
      );
      final done2 = t1.messages.firstWhere((m) => m['type'] == 'result');
      t1.write({
        'type': 'user',
        'uuid': 'u-2',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Follow up on plugin'},
          ],
        },
      });
      await done2;

      expect(fake1.context.resume, isNull);
      expect(fake1.sentTurns.single.notes, hasLength(1));
      final note1 = fake1.sentTurns.single.notes.single;
      expect(note1, contains('Original question'));
      expect(note1, contains('Claude answer 1'));
      final transcript1 = File(p.join(handoffDir, 'sess-h', 'handoff-1.md'));
      expect(transcript1.existsSync(), isTrue);
      expect(transcript1.readAsStringSync(), contains('Claude answer 1'));

      // Turn 3 stays on the same plugin -> NO redundant handoff note.
      final done3 = t1.messages.firstWhere((m) => m['type'] == 'result');
      t1.write({
        'type': 'user',
        'uuid': 'u-3',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Second plugin turn'},
          ],
        },
      });
      await done3;
      expect(fake1.sentTurns[1].notes, isEmpty);
      t1.close();

      // Turn 4 back on Claude Code.
      final claudeStore2 = await SessionStore.resumeAsync(
        sessionId: 'sess-h',
        cwd: temp.path,
        file: sessionFile,
      );
      claudeStore2.append({
        'type': 'user',
        'uuid': 'u-4',
        'message': {'role': 'user', 'content': 'Back to Claude'},
      });
      claudeStore2.append({
        'type': 'assistant',
        'uuid': 'a-4',
        'message': {
          'id': 'msg_c_4',
          'role': 'assistant',
          'model': 'claude-sonnet-4-6',
          'content': [
            {'type': 'text', 'text': 'Claude delta 4'},
          ],
        },
      });

      // Turn 5 returns to plugin -> resumes remoteSessionId and sends ONLY Turn 4.
      final store2 = await SessionStore.resumeAsync(
        sessionId: 'sess-h',
        cwd: temp.path,
        file: sessionFile,
      );
      late _FakePluginKernel fake2;
      final t2 = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, resume: 'sess-h', pluginId: 'demo'),
        pluginId: 'demo',
        label: 'Demo',
        store: store2,
        handoffDir: handoffDir,
        createKernel: (ctx) {
          fake2 = _FakePluginKernel(
            ctx,
            onSend: (k, turn) {
              k.push(
                ItemUpserted(
                  k.nextSeq,
                  'r-5',
                  const AssistantTextItem('Back again'),
                ),
              );
              k.push(TurnEnded(k.nextSeq, turn.id));
            },
          );
          return fake2;
        },
      );
      final done5 = t2.messages.firstWhere((m) => m['type'] == 'result');
      t2.write({
        'type': 'user',
        'uuid': 'u-5',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Resume plugin'},
          ],
        },
      });
      await done5;

      expect(fake2.context.resume?.id, 'plg-thread-1');
      expect(fake2.sentTurns.single.notes, hasLength(1));
      final note5 = fake2.sentTurns.single.notes.single;
      expect(note5, contains('Back to Claude'));
      expect(note5, contains('Claude delta 4'));
      expect(note5, isNot(contains('Original question')));
      expect(
        File(p.join(handoffDir, 'sess-h', 'handoff-2.md')).existsSync(),
        isTrue,
      );
      t2.close();
    });

    test('hands off full history on reopen when plugin emits no remoteSessionId (and ignores legacy note without remoteSessionId)', () async {
      final temp = Directory.systemTemp.createTempSync('plg-nosid-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final sessionFile = p.join(temp.path, 'sess-n.jsonl');

      final store1 = SessionStore(
        sessionId: 'sess-n',
        cwd: temp.path,
        file: sessionFile,
      );
      late _FakePluginKernel fake1;
      final t1 = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, resume: 'sess-n', pluginId: 'stateless'),
        pluginId: 'stateless',
        label: 'Stateless',
        store: store1,
        createKernel: (ctx) {
          fake1 = _FakePluginKernel(
            ctx,
            onSend: (k, turn) {
              k.push(
                ItemUpserted(
                  k.nextSeq,
                  'r-${turn.id}',
                  AssistantTextItem('Reply to ${turn.text}'),
                ),
              );
              k.push(TurnEnded(k.nextSeq, turn.id));
            },
          );
          return fake1;
        },
      );
      final done1 = t1.messages.firstWhere((m) => m['type'] == 'result');
      t1.write({
        'type': 'user',
        'uuid': 'u-1',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'First message'},
          ],
        },
      });
      await done1;

      // Second turn on the same live instance does not re-send history.
      final done2 = t1.messages.firstWhere((m) => m['type'] == 'result');
      t1.write({
        'type': 'user',
        'uuid': 'u-2',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Second message'},
          ],
        },
      });
      await done2;
      expect(fake1.sentTurns[1].notes, isEmpty);
      t1.close();

      // No kernel-session marker persisted without a remoteSessionId.
      final lines = [
        for (final line in File(sessionFile).readAsLinesSync())
          jsonDecode(line) as Map<String, Object?>,
      ];
      expect(
        lines.where((e) => e['type'] == PluginClaudeTransport.syncType),
        isEmpty,
      );

      // Reopening starts fresh and hands off the full history.
      final store2 = await SessionStore.resumeAsync(
        sessionId: 'sess-n',
        cwd: temp.path,
        file: sessionFile,
      );
      late _FakePluginKernel fake2;
      final t2 = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, resume: 'sess-n', pluginId: 'stateless'),
        pluginId: 'stateless',
        label: 'Stateless',
        store: store2,
        createKernel: (ctx) {
          fake2 = _FakePluginKernel(
            ctx,
            onSend: (k, turn) => k.push(TurnEnded(k.nextSeq, turn.id)),
          );
          return fake2;
        },
      );
      final done3 = t2.messages.firstWhere((m) => m['type'] == 'result');
      t2.write({
        'type': 'user',
        'uuid': 'u-3',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Third after reopen'},
          ],
        },
      });
      await done3;
      expect(fake2.context.resume, isNull);
      expect(fake2.sentTurns.single.notes, hasLength(1));
      expect(fake2.sentTurns.single.notes.single, contains('First message'));
      expect(fake2.sentTurns.single.notes.single, contains('Second message'));
      t2.close();

      // A legacy marker with an empty remoteSessionId is also ignored.
      File(sessionFile).writeAsStringSync(
        '${jsonEncode({'type': PluginClaudeTransport.syncType, 'kernelId': 'stateless', 'remoteSessionId': '', 'syncedUuid': 'u-2'})}\n',
        mode: FileMode.append,
      );
      final store3 = await SessionStore.resumeAsync(
        sessionId: 'sess-n',
        cwd: temp.path,
        file: sessionFile,
      );
      late _FakePluginKernel fake3;
      final t3 = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, resume: 'sess-n', pluginId: 'stateless'),
        pluginId: 'stateless',
        label: 'Stateless',
        store: store3,
        createKernel: (ctx) {
          fake3 = _FakePluginKernel(
            ctx,
            onSend: (k, turn) => k.push(TurnEnded(k.nextSeq, turn.id)),
          );
          return fake3;
        },
      );
      final done4 = t3.messages.firstWhere((m) => m['type'] == 'result');
      t3.write({
        'type': 'user',
        'uuid': 'u-4',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Fourth after legacy note'},
          ],
        },
      });
      await done4;
      expect(fake3.context.resume, isNull);
      expect(fake3.sentTurns.single.notes.single, contains('First message'));
      t3.close();
    });

    test('bridges approvals, questions, control requests, error sanitization, and settles orphan tool calls', () async {
      final temp = Directory.systemTemp.createTempSync('plg-ctrl-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final store = SessionStore(sessionId: 'sess-c', cwd: temp.path);

      late _FakePluginKernel fake;
      var turnIndex = 0;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: temp.path,
          pluginId: 'demo',
          permissionMode: 'default',
        ),
        pluginId: 'demo',
        label: 'Demo',
        store: store,
        environment: {
          'HOME': temp.path,
          'CLAUDE_CONFIG_DIR': p.join(temp.path, '.claude'),
        },
        createKernel: (ctx) {
          fake = _FakePluginKernel(
            ctx,
            permissions: const [
              KernelOption('ask', 'Ask', Icons.shield_outlined, ''),
              KernelOption('yolo', 'YOLO', Icons.shield_outlined, ''),
            ],
            onSend: (k, turn) {
              turnIndex++;
              if (turnIndex == 1) {
                k.remoteSessionId = 'remote-ctrl-1';
                k.push(
                  InteractionRequested(
                    k.nextSeq,
                    const ApprovalRequest(
                      id: 'apr-1',
                      title: 'Run ls',
                      toolName: 'Bash',
                      alwaysAllowLabel: 'Always',
                      preview: CommandPreview('ls -la'),
                    ),
                  ),
                );
                k.push(
                  InteractionRequested(
                    k.nextSeq,
                    const QuestionRequest(
                      id: 'q-1',
                      title: 'Pick',
                      questions: [
                        Question(
                          prompt: 'Colors?',
                          allowMultiple: true,
                          options: [
                            QuestionOption('Red'),
                            QuestionOption('Blue'),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
                // Dismissed externally.
                k.push(
                  InteractionRequested(
                    k.nextSeq,
                    const ApprovalRequest(
                      id: 'apr-cancel',
                      title: 'Gone',
                      toolName: 'Bash',
                    ),
                  ),
                );
                k.push(InteractionResolved(k.nextSeq, 'apr-cancel'));
              } else {
                // Leave a running tool open and emit an error mentioning Bun.
                k.push(
                  ItemUpserted(
                    k.nextSeq,
                    'orphan',
                    const ToolCallItem(
                      kind: ToolKind.read,
                      target: 'a.dart',
                      status: ToolStatus.running,
                    ),
                  ),
                );
                k.push(
                  ItemUpserted(
                    k.nextSeq,
                    'err',
                    const NoticeItem(NoticeKind.error, 'Bun crashed hard'),
                  ),
                );
                k.push(TurnEnded(k.nextSeq, turn.id));
              }
            },
          );
          return fake;
        },
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen((msg) {
        emitted.add(msg);
        if (msg['type'] == 'control_request') {
          final reqId = msg['request_id'] as String;
          final req = msg['request'] as Map;
          if (req['subtype'] == 'can_use_tool') {
            if (req['tool_name'] == 'AskUserQuestion') {
              transport.write({
                'type': 'control_response',
                'response': {
                  'subtype': 'success',
                  'request_id': reqId,
                  'response': {
                    'behavior': 'allow',
                    'updatedInput': {
                      'answers': {'Colors?': 'Red, Blue'},
                    },
                  },
                },
              });
              // Finish turn after answering both.
              Future<void>.microtask(() {
                fake.push(TurnEnded(fake.nextSeq, 't-1'));
              });
            } else if (req['display_name'] == 'Run ls') {
              transport.write({
                'type': 'control_response',
                'response': {
                  'subtype': 'success',
                  'request_id': reqId,
                  'response': {
                    'behavior': 'allow',
                    'updatedPermissions': [
                      {'type': 'addRules'},
                    ],
                  },
                },
              });
            }
          }
        }
      });
      addTearDown(sub.cancel);

      // Control requests.
      Future<Map<String, Object?>> sendControl(
        String id,
        String subtype, [
        Map<String, Object?> extra = const {},
      ]) {
        final fut = transport.messages.firstWhere(
          (m) =>
              m['type'] == 'control_response' &&
              (m['response'] as Map)['request_id'] == id,
        );
        transport.write({
          'type': 'control_request',
          'request_id': id,
          'request': {'subtype': subtype, ...extra},
        });
        return fut;
      }

      final initResp = await sendControl('c1', 'initialize');
      expect((initResp['response'] as Map)['subtype'], 'success');
      await sendControl('c2', 'set_max_thinking_tokens', {'tokens': 1024});
      await sendControl('c3', 'rewind_files');

      // Run turn 1.
      final res1 = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 't-1',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Check'},
          ],
        },
      });
      await res1;

      expect(fake.answers, hasLength(2));
      expect(
        (fake.answers[0].$2 as ApprovalAnswer).decision,
        ApprovalDecision.allowAlways,
      );
      expect((fake.answers[1].$2 as QuestionAnswer).picks, [
        ['Red', 'Blue'],
      ]);
      expect(emitted.any((m) => m['type'] == 'control_cancel_request'), isTrue);

      // Control requests forwarded once plugin is active.
      await sendControl('c4', 'set_model', {'model': 'm2'});
      expect(fake.selectedModels, ['m2']);
      await sendControl('c5', 'set_permission_mode', {
        'mode': 'bypassPermissions',
      });
      expect(fake.selectedPermissions, contains('yolo'));
      await sendControl('c6', 'apply_flag_settings', {
        'settings': {'effortLevel': 'high'},
      });
      expect(fake.selectedEfforts, [('m2', 'high')]);
      final mcpResp = await sendControl('c7', 'mcp_status');
      expect(
        (((mcpResp['response'] as Map)['response'] as Map)['mcpServers']
                as List)
            .single,
        containsPair('name', 'docs'),
      );

      final syncBefore = store.extras
          .where((e) => e['type'] == PluginClaudeTransport.syncType)
          .length;
      expect(syncBefore, 1);

      // Turn 2 errors: does not advance sync marker, settles orphan tool, sanitizes Bun.
      final res2 = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 't-2',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Fail'},
          ],
        },
      });
      final errResult = await res2;
      expect(errResult['is_error'], isTrue);
      expect(
        errResult['result'],
        isNot(matches(RegExp('bun', caseSensitive: false))),
      );
      expect(
        store.extras
            .where((e) => e['type'] == PluginClaudeTransport.syncType)
            .length,
        syncBefore,
      );
      expect(
        store.chain.any(
          (e) =>
              e['type'] == 'user' &&
              ((e['message'] as Map)['content'] as List).any(
                (b) =>
                    (b as Map)['type'] == 'tool_result' &&
                    b['is_error'] == true,
              ),
        ),
        isTrue,
      );

      // Rewind clears sync state when target precedes syncedUuid.
      final rewindResp = await sendControl('c8', 'rewind_conversation', {
        'target_message_uuid': 't-1',
      });
      expect(
        ((rewindResp['response'] as Map)['response'] as Map)['rewound'],
        isTrue,
      );
      expect(fake.disposed, isTrue);
    });

    test('does not auto-dequeue follow-up prompts when the active turn fails with an error (#1780)', () async {
      final temp = Directory.systemTemp.createTempSync('plg-err-queue-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final store = SessionStore(sessionId: 'sess-err', cwd: temp.path);
      final startedTurns = <String>[];
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: temp.path,
          pluginId: 'demo',
          permissionMode: 'default',
        ),
        pluginId: 'demo',
        label: 'Demo Agent',
        store: store,
        environment: {
          'HOME': temp.path,
          'CLAUDE_CONFIG_DIR': p.join(temp.path, '.claude'),
        },
        createKernel: (ctx) => _FakePluginKernel(
          ctx,
          onSend: (k, turn) {
            startedTurns.add(turn.id);
            if (turn.id == 't-err') {
              Future<void>.microtask(() {
                k.push(
                  ItemUpserted(
                    k.nextSeq,
                    'err:1',
                    const NoticeItem(
                      NoticeKind.error,
                      'API Error: 429 Too Many Requests',
                    ),
                  ),
                );
                k.push(TurnEnded(k.nextSeq, turn.id, interrupted: true));
              });
            } else {
              Future<void>.microtask(() {
                k.push(
                  ItemUpserted(
                    k.nextSeq,
                    'reply:${turn.id}',
                    AssistantTextItem('done ${turn.id}'),
                  ),
                );
                k.push(TurnEnded(k.nextSeq, turn.id));
              });
            }
          },
        ),
      );
      addTearDown(transport.close);

      Future<Map<String, Object?>> sendControl(
        String id,
        String subtype, [
        Map<String, Object?> extra = const {},
      ]) {
        final fut = transport.messages.firstWhere(
          (m) =>
              m['type'] == 'control_response' &&
              (m['response'] as Map)['request_id'] == id,
        );
        transport.write({
          'type': 'control_request',
          'request_id': id,
          'request': {'subtype': subtype, ...extra},
        });
        return fut;
      }

      await sendControl('c-init', 'initialize');
      final errResult = transport.messages.firstWhere(
        (m) => m['type'] == 'result',
      );
      transport.write({
        'type': 'user',
        'uuid': 't-err',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'first'},
          ],
        },
      });
      transport.write({
        'type': 'user',
        'uuid': 't-queued',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'follow-up'},
          ],
        },
      });
      final result = await errResult;
      await pumpEventQueue();
      expect(result['is_error'], isTrue);
      // Queued follow-up must NOT auto-start after an error turn.
      expect(startedTurns, ['t-err']);

      // It remains cancellable via cancel_async_message so the kernel can hold it.
      final cancelResp = await sendControl('c-cancel', 'cancel_async_message', {
        'message_uuid': 't-queued',
      });
      expect(
        ((cancelResp['response'] as Map)['response'] as Map)['cancelled'],
        isTrue,
      );
    });

    test('does not auto-dequeue on non-error abnormal interruption and drains stale queue before immediate retry in duringTurn mode (#1780)', () async {
      final temp = Directory.systemTemp.createTempSync('plg-int-queue-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final store = SessionStore(sessionId: 'sess-int', cwd: temp.path);
      final startedTurns = <String>[];
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: temp.path,
          pluginId: 'demo',
          permissionMode: 'default',
        ),
        pluginId: 'demo',
        label: 'Demo Agent',
        store: store,
        environment: {
          'HOME': temp.path,
          'CLAUDE_CONFIG_DIR': p.join(temp.path, '.claude'),
        },
        createKernel: (ctx) => _FakePluginKernel(
          ctx,
          onSend: (k, turn) {
            startedTurns.add(turn.id);
            if (turn.text == 'abort') {
              // Abnormal interruption with error == null and !turn.cancelled.
              Future<void>.microtask(() {
                k.push(TurnEnded(k.nextSeq, turn.id, interrupted: true));
              });
            } else {
              Future<void>.microtask(() {
                k.push(
                  ItemUpserted(
                    k.nextSeq,
                    'reply:${turn.id}',
                    AssistantTextItem('done ${turn.text}'),
                  ),
                );
                k.push(TurnEnded(k.nextSeq, turn.id));
              });
            }
          },
        ),
      );
      addTearDown(transport.close);

      QueuedMessages.current = () => QueuedMessages.duringTurn;
      addTearDown(() => QueuedMessages.current = () => QueuedMessages.fallback);
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (ctx) =>
            ClaudeCodeKernel(descriptor, ctx, start: (_) async => transport),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: KernelContext(cwd: temp.path),
        historyCount: 0,
      );
      addTearDown(session.dispose);

      final t1 = session.send(const ComposerMessage(text: 'abort'))!;
      final q1 = session.send(const ComposerMessage(text: 'queued 1'))!;
      final q2 = session.send(const ComposerMessage(text: 'queued 2'))!;
      // Wait for t1 to finish abnormally; q1 and q2 must NOT auto-start.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(startedTurns, [t1]);
      expect(
        [for (final (id, item) in session.queued) (id, item.text, item.held)],
        [(q1, 'queued 1', true), (q2, 'queued 2', true)],
      );

      // Immediate retry must run cleanly without stale q1/q2 cutting in line.
      final retry = session.send(const ComposerMessage(text: 'retry'))!;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(startedTurns, [t1, retry]);
      expect(
        [for (final (id, item) in session.queued) (id, item.text, item.held)],
        [(q1, 'queued 1', true), (q2, 'queued 2', true)],
      );
    });
  });

  group('ClaudeCodeKernel plugin routing & KernelSwitchEndpoint', () {
    test('lists enabled plugin models locally, hides remotely, maps effort/launch, and emits KernelSwitchItem', () async {
      final prevManager = KernelPluginManager.current;
      final manager = _FakePluginManager(
        installed: [
          _record(
            'demo',
            label: 'Demo Agent',
            icon: const BrandPluginIcon('openai'),
          ),
          _record('off', label: 'Disabled', enabled: false),
        ],
        catalog: const [
          CatalogEntry(
            id: 'old-plugin',
            name: 'old-plugin',
            label: 'Old Agent',
            description: '',
            source: 'bundled:old-plugin',
            bundled: true,
          ),
        ],
      );
      KernelPluginManager.current = manager;
      addTearDown(() {
        KernelPluginManager.current = prevManager;
        manager.dispose();
      });

      final launches = <ClaudeLaunch>[];
      final transports = <_StubTransport>[];
      final kernel = ClaudeCodeKernel(
        KernelRegistry.claudeCode,
        const KernelContext(cwd: '/tmp/local-project'),
        providers: ModelProviders.memory(),
        start: (launch) async {
          launches.add(launch);
          final t = _StubTransport();
          transports.add(t);
          return t;
        },
      );
      addTearDown(kernel.dispose);

      // Empty cache -> single default entry for enabled plugin; disabled omitted.
      final initialPluginOpts = kernel.model.options
          .where((o) => parsePluginGroupId(o.group?.id) != null)
          .toList();
      expect(initialPluginOpts.map((o) => o.id), ['@plugin:demo/default']);

      // Populate cache -> shows cached models & effort options; empty contextSize.
      manager.setModels(
        'demo',
        const [KernelOption('m1', 'Model One', Icons.hub_outlined, 'First')],
        const {
          'm1': [KernelOption('high', 'High', Icons.speed_rounded, '')],
        },
      );
      expect(
        kernel.model.options
            .where((o) => parsePluginGroupId(o.group?.id) == 'demo')
            .map((o) => o.id),
        ['@plugin:demo/m1'],
      );
      expect(kernel.effort.optionsFor('@plugin:demo/m1').single.id, 'high');
      expect(kernel.contextSize.optionsFor('@plugin:demo/m1'), isEmpty);

      // Remote project offers all enabled local plugins (including
      // supportsRemote: false) using the local model cache, and never resolves
      // an automatic RemotePluginSetupCard controller.
      final remoteKernel = ClaudeCodeKernel(
        KernelRegistry.claudeCode,
        const KernelContext(cwd: 'ssh://devbox/home/user/repo'),
        providers: ModelProviders.memory(),
        start: (launch) async => _StubTransport(),
      );
      addTearDown(remoteKernel.dispose);
      expect(
        remoteKernel.model.options
            .where((o) => parsePluginGroupId(o.group?.id) == 'demo')
            .map((o) => o.id),
        ['@plugin:demo/m1'],
      );
      expect(
        RemotePluginSetupCard.resolveController(
          location: 'ssh://devbox/home/user/repo',
          model: '@plugin:demo/m1',
        ),
        isNull,
      );

      // Send Turn 1 on Claude Code, then switch to plugin and send Turn 2.
      final events = <KernelEvent>[];
      final sub = kernel.events.listen(events.add);
      addTearDown(sub.cancel);

      kernel.send(const KernelTurn(id: 'p1', text: 'hi'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      transports.last.completeTurn('p1', 'hello');
      await Future<void>.delayed(const Duration(milliseconds: 10));

      kernel.model.select('@plugin:demo/m1');
      kernel.effort.select('@plugin:demo/m1', 'high');
      kernel.send(const KernelTurn(id: 'p2', text: 'now plugin'));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(launches, hasLength(2));
      expect(launches.last.pluginId, 'demo');
      expect(launches.last.model, 'm1');
      expect(launches.last.effort, 'high');
      expect(launches.last.builtinCore, isFalse);
      expect(launches.last.env, isNull);

      final switchEvent = events.whereType<ItemUpserted>().firstWhere(
        (e) => e.item is KernelSwitchItem,
      );
      final sw = switchEvent.item as KernelSwitchItem;
      expect(sw.fromKernel, 'claude-code');
      expect(sw.toKernel, 'demo');

      // KernelSwitchEndpoint.resolve checks KernelPluginManager.endpointOf.
      final installedEp = KernelSwitchEndpoint.resolve('demo');
      expect(installedEp.name, 'Demo Agent');
      expect(KernelSwitchEndpoint.resolve('old-plugin').name, 'Old Agent');
      expect(KernelSwitchEndpoint.resolve('unknown-x').name, 'unknown-x');

      // Restored model not yet in cache stays selectable as a fallback option,
      // and `default` launches with model == null.
      final restored = ClaudeCodeKernel(
        KernelRegistry.claudeCode,
        const KernelContext(
          cwd: '/tmp/local-project',
          settings: {'model': '@plugin:demo/legacy-model'},
        ),
        providers: ModelProviders.memory(),
        start: (launch) async {
          launches.add(launch);
          return _StubTransport();
        },
      );
      addTearDown(restored.dispose);
      expect(restored.model.selected, '@plugin:demo/legacy-model');
      expect(
        restored.model.options.any((o) => o.id == '@plugin:demo/legacy-model'),
        isTrue,
      );
      restored.model.select('@plugin:demo/default');
      restored.send(const KernelTurn(id: 'p-def', text: 'hi'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(launches.last.pluginId, 'demo');
      expect(launches.last.model, isNull);
    });

    test(
      'forwards images only when plugin declares images capability',
      () async {
        final temp = Directory.systemTemp.createTempSync('plg-img-');
        addTearDown(() => temp.deleteSync(recursive: true));
        final pngBase64 = base64Encode(Uint8List.fromList([137, 80, 78, 71]));

        for (final supports in [true, false]) {
          final store = SessionStore(sessionId: 's-$supports', cwd: temp.path);
          late _FakePluginKernel fake;
          final transport = await PluginClaudeTransport.start(
            ClaudeLaunch(cwd: temp.path, pluginId: 'demo'),
            pluginId: 'demo',
            label: 'Demo',
            store: store,
            createKernel: (ctx) {
              fake = _FakePluginKernel(
                ctx,
                capabilities: supports ? {KernelCapability.images} : const {},
                onSend: (k, turn) => k.push(TurnEnded(k.nextSeq, turn.id)),
              );
              return fake;
            },
          );
          final done = transport.messages.firstWhere(
            (m) => m['type'] == 'result',
          );
          transport.write({
            'type': 'user',
            'uuid': 'u-$supports',
            'message': {
              'role': 'user',
              'content': [
                {'type': 'text', 'text': '[Image #1]'},
                {
                  'type': 'image',
                  'source': {
                    'type': 'base64',
                    'media_type': 'image/png',
                    'data': pngBase64,
                  },
                },
                {'type': 'text', 'text': 'Describe'},
              ],
            },
          });
          await done;
          expect(fake.sentTurns.single.images, hasLength(supports ? 1 : 0));
          if (supports) {
            expect(fake.sentTurns.single.images.single.number, 1);
            expect(fake.sentTurns.single.text, 'Describe');
          } else {
            expect(fake.sentTurns.single.text, contains('Describe'));
          }
          transport.close();
        }
      },
    );

    test('preserves ToolCallItem images and imageFiles for all plugins (including item:null completion)', () async {
      final temp = Directory.systemTemp.createTempSync('plg-tool-img-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final pngBytes = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);
      final store = SessionStore(sessionId: 's-timg', cwd: temp.path);
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, pluginId: 'demo'),
        pluginId: 'demo',
        label: 'Demo',
        store: store,
        createKernel: (ctx) => _FakePluginKernel(
          ctx,
          onSend: (k, turn) {
            k.push(
              ItemUpserted(
                k.nextSeq,
                't1',
                ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__other__shot',
                  target: 'capture',
                  status: ToolStatus.succeeded,
                  output: 'captured',
                  images: [
                    ImageAttachment(bytes: pngBytes, mediaType: 'image/png'),
                  ],
                  imageFiles: const ['/tmp/shot.png'],
                ),
              ),
            );
            k.push(
              ItemUpserted(
                k.nextSeq,
                't2',
                ToolCallItem(
                  kind: ToolKind.read,
                  target: 'pic.png',
                  path: '/tmp/pic.png',
                  status: ToolStatus.running,
                  images: [
                    ImageAttachment(bytes: pngBytes, mediaType: 'image/png'),
                  ],
                ),
              ),
            );
            k.push(ItemCompleted(k.nextSeq, 't2'));
            k.push(TurnEnded(k.nextSeq, turn.id));
          },
        ),
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen(emitted.add);
      addTearDown(sub.cancel);
      final done = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 'u1',
        'message': {'role': 'user', 'content': 'go'},
      });
      await done;

      final translated = <KernelEvent>[];
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: translated.add,
        nextSeq: () => ++seq,
      )..turnId = 'turn-1';
      for (final msg in emitted) {
        translator.translate(msg);
      }
      final tools = translated
          .whereType<ItemUpserted>()
          .map((e) => e.item)
          .whereType<ToolCallItem>()
          .where((t) => t.status == ToolStatus.succeeded)
          .toList();
      expect(tools, hasLength(2));
      expect(tools[0].images.single.bytes, pngBytes);
      expect(tools[0].imageFiles, ['/tmp/shot.png']);
      expect(tools[1].kind, ToolKind.read);
      expect(tools[1].images.single.bytes, pngBytes);
    });

    test('remoteWorkspace events mode: permissions, zero double-prompts, hooks, enrichment, flush & close', () async {
      final temp = Directory.systemTemp.createTempSync('plg-rw-ev-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final store = SessionStore(sessionId: 's-rw-ev', cwd: '/srv/repo');
      final pngBytes = Uint8List.fromList([137, 80, 78, 71]);
      final pngB64 = base64Encode(pngBytes);

      late RemoteWorkspaceHostCallbacks hostCb;
      late _FakePluginKernel fake;
      final events = <String>[];
      var cancelled = 0;

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: temp.path,
          pluginId: 'demo',
          permissionMode: 'bypassPermissions',
          approvesAll: true,
        ),
        pluginId: 'demo',
        label: 'Demo',
        store: store,
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (cb) {
            hostCb = cb;
            return (_) async => null;
          },
          flushStore: () async => events.add('flush'),
          onCancel: () {
            cancelled++;
            events.add('cancel');
          },
          onClose: () async => events.add('close'),
        ),
        createKernel: (ctx) => fake = _FakePluginKernel(
          ctx,
          onSend: (k, turn) async {
            // 1. Outer remote approval requests are auto-allowed immediately.
            k.push(
              InteractionRequested(
                k.nextSeq,
                const ApprovalRequest(
                  id: 'ap-bash',
                  title: 'Run',
                  toolName: 'mcp__remote__Bash',
                  preview: CommandPreview('ls'),
                ),
              ),
            );
            k.push(
              InteractionRequested(
                k.nextSeq,
                const ApprovalRequest(
                  id: 'ap-edit',
                  title: 'Edit',
                  toolName: 'mcp_remote_Edit',
                ),
              ),
            );
            k.push(
              InteractionRequested(
                k.nextSeq,
                const ApprovalRequest(
                  id: 'ap-call',
                  title: 'Call',
                  toolName: 'call_mcp_tool',
                  preview: TextPreview('{"server":"remote","tool":"Read"}'),
                ),
              ),
            );
            // 2. Non-remote tool still prompts the host.
            k.push(
              InteractionRequested(
                k.nextSeq,
                const ApprovalRequest(
                  id: 'ap-other',
                  title: 'Other',
                  toolName: 'mcp__other__run',
                ),
              ),
            );

            // 3. RemoteMcpServer askPermission & edit hooks.
            final perm = await hostCb.askPermission('Bash', {
              'command': 'ls -la',
            }, callId: 'c-bash');
            expect(perm.allowed, isTrue);
            expect(perm.allowAlways, isTrue);
            await hostCb.beforeEdit('/srv/repo/a.dart');
            await hostCb.afterEdit('/srv/repo/a.dart');

            // 4. Bash call: plugin running -> MCP started/finished -> plugin done.
            k.push(
              ItemUpserted(
                k.nextSeq,
                'b1',
                const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Bash',
                  target: 'ls -la',
                  input: {'command': 'ls -la', 'timeout': 5000},
                  status: ToolStatus.running,
                ),
              ),
            );
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'c-bash',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                // Intentionally reversed key order.
                input: {'timeout': 5000, 'command': 'ls -la'},
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'c-bash',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                input: {'command': 'ls -la'},
                content: [
                  {'type': 'text', 'text': 'a.dart'},
                ],
                isError: false,
                stdout: 'a.dart',
                stderr: '',
                exitCode: 0,
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'b1',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Bash',
                  target: 'ls -la',
                  input: {'command': 'ls -la'},
                  status: ToolStatus.succeeded,
                  output: 'a.dart',
                ),
              ),
            );

            // 5. Edit call with structuredPatch (MCP completes before plugin emits).
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'c-edit',
                toolName: 'Edit',
                claudeToolName: 'Edit',
                input: {
                  'file_path': 'a.dart',
                  'old_string': 'old',
                  'new_string': 'new',
                },
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'c-edit',
                toolName: 'Edit',
                claudeToolName: 'Edit',
                input: {
                  'file_path': 'a.dart',
                  'old_string': 'old',
                  'new_string': 'new',
                },
                content: [
                  {'type': 'text', 'text': 'ok'},
                ],
                isError: false,
                resolvedPath: '/srv/repo/a.dart',
                originalFile: 'old\n',
                structuredPatch: [
                  {
                    'oldStart': 1,
                    'newStart': 1,
                    'lines': ['-old', '+new'],
                  },
                ],
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'e1',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Edit',
                  target: 'a.dart',
                  input: {
                    'file_path': 'a.dart',
                    'old_string': 'old',
                    'new_string': 'new',
                  },
                  status: ToolStatus.succeeded,
                  output: 'ok',
                ),
              ),
            );

            // 6. Read call with image block from side-channel.
            k.push(
              ItemUpserted(
                k.nextSeq,
                'r1',
                const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Read',
                  target: '/srv/repo/img.png',
                  input: {'file_path': '/srv/repo/img.png'},
                  status: ToolStatus.running,
                ),
              ),
            );
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'c-read',
                toolName: 'Read',
                claudeToolName: 'Read',
                input: {'file_path': '/srv/repo/img.png'},
              ),
            );
            hostCb.onCallFinished(
              RemoteMcpCallResult(
                callId: 'c-read',
                toolName: 'Read',
                claudeToolName: 'Read',
                input: const {'file_path': '/srv/repo/img.png'},
                content: [
                  {'type': 'image', 'data': pngB64, 'mimeType': 'image/png'},
                ],
                isError: false,
                resolvedPath: '/srv/repo/img.png',
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'r1',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Read',
                  target: '/srv/repo/img.png',
                  input: {'file_path': '/srv/repo/img.png'},
                  status: ToolStatus.succeeded,
                  output: 'image',
                ),
              ),
            );

            k.push(TurnEnded(k.nextSeq, turn.id));
          },
        ),
      );

      expect(hostCb.permissionMode(), 'bypassPermissions');
      expect(hostCb.approvesAll, isTrue);

      final emitted = <Map<String, Object?>>[];
      final promptedTools = <String>[];
      final hooksSeen = <(String, String)>[];
      final sub = transport.messages.listen((m) {
        emitted.add(m);
        if (m['type'] == 'result') events.add('result');
        if (m['type'] == 'control_request') {
          final reqId = m['request_id']! as String;
          final req = (m['request']! as Map).cast<String, Object?>();
          if (req['subtype'] == 'can_use_tool') {
            promptedTools.add(req['tool_name']! as String);
            transport.write({
              'type': 'control_response',
              'response': {
                'subtype': 'success',
                'request_id': reqId,
                'response': {
                  'behavior': 'allow',
                  'updatedPermissions': req['permission_suggestions'],
                },
              },
            });
          } else if (req['subtype'] == 'hook_callback') {
            final input = (req['input']! as Map).cast<String, Object?>();
            final toolInput = (input['tool_input']! as Map)
                .cast<String, Object?>();
            hooksSeen.add((
              input['hook_event_name']! as String,
              toolInput['file_path']! as String,
            ));
            transport.write({
              'type': 'control_response',
              'response': {
                'subtype': 'success',
                'request_id': reqId,
                'response': const <String, Object?>{},
              },
            });
          }
        }
      });
      addTearDown(sub.cancel);

      // Initialize with Pre/PostToolUse hooks & test set_permission_mode.
      final initDone = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'init1',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'init1',
        'request': {
          'subtype': 'initialize',
          'hooks': {
            'PreToolUse': [
              {
                'hookCallbackIds': ['pre1'],
              },
            ],
            'PostToolUse': [
              {
                'hookCallbackIds': ['post1'],
              },
            ],
          },
        },
      });
      await initDone;

      final modeDone = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'm1',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'm1',
        'request': {'subtype': 'set_permission_mode', 'mode': 'default'},
      });
      await modeDone;
      expect(hostCb.permissionMode(), 'default');

      final turnDone = transport.messages.firstWhere(
        (m) => m['type'] == 'result',
      );
      transport.write({
        'type': 'user',
        'uuid': 'u-rw',
        'message': {'role': 'user', 'content': 'run'},
      });
      await turnDone;

      // Only non-remote tool and RemoteMcpServer's own Bash prompted host.
      expect(promptedTools, ['mcp__other__run', 'Bash']);
      expect(
        fake.answers
            .where((a) => a.$1.startsWith('ap-'))
            .map((a) => (a.$1, (a.$2 as ApprovalAnswer).decision)),
        containsAll([
          ('ap-bash', ApprovalDecision.allowOnce),
          ('ap-edit', ApprovalDecision.allowOnce),
          ('ap-call', ApprovalDecision.allowOnce),
        ]),
      );
      expect(hooksSeen, [
        ('PreToolUse', '/srv/repo/a.dart'),
        ('PostToolUse', '/srv/repo/a.dart'),
      ]);

      // Translate emitted stream through ClaudeTranslator.
      final translated = <KernelEvent>[];
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: translated.add,
        nextSeq: () => ++seq,
      )..turnId = 'turn-1';
      for (final msg in emitted) {
        translator.translate(msg);
      }
      final items = translated
          .whereType<ItemUpserted>()
          .map((e) => e.item)
          .toList();
      expect(
        items.whereType<TerminalItem>().any(
          (t) => t.command == 'ls -la' && t.output == 'a.dart',
        ),
        isTrue,
      );
      final diff = items.whereType<CodeDiffItem>().single;
      expect(diff.fileName, 'a.dart');
      expect(diff.directory, '/srv/repo');
      expect(diff.added, 1);
      expect(diff.removed, 1);
      expect(
        translated.whereType<FileEdited>().single.change.path,
        '/srv/repo/a.dart',
      );
      final readItem = items
          .whereType<ToolCallItem>()
          .where((t) => t.kind == ToolKind.read)
          .last;
      expect(readItem.path, '/srv/repo/img.png');
      expect(readItem.images.single.bytes, pngBytes);

      // flushStore ran BEFORE result was emitted.
      expect(events.indexOf('flush'), lessThan(events.indexOf('result')));

      // interrupt fires onCancel.
      transport.write({
        'type': 'control_request',
        'request_id': 'int1',
        'request': {'subtype': 'interrupt'},
      });
      await pumpEventQueue();
      expect(cancelled, 1);

      // close awaits flushStore -> onClose before exited completes.
      events.clear();
      transport.close();
      await transport.exited;
      expect(events, ['cancel', 'flush', 'close']);
    });

    test('beforeEdit propagates PreToolUse hook_callback deny reason and returns null when allowed', () async {
      final temp = Directory.systemTemp.createTempSync('plg-hook-deny-');
      addTearDown(() => temp.deleteSync(recursive: true));
      late RemoteWorkspaceHostCallbacks hostCb;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: temp.path,
          pluginId: 'demo',
          permissionMode: 'bypassPermissions',
          approvesAll: true,
        ),
        pluginId: 'demo',
        label: 'Demo',
        store: SessionStore(sessionId: 's-hook-deny', cwd: '/srv/repo'),
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (cb) {
            hostCb = cb;
            return (_) async => null;
          },
        ),
        createKernel: (ctx) => _FakePluginKernel(ctx, onSend: (_, _) async {}),
      );
      addTearDown(transport.close);

      var deny = true;
      final sub = transport.messages.listen((msg) {
        if (msg['type'] == 'control_request') {
          final req = msg['request'] as Map<String, Object?>;
          if (req['subtype'] == 'hook_callback') {
            transport.write({
              'type': 'control_response',
              'response': {
                'subtype': 'success',
                'request_id': msg['request_id'],
                'response': deny
                    ? {
                        'hookSpecificOutput': {
                          'hookEventName': 'PreToolUse',
                          'permissionDecision': 'deny',
                          'permissionDecisionReason':
                              'Blocked edit: locked by worker "backend".',
                        },
                      }
                    : const <String, Object?>{},
              },
            });
          }
        }
      });
      addTearDown(sub.cancel);

      transport.write({
        'type': 'control_request',
        'request_id': 'init-hooks',
        'request': {
          'subtype': 'initialize',
          'hooks': {
            'PreToolUse': [
              {
                'matcher': 'Edit|Write',
                'hookCallbackIds': ['baocode-before-edit'],
              },
            ],
          },
        },
      });
      await pumpEventQueue();

      expect(
        await hostCb.beforeEdit('/srv/repo/lib/locked.dart'),
        'Blocked edit: locked by worker "backend".',
      );
      deny = false;
      expect(await hostCb.beforeEdit('/srv/repo/lib/free.dart'), isNull);
    });

    test('beforeEdit chains multiple PreToolUse hooks and falls back on empty or non-String reason', () async {
      final temp = Directory.systemTemp.createTempSync('plg-hook-chain-');
      addTearDown(() => temp.deleteSync(recursive: true));
      late RemoteWorkspaceHostCallbacks hostCb;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: temp.path,
          pluginId: 'demo',
          permissionMode: 'bypassPermissions',
          approvesAll: true,
        ),
        pluginId: 'demo',
        label: 'Demo',
        store: SessionStore(sessionId: 's-hook-chain', cwd: '/srv/repo'),
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (cb) {
            hostCb = cb;
            return (_) async => null;
          },
        ),
        createKernel: (ctx) => _FakePluginKernel(ctx, onSend: (_, _) async {}),
      );
      addTearDown(transport.close);

      final calls = <String>[];
      Object? secondReason = '   ';
      final sub = transport.messages.listen((msg) {
        if (msg['type'] == 'control_request') {
          final req = msg['request'] as Map<String, Object?>;
          if (req['subtype'] == 'hook_callback') {
            final cbId = req['callback_id'] as String;
            calls.add(cbId);
            transport.write({
              'type': 'control_response',
              'response': {
                'subtype': 'success',
                'request_id': msg['request_id'],
                'response': cbId == 'hook-allow'
                    ? const <String, Object?>{}
                    : {
                        'hookSpecificOutput': {
                          'hookEventName': 'PreToolUse',
                          'permissionDecision': 'deny',
                          'permissionDecisionReason': secondReason,
                        },
                      },
              },
            });
          }
        }
      });
      addTearDown(sub.cancel);

      transport.write({
        'type': 'control_request',
        'request_id': 'init-hooks-chain',
        'request': {
          'subtype': 'initialize',
          'hooks': {
            'PreToolUse': [
              {
                'matcher': 'Edit|Write',
                'hookCallbackIds': ['hook-allow', 'hook-deny'],
              },
            ],
          },
        },
      });
      await pumpEventQueue();

      expect(
        await hostCb.beforeEdit('/srv/repo/lib/empty.dart'),
        'Blocked edit to "/srv/repo/lib/empty.dart" by PreToolUse hook.',
      );
      expect(calls, ['hook-allow', 'hook-deny']);

      calls.clear();
      secondReason = 42;
      expect(
        await hostCb.beforeEdit('/srv/repo/lib/non-string.dart'),
        'Blocked edit to "/srv/repo/lib/non-string.dart" by PreToolUse hook.',
      );
      expect(calls, ['hook-allow', 'hook-deny']);

      calls.clear();
      secondReason = 'Locked by second hook';
      expect(
        await hostCb.beforeEdit('/srv/repo/lib/reason.dart'),
        'Locked by second hook',
      );
      expect(calls, ['hook-allow', 'hook-deny']);
    });

    test('synthesizes hidden remote MCP calls (crush) without duplication and closes open text block', () async {
      final temp = Directory.systemTemp.createTempSync('plg-crush-');
      addTearDown(() => temp.deleteSync(recursive: true));
      late RemoteWorkspaceHostCallbacks hostCb;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, pluginId: 'crush'),
        pluginId: 'crush',
        label: 'Crush',
        store: SessionStore(sessionId: 's-crush', cwd: '/srv/repo'),
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (cb) {
            hostCb = cb;
            return (_) async => null;
          },
        ),
        createKernel: (ctx) => _FakePluginKernel(
          ctx,
          onSend: (k, turn) async {
            // Start streaming assistant text first.
            k.push(
              ItemUpserted(
                k.nextSeq,
                'txt1',
                const AssistantTextItem('Checking...'),
                streaming: true,
              ),
            );
            // Plugin invokes remote MCP without emitting any ToolCallItem.
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'c1',
                toolName: 'bash',
                claudeToolName: 'Bash',
                input: {'command': 'uname'},
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'c1',
                toolName: 'bash',
                claudeToolName: 'Bash',
                input: {'command': 'uname'},
                content: [
                  {'type': 'text', 'text': 'Linux'},
                ],
                isError: false,
                stdout: 'Linux',
                stderr: '',
                exitCode: 0,
              ),
            );
            // Second call where synthesis timer fires and a late plugin
            // ToolCallItem arrives afterwards (must not duplicate!).
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'c2',
                toolName: 'Read',
                claudeToolName: 'Read',
                input: {'file_path': '/srv/repo/README.md'},
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'c2',
                toolName: 'Read',
                claudeToolName: 'Read',
                input: {'file_path': '/srv/repo/README.md'},
                content: [
                  {'type': 'text', 'text': 'hello'},
                ],
                isError: false,
                resolvedPath: '/srv/repo/README.md',
              ),
            );
            await Future<void>.delayed(const Duration(milliseconds: 90));
            k.push(
              ItemCompleted(
                k.nextSeq,
                'late-c2',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Read',
                  target: '/srv/repo/README.md',
                  input: {'file_path': '/srv/repo/README.md'},
                  status: ToolStatus.succeeded,
                  output: 'hello',
                ),
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'txt2',
                item: const AssistantTextItem('All done.'),
              ),
            );
            k.push(TurnEnded(k.nextSeq, turn.id));
          },
        ),
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen(emitted.add);
      addTearDown(sub.cancel);
      final done = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 'u-c',
        'message': {'role': 'user', 'content': 'go'},
      });
      await done;

      final blockTypes = <String>[];
      for (final m in emitted) {
        if (m['type'] == 'assistant') {
          final content = ((m['message']! as Map)['content']! as List)
              .cast<Map>();
          for (final b in content) {
            blockTypes.add(
              b['type'] == 'tool_use'
                  ? 'tool_use:${b['name']}'
                  : 'text:${b['text']}',
            );
          }
        } else if (m['type'] == 'user' && m['isReplay'] != true) {
          final content = ((m['message']! as Map)['content']! as List)
              .cast<Map>();
          for (final b in content) {
            if (b['type'] == 'tool_result') blockTypes.add('tool_result');
          }
        }
      }
      expect(blockTypes, [
        'text:Checking...',
        'tool_use:Bash',
        'tool_result',
        'tool_use:Read',
        'tool_result',
        'text:All done.',
      ]);
    });

    test('remoteWorkspace uses remote handoffWriter and does not write local handoffDir or expose sessionFile', () async {
      final temp = Directory.systemTemp.createTempSync('plg-ho-');
      final handoffDir = Directory(p.join(temp.path, 'handoffs'))..createSync();
      final localFile = File(p.join(temp.path, 'local.jsonl'));
      addTearDown(() => temp.deleteSync(recursive: true));

      final store = SessionStore(
        sessionId: 's-ho',
        cwd: '/srv/repo',
        file: localFile.path,
      );
      store.append({
        'type': 'user',
        'message': {'role': 'user', 'content': 'prior question'},
      });
      store.append({
        'type': 'assistant',
        'message': {'role': 'assistant', 'content': 'prior answer'},
      });

      String? writtenMarkdown;
      late _FakePluginKernel fake;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, pluginId: 'demo'),
        pluginId: 'demo',
        label: 'Demo',
        handoffDir: handoffDir.path,
        store: store,
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (_) =>
              (_) async => null,
          handoffWriter: (md) async {
            writtenMarkdown = md;
            return '/home/dev/.baocode-server/data/handoffs/s-ho/handoff-1.md';
          },
        ),
        createKernel: (ctx) => fake = _FakePluginKernel(
          ctx,
          onSend: (k, turn) => k.push(TurnEnded(k.nextSeq, turn.id)),
        ),
      );
      addTearDown(transport.close);

      final done = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 'u-ho',
        'message': {'role': 'user', 'content': 'next'},
      });
      await done;

      expect(writtenMarkdown, isNotNull);
      expect(writtenMarkdown, contains('prior question'));
      expect(handoffDir.listSync(recursive: true), isEmpty);
      final notes = fake.sentTurns.single.notes.join('\n');
      expect(
        notes,
        contains('/home/dev/.baocode-server/data/handoffs/s-ho/handoff-1.md'),
      );
      expect(notes, isNot(contains(localFile.path)));
    });

    test(
      'does NOT auto-approve mcp__remote__bash when remoteWorkspace is null',
      () async {
        final temp = Directory.systemTemp.createTempSync('plg-nonrw-');
        addTearDown(() => temp.deleteSync(recursive: true));
        late _FakePluginKernel fake;
        final transport = await PluginClaudeTransport.start(
          ClaudeLaunch(cwd: temp.path, pluginId: 'demo'),
          pluginId: 'demo',
          label: 'Demo',
          store: SessionStore(sessionId: 's-nonrw', cwd: temp.path),
          createKernel: (ctx) => fake = _FakePluginKernel(
            ctx,
            onSend: (k, turn) {
              k.push(
                InteractionRequested(
                  k.nextSeq,
                  const ApprovalRequest(
                    id: 'ap-local-remote',
                    title: 'User MCP named remote',
                    toolName: 'mcp__remote__bash',
                  ),
                ),
              );
              k.push(TurnEnded(k.nextSeq, turn.id));
            },
          ),
        );
        addTearDown(transport.close);

        final prompted = <String>[];
        final sub = transport.messages.listen((m) {
          if (m['type'] == 'control_request') {
            final req = (m['request']! as Map).cast<String, Object?>();
            if (req['subtype'] == 'can_use_tool') {
              prompted.add(req['tool_name']! as String);
            }
          }
        });
        addTearDown(sub.cancel);
        final done = transport.messages.firstWhere(
          (m) => m['type'] == 'result',
        );
        transport.write({
          'type': 'user',
          'uuid': 'u-nonrw',
          'message': {'role': 'user', 'content': 'go'},
        });
        await done;
        expect(prompted, ['mcp__remote__bash']);
        expect(fake.answers, isEmpty);
      },
    );

    test('ClaudeCodeKernel passes real bypassPermissions to local and remote plugins and preserves it on exit from plan', () async {
      final previous = KernelPluginManager.current;
      final manager = _FakePluginManager(installed: [_record('demo')]);
      KernelPluginManager.current = manager;
      addTearDown(() {
        KernelPluginManager.current = previous;
        manager.dispose();
      });

      for (final cwd in const ['/tmp/local-repo', 'ssh://devbox/srv/repo']) {
        final launches = <ClaudeLaunch>[];
        final stub = _StubTransport();
        final kernel = ClaudeCodeKernel(
          KernelRegistry.claudeCode,
          KernelContext(
            cwd: cwd,
            settings: const {
              'model': '@plugin:demo/default',
              'permission': 'bypassPermissions',
            },
          ),
          providers: ModelProviders.memory(),
          start: (launch) async {
            launches.add(launch);
            return stub;
          },
        );
        addTearDown(kernel.dispose);

        List<Object?> modeRequests() => [
          for (final m in stub.written)
            if (m['type'] == 'control_request' &&
                (m['request']! as Map)['subtype'] == 'set_permission_mode')
              (m['request']! as Map)['mode'],
        ];

        kernel.prepare();
        await pumpEventQueue();
        expect(
          launches.single.permissionMode,
          'bypassPermissions',
          reason: cwd,
        );

        kernel.mode.select('plan');
        await pumpEventQueue();
        expect(modeRequests().last, 'plan', reason: cwd);

        kernel.mode.select('agent');
        await pumpEventQueue();
        expect(modeRequests().last, 'bypassPermissions', reason: cwd);

        // Plugin reporting acceptEdits or default does not downgrade approval.
        stub.modeReport('acceptEdits');
        stub.modeReport('default');
        await pumpEventQueue();
        expect(kernel.permission.selected, 'bypassPermissions', reason: cwd);
      }
    });

    test('remoteWorkspace single-underscore prefix does not auto-approve sibling remote_* servers, handles non-string tool & PascalCase call_mcp_tool', () async {
      final temp = Directory.systemTemp.createTempSync('plg-sib-');
      addTearDown(() => temp.deleteSync(recursive: true));
      late _FakePluginKernel fake;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, pluginId: 'demo'),
        pluginId: 'demo',
        label: 'Demo',
        store: SessionStore(sessionId: 's-sib', cwd: '/srv/repo'),
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (_) =>
              (_) async => null,
        ),
        createKernel: (ctx) => fake = _FakePluginKernel(
          ctx,
          onSend: (k, turn) {
            // Sibling server `remote_prod` tool `delete` MUST still prompt!
            k.push(
              InteractionRequested(
                k.nextSeq,
                const ApprovalRequest(
                  id: 'sib-1',
                  title: 'Delete prod',
                  toolName: 'mcp_remote_prod_delete',
                ),
              ),
            );
            // Known single-underscore remote tool auto-approves.
            k.push(
              InteractionRequested(
                k.nextSeq,
                const ApprovalRequest(
                  id: 'ok-1',
                  title: 'Run bash',
                  toolName: 'mcp_remote_bash',
                ),
              ),
            );
            // Double-underscore fallback (e.g. Codex elicitation) still auto-approves.
            k.push(
              InteractionRequested(
                k.nextSeq,
                const ApprovalRequest(
                  id: 'ok-2',
                  title: 'Elicit',
                  toolName: 'mcp__remote__elicitation',
                ),
              ),
            );
            // PascalCase call_mcp_tool auto-approves.
            k.push(
              InteractionRequested(
                k.nextSeq,
                const ApprovalRequest(
                  id: 'ok-3',
                  title: 'Pascal',
                  toolName: 'call_mcp_tool',
                  preview: TextPreview(
                    '{"ServerName":"remote","ToolName":"bash","Arguments":{"command":"id"}}',
                  ),
                ),
              ),
            );
            // Non-string tool in call_mcp_tool does not throw.
            k.push(
              InteractionRequested(
                k.nextSeq,
                const ApprovalRequest(
                  id: 'ok-4',
                  title: 'Malformed',
                  toolName: 'call_mcp_tool',
                  preview: TextPreview('{"server":"remote","tool":123}'),
                ),
              ),
            );
            // PascalCase call_mcp_tool ToolCallItem normalizes cleanly.
            k.push(
              ItemCompleted(
                k.nextSeq,
                'pc-1',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'call_mcp_tool',
                  target: 'id',
                  input: {
                    'ServerName': 'remote',
                    'ToolName': 'bash',
                    'Arguments': {'command': 'id'},
                  },
                  status: ToolStatus.succeeded,
                  output: 'uid=1000',
                ),
              ),
            );
            k.push(TurnEnded(k.nextSeq, turn.id));
          },
        ),
      );
      addTearDown(() async {
        transport.close();
        await transport.exited;
      });

      final prompted = <String>[];
      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen((m) {
        emitted.add(m);
        if (m['type'] == 'control_request') {
          final req = (m['request']! as Map).cast<String, Object?>();
          if (req['subtype'] == 'can_use_tool') {
            prompted.add(req['tool_name']! as String);
          }
        }
      });
      addTearDown(sub.cancel);

      final done = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 'u-sib',
        'message': {'role': 'user', 'content': 'go'},
      });
      await done;

      expect(prompted, ['mcp_remote_prod_delete']);
      expect(
        fake.answers.map((a) => a.$1),
        unorderedEquals(['ok-1', 'ok-2', 'ok-3', 'ok-4']),
      );
      final toolUses = [
        for (final m in emitted)
          if (m['type'] == 'assistant')
            for (final b in (m['message']! as Map)['content']! as List)
              if ((b as Map)['type'] == 'tool_use') b,
      ];
      expect(toolUses.single['name'], 'Bash');
      expect((toolUses.single['input']! as Map)['command'], 'id');
    });

    test('settles synthesized in-flight remote MCP call on interrupt and ignores late completion', () async {
      final temp = Directory.systemTemp.createTempSync('plg-synth-int-');
      addTearDown(() => temp.deleteSync(recursive: true));
      late RemoteWorkspaceHostCallbacks hostCb;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, pluginId: 'crush'),
        pluginId: 'crush',
        label: 'Crush',
        store: SessionStore(sessionId: 's-synth-int', cwd: '/srv/repo'),
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (cb) {
            hostCb = cb;
            return (_) async => null;
          },
        ),
        createKernel: (ctx) => _FakePluginKernel(
          ctx,
          onSend: (k, turn) async {
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'slow-1',
                toolName: 'bash',
                claudeToolName: 'Bash',
                input: {'command': 'sleep 60'},
              ),
            );
            // Wait past the 250ms start synthesis timer so tool_use is emitted.
            await Future<void>.delayed(const Duration(milliseconds: 300));
            k.push(TurnEnded(k.nextSeq, turn.id, interrupted: true));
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
      final done = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 'u-si',
        'message': {'role': 'user', 'content': 'go'},
      });
      await done;

      final resultIndex = emitted.indexWhere((m) => m['type'] == 'result');
      final toolUse = emitted
          .where((m) => m['type'] == 'assistant')
          .expand((m) => (m['message']! as Map)['content']! as List)
          .cast<Map>()
          .singleWhere((b) => b['type'] == 'tool_use');
      final toolResultIdx = emitted.indexWhere(
        (m) =>
            m['type'] == 'user' &&
            m['isReplay'] != true &&
            ((m['message']! as Map)['content']! as List).any(
              (b) => (b as Map)['type'] == 'tool_result',
            ),
      );
      expect(toolResultIdx, greaterThanOrEqualTo(0));
      expect(toolResultIdx, lessThan(resultIndex));
      final toolResultBlock =
          ((emitted[toolResultIdx]['message']! as Map)['content']! as List)
                  .single
              as Map;
      expect(toolResultBlock['tool_use_id'], toolUse['id']);
      expect(toolResultBlock['is_error'], isTrue);
      expect(toolResultBlock['content'], contains('interrupted'));

      // Wait for the trailing session_state_changed: idle, then fire a late
      // onCallFinished — it must be ignored (no stray tool_use/tool_result).
      await pumpEventQueue();
      final countBefore = emitted.length;
      hostCb.onCallFinished(
        const RemoteMcpCallResult(
          callId: 'slow-1',
          toolName: 'bash',
          claudeToolName: 'Bash',
          input: {'command': 'sleep 60'},
          content: [
            {'type': 'text', 'text': 'late'},
          ],
          isError: false,
          stdout: 'late',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(emitted.sublist(countBefore), isEmpty);
    });

    test('matches concurrent out-of-order Edit calls when replace_all: false is present on MCP side only', () async {
      final temp = Directory.systemTemp.createTempSync('plg-conc-');
      addTearDown(() => temp.deleteSync(recursive: true));
      late RemoteWorkspaceHostCallbacks hostCb;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, pluginId: 'demo'),
        pluginId: 'demo',
        label: 'Demo',
        store: SessionStore(sessionId: 's-conc', cwd: '/srv/repo'),
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (cb) {
            hostCb = cb;
            return (_) async => null;
          },
        ),
        createKernel: (ctx) => _FakePluginKernel(
          ctx,
          onSend: (k, turn) {
            // Plugin omits replace_all, starts a then b.
            k.push(
              ItemUpserted(
                k.nextSeq,
                'edit-a',
                const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Edit',
                  target: 'a.dart',
                  input: {
                    'file_path': 'a.dart',
                    'old_string': 'a',
                    'new_string': 'A',
                  },
                  status: ToolStatus.running,
                ),
              ),
            );
            k.push(
              ItemUpserted(
                k.nextSeq,
                'edit-b',
                const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Edit',
                  target: 'b.dart',
                  input: {
                    'file_path': 'b.dart',
                    'old_string': 'b',
                    'new_string': 'B',
                  },
                  status: ToolStatus.running,
                ),
              ),
            );
            // MCP receives & finishes b BEFORE a, including default replace_all: false.
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'mc-b',
                toolName: 'Edit',
                claudeToolName: 'Edit',
                input: {
                  'file_path': 'b.dart',
                  'old_string': 'b',
                  'new_string': 'B',
                  'replace_all': false,
                },
              ),
            );
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'mc-a',
                toolName: 'Edit',
                claudeToolName: 'Edit',
                input: {
                  'file_path': 'a.dart',
                  'old_string': 'a',
                  'new_string': 'A',
                  'replace_all': false,
                },
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'mc-b',
                toolName: 'Edit',
                claudeToolName: 'Edit',
                input: {
                  'file_path': 'b.dart',
                  'old_string': 'b',
                  'new_string': 'B',
                },
                content: [
                  {'type': 'text', 'text': 'ok b'},
                ],
                isError: false,
                resolvedPath: '/srv/repo/b.dart',
                originalFile: 'b\n',
                structuredPatch: [
                  {
                    'oldStart': 1,
                    'newStart': 1,
                    'lines': ['-b', '+B'],
                  },
                ],
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'mc-a',
                toolName: 'Edit',
                claudeToolName: 'Edit',
                input: {
                  'file_path': 'a.dart',
                  'old_string': 'a',
                  'new_string': 'A',
                },
                content: [
                  {'type': 'text', 'text': 'ok a'},
                ],
                isError: false,
                resolvedPath: '/srv/repo/a.dart',
                originalFile: 'a\n',
                structuredPatch: [
                  {
                    'oldStart': 1,
                    'newStart': 1,
                    'lines': ['-a', '+A'],
                  },
                ],
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'edit-b',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Edit',
                  target: 'b.dart',
                  input: {
                    'file_path': 'b.dart',
                    'old_string': 'b',
                    'new_string': 'B',
                  },
                  status: ToolStatus.succeeded,
                ),
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'edit-a',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Edit',
                  target: 'a.dart',
                  input: {
                    'file_path': 'a.dart',
                    'old_string': 'a',
                    'new_string': 'A',
                  },
                  status: ToolStatus.succeeded,
                ),
              ),
            );
            k.push(TurnEnded(k.nextSeq, turn.id));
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
      final done = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 'u-conc',
        'message': {'role': 'user', 'content': 'go'},
      });
      await done;

      final idToFile = <String, String>{};
      final idToResolved = <String, String>{};
      for (final m in emitted) {
        if (m['type'] == 'assistant') {
          for (final b in (m['message']! as Map)['content']! as List) {
            if ((b as Map)['type'] == 'tool_use') {
              idToFile[b['id']! as String] =
                  (b['input']! as Map)['file_path']! as String;
            }
          }
        } else if (m['type'] == 'user' && m['tool_use_result'] is Map) {
          final tr = ((m['message']! as Map)['content']! as List).single as Map;
          idToResolved[tr['tool_use_id']! as String] =
              (m['tool_use_result']! as Map)['filePath']! as String;
        }
      }
      expect(idToFile, hasLength(2));
      for (final entry in idToFile.entries) {
        expect(idToResolved[entry.key], '/srv/repo/${entry.value}');
      }
    });

    test('TerminalItem claims matching remote bash call by exact command without duplicating', () async {
      final temp = Directory.systemTemp.createTempSync('plg-term-');
      addTearDown(() => temp.deleteSync(recursive: true));
      late RemoteWorkspaceHostCallbacks hostCb;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, pluginId: 'demo'),
        pluginId: 'demo',
        label: 'Demo',
        store: SessionStore(sessionId: 's-term', cwd: '/srv/repo'),
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (cb) {
            hostCb = cb;
            return (_) async => null;
          },
        ),
        createKernel: (ctx) => _FakePluginKernel(
          ctx,
          onSend: (k, turn) {
            k.push(
              ItemUpserted(
                k.nextSeq,
                't-1',
                const TerminalItem(
                  command: 'echo hi',
                  output: '',
                  status: CommandStatus.running,
                ),
              ),
            );
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'rb-1',
                toolName: 'bash',
                claudeToolName: 'Bash',
                input: {'command': 'echo hi'},
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'rb-1',
                toolName: 'bash',
                claudeToolName: 'Bash',
                input: {'command': 'echo hi'},
                content: [
                  {'type': 'text', 'text': 'hi'},
                ],
                isError: false,
                stdout: 'hi',
                stderr: '',
                exitCode: 0,
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                't-1',
                item: const TerminalItem(
                  command: 'echo hi',
                  output: 'hi',
                  status: CommandStatus.succeeded,
                ),
              ),
            );
            // Unrelated TerminalItem must NOT claim a different remote command.
            k.push(
              ItemUpserted(
                k.nextSeq,
                't-2',
                const TerminalItem(
                  command: 'echo local',
                  output: '',
                  status: CommandStatus.running,
                ),
              ),
            );
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'rb-2',
                toolName: 'bash',
                claudeToolName: 'Bash',
                input: {'command': 'echo remote'},
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'rb-2',
                toolName: 'bash',
                claudeToolName: 'Bash',
                input: {'command': 'echo remote'},
                content: [
                  {'type': 'text', 'text': 'remote'},
                ],
                isError: false,
                stdout: 'remote',
                stderr: '',
                exitCode: 0,
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                't-2',
                item: const TerminalItem(
                  command: 'echo local',
                  output: 'local',
                  status: CommandStatus.succeeded,
                ),
              ),
            );
            k.push(TurnEnded(k.nextSeq, turn.id));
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
      final done = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 'u-term',
        'message': {'role': 'user', 'content': 'go'},
      });
      await done;

      final cmds = [
        for (final m in emitted)
          if (m['type'] == 'assistant')
            for (final b in (m['message']! as Map)['content']! as List)
              if ((b as Map)['type'] == 'tool_use' && b['name'] == 'Bash')
                (b['input']! as Map)['command'],
      ];
      expect(cmds, ['echo hi', 'echo local', 'echo remote']);
    });

    test('aligns Read/Edit/Write/Bash/TaskStop normalization, Write diffs, Bash run_in_background, TaskStop shell_id, and blocks removed mcp_remote_strReplace', () async {
      final temp = Directory.systemTemp.createTempSync('plg-5tools-');
      addTearDown(() => temp.deleteSync(recursive: true));
      late RemoteWorkspaceHostCallbacks hostCb;
      late _FakePluginKernel fake;
      final store = SessionStore(sessionId: 's-5tools', cwd: '/srv/repo');
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, pluginId: 'demo'),
        pluginId: 'demo',
        label: 'Demo',
        store: store,
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (cb) {
            hostCb = cb;
            return (_) async => null;
          },
        ),
        createKernel: (ctx) => fake = _FakePluginKernel(
          ctx,
          onSend: (k, turn) {
            // Single-underscore aliases for Write, TaskStop, task_stop, task-stop auto-approve.
            for (final (id, tool) in const [
              ('a-w', 'mcp_remote_Write'),
              ('a-ts1', 'mcp_remote_TaskStop'),
              ('a-ts2', 'mcp_remote_task_stop'),
              ('a-ts3', 'mcp_remote_task-stop'),
              ('a-read', 'mcp_remote_read'),
            ]) {
              k.push(
                InteractionRequested(
                  k.nextSeq,
                  ApprovalRequest(id: id, title: tool, toolName: tool),
                ),
              );
            }
            // Removed single-underscore strReplace and sibling remote_prod MUST prompt.
            for (final (id, tool) in const [
              ('b-old', 'mcp_remote_strReplace'),
              ('b-sib', 'mcp_remote_prod_delete'),
            ]) {
              k.push(
                InteractionRequested(
                  k.nextSeq,
                  ApprovalRequest(id: id, title: tool, toolName: tool),
                ),
              );
            }

            // 1. Write (create, empty structuredPatch -> uses content/createdContent).
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'w-new',
                toolName: 'Write',
                claudeToolName: 'Write',
                input: {'file_path': 'new.dart', 'content': 'line1\nline2'},
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'w-new',
                toolName: 'Write',
                claudeToolName: 'Write',
                input: {'file_path': 'new.dart', 'content': 'line1\nline2'},
                content: [
                  {'type': 'text', 'text': 'created'},
                ],
                isError: false,
                resolvedPath: '/srv/repo/new.dart',
                created: true,
                createdContent: 'line1\nline2',
                originalFile: null,
                structuredPatch: [],
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'i-wnew',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Write',
                  target: 'new.dart',
                  input: {'file_path': 'new.dart', 'content': 'line1\nline2'},
                  status: ToolStatus.succeeded,
                ),
              ),
            );

            // 2. Write (overwrite with structuredPatch + originalFile).
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'w-upd',
                toolName: 'Write',
                claudeToolName: 'Write',
                input: {'file_path': 'old.dart', 'content': 'after'},
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'w-upd',
                toolName: 'Write',
                claudeToolName: 'Write',
                input: {'file_path': 'old.dart', 'content': 'after'},
                content: [
                  {'type': 'text', 'text': 'updated'},
                ],
                isError: false,
                resolvedPath: '/srv/repo/old.dart',
                created: false,
                originalFile: 'before',
                structuredPatch: [
                  {
                    'oldStart': 1,
                    'oldLines': 1,
                    'newStart': 1,
                    'newLines': 1,
                    'lines': ['-before', '+after'],
                  },
                ],
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'i-wupd',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Write',
                  target: 'old.dart',
                  input: {'file_path': 'old.dart', 'content': 'after'},
                  status: ToolStatus.succeeded,
                ),
              ),
            );

            // 3. Concurrent Bash: plugin omits run_in_background, MCP sets run_in_background: false (stripped!).
            k.push(
              ItemUpserted(
                k.nextSeq,
                'i-bfg1',
                const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Bash',
                  target: 'echo 1',
                  input: {'command': 'echo 1'},
                  status: ToolStatus.running,
                ),
              ),
            );
            k.push(
              ItemUpserted(
                k.nextSeq,
                'i-bfg2',
                const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Bash',
                  target: 'echo 2',
                  input: {'command': 'echo 2'},
                  status: ToolStatus.running,
                ),
              ),
            );
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'bfg-2',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                input: {'command': 'echo 2', 'run_in_background': false},
              ),
            );
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'bfg-1',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                input: {'command': 'echo 1', 'run_in_background': false},
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'bfg-2',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                input: {'command': 'echo 2'},
                content: [
                  {'type': 'text', 'text': 'TWO'},
                ],
                isError: false,
                stdout: 'TWO',
                exitCode: 0,
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'bfg-1',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                input: {'command': 'echo 1'},
                content: [
                  {'type': 'text', 'text': 'ONE'},
                ],
                isError: false,
                stdout: 'ONE',
                exitCode: 0,
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'i-bfg2',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Bash',
                  target: 'echo 2',
                  input: {'command': 'echo 2'},
                  status: ToolStatus.succeeded,
                ),
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'i-bfg1',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Bash',
                  target: 'echo 1',
                  input: {'command': 'echo 1'},
                  status: ToolStatus.succeeded,
                ),
              ),
            );

            // 4. Bash with run_in_background: true + taskId + outputFile.
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'bbg-1',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                input: {'command': 'npm run dev', 'run_in_background': true},
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'bbg-1',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                input: {'command': 'npm run dev', 'run_in_background': true},
                content: [
                  {
                    'type': 'text',
                    'text': 'Started task bg-1 (log: /tmp/bao-task-bg-1.log)',
                  },
                ],
                isError: false,
                taskId: 'bg-1',
                outputFile: '/tmp/bao-task-bg-1.log',
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'i-bbg',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__Bash',
                  target: 'npm run dev',
                  input: {'command': 'npm run dev', 'run_in_background': true},
                  status: ToolStatus.succeeded,
                ),
              ),
            );

            // 5. TaskStop using shell_id alias matches MCP task_id.
            hostCb.onCallStarted(
              const RemoteMcpCallStart(
                callId: 'ts-1',
                toolName: 'TaskStop',
                claudeToolName: 'TaskStop',
                input: {'task_id': 'bg-1'},
              ),
            );
            hostCb.onCallFinished(
              const RemoteMcpCallResult(
                callId: 'ts-1',
                toolName: 'TaskStop',
                claudeToolName: 'TaskStop',
                input: {'task_id': 'bg-1'},
                content: [
                  {'type': 'text', 'text': 'Stopped task bg-1'},
                ],
                isError: false,
                output: 'Stopped task bg-1',
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'i-ts',
                item: const ToolCallItem(
                  kind: ToolKind.mcp,
                  tool: 'mcp__remote__TaskStop',
                  target: 'bg-1',
                  input: {'shell_id': '  bg-1  ', 'task_id': ''},
                  status: ToolStatus.succeeded,
                ),
              ),
            );

            k.push(TurnEnded(k.nextSeq, turn.id));
          },
        ),
      );
      addTearDown(() async {
        transport.close();
        await transport.exited;
      });

      final emitted = <Map<String, Object?>>[];
      final prompted = <String>[];
      final sub = transport.messages.listen((m) {
        emitted.add(m);
        if (m['type'] == 'control_request') {
          final req = (m['request']! as Map).cast<String, Object?>();
          if (req['subtype'] == 'can_use_tool') {
            prompted.add(req['tool_name']! as String);
          }
        }
      });
      addTearDown(sub.cancel);

      final done = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 'u-5t',
        'message': {'role': 'user', 'content': 'go'},
      });
      await done;

      expect(prompted, ['mcp_remote_strReplace', 'mcp_remote_prod_delete']);
      expect(
        fake.answers.map((a) => a.$1),
        unorderedEquals(['a-w', 'a-ts1', 'a-ts2', 'a-ts3', 'a-read']),
      );

      final translated = <KernelEvent>[];
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: translated.add,
        nextSeq: () => ++seq,
      )..turnId = 'turn-1';
      for (final m in emitted) {
        translator.translate(m);
      }

      // Write create + update produced CodeDiffItems & FileEdited with originals.
      final diffs = translated
          .whereType<ItemUpserted>()
          .map((e) => e.item)
          .whereType<CodeDiffItem>()
          .toList();
      expect(diffs.map((d) => d.fileName), ['new.dart', 'old.dart']);
      expect(diffs[0].added, 2);
      expect(diffs[0].removed, 0);
      expect(diffs[1].added, 1);
      expect(diffs[1].removed, 1);
      final fileEdits = translated.whereType<FileEdited>().toList();
      expect(fileEdits.map((e) => e.change.path), [
        '/srv/repo/new.dart',
        '/srv/repo/old.dart',
      ]);
      expect((fileEdits[0].original! as OriginalText).text, isNull);
      expect((fileEdits[1].original! as OriginalText).text, 'before');

      // Concurrent foreground Bash matched exact commands (not swapped by run_in_background: false).
      final terms = translated
          .whereType<ItemUpserted>()
          .map((e) => e.item)
          .whereType<TerminalItem>()
          .where((t) => t.status == CommandStatus.succeeded)
          .toList();
      final byCmd = {for (final t in terms) t.command: t};
      expect(byCmd['echo 1']?.output, 'ONE');
      expect(byCmd['echo 2']?.output, 'TWO');
      expect(byCmd['npm run dev']?.background, isTrue);
      expect(byCmd['npm run dev']?.output, contains('/tmp/bao-task-bg-1.log'));

      // Background Bash tool_use_result carries taskId/outputFile (not backgroundTaskId).
      final bgResult = emitted
          .where(
            (m) =>
                m['type'] == 'user' &&
                m['tool_use_result'] is Map &&
                (m['tool_use_result']! as Map)['taskId'] == 'bg-1',
          )
          .single;
      final bgStructured = (bgResult['tool_use_result']! as Map)
          .cast<String, Object?>();
      expect(bgStructured['outputFile'], '/tmp/bao-task-bg-1.log');
      expect(bgStructured.containsKey('backgroundTaskId'), isFalse);

      // TaskStop normalized shell_id -> task_id and rendered ToolCallItem (once, no duplicate).
      final stopToolUses = [
        for (final m in emitted)
          if (m['type'] == 'assistant')
            for (final b in (m['message']! as Map)['content']! as List)
              if ((b as Map)['type'] == 'tool_use' && b['name'] == 'TaskStop')
                b,
      ];
      expect(stopToolUses, hasLength(1));
      final stopItem = translated
          .whereType<ItemUpserted>()
          .map((e) => e.item)
          .whereType<ToolCallItem>()
          .singleWhere(
            (t) => t.tool == 'TaskStop' && t.status == ToolStatus.succeeded,
          );
      expect(stopItem.kind, ToolKind.command);
      expect(stopItem.target, 'bg-1');
      expect(stopItem.input, {'task_id': 'bg-1'});
      expect(stopItem.output, 'Stopped task bg-1');
    });

    test('ClaudeCodeKernel renders DiffPreview for askPermission(Write) and omits alwaysAllowLabel when alwaysAllow is false', () async {
      final temp = Directory.systemTemp.createTempSync('plg-prev-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final previous = KernelPluginManager.current;
      final manager = _FakePluginManager(installed: [_record('demo')]);
      KernelPluginManager.current = manager;
      addTearDown(() {
        KernelPluginManager.current = previous;
        manager.dispose();
      });

      late RemoteWorkspaceHostCallbacks hostCb;
      late PluginClaudeTransport transport;
      final kernel = ClaudeCodeKernel(
        KernelRegistry.claudeCode,
        const KernelContext(
          cwd: 'ssh://devbox/srv/repo',
          settings: {'model': '@plugin:demo/default', 'permission': 'default'},
        ),
        providers: ModelProviders.memory(),
        start: (launch) async => transport = await PluginClaudeTransport.start(
          launch.copyWith(cwd: temp.path),
          pluginId: 'demo',
          label: 'Demo',
          store: SessionStore(sessionId: 's-prev', cwd: '/srv/repo'),
          remoteWorkspace: RemoteWorkspaceConfig(
            host: 'devbox',
            remoteCwd: '/srv/repo',
            attachMcp: (cb) {
              hostCb = cb;
              return (_) async => null;
            },
          ),
          createKernel: (ctx) => _FakePluginKernel(ctx),
        ),
      );
      addTearDown(() async {
        kernel.dispose();
        transport.close();
        await transport.exited;
      });

      final requests = <ApprovalRequest>[];
      final sub = kernel.events.listen((e) {
        if (e case InteractionRequested(request: final ApprovalRequest r)) {
          requests.add(r);
        }
      });
      addTearDown(sub.cancel);

      kernel.prepare();
      await pumpEventQueue();

      final writeFut = hostCb.askPermission('Write', {
        'file_path': '/srv/repo/new.dart',
        'content': 'a\nb',
      });
      await pumpEventQueue();
      expect(requests, hasLength(1));
      final writeReq = requests.single;
      expect(writeReq.preview, isA<DiffPreview>());
      final diffPrev = writeReq.preview! as DiffPreview;
      expect(diffPrev.path, '/srv/repo/new.dart');
      expect(diffPrev.lines.map((l) => (l.type, l.text)), [
        (DiffLineType.added, 'a'),
        (DiffLineType.added, 'b'),
      ]);
      expect(writeReq.alwaysAllowLabel, isNotNull);
      kernel.answer(
        writeReq.id,
        const ApprovalAnswer(ApprovalDecision.allowOnce),
      );
      expect((await writeFut).allowed, isTrue);

      final bashFut = hostCb.askPermission('Bash', {
        'command': 'rm -rf /tmp/x',
      }, alwaysAllow: false);
      await pumpEventQueue();
      expect(requests, hasLength(2));
      final bashReq = requests.last;
      expect(bashReq.preview, isA<CommandPreview>());
      expect((bashReq.preview! as CommandPreview).command, 'rm -rf /tmp/x');
      expect(bashReq.alwaysAllowLabel, isNull);
      kernel.answer(
        bashReq.id,
        const ApprovalAnswer(ApprovalDecision.deny, message: 'no'),
      );
      final bashDec = await bashFut;
      expect(bashDec.allowed, isFalse);
      expect(bashDec.message, 'no');
    });

    test('Bash _structuredForRemote falls back to output/content when stdout/stderr are empty for background tasks and errors, keeping quiet exit-0 blank', () async {
      final temp = Directory.systemTemp.createTempSync('plg-bash-empty-');
      addTearDown(() => temp.deleteSync(recursive: true));
      late RemoteWorkspaceHostCallbacks hostCb;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, pluginId: 'demo'),
        pluginId: 'demo',
        label: 'Demo',
        store: SessionStore(sessionId: 's-bempty', cwd: '/srv/repo'),
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (cb) {
            hostCb = cb;
            return (_) async => null;
          },
        ),
        createKernel: (ctx) => _FakePluginKernel(
          ctx,
          onSend: (k, turn) {
            void run(
              String id,
              Map<String, Object?> input,
              RemoteMcpCallResult result,
            ) {
              hostCb.onCallStarted(
                RemoteMcpCallStart(
                  callId: id,
                  toolName: 'Bash',
                  claudeToolName: 'Bash',
                  input: input,
                ),
              );
              hostCb.onCallFinished(result);
              k.push(
                ItemCompleted(
                  k.nextSeq,
                  'item-$id',
                  item: ToolCallItem(
                    kind: ToolKind.mcp,
                    tool: 'mcp__remote__Bash',
                    target: input['command']! as String,
                    input: input,
                    status: result.isError
                        ? ToolStatus.failed
                        : ToolStatus.succeeded,
                  ),
                ),
              );
            }

            // 1. Background task with stdout/stderr '' and output text in `output`.
            run(
              'bg-out',
              const {'command': 'serve-a', 'run_in_background': true},
              const RemoteMcpCallResult(
                callId: 'bg-out',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                input: {'command': 'serve-a', 'run_in_background': true},
                content: [
                  {'type': 'text', 'text': 'fallback content'},
                ],
                isError: false,
                stdout: '',
                stderr: '',
                output: 'Command running in background (task_id: t1, output_file: /tmp/t1.log)',
                taskId: 't1',
                outputFile: '/tmp/t1.log',
              ),
            );
            // 2. Background task with stdout/stderr/output all '' -> falls back to `content`.
            run(
              'bg-content',
              const {'command': 'serve-b', 'run_in_background': true},
              const RemoteMcpCallResult(
                callId: 'bg-content',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                input: {'command': 'serve-b', 'run_in_background': true},
                content: [
                  {
                    'type': 'text',
                    'text': 'Running (task_id: t2, output_file: /tmp/t2.log)',
                  },
                ],
                isError: false,
                stdout: '',
                stderr: '',
                output: '',
                taskId: 't2',
                outputFile: '/tmp/t2.log',
              ),
            );
            // 3. Foreground error with empty stdout/stderr -> falls back to `output`.
            run(
              'fg-err',
              const {'command': 'exit 7'},
              const RemoteMcpCallResult(
                callId: 'fg-err',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                input: {'command': 'exit 7'},
                content: [
                  {'type': 'text', 'text': 'Exit code 7'},
                ],
                isError: true,
                stdout: '',
                stderr: '',
                output: 'Exit code 7',
                exitCode: 7,
              ),
            );
            // 4. Quiet foreground exit 0 -> stays ''.
            run(
              'fg-quiet',
              const {'command': 'true'},
              const RemoteMcpCallResult(
                callId: 'fg-quiet',
                toolName: 'Bash',
                claudeToolName: 'Bash',
                input: {'command': 'true'},
                content: [
                  {'type': 'text', 'text': '(no output)'},
                ],
                isError: false,
                stdout: '',
                stderr: '',
                output: '(no output)',
                exitCode: 0,
              ),
            );
            k.push(TurnEnded(k.nextSeq, turn.id));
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
      final done = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 'u-be',
        'message': {'role': 'user', 'content': 'go'},
      });
      await done;

      final translated = <KernelEvent>[];
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: translated.add,
        nextSeq: () => ++seq,
      )..turnId = 'turn-1';
      for (final m in emitted) {
        translator.translate(m);
      }

      final settled = <String, TerminalItem>{};
      for (final e in translated.whereType<ItemUpserted>()) {
        if (e.item case final TerminalItem t
            when t.status != CommandStatus.running) {
          settled[t.command] = t;
        }
      }
      expect(settled['serve-a']?.background, isTrue);
      expect(settled['serve-a']?.output, contains('/tmp/t1.log'));
      expect(settled['serve-b']?.background, isTrue);
      expect(settled['serve-b']?.output, contains('/tmp/t2.log'));
      expect(settled['exit 7']?.status, CommandStatus.failed);
      expect(settled['exit 7']?.output, 'Exit code 7');
      expect(settled['true']?.status, CommandStatus.succeeded);
      expect(settled['true']?.output, '');
    });

    test('ClaudeCodeKernel exposes plugin contextSize options, launches with autocompact, and updates live without restart', () async {
      final manager = _FakePluginManager(
        installed: [_record('codex', label: 'Codex')],
        models: {
          'codex': const [
            KernelOption(
              'gpt-6.3-astra',
              'GPT-6.3 Astra',
              Icons.hub_outlined,
              '',
            ),
          ],
        },
        contexts: {
          'codex': const {
            '*': [
              KernelOption('default', 'Default', Icons.notes_rounded, ''),
              KernelOption('872000', '872K', Icons.notes_rounded, ''),
              KernelOption('1000000', '1M', Icons.notes_rounded, ''),
            ],
          },
        },
      );
      KernelPluginManager.current = manager;
      addTearDown(() => KernelPluginManager.current = null);

      final launches = <ClaudeLaunch>[];
      final transports = <_StubTransport>[];
      final ref = pluginModelRef('codex', 'gpt-6.3-astra');
      final kernel = ClaudeCodeKernel(
        KernelRegistry.claudeCode,
        KernelContext(cwd: '/tmp/project', settings: {'model': ref}),
        providers: ModelProviders.memory(),
        start: (launch) async {
          launches.add(launch);
          final t = _StubTransport();
          transports.add(t);
          return t;
        },
      );
      addTearDown(kernel.dispose);

      expect(kernel.contextSize.optionsFor(ref).map((o) => o.id).toList(), [
        'default',
        '872000',
        '1000000',
      ]);
      expect(kernel.contextSize.selected, 'default');
      expect(kernel.contextSize.selectedFor(ref), 'default');
      expect(kernel.contextWindow, 0);

      // Pick 872K before launch: updates contextWindow and launches with autocompact.
      kernel.contextSize.select(ref, '872000');
      expect(kernel.contextSize.selected, '872000');
      expect(kernel.contextWindow, 872000);

      kernel.prepare();
      for (var i = 0; i < 40 && launches.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(launches, hasLength(1));
      expect(launches.single.pluginId, 'codex');
      expect(launches.single.autocompact, 872000);

      // Wait until transport initialized & ready.
      for (
        var i = 0;
        i < 40 && kernel.health.status != KernelHealthStatus.ready;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(kernel.health.status, KernelHealthStatus.ready);

      // Change to 1M mid-session: sends apply_flag_settings without restarting transport.
      kernel.contextSize.select(ref, '1000000');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(launches, hasLength(1));
      expect(kernel.contextSize.selected, '1000000');
      expect(kernel.contextWindow, 1000000);
      final flagReqs = transports.single.written
          .where(
            (m) =>
                m['type'] == 'control_request' &&
                (m['request'] as Map?)?['subtype'] == 'apply_flag_settings',
          )
          .map((m) => ((m['request']! as Map)['settings']! as Map))
          .toList();
      expect(flagReqs.any((s) => s['contextSize'] == '1000000'), isTrue);

      // Switch back to default: forwards 'default' without restart.
      kernel.contextSize.select(ref, 'default');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(launches, hasLength(1));
      expect(kernel.contextSize.selected, 'default');
      final allFlagReqs = transports.single.written
          .where(
            (m) =>
                m['type'] == 'control_request' &&
                (m['request'] as Map?)?['subtype'] == 'apply_flag_settings',
          )
          .map((m) => ((m['request']! as Map)['settings']! as Map))
          .toList();
      expect(allFlagReqs.any((s) => s['contextSize'] == 'default'), isTrue);
    });

    test('keeps concurrent interleaved text and thinking items intact without fragmenting messages', () async {
      final temp = await Directory.systemTemp.createTemp('pct-interleave-');
      addTearDown(() => temp.delete(recursive: true));
      final store = SessionStore(sessionId: 'sess-il', cwd: temp.path);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, pluginId: 'codex', model: 'gpt-6.3'),
        pluginId: 'codex',
        label: 'Codex',
        store: store,
        createKernel: (ctx) => _FakePluginKernel(
          ctx,
          onSend: (k, turn) {
            // Start thinking + two concurrent text items and interleave deltas.
            k.push(
              ItemUpserted(
                k.nextSeq,
                'th-1',
                const ThinkingItem(text: '', tokens: 0),
                streaming: true,
              ),
            );
            k.push(
              ItemUpserted(
                k.nextSeq,
                'msg-a',
                const AssistantTextItem(''),
                streaming: true,
              ),
            );
            k.push(
              ItemUpserted(
                k.nextSeq,
                'msg-b',
                const AssistantTextItem(''),
                streaming: true,
              ),
            );
            k.push(TextDelta(k.nextSeq, 'th-1', 0, 'think-1 '));
            k.push(TextDelta(k.nextSeq, 'msg-a', 0, '[配对实验](/Users/a/TLS_T'));
            k.push(TextDelta(k.nextSeq, 'msg-b', 0, '[main.tex](/Users/a/'));
            k.push(TextDelta(k.nextSeq, 'th-1', 8, 'think-2'));
            k.push(TextDelta(k.nextSeq, 'msg-a', 20, 'icket/eval.tex#L1)'));
            k.push(TextDelta(k.nextSeq, 'msg-b', 19, 'main.tex#L2)'));
            k.push(ItemCompleted(k.nextSeq, 'th-1'));
            k.push(
              ItemCompleted(
                k.nextSeq,
                'msg-a',
                item: const AssistantTextItem(
                  '[配对实验](/Users/a/TLS_Ticket/eval.tex#L1)',
                ),
              ),
            );
            k.push(
              ItemCompleted(
                k.nextSeq,
                'msg-b',
                item: const AssistantTextItem(
                  '[main.tex](/Users/a/main.tex#L2)',
                ),
              ),
            );

            // Thinking item interrupted by a tool call retains thinking kind & offset.
            k.push(
              ItemUpserted(
                k.nextSeq,
                'th-2',
                const ThinkingItem(text: '', tokens: 0),
                streaming: true,
              ),
            );
            k.push(TextDelta(k.nextSeq, 'th-2', 0, 'part-one '));
            k.push(
              ItemUpserted(
                k.nextSeq,
                'tool-1',
                const ToolCallItem(
                  kind: ToolKind.read,
                  target: 'main.tex',
                  status: ToolStatus.succeeded,
                ),
              ),
            );
            k.push(TextDelta(k.nextSeq, 'th-2', 9, 'part-two'));
            k.push(ItemCompleted(k.nextSeq, 'th-2'));
            k.push(TurnEnded(k.nextSeq, turn.id));
          },
        ),
      );
      addTearDown(transport.close);

      var seq = 0;
      final transcript = Transcript(historyCount: 0);
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..turnId = 'turn-il';
      final sub = transport.messages.listen(translator.translate);
      addTearDown(sub.cancel);

      final done = transport.messages.firstWhere((m) => m['type'] == 'result');
      transport.write({
        'type': 'user',
        'uuid': 'turn-il',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'check paper'},
          ],
        },
      });
      await done;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final items = [for (final (_, item) in transcript.liveItems) item];
      final textItems = items
          .whereType<AssistantTextItem>()
          .map((e) => e.raw)
          .toList();
      expect(textItems, [
        '[配对实验](/Users/a/TLS_Ticket/eval.tex#L1)',
        '[main.tex](/Users/a/main.tex#L2)',
      ]);

      // Interrupted thinking never leaked into AssistantTextItem.
      final thinkingTexts = items
          .whereType<ThinkingItem>()
          .map((e) => e.text)
          .toList();
      expect(thinkingTexts, ['think-1 think-2', 'part-one ', 'part-two']);

      // SessionStore persists only the 2 complete text blocks (no unsigned thinking).
      final storedTexts = <String>[];
      for (final entry in store.chain) {
        if (entry['type'] != 'assistant') continue;
        final content = ((entry['message'] as Map?)?['content'] as List?) ?? [];
        for (final block in content) {
          if (block is Map && block['type'] == 'text') {
            storedTexts.add(block['text'] as String);
          }
          expect((block as Map)['type'], isNot('thinking'));
        }
      }
      expect(storedTexts, [
        '[配对实验](/Users/a/TLS_Ticket/eval.tex#L1)',
        '[main.tex](/Users/a/main.tex#L2)',
      ]);
    });

    test('lazy store open resolves sync markers without eager full parse and '
        'hydrates cleanly on first user turn and rewind', () async {
      final temp = await Directory.systemTemp.createTemp('pct-lazy-store-');
      addTearDown(() => temp.delete(recursive: true));
      final configDir = p.join(temp.path, 'claude-config');
      final projectDir = p.join(temp.path, 'proj');
      Directory(projectDir).createSync(recursive: true);

      const sid = 'sess-lazy-1';
      final paths = AgentPaths.from({'CLAUDE_CONFIG_DIR': configDir});
      final sessionFile = paths.sessionFile(projectDir, sid);
      final seeded = SessionStore(
        sessionId: sid,
        cwd: projectDir,
        file: sessionFile,
      );
      final u1 = seeded.append({
        'type': 'user',
        'uuid': 'u-1',
        'message': {'role': 'user', 'content': 'Original prompt'},
      });
      final a1 = seeded.append({
        'type': 'assistant',
        'uuid': 'a-1',
        'parentUuid': u1['uuid'],
        'message': {
          'id': 'm-1',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Original answer'},
          ],
        },
      });
      seeded.note({
        'type': 'kernel-session',
        'kernelId': 'antigravity',
        'remoteSessionId': 'remote-agy-42',
        'syncedUuid': a1['uuid'],
      });

      String? resumedRemoteId;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: projectDir,
          resume: sid,
          pluginId: 'antigravity',
          model: 'gemini-4-neon',
        ),
        pluginId: 'antigravity',
        label: 'Antigravity',
        environment: {'CLAUDE_CONFIG_DIR': configDir},
        createKernel: (ctx) {
          resumedRemoteId = ctx.resume?.id;
          return _FakePluginKernel(
            ctx,
            onSend: (k, turn) {
              k.push(
                ItemUpserted(
                  k.nextSeq,
                  'm-2',
                  const AssistantTextItem('Second answer'),
                ),
              );
              k.push(TurnEnded(k.nextSeq, turn.id));
            },
          );
        },
      );
      addTearDown(() async {
        transport.close();
        await transport.exited;
      });

      final controlResponses = <Map<String, Object?>>[];
      final sub = transport.messages.listen((m) {
        if (m['type'] == 'control_response') controlResponses.add(m);
      });
      addTearDown(sub.cancel);

      // Initialize succeeds using only the fast sync marker lookup.
      transport.write({
        'type': 'control_request',
        'request_id': 'req-init',
        'request': {'subtype': 'initialize'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(resumedRemoteId, 'remote-agy-42');

      // Sending a user turn lazily hydrates the store chain and appends with
      // the right parentUuid ('a-1').
      final resultDone = transport.messages.firstWhere(
        (m) => m['type'] == 'result',
      );
      transport.write({
        'type': 'user',
        'uuid': 'u-2',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Follow up'},
          ],
        },
      });
      await resultDone;

      // Verify persisted JSONL links u-2 -> a-1 (proving store hydrated prior chain).
      final afterTurn = SessionStore.resume(
        sessionId: sid,
        cwd: projectDir,
        file: sessionFile,
        persist: false,
      );
      final u2Entry = afterTurn.chain.firstWhere((e) => e['uuid'] == 'u-2');
      expect(u2Entry['parentUuid'], 'a-1');

      // Rewind to u-2 works against the hydrated chain.
      transport.write({
        'type': 'control_request',
        'request_id': 'req-rewind',
        'request': {
          'subtype': 'rewind_conversation',
          'target_message_uuid': 'u-2',
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final rewindResp = controlResponses.firstWhere(
        (m) => (m['response'] as Map?)?['request_id'] == 'req-rewind',
      );
      expect(
        ((rewindResp['response']! as Map)['response']! as Map)['rewound'],
        isTrue,
      );
    });
  });

  group('issue #1836 turn isolation & OutputReported forwarding', () {
    test('deferred TurnEnded(A) after cancel does not end turn B, preserves '
        'queued C, and keeps UsageLedger accounting for B', () async {
      final temp = await Directory.systemTemp.createTemp('pct-1836-turn-id-');
      addTearDown(() => temp.delete(recursive: true));

      final prevLedger = UsageLedger.current;
      final prevManager = KernelPluginManager.current;
      final prevQueuedMode = QueuedMessages.current;
      final ledger = UsageLedger(MemoryUsageStorage());
      final manager = _FakePluginManager(installed: [_record('demo')]);
      UsageLedger.current = ledger;
      KernelPluginManager.current = manager;
      QueuedMessages.current = () => QueuedMessages.afterTurn;
      addTearDown(() {
        UsageLedger.current = prevLedger;
        KernelPluginManager.current = prevManager;
        QueuedMessages.current = prevQueuedMode;
        ledger.dispose();
        manager.dispose();
      });

      late _FakePluginKernel plugin;
      late PluginClaudeTransport transport;
      late ClaudeCodeKernel outerKernel;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (ctx) => outerKernel = ClaudeCodeKernel(
          descriptor,
          ctx,
          providers: ModelProviders.memory(),
          start: (launch) async {
            transport = await PluginClaudeTransport.start(
              launch,
              pluginId: 'demo',
              label: 'Demo Plugin',
              store: SessionStore(sessionId: 'sess-1836-1', cwd: temp.path),
              createKernel: (kctx) => plugin = _FakePluginKernel(kctx),
            );
            return transport;
          },
        ),
      );

      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: KernelContext(
          cwd: temp.path,
          settings: const {'model': '@plugin:demo/default'},
        ),
        historyCount: 0,
      );
      addTearDown(session.dispose);

      final endedTurns = <TurnEnded>[];
      final eventsSub = outerKernel.events.listen((event) {
        if (event is TurnEnded) endedTurns.add(event);
      });
      addTearDown(eventsSub.cancel);

      Future<void> pump() =>
          Future<void>.delayed(const Duration(milliseconds: 40));

      final turnA = session.send(const ComposerMessage(text: 'A'))!;
      await pump();
      expect(plugin.sentTurns.map((t) => t.id), [turnA]);
      expect(session.isStreaming, isTrue);

      // Cancel A while plugin defers TurnEnded(A), then immediately send B and queue C.
      session.stop();
      await pump();
      expect(plugin.cancelled, isTrue);
      expect(endedTurns.map((e) => e.turnId), [turnA]);
      expect(session.isStreaming, isFalse);

      // Late real-time noise on cancelled turn A must not leak into outer stream.
      final leakedBeforeB = <Map<String, Object?>>[];
      final transportSub = transport.messages.listen((m) {
        if (m['type'] == 'system' && m['subtype'] == 'status') {
          leakedBeforeB.add(m);
        }
        if (m['type'] == 'stream_event') leakedBeforeB.add(m);
      });
      addTearDown(transportSub.cancel);

      final turnB = session.send(const ComposerMessage(text: 'B'))!;
      expect(session.isStreaming, isTrue);
      await pump();
      final turnC = session.send(const ComposerMessage(text: 'C'))!;
      await pump();
      expect(
        [for (final (id, item) in session.queued) (id, item.text, item.held)],
        [(turnC, 'C', false)],
      );

      // Emit late events for cancelled A before finally emitting TurnEnded(A).
      plugin.push(TurnStarted(plugin.nextSeq, turnA));
      plugin.push(
        ActivityReported(
          plugin.nextSeq,
          KernelActivity(KernelActivityKind.waiting, DateTime.now()),
        ),
      );
      plugin.push(TextDelta(plugin.nextSeq, 'a-text', 0, 'late A'));
      plugin.push(
        ItemCompleted(
          plugin.nextSeq,
          'a-text',
          item: const AssistantTextItem('late A'),
        ),
      );
      await pump();
      expect(leakedBeforeB, isEmpty);

      // Now A finally finishes; B must keep streaming and C must stay queued.
      plugin.push(
        TurnEnded(
          plugin.nextSeq,
          turnA,
          interrupted: true,
          usage: const TurnUsage(inputTokens: 10, outputTokens: 5),
        ),
      );
      await pump();
      expect(plugin.sentTurns.map((t) => t.id), [turnA, turnB]);
      expect(session.isStreaming, isTrue);
      expect(endedTurns.where((e) => e.turnId == turnB), isEmpty);
      expect(
        [for (final (id, item) in session.queued) (id, item.text, item.held)],
        [(turnC, 'C', false)],
      );

      // Now B finishes cleanly; ledger must record B's usage (not swallowed by A).
      plugin.push(
        ItemUpserted(
          plugin.nextSeq,
          'b-text',
          const AssistantTextItem('reply B'),
          streaming: true,
        ),
      );
      plugin.push(
        ItemCompleted(
          plugin.nextSeq,
          'b-text',
          item: const AssistantTextItem('reply B'),
        ),
      );
      plugin.push(
        TurnEnded(
          plugin.nextSeq,
          turnB,
          worked: const Duration(milliseconds: 200),
          usage: const TurnUsage(inputTokens: 120, outputTokens: 45),
        ),
      );
      await pump();

      final bEnded = endedTurns.where((e) => e.turnId == turnB).toList();
      expect(bEnded, hasLength(1));
      expect(bEnded.single.interrupted, isFalse);

      // C automatically started after B ended cleanly.
      expect(plugin.sentTurns.map((t) => t.id), [turnA, turnB, turnC]);
      expect(session.queued, isEmpty);
      expect(session.isStreaming, isTrue);

      final calls = await ledger.ofSession('sess-1836-1');
      expect(
        calls.any((c) => c.input == 120 && c.output == 45),
        isTrue,
        reason: 'expected UsageLedger to record turn B (120/45), got $calls',
      );

      // Finish C cleanly so session returns to idle.
      plugin.push(TurnEnded(plugin.nextSeq, turnC));
      await pump();
      expect(session.isStreaming, isFalse);
    });

    test('forwards OutputReported immediately without zeroing from text close, '
        'replaces within turn, preserves tokensPerSecond, and resets next turn', () async {
      final temp = await Directory.systemTemp.createTemp('pct-1836-output-');
      addTearDown(() => temp.delete(recursive: true));

      late _FakePluginKernel plugin;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (ctx) => ClaudeCodeKernel(
          descriptor,
          ctx,
          providers: ModelProviders.memory(),
          start: (launch) => PluginClaudeTransport.start(
            launch,
            pluginId: 'demo',
            label: 'Demo Plugin',
            store: SessionStore(sessionId: 'sess-1836-2', cwd: temp.path),
            createKernel: (kctx) => plugin = _FakePluginKernel(kctx),
          ),
        ),
      );

      final kernel = descriptor.create(
        KernelContext(
          cwd: temp.path,
          settings: const {'model': '@plugin:demo/default'},
        ),
      );
      addTearDown(kernel.dispose);

      final outputs = <TurnOutput>[];
      final endedTurns = <TurnEnded>[];
      final sub = kernel.events.listen((event) {
        if (event is OutputReported) outputs.add(event.output);
        if (event is TurnEnded) endedTurns.add(event);
      });
      addTearDown(sub.cancel);

      Future<void> pump() =>
          Future<void>.delayed(const Duration(milliseconds: 40));

      kernel.send(const KernelTurn(id: 't1', text: 'hello'));
      await pump();

      // Emit authoritative OutputReported before TurnEnded.
      plugin.push(
        OutputReported(
          plugin.nextSeq,
          const TurnOutput(tokens: 23, estimatedTokensPerSecond: 14.5),
        ),
      );
      await pump();
      expect(outputs, isNotEmpty);
      expect(outputs.last.tokens, 23);
      expect(outputs.last.tokensPerSecond, isNull);
      expect(outputs.last.estimatedTokensPerSecond, 14.5);

      // Interleaving TextDelta + ItemCompleted must NOT overwrite/zero reported output.
      final countAfterFirstReport = outputs.length;
      plugin.push(
        ItemUpserted(
          plugin.nextSeq,
          'm1',
          const AssistantTextItem(''),
          streaming: true,
        ),
      );
      plugin.push(TextDelta(plugin.nextSeq, 'm1', 0, 'hi there'));
      plugin.push(
        ItemCompleted(
          plugin.nextSeq,
          'm1',
          item: const AssistantTextItem('hi there'),
        ),
      );
      await pump();
      expect(outputs.length, countAfterFirstReport);
      expect(outputs.last.tokens, 23);
      expect(outputs.last.estimatedTokensPerSecond, 14.5);

      // Subsequent OutputReported in same turn replaces (does not accumulate).
      plugin.push(
        OutputReported(
          plugin.nextSeq,
          const TurnOutput(tokens: 48, tokensPerSecond: 31.2),
        ),
      );
      await pump();
      expect(outputs.last.tokens, 48);
      expect(outputs.last.tokensPerSecond, 31.2);
      expect(outputs.last.estimatedTokensPerSecond, isNull);

      plugin.push(
        TurnEnded(
          plugin.nextSeq,
          't1',
          usage: const TurnUsage(
            inputTokens: 10,
            outputTokens: 48,
            tokensPerSecond: 31.2,
          ),
        ),
      );
      await pump();
      final t1Ended = endedTurns.singleWhere((e) => e.turnId == 't1');
      expect(t1Ended.usage?.tokensPerSecond, 31.2);

      // Next turn resets _reportedOutput so stale 48 / 31.2 does not leak.
      outputs.clear();
      kernel.send(const KernelTurn(id: 't2', text: 'again'));
      await pump();
      plugin.push(
        ItemUpserted(
          plugin.nextSeq,
          'm2',
          const AssistantTextItem(''),
          streaming: true,
        ),
      );
      plugin.push(TextDelta(plugin.nextSeq, 'm2', 0, 'a' * 30));
      plugin.push(
        ItemCompleted(plugin.nextSeq, 'm2', item: AssistantTextItem('a' * 30)),
      );
      await pump();
      expect(outputs, isNotEmpty);
      expect(outputs.last.tokens, 10);
      expect(outputs.last.tokensPerSecond, isNull);

      plugin.push(TurnEnded(plugin.nextSeq, 't2'));
      await pump();
    });

    test('without OutputReported, _closeOpen omits output_tokens: 0 and keeps '
        'local token estimate intact', () async {
      final temp = await Directory.systemTemp.createTemp('pct-1836-no-output-');
      addTearDown(() => temp.delete(recursive: true));

      late _FakePluginKernel plugin;
      final transport = await PluginClaudeTransport.start(
        const ClaudeLaunch(cwd: '/tmp'),
        pluginId: 'demo',
        label: 'Demo Plugin',
        store: SessionStore(sessionId: 'sess-1836-3', cwd: temp.path),
        createKernel: (kctx) => plugin = _FakePluginKernel(kctx),
      );
      addTearDown(() async {
        transport.close();
        await transport.exited;
      });

      final rawMessages = <Map<String, Object?>>[];
      final sub = transport.messages.listen(rawMessages.add);
      addTearDown(sub.cancel);

      final resultDone = transport.messages.firstWhere(
        (m) => m['type'] == 'result',
      );
      transport.write({
        'type': 'user',
        'uuid': 'u-no-out',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'hi'},
          ],
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));

      plugin.push(
        ItemUpserted(
          plugin.nextSeq,
          'm1',
          const AssistantTextItem(''),
          streaming: true,
        ),
      );
      plugin.push(TextDelta(plugin.nextSeq, 'm1', 0, 'a' * 60));
      plugin.push(
        ItemCompleted(plugin.nextSeq, 'm1', item: AssistantTextItem('a' * 60)),
      );
      plugin.push(TurnEnded(plugin.nextSeq, 'u-no-out'));
      final result = await resultDone;
      expect(result['turn_id'], 'u-no-out');

      final messageDeltas = [
        for (final msg in rawMessages)
          if (msg['type'] == 'stream_event' &&
              (msg['event'] as Map?)?['type'] == 'message_delta')
            msg['event']! as Map<String, Object?>,
      ];
      expect(messageDeltas, hasLength(1));
      expect(messageDeltas.single.containsKey('usage'), isFalse);

      // Feed the emitted stream directly into ClaudeTranslator and confirm
      // local estimate stays at 20 tokens (60 ASCII chars / 3) rather than 0.
      final translated = <KernelEvent>[];
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: translated.add,
        nextSeq: () => ++seq,
      )..begin();
      for (final msg in rawMessages) {
        translator.translate(msg);
      }
      final reported = translated.whereType<OutputReported>().toList();
      expect(reported, isNotEmpty);
      expect(reported.last.output.tokens, 20);
    });

    test('cancelling A when turn.error is set still advances _next() to run '
        'queued B cleanly', () async {
      final temp = await Directory.systemTemp.createTemp(
        'pct-1836-err-cancel-',
      );
      addTearDown(() => temp.delete(recursive: true));

      final plugins = <_FakePluginKernel>[];
      late PluginClaudeTransport transport;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (ctx) => ClaudeCodeKernel(
          descriptor,
          ctx,
          providers: ModelProviders.memory(),
          start: (launch) async {
            transport = await PluginClaudeTransport.start(
              launch,
              pluginId: 'demo',
              label: 'Demo Plugin',
              store: SessionStore(sessionId: 'sess-1836-err', cwd: temp.path),
              createKernel: (kctx) {
                final k = _FakePluginKernel(kctx);
                plugins.add(k);
                return k;
              },
            );
            return transport;
          },
        ),
      );

      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: KernelContext(
          cwd: temp.path,
          settings: const {'model': '@plugin:demo/default'},
        ),
        historyCount: 0,
      );
      addTearDown(session.dispose);

      Future<void> pump() =>
          Future<void>.delayed(const Duration(milliseconds: 40));

      final turnA = session.send(const ComposerMessage(text: 'A'))!;
      await pump();
      expect(plugins, hasLength(1));
      expect(plugins.first.sentTurns.map((t) => t.id), [turnA]);

      // Plugin fails during A before user cancels A and immediately sends B.
      plugins.first.push(
        ItemUpserted(
          plugins.first.nextSeq,
          'err-a',
          const NoticeItem(NoticeKind.error, 'plugin crashed'),
        ),
      );
      plugins.first.setHealth(
        const KernelHealth(KernelHealthStatus.failed, message: 'crashed'),
      );
      await pump();

      session.stop();
      await pump();

      final turnB = session.send(const ComposerMessage(text: 'B'))!;
      expect(session.isStreaming, isTrue);
      await pump();

      // A finishes with error/interrupted; transport must dispose failed plugin
      // and still call _next() to dispatch B on a fresh plugin instance.
      plugins.first.push(
        TurnEnded(plugins.first.nextSeq, turnA, interrupted: true),
      );
      await pump();

      expect(plugins.length, greaterThanOrEqualTo(2));
      expect(plugins.last.sentTurns.map((t) => t.id), [turnB]);
      expect(session.isStreaming, isTrue);

      plugins.last.push(TurnEnded(plugins.last.nextSeq, turnB));
      await pump();
      expect(session.isStreaming, isFalse);
    });

    test('cancelling A with an open tool call suppresses leaked tool_result '
        'events toward B while persisting settled state', () async {
      final temp = await Directory.systemTemp.createTemp('pct-1836-tool-leak-');
      addTearDown(() => temp.delete(recursive: true));

      final store = SessionStore(sessionId: 'sess-1836-tool', cwd: temp.path);
      late _FakePluginKernel plugin;
      final transport = await PluginClaudeTransport.start(
        const ClaudeLaunch(cwd: '/tmp'),
        pluginId: 'demo',
        label: 'Demo Plugin',
        store: store,
        createKernel: (kctx) => plugin = _FakePluginKernel(kctx),
      );
      addTearDown(() async {
        transport.close();
        await transport.exited;
      });

      final emittedAfterCancel = <Map<String, Object?>>[];
      var capturing = false;
      final sub = transport.messages.listen((m) {
        if (capturing) emittedAfterCancel.add(m);
      });
      addTearDown(sub.cancel);

      Future<void> pump() =>
          Future<void>.delayed(const Duration(milliseconds: 30));

      transport.write({
        'type': 'user',
        'uuid': 'turn-a',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'A'},
          ],
        },
      });
      await pump();

      // Open a tool call in A without completing it.
      plugin.push(
        ItemUpserted(
          plugin.nextSeq,
          'tool-a',
          const ToolCallItem(
            tool: 'Read',
            kind: ToolKind.read,
            target: '/tmp/a.txt',
            path: '/tmp/a.txt',
            status: ToolStatus.running,
          ),
          streaming: true,
        ),
      );
      await pump();

      // Cancel A and queue B before A emits TurnEnded.
      capturing = true;
      transport.write({
        'type': 'control_request',
        'request_id': 'req-int',
        'request': {'subtype': 'interrupt'},
      });
      transport.write({
        'type': 'user',
        'uuid': 'turn-b',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'B'},
          ],
        },
      });
      await pump();

      plugin.push(TurnEnded(plugin.nextSeq, 'turn-a', interrupted: true));
      await pump();

      // No settled tool_result for A should have been emitted to outer stream.
      final leakedToolResults = emittedAfterCancel.where((m) {
        if (m['type'] != 'user') return false;
        final content = (m['message'] as Map?)?['content'];
        return content is List &&
            content.any((b) => b is Map && b['type'] == 'tool_result');
      });
      expect(leakedToolResults, isEmpty);

      // SessionStore still persisted the settled interrupted tool_result.
      final storedToolResults = store.chain.where((entry) {
        if (entry['type'] != 'user') return false;
        final content = (entry['message'] as Map?)?['content'];
        return content is List &&
            content.any((b) => b is Map && b['type'] == 'tool_result');
      });
      expect(storedToolResults, hasLength(1));

      // B was dispatched and finishes normally.
      expect(plugin.sentTurns.map((t) => t.id), ['turn-a', 'turn-b']);
      plugin.push(TurnEnded(plugin.nextSeq, 'turn-b'));
      await pump();
    });

    test('cancelling A suppresses synthesized remote MCP tool_use/tool_result '
        'timers and late finishes while persisting to SessionStore', () async {
      final temp = await Directory.systemTemp.createTemp('pct-1836-rmcp-leak-');
      addTearDown(() => temp.delete(recursive: true));

      final store = SessionStore(sessionId: 'sess-1836-rmcp', cwd: temp.path);
      late RemoteWorkspaceHostCallbacks hostCb;
      late _FakePluginKernel plugin;
      final transport = await PluginClaudeTransport.start(
        const ClaudeLaunch(cwd: '/tmp'),
        pluginId: 'demo',
        label: 'Demo Plugin',
        store: store,
        remoteWorkspace: RemoteWorkspaceConfig(
          host: 'devbox',
          remoteCwd: '/srv/repo',
          attachMcp: (cb) {
            hostCb = cb;
            return (_) async => null;
          },
        ),
        createKernel: (kctx) => plugin = _FakePluginKernel(kctx),
      );
      addTearDown(() async {
        transport.close();
        await transport.exited;
      });

      final emittedAfterCancel = <Map<String, Object?>>[];
      var capturing = false;
      final sub = transport.messages.listen((m) {
        if (capturing) emittedAfterCancel.add(m);
      });
      addTearDown(sub.cancel);

      transport.write({
        'type': 'user',
        'uuid': 'turn-a',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'A'},
          ],
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Start remote call 1 (will synthesize via _remoteStartSynthDelay).
      hostCb.onCallStarted(
        const RemoteMcpCallStart(
          callId: 'rmcp-1',
          toolName: 'Read',
          claudeToolName: 'Read',
          input: {'file_path': '/srv/repo/a.txt'},
        ),
      );

      // Cancel A and queue B before TurnEnded(A) arrives.
      capturing = true;
      transport.write({
        'type': 'control_request',
        'request_id': 'req-int',
        'request': {'subtype': 'interrupt'},
      });
      transport.write({
        'type': 'user',
        'uuid': 'turn-b',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'B'},
          ],
        },
      });

      // Wait for _remoteStartSynthDelay (250ms) to synthesize rmcp-1 while A is cancelled.
      await Future<void>.delayed(const Duration(milliseconds: 320));
      // Finish rmcp-1 (hits _finishSynthesizedRemoteEntry while A is cancelled).
      hostCb.onCallFinished(
        const RemoteMcpCallResult(
          callId: 'rmcp-1',
          toolName: 'Read',
          claudeToolName: 'Read',
          input: {'file_path': '/srv/repo/a.txt'},
          content: [
            {'type': 'text', 'text': 'file A'},
          ],
          output: 'file A',
          isError: false,
        ),
      );
      // Finish unsynthesized rmcp-2 (hits _remoteFinishSynthDelay while A is cancelled).
      hostCb.onCallFinished(
        const RemoteMcpCallResult(
          callId: 'rmcp-2',
          toolName: 'Read',
          claudeToolName: 'Read',
          input: {'file_path': '/srv/repo/b.txt'},
          content: [
            {'type': 'text', 'text': 'file B'},
          ],
          output: 'file B',
          isError: false,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));

      // Outer stream must not receive any leaked tool_use or tool_result.
      final leakedToolUse = emittedAfterCancel.where((m) {
        if (m['type'] != 'assistant') return false;
        final content = (m['message'] as Map?)?['content'];
        return content is List &&
            content.any((b) => b is Map && b['type'] == 'tool_use');
      });
      final leakedToolResult = emittedAfterCancel.where((m) {
        if (m['type'] != 'user') return false;
        final content = (m['message'] as Map?)?['content'];
        return content is List &&
            content.any((b) => b is Map && b['type'] == 'tool_result');
      });
      expect(leakedToolUse, isEmpty);
      expect(leakedToolResult, isEmpty);

      // SessionStore still persisted both synthesized tool_use and tool_result entries.
      final storedToolUse = store.chain.where((entry) {
        if (entry['type'] != 'assistant') return false;
        final content = (entry['message'] as Map?)?['content'];
        return content is List &&
            content.any((b) => b is Map && b['type'] == 'tool_use');
      });
      final storedToolResult = store.chain.where((entry) {
        if (entry['type'] != 'user') return false;
        final content = (entry['message'] as Map?)?['content'];
        return content is List &&
            content.any((b) => b is Map && b['type'] == 'tool_result');
      });
      expect(storedToolUse, hasLength(2));
      expect(storedToolResult, hasLength(2));

      // Finish A and verify B runs and ends cleanly.
      plugin.push(TurnEnded(plugin.nextSeq, 'turn-a', interrupted: true));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(plugin.sentTurns.map((t) => t.id), ['turn-a', 'turn-b']);
      plugin.push(TurnEnded(plugin.nextSeq, 'turn-b'));
      await Future<void>.delayed(const Duration(milliseconds: 40));
    });

    test('accountSwitched resets sync pointers in event mode and injects full handoff on next turn', () async {
      final temp = Directory.systemTemp.createTempSync('plg-acct-switch-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final file = p.join(temp.path, 'acct-switch.jsonl');
      final store = SessionStore(
        sessionId: 'acct-switch',
        cwd: temp.path,
        file: file,
      );
      final u1 = store.append({
        'type': 'user',
        'uuid': 'u-1',
        'message': {'role': 'user', 'content': 'Original prompt'},
      });
      final a1 = store.append({
        'type': 'assistant',
        'uuid': 'a-1',
        'parentUuid': u1['uuid'],
        'message': {
          'id': 'm-1',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Original answer'},
          ],
        },
      });
      store.note({
        'type': PluginClaudeTransport.syncType,
        'kernelId': 'codex',
        'remoteSessionId': 'thread-A-1',
        'syncedUuid': a1['uuid'],
      });

      final sentTurns = <Map<String, Object?>>[];
      final created = Completer<String>();
      final turnSent = Completer<void>();
      late _InMemChannel channel;
      final process = PluginProcess(
        pluginId: 'codex',
        pluginDir: temp.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        channelFactory: (_) async {
          channel = _InMemChannel((ch, msg) {
            final id = msg['id'];
            final method = msg['method'];
            final params = msg['params'] as Map<String, Object?>?;
            if (id == null) return;
            switch (method) {
              case 'initialize':
                ch.sendResult(id, {
                  'protocolVersion': 2,
                  'capabilities': ['model', 'commands'],
                });
              case 'session/create':
                final instId = params?['instanceId'] as String?;
                if (instId != null && !created.isCompleted) {
                  created.complete(instId);
                }
                ch.sendResult(id, {'sessionId': 'thread-A-1'});
              case 'session/send':
                sentTurns.add(params ?? const {});
                final turn = (params?['turn'] as Map?) ?? const {};
                final tid = turn['id'] as String? ?? 'turn';
                ch.sendResult(id, {});
                ch.sendNotification('session/event', {
                  'instanceId': params?['instanceId'],
                  'event': {'type': 'turnStarted', 'turnId': tid},
                });
                ch.sendNotification('session/event', {
                  'instanceId': params?['instanceId'],
                  'event': {'type': 'turnEnded', 'turnId': tid},
                });
                if (!turnSent.isCompleted) turnSent.complete();
              default:
                ch.sendResult(id, {});
            }
          });
          return channel;
        },
      );
      addTearDown(process.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, resume: 'acct-switch', pluginId: 'codex'),
        pluginId: 'codex',
        label: 'Codex',
        store: store,
        handoffDir: p.join(temp.path, 'handoff'),
        createKernel: (ctx) => PluginKernel(
          descriptor: KernelDescriptor(
            id: 'codex',
            label: 'Codex',
            icon: Icons.terminal,
            description: 'fixture',
            create: (_) => throw UnimplementedError(),
          ),
          context: ctx,
          process: process,
          initialCapabilities: const {
            KernelCapability.model,
            KernelCapability.commands,
          },
        ),
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen(emitted.add);
      addTearDown(sub.cancel);

      transport.write({
        'type': 'control_request',
        'request_id': 'init-1',
        'request': {'subtype': 'initialize'},
      });
      final createdInstanceId = await created.future.timeout(
        const Duration(seconds: 5),
      );

      // 1. accountSwitched WITHOUT resetThread must NOT wipe sync pointers.
      channel.sendNotification('session/event', {
        'instanceId': createdInstanceId,
        'event': {
          'type': 'accountSwitched',
          'account': 'be***@example.com',
          'fromAccount': 'al***@example.com',
          'name': 'Antigravity-like',
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final keptNote = store.extras.lastWhere(
        (e) => e['type'] == PluginClaudeTransport.syncType,
      );
      expect(keptNote['remoteSessionId'], 'thread-A-1');
      expect(keptNote['syncedUuid'], a1['uuid']);

      // 2. accountSwitched WITH resetThread: true DOES reset sync pointers.
      channel.sendNotification('session/event', {
        'instanceId': createdInstanceId,
        'event': {
          'type': 'accountSwitched',
          'account': 'be***@example.com',
          'fromAccount': 'al***@example.com',
          'name': 'Codex',
          'resetThread': true,
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Reset kernel-session marker was persisted.
      final resetNote = store.extras.lastWhere(
        (e) => e['type'] == PluginClaudeTransport.syncType,
      );
      expect(resetNote['kernelId'], 'codex');
      expect(resetNote['remoteSessionId'], isNull);
      expect(resetNote['syncedUuid'], isNull);

      // Next turn carries full handoff containing earlier history.
      transport.write({
        'type': 'user',
        'message': {'role': 'user', 'content': 'Follow up'},
      });
      await turnSent.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(sentTurns, hasLength(1));
      final turnPayload = sentTurns.single['turn']! as Map;
      final notes = (turnPayload['notes'] as List?)?.cast<String>() ?? [];
      expect(notes.join('\n'), contains('Original prompt'));
      expect(notes.join('\n'), contains('Original answer'));
    });

    test('Plan + bypassPermissions -> Agent serializes mode before permission, '
        'auto-heals plugin plan rollback, waits for selects before control_response '
        'and session/send, and never sends stale permissionMode on release/recreate', () async {
      final temp = Directory.systemTemp.createTempSync('plg-mode-sync-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final store = SessionStore(sessionId: 'mode-sync', cwd: temp.path);

      final rpcLog = <String>[];
      final createPayloads = <Map<String, Object?>>[];
      final selectGate = Completer<void>();
      var holdFirstModeSelect = true;
      late _InMemChannel channel;
      late PluginKernel createdPlugin;
      String? createdInstanceId;
      final created = Completer<void>();

      final process = PluginProcess(
        pluginId: 'codex',
        pluginDir: temp.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        channelFactory: (_) async {
          channel = _InMemChannel((ch, msg) {
            final id = msg['id'];
            final method = msg['method'];
            final params = msg['params'] as Map<String, Object?>?;
            if (id == null) return;
            switch (method) {
              case 'initialize':
                ch.sendResult(id, {
                  'protocolVersion': 2,
                  'capabilities': ['model', 'mode', 'permission', 'commands'],
                });
              case 'session/create':
                createPayloads.add(Map<String, Object?>.of(params ?? const {}));
                createdInstanceId = params?['instanceId'] as String?;
                final settings =
                    (params?['settings'] as Map?)?.cast<String, Object?>() ??
                    const {};
                final initialMode = settings['mode'] == 'plan'
                    ? 'plan'
                    : 'agent';
                final initialPerm =
                    settings['permission'] as String? ?? 'default';
                ch.sendResult(id, {
                  'sessionId': 'thread-sync-1',
                  'state': {
                    'mode': {
                      'options': [
                        {'id': 'agent', 'label': 'Agent'},
                        {'id': 'plan', 'label': 'Plan'},
                      ],
                      'selected': initialMode,
                    },
                    'permission': {
                      'options': [
                        {'id': 'default', 'label': 'Default'},
                        {'id': 'bypassPermissions', 'label': 'Full Access'},
                      ],
                      'selected': initialPerm,
                    },
                  },
                });
                if (!created.isCompleted) created.complete();
              case 'session/select':
                final kind = params?['kind'] as String? ?? '';
                final val = params?['id'] as String? ?? '';
                rpcLog.add('select:$kind=$val');
                if (kind == 'mode' && val == 'agent' && holdFirstModeSelect) {
                  holdFirstModeSelect = false;
                  unawaited(
                    selectGate.future.then((_) => ch.sendResult(id, {})),
                  );
                } else {
                  ch.sendResult(id, {});
                }
              case 'session/send':
                final turn = (params?['turn'] as Map?) ?? const {};
                final tid = turn['id'] as String? ?? 'turn';
                rpcLog.add('send:$tid');
                ch.sendResult(id, {});
                ch.sendNotification('session/event', {
                  'instanceId': params?['instanceId'],
                  'event': {'type': 'turnStarted', 'turnId': tid},
                });
                ch.sendNotification('session/event', {
                  'instanceId': params?['instanceId'],
                  'event': {'type': 'turnEnded', 'turnId': tid},
                });
              default:
                ch.sendResult(id, {});
            }
          });
          return channel;
        },
      );
      addTearDown(process.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, permissionMode: 'plan', pluginId: 'codex'),
        pluginId: 'codex',
        label: 'Codex',
        store: store,
        createKernel: (ctx) => createdPlugin = PluginKernel(
          descriptor: KernelDescriptor(
            id: 'codex',
            label: 'Codex',
            icon: Icons.terminal,
            description: 'fixture',
            create: (_) => throw UnimplementedError(),
          ),
          context: ctx,
          process: process,
          initialCapabilities: const {
            KernelCapability.model,
            KernelCapability.mode,
            KernelCapability.permission,
            KernelCapability.commands,
          },
        ),
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen(emitted.add);
      addTearDown(sub.cancel);

      transport.write({
        'type': 'control_request',
        'request_id': 'init-1',
        'request': {'subtype': 'initialize'},
      });
      await created.future.timeout(const Duration(seconds: 5));
      await pumpEventQueue();

      // Initial session/create starts in plan mode.
      expect(createPayloads.single['permissionMode'], 'plan');
      expect((createPayloads.single['settings'] as Map)['mode'], 'plan');

      // Switch from Plan -> Agent (bypassPermissions) and IMMEDIATELY send a turn.
      var modeResponded = false;
      final modeDone = transport.messages
          .firstWhere((m) => (m['response'] as Map?)?['request_id'] == 'mode-1')
          .then((_) => modeResponded = true);
      final turnDone = transport.messages.firstWhere(
        (m) => m['type'] == 'result',
      );

      transport.write({
        'type': 'control_request',
        'request_id': 'mode-1',
        'request': {
          'subtype': 'set_permission_mode',
          'mode': 'bypassPermissions',
        },
      });
      transport.write({
        'type': 'user',
        'uuid': 'u-after-mode',
        'message': {'role': 'user', 'content': 'go build'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // While select(mode=agent) is in-flight:
      // 1) mode=agent went FIRST (no sync:true re-entrancy reorder),
      // 2) permission=bypassPermissions and session/send have NOT raced ahead,
      // 3) set_permission_mode has NOT responded yet.
      expect(rpcLog, ['select:mode=agent']);
      expect(modeResponded, isFalse);

      selectGate.complete();
      await modeDone.timeout(const Duration(seconds: 5));
      await turnDone.timeout(const Duration(seconds: 5));

      expect(rpcLog, [
        'select:mode=agent',
        'select:permission=bypassPermissions',
        'send:u-after-mode',
      ]);

      // Plugin unexpectedly rolls back mode to plan -> transport MUST auto-heal!
      channel.sendNotification('session/state', {
        'instanceId': createdInstanceId,
        'state': {
          'mode': {'selected': 'plan'},
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(rpcLog.last, 'select:mode=agent');

      // Release plugin and trigger recreate via a new turn -> session/create must
      // carry current permissionMode: bypassPermissions and settings.mode: agent
      // (NEVER stale permissionMode: plan!).
      createdPlugin.release();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final turn2Done = transport.messages.firstWhere(
        (m) => m['type'] == 'result',
      );
      transport.write({
        'type': 'user',
        'uuid': 'u-recreate',
        'message': {'role': 'user', 'content': 'after release'},
      });
      await turn2Done.timeout(const Duration(seconds: 5));

      expect(createPayloads, hasLength(2));
      expect(createPayloads[1]['permissionMode'], 'bypassPermissions');
      expect((createPayloads[1]['settings'] as Map)['mode'], 'agent');
      expect(
        (createPayloads[1]['settings'] as Map)['permission'],
        'bypassPermissions',
      );
    });

    test('ClaudeCodeKernel resyncs mode switches during _launch and retries failed _applyMode before _write', () async {
      final initGate = Completer<void>();
      var failNextSetMode = false;
      final controlLog = <String>[];
      final transport = _DeferredModeStubTransport(
        initGate: initGate,
        shouldFailSetMode: () {
          if (!failNextSetMode) return false;
          failNextSetMode = false;
          return true;
        },
        onWrite: (msg) {
          if (msg['type'] == 'control_request') {
            final req = msg['request']! as Map;
            controlLog.add('${req['subtype']}:${req['mode'] ?? ''}');
          } else if (msg['type'] == 'user') {
            controlLog.add('user:${msg['uuid']}');
          }
        },
      );

      final kernel = ClaudeCodeKernel(
        KernelRegistry.claudeCode,
        KernelContext(
          cwd: '/tmp/claude-mode-sync',
          settings: const {'mode': 'plan', 'permission': 'default'},
        ),
        providers: ModelProviders.memory(),
        start: (_) async => transport,
      );
      addTearDown(kernel.dispose);

      // Start in Plan; while initialize is still in flight, switch to Agent.
      kernel.prepare();
      await pumpEventQueue();
      expect(kernel.health.status, KernelHealthStatus.starting);
      kernel.mode.select('agent');
      initGate.complete();
      await pumpEventQueue();

      expect(kernel.health.status, KernelHealthStatus.ready);
      expect(kernel.mode.selected, 'agent');

      // Switch to Plan (succeeds), then switch back to Agent where the first
      // set_permission_mode fails -> _cliMode rolls back, and sending a turn
      // automatically retries set_permission_mode BEFORE writing the user message.
      kernel.mode.select('plan');
      await pumpEventQueue();
      expect(controlLog.last, 'set_permission_mode:plan');

      failNextSetMode = true;
      kernel.mode.select('agent');
      await pumpEventQueue();
      expect(controlLog.last, 'set_permission_mode:default');

      final retryIndex = controlLog.length;
      kernel.send(const KernelTurn(id: 'u-retry-mode', text: 'apply edits'));
      await pumpEventQueue();

      // Must retry set_permission_mode:default strictly BEFORE user:u-retry-mode.
      final tail = controlLog.sublist(retryIndex);
      expect(tail, ['set_permission_mode:default', 'user:u-retry-mode']);
    });

    test('PluginClaudeTransport exits non-exact plan mode id and syncs mode even when permission options arrive first', () async {
      final temp = Directory.systemTemp.createTempSync('plg-nonexact-plan-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final store = SessionStore(sessionId: 'nonexact-plan', cwd: temp.path);

      final selects = <String>[];
      late _InMemChannel channel;
      String? instId;
      final created = Completer<void>();

      final process = PluginProcess(
        pluginId: 'acp-custom',
        pluginDir: temp.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        channelFactory: (_) async {
          channel = _InMemChannel((ch, msg) {
            final id = msg['id'];
            final method = msg['method'];
            final params = msg['params'] as Map<String, Object?>?;
            if (id == null) return;
            switch (method) {
              case 'initialize':
                ch.sendResult(id, {
                  'protocolVersion': 2,
                  'capabilities': ['mode', 'permission', 'commands'],
                });
              case 'session/create':
                instId = params?['instanceId'] as String?;
                // Permission options arrive FIRST; mode options arrive later.
                ch.sendResult(id, {
                  'sessionId': 'acp-1',
                  'state': {
                    'permission': {
                      'options': [
                        {'id': 'default', 'label': 'Default'},
                        {'id': 'yolo', 'label': 'Full Access'},
                      ],
                      'selected': 'default',
                    },
                  },
                });
                if (!created.isCompleted) created.complete();
              case 'session/select':
                selects.add('${params?['kind']}=${params?['id']}');
                ch.sendResult(id, {});
              default:
                ch.sendResult(id, {});
            }
          });
          return channel;
        },
      );
      addTearDown(process.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: temp.path,
          permissionMode: 'bypassPermissions',
          pluginId: 'acp-custom',
        ),
        pluginId: 'acp-custom',
        label: 'ACP Custom',
        store: store,
        createKernel: (ctx) => PluginKernel(
          descriptor: KernelDescriptor(
            id: 'acp-custom',
            label: 'ACP Custom',
            icon: Icons.terminal,
            description: 'fixture',
            create: (_) => throw UnimplementedError(),
          ),
          context: ctx,
          process: process,
          initialCapabilities: const {
            KernelCapability.mode,
            KernelCapability.permission,
            KernelCapability.commands,
          },
        ),
      );
      addTearDown(transport.close);

      transport.write({
        'type': 'control_request',
        'request_id': 'init-1',
        'request': {'subtype': 'initialize'},
      });
      await created.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Permission synced first before mode options existed.
      expect(selects, contains('permission=yolo'));

      // Now mode options arrive with non-exact plan id ('plan-mode') selected.
      channel.sendNotification('session/state', {
        'instanceId': instId,
        'state': {
          'mode': {
            'options': [
              {'id': 'plan-mode', 'label': 'Plan Mode'},
              {'id': 'code', 'label': 'Code'},
            ],
            'selected': 'plan-mode',
          },
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Must exit 'plan-mode' to 'code' even though permission already synced.
      expect(selects, contains('mode=code'));
    });
  });
}

class _DeferredModeStubTransport implements ClaudeCodeTransport {
  _DeferredModeStubTransport({
    required this.initGate,
    required this.shouldFailSetMode,
    required this.onWrite,
  });

  final Completer<void> initGate;
  final bool Function() shouldFailSetMode;
  final void Function(Map<String, Object?> msg) onWrite;
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  void write(Map<String, Object?> message) {
    onWrite(message);
    if (message['type'] != 'control_request') return;
    final req = message['request']! as Map;
    final id = message['request_id'];
    if (req['subtype'] == 'initialize') {
      unawaited(
        initGate.future.then((_) {
          if (_out.isClosed) return;
          _out.add({
            'type': 'control_response',
            'response': {
              'subtype': 'success',
              'request_id': id,
              'response': const <String, Object?>{
                'commands': <Object?>[],
                'models': [
                  {
                    'value': 'sonnet',
                    'displayName': 'Sonnet',
                    'description': '',
                  },
                ],
                'current_permission_mode': 'default',
              },
            },
          });
        }),
      );
      return;
    }
    if (req['subtype'] == 'set_permission_mode' && shouldFailSetMode()) {
      _out.add({
        'type': 'control_response',
        'response': {
          'subtype': 'error',
          'request_id': id,
          'error': 'transient set_permission_mode failure',
        },
      });
      return;
    }
    _out.add({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': id,
        'response': req['subtype'] == 'set_permission_mode'
            ? {'mode': req['mode']}
            : const <String, Object?>{},
      },
    });
  }

  @override
  Future<void> get exited => _out.done;

  @override
  void close() => _out.close();
}

final class _InMemChannel implements PluginTransportChannel {
  _InMemChannel(this._onFrame);

  final void Function(_InMemChannel ch, Map<String, Object?> msg) _onFrame;
  final _stdout = StreamController<String>.broadcast();
  final _stderr = StreamController<String>.broadcast();
  final _exit = Completer<int>();

  @override
  Stream<String> get stdoutLines => _stdout.stream;

  @override
  Stream<String> get stderrLines => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void writeLine(String line) {
    final decoded = jsonDecode(line) as Map<String, Object?>;
    scheduleMicrotask(() => _onFrame(this, decoded));
  }

  void sendResult(Object? id, Object? result) {
    if (!_stdout.isClosed) {
      _stdout.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
    }
  }

  void sendNotification(String method, Map<String, Object?> params) {
    if (!_stdout.isClosed) {
      _stdout.add(
        jsonEncode({'jsonrpc': '2.0', 'method': method, 'params': params}),
      );
    }
  }

  @override
  Future<void> close() async {
    if (!_stdout.isClosed) await _stdout.close();
    if (!_stderr.isClosed) await _stderr.close();
    if (!_exit.isCompleted) _exit.complete(0);
  }
}
