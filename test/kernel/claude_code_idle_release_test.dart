import 'dart:async';

import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/platform/memory_pressure.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeTransport implements ClaudeCodeTransport {
  final _controller = StreamController<Map<String, Object?>>.broadcast();
  final _exited = Completer<void>();
  bool closed = false;

  @override
  Stream<Map<String, Object?>> get messages => _controller.stream;

  @override
  Future<void> get exited => _exited.future;

  void emit(Map<String, Object?> message) {
    if (!_controller.isClosed) _controller.add(message);
  }

  @override
  void write(Map<String, Object?> message) {
    if (message case {
      'type': 'control_request',
      'request_id': final String id,
      'request': {'subtype': 'initialize'},
    }) {
      scheduleMicrotask(() {
        emit({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': id,
            'response': {
              'commands': const <Object?>[],
              'models': const <Object?>[],
            },
          },
        });
      });
      return;
    }
    if (message case {
      'type': 'control_request',
      'request_id': final String id,
    }) {
      scheduleMicrotask(() {
        emit({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': id,
            'response': const <String, Object?>{},
          },
        });
      });
    }
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    if (!_exited.isCompleted) _exited.complete();
    unawaited(_controller.close());
  }
}

void main() {
  test(
    'ClaudeCodeKernel auto-releases after idleReleaseTimeout while '
    'sparing scheduled jobs and clearing stale flags without a process',
    () async {
      final prevTimeout = ClaudeCodeKernel.idleReleaseTimeout;
      ClaudeCodeKernel.idleReleaseTimeout = const Duration(milliseconds: 60);
      addTearDown(() => ClaudeCodeKernel.idleReleaseTimeout = prevTimeout);

      final transports = <_FakeTransport>[];
      late KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt,
        description: '',
        create: (ctx) => ClaudeCodeKernel(
          descriptor,
          ctx,
          start: (_) async {
            final t = _FakeTransport();
            transports.add(t);
            return t;
          },
        ),
      );

      final kernel = descriptor.create(
        const KernelContext(cwd: '/repo'),
      ) as ClaudeCodeKernel;
      addTearDown(kernel.dispose);

      // 1. Starts and stays idle -> auto-releases after idleReleaseTimeout.
      kernel.prepare();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transports, hasLength(1));
      expect(kernel.health.status, KernelHealthStatus.ready);
      expect(transports.single.closed, isFalse);

      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(transports.single.closed, isTrue);
      expect(kernel.health.status, KernelHealthStatus.idle);

      // 2. Scheduled CronCreate job prevents automatic idle release (#994).
      kernel.prepare();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transports, hasLength(2));
      final second = transports.last;
      second.emit({
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': 'msg-cron',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'call-cron',
              'name': 'CronCreate',
              'input': {'cron': '*/5 * * * *'},
            },
          ],
        },
      });
      second.emit({
        'type': 'user',
        'parent_tool_use_id': null,
        'tool_use_result': {'id': 'job-1'},
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'call-cron',
              'content': 'scheduled',
            },
          ],
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(second.closed, isFalse);

      // Deleting the cron job clears the deferral and lets idle release fire.
      second.emit({
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': 'msg-cron-del',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'call-cron-del',
              'name': 'CronDelete',
              'input': {'id': 'job-1'},
            },
          ],
        },
      });
      second.emit({
        'type': 'user',
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'call-cron-del',
              'content': 'deleted',
            },
          ],
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(second.closed, isTrue);
      expect(kernel.health.status, KernelHealthStatus.idle);

      // 3. Calling release() with no live process clears stale state cleanly.
      kernel.release();
      expect(kernel.health.status, KernelHealthStatus.idle);
    },
  );

  test('ClaudeCodeKernel.prepare while already running keeps the idle timer '
      'armed and skips release while permission approval is pending', () async {
    final prevTimeout = ClaudeCodeKernel.idleReleaseTimeout;
    ClaudeCodeKernel.idleReleaseTimeout = const Duration(milliseconds: 120);
    addTearDown(() => ClaudeCodeKernel.idleReleaseTimeout = prevTimeout);

    final transports = <_FakeTransport>[];
    late KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.bolt,
      description: '',
      create: (ctx) => ClaudeCodeKernel(
        descriptor,
        ctx,
        start: (_) async {
          final t = _FakeTransport();
          transports.add(t);
          return t;
        },
      ),
    );

    final kernel = descriptor.create(
      const KernelContext(cwd: '/repo'),
    ) as ClaudeCodeKernel;
    addTearDown(kernel.dispose);

    kernel.prepare();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(kernel.health.status, KernelHealthStatus.ready);
    final t1 = transports.single;

    // Repeated prepare() while already running must NOT kill the idle timer.
    await Future<void>.delayed(const Duration(milliseconds: 60));
    kernel.prepare();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(t1.closed, isTrue);
    expect(kernel.health.status, KernelHealthStatus.idle);

    // Pending permission approval prevents idle release until resolved.
    kernel.prepare();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final t2 = transports.last;
    t2.emit({
      'type': 'control_request',
      'request_id': 'perm-1',
      'request': {
        'subtype': 'can_use_tool',
        'tool_name': 'Bash',
        'input': {'command': 'ls'},
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(t2.closed, isFalse);

    t2.emit({'type': 'control_cancel_request', 'request_id': 'perm-1'});
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(t2.closed, isTrue);
    expect(kernel.health.status, KernelHealthStatus.idle);
  });

  test('MemoryPressureSnapshot thresholds detect commit exhaustion', () {
    const healthy = MemoryPressureSnapshot(
      totalCommitBytes: 40 << 30,
      availableCommitBytes: 12 << 30,
      totalPhysicalBytes: 32 << 30,
      availablePhysicalBytes: 10 << 30,
      memoryLoadPercent: 68,
    );
    expect(healthy.commitUsedRatio, closeTo(0.70, 0.001));
    expect(healthy.isUnderPressure(), isFalse);

    const highRatio = MemoryPressureSnapshot(
      totalCommitBytes: 40 << 30,
      availableCommitBytes: 6 << 30,
      totalPhysicalBytes: 32 << 30,
      availablePhysicalBytes: 8 << 30,
      memoryLoadPercent: 85,
    );
    expect(highRatio.commitUsedRatio, closeTo(0.85, 0.001));
    expect(highRatio.isUnderPressure(), isTrue);

    const lowAvail = MemoryPressureSnapshot(
      totalCommitBytes: 10 << 30,
      availableCommitBytes: (2 << 30) - 1,
      totalPhysicalBytes: 8 << 30,
      availablePhysicalBytes: 1 << 30,
      memoryLoadPercent: 80,
    );
    expect(lowAvail.isUnderPressure(), isTrue);
  });
}
