import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart'
    show AgentPaths, ForeignBrief, SessionStore;
import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart' show ClaudeEnvironment;
import 'package:bao_remote/server.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/kernel/plugins/plugin_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_process.dart';
import 'package:baocode/remote/remote_session_store.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _MockPluginChannel implements PluginTransportChannel {
  _MockPluginChannel({required this.onFrame});

  final FutureOr<void> Function(_MockPluginChannel ch, Map<String, Object?> msg)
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

  void sendNotification(String method, Object? params) {
    if (!_stdout.isClosed) {
      _stdout.add(
        jsonEncode({'jsonrpc': '2.0', 'method': method, 'params': params}),
      );
    }
  }

  @override
  void writeLine(String line) {
    final msg = (jsonDecode(line) as Map).cast<String, Object?>();
    unawaited(Future.sync(() => onFrame(this, msg)));
  }

  @override
  Future<void> close() async {
    if (!_exit.isCompleted) _exit.complete(0);
    await _stdout.close();
    await _stderr.close();
  }
}

void main() {
  group('PluginClaudeTransport.boundStoreChainForPlugin', () {
    test('caps multi-MB uncompacted chain, slims inline images/tool results, and preserves leaf & goals', () {
      final hugeBase64 = 'B' * (4 * 1024 * 1024);
      final hugeToolOutput = 'T' * (2 * 1024 * 1024);
      final chain = <Map<String, Object?>>[
        {
          'type': 'attachment',
          'uuid': 'goal-1',
          'attachment': {
            'type': 'goal_status',
            'condition': 'keep tests green',
            'sentinel': true,
            'met': false,
          },
        },
        for (var i = 0; i < 40; i++)
          {
            'type': i.isEven ? 'user' : 'assistant',
            'uuid': 'm-$i',
            'message': {
              'role': i.isEven ? 'user' : 'assistant',
              'content': [
                {'type': 'text', 'text': 'turn-$i ${'X' * 120000}'},
              ],
            },
            'toolUseResult': {'originalFile': 'ORIG' * 50000},
          },
        {
          'type': 'user',
          'uuid': 'img-turn',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': 'check screenshot'},
              {
                'type': 'image',
                'source': {
                  'type': 'base64',
                  'media_type': 'image/png',
                  'data': hugeBase64,
                },
              },
            ],
          },
        },
        {
          'type': 'user',
          'uuid': 'leaf-turn',
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 'toolu_1',
                'content': hugeToolOutput,
              },
            ],
          },
        },
      ];

      final bounded = PluginClaudeTransport.boundStoreChainForPlugin(chain);
      final encoded = jsonEncode(bounded);

      expect(bounded.length, chain.length);
      expect(
        utf8.encode(encoded).length,
        lessThanOrEqualTo(PluginClaudeTransport.readStoreChainMaxBytes),
      );
      // Earlier goal_status attachment is preserved intact.
      expect(bounded.first['uuid'], 'goal-1');
      expect((bounded.first['attachment']! as Map)['type'], 'goal_status');
      // Leaf entry is kept (not stubbed) with slimmed tool_result.
      expect(bounded.last['uuid'], 'leaf-turn');
      expect(bounded.last['_agyStub'], isNull);
      final leafContent =
          ((bounded.last['message']! as Map)['content']! as List).single as Map;
      expect((leafContent['content'] as String).length, lessThan(5000));
      // Image block keeps type: 'image' without carrying the 4 MB base64 blob.
      final imgEntry = bounded[bounded.length - 2];
      expect(imgEntry['uuid'], 'img-turn');
      expect(imgEntry['_agyStub'], isNull);
      final imgBlocks = (imgEntry['message']! as Map)['content']! as List;
      expect((imgBlocks[1] as Map)['type'], 'image');
      expect(jsonEncode(imgEntry).length, lessThan(4096));
      // Host chain maps were not mutated.
      final origImgBlock =
          ((chain[chain.length - 2]['message']! as Map)['content']! as List)[1]
              as Map;
      expect(
        ((origImgBlock['source']! as Map)['data'] as String).length,
        hugeBase64.length,
      );
    });

    test(
      'caps extreme entry counts to maxEntries while keeping goals and leaf',
      () {
        final chain = <Map<String, Object?>>[
          {
            'type': 'attachment',
            'uuid': 'goal-early',
            'attachment': {
              'type': 'goal_status',
              'condition': 'finish migration',
              'sentinel': true,
              'met': false,
            },
          },
          for (var i = 0; i < 6000; i++)
            {
              'type': i.isEven ? 'user' : 'assistant',
              'uuid': 'e-$i',
              'message': {
                'role': i.isEven ? 'user' : 'assistant',
                'content': 'msg $i',
              },
            },
        ];

        final bounded = PluginClaudeTransport.boundStoreChainForPlugin(
          chain,
          maxEntries: 500,
        );
        expect(bounded.length, 500);
        expect(bounded.first['uuid'], 'goal-early');
        expect(bounded.last['uuid'], 'e-5999');
        expect(bounded.last['_agyStub'], isNull);

        // `maxEntries: 1` never exceeds length 1 even when earlier goals exist.
        final single = PluginClaudeTransport.boundStoreChainForPlugin(
          chain,
          maxEntries: 1,
        );
        expect(single.length, 1);
        expect(single.single['uuid'], 'e-5999');

        // A `goal_status` sitting in `[prelimDropEnd, tailStart)` (shifted out
        // of the tail because an earlier goal consumed a slot) must still be
        // retained instead of silently lost.
        final shiftedChain = <Map<String, Object?>>[
          {
            'type': 'attachment',
            'uuid': 'goal-0',
            'attachment': {
              'type': 'goal_status',
              'condition': 'first goal',
              'sentinel': true,
              'met': false,
            },
          },
          for (var i = 0; i < 4; i++)
            {
              'type': 'user',
              'uuid': 'drop-$i',
              'message': {'role': 'user', 'content': 'd-$i'},
            },
          // Index 5 == `chain.length - maxEntries` (15 - 10 = 5): shifted out
          // of the tail once `goal-0` occupies slot 0!
          {
            'type': 'attachment',
            'uuid': 'goal-in-shift-window',
            'attachment': {
              'type': 'goal_status',
              'condition': 'shifted goal',
              'sentinel': true,
              'met': false,
            },
          },
          for (var i = 0; i < 9; i++)
            {
              'type': 'user',
              'uuid': 'keep-$i',
              'message': {'role': 'user', 'content': 'k-$i'},
            },
        ];
        final shiftedBounded = PluginClaudeTransport.boundStoreChainForPlugin(
          shiftedChain,
          maxEntries: 10,
        );
        expect(shiftedBounded.length, 10);
        expect(shiftedBounded.any((e) => e['uuid'] == 'goal-0'), isTrue);
        expect(
          shiftedBounded.any((e) => e['uuid'] == 'goal-in-shift-window'),
          isTrue,
        );
        expect(shiftedBounded.last['uuid'], 'keep-8');
      },
    );

    test('demotes leading orphaned tool_result entries when byte budget stubs paired assistant tool_use', () {
      final chain = <Map<String, Object?>>[
        {
          'type': 'user',
          'uuid': 'u0',
          'message': {'role': 'user', 'content': 'start'},
        },
        {
          'type': 'assistant',
          'uuid': 'a-call',
          'message': {
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'toolu_pair_1',
                'name': 'Read',
                'input': {'file_path': '/a', 'pad': 'P' * 1200},
              },
              {
                'type': 'tool_use',
                'id': 'toolu_pair_2',
                'name': 'Read',
                'input': {'file_path': '/b'},
              },
            ],
          },
        },
        {
          'type': 'user',
          'uuid': 'u-res-1',
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 'toolu_pair_1',
                'content': 'ok1',
              },
            ],
          },
        },
        {
          'type': 'user',
          'uuid': 'u-res-2',
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 'toolu_pair_2',
                'content': 'ok2',
              },
            ],
          },
        },
        {
          'type': 'assistant',
          'uuid': 'a-final',
          'message': {
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'all done'},
            ],
          },
        },
        {
          'type': 'user',
          'uuid': 'u-leaf',
          'message': {'role': 'user', 'content': 'thanks'},
        },
      ];

      // Budget big enough for `u-leaf`, `a-final`, `u-res-2`, `u-res-1`, and
      // stubs, but TOO SMALL to also upgrade the bulky `a-call`.
      final bounded = PluginClaudeTransport.boundStoreChainForPlugin(
        chain,
        maxBytes: 1100,
      );
      expect(bounded[1]['uuid'], 'a-call');
      expect(bounded[1]['_agyStub'], isTrue);
      // Both orphaned leading tool_result entries must be demoted back to
      // stubs instead of starting the active suffix with unpaired results.
      expect(bounded[2]['uuid'], 'u-res-1');
      expect(bounded[2]['_agyStub'], isTrue);
      expect(bounded[3]['uuid'], 'u-res-2');
      expect(bounded[3]['_agyStub'], isTrue);
      // Paired/clean trailing turns remain intact.
      expect(bounded[4]['uuid'], 'a-final');
      expect(bounded[4]['_agyStub'], isNull);
      expect(bounded[5]['uuid'], 'u-leaf');
      expect(bounded[5]['_agyStub'], isNull);
    });
  });

  group('PluginClaudeTransport host/readStoreChain with oversized stores', () {
    late Directory temp;
    late String cwd;
    late Map<String, String> env;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('plg-large-chain-');
      Directory(p.join(temp.path, 'proj')).createSync();
      cwd = p.join(temp.path, 'proj');
      env = {
        'HOME': temp.path,
        'CLAUDE_CONFIG_DIR': p.join(temp.path, 'claude'),
      };
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    PluginProcess makeProcess(
      FutureOr<void> Function(_MockPluginChannel ch, Map<String, Object?> msg)
      onFrame,
    ) => PluginProcess(
      pluginId: 'antigravity',
      pluginDir: temp.path,
      entryPath: 'src/index.ts',
      pluginDataDir: p.join(temp.path, 'data'),
      logsDir: p.join(temp.path, 'logs'),
      channelFactory: (_) async => _MockPluginChannel(onFrame: onFrame),
    );

    PluginKernel makeKernel(KernelContext ctx, PluginProcess process) =>
        PluginKernel(
          descriptor: KernelDescriptor(
            id: 'antigravity',
            label: 'Antigravity',
            icon: Icons.hub_outlined,
            description: 'Test',
            create: (_) => throw UnimplementedError(),
          ),
          context: ctx,
          process: process,
        );

    test('bounds oversized local SessionStore during initialize host/readStoreChain RPC', () async {
      final store = SessionStore(sessionId: 's-huge-local', cwd: cwd);
      // ~12 MB uncompacted in-memory chain with giant tool outputs and images.
      for (var i = 0; i < 12; i++) {
        store.append({
          'type': 'user',
          'uuid': 'u-$i',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': 'Prompt $i'},
              {
                'type': 'tool_result',
                'tool_use_id': 'toolu_$i',
                'content': 'R' * (1024 * 1024),
              },
            ],
          },
        });
      }

      final responses = <Object, Completer<Map<String, Object?>>>{};
      Map<String, Object?>? readChainRes;
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        if (msg['method'] == null) {
          final pending = responses.remove(id);
          if (pending != null) {
            if (msg['error'] != null) {
              pending.completeError(StateError('RPC error: ${msg['error']}'));
            } else {
              pending.complete((msg['result']! as Map).cast<String, Object?>());
            }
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
              final c = Completer<Map<String, Object?>>();
              responses['h-init'] = c;
              ch.sendRequest('h-init', 'host/readStoreChain', {
                'instanceId': instanceId,
              });
              readChainRes = await c.future;
              ch.sendResult(id, const <String, Object?>{
                'commands': <Object?>[],
                'models': <Object?>[],
              });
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
            (m['response']! as Map)['request_id'] == 'init-big',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'init-big',
        'request': {'subtype': 'initialize'},
      });
      await done.timeout(const Duration(seconds: 10));

      expect(readChainRes, isNotNull);
      expect(readChainRes!['leaf'], 'u-11');
      final wireBytes = utf8.encode(jsonEncode(readChainRes)).length;
      expect(
        wireBytes,
        lessThanOrEqualTo(PluginClaudeTransport.readStoreChainMaxBytes + 4096),
      );
      final chain = (readChainRes!['chain']! as List)
          .cast<Map<String, Object?>>();
      expect(chain.last['uuid'], 'u-11');
      expect(chain.last['_agyStub'], isNull);
    });

    test('end-to-end remote large transcript initializes fast with bounded RPC and zero data loss', () async {
      final dataDir = Directory(p.join(temp.path, 'srv-data'))..createSync();
      final remoteWork = Directory(p.join(temp.path, 'srv-work'))..createSync();
      final remoteHome = Directory(p.join(temp.path, 'srv-home'))..createSync();
      ClaudeEnvironment.use({
        'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
        'HOME': remoteHome.path,
        'SHELL': '/bin/sh',
      });
      final toServer = StreamController<String>();
      final toClient = StreamController<String>();
      final server = RemoteServer(
        RpcPeer(toServer.stream, toClient.add),
        dataDir: dataDir.path,
      );
      final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
      addTearDown(() async {
        await server.shutdown();
        client.peer.close();
        ClaudeEnvironment.use(null);
      });

      // Seed an ~8 MiB remote session transcript (larger than the 4 MiB
      // RemoteSessionStore tail window).
      final seedLines = <String>[];
      String? prev;
      for (var i = 0; i < 80; i++) {
        final uuid = 'r-$i';
        seedLines.add(
          jsonEncode({
            'type': i.isEven ? 'user' : 'assistant',
            'uuid': uuid,
            'parentUuid': prev,
            'cwd': remoteWork.path,
            'message': {
              'role': i.isEven ? 'user' : 'assistant',
              'content': [
                {'type': 'text', 'text': 'remote-turn-$i 中文🚀 ${'Z' * 100000}'},
              ],
            },
          }),
        );
        prev = uuid;
      }
      expect(
        await client.claudeAppend(remoteWork.path, 'sess-8mb', seedLines),
        isTrue,
      );

      final store = await RemoteSessionStore.open(
        client: client,
        remoteCwd: remoteWork.path,
        sessionId: 'sess-8mb',
      );
      expect(store.truncated, isTrue);
      expect(store.leaf, 'r-79');

      final responses = <Object, Completer<Map<String, Object?>>>{};
      Map<String, Object?>? readChainRes;
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        if (msg['method'] == null) {
          final pending = responses.remove(id);
          if (pending != null) {
            if (msg['error'] != null) {
              pending.completeError(StateError('RPC error: ${msg['error']}'));
            } else {
              pending.complete((msg['result']! as Map).cast<String, Object?>());
            }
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
              final c = Completer<Map<String, Object?>>();
              responses['h-rem'] = c;
              ch.sendRequest('h-rem', 'host/readStoreChain', {
                'instanceId': instanceId,
              });
              readChainRes = await c.future;
              ch.sendResult(id, const <String, Object?>{
                'commands': <Object?>[],
                'models': <Object?>[],
              });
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
            (m['response']! as Map)['request_id'] == 'init-remote-8mb',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'init-remote-8mb',
        'request': {'subtype': 'initialize'},
      });
      await done.timeout(const Duration(seconds: 10));

      expect(readChainRes, isNotNull);
      expect(readChainRes!['leaf'], 'r-79');
      expect(
        utf8.encode(jsonEncode(readChainRes)).length,
        lessThanOrEqualTo(PluginClaudeTransport.readStoreChainMaxBytes + 4096),
      );

      // Appending a new entry via the tail-hydrated RemoteSessionStore leaves
      // all 80 original remote lines completely untouched.
      store.append({
        'type': 'user',
        'uuid': 'r-80',
        'message': {'role': 'user', 'content': 'after init'},
      });
      await store.flush();

      final full = (await client.claudeReadRaw(remoteWork.path, 'sess-8mb'))!;
      final allLines = const LineSplitter()
          .convert(full.text)
          .where((l) => l.trim().isNotEmpty)
          .toList();
      expect(allLines.length, seedLines.length + 1);
      expect(allLines.first, seedLines.first);
      expect((jsonDecode(allLines.last) as Map)['uuid'], 'r-80');
      expect((jsonDecode(allLines.last) as Map)['parentUuid'], 'r-79');
    });

    test('tail-hydrates >16 MiB local transcript on initialize and reloads full chain on rewind before tail', () async {
      const sid = 'sess-local-17mb';
      final sessionPath = AgentPaths.from(env).sessionFile(cwd, sid);
      final file = File(sessionPath);
      file.parent.createSync(recursive: true);

      // Write ~17 MiB local JSONL (175 entries * ~100 KB) so tail hydration
      // (>16 MiB threshold) kicks in during `initialize`.
      final sink = file.openSync(mode: FileMode.write);
      const totalEntries = 175;
      final pad = 'L' * 100000;
      try {
        String? prev;
        for (var i = 0; i < totalEntries; i++) {
          final uuid = 'loc-$i';
          final line = jsonEncode({
            'type': i.isEven ? 'user' : 'assistant',
            'uuid': uuid,
            'parentUuid': prev,
            'cwd': cwd,
            'sessionId': sid,
            'message': {
              'role': i.isEven ? 'user' : 'assistant',
              'content': [
                {'type': 'text', 'text': 'local-$i-$pad'},
              ],
            },
          });
          sink.writeStringSync('$line\n');
          prev = uuid;
        }
      } finally {
        sink.closeSync();
      }
      final originalLength = file.lengthSync();
      expect(originalLength, greaterThan(16 * 1024 * 1024));

      final responses = <Object, Completer<Map<String, Object?>>>{};
      Map<String, Object?>? initChainRes;
      Map<String, Object?>? rewindChainRes;
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        if (msg['method'] == null) {
          final pending = responses.remove(id);
          if (pending != null) {
            if (msg['error'] != null) {
              pending.completeError(StateError('RPC error: ${msg['error']}'));
            } else {
              pending.complete((msg['result']! as Map).cast<String, Object?>());
            }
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
            final subtype = params['subtype'] as String?;
            () async {
              if (subtype == 'initialize') {
                final c = Completer<Map<String, Object?>>();
                responses['h-loc-init'] = c;
                ch.sendRequest('h-loc-init', 'host/readStoreChain', {
                  'instanceId': instanceId,
                });
                initChainRes = await c.future;
                ch.sendResult(id, const <String, Object?>{
                  'commands': <Object?>[],
                  'models': <Object?>[],
                });
              } else if (subtype == 'rewind_conversation') {
                // Re-read store chain after host expanded full local store for
                // rewind before the 4 MiB tail.
                final c = Completer<Map<String, Object?>>();
                responses['h-loc-rw'] = c;
                ch.sendRequest('h-loc-rw', 'host/readStoreChain', {
                  'instanceId': instanceId,
                });
                rewindChainRes = await c.future;
                ch.sendResult(id, const <String, Object?>{'rewound': true});
              } else {
                ch.sendResult(id, const <String, Object?>{});
              }
            }();
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(proc.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd, resume: sid),
        pluginId: 'antigravity',
        label: 'Antigravity',
        protocolMode: 'claude-stream',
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
            (m['response']! as Map)['request_id'] == 'init-local-17mb',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'init-local-17mb',
        'request': {'subtype': 'initialize'},
      });
      await initDone.timeout(const Duration(seconds: 15));

      expect(initChainRes, isNotNull);
      expect(initChainRes!['leaf'], 'loc-174');
      final initChain = (initChainRes!['chain']! as List)
          .cast<Map<String, Object?>>();
      // Tail-hydrated: far fewer entries than the full 175-entry file.
      expect(initChain.length, lessThan(60));
      expect(
        utf8.encode(jsonEncode(initChainRes)).length,
        lessThanOrEqualTo(PluginClaudeTransport.readStoreChainMaxBytes + 4096),
      );

      // Rewinding to `loc-1` (at the very beginning of the 17 MiB file, before
      // the 4 MiB tail) triggers on-demand full store hydration before the
      // plugin handles the rewind request.
      final rewindDone = transport.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'rw-local-17mb',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'rw-local-17mb',
        'request': {
          'subtype': 'rewind_conversation',
          'target_message_uuid': 'loc-1',
        },
      });
      await rewindDone.timeout(const Duration(seconds: 15));

      expect(rewindChainRes, isNotNull);
      final rewindChain = (rewindChainRes!['chain']! as List)
          .cast<Map<String, Object?>>();
      expect(rewindChain.length, totalEntries);
      expect(rewindChain.any((e) => e['uuid'] == 'loc-1'), isTrue);
      // Local 17 MiB file on disk was never truncated or overwritten.
      expect(file.lengthSync(), originalLength);
    });

    test('local >16 MiB truncated store avoids stitching cross-boundary abandoned branch and serializes plugin storeNote rewindTo', () async {
      const sid = 'sess-local-17mb-storenote';
      final sessionPath = AgentPaths.from(env).sessionFile(cwd, sid);
      final file = File(sessionPath);
      file.parent.createSync(recursive: true);

      // Build >16 MiB local JSONL:
      // - `loc-0 -> loc-1 -> ... -> loc-169` (old branch, ~17 MiB)
      // - `loc-170_new(parentUuid: 'loc-1') -> loc-171_new` (rewound branch
      //   whose fork point `loc-1` sits at the beginning of the file, far
      //   before the 4 MiB tail!).
      final sink = file.openSync(mode: FileMode.write);
      final pad = 'M' * 100000;
      try {
        String? prev;
        for (var i = 0; i < 170; i++) {
          final uuid = 'loc-$i';
          final line = jsonEncode({
            'type': i.isEven ? 'user' : 'assistant',
            'uuid': uuid,
            'parentUuid': prev,
            'cwd': cwd,
            'sessionId': sid,
            'message': {
              'role': i.isEven ? 'user' : 'assistant',
              'content': [
                {'type': 'text', 'text': 'old-$i-$pad'},
              ],
            },
          });
          sink.writeStringSync('$line\n');
          prev = uuid;
        }
        sink.writeStringSync(
          '${jsonEncode({
            'type': 'user',
            'uuid': 'loc-170-new',
            'parentUuid': 'loc-1',
            'cwd': cwd,
            'sessionId': sid,
            'message': {'role': 'user', 'content': 'active branch turn'},
          })}\n',
        );
        sink.writeStringSync(
          '${jsonEncode({
            'type': 'assistant',
            'uuid': 'loc-171-new',
            'parentUuid': 'loc-170-new',
            'cwd': cwd,
            'sessionId': sid,
            'message': {
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': 'active branch reply'},
              ],
            },
          })}\n',
        );
      } finally {
        sink.closeSync();
      }
      expect(file.lengthSync(), greaterThan(16 * 1024 * 1024));

      final responses = <Object, Completer<Map<String, Object?>>>{};
      Map<String, Object?>? initChainRes;
      Map<String, Object?>? afterTailFirstRewindRes;
      Map<String, Object?>? afterPreTailRewindRes;
      final proc = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        if (msg['method'] == null) {
          final pending = responses.remove(id);
          if (pending != null) {
            if (msg['error'] != null) {
              pending.completeError(StateError('RPC error: ${msg['error']}'));
            } else {
              pending.complete((msg['result']! as Map).cast<String, Object?>());
            }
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
            final subtype = params['subtype'] as String?;
            () async {
              if (subtype == 'initialize') {
                final c1 = Completer<Map<String, Object?>>();
                responses['h-init'] = c1;
                ch.sendRequest('h-init', 'host/readStoreChain', {
                  'instanceId': instanceId,
                });
                initChainRes = await c1.future;

                // 1) Rewind to the earliest surviving tail entry
                // (`loc-170-new`) via plugin `host/storeNote`, immediately
                // followed by `append` (`loc-branch-a`) and `readStoreChain`:
                // full reload + rewind must serialize BEFORE append so
                // `loc-branch-a` links to `loc-1` (NOT `parentUuid: null`)!
                ch.sendNotification('host/storeNote', {
                  'instanceId': instanceId,
                  'op': 'note',
                  'entry': {
                    'op': 'rewindTo',
                    'entry': {'uuid': 'loc-170-new'},
                  },
                });
                ch.sendNotification('host/storeNote', {
                  'instanceId': instanceId,
                  'op': 'append',
                  'entry': {
                    'type': 'user',
                    'uuid': 'loc-branch-a',
                    'message': {
                      'role': 'user',
                      'content': 'after tail-head rw',
                    },
                  },
                });
                final c2 = Completer<Map<String, Object?>>();
                responses['h-after-tail-head'] = c2;
                ch.sendRequest('h-after-tail-head', 'host/readStoreChain', {
                  'instanceId': instanceId,
                });
                afterTailFirstRewindRes = await c2.future;

                // 2) Rewind to `loc-1` (before the 4 MiB tail) via
                // `host/storeNote`, immediately followed by `append`
                // (`loc-branch-b`), plus a bogus `rewindTo` to verify missing
                // targets record an explicit error instead of silent swallow.
                ch.sendNotification('host/storeNote', {
                  'instanceId': instanceId,
                  'op': 'note',
                  'entry': {
                    'op': 'rewindTo',
                    'entry': {'uuid': 'loc-1'},
                  },
                });
                ch.sendNotification('host/storeNote', {
                  'instanceId': instanceId,
                  'op': 'append',
                  'entry': {
                    'type': 'user',
                    'uuid': 'loc-branch-b',
                    'message': {'role': 'user', 'content': 'after pre-tail rw'},
                  },
                });
                ch.sendNotification('host/storeNote', {
                  'instanceId': instanceId,
                  'op': 'note',
                  'entry': {
                    'op': 'rewindTo',
                    'entry': {'uuid': 'definitely-missing-uuid'},
                  },
                });
                final c3 = Completer<Map<String, Object?>>();
                responses['h-after-pre-tail'] = c3;
                ch.sendRequest('h-after-pre-tail', 'host/readStoreChain', {
                  'instanceId': instanceId,
                });
                afterPreTailRewindRes = await c3.future;

                ch.sendResult(id, const <String, Object?>{
                  'commands': <Object?>[],
                  'models': <Object?>[],
                });
              } else {
                ch.sendResult(id, const <String, Object?>{});
              }
            }();
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(proc.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd, resume: sid, persist: false),
        pluginId: 'antigravity',
        label: 'Antigravity',
        protocolMode: 'claude-stream',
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
            (m['response']! as Map)['request_id'] == 'init-sn-rw',
      );
      transport.write({
        'type': 'control_request',
        'request_id': 'init-sn-rw',
        'request': {'subtype': 'initialize'},
      });
      await done.timeout(const Duration(seconds: 20));

      // Initial tail-hydrated chain contains ONLY the active branch
      // (`loc-170-new`, `loc-171-new`) and never stitches abandoned `loc-169`!
      final initChain = (initChainRes!['chain']! as List)
          .cast<Map<String, Object?>>();
      expect(initChain.map((e) => e['uuid']).toList(), [
        'loc-170-new',
        'loc-171-new',
      ]);

      // After rewinding to tail-first (`loc-170-new`) + appending
      // `loc-branch-a`, the full pre-tail ancestors (`loc-0`, `loc-1`) were
      // reloaded and `loc-branch-a` links cleanly to `loc-1`.
      final chainAfterTailHead = (afterTailFirstRewindRes!['chain']! as List)
          .cast<Map<String, Object?>>();
      expect(chainAfterTailHead.map((e) => e['uuid']).toList(), [
        'loc-0',
        'loc-1',
        'loc-branch-a',
      ]);
      expect(chainAfterTailHead.last['parentUuid'], 'loc-1');

      // After rewinding to `loc-1` + appending `loc-branch-b`, `loc-branch-b`
      // links to `loc-0`.
      final chainAfterPreTail = (afterPreTailRewindRes!['chain']! as List)
          .cast<Map<String, Object?>>();
      expect(chainAfterPreTail.map((e) => e['uuid']).toList(), [
        'loc-0',
        'loc-branch-b',
      ]);
      expect(chainAfterPreTail.last['parentUuid'], 'loc-0');

      // Missing rewindTo target was explicitly recorded instead of silently
      // swallowed.
      expect(transport.lastStoreNoteError, contains('definitely-missing-uuid'));

      // Fresh transport on the same >16 MiB file (persist: false) testing
      // `storeNote rewindTo` directly targeting a PRE-TAIL uuid (`loc-1`) while
      // still in `_localStoreTruncated == true` state, serialized ahead of an
      // immediate `append`!
      final responses2 = <Object, Completer<Map<String, Object?>>>{};
      Map<String, Object?>? freshPreTailRes;
      final proc2 = makeProcess((ch, msg) {
        final id = msg['id'];
        if (id == null) return;
        if (msg['method'] == null) {
          final pending = responses2.remove(id);
          if (pending != null) {
            if (msg['error'] != null) {
              pending.completeError(StateError('RPC error: ${msg['error']}'));
            } else {
              pending.complete((msg['result']! as Map).cast<String, Object?>());
            }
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
            final subtype = params['subtype'] as String?;
            () async {
              if (subtype == 'initialize') {
                final c1 = Completer<Map<String, Object?>>();
                responses2['h2-init'] = c1;
                ch.sendRequest('h2-init', 'host/readStoreChain', {
                  'instanceId': instanceId,
                });
                await c1.future;

                // Still truncated: rewind directly to pre-tail `loc-1` + append.
                ch.sendNotification('host/storeNote', {
                  'instanceId': instanceId,
                  'op': 'note',
                  'entry': {
                    'op': 'rewindTo',
                    'entry': {'uuid': 'loc-1'},
                  },
                });
                ch.sendNotification('host/storeNote', {
                  'instanceId': instanceId,
                  'op': 'append',
                  'entry': {
                    'type': 'user',
                    'uuid': 'loc-fresh-branch',
                    'message': {'role': 'user', 'content': 'fresh pre-tail'},
                  },
                });
                final c2 = Completer<Map<String, Object?>>();
                responses2['h2-after'] = c2;
                ch.sendRequest('h2-after', 'host/readStoreChain', {
                  'instanceId': instanceId,
                });
                freshPreTailRes = await c2.future;
                ch.sendResult(id, const <String, Object?>{
                  'commands': <Object?>[],
                  'models': <Object?>[],
                });
              } else {
                ch.sendResult(id, const <String, Object?>{});
              }
            }();
          case 'session/dispose':
          case 'shutdown':
            ch.sendResult(id, const <String, Object?>{});
        }
      });
      addTearDown(proc2.stop);

      final transport2 = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: cwd, resume: sid, persist: true),
        pluginId: 'antigravity',
        label: 'Antigravity',
        protocolMode: 'claude-stream',
        environment: env,
        brief: const ForeignBrief(),
        mcpServersLoader: () async => const [],
        createKernel: (ctx) => makeKernel(ctx, proc2),
      );
      addTearDown(() async {
        transport2.close();
        await transport2.exited;
      });

      final done2 = transport2.messages.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response']! as Map)['request_id'] == 'init-sn-rw-2',
      );
      transport2.write({
        'type': 'control_request',
        'request_id': 'init-sn-rw-2',
        'request': {'subtype': 'initialize'},
      });
      await done2.timeout(const Duration(seconds: 20));

      final freshChain = (freshPreTailRes!['chain']! as List)
          .cast<Map<String, Object?>>();
      expect(freshChain.map((e) => e['uuid']).toList(), [
        'loc-0',
        'loc-fresh-branch',
      ]);
      expect(freshChain.last['parentUuid'], 'loc-0');
    });

    test('tail-hydrated >16 MiB local transcript recovers pre-tail custom-title and ai-title into extras without rewriting disk', () async {
      Future<({Map<String, Object?> initRes, int beforeLen, int afterLen})>
      runTailCase({
        required String sid,
        required Map<String, Object?> firstLine,
        Map<String, Object?>? tailNote,
      }) async {
        final sessionPath = AgentPaths.from(env).sessionFile(cwd, sid);
        final file = File(sessionPath);
        file.parent.createSync(recursive: true);
        final sink = file.openSync(mode: FileMode.write);
        final pad = 'T' * 100000;
        try {
          sink.writeStringSync('${jsonEncode(firstLine)}\n');
          String? prev;
          for (var i = 0; i < 175; i++) {
            final uuid = 't-$i';
            sink.writeStringSync(
              '${jsonEncode({
                'type': i.isEven ? 'user' : 'assistant',
                'uuid': uuid,
                'parentUuid': prev,
                'cwd': cwd,
                'sessionId': sid,
                'message': {
                  'role': i.isEven ? 'user' : 'assistant',
                  'content': [
                    {'type': 'text', 'text': 'turn-$i-$pad'},
                  ],
                },
              })}\n',
            );
            prev = uuid;
          }
          if (tailNote != null) {
            sink.writeStringSync('${jsonEncode(tailNote)}\n');
          }
        } finally {
          sink.closeSync();
        }
        final beforeLen = file.lengthSync();
        expect(beforeLen, greaterThan(16 * 1024 * 1024));

        final responses = <Object, Completer<Map<String, Object?>>>{};
        Map<String, Object?>? initRes;
        final proc = makeProcess((ch, msg) {
          final id = msg['id'];
          if (id == null) return;
          if (msg['method'] == null) {
            final pending = responses.remove(id);
            if (pending != null) {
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
                if (params['subtype'] == 'initialize') {
                  final c = Completer<Map<String, Object?>>();
                  responses['h-title-$sid'] = c;
                  ch.sendRequest('h-title-$sid', 'host/readStoreChain', {
                    'instanceId': instanceId,
                  });
                  initRes = await c.future;
                  ch.sendResult(id, const <String, Object?>{
                    'commands': <Object?>[],
                    'models': <Object?>[],
                  });
                } else {
                  ch.sendResult(id, const <String, Object?>{});
                }
              }();
            case 'session/dispose':
            case 'shutdown':
              ch.sendResult(id, const <String, Object?>{});
          }
        });
        addTearDown(proc.stop);

        final transport = await PluginClaudeTransport.start(
          ClaudeLaunch(cwd: cwd, resume: sid),
          pluginId: 'antigravity',
          label: 'Antigravity',
          protocolMode: 'claude-stream',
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
              (m['response']! as Map)['request_id'] == 'init-$sid',
        );
        transport.write({
          'type': 'control_request',
          'request_id': 'init-$sid',
          'request': {'subtype': 'initialize'},
        });
        await done.timeout(const Duration(seconds: 20));
        return (
          initRes: initRes!,
          beforeLen: beforeLen,
          afterLen: file.lengthSync(),
        );
      }

      // Case 1: custom-title at byte 0 survives even when an ai-title sits in
      // the trailing 4 MiB window.
      final customCase = await runTailCase(
        sid: 'sess-local-17mb-custom-title',
        firstLine: const {
          'type': 'custom-title',
          'customTitle': 'Pinned User Title',
          'sessionId': 'sess-local-17mb-custom-title',
        },
        tailNote: const {
          'type': 'ai-title',
          'aiTitle': 'Late Tail Auto Title',
          'sessionId': 'sess-local-17mb-custom-title',
        },
      );
      expect((customCase.initRes['chain']! as List).length, lessThan(60));
      final customExtras = (customCase.initRes['extras']! as List)
          .cast<Map<String, Object?>>();
      expect(
        customExtras.any(
          (e) =>
              e['type'] == 'custom-title' &&
              e['customTitle'] == 'Pinned User Title',
        ),
        isTrue,
      );
      expect(customCase.afterLen, customCase.beforeLen);

      // Case 2: early ai-title at byte 0 is recovered when no title sits in
      // the trailing 4 MiB window.
      final aiCase = await runTailCase(
        sid: 'sess-local-17mb-ai-title',
        firstLine: const {
          'type': 'ai-title',
          'aiTitle': 'Original Auto Title',
          'sessionId': 'sess-local-17mb-ai-title',
        },
      );
      expect((aiCase.initRes['chain']! as List).length, lessThan(60));
      final aiExtras = (aiCase.initRes['extras']! as List)
          .cast<Map<String, Object?>>();
      expect(
        aiExtras.any(
          (e) =>
              e['type'] == 'ai-title' && e['aiTitle'] == 'Original Auto Title',
        ),
        isTrue,
      );
      expect(aiCase.afterLen, aiCase.beforeLen);
    });
  });
}
