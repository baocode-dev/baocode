import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_environment.dart';
import 'package:baocode/kernel/claude_code/dart_core_transport_io.dart';
import 'package:baocode/kernel/claude_code/process_transport_io.dart';
import 'package:baocode/kernel/plugins/plugin_channel.dart';
import 'package:baocode/kernel/plugins/plugin_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_process.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/kernel/prompt_suggestions.dart';
import 'package:baocode/platform/child_process_registry.dart';
import 'package:baocode/scheduler/builtin_scheduler.dart';
import 'package:baocode/scheduler/builtin_scheduler_io.dart';
import 'package:baocode/scheduler/schedule_reminder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../kernel_test.dart' show FakeCli;

/// In-memory [PluginTransportChannel] backing a real [PluginProcess] +
/// [PluginKernel] to verify `<system-reminder>` forwarding over JSON-RPC.
class _RecordingPluginChannel implements PluginTransportChannel {
  final StreamController<String> _stdout = StreamController<String>();
  final StreamController<String> _stderr = StreamController<String>();
  final Completer<int> _exit = Completer<int>();
  final List<Map<String, Object?>> sentTurns = [];

  @override
  Stream<String> get stdoutLines => _stdout.stream;

  @override
  Stream<String> get stderrLines => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void writeLine(String line) {
    final decoded = jsonDecode(line);
    if (decoded is! Map) return;
    final id = decoded['id'];
    final method = decoded['method'];
    final params = decoded['params'];
    if (method == 'initialize') {
      _stdout.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'protocolVersion': 2, 'capabilities': const <String>[]},
        }),
      );
    } else if (method == 'session/create') {
      _stdout.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'sessionId': 'plugin-sess-1',
            'state': {
              'health': {'status': 'ready'},
            },
          },
        }),
      );
    } else if (method == 'session/send' && params is Map) {
      final turn = params['turn'];
      if (turn is Map) {
        sentTurns.add(turn.cast<String, Object?>());
      }
      _stdout.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'ok': true},
        }),
      );
    } else if (id != null) {
      _stdout.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'ok': true},
        }),
      );
    }
  }

  @override
  Future<void> close() async {
    if (!_exit.isCompleted) _exit.complete(0);
    await _stdout.close();
    await _stderr.close();
  }
}

