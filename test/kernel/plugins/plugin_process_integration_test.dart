import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/plugin_catalog.dart';
import 'package:baocode/kernel/plugins/plugin_channel.dart';
import 'package:baocode/kernel/plugins/plugin_event_codec.dart';
import 'package:baocode/kernel/plugins/plugin_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_process.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/platform/child_process_registry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String? _locateBun() {
  final candidates = [
    ?Platform.environment['BUN'],
    '/Users/leokun/.bun/bin/bun',
    for (final dir in (Platform.environment['PATH'] ?? '').split(':'))
      if (dir.isNotEmpty) p.join(dir, 'bun'),
    '/opt/homebrew/bin/bun',
    '/usr/local/bin/bun',
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

class _RecordingEditWatch implements EditWatch {
  final List<String> events = [];

  @override
  Future<void> beforeEdit(String path) async => events.add('before:$path');

  @override
  Future<void> afterEdit(String path) async => events.add('after:$path');
}

void main() {
  final bunPath = _locateBun();
  final repoRoot = Directory.current.path;
  final runnerPath = p.join(repoRoot, 'kernels', 'host', 'src', 'runner.ts');
  final sdkPath = p.join(repoRoot, 'kernels', 'sdk', 'src', 'index.ts');
  final acpPath = p.join(repoRoot, 'kernels', 'acp', 'src', 'index.ts');
  final skipReason = bunPath == null
      ? 'bun binary not found on this machine'
      : (!File(runnerPath).existsSync()
            ? 'kernels/host/src/runner.ts missing'
            : null);

  KernelHostRuntimePaths runtimePaths() => KernelHostRuntimePaths(
    directory: p.join(repoRoot, 'kernels'),
    version: 'test',
    runnerPath: runnerPath,
    sdkPath: sdkPath,
    acpPath: acpPath,
  );

  KernelDescriptor makeDescriptor(String id, PluginProcess proc) =>
      KernelDescriptor(
        id: id,
        label: id,
        icon: Icons.hub_outlined,
        description: 'fixture',
        create: (ctx) => PluginKernel(
          descriptor: KernelDescriptor(
            id: id,
            label: id,
            icon: Icons.hub_outlined,
            description: 'fixture',
            create: (_) => throw UnimplementedError(),
          ),
          context: ctx,
          process: proc,
        ),
      );

  group('PluginProcess + PluginKernel integration', skip: skipReason, () {
    late Directory temp;
    late ChildProcessRegistry registry;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('plugin-proc-int-');
      registry = ChildProcessRegistry(
        file: File(p.join(temp.path, 'procs.json')),
      );
    });

    tearDown(() async {
      await registry.flush();
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('runs TypeScript plugin with SDK, streaming, approval, edits, openUrl, catalog, and idle shutdown', () async {
      final pluginDir = Directory(p.join(temp.path, 'ts-plugin'))
        ..createSync(recursive: true);
      File(p.join(pluginDir.path, 'index.ts')).writeAsStringSync(r'''
import { defineKernel } from "@baocode/kernel-sdk";

// Must be redirected to stderr and never break JSON-RPC framing.
console.log("stray startup log from TS plugin");

let lastConfig: Record<string, unknown> = {};
let lastSecrets: Record<string, string> = {};

export default defineKernel({
  capabilities: ["model", "mode", "watchEdits", "catalog"],
  initialize(ctx) {
    lastConfig = ctx.config;
    lastSecrets = ctx.secrets;
    ctx.log("info", "ts plugin initialized");
  },
  async checkHealth() {
    return {
      status: "ready",
      version: "0.9.0",
      message: `cfg=${String(lastConfig.greeting)} secret=${lastSecrets.token}`,
    };
  },
  catalog: {
    async projects() {
      return [
        {
          path: "/tmp/proj",
          sessions: [
            { id: "s1", title: "Hello", updatedAt: 1700000000000, cwd: "/tmp/proj" },
          ],
        },
      ];
    },
  },
  createSession(ctx) {
    const pending = new Map<string, (ans: unknown) => void>();
    return {
      prepare(emit) {
        emit.state({
          sessionId: "sess-42",
          model: {
            options: [{ id: "m1", label: "Model One", brand: "openai" }],
            selected: "m1",
          },
          mode: {
            options: [
              { id: "agent", label: "Agent" },
              { id: "ask", label: "Ask" },
            ],
            selected: "agent",
          },
        });
      },
      async send(turn, emit) {
        if (turn.text === "crash") {
          console.error("fatal boom from fixture");
          process.exit(42);
        }
        emit.turnStarted(turn.id);
        emit.userMessage(`${turn.id}:u`, turn);

        if (turn.text === "approve") {
          emit.interactionRequested({
            type: "approval",
            id: "req-1",
            title: "Allow write?",
            toolName: "write",
            preview: { type: "text", text: "hello" },
          });
          const ans = (await new Promise((r) => pending.set("req-1", r))) as {
            decision: string;
          };
          emit.interactionResolved("req-1");
          await ctx.beforeEdit("/tmp/proj/a.txt");
          await ctx.afterEdit("/tmp/proj/a.txt");
          let blockedFile = false;
          try {
            await ctx.host.openUrl("file:///etc/passwd");
          } catch {
            blockedFile = true;
          }
          const openedHttps = await ctx.host.openUrl("https://example.com");
          emit.assistantDone(
            `${turn.id}:a`,
            `decision=${ans.decision} blocked=${blockedFile} opened=${openedHttps}`,
            { final: true },
          );
          emit.turnEnded(turn.id);
          return;
        }

        const msgId = `${turn.id}:a`;
        emit.assistantStart(msgId);
        emit.textDelta(msgId, 0, "Echo: ");
        emit.textDelta(msgId, 6, turn.text);
        emit.assistantDone(msgId);
        emit.turnEnded(turn.id, { workedMs: 15 });
      },
      answer(requestId, answer) {
        const resolve = pending.get(requestId);
        if (resolve) {
          pending.delete(requestId);
          resolve(answer);
        }
      },
    };
  },
});
''');

      final openedUrls = <Uri>[];
      final process = PluginProcess(
        pluginId: 'ts-fixture',
        pluginDir: pluginDir.path,
        entryPath: 'index.ts',
        resolveBun: () async => bunPath!,
        resolveRuntime: () async => runtimePaths(),
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        dataDir: temp.path,
        readConfig: () => const {'greeting': 'hi'},
        readSecrets: () async => const {'token': 'xyz'},
        readEnvironment: () async => Platform.environment,
        readProxyEnvironment: () async => const {},
        onOpenUrl: (uri) async {
          openedUrls.add(uri);
          return true;
        },
        idleTtl: const Duration(milliseconds: 300),
        processRegistry: registry,
      );
      addTearDown(process.stop);

      final kernel = PluginKernel(
        descriptor: makeDescriptor('ts-fixture', process),
        context: const KernelContext(cwd: '/tmp/proj'),
        process: process,
        initialCapabilities: const {KernelCapability.model},
      );
      final editWatch = _RecordingEditWatch();
      kernel.editWatch = editWatch;

      final events = <KernelEvent>[];
      final sub = kernel.events.listen(events.add);
      addTearDown(sub.cancel);

      // Prepare populates state.
      final readyCompleter = Completer<void>();
      final readySub = kernel.events.listen((e) {
        if (e is KernelInfoChanged &&
            kernel.sessionId == 'sess-42' &&
            kernel.model.options.isNotEmpty &&
            !readyCompleter.isCompleted) {
          readyCompleter.complete();
        }
      });
      kernel.prepare();
      await readyCompleter.future.timeout(const Duration(seconds: 10));
      await readySub.cancel();
      expect(kernel.health.status, KernelHealthStatus.ready);
      expect(kernel.model.selected, 'm1');
      expect(kernel.mode.selected, 'agent');

      // Send streaming turn.
      final turn1Done = Completer<void>();
      final t1Sub = kernel.events.listen((e) {
        if (e is TurnEnded && e.turnId == 't1' && !turn1Done.isCompleted) {
          turn1Done.complete();
        }
      });
      kernel.send(const KernelTurn(id: 't1', text: 'world'));
      await turn1Done.future.timeout(const Duration(seconds: 10));
      await t1Sub.cancel();

      final deltas = events.whereType<TextDelta>().map((d) => d.text).join();
      expect(deltas, 'Echo: world');

      // Send approval + editWatch + openUrl turn.
      final turn2Done = Completer<void>();
      String? approvalReply;
      final t2Sub = kernel.events.listen((e) {
        if (e is InteractionRequested) {
          kernel.answer(
            e.request.id,
            const ApprovalAnswer(ApprovalDecision.allowOnce),
          );
        } else if (e is ItemCompleted &&
            e.id == 't2:a' &&
            e.item is AssistantTextItem) {
          approvalReply = (e.item as AssistantTextItem).text;
        } else if (e is TurnEnded &&
            e.turnId == 't2' &&
            !turn2Done.isCompleted) {
          turn2Done.complete();
        }
      });
      kernel.send(const KernelTurn(id: 't2', text: 'approve'));
      await turn2Done.future.timeout(const Duration(seconds: 10));
      await t2Sub.cancel();

      expect(approvalReply, 'decision=allowOnce blocked=true opened=true');
      expect(editWatch.events, [
        'before:/tmp/proj/a.txt',
        'after:/tmp/proj/a.txt',
      ]);
      expect(openedUrls, [Uri.parse('https://example.com')]);

      // Health check & catalog.
      final health = PluginEventCodec.decodeHealthCheck(
        await process.request('plugin/checkHealth'),
      );
      expect(health.isReady, isTrue);
      expect(health.version, '0.9.0');
      expect(health.message, 'cfg=hi secret=xyz');

      final projects = await PluginSessionCatalog(process).projects();
      expect(projects.single.path, '/tmp/proj');
      expect(projects.single.sessions.single.id, 's1');

      // Stray console.log was captured in logs instead of breaking RPC.
      expect(
        process.recentLogs.any((l) => l.contains('stray startup log')),
        isTrue,
      );

      // Disposing the session triggers idle TTL shutdown.
      kernel.dispose();
      await kernel.stopped.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(process.isRunning, isFalse);
    });

    test(
      'runs plain JS (SDK-less) plugin and surfaces unexpected exit',
      () async {
        final pluginDir = Directory(p.join(temp.path, 'js-plugin'))
          ..createSync(recursive: true);
        File(p.join(pluginDir.path, 'index.js')).writeAsStringSync(r'''
export default {
  createSession() {
    return {
      async send(turn, emit) {
        if (turn.text === "boom") {
          process.stderr.write("kaboom-marker\n");
          process.exit(7);
        }
        emit.turnStarted(turn.id);
        emit.assistantDone(
          `${turn.id}:a`,
          `js:${turn.text}:${process.execArgv.includes("--smol")}`,
        );
        emit.turnEnded(turn.id);
      },
    };
  },
};
''');

        final process = PluginProcess(
          pluginId: 'js-fixture',
          pluginDir: pluginDir.path,
          entryPath: 'index.js',
          resolveBun: () async => bunPath!,
          resolveRuntime: () async => runtimePaths(),
          pluginDataDir: p.join(temp.path, 'js-data'),
          logsDir: p.join(temp.path, 'logs'),
          dataDir: temp.path,
          readEnvironment: () async => Platform.environment,
          readProxyEnvironment: () async => const {},
          processRegistry: registry,
        );
        addTearDown(process.stop);

        final kernel = PluginKernel(
          descriptor: makeDescriptor('js-fixture', process),
          context: const KernelContext(cwd: '/tmp'),
          process: process,
        );
        addTearDown(kernel.dispose);

        String? reply;
        final done = Completer<void>();
        final sub = kernel.events.listen((e) {
          if (e is ItemCompleted && e.item is AssistantTextItem) {
            reply = (e.item as AssistantTextItem).text;
          }
          if (e is TurnEnded && e.turnId == 'j1' && !done.isCompleted) {
            done.complete();
          }
        });
        kernel.send(const KernelTurn(id: 'j1', text: 'ok'));
        await done.future.timeout(const Duration(seconds: 10));
        await sub.cancel();
        expect(reply, 'js:ok:true');

        // Trigger unexpected crash and verify failed health + stderr tail.
        final failed = Completer<void>();
        final interrupted = Completer<bool>();
        final crashSub = kernel.events.listen((e) {
          if (e is KernelInfoChanged &&
              kernel.health.status == KernelHealthStatus.failed &&
              !failed.isCompleted) {
            failed.complete();
          }
          if (e is TurnEnded && e.turnId == 'j2' && !interrupted.isCompleted) {
            interrupted.complete(e.interrupted);
          }
        });
        kernel.send(const KernelTurn(id: 'j2', text: 'boom'));
        await failed.future.timeout(const Duration(seconds: 10));
        expect(
          await interrupted.future.timeout(const Duration(seconds: 10)),
          isTrue,
        );
        await crashSub.cancel();
        expect(kernel.health.status, KernelHealthStatus.failed);
        expect(kernel.health.message, contains('exited unexpectedly'));
        expect(kernel.health.detail, contains('kaboom-marker'));
      },
    );

    test('buildRunnerArgs enables Bun --smol before runner path', () {
      final runtime = runtimePaths();
      final args = PluginProcess.buildRunnerArgs(
        runtime,
        pluginDir: '/tmp/plugin',
        entryPath: 'src/index.ts',
      );
      expect(args, [
        'run',
        '--smol',
        runtime.runnerPath,
        '--plugin',
        '/tmp/plugin',
        '--entry',
        'src/index.ts',
        '--sdk',
        runtime.sdkPath,
        '--acp',
        runtime.acpPath,
      ]);
    });

    test('stop() during resolveBun aborts startup without spawning', () async {
      final gate = Completer<String>();
      final pluginDir = Directory(p.join(temp.path, 'abort-plugin'))
        ..createSync(recursive: true);
      File(p.join(pluginDir.path, 'index.js')).writeAsStringSync(
        'export default { createSession() { return { async send() {} }; } };',
      );
      var runtimeResolved = false;
      final process = PluginProcess(
        pluginId: 'abort-fixture',
        pluginDir: pluginDir.path,
        entryPath: 'index.js',
        resolveBun: () => gate.future,
        resolveRuntime: () async {
          runtimeResolved = true;
          return runtimePaths();
        },
        pluginDataDir: p.join(temp.path, 'abort-data'),
        logsDir: p.join(temp.path, 'logs'),
        dataDir: temp.path,
        processRegistry: registry,
      );
      addTearDown(process.stop);

      final startFuture = process.ensureStarted();
      final stopFuture = process.stop();
      gate.complete(bunPath!);
      await expectLater(startFuture, throwsA(isA<StateError>()));
      await stopFuture;
      expect(runtimeResolved, isFalse);
      expect(process.isRunning, isFalse);
    });

    test('concurrent ensureStarted/request wait for slow readSecrets and initialize before sending business RPCs', () async {
      final secretsGate = Completer<Map<String, String>>();
      final initSeen = Completer<void>();
      final initRelease = Completer<void>();
      final exitCompleter = Completer<int>();
      final stdoutCtrl = StreamController<String>();
      final stderrCtrl = StreamController<String>();
      final receivedMethods = <String>[];
      String? initSecretToken;
      var closed = false;

      final channel = _FakePluginChannel(
        stdoutLines: stdoutCtrl.stream,
        stderrLines: stderrCtrl.stream,
        exitCode: exitCompleter.future,
        onWriteLine: (line) {
          final msg = jsonDecode(line) as Map<String, Object?>;
          final method = msg['method'] as String?;
          final id = msg['id'];
          if (method == null) return;
          receivedMethods.add(method);
          if (method == 'initialize') {
            final params = msg['params']! as Map<String, Object?>;
            final secrets = params['secrets']! as Map<String, Object?>;
            initSecretToken = secrets['token'] as String?;
            if (!initSeen.isCompleted) initSeen.complete();
            unawaited(
              initRelease.future.then((_) {
                if (!stdoutCtrl.isClosed) {
                  stdoutCtrl.add(
                    jsonEncode({
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'protocolVersion': 2,
                        'capabilities': ['statusPanel', 'accounts'],
                      },
                    }),
                  );
                }
              }),
            );
            return;
          }
          if (method == 'shutdown') {
            if (!stdoutCtrl.isClosed) {
              stdoutCtrl.add(
                jsonEncode({
                  'jsonrpc': '2.0',
                  'id': id,
                  'result': {'ok': true},
                }),
              );
            }
            return;
          }
          // Every business RPC must arrive strictly after initialize completed.
          expect(initRelease.isCompleted, isTrue);
          if (!stdoutCtrl.isClosed) {
            stdoutCtrl.add(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': id,
                'result': {'method': method, 'ok': true},
              }),
            );
          }
        },
        onClose: () async {
          if (closed) return;
          closed = true;
          await stdoutCtrl.close();
          await stderrCtrl.close();
          if (!exitCompleter.isCompleted) exitCompleter.complete(0);
        },
      );

      final process = PluginProcess(
        pluginId: 'init-race-fixture',
        pluginDir: temp.path,
        entryPath: 'index.js',
        channelFactory: (_) async => channel,
        readSecrets: () => secretsGate.future,
        pluginDataDir: p.join(temp.path, 'init-race-data'),
        logsDir: p.join(temp.path, 'logs'),
        dataDir: temp.path,
        processRegistry: registry,
      );
      addTearDown(process.stop);

      // Fire concurrent cold-start calls while readSecrets is still pending.
      final fStart = process.ensureStarted();
      final fStatus = process.request('plugin/status', {'refresh': false});
      final fAccounts = process.request('plugin/accounts', {'refresh': false});
      final fWarm = process.warm();

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(process.isRunning, isFalse);
      expect(receivedMethods, isEmpty);

      // Release readSecrets; initialize is now in flight but still blocked.
      secretsGate.complete({'token': 'secret-abc'});
      await initSeen.future;
      expect(process.isRunning, isFalse);
      expect(receivedMethods, ['initialize']);

      // Fire another concurrent RPC while initialize is still awaiting reply.
      final fMidInit = process.request('plugin/quota', {'refresh': false});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(process.isRunning, isFalse);
      expect(receivedMethods, ['initialize']);

      // Release initialize; all waiting calls must now proceed and succeed.
      initRelease.complete();
      await Future.wait([fStart, fStatus, fAccounts, fWarm, fMidInit]);

      expect(process.isRunning, isTrue);
      expect(initSecretToken, 'secret-abc');
      expect(receivedMethods.first, 'initialize');
      expect(
        receivedMethods.skip(1),
        unorderedEquals([
          'plugin/status',
          'plugin/accounts',
          'plugin/warm',
          'plugin/quota',
        ]),
      );
    });
  });
}

class _FakePluginChannel implements PluginTransportChannel {
  _FakePluginChannel({
    required this.stdoutLines,
    required this.stderrLines,
    required this.exitCode,
    required this.onWriteLine,
    required this.onClose,
  });

  @override
  final Stream<String> stdoutLines;

  @override
  final Stream<String> stderrLines;

  @override
  final Future<int> exitCode;

  final void Function(String line) onWriteLine;
  final Future<void> Function() onClose;

  @override
  void writeLine(String line) => onWriteLine(line);

  @override
  Future<void> close() => onClose();
}
