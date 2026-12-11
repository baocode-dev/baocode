import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:bao_remote/client.dart' show RemoteClient;
import 'package:bao_remote/server.dart' show RemoteServer, RpcPeer;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_registry.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/kernel/plugin/plugin_kernel.dart';
import 'package:baocode/models/model_runtime.dart'
    show ProxyEndpoint, modelPluginBridge, stopModelProxy;
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/plugins/plugin_runtime_io.dart';
import 'package:baocode/remote/remote_plugin_env.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String _pluginHostRoot() {
  final cwd = Directory.current.path;
  final nested = p.join(cwd, 'packages', 'bao_plugin_host');
  if (File(p.join(nested, 'sdk', 'host.ts')).existsSync()) {
    return nested;
  }
  if (File(p.join(cwd, 'sdk', 'host.ts')).existsSync()) {
    return cwd;
  }
  throw StateError('Cannot locate packages/bao_plugin_host root from $cwd');
}

Future<Directory> _installExample(Directory pluginsDir, String name) async {
  final source = Directory(p.join(_pluginHostRoot(), 'examples', name));
  final dest = Directory(p.join(pluginsDir.path, name));
  await dest.create(recursive: true);
  for (final entity in source.listSync()) {
    if (entity is File) {
      await entity.copy(p.join(dest.path, p.basename(entity.path)));
    }
  }
  return dest;
}

Future<Directory> _installDemoKernel(Directory pluginsDir) =>
    _installExample(pluginsDir, 'demo-kernel');

/// Minimal in-memory [AgentKernel] capturing every [KernelTurn] sent to it and
/// emitting a scripted assistant reply synchronously so cross-kernel handoff
/// can be verified in both directions.
class _CaptureKernel with KernelEventSource implements AgentKernel {
  _CaptureKernel(this.descriptor, this.context);

  @override
  final KernelDescriptor descriptor;

  final KernelContext context;
  final List<KernelTurn> sentTurns = [];

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => null;

  @override
  Future<void> get stopped => Future.value();

  @override
  void send(KernelTurn turn) {
    sentTurns.add(turn);
    emit(TurnStarted(nextSeq, turn.id));
    emit(
      ItemUpserted(
        nextSeq,
        turn.id,
        UserMessageItem(text: turn.text, sentAt: DateTime.now()),
      ),
    );
    final replyId = '${turn.id}:reply';
    emit(
      ItemUpserted(
        nextSeq,
        replyId,
        AssistantTextItem('Reply: ${turn.text}'),
      ),
    );
    emit(TurnEnded(nextSeq, turn.id, finishedAt: DateTime.now()));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release() {}

  @override
  void dispose() => closeEvents();
}

class _HandoffConsumerKernel extends _CaptureKernel
    implements ConsumesHandoffContext {
  _HandoffConsumerKernel(KernelDescriptor descriptor)
    : super(descriptor, const KernelContext());
}

Future<T> _waitForEvent<T extends KernelEvent>(
  Stream<KernelEvent> stream, {
  bool Function(T event)? where,
  Duration timeout = const Duration(seconds: 15),
}) {
  final completer = Completer<T>();
  late final StreamSubscription<KernelEvent> sub;
  sub = stream.listen((event) {
    if (event is T && (where == null || where(event))) {
      unawaited(sub.cancel());
      if (!completer.isCompleted) completer.complete(event);
    }
  });
  return completer.future.timeout(
    timeout,
    onTimeout: () {
      unawaited(sub.cancel());
      throw TimeoutException('Timed out waiting for $T after $timeout');
    },
  );
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Timed out waiting for condition after $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final hostScript = p.join(_pluginHostRoot(), 'sdk', 'host.ts');

  tearDown(() async {
    KernelRegistry.use(MockKernels.all);
    await stopModelProxy();
  });

  group('DataDirectory & SecretStore isolation', () {
    test('DataDirectory exposes pluginsDir and includes plugins in items', () {
      const dir = DataDirectory('/tmp/baocode-data');
      expect(dir.pluginsDir, p.join('/tmp/baocode-data', 'plugins'));
      expect(DataDirectory.items, contains('plugins'));
    });

    test('ScopedPluginSecretStore isolates keys under plugin:<id>:<key>', () async {
      final raw = MemorySecretStore({'provider.openai': 'host-secret'});
      final scoped = ScopedPluginSecretStore(raw);

      await scoped.set('alpha-plugin', 'api_token', 'alpha-secret');
      await scoped.set('beta-plugin', 'api_token', 'beta-secret');

      expect(await raw.read('plugin:alpha-plugin:api_token'), 'alpha-secret');
      expect(await raw.read('plugin:beta-plugin:api_token'), 'beta-secret');
      expect(await raw.read('provider.openai'), 'host-secret');

      expect(await scoped.get('alpha-plugin', 'api_token'), 'alpha-secret');
      expect(await scoped.get('beta-plugin', 'api_token'), 'beta-secret');
      expect(await scoped.get('alpha-plugin', 'provider.openai'), isNull);

      await scoped.delete('alpha-plugin', 'api_token');
      expect(await scoped.get('alpha-plugin', 'api_token'), isNull);
      expect(await scoped.get('beta-plugin', 'api_token'), 'beta-secret');

      expect(
        () => ScopedPluginSecretStore.scopedKey('bad:id', 'k'),
        throwsArgumentError,
      );
      expect(
        () => ScopedPluginSecretStore.scopedKey('good-id', ''),
        throwsArgumentError,
      );
    });
  });

  group('Zero-plugin startup invariant', () {
    test('PluginRuntime never resolves or spawns Bun with zero plugins', () async {
      final tempDir = await Directory.systemTemp.createTemp('bao_zero_rt_');
      addTearDown(() => tempDir.delete(recursive: true));

      final bun = BunRuntime(
        environment: {BunRuntime.envVarName: '/nonexistent/bun-must-not-run'},
        searchStandardDirs: false,
        allowDownload: false,
      );
      ModelPluginBridge? reportedBridge;
      var bridgeCalls = 0;

      final runtime = PluginRuntime(
        pluginsDir: () => p.join(tempDir.path, 'plugins'),
        stateDir: () => p.join(tempDir.path, 'state', 'plugins'),
        bunRuntime: bun,
        hostScriptPath: hostScript,
        onModelBridgeChanged: (bridge) {
          bridgeCalls++;
          reportedBridge = bridge;
        },
      );
      addTearDown(runtime.dispose);

      await runtime.initialize();
      expect(runtime.hasEnabledPlugins, isFalse);
      expect(runtime.isRunning, isFalse);
      expect(bun.hasResolved, isFalse);
      expect(KernelRegistry.plugins, isEmpty);
      expect(bridgeCalls, greaterThan(0));
      expect(reportedBridge, isNull);
    });

    test(
      'PluginRuntime syncs modelPluginBridge with echo-provider and clears on dispose',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('bao_echo_rt_');
        addTearDown(() => tempDir.delete(recursive: true));
        final pluginsDir = Directory(p.join(tempDir.path, 'plugins'));
        await _installExample(pluginsDir, 'echo-provider');
        await _installDemoKernel(pluginsDir);

        final runtime = PluginRuntime(
          pluginsDir: () => pluginsDir.path,
          stateDir: () => p.join(tempDir.path, 'state', 'plugins'),
          hostScriptPath: hostScript,
        );
        addTearDown(runtime.dispose);

        await runtime.initialize();
        expect(runtime.isRunning, isTrue);
        expect(KernelRegistry.find('demo-agent'), isNotNull);
        expect(modelPluginBridge, isNotNull);
        expect(modelPluginBridge!.findProvider('echo'), isNotNull);

        await runtime.dispose();
        expect(modelPluginBridge, isNull);
        expect(KernelRegistry.find('demo-agent'), isNull);
      },
    );
  });