void main() {
  late HttpOverrides? savedOverrides;
  late Directory tempDir;

  setUp(() {
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    PromptSuggestions.current = () => false;
    tempDir = Directory.systemTemp.createTempSync('baocode-sched-prompt-');
  });

  tearDown(() async {
    await BuiltinScheduler.stopCurrent();
    PromptSuggestions.current = () => true;
    ClaudeEnvironment.use(null);
    HttpOverrides.global = savedOverrides;
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  List<String> claudeTextBlocks(FakeCli cli, int index) {
    final content = (cli.users[index]['message']! as Map)['content']! as List;
    return [
      for (final block in content)
        if ((block as Map)['text'] case final String text) text,
    ];
  }

  void assertSchedulerReminderValid(
    String note, {
    required String secretToken,
  }) {
    expect(note, startsWith('<system-reminder>'));
    expect(note, endsWith('</system-reminder>'));
    expect(note, contains('baocode-schedule'));
    expect(note, contains('baocode-schedule create'));
    expect(note, contains('baocode-schedule list'));
    expect(note, contains('baocode-schedule --help'));
    // Explicitly forbids built-in/plugin/OS scheduling tools.
    expect(note, contains('NEVER use'));
    expect(note, contains('CronCreate'));
    expect(note, contains('CronDelete'));
    expect(note, contains('ScheduleWakeup'));
    expect(note, contains('schedule'));
    expect(note, contains('/loop'));
    expect(note, contains('sleep'));
    expect(note, contains('crontab'));
    // Never leaks the Bearer token into prompts.
    expect(note, isNot(contains(secretToken)));
  }

  test('injects scheduler reminder once on local Claude Code & PluginKernel sessions without leaking token', () async {
    final scheduler = await IoBuiltinScheduler.start(dataDir: tempDir.path);
    final token = scheduler.server.token;

    // 1. Claude Code kernel session.
    final cli = FakeCli();
    late final KernelDescriptor claudeDesc;
    claudeDesc = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) =>
          ClaudeCodeKernel(claudeDesc, context, start: (_) async => cli),
    );
    final claudeSession = ChatSession(
      kernel: claudeDesc,
      kernels: [claudeDesc],
      historyCount: 0,
      kernelContext: KernelContext(cwd: tempDir.path),
    );
    addTearDown(claudeSession.dispose);

    claudeSession.send(const ComposerMessage(text: 'first turn'));
    await pumpEventQueue();
    final firstBlocks = claudeTextBlocks(cli, 0);
    final reminder = firstBlocks.singleWhere(
      (b) => b.contains('baocode-schedule'),
    );
    assertSchedulerReminderValid(reminder, secretToken: token);

    cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
    await pumpEventQueue();

    // Second turn on the same kernel does NOT repeat the reminder.
    claudeSession.send(const ComposerMessage(text: 'second turn'));
    await pumpEventQueue();
    final secondBlocks = claudeTextBlocks(cli, 1);
    expect(secondBlocks.where((b) => b.contains('baocode-schedule')), isEmpty);

    // 2. Real PluginKernel + PluginProcess session (Codex / Antigravity /
    //    WorkBuddy / ACP / custom plugins).
    final channel = _RecordingPluginChannel();
    final pluginProcess = PluginProcess(
      pluginId: 'codex',
      pluginDir: tempDir.path,
      entryPath: 'index.js',
      pluginDataDir: p.join(tempDir.path, 'plugin-data'),
      logsDir: p.join(tempDir.path, 'logs'),
      channelFactory: (_) async => channel,
    );
    addTearDown(pluginProcess.stop);

    late final KernelDescriptor pluginDesc;
    pluginDesc = KernelDescriptor(
      id: 'codex',
      label: 'Codex',
      icon: Icons.extension_rounded,
      description: '',
      create: (context) => PluginKernel(
        descriptor: pluginDesc,
        context: context,
        process: pluginProcess,
      ),
    );
    final pluginSession = ChatSession(
      kernel: pluginDesc,
      kernels: [pluginDesc],
      historyCount: 0,
      kernelContext: KernelContext(cwd: tempDir.path),
    );
    addTearDown(pluginSession.dispose);

    pluginSession.send(const ComposerMessage(text: 'schedule a task'));
    for (var i = 0; i < 40 && channel.sentTurns.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(channel.sentTurns, hasLength(1));
    final notes = (channel.sentTurns.single['notes'] as List? ?? const [])
        .cast<String>();
    final pluginReminder = notes.singleWhere(
      (n) => n.contains('baocode-schedule'),
    );
    assertSchedulerReminderValid(pluginReminder, secretToken: token);

    // 3. Remote SSH session MUST NOT receive desktop loopback reminder.
    final remoteCli = FakeCli();
    late final KernelDescriptor remoteDesc;
    remoteDesc = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) =>
          ClaudeCodeKernel(remoteDesc, context, start: (_) async => remoteCli),
    );
    final remoteSession = ChatSession(
      kernel: remoteDesc,
      kernels: [remoteDesc],
      historyCount: 0,
      kernelContext: const KernelContext(cwd: 'ssh://devbox/home/user/repo'),
    );
    addTearDown(remoteSession.dispose);

    remoteSession.send(const ComposerMessage(text: 'hello remote'));
    await pumpEventQueue();
    expect(
      claudeTextBlocks(
        remoteCli,
        0,
      ).where((b) => b.contains('baocode-schedule')),
      isEmpty,
    );
  });

  test(
    'does not inject reminder when built-in scheduler is not running',
    () async {
      expect(BuiltinScheduler.isAvailable, isFalse);
      final cli = FakeCli();
      late final KernelDescriptor desc;
      desc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) =>
            ClaudeCodeKernel(desc, context, start: (_) async => cli),
      );
      final session = ChatSession(
        kernel: desc,
        kernels: [desc],
        historyCount: 0,
        kernelContext: KernelContext(cwd: tempDir.path),
      );
      addTearDown(session.dispose);

      session.send(const ComposerMessage(text: 'plain message'));
      await pumpEventQueue();
      expect(claudeTextBlocks(cli, 0), ['plain message']);
      expect(ScheduleReminder.note, contains('baocode-schedule'));
    },
  );

  test('builds POSIX & Windows env overlays and injects into DartCoreTransport', () async {
    final posix = BuiltinScheduler.buildOverlay(
      binDir: '/app/data/bin',
      url: 'http://127.0.0.1:43210',
      token: 'tok123',
      sessionId: 'sess-42',
      baseEnvironment: const {
        'PATH': '/usr/bin:/app/data/bin:/bin',
        'NO_PROXY': 'corp.internal',
      },
      isWindows: false,
    );
    expect(posix['PATH'], '/app/data/bin:/usr/bin:/bin');
    expect(posix[ScheduleEnvironmentVariables.url], 'http://127.0.0.1:43210');
    expect(posix[ScheduleEnvironmentVariables.token], 'tok123');
    expect(posix[ScheduleEnvironmentVariables.sessionId], 'sess-42');
    expect(posix['NO_PROXY'], contains('127.0.0.1'));
    expect(posix['NO_PROXY'], contains('localhost'));
    expect(posix['NO_PROXY'], contains('corp.internal'));
    expect(posix['no_proxy'], posix['NO_PROXY']);

    final win = BuiltinScheduler.buildOverlay(
      binDir: r'C:\Users\Me\AppData\Roaming\baocode\bin',
      url: 'http://127.0.0.1:43210',
      token: 'tok123',
      baseEnvironment: const {
        'Path': r'C:\Windows\System32;c:\users\me\appdata\roaming\baocode\bin\',
      },
      isWindows: true,
    );
    expect(win.containsKey('Path'), isTrue);
    expect(win.containsKey('PATH'), isFalse);
    expect(
      win['Path'],
      r'C:\Users\Me\AppData\Roaming\baocode\bin;C:\Windows\System32',
    );
    expect(win.containsKey(ScheduleEnvironmentVariables.sessionId), isFalse);

    // Verify DartCoreTransport.engineOptions receives full overlay + sessionId.
    final scheduler = await IoBuiltinScheduler.start(dataDir: tempDir.path);
    ClaudeEnvironment.use({
      'HOME': tempDir.path,
      'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
    });

    final freshOpts = await DartCoreTransport.engineOptions(
      ClaudeLaunch(cwd: tempDir.path),
    );
    expect(freshOpts.sessionId, isNotNull);
    expect(
      freshOpts.environment[ScheduleEnvironmentVariables.url],
      scheduler.baseUrl,
    );
    expect(
      freshOpts.environment[ScheduleEnvironmentVariables.token],
      scheduler.server.token,
    );
    expect(
      freshOpts.environment[ScheduleEnvironmentVariables.sessionId],
      freshOpts.sessionId,
    );
    final pathKey = Platform.isWindows
        ? freshOpts.environment.keys.firstWhere(
            (k) => k.toUpperCase() == 'PATH',
          )
        : 'PATH';
    expect(
      freshOpts.environment[pathKey],
      startsWith(p.join(tempDir.path, 'bin')),
    );

    final resumedOpts = await DartCoreTransport.engineOptions(
      ClaudeLaunch(cwd: tempDir.path, resume: 'existing-sess-99'),
    );
    expect(resumedOpts.resume, 'existing-sess-99');
    expect(resumedOpts.sessionId, isNull);
    expect(
      resumedOpts.environment[ScheduleEnvironmentVariables.sessionId],
      'existing-sess-99',
    );

    // Verify IoBuiltinScheduler preserves parent PATH when baseEnvironment omits PATH.
    final fallbackOverlay = scheduler.buildEnvironmentOverlay(
      baseEnvironment: const {},
      sessionId: 'sess-fallback',
    );
    final overlayPathKey = Platform.isWindows
        ? fallbackOverlay.keys.firstWhere((k) => k.toUpperCase() == 'PATH')
        : 'PATH';
    final parentPath = Platform.isWindows
        ? Platform.environment.entries
              .where((e) => e.key.toUpperCase() == 'PATH')
              .firstOrNull
              ?.value
        : Platform.environment['PATH'];
    expect(
      fallbackOverlay[overlayPathKey],
      startsWith(p.join(tempDir.path, 'bin')),
    );
    if (parentPath != null && parentPath.isNotEmpty) {
      expect(
        fallbackOverlay[overlayPathKey]!.length,
        greaterThan(p.join(tempDir.path, 'bin').length),
      );
    }

    // Verify ProcessTransport.prepareScheduleLaunch pre-allocates --session-id
    // for fresh Claude Code CLI sessions when scheduler is available, and keeps
    // --resume untouched for resumed sessions.
    final freshCli = ProcessTransport.prepareScheduleLaunch(
      ClaudeLaunch(cwd: tempDir.path),
      schedulerAvailable: true,
      generateUuid: () => '11111111-2222-4333-8444-555555555555',
    );
    expect(freshCli.sessionId, '11111111-2222-4333-8444-555555555555');
    expect(
      freshCli.launch.arguments,
      containsAllInOrder([
        '--session-id',
        '11111111-2222-4333-8444-555555555555',
      ]),
    );
    expect(freshCli.launch.arguments, isNot(contains('--resume')));

    final resumedCli = ProcessTransport.prepareScheduleLaunch(
      ClaudeLaunch(cwd: tempDir.path, resume: 'existing-cli-sess'),
      schedulerAvailable: true,
    );
    expect(resumedCli.sessionId, 'existing-cli-sess');
    expect(
      resumedCli.launch.arguments,
      containsAllInOrder(['--resume', 'existing-cli-sess']),
    );
    expect(resumedCli.launch.arguments, isNot(contains('--session-id')));

    final disabledCli = ProcessTransport.prepareScheduleLaunch(
      ClaudeLaunch(cwd: tempDir.path),
      schedulerAvailable: false,
    );
    expect(disabledCli.sessionId, isNull);
    expect(disabledCli.launch.arguments, isNot(contains('--session-id')));
  });

  test('real PluginProcess inherits PATH + scheduler env and runs baocode-schedule CLI end-to-end', () async {
    final bun = _findLocalBun();
    final repoRoot = Directory.current.path;
    final runnerPath = p.join(repoRoot, 'kernels', 'host', 'src', 'runner.ts');
    final sdkPath = p.join(repoRoot, 'kernels', 'sdk', 'src', 'index.ts');
    final acpPath = p.join(repoRoot, 'kernels', 'acp', 'src', 'index.ts');
    if (bun == null || !File(runnerPath).existsSync()) return;

    final scheduler = await IoBuiltinScheduler.start(dataDir: tempDir.path);
    final pluginDir = Directory(p.join(tempDir.path, 'sched-plugin'))
      ..createSync(recursive: true);
    File(p.join(pluginDir.path, 'index.js')).writeAsStringSync(r'''
export default {
  id: 'sched-plugin',
  createSession(ctx) {
    return {
      async send(turn) {
        const res = Bun.spawnSync(
          ['baocode-schedule', 'create', '--in', '20m', '--name', 'From Plugin', '--prompt', 'Ping from plugin', '--json'],
          {
            cwd: ctx.cwd || process.cwd(),
            env: { ...process.env, BAOCODE_SESSION_ID: ctx.sessionId || ctx.instanceId },
          },
        );
        const out = res.stdout.toString();
        const err = res.stderr.toString();
        ctx.emit.itemCompleted('r1', { type: 'assistantText', text: `exit=${res.exitCode}|${out}|${err}` });
        ctx.emit.turnEnded(turn.id);
      },
    };
  },
};
''');

    final registry = ChildProcessRegistry(
      file: File(p.join(tempDir.path, 'plugin-proc-reg.json')),
    );
    final proc = PluginProcess(
      pluginId: 'sched-plugin',
      pluginDir: pluginDir.path,
      entryPath: 'index.js',
      resolveBun: () async => bun,
      resolveRuntime: () async => KernelHostRuntimePaths(
        directory: p.join(repoRoot, 'kernels'),
        version: 'test',
        runnerPath: runnerPath,
        sdkPath: sdkPath,
        acpPath: acpPath,
      ),
      pluginDataDir: p.join(tempDir.path, 'plugin-data'),
      logsDir: p.join(tempDir.path, 'logs'),
      dataDir: tempDir.path,
      readEnvironment: () async => Platform.environment,
      readProxyEnvironment: () async => const {},
      processRegistry: registry,
    );
    addTearDown(proc.stop);

    late final KernelDescriptor desc;
    desc = KernelDescriptor(
      id: 'sched-plugin',
      label: 'Sched Plugin',
      icon: Icons.extension_rounded,
      description: '',
      create: (ctx) =>
          PluginKernel(descriptor: desc, context: ctx, process: proc),
    );
    final session = ChatSession(
      kernel: desc,
      kernels: [desc],
      historyCount: 0,
      kernelContext: KernelContext(cwd: tempDir.path),
    );
    addTearDown(session.dispose);

    session.send(const ComposerMessage(text: 'create schedule'));
    for (var i = 0; i < 100 && scheduler.service.tasks.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(scheduler.service.tasks, hasLength(1));
    final created = scheduler.service.tasks.single;
    expect(created.name, 'From Plugin');
    expect(created.prompt, 'Ping from plugin');
    expect(created.sessionId, isNotNull);
    expect(created.sessionId, isNotEmpty);
  });
}

String? _findLocalBun() {
  final candidates = [
    ?Platform.environment['BUN'],
    for (final dir in (Platform.environment['PATH'] ?? '').split(
      Platform.isWindows ? ';' : ':',
    ))
      if (dir.isNotEmpty) p.join(dir, Platform.isWindows ? 'bun.exe' : 'bun'),
    '/opt/homebrew/bin/bun',
    '/usr/local/bin/bun',
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}
