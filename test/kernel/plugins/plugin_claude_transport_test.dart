import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart' show SessionStore;
import 'package:baocode/chat/chat_models.dart';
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
import 'package:baocode/models/model_providers.dart' show ModelProviders;
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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
  void release() {}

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
  Future<Uri?> authenticateMcpServer(String name) async => null;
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
  }) : _models = Map.of(models),
       _efforts = Map.of(efforts);

  @override
  List<InstalledPluginRecord> installed;
  @override
  final List<CatalogEntry> catalog;
  final Map<String, List<KernelOption>> _models;
  final Map<String, Map<String, List<KernelOption>>> _efforts;

  void setModels(
    String pluginId,
    List<KernelOption> models, [
    Map<String, List<KernelOption>> efforts = const {},
  ]) {
    _models[pluginId] = models;
    if (efforts.isNotEmpty) _efforts[pluginId] = efforts;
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
      expect(parsePluginGroupId('plugin:codex'), 'codex');
      expect(parsePluginGroupId('plugin:'), isNull);
      expect(parsePluginGroupId('claude-code'), isNull);
      expect(parsePluginGroupId(null), isNull);
    });
  });

  group('PluginClaudeTransport', () {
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
        onModelsChanged: (models, _) => reportedModels.add(models),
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

      // Remote project hides plugins.
      final remoteKernel = ClaudeCodeKernel(
        KernelRegistry.claudeCode,
        const KernelContext(cwd: 'ssh://devbox/home/user/repo'),
        providers: ModelProviders.memory(),
        start: (launch) async => _StubTransport(),
      );
      addTearDown(remoteKernel.dispose);
      expect(
        remoteKernel.model.options.where(
          (o) => parsePluginGroupId(o.group?.id) != null,
        ),
        isEmpty,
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
  });
}