  group('PluginAgentKernel & demo-kernel E2E (real Bun)', () {
    test(
      'dynamic KernelRegistry registration, capabilities, and full event stream',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('bao_demo_e2e_');
        addTearDown(() => tempDir.delete(recursive: true));
        final pluginsDir = Directory(p.join(tempDir.path, 'plugins'));
        await _installDemoKernel(pluginsDir);

        KernelRegistry.use(MockKernels.all);
        final session = ChatSession(historyCount: 0);
        addTearDown(session.dispose);

        var sessionNotifications = 0;
        session.addListener(() => sessionNotifications++);

        final runtime = PluginRuntime(
          pluginsDir: () => pluginsDir.path,
          stateDir: () => p.join(tempDir.path, 'state', 'plugins'),
          hostScriptPath: hostScript,
          onModelBridgeChanged: (_) {},
        );
        addTearDown(runtime.dispose);

        await runtime.initialize();
        expect(runtime.hasEnabledPlugins, isTrue);
        expect(runtime.isRunning, isTrue);

        // KernelRegistry dynamically exposes demo-agent and existing sessions see it.
        final descriptor = KernelRegistry.find('demo-agent');
        expect(descriptor, isNotNull);
        expect(descriptor!.label, 'Demo Agent');
        expect(KernelRegistry.all.any((k) => k.id == 'demo-agent'), isTrue);
        expect(session.kernels.any((k) => k.id == 'demo-agent'), isTrue);
        expect(sessionNotifications, greaterThan(0));

        // Verify capability interfaces reflect demo-kernel's PluginKernelCapabilities.
        final kernel = descriptor.create(KernelContext(cwd: tempDir.path));
        addTearDown(kernel.dispose);
        expect(kernel, isA<PluginAgentKernel>());
        expect(kernel, isNot(isA<AcceptsImages>()));
        expect(kernel, isA<ReportsContext>());
        expect((kernel as ReportsContext).contextWindow, 200000);
        expect((kernel as SelectsModel).model.options.map((o) => o.id), [
          'demo-pro',
          'demo-fast',
        ]);
        expect((kernel as SelectsMode).mode.options.map((o) => o.id), [
          'code',
          'plan',
        ]);
        expect((kernel as SelectsPermission).permission.options, isEmpty);
        expect((kernel as ProvidesCommands).commands.map((c) => c.name), [
          'status',
        ]);

        // Verify dynamic capability mixins for supportsImages=true / contextWindow=null.
        final bridge = runtime.host!.kernels;
        final imgOnly = PluginAgentKernel(
          descriptor,
          const KernelContext(),
          info: const PluginKernelInfo(
            id: 'img-only',
            pluginId: 'demo-kernel',
            label: 'Img Only',
            capabilities: PluginKernelCapabilities(supportsImages: true),
          ),
          bridge: bridge,
        );
        addTearDown(imgOnly.dispose);
        expect(imgOnly, isA<AcceptsImages>());
        expect(imgOnly, isNot(isA<ReportsContext>()));

        // Send a turn and verify the entire KernelEvent pipeline + monotonic seq.
        final events = <KernelEvent>[];
        final sub = kernel.events.listen(events.add);
        addTearDown(sub.cancel);

        final endedFuture = _waitForEvent<TurnEnded>(kernel.events);
        kernel.send(const KernelTurn(id: 'turn-1', text: 'hello plugin world'));
        final ended = await endedFuture;

        expect(ended.turnId, 'turn-1');
        expect(ended.interrupted, isFalse);
        expect(ended.usage?.inputTokens, 76); // 64 input + 12 cacheRead
        expect(ended.usage?.outputTokens, 32);

        // Sequence numbers must be strictly monotonically increasing.
        for (var i = 1; i < events.length; i++) {
          expect(events[i].seq, greaterThan(events[i - 1].seq));
        }

        // Verify core event categories were emitted.
        expect(events.whereType<TurnStarted>(), hasLength(1));
        expect(events.whereType<ActivityReported>(), isNotEmpty);
        expect(
          events.whereType<ItemUpserted>().any((e) => e.item is ThinkingItem),
          isTrue,
        );
        expect(
          events.whereType<ItemUpserted>().any(
            (e) => e.item is ToolCallItem && (e.item as ToolCallItem).status == ToolStatus.running,
          ),
          isTrue,
        );
        final finishedTool = events
            .whereType<ItemUpserted>()
            .map((e) => e.item)
            .whereType<ToolCallItem>()
            .firstWhere((t) => t.status == ToolStatus.succeeded);
        expect(finishedTool.tool, 'inspect_context');
        final toolSummary =
            jsonDecode(finishedTool.output!) as Map<String, Object?>;
        expect(toolSummary['cwd'], tempDir.path);
        // Local ModelProxy endpoint must have been injected automatically.
        expect(toolSummary['hasProxyUrl'], isTrue);
        expect(toolSummary['proxyUrl'], startsWith('http://127.0.0.1:'));
        expect(toolSummary['hasProxyToken'], isTrue);

        // TextDeltas must be contiguous starting at offset 0 for the text item.
        final textItemId = events
            .whereType<ItemUpserted>()
            .firstWhere((e) => e.item is AssistantTextItem)
            .id;
        final textDeltas = events
            .whereType<TextDelta>()
            .where((e) => e.id == textItemId)
            .toList();
        expect(textDeltas, isNotEmpty);
        var expectedOffset = 0;
        final assembled = StringBuffer();
        for (final delta in textDeltas) {
          expect(delta.offset, expectedOffset);
          expectedOffset += delta.text.length;
          assembled.write(delta.text);
        }
        expect(
          assembled.toString(),
          contains('DemoAgent received "hello plugin world"'),
        );
        expect(assembled.toString(), contains('proxy=http://127.0.0.1:'));
        expect(
          events.whereType<ItemCompleted>().any((e) => e.id == textItemId),
          isTrue,
        );
        expect(events.whereType<UsageReported>(), isNotEmpty);

        // Selecting model/mode updates live Bun session settings.
        (kernel as SelectsModel).model.select('demo-fast');
        (kernel as SelectsMode).mode.select('plan');
        // Allow async updateSettings RPC to settle before the next turn.
        await Future<void>.delayed(const Duration(milliseconds: 50));

        final turn2End = _waitForEvent<TurnEnded>(
          kernel.events,
          where: (e) => e.turnId == 'turn-2',
        );
        kernel.send(const KernelTurn(id: 'turn-2', text: 'check settings'));
        await turn2End;

        final secondTool = events
            .whereType<ItemUpserted>()
            .map((e) => e.item)
            .whereType<ToolCallItem>()
            .where((t) => t.tool == 'inspect_context' && t.status == ToolStatus.succeeded)
            .last;
        final secondSummary =
            jsonDecode(secondTool.output!) as Map<String, Object?>;
        final reportedSettings =
            secondSummary['settings'] as Map<String, Object?>;
        expect(reportedSettings['model'], 'demo-fast');
        expect(reportedSettings['mode'], 'plan');

        // Disposing the kernel invokes Bun session.dispose() -> FilePluginStateStore.
        final disposedSessionId = kernel.sessionId;
        expect(disposedSessionId, isNotNull);
        kernel.dispose();
        await kernel.stopped;
        final stateFile = File(
          p.join(tempDir.path, 'state', 'plugins', 'demo-kernel.json'),
        );
        expect(stateFile.existsSync(), isTrue);
        final persistedState =
            jsonDecode(await stateFile.readAsString()) as Map<String, Object?>;
        expect(persistedState['lastDisposedSession'], disposedSessionId);
      },
    );

    test(
      'session.ask suspends on ApprovalRequest and resumes on allowOnce & deny',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('bao_demo_ask_');
        addTearDown(() => tempDir.delete(recursive: true));
        final pluginsDir = Directory(p.join(tempDir.path, 'plugins'));
        await _installDemoKernel(pluginsDir);

        final runtime = PluginRuntime(
          pluginsDir: () => pluginsDir.path,
          stateDir: () => p.join(tempDir.path, 'state', 'plugins'),
          hostScriptPath: hostScript,
          onModelBridgeChanged: (_) {},
        );
        addTearDown(runtime.dispose);
        await runtime.initialize();

        final descriptor = KernelRegistry.find('demo-agent')!;
        final kernel = descriptor.create(KernelContext(cwd: tempDir.path));
        addTearDown(kernel.dispose);

        final events = <KernelEvent>[];
        final sub = kernel.events.listen(events.add);
        addTearDown(sub.cancel);

        // 1. Allow once flow.
        final ask1Future = _waitForEvent<InteractionRequested>(kernel.events);
        final end1Future = _waitForEvent<TurnEnded>(
          kernel.events,
          where: (e) => e.turnId == 'turn-allow',
        );
        kernel.send(const KernelTurn(id: 'turn-allow', text: '[approve] run'));

        final ask1 = await ask1Future;
        expect(ask1.request, isA<ApprovalRequest>());
        final approval1 = ask1.request as ApprovalRequest;
        expect(approval1.toolName, 'shell_exec');
        expect(approval1.alwaysAllowLabel, 'Always allow demo shell commands');
        expect(approval1.preview, isA<CommandPreview>());
        expect(
          (approval1.preview as CommandPreview).command,
          'echo hello-from-demo-kernel',
        );

        kernel.answer(
          approval1.id,
          const ApprovalAnswer(ApprovalDecision.allowOnce),
        );
        final end1 = await end1Future;
        expect(end1.interrupted, isFalse);

        expect(
          events.whereType<InteractionResolved>().any(
            (e) => e.requestId == approval1.id,
          ),
          isTrue,
        );
        final succeededTerminal = events
            .whereType<ItemUpserted>()
            .map((e) => e.item)
            .whereType<TerminalItem>()
            .firstWhere((t) => t.status == CommandStatus.succeeded);
        expect(succeededTerminal.output, contains('hello-from-demo-kernel'));
        final allowReply = events
            .whereType<TextDelta>()
            .where((e) => e.id == 'msg-turn-allow')
            .map((e) => e.text)
            .join();
        expect(allowReply, contains('Command approved (allow_once)'));

        // 2. Deny flow on the same live session.
        final ask2Future = _waitForEvent<InteractionRequested>(kernel.events);
        final end2Future = _waitForEvent<TurnEnded>(
          kernel.events,
          where: (e) => e.turnId == 'turn-deny',
        );
        kernel.send(const KernelTurn(id: 'turn-deny', text: '[approve] deny'));

        final ask2 = await ask2Future;
        kernel.answer(
          ask2.request.id,
          const ApprovalAnswer(
            ApprovalDecision.deny,
            message: 'Denied by policy',
          ),
        );
        final end2 = await end2Future;
        expect(end2.interrupted, isFalse);

        final failedTerminal = events
            .whereType<ItemUpserted>()
            .map((e) => e.item)
            .whereType<TerminalItem>()
            .firstWhere((t) => t.status == CommandStatus.failed);
        expect(failedTerminal.output, contains('Denied by policy'));
        final denyReply = events
            .whereType<TextDelta>()
            .where((e) => e.id == 'msg-turn-deny')
            .map((e) => e.text)
            .join();
        expect(denyReply, contains('Command denied (deny): Denied by policy'));

        // 3. Cancel while suspended on session.ask resolves pending interaction cleanly.
        final ask3Future = _waitForEvent<InteractionRequested>(kernel.events);
        final end3Future = _waitForEvent<TurnEnded>(
          kernel.events,
          where: (e) => e.turnId == 'turn-cancel-ask',
        );
        kernel.send(
          const KernelTurn(id: 'turn-cancel-ask', text: '[approve] cancel me'),
        );
        final ask3 = await ask3Future;
        kernel.cancel();
        final end3 = await end3Future;
        expect(end3.interrupted, isTrue);
        expect(
          events.whereType<InteractionResolved>().any(
            (e) => e.requestId == ask3.request.id,
          ),
          isTrue,
        );
      },
    );

