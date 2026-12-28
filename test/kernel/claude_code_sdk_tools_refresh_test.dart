import 'dart:async';

import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:flutter_test/flutter_test.dart';

class _SdkFakeTransport implements ClaudeCodeTransport {
  _SdkFakeTransport({this.onInitialize});

  final Future<void> Function()? onInitialize;
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final Completer<void> _exited = Completer<void>();
  final List<Map<String, Object?>> written = [];
  bool closed = false;
  List<String> offeredToolsAtInit = const [];

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<void> get exited => _exited.future;

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    if (message['type'] != 'control_request') return;
    final id = message['request_id'];
    final request = (message['request'] as Map).cast<String, Object?>();
    final subtype = request['subtype'];
    if (subtype == 'initialize') {
      offeredToolsAtInit = ClaudeSdkTools.offeredToolNamesFor('/p').toList()
        ..sort();
      unawaited(
        (onInitialize?.call() ?? Future<void>.value()).then((_) {
          if (closed) return;
          _out.add({
            'type': 'control_response',
            'response': {
              'subtype': 'success',
              'request_id': id,
              'response': <String, Object?>{
                'commands': const <Object?>[],
                'models': const <Object?>[],
              },
            },
          });
        }),
      );
      return;
    }
    if (!closed) {
      _out.add({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': id,
          'response': <String, Object?>{},
        },
      });
    }
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    if (!_exited.isCompleted) _exited.complete();
    unawaited(_out.close());
  }

  void push(Map<String, Object?> message) => _out.add(message);

  List<Map<String, Object?>> get users => [
    for (final message in written)
      if (message['type'] == 'user') message,
  ];
}

