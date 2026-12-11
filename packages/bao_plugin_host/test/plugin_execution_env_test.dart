import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _DelayedSpawnEnv implements PluginExecutionEnvironment {
  _DelayedSpawnEnv(this._inner);

  final LocalExecutionEnvironment _inner;
  final Completer<void> spawnEntered = Completer<void>();
  final Completer<void> releaseSpawn = Completer<void>();
  final List<PluginHostProcess> spawnedProcesses = [];
  int spawnCalls = 0;

  @override
  PluginHostPlatform get platform => _inner.platform;

  @override
  String normalizePath(String path) => _inner.normalizePath(path);

  @override
  Future<String> resolveProxyUrl(String localProxyUrl) =>
      _inner.resolveProxyUrl(localProxyUrl);

  @override
  Future<String?> which(String executable) => _inner.which(executable);

  @override
  Future<PluginHostProcess> spawn(
    String executable,
    List<String> args, {
    PluginSpawnOptions options = const PluginSpawnOptions(),
  }) async {
    spawnCalls++;
    if (!spawnEntered.isCompleted) spawnEntered.complete();
    await releaseSpawn.future;
    final proc = await _inner.spawn(executable, args, options: options);
    spawnedProcesses.add(proc);
    return proc;
  }

  @override
  Future<String> readText(String path) => _inner.readText(path);

  @override
  Future<void> writeText(String path, String content) =>
      _inner.writeText(path, content);

  @override
  Future<bool> exists(String path) => _inner.exists(path);

  @override
  Future<List<PluginDirEntry>> listDir(String path) => _inner.listDir(path);

  @override
  Future<PluginFileStat> stat(String path) => _inner.stat(path);

  @override
  Future<void> mkdir(String path, {bool recursive = false}) =>
      _inner.mkdir(path, recursive: recursive);

  @override
  Future<void> remove(String path, {bool recursive = false}) =>
      _inner.remove(path, recursive: recursive);
}

String _hostScriptPath() {
  final cwd = Directory.current.path;
  final direct = p.join(cwd, 'sdk', 'host.ts');
  if (File(direct).existsSync()) return direct;
  return p.join(cwd, 'packages', 'bao_plugin_host', 'sdk', 'host.ts');
}