    test('cancel() aborts slow turn via Bun AbortSignal', () async {
      final tempDir = await Directory.systemTemp.createTemp('bao_demo_cancel_');
      addTearDown(() => tempDir.delete(recursive: true));
      final pluginsDir = Directory(p.join(tempDir.path, 'plugins'));
      await _installDemoKernel(pluginsDir);

      final runtime = PluginRuntime(
        pluginsDir: () => pluginsDir.path,
        stateDir: () => p.join(tempDir.path, 'state', 'plugins'),
        hostScriptPath: hostScript,
        onModelBridgeChanged: (_) {},
      );
      addTearDown(runtime.dispose);
      await runtime.initialize();

      final descriptor = KernelRegistry.find('demo-agent')!;
      final kernel = descriptor.create(KernelContext(cwd: tempDir.path));
      addTearDown(kernel.dispose);

      final firstDelta = _waitForEvent<TextDelta>(
        kernel.events,
        where: (e) => e.text.contains('Starting slow operation'),
      );
      final endedFuture = _waitForEvent<TurnEnded>(
        kernel.events,
        where: (e) => e.turnId == 'turn-slow',
      );

      final stopwatch = Stopwatch()..start();
      kernel.send(const KernelTurn(id: 'turn-slow', text: '[slow] run'));
      await firstDelta;
      kernel.cancel();

      final ended = await endedFuture;
      stopwatch.stop();
      expect(ended.interrupted, isTrue);
      // Slow turn would take ~2000ms without cancellation; abort completes fast.
      expect(stopwatch.elapsedMilliseconds, lessThan(1500));

      // Session remains usable for subsequent turns after cancellation.
      final followUpEnd = _waitForEvent<TurnEnded>(
        kernel.events,
        where: (e) => e.turnId == 'turn-after-cancel',
      );
      kernel.send(
        const KernelTurn(id: 'turn-after-cancel', text: 'still alive'),
      );
      final after = await followUpEnd;
      expect(after.interrupted, isFalse);
    });