void main() {
  const alwaysTool = 'base_tool';
  const sessionTool = 'session_new';

  tearDown(() {
    ClaudeSdkTools.gate = null;
    ClaudeSdkTools.unregister(alwaysTool);
    ClaudeSdkTools.unregister(sessionTool);
  });

  void registerTools({required bool Function(String cwd) offersSessionTool}) {
    ClaudeSdkTools.register(
      ClaudeSdkTool(
        name: alwaysTool,
        description: 'Base tool.',
        inputSchema: const {'type': 'object'},
        run: (input, call) async => 'ok',
      ),
    );
    ClaudeSdkTools.register(
      ClaudeSdkTool(
        name: sessionTool,
        description: 'Starts a worker session.',
        inputSchema: const {'type': 'object'},
        offeredIn: offersSessionTool,
        run: (input, call) async => 'ok',
      ),
    );
  }

  test('restarts idle pre-launched kernel on send when offered SDK tools drift and preserves session resume', () async {
    var sessionToolsEnabled = false;
    registerTools(offersSessionTool: (_) => sessionToolsEnabled);

    final launches = <ClaudeLaunch>[];
    final transports = <_SdkFakeTransport>[];
    final kernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      const KernelContext(cwd: '/p'),
      start: (launch) async {
        launches.add(launch);
        final transport = _SdkFakeTransport();
        transports.add(transport);
        return transport;
      },
      providers: ModelProviders.memory(),
    );
    addTearDown(kernel.dispose);

    // Simulate chat.sessionTools=false: prepare pre-launches without session_new.
    kernel.prepare();
    await pumpEventQueue();
    expect(launches, hasLength(1));
    expect(launches.single.sdkServers, [ClaudeSdkTools.server]);
    expect(transports.single.offeredToolsAtInit, [alwaysTool]);

    // Complete a turn so a session id exists for resume verification.
    transports[0].push({
      'type': 'system',
      'subtype': 'init',
      'session_id': 'sess-123',
    });
    await pumpEventQueue();
    expect(kernel.sessionId, 'sess-123');

    // Simulate entering Orchestrator mode while idle (no restart yet).
    sessionToolsEnabled = true;
    await pumpEventQueue();
    expect(launches, hasLength(1));
    expect(transports[0].closed, isFalse);

    // Sending restarts cleanly with the new SDK tool set and resumes sess-123.
    kernel.send(const KernelTurn(id: 't1', text: 'start orchestrating'));
    await pumpEventQueue();
    expect(transports[0].closed, isTrue);
    expect(launches, hasLength(2));
    expect(launches[1].resume, 'sess-123');
    expect(launches[1].sdkServers, [ClaudeSdkTools.server]);
    expect(transports[1].offeredToolsAtInit, [alwaysTool, sessionTool]);
    expect(transports[1].users, hasLength(1));

    // Complete turn 1 and simulate exiting Orchestrator mode: next send
    // restarts again without session_new.
    transports[1].push({
      'type': 'result',
      'subtype': 'success',
      'session_id': 'sess-123',
    });
    await pumpEventQueue();
    sessionToolsEnabled = false;
    kernel.send(const KernelTurn(id: 't2', text: 'back to single agent'));
    await pumpEventQueue();
    expect(transports[1].closed, isTrue);
    expect(launches, hasLength(3));
    expect(launches[2].resume, 'sess-123');
    expect(transports[2].offeredToolsAtInit, [alwaysTool]);
    expect(transports[2].users, hasLength(1));
  });

  test('restarts during launch when offered SDK tools change while initialize is in flight', () async {
    var sessionToolsEnabled = false;
    registerTools(offersSessionTool: (_) => sessionToolsEnabled);

    final launches = <ClaudeLaunch>[];
    final transports = <_SdkFakeTransport>[];
    final kernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      const KernelContext(cwd: '/p'),
      start: (launch) async {
        final index = launches.length;
        launches.add(launch);
        final transport = _SdkFakeTransport(
          onInitialize: index == 0
              ? () async {
                  // Simulate entering Orchestrator mode mid-initialize.
                  sessionToolsEnabled = true;
                }
              : null,
        );
        transports.add(transport);
        return transport;
      },
      providers: ModelProviders.memory(),
    );
    addTearDown(kernel.dispose);

    kernel.prepare();
    await pumpEventQueue();

    expect(launches, hasLength(2));
    expect(transports[0].closed, isTrue);
    expect(transports[0].offeredToolsAtInit, [alwaysTool]);
    expect(transports[1].closed, isFalse);
    expect(transports[1].offeredToolsAtInit, [alwaysTool, sessionTool]);
  });

  test('does not restart when offered SDK tools are unchanged (e.g. chat.sessionTools=true)', () async {
    registerTools(offersSessionTool: (_) => true);

    final launches = <ClaudeLaunch>[];
    final transports = <_SdkFakeTransport>[];
    final kernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      const KernelContext(cwd: '/p'),
      start: (launch) async {
        launches.add(launch);
        final transport = _SdkFakeTransport();
        transports.add(transport);
        return transport;
      },
      providers: ModelProviders.memory(),
    );
    addTearDown(kernel.dispose);

    kernel.prepare();
    await pumpEventQueue();
    expect(launches, hasLength(1));
    expect(transports.single.offeredToolsAtInit, [alwaysTool, sessionTool]);

    kernel.send(const KernelTurn(id: 't1', text: 'hello'));
    await pumpEventQueue();
    expect(launches, hasLength(1));
    expect(transports.single.closed, isFalse);
    expect(transports.single.users, hasLength(1));
  });

  test('restarts when SDK tool set drops to empty (server removed) and bounds flapping launch retries', () async {
    var generation = 0;
    ClaudeSdkTools.register(
      ClaudeSdkTool(
        name: alwaysTool,
        description: 'Flapping tool.',
        inputSchema: const {'type': 'object'},
        offeredIn: (_) => generation.isEven,
        run: (input, call) async => 'ok',
      ),
    );

    final launches = <ClaudeLaunch>[];
    final transports = <_SdkFakeTransport>[];
    final kernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      const KernelContext(cwd: '/p'),
      start: (launch) async {
        launches.add(launch);
        final transport = _SdkFakeTransport(
          onInitialize: () async {
            // Flip on every initialize to verify retry bound prevents loop.
            generation += 1;
          },
        );
        transports.add(transport);
        return transport;
      },
      providers: ModelProviders.memory(),
    );
    addTearDown(kernel.dispose);

    kernel.prepare();
    await pumpEventQueue();

    // 1 initial launch + 2 bounded retries = 3 total attempts.
    expect(launches, hasLength(3));
    expect(launches[0].sdkServers, [ClaudeSdkTools.server]);
    expect(launches[1].sdkServers, isEmpty);
    expect(launches[2].sdkServers, [ClaudeSdkTools.server]);
    expect(transports[0].closed, isTrue);
    expect(transports[1].closed, isTrue);
    expect(transports[2].closed, isFalse);
    expect(kernel.health.status, KernelHealthStatus.ready);
  });
}