void main() {
  group('PluginTempFileHelper', () {
    test('accepts valid filenames and rejects path traversal / separators', () {
      PluginTempFileHelper.validateLogicalName('settings.json');
      PluginTempFileHelper.validateLogicalName('system_prompt-1.md');

      for (final bad in [
        '',
        '.',
        '..',
        '../escape.json',
        'a/b.json',
        r'a\b.json',
        'foo..bar',
        'bad space.json',
      ]) {
        expect(
          () => PluginTempFileHelper.validateLogicalName(bad),
          throwsA(
            isA<PluginHostException>().having(
              (e) => e.code,
              'code',
              'INVALID_TEMP_FILE',
            ),
          ),
          reason: 'Should reject "$bad"',
        );
      }
    });

    test('expands \${tempFile:<name>} placeholders in args and env', () {
      final paths = {
        'settings.json': '/tmp/p/settings.json',
        'prompt.md': '/tmp/p/prompt.md',
      };
      expect(
        PluginTempFileHelper.expandArgs([
          '--settings',
          r'${tempFile:settings.json}',
          r'--prompt=${tempFile:prompt.md}',
        ], paths),
        [
          '--settings',
          '/tmp/p/settings.json',
          '--prompt=/tmp/p/prompt.md',
        ],
      );
      expect(
        PluginTempFileHelper.expandEnv({'CFG': r'${tempFile:settings.json}'}, paths),
        {'CFG': '/tmp/p/settings.json'},
      );
      expect(
        () => PluginTempFileHelper.expandPlaceholders(
          r'${tempFile:undeclared.json}',
          paths,
        ),
        throwsA(
          isA<PluginHostException>().having(
            (e) => e.code,
            'code',
            'INVALID_TEMP_FILE',
          ),
        ),
      );
    });
  });

  group('LocalExecutionEnvironment', () {
    late Directory tempDir;
    late LocalExecutionEnvironment env;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('bao_local_env_test_');
      env = LocalExecutionEnvironment(
        defaultCwd: tempDir.path,
        tempBaseDir: tempDir.path,
      );
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('supports full fs lifecycle and maps ENOENT cleanly', () async {
      final subDir = p.join(tempDir.path, 'nested', 'dir');
      await env.mkdir(subDir, recursive: true);
      expect(await env.exists(subDir), isTrue);

      final filePath = p.join(subDir, 'hello.txt');
      await env.writeText(filePath, 'hello local fs');
      expect(await env.exists(filePath), isTrue);
      expect(await env.readText(filePath), 'hello local fs');

      final st = await env.stat(filePath);
      expect(st.exists, isTrue);
      expect(st.type, 'file');
      expect(st.size, 'hello local fs'.length);
      expect(st.mtimeMs, isNotNull);

      final entries = await env.listDir(subDir);
      expect(entries, hasLength(1));
      expect(entries.single.name, 'hello.txt');
      expect(entries.single.type, 'file');

      await env.remove(filePath);
      expect(await env.exists(filePath), isFalse);
      expect((await env.stat(filePath)).exists, isFalse);

      await expectLater(
        env.readText(filePath),
        throwsA(
          isA<PluginHostException>().having((e) => e.code, 'code', 'ENOENT'),
        ),
      );
    });

    test('which locates executables and returns null for missing ones', () async {
      final shPath = await env.which(Platform.isWindows ? 'cmd.exe' : 'sh');
      expect(shPath, isNotNull);
      expect(await env.which('definitely_nonexistent_binary_xyz_999'), isNull);
    });

    test(
      'spawn writes 0600 tempFiles, expands placeholders, bridges stdio, and cleans up on exit & failure',
      () async {
        if (Platform.isWindows) return;

        final proc = await env.spawn(
          'sh',
          [
            '-c',
            r'mode=$(stat -f "%Lp" "$1" 2>/dev/null || stat -c "%a" "$1"); '
                r'read line; '
                r'printf "file=%s|mode=%s|env=%s|in=%s\n" "$(cat "$1")" "$mode" "$SECRET_CFG" "$line"; '
                r'printf "err-line\n" >&2',
            '_',
            r'${tempFile:settings.json}',
          ],
          options: PluginSpawnOptions(
            cwd: tempDir.path,
            env: const {'SECRET_CFG': r'${tempFile:settings.json}'},
            tempFiles: const {'settings.json': '{"token":"top-secret"}'},
          ),
        );

        final tempPath = proc.tempFilePaths['settings.json'];
        expect(tempPath, isNotNull);
        expect(File(tempPath!).existsSync(), isTrue);

        final stdoutFuture = proc.stdout.join();
        final stderrFuture = proc.stderr.join();
        await proc.write('ping-stdin\n');
        await proc.closeStdin();

        final code = await proc.exitCode;
        expect(code, 0);
        // Temp file must already be removed by the time exitCode resolves.
        expect(File(tempPath).existsSync(), isFalse);
        expect(Directory(p.dirname(tempPath)).existsSync(), isFalse);

        final out = (await stdoutFuture).trim();
        expect(out, contains('file={"token":"top-secret"}'));
        expect(out, contains('mode=600'));
        expect(out, contains('env=$tempPath'));
        expect(out, contains('in=ping-stdin'));
        expect((await stderrFuture).trim(), 'err-line');

        // Spawn failure must also clean up tempFiles immediately.
        final beforeDirs = tempDir
            .listSync()
            .whereType<Directory>()
            .where((d) => p.basename(d.path).startsWith('baocode-pexec-'))
            .length;
        await expectLater(
          env.spawn(
            '/nonexistent/binary/that/cannot/start',
            const [r'${tempFile:secret.json}'],
            options: const PluginSpawnOptions(
              tempFiles: {'secret.json': 'cleanup-me'},
            ),
          ),
          throwsA(
            isA<PluginHostException>().having(
              (e) => e.code,
              'code',
              'PROCESS_START_FAILED',
            ),
          ),
        );
        final afterDirs = tempDir
            .listSync()
            .whereType<Directory>()
            .where((d) => p.basename(d.path).startsWith('baocode-pexec-'))
            .length;
        expect(afterDirs, beforeDirs);
      },
    );
  });

  group('Bun PluginHost <-> KernelHostEnv E2E', () {
    late Directory tempDir;
    late Directory pluginsDir;
    late Directory workDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('bao_env_e2e_');
      pluginsDir = Directory(p.join(tempDir.path, 'plugins'))..createSync();
      workDir = Directory(p.join(tempDir.path, 'workspace'))..createSync();
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'kernel plugin uses host.which, host.fs, host.spawn (with tempFiles & kill), and emits extended events',
      () async {
        if (Platform.isWindows) return;

        final pluginDir = Directory(p.join(pluginsDir.path, 'env-probe'))
          ..createSync();
        await File(p.join(pluginDir.path, 'plugin.json')).writeAsString(
          jsonEncode({
            'id': 'env-probe',
            'name': 'Env Probe Kernel',
            'version': '1.0.0',
            'main': 'index.ts',
            'contributes': {
              'kernels': ['env-probe'],
            },
          }),
        );
        await File(p.join(pluginDir.path, 'index.ts')).writeAsString(r'''
import type { KernelEvent, PluginContext } from '@baocode/api';

export function activate(ctx: PluginContext): void {
  ctx.kernels.provide('env-probe', {
    label: 'Env Probe',
    capabilities: { supportsTools: true },
    async createSession({ cwd, proxyUrl, proxyToken, host }) {
      const shPath = await host.which('sh');
      const createdInSetup = cwd ? `${cwd}/setup.txt` : null;
      if (createdInSetup) {
        await host.fs.writeText(createdInSetup, `from:${host.platform.os}:remote=${host.platform.isRemote}`);
      }

      let sleeperProc: Awaited<ReturnType<typeof host.spawn>> | null = null;

      return {
        externalSessionId: 'ext-initial-1',
        async *send(turn): AsyncGenerator<KernelEvent> {
          if (turn.text === 'spawn-sleeper') {
            sleeperProc = await host.spawn('sh', ['-c', 'sleep 30'], {
              cwd,
              tempFiles: { 'sleep.cfg': 'stay-until-disposed' },
            });
            yield { type: 'text', text: JSON.stringify({ sleeperTemp: sleeperProc.tempFilePaths['sleep.cfg'] }) };
            yield { type: 'done' };
            return;
          }

          yield { type: 'session_id', sessionId: 'ext-runtime-2' };
          yield { type: 'tool_start', toolCallId: 'tc1', name: 'Bash', input: {} };
          yield {
            type: 'tool_input_delta',
            toolCallId: 'tc1',
            partialJson: '{"command":"echo hi"}',
            title: 'Run echo',
            outputDelta: 'hi\n',
          };

          const subdir = `${cwd}/sub`;
          await host.fs.mkdir(subdir, { recursive: true });
          const notePath = `${subdir}/note.txt`;
          await host.fs.writeText(notePath, 'written-via-host-fs');
          const readBack = await host.fs.readText(notePath);
          const st = await host.fs.stat(notePath);
          const entries = await host.fs.listDir(subdir);
          await host.fs.remove(subdir, { recursive: true });
          const existsAfter = await host.fs.exists(subdir);

          const proc = await host.spawn(
            'sh',
            [
              '-c',
              'read line; printf "out=%s|cfg=%s|env=%s" "$line" "$(cat "$1")" "$PROXY_URL"; printf "err-msg" >&2',
              '_',
              '${tempFile:settings.json}',
            ],
            {
              cwd,
              env: { PROXY_URL: proxyUrl ?? '', PROXY_TOKEN: proxyToken ?? '' },
              tempFiles: { 'settings.json': '{"secret":"abc"}' },
            },
          );
          const tempPath = proc.tempFilePaths['settings.json'];
          await proc.write('hello-proc\n');
          await proc.closeStdin();

          let stdoutText = '';
          for await (const chunk of proc.stdout) stdoutText += chunk;
          let stderrText = '';
          for await (const chunk of proc.stderr) stderrText += chunk;
          const exitCode = await proc.exitCode;
          const tempExistsAfterExit = await host.fs.exists(tempPath);

          yield { type: 'tool_end', toolCallId: 'tc1', output: stdoutText };
          yield {
            type: 'plan_written',
            path: `${cwd}/plan.md`,
            entries: [
              { id: 'p1', content: 'Step one', status: 'completed' },
              { id: 'p2', content: 'Step two', status: 'in_progress' },
            ],
          };
          yield {
            type: 'text',
            text: JSON.stringify({
              platform: host.platform,
              shPath,
              readBack,
              statType: st.type,
              entryNames: entries.map((e) => e.name),
              existsAfter,
              stdoutText,
              stderrText,
              exitCode,
              tempPath,
              tempExistsAfterExit,
            }),
          };
          yield { type: 'done' };
        },
        async dispose() {
          if (sleeperProc) {
            await sleeperProc.kill('SIGKILL');
            await sleeperProc.exitCode;
          }
        },
      };
    },
  });
}
''');

        final host = PluginHost(
          discovery: PluginDiscoveryConfig(searchDirs: [pluginsDir.path]),
          hostScriptPath: _hostScriptPath(),
        );
        addTearDown(host.dispose);

        await host.ensureStarted();
        final session = await host.kernels.createSession(
          PluginKernelSessionOptions(
            kernelId: 'env-probe',
            cwd: workDir.path,
            proxyUrl: 'http://127.0.0.1:43210',
            proxyToken: 'tok-xyz',
          ),
        );

        expect(session.externalSessionId, 'ext-initial-1');
        expect(File(p.join(workDir.path, 'setup.txt')).existsSync(), isTrue);

        final events = await session
            .sendTurn(const PluginKernelTurn(id: 't1', text: 'probe'))
            .toList();

        expect(session.externalSessionId, 'ext-runtime-2');
        expect(events.whereType<PluginToolInputDeltaEvent>(), hasLength(1));
        final plan = events.whereType<PluginPlanWrittenEvent>().single;
        expect(plan.path, p.join(workDir.path, 'plan.md'));
        expect(plan.entries.map((e) => e.content), ['Step one', 'Step two']);

        final textEvent = events.whereType<PluginTextEvent>().single;
        final payload = jsonDecode(textEvent.text) as Map<String, Object?>;
        expect(payload['shPath'], isNotNull);
        expect(payload['readBack'], 'written-via-host-fs');
        expect(payload['statType'], 'file');
        expect(payload['entryNames'], ['note.txt']);
        expect(payload['existsAfter'], isFalse);
        expect(
          payload['stdoutText'],
          'out=hello-proc|cfg={"secret":"abc"}|env=http://127.0.0.1:43210',
        );
        expect(payload['stderrText'], 'err-msg');
        expect(payload['exitCode'], 0);
        expect(payload['tempExistsAfterExit'], isFalse);

        // Spawn a sleeper process and verify dispose() kills it & cleans its tempFile.
        final sleepEvents = await session
            .sendTurn(const PluginKernelTurn(id: 't2', text: 'spawn-sleeper'))
            .toList();
        final sleepPayload =
            jsonDecode(sleepEvents.whereType<PluginTextEvent>().single.text)
                as Map<String, Object?>;
        final sleeperTemp = sleepPayload['sleeperTemp'] as String;
        expect(File(sleeperTemp).existsSync(), isTrue);

        await session.dispose();
        expect(host.kernels.activeProcessCount, 0);
        expect(File(sleeperTemp).existsSync(), isFalse);
      },
    );

    test(
      'reaps orphaned child process and tempFiles when disposeSession races with an in-flight env.spawn',
      () async {
        if (Platform.isWindows) return;

        final pluginDir = Directory(p.join(pluginsDir.path, 'slow-spawn'))
          ..createSync();
        await File(p.join(pluginDir.path, 'plugin.json')).writeAsString(
          jsonEncode({
            'id': 'slow-spawn',
            'name': 'Slow Spawn Kernel',
            'version': '1.0.0',
            'main': 'index.ts',
            'contributes': {
              'kernels': ['slow-spawn'],
            },
          }),
        );
        await File(p.join(pluginDir.path, 'index.ts')).writeAsString(r'''
import type { KernelEvent, PluginContext } from '@baocode/api';

export function activate(ctx: PluginContext): void {
  ctx.kernels.provide('slow-spawn', {
    label: 'Slow Spawn',
    createSession({ cwd, host }) {
      let disposeSpawnErrorCode = '';
      return {
        async *send(): AsyncGenerator<KernelEvent> {
          const proc = await host.spawn('sh', ['-c', 'sleep 30'], {
            cwd,
            tempFiles: { 'secret.json': '{"token":"must-not-leak"}' },
          });
          yield { type: 'text', text: proc.tempFilePaths['secret.json'] ?? '' };
          yield { type: 'done' };
        },
        async dispose() {
          // Attempting a fresh spawn while session is disposing must be rejected
          // immediately before env.spawn is ever entered.
          try {
            await host.spawn('sh', ['-c', 'echo nope'], { cwd });
          } catch (err) {
            disposeSpawnErrorCode =
              err && typeof err === 'object' && 'code' in err
                ? String((err as { code?: unknown }).code ?? '')
                : 'ERR';
          }
          await ctx.state.set('disposeSpawnErrorCode', disposeSpawnErrorCode);
        },
      };
    },
  });
}
''');

        final slowEnv = _DelayedSpawnEnv(
          LocalExecutionEnvironment(
            defaultCwd: workDir.path,
            tempBaseDir: workDir.path,
          ),
        );
        final stateStore = MemoryPluginStateStore();
        final host = PluginHost(
          discovery: PluginDiscoveryConfig(searchDirs: [pluginsDir.path]),
          hostScriptPath: _hostScriptPath(),
          services: PluginHostServices(state: stateStore),
        );
        addTearDown(host.dispose);

        await host.ensureStarted();
        final session = await host.kernels.createSession(
          PluginKernelSessionOptions(
            kernelId: 'slow-spawn',
            cwd: workDir.path,
            environment: slowEnv,
          ),
        );

        // Start a turn that enters the slow `env.spawn(...)` and waits.
        final turnEventsFuture = session
            .sendTurn(const PluginKernelTurn(id: 'race-1', text: 'go'))
            .toList()
            .then<Object?>((events) => events, onError: (Object err) => err);

        await slowEnv.spawnEntered.future.timeout(const Duration(seconds: 10));

        // Dispose the session while the first `env.spawn(...)` is still in-flight.
        // Also verifies that a new `host.spawn` attempted inside `dispose()` is
        // rejected before entering `env.spawn` (spawnCalls stays 1).
        await session.dispose();
        expect(slowEnv.spawnCalls, 1);
        expect(
          await stateStore.get('slow-spawn', 'disposeSpawnErrorCode'),
          'CANCELLED',
        );

        // Now allow the in-flight `env.spawn` to finish returning a real child
        // process with 0600 tempFiles: KernelPluginBridge must immediately reap
        // the process, destroy its tempFiles, and never track it in `_processes`.
        slowEnv.releaseSpawn.complete();

        await turnEventsFuture.timeout(const Duration(seconds: 10));

        // Wait for the spawned process to terminate and verify tempFiles are gone.
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (slowEnv.spawnedProcesses.isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(slowEnv.spawnedProcesses, hasLength(1));
        final orphan = slowEnv.spawnedProcesses.single;
        final exitCode = await orphan.exitCode.timeout(
          const Duration(seconds: 5),
        );
        expect(exitCode, isNot(0));
        expect(host.kernels.activeProcessCount, 0);

        final secretPath = orphan.tempFilePaths['secret.json']!;
        expect(File(secretPath).existsSync(), isFalse);
        expect(Directory(p.dirname(secretPath)).existsSync(), isFalse);
      },
    );

    test(
      'PluginKernelEvent.fromJson supports tool_input_delta, plan_written, session_id, and file_edited alias',
      () {
        final delta = PluginKernelEvent.fromJson({
          'type': 'tool_input_delta',
          'toolCallId': 'call-1',
          'partialJson': '{"a":1}',
          'title': 'Updated',
          'outputDelta': 'line1\n',
        });
        expect(delta, isA<PluginToolInputDeltaEvent>());
        expect((delta as PluginToolInputDeltaEvent).outputDelta, 'line1\n');

        final plan = PluginKernelEvent.fromJson({
          'type': 'plan_written',
          'path': '/tmp/plan.md',
          'entries': [
            {'id': '1', 'content': 'Do X', 'status': 'completed'},
          ],
        });
        expect(plan, isA<PluginPlanWrittenEvent>());
        expect((plan as PluginPlanWrittenEvent).entries.single.content, 'Do X');

        final sid = PluginKernelEvent.fromJson({
          'type': 'session_id',
          'sessionId': 'thr_123',
        });
        expect(sid, isA<PluginSessionIdEvent>());
        expect((sid as PluginSessionIdEvent).sessionId, 'thr_123');

        final edited = PluginKernelEvent.fromJson({
          'type': 'file_edited',
          'path': '/tmp/a.dart',
          'kind': 'created',
        });
        expect(edited, isA<PluginFileEditEvent>());
        expect((edited as PluginFileEditEvent).path, '/tmp/a.dart');
      },
    );
  });
}