    test(
      'cancel() during createSession startup resets health from starting to '
      'ready and allows immediate retry',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'bao_demo_cancel_start_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final pluginsDir = Directory(p.join(tempDir.path, 'plugins'));
        await _installDemoKernel(pluginsDir);

        final runtime = PluginRuntime(
          pluginsDir: () => pluginsDir.path,
          stateDir: () => p.join(tempDir.path, 'state', 'plugins'),
          hostScriptPath: hostScript,
          onModelBridgeChanged: (_) {},
        );
        addTearDown(runtime.dispose);
        await runtime.initialize();

        final info = runtime.host!.kernels.findKernel('demo-agent')!;
        final proxyGate = Completer<ProxyEndpoint?>();
        var calls = 0;

        late final KernelDescriptor gatedDescriptor;
        gatedDescriptor = KernelDescriptor(
          id: info.id,
          label: info.label,
          icon: Icons.auto_awesome_rounded,
          description: info.description ?? '',
          create: (ctx) => PluginAgentKernel(
            gatedDescriptor,
            ctx,
            info: info,
            bridge: runtime.host!.kernels,
            proxyEndpoint: ([_]) {
              calls++;
              return calls == 1 ? proxyGate.future : Future.value(null);
            },
          ),
        );

        final kernel = gatedDescriptor.create(KernelContext(cwd: tempDir.path));
        addTearDown(() async {
          kernel.dispose();
          await kernel.stopped;
        });

        final end1Future = _waitForEvent<TurnEnded>(
          kernel.events,
          where: (e) => e.turnId == 'turn-cancel-startup',
        );
        kernel.send(
          const KernelTurn(id: 'turn-cancel-startup', text: 'first attempt'),
        );
        // Let _createSession enter `starting` and suspend on proxyGate.
        await _waitUntil(() => kernel.health.status == KernelHealthStatus.starting);

        kernel.cancel();
        expect(kernel.health.status, KernelHealthStatus.ready);
        final end1 = await end1Future;
        expect(end1.interrupted, isTrue);

        // Unblock the cancelled startup flight and verify health stays ready.
        proxyGate.complete(null);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(kernel.health.status, KernelHealthStatus.ready);

        // Subsequent send() creates a clean session and succeeds.
        final end2Future = _waitForEvent<TurnEnded>(
          kernel.events,
          where: (e) => e.turnId == 'turn-retry-after-startup-cancel',
        );
        kernel.send(
          const KernelTurn(
            id: 'turn-retry-after-startup-cancel',
            text: 'recovered',
          ),
        );
        final end2 = await end2Future;
        expect(end2.interrupted, isFalse);
        expect(kernel.health.status, KernelHealthStatus.ready);
      },
    );

    test(
      'restart() during an active turn cancels it and lets subsequent send() run',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'bao_demo_restart_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final pluginsDir = Directory(p.join(tempDir.path, 'plugins'));
        await _installDemoKernel(pluginsDir);

        final runtime = PluginRuntime(
          pluginsDir: () => pluginsDir.path,
          stateDir: () => p.join(tempDir.path, 'state', 'plugins'),
          hostScriptPath: hostScript,
          onModelBridgeChanged: (_) {},
        );
        addTearDown(runtime.dispose);
        await runtime.initialize();

        final descriptor = KernelRegistry.find('demo-agent')!;
        final kernel = descriptor.create(KernelContext(cwd: tempDir.path));
        addTearDown(() async {
          kernel.dispose();
          await kernel.stopped;
        });

        final firstDelta = _waitForEvent<TextDelta>(
          kernel.events,
          where: (e) => e.text.contains('Starting slow operation'),
        );
        final interruptedEnd = _waitForEvent<TurnEnded>(
          kernel.events,
          where: (e) => e.turnId == 'turn-before-restart',
        );
        kernel.send(
          const KernelTurn(id: 'turn-before-restart', text: '[slow] work'),
        );
        await firstDelta;
        final firstSessionId = kernel.sessionId;
        expect(firstSessionId, isNotNull);

        kernel.restart();
        final ended1 = await interruptedEnd;
        expect(ended1.interrupted, isTrue);

        // Sending immediately after restart must NOT be dropped and gets a fresh session.
        final afterRestartEnd = _waitForEvent<TurnEnded>(
          kernel.events,
          where: (e) => e.turnId == 'turn-after-restart',
        );
        kernel.send(
          const KernelTurn(id: 'turn-after-restart', text: 'fresh session'),
        );
        final ended2 = await afterRestartEnd;
        expect(ended2.interrupted, isFalse);
        expect(kernel.sessionId, isNotNull);
        expect(kernel.sessionId, isNot(firstSessionId));
      },
    );

    test(
      'PluginRuntime.dispose() flushes FilePluginStateStore writes before returning',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'bao_demo_state_flush_',
        );
        final pluginsDir = Directory(p.join(tempDir.path, 'plugins'));
        final stateDir = p.join(tempDir.path, 'state', 'plugins');
        await _installDemoKernel(pluginsDir);

        // 1. Direct FilePluginStateStore.flush() drains rapid concurrent writes.
        final directStore = FilePluginStateStore(() => stateDir);
        for (var i = 0; i < 8; i++) {
          unawaited(directStore.set('direct-plugin', 'k$i', i));
        }
        await directStore.flush();
        final directFile = File(p.join(stateDir, 'direct-plugin.json'));
        expect(directFile.existsSync(), isTrue);
        final directSaved =
            jsonDecode(await directFile.readAsString()) as Map<String, Object?>;
        expect(directSaved['k7'], 7);

        // 2. Runtime shutdown with an active demo-kernel session flushes state
        //    writes so immediate directory deletion never races errno=66.
        final runtime = PluginRuntime(
          pluginsDir: () => pluginsDir.path,
          stateDir: () => stateDir,
          hostScriptPath: hostScript,
          onModelBridgeChanged: (_) {},
        );
        await runtime.initialize();

        final descriptor = KernelRegistry.find('demo-agent')!;
        final kernel = descriptor.create(KernelContext(cwd: tempDir.path));

        final endFuture = _waitForEvent<TurnEnded>(kernel.events);
        kernel.send(const KernelTurn(id: 'turn-flush', text: 'init session'));
        await endFuture;
        final sid = kernel.sessionId!;

        kernel.dispose();
        await kernel.stopped;
        await runtime.dispose();

        final stateFile = File(p.join(stateDir, 'demo-kernel.json'));
        expect(stateFile.existsSync(), isTrue);
        final saved =
            jsonDecode(await stateFile.readAsString()) as Map<String, Object?>;
        expect(saved['lastDisposedSession'], sid);

        // Deleting tempDir right after runtime.dispose() must succeed cleanly.
        await tempDir.delete(recursive: true);
        expect(tempDir.existsSync(), isFalse);
      },
    );

    test(
      'cross-kernel handoff preserves transcript, inserts KernelSwitchItem, '
      'forwards handoffMarkdown & proxy into demo-kernel, and injects '
      '<system-reminder> when handing back',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'bao_demo_handoff_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final pluginsDir = Directory(p.join(tempDir.path, 'plugins'));
        await _installDemoKernel(pluginsDir);

        final runtime = PluginRuntime(
          pluginsDir: () => pluginsDir.path,
          stateDir: () => p.join(tempDir.path, 'state', 'plugins'),
          hostScriptPath: hostScript,
          onModelBridgeChanged: (_) {},
        );
        addTearDown(runtime.dispose);
        await runtime.initialize();

        final demoDescriptor = KernelRegistry.find('demo-agent')!;
        _CaptureKernel? initialKernel;
        _CaptureKernel? returnKernel;

        late final KernelDescriptor sourceDescriptor;
        sourceDescriptor = KernelDescriptor(
          id: 'source-cc',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: 'Source kernel',
          create: (ctx) =>
              initialKernel = _CaptureKernel(sourceDescriptor, ctx),
        );

        late final KernelDescriptor returnDescriptor;
        returnDescriptor = KernelDescriptor(
          id: 'return-cc',
          label: 'Claude Code Return',
          icon: Icons.auto_awesome_rounded,
          description: 'Return kernel',
          create: (ctx) =>
              returnKernel = _CaptureKernel(returnDescriptor, ctx),
        );

        final session = ChatSession(
          kernel: sourceDescriptor,
          kernels: [sourceDescriptor, demoDescriptor, returnDescriptor],
          kernelContext: KernelContext(cwd: tempDir.path),
          historyCount: 0,
        );
        addTearDown(session.dispose);

        // Step 1: Establish history on source kernel.
        session.send(
          const ComposerMessage(text: 'Original architecture question'),
        );
        expect(initialKernel!.sentTurns, hasLength(1));
        expect(session.itemCount, 2); // User + Assistant

        // Step 2: Hand off with history to real Bun demo-kernel.
        final switched = await session.handoffToKernel(demoDescriptor);
        expect(switched, isTrue);
        expect(session.kernel.id, 'demo-agent');
        expect(
          session.kernelContext.handoffMarkdown,
          contains('Original architecture question'),
        );

        // Transcript preserved + KernelSwitchItem inserted.
        expect(session.itemCount, 3);
        expect(session.itemAt(0), isA<UserMessageItem>());
        expect(session.itemAt(1), isA<AssistantTextItem>());
        expect(session.itemAt(2), isA<KernelSwitchItem>());
        final switch1 = session.itemAt(2) as KernelSwitchItem;
        expect(switch1.fromKernel, 'source-cc');
        expect(switch1.toKernel, 'demo-agent');
        expect(switch1.fromName, 'Claude Code');
        expect(switch1.toName, 'Demo Agent');

        // Step 3: Send a turn on demo-kernel and verify handoff + proxy injection.
        session.send(const ComposerMessage(text: 'Continue in demo kernel'));
        await _waitUntil(() => !session.isStreaming);

        final reply = session.lastReply ?? '';
        expect(reply, contains('DemoAgent received "Continue in demo kernel"'));
        expect(reply, contains('handoff="# Conversation Handoff Transcript'));
        expect(reply, contains('proxy=http://127.0.0.1:'));

        // Verify inspect_context tool confirms handoff & proxyUrl/proxyToken.
        ToolCallItem? inspectTool;
        for (var i = 0; i < session.itemCount; i++) {
          final item = session.itemAt(i);
          if (item is ToolCallItem && item.tool == 'inspect_context') {
            inspectTool = item;
          }
        }
        expect(inspectTool, isNotNull);
        final inspectJson =
            jsonDecode(inspectTool!.output!) as Map<String, Object?>;
        expect(inspectJson['hasHandoff'], isTrue);
        expect(inspectJson['handoffLength'] as int, greaterThan(20));
        expect(inspectJson['hasProxyUrl'], isTrue);
        expect(inspectJson['hasProxyToken'], isTrue);

        // Step 4: Hand off BACK from plugin kernel -> non-plugin kernel (CC/ACP style).
        final switchedBack = await session.handoffToKernel(returnDescriptor);
        expect(switchedBack, isTrue);
        expect(session.kernel.id, 'return-cc');
        expect(session.itemAt(session.itemCount - 1), isA<KernelSwitchItem>());
        final switch2 =
            session.itemAt(session.itemCount - 1) as KernelSwitchItem;
        expect(switch2.fromKernel, 'demo-agent');
        expect(switch2.toKernel, 'return-cc');

        // First turn back receives <system-reminder> in KernelTurn.notes without
        // polluting the visible UserMessageItem bubble.
        session.send(const ComposerMessage(text: 'Back on built-in kernel'));
        expect(returnKernel!.sentTurns, hasLength(1));
        final firstBackTurn = returnKernel!.sentTurns.first;
        expect(firstBackTurn.text, 'Back on built-in kernel');
        expect(firstBackTurn.notes, isNotEmpty);
        expect(firstBackTurn.notes.first, startsWith('<system-reminder>'));
        expect(firstBackTurn.notes.first, endsWith('</system-reminder>'));
        expect(
          firstBackTurn.notes.first,
          contains('Original architecture question'),
        );
        expect(
          firstBackTurn.notes.first,
          contains('Continue in demo kernel'),
        );

        // Visible user bubble contains only the user text (no reminder leak).
        final visibleUser = [
          for (var i = 0; i < session.itemCount; i++) session.itemAt(i),
        ].whereType<UserMessageItem>().last;
        expect(visibleUser.text, 'Back on built-in kernel');
        expect(visibleUser.text, isNot(contains('<system-reminder>')));

        // Second turn back must NOT repeat the one-shot handoff reminder.
        session.send(const ComposerMessage(text: 'Second turn back'));
        expect(returnKernel!.sentTurns, hasLength(2));
        expect(returnKernel!.sentTurns.last.notes, isEmpty);

        // Targets declaring supportsHandoff: false reject handoff without mutating state.
        final noHandoff = KernelDescriptor(
          id: 'no-handoff',
          label: 'No Handoff',
          icon: Icons.block,
          description: 'Cannot accept handoff',
          supportsHandoff: false,
          create: (_) => throw UnimplementedError(),
        );
        expect(await session.handoffToKernel(noHandoff), isFalse);
        expect(session.kernel.id, 'return-cc');
      },
    );

    test(
      'handoff from claude-code reuses lossless handoffTranscript when JSONL exists',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'bao_cc_jsonl_handoff_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final jsonlFile = File(p.join(tempDir.path, 'session-1.jsonl'));
        await jsonlFile.writeAsString(
          [
            jsonEncode({
              'type': 'user',
              'uuid': 'u1',
              'parentUuid': null,
              'message': {'role': 'user', 'content': 'Inspect repo status'},
            }),
            jsonEncode({
              'type': 'assistant',
              'uuid': 'a1',
              'parentUuid': 'u1',
              'message': {
                'role': 'assistant',
                'model': 'claude-sonnet-4-6',
                'content': [
                  {
                    'type': 'tool_use',
                    'id': 'call_git_1',
                    'name': 'Bash',
                    'input': {'command': 'git status -s'},
                  },
                ],
              },
            }),
            jsonEncode({
              'type': 'user',
              'uuid': 'u2',
              'parentUuid': 'a1',
              'message': {
                'role': 'user',
                'content': [
                  {
                    'type': 'tool_result',
                    'tool_use_id': 'call_git_1',
                    'content': 'M lib/main.dart',
                  },
                ],
              },
            }),
            jsonEncode({
              'type': 'assistant',
              'uuid': 'a2',
              'parentUuid': 'u2',
              'message': {
                'role': 'assistant',
                'model': 'claude-sonnet-4-6',
                'content': [
                  {'type': 'text', 'text': 'Found 1 modified file.'},
                ],
              },
            }),
          ].join('\n'),
        );

        late final KernelDescriptor fakeClaude;
        fakeClaude = KernelDescriptor(
          id: KernelRegistry.claudeCode.id,
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: 'Fake Claude Code',
          create: (ctx) => _CaptureKernel(fakeClaude, ctx),
        );

        String? receivedHandoff;
        late final KernelDescriptor pluginTarget;
        pluginTarget = KernelDescriptor(
          id: 'target-plugin',
          label: 'Target Plugin',
          icon: Icons.extension_outlined,
          description: 'Consumes handoff markdown',
          create: (ctx) {
            receivedHandoff = ctx.handoffMarkdown;
            return _HandoffConsumerKernel(pluginTarget);
          },
        );

        final session = ChatSession(
          kernel: fakeClaude,
          kernels: [fakeClaude, pluginTarget],
          kernelContext: KernelContext(
            cwd: tempDir.path,
            resume: SessionRecord(
              id: 'session-1',
              title: 'Inspect repo',
              updatedAt: DateTime.now(),
              cwd: tempDir.path,
              path: jsonlFile.path,
            ),
          ),
          historyCount: 0,
        );
        addTearDown(session.dispose);

        final ok = await session.handoffToKernel(pluginTarget);
        expect(ok, isTrue);
        expect(receivedHandoff, isNotNull);
        expect(receivedHandoff, contains('Inspect repo status'));
        expect(receivedHandoff, contains('### Tool Call: Bash (call_git_1)'));
        expect(receivedHandoff, contains('M lib/main.dart'));
        expect(receivedHandoff, contains('Found 1 modified file.'));
      },
    );
  });

  group('Unprivileged KernelRegistry & multi-directory discovery', () {
    Future<void> writeSimpleKernelPlugin(
      Directory root, {
      required String id,
      required String kernelId,
      required String label,
      String version = '1.0.0',
    }) async {
      final dir = Directory(p.join(root.path, id))..createSync(recursive: true);
      await File(p.join(dir.path, 'plugin.json')).writeAsString(
        jsonEncode({
          'id': id,
          'name': label,
          'version': version,
          'main': 'index.ts',
          'contributes': {
            'kernels': [kernelId],
          },
        }),
      );
      await File(p.join(dir.path, 'index.ts')).writeAsString('''
import type { PluginContext } from '@baocode/api';
export function activate(ctx: PluginContext): void {
  ctx.kernels.provide(${jsonEncode(kernelId)}, {
    label: ${jsonEncode(label)},
    description: ${jsonEncode('$label ($version)')},
    createSession() {
      return {
        externalSessionId: ${jsonEncode('ext-$kernelId-$version')},
        async *send(turn) {
          yield { type: 'text', text: ${jsonEncode('[$label:$version] ')} + turn.text };
          yield { type: 'done' };
        },
      };
    },
  });
}
''');
    }

    test(
      'bundled & user plugins override built-in claude-code with equal privilege, and disabled hides both plugin and fallback',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'bao_unprivileged_registry_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final bundledDir = Directory(p.join(tempDir.path, 'bundled'))
          ..createSync();
        final userDir = Directory(p.join(tempDir.path, 'user'))..createSync();
        final stateDir = p.join(tempDir.path, 'state');

        await writeSimpleKernelPlugin(
          bundledDir,
          id: 'claude-code',
          kernelId: 'claude-code',
          label: 'Bundled Claude Code',
          version: '1.0.0',
        );
        await writeSimpleKernelPlugin(
          bundledDir,
          id: 'antigravity-acp',
          kernelId: 'antigravity-acp',
          label: 'Antigravity',
          version: '1.0.0',
        );
        await writeSimpleKernelPlugin(
          bundledDir,
          id: 'codex',
          kernelId: 'codex',
          label: 'Codex',
          version: '1.0.0',
        );
        // User directory overrides bundled `claude-code` with same plugin id.
        await writeSimpleKernelPlugin(
          userDir,
          id: 'claude-code',
          kernelId: 'claude-code',
          label: 'User Claude Code Override',
          version: '2.0.0',
        );

        // Start from default built-in fallback (`KernelRegistry.claudeCode`).
        KernelRegistry.reset();
        expect(KernelRegistry.find('claude-code'), same(KernelRegistry.claudeCode));

        final runtime = PluginRuntime(
          bundledPluginsDir: () => bundledDir.path,
          pluginsDir: () => userDir.path,
          stateDir: () => stateDir,
          hostScriptPath: hostScript,
          onModelBridgeChanged: (_) {},
        );
        addTearDown(runtime.dispose);

        await runtime.initialize();

        // Equal privilege: user plugin directly replaces built-in claude-code
        // in-place (zero duplicates, zero built-in privilege).
        final claudeIds = KernelRegistry.all
            .where((k) => k.id == 'claude-code')
            .toList();
        expect(claudeIds, hasLength(1));
        final claudeDesc = claudeIds.single;
        expect(claudeDesc, isNot(same(KernelRegistry.claudeCode)));
        expect(claudeDesc.label, 'User Claude Code Override');
        expect(KernelRegistry.all.first.id, 'claude-code');
        expect(KernelRegistry.find('antigravity-acp')?.label, 'Antigravity');
        expect(KernelRegistry.find('codex')?.label, 'Codex');

        // DiscoveredPlugin.sourceDir records the winning directory.
        final discoveredClaude = runtime.discoveredPlugins.firstWhere(
          (d) => d.id == 'claude-code',
        );
        expect(discoveredClaude.sourceDir, p.normalize(p.absolute(userDir.path)));
        final discoveredCodex = runtime.discoveredPlugins.firstWhere(
          (d) => d.id == 'codex',
        );
        expect(discoveredCodex.sourceDir, p.normalize(p.absolute(bundledDir.path)));

        // Creating the overridden `claude-code` kernel invokes the user plugin.
        final kernel = claudeDesc.create(KernelContext(cwd: tempDir.path));
        addTearDown(kernel.dispose);
        expect(kernel, isA<PluginAgentKernel>());
        expect(kernel, isA<ReportsExternalSessionId>());
        final collected = <KernelEvent>[];
        final sub = kernel.events.listen(collected.add);
        addTearDown(sub.cancel);

        final done = _waitForEvent<TurnEnded>(kernel.events);
        kernel.send(const KernelTurn(id: 't-override', text: 'hello'));
        await done;
        expect(
          (kernel as ReportsExternalSessionId).externalSessionId,
          'ext-claude-code-2.0.0',
        );
        final deltas = collected.whereType<TextDelta>().map((e) => e.text).join();
        expect(deltas, '[User Claude Code Override:2.0.0] hello');

        await runtime.dispose();

        // Disabling `claude-code` hides BOTH the plugin and the built-in fallback.
        final settingsFile = File(p.join(tempDir.path, 'settings.json'));
        await settingsFile.writeAsString(
          jsonEncode({
            PluginRuntime.disabledSettingKey: ['claude-code'],
          }),
        );
        final settings = UserSettings(settingsFile.path);
        await settings.load();

        KernelRegistry.reset();
        final runtimeWithDisable = PluginRuntime(
          bundledPluginsDir: () => bundledDir.path,
          pluginsDir: () => userDir.path,
          stateDir: () => stateDir,
          hostScriptPath: hostScript,
          onModelBridgeChanged: (_) {},
        );
        addTearDown(runtimeWithDisable.dispose);

        await runtimeWithDisable.initialize(settings: settings);
        expect(KernelRegistry.find('claude-code'), isNull);
        expect(KernelRegistry.find('antigravity-acp'), isNotNull);
        expect(KernelRegistry.find('codex'), isNotNull);
        await runtimeWithDisable.dispose();

        // Disabling ALL plugins keeps the zero-Bun startup invariant.
        await settingsFile.writeAsString(
          jsonEncode({
            PluginRuntime.disabledSettingKey: [
              'claude-code',
              'antigravity-acp',
              'codex',
            ],
          }),
        );
        final allDisabledSettings = UserSettings(settingsFile.path);
        await allDisabledSettings.load();

        final bun = BunRuntime(
          environment: {BunRuntime.envVarName: '/nonexistent/bun-must-not-run'},
          searchStandardDirs: false,
          allowDownload: false,
        );
        KernelRegistry.reset();
        final zeroRuntime = PluginRuntime(
          bundledPluginsDir: () => bundledDir.path,
          pluginsDir: () => userDir.path,
          stateDir: () => stateDir,
          bunRuntime: bun,
          hostScriptPath: hostScript,
          onModelBridgeChanged: (_) {},
        );
        addTearDown(zeroRuntime.dispose);

        await zeroRuntime.initialize(settings: allDisabledSettings);
        expect(zeroRuntime.hasEnabledPlugins, isFalse);
        expect(zeroRuntime.isRunning, isFalse);
        expect(bun.hasResolved, isFalse);
        expect(KernelRegistry.find('claude-code'), isNull);
      },
    );
  });

  group('Location-transparent host.spawn & host.fs (Local & Simulated SSH Remote)', () {
    test(
      'runs identical kernel plugin transparently on local machine and simulated SSH RemoteServer with tempFiles cleanup, extended events, and reverse-forwarded ModelProxy',
      () async {
        if (Platform.isWindows) return;

        final tempDir = await Directory.systemTemp.createTemp(
          'bao_remote_env_e2e_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final pluginsDir = Directory(p.join(tempDir.path, 'plugins'))
          ..createSync();
        final localWorkDir = Directory(p.join(tempDir.path, 'local-work'))
          ..createSync();
        final remoteWorkDir = Directory(p.join(tempDir.path, 'remote-work'))
          ..createSync();
        final remoteServerData = Directory(p.join(tempDir.path, 'remote-data'))
          ..createSync();

        // Start a real local loopback HTTP server simulating ModelProxy.
        final receivedAuthHeaders = <String>[];
        final localProxyServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => localProxyServer.close(force: true));
        unawaited(
          localProxyServer.forEach((HttpRequest req) async {
            receivedAuthHeaders.add(
              req.headers.value(HttpHeaders.authorizationHeader) ?? '',
            );
            req.response
              ..statusCode = HttpStatus.ok
              ..write('proxy-ok:${req.uri.path}');
            await req.response.close();
          }),
        );

        // Start a real in-memory bao_remote RemoteServer + RemoteClient pair.
        final clientToServer = StreamController<String>();
        final serverToClient = StreamController<String>();
        final clientPeer = RpcPeer(serverToClient.stream, clientToServer.add);
        final serverPeer = RpcPeer(clientToServer.stream, serverToClient.add);
        final remoteServer = RemoteServer(
          serverPeer,
          dataDir: remoteServerData.path,
        );
        final remoteClient = RemoteClient(clientPeer);
        await remoteClient.initialize();
        addTearDown(() async {
          await remoteServer.shutdown();
          clientPeer.close();
          await clientToServer.close();
          await serverToClient.close();
        });

        // Resolve local Bun binary so the spawned child can make a portable HTTP
        // request to the (possibly reverse-forwarded) proxyUrl.
        final bunExe = (await BunRuntime().resolve()).executablePath;

        // Install a zero-privilege test kernel plugin that uses ONLY host.*
        // primitives (zero Bun.spawn / node:fs).
        final probeDir = Directory(p.join(pluginsDir.path, 'transparent-agent'))
          ..createSync();
        await File(p.join(probeDir.path, 'plugin.json')).writeAsString(
          jsonEncode({
            'id': 'transparent-agent',
            'name': 'Transparent Agent',
            'version': '1.0.0',
            'main': 'index.ts',
            'contributes': {
              'kernels': ['transparent-agent'],
            },
          }),
        );
        await File(p.join(probeDir.path, 'index.ts')).writeAsString('''
import type { KernelEvent, PluginContext } from '@baocode/api';

const BUN_EXE = ${jsonEncode(bunExe)};

export function activate(ctx: PluginContext): void {
  ctx.kernels.provide('transparent-agent', {
    label: 'Transparent Agent',
    capabilities: { supportsTools: true },
    createSession({ cwd, proxyUrl, proxyToken, host }) {
      return {
        async *send(): AsyncGenerator<KernelEvent> {
          yield { type: 'session_id', sessionId: host.platform.isRemote ? 'remote-sess-42' : 'local-sess-7' };

          // 1. Exercise host.which & host.fs across all 7 operations.
          const shPath = await host.which('sh');
          const sub = `\${cwd}/nested`;
          await host.fs.mkdir(sub, { recursive: true });
          const f = `\${sub}/probe.txt`;
          await host.fs.writeText(f, 'v1');
          await host.fs.writeText(f, 'v2-updated');
          const content = await host.fs.readText(f);
          const st = await host.fs.stat(f);
          const entries = await host.fs.listDir(sub);
          await host.fs.remove(sub, { recursive: true });
          const existsAfterRemove = await host.fs.exists(sub);

          // 2. Emit tool_start + tool_input_delta (partialJson + outputDelta)
          //    and plan_written (path + entries).
          yield { type: 'tool_start', toolCallId: 'cmd-1', name: 'Bash', input: {} };
          yield {
            type: 'tool_input_delta',
            toolCallId: 'cmd-1',
            partialJson: '{"command":"probe-proxy"}',
            title: 'Probe Proxy',
            outputDelta: 'streaming-line\\n',
          };

          // 3. Exercise host.spawn with 0600 tempFiles + \${tempFile:...} expansion
          //    + bidirectional stdin/stdout/stderr + hitting reverse-forwarded proxyUrl!
          const proc = await host.spawn(
            'sh',
            [
              '-c',
              'mode=\$(stat -f "%Lp" "\$1" 2>/dev/null || stat -c "%a" "\$1"); ' +
                'cfg=\$(cat "\$1"); ' +
                'read line; ' +
                'proxyRes=\$("\$BUN_BIN" "\$2"); ' +
                'printf "mode=%s|cfg=%s|in=%s|proxy=%s" "\$mode" "\$cfg" "\$line" "\$proxyRes"; ' +
                'printf "stderr-ok" >&2',
              '_',
              '\${tempFile:settings.json}',
              '\${tempFile:fetch_proxy.ts}',
            ],
            {
              cwd,
              env: {
                BUN_BIN: BUN_EXE,
                PROXY_URL: proxyUrl ?? '',
                PROXY_TOKEN: proxyToken ?? '',
              },
              tempFiles: {
                'settings.json': JSON.stringify({ secret: 'only-owner-can-read' }),
                'fetch_proxy.ts':
                  'const r = await fetch(process.env.PROXY_URL + "/v1/messages", { headers: { Authorization: "Bearer " + process.env.PROXY_TOKEN } }); process.stdout.write(await r.text());',
              },
            },
          );

          const tempPath = proc.tempFilePaths['settings.json'];
          await proc.write('hello-stdin\\n');
          await proc.closeStdin();

          let stdout = '';
          for await (const chunk of proc.stdout) stdout += chunk;
          let stderr = '';
          for await (const chunk of proc.stderr) stderr += chunk;
          const exitCode = await proc.exitCode;
          const tempStillExists = await host.fs.exists(tempPath);

          yield { type: 'tool_end', toolCallId: 'cmd-1', output: stdout };
          yield {
            type: 'plan_written',
            path: `\${cwd}/PLAN.md`,
            entries: [
              { id: 's1', content: 'Verify remote proxy', status: 'completed' },
            ],
          };
          yield {
            type: 'text',
            text: JSON.stringify({
              cwd,
              proxyUrl,
              platform: host.platform,
              shPath,
              content,
              statSize: st.size,
              entryNames: entries.map((e) => e.name),
              existsAfterRemove,
              stdout,
              stderr,
              exitCode,
              tempPath,
              tempStillExists,
            }),
          };
          yield { type: 'done' };
        },
      };
    },
  });
}
''');

        final runtime = PluginRuntime(
          pluginsDir: () => pluginsDir.path,
          stateDir: () => p.join(tempDir.path, 'state'),
          hostScriptPath: hostScript,
          onModelBridgeChanged: (_) {},
          proxyEndpoint: ([_]) async => (
            baseUrl: 'http://127.0.0.1:${localProxyServer.port}',
            token: 'remote-secret-token',
          ),
          executionEnvironmentResolver: (cwd) =>
              resolvePluginExecutionEnvironment(
                cwd,
                connectRemote: (hostId) async {
                  expect(hostId, 'devbox');
                  return remoteClient;
                },
                localBaseEnvironment: () async => Platform.environment,
                includeRemoteNetworkProxy: false,
              ),
        );
        addTearDown(runtime.dispose);

        await runtime.initialize();
        final desc = KernelRegistry.find('transparent-agent')!;

        // --- Run 1: Local execution ---
        final localKernel = desc.create(KernelContext(cwd: localWorkDir.path));
        addTearDown(localKernel.dispose);
        final localEvents = <KernelEvent>[];
        final localSub = localKernel.events.listen(localEvents.add);
        addTearDown(localSub.cancel);

        final localDone = _waitForEvent<TurnEnded>(localKernel.events);
        localKernel.send(const KernelTurn(id: 'local-1', text: 'go'));
        await localDone;

        expect(
          (localKernel as ReportsExternalSessionId).externalSessionId,
          'local-sess-7',
        );
        expect(localEvents.whereType<PlanWritten>().single.path,
            p.join(localWorkDir.path, 'PLAN.md'));
        expect(
          localEvents.whereType<TasksReported>().single.tasks.single.description,
          'Verify remote proxy',
        );
        // Tool input delta promoted Bash tool into a live TerminalItem.
        expect(
          localEvents
              .whereType<ItemUpserted>()
              .map((e) => e.item)
              .whereType<TerminalItem>()
              .any((t) => t.command == 'probe-proxy' && t.output.contains('streaming-line')),
          isTrue,
        );

        final localText = localEvents
            .whereType<TextDelta>()
            .map((e) => e.text)
            .join();
        final localPayload = jsonDecode(localText) as Map<String, Object?>;
        expect((localPayload['platform'] as Map)['isRemote'], isFalse);
        expect(localPayload['cwd'], localWorkDir.path);
        expect(
          localPayload['proxyUrl'],
          'http://127.0.0.1:${localProxyServer.port}',
        );
        expect(localPayload['content'], 'v2-updated');
        expect(localPayload['existsAfterRemove'], isFalse);
        expect(localPayload['exitCode'], 0);
        expect(localPayload['stderr'], 'stderr-ok');
        expect(localPayload['tempStillExists'], isFalse);
        expect(
          localPayload['stdout'],
          'mode=600|cfg={"secret":"only-owner-can-read"}|in=hello-stdin|proxy=proxy-ok:/v1/messages',
        );

        // --- Run 2: Simulated SSH Remote execution (`ssh://devbox/...`) ---
        final remoteKernel = desc.create(
          KernelContext(cwd: 'ssh://devbox${remoteWorkDir.path}'),
        );
        addTearDown(remoteKernel.dispose);
        final remoteEvents = <KernelEvent>[];
        final remoteSub = remoteKernel.events.listen(remoteEvents.add);
        addTearDown(remoteSub.cancel);

        final remoteDone = _waitForEvent<TurnEnded>(remoteKernel.events);
        remoteKernel.send(const KernelTurn(id: 'remote-1', text: 'go'));
        final remoteEnded = await remoteDone;
        expect(
          remoteEnded.interrupted,
          isFalse,
          reason:
              'Remote turn was interrupted; items=${remoteEvents.whereType<ItemUpserted>().map((e) => '${e.item.runtimeType}:${e.item is NoticeItem ? (e.item as NoticeItem).text : ''}').toList()}; trace=${runtime.host!.effectTrace.recent().map((t) => '${t.kind.name}:${t.target}:${t.status.name}:${t.error ?? ''}').toList()}',
        );

        expect(
          (remoteKernel as ReportsExternalSessionId).externalSessionId,
          'remote-sess-42',
        );

        final remoteErrors = remoteEvents
            .whereType<ItemUpserted>()
            .map((e) => e.item)
            .whereType<NoticeItem>()
            .map((n) => n.text)
            .toList();
        expect(remoteErrors, isEmpty);

        final remoteText = remoteEvents
            .whereType<TextDelta>()
            .map((e) => e.text)
            .join();
        final remotePayload = jsonDecode(remoteText) as Map<String, Object?>;
        final remotePlatform = remotePayload['platform'] as Map;
        expect(remotePlatform['isRemote'], isTrue);
        expect(remotePlatform['hostId'], 'devbox');
        // Native remote path stripped of `ssh://devbox`.
        expect(remotePayload['cwd'], remoteWorkDir.path);
        // Reverse-forwarded onto a distinct remote loopback port!
        final forwardedProxyUrl = remotePayload['proxyUrl'] as String;
        expect(forwardedProxyUrl, startsWith('http://127.0.0.1:'));
        expect(
          forwardedProxyUrl,
          isNot('http://127.0.0.1:${localProxyServer.port}'),
        );
        expect(remotePayload['shPath'], isNotNull);
        expect(remotePayload['content'], 'v2-updated');
        expect(remotePayload['statSize'], 'v2-updated'.length);
        expect(remotePayload['entryNames'], ['probe.txt']);
        expect(remotePayload['existsAfterRemove'], isFalse);
        expect(remotePayload['exitCode'], 0);
        expect(remotePayload['stderr'], 'stderr-ok');
        // Remote 0600 tempFile created, read, and automatically destroyed on exit!
        expect(remotePayload['tempStillExists'], isFalse);
        expect(
          File(remotePayload['tempPath'] as String).existsSync(),
          isFalse,
        );
        expect(
          remotePayload['stdout'],
          'mode=600|cfg={"secret":"only-owner-can-read"}|in=hello-stdin|proxy=proxy-ok:/v1/messages',
        );
        // Both local and SSH-tunneled requests authenticated cleanly to local ModelProxy.
        expect(receivedAuthHeaders, [
          'Bearer remote-secret-token',
          'Bearer remote-secret-token',
        ]);
      },
    );
  });
}
