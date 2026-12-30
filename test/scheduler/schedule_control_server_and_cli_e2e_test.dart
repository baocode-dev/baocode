import 'dart:convert';
import 'dart:io';

import 'package:baocode/scheduler/schedule_cli_installer.dart';
import 'package:baocode/scheduler/schedule_control_server.dart';
import 'package:baocode/scheduler/schedule_store_io.dart';
import 'package:baocode/scheduler/task_scheduler_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Future<({int statusCode, Map<String, Object?> body})> _httpJson(
  String method,
  Uri url, {
  String? authorization,
  Object? body,
}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, url);
    if (authorization != null) {
      req.headers.set(HttpHeaders.authorizationHeader, authorization);
    }
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(body is String ? body : jsonEncode(body));
    }
    final res = await req.close();
    final raw = await utf8.decodeStream(res);
    final decoded = raw.trim().isEmpty
        ? const <String, Object?>{}
        : (jsonDecode(raw) as Map).cast<String, Object?>();
    return (statusCode: res.statusCode, body: decoded);
  } finally {
    client.close(force: true);
  }
}

void main() {
  late HttpOverrides? savedOverrides;

  setUp(() {
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDown(() {
    HttpOverrides.global = savedOverrides;
  });

  group('ScheduleControlServer authentication & REST API', () {
    late Directory tempDir;
    late TaskSchedulerService service;
    late ScheduleControlServer server;

    setUp(() async {
      tempDir = Directory.systemTemp.createTempSync('baocode-sched-srv-');
      service = TaskSchedulerService(
        store: FileScheduleStore(File(p.join(tempDir.path, 'schedules.json'))),
      );
      await service.load();
      server = await ScheduleControlServer.start(
        service,
        resolveSessionId: (cwd) => switch (cwd) {
          '/tmp/inferred-proj' => (
            status: ScheduleSessionResolutionStatus.resolved,
            sessionId: 'sess-inferred',
          ),
          '/tmp/ambiguous-proj' => (
            status: ScheduleSessionResolutionStatus.ambiguous,
            sessionId: null,
          ),
          _ => (
            status: ScheduleSessionResolutionStatus.notFound,
            sessionId: null,
          ),
        },
      );
    });

    tearDown(() async {
      await server.close();
      service.dispose();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'binds strictly to 127.0.0.1 and enforces Bearer token auth',
      () async {
        expect(server.baseUrl, startsWith('http://127.0.0.1:'));
        expect(server.token.length, 64);
        expect(ScheduleControlServer.constantTimeEquals('abc', 'abc'), isTrue);
        expect(ScheduleControlServer.constantTimeEquals('abc', 'abd'), isFalse);
        expect(
          ScheduleControlServer.constantTimeEquals('abc', 'abcd'),
          isFalse,
        );

        final uri = Uri.parse('${server.baseUrl}/v1/schedules?all=1');

        final noAuth = await _httpJson('GET', uri);
        expect(noAuth.statusCode, 401);
        expect(noAuth.body['error'], isA<String>());

        final wrongToken = await _httpJson(
          'GET',
          uri,
          authorization: 'Bearer wrong-token',
        );
        expect(wrongToken.statusCode, 401);

        final wrongScheme = await _httpJson(
          'GET',
          uri,
          authorization: 'Basic ${server.token}',
        );
        expect(wrongScheme.statusCode, 401);

        // Missing sessionId and all=1 is rejected with actionable 400.
        final unscopedList = await _httpJson(
          'GET',
          Uri.parse('${server.baseUrl}/v1/schedules'),
          authorization: 'Bearer ${server.token}',
        );
        expect(unscopedList.statusCode, 400);
        expect(unscopedList.body['error'], contains('--all'));

        final ok = await _httpJson(
          'GET',
          uri,
          authorization: 'Bearer ${server.token}',
        );
        expect(ok.statusCode, 200);
        expect(ok.body['tasks'], isEmpty);
      },
    );

    test('supports full CRUD, rejects ambiguous/unresolved session without silent newChat, and returns actionable errors', () async {
      final auth = 'Bearer ${server.token}';

      // Create with unique inferred sessionId from cwd.
      final created = await _httpJson(
        'POST',
        Uri.parse('${server.baseUrl}/v1/schedules'),
        authorization: auth,
        body: {
          'cron': '*/15 * * * *',
          'prompt': 'Check alerts',
          'name': 'Alert monitor',
          'cwd': '/tmp/inferred-proj',
        },
      );
      expect(created.statusCode, 201);
      final task = (created.body['task']! as Map).cast<String, Object?>();
      final id = task['id']! as String;
      expect(id, startsWith('sch_'));
      expect(task['sessionId'], 'sess-inferred');
      expect(task['enabled'], isTrue);

      // Concurrent same-cwd ambiguity returns 409 Conflict with guidance (never guesses).
      final ambiguous = await _httpJson(
        'POST',
        Uri.parse('${server.baseUrl}/v1/schedules'),
        authorization: auth,
        body: {
          'in': '10m',
          'prompt': 'Ambiguous target',
          'cwd': '/tmp/ambiguous-proj',
        },
      );
      expect(ambiguous.statusCode, 409);
      expect(
        ambiguous.body['error'],
        allOf(
          contains('Multiple concurrent sessions'),
          contains('--session'),
          contains('--new-chat'),
        ),
      );

      // Unmatched cwd without sessionId and without newChat returns 400 (never silently opens new chat).
      final unmatched = await _httpJson(
        'POST',
        Uri.parse('${server.baseUrl}/v1/schedules'),
        authorization: auth,
        body: {
          'in': '10m',
          'prompt': 'Unmatched target',
          'cwd': '/tmp/other-proj',
        },
      );
      expect(unmatched.statusCode, 400);
      expect(
        unmatched.body['error'],
        allOf(contains('--session'), contains('--new-chat')),
      );
      expect(service.tasks, hasLength(1));

      // Bad cron returns actionable 400 without Dart stack traces.
      final badCron = await _httpJson(
        'POST',
        Uri.parse('${server.baseUrl}/v1/schedules'),
        authorization: auth,
        body: {'cron': '99 * * * *', 'prompt': 'bad', 'newChat': true},
      );
      expect(badCron.statusCode, 400);
      final errMsg = badCron.body['error']! as String;
      expect(errMsg, contains('0-59'));
      expect(errMsg, isNot(contains('#0')));
      expect(errMsg, isNot(contains('package:')));

      // Passing model/effort without newChat returns actionable 400 (never silently dropped).
      final modelWithoutNewChat = await _httpJson(
        'POST',
        Uri.parse('${server.baseUrl}/v1/schedules'),
        authorization: auth,
        body: {
          'in': '10m',
          'prompt': 'bad model flag',
          'sessionId': 'sess-a',
          'model': 'opus',
        },
      );
      expect(modelWithoutNewChat.statusCode, 400);
      expect(modelWithoutNewChat.body['error'], contains('--new-chat'));

      // Control characters in model return 400.
      final controlModel = await _httpJson(
        'POST',
        Uri.parse('${server.baseUrl}/v1/schedules'),
        authorization: auth,
        body: {
          'in': '10m',
          'prompt': 'bad control char',
          'newChat': true,
          'model': 'opus\n\r',
        },
      );
      expect(controlModel.statusCode, 400);

      // Missing ID returns actionable 404.
      final missing = await _httpJson(
        'GET',
        Uri.parse('${server.baseUrl}/v1/schedules/sch_missing'),
        authorization: auth,
      );
      expect(missing.statusCode, 404);
      expect(missing.body['error'], contains('baocode-schedule list --all'));

      // Pause -> Resume -> Delete.
      final paused = await _httpJson(
        'POST',
        Uri.parse('${server.baseUrl}/v1/schedules/$id/pause'),
        authorization: auth,
      );
      expect(paused.statusCode, 200);
      expect((paused.body['task']! as Map)['enabled'], isFalse);

      final resumed = await _httpJson(
        'POST',
        Uri.parse('${server.baseUrl}/v1/schedules/$id/resume'),
        authorization: auth,
      );
      expect(resumed.statusCode, 200);
      expect((resumed.body['task']! as Map)['enabled'], isTrue);

      final deleted = await _httpJson(
        'DELETE',
        Uri.parse('${server.baseUrl}/v1/schedules/$id'),
        authorization: auth,
      );
      expect(deleted.statusCode, 200);
      expect(deleted.body['deleted'], isTrue);
    });
  });

  group('baocode-schedule CLI end-to-end', () {
    late Directory tempDir;
    late String binDir;
    late TaskSchedulerService service;
    late ScheduleControlServer server;

    setUp(() async {
      // Include a space in the directory path to mirror macOS
      // `~/Library/Application Support/baocode/bin`.
      final parent = Directory.systemTemp.createTempSync('baocode-cli-e2e-');
      tempDir = Directory(p.join(parent.path, 'App Support'))
        ..createSync(recursive: true);
      binDir = p.join(tempDir.path, 'bin');

      service = TaskSchedulerService(
        store: FileScheduleStore(File(p.join(tempDir.path, 'schedules.json'))),
      );
      await service.load();
      server = await ScheduleControlServer.start(service);

      final bunPath = _findBunExecutable();
      await ScheduleCliInstaller.materialize(binDir, bunExecutable: bunPath);
    });

    tearDown(() async {
      await server.close();
      service.dispose();
      final parent = tempDir.parent;
      if (parent.existsSync()) parent.deleteSync(recursive: true);
    });

    Future<ProcessResult> runCli(
      List<String> args, {
      Map<String, String>? extraEnv,
      String? sessionId = 'sess-cli-1',
    }) {
      final wrapper = Platform.isWindows
          ? p.join(binDir, ScheduleCliInstaller.windowsWrapperName)
          : p.join(binDir, ScheduleCliInstaller.posixWrapperName);
      final env = <String, String>{
        ...Platform.environment,
        'BAOCODE_SCHEDULE_URL': server.baseUrl,
        'BAOCODE_SCHEDULE_TOKEN': server.token,
        // Verify ambient dead HTTP_PROXY does NOT break loopback CLI calls.
        'HTTP_PROXY': 'http://127.0.0.1:1',
        'http_proxy': 'http://127.0.0.1:1',
        ...?extraEnv,
      };
      if (sessionId != null) {
        env['BAOCODE_SESSION_ID'] = sessionId;
      } else {
        env.remove('BAOCODE_SESSION_ID');
      }
      return Process.run(
        wrapper,
        args,
        workingDirectory: tempDir.path,
        environment: env,
        runInShell: Platform.isWindows,
      );
    }

    test('executes real create, list, get, pause, resume, delete via wrapper and refuses unscoped list without sessionId', () async {
      // --help
      final help = await runCli(['--help']);
      expect(help.exitCode, 0, reason: '${help.stderr}');
      expect('${help.stdout}', contains('baocode-schedule create'));
      expect('${help.stdout}', isNot(contains(server.token)));

      // create cron task bound to BAOCODE_SESSION_ID
      final createCron = await runCli([
        'create',
        '--cron',
        '*/15 * * * *',
        '--name',
        'CI Watcher',
        '--max-runs',
        '3',
        '--prompt',
        'Check failing checks',
        '--json',
      ]);
      expect(createCron.exitCode, 0, reason: '${createCron.stderr}');
      final cronJson = jsonDecode('${createCron.stdout}') as Map;
      final cronId = cronJson['id'] as String;
      expect(cronId, startsWith('sch_'));
      expect(cronJson['sessionId'], 'sess-cli-1');
      expect(cronJson['maxRuns'], 3);
      expect(cronJson['newChat'], isFalse);

      // create one-shot task with --new-chat in a different session
      final createOnce = await runCli([
        'create',
        '--in',
        '15m',
        '--new-chat',
        '--prompt',
        'Summarize deploy',
        '--json',
      ], sessionId: 'sess-cli-2');
      expect(createOnce.exitCode, 0, reason: '${createOnce.stderr}');
      final onceJson = jsonDecode('${createOnce.stdout}') as Map;
      final onceId = onceJson['id'] as String;
      expect(onceJson['newChat'], isTrue);
      expect(onceJson['sessionId'], isNull);

      // list WITHOUT BAOCODE_SESSION_ID and WITHOUT --all / --session MUST fail cleanly (never leak global tasks)
      final unscopedList = await runCli(['list'], sessionId: null);
      expect(unscopedList.exitCode, 2);
      expect('${unscopedList.stdout}', isEmpty);
      expect(
        '${unscopedList.stderr}',
        allOf(contains('--session'), contains('--all')),
      );
      expect('${unscopedList.stderr}', isNot(contains('Check failing checks')));
      expect('${unscopedList.stderr}', isNot(contains(server.token)));

      // list with explicit --session when BAOCODE_SESSION_ID is unset
      final listExplicitSession = await runCli([
        'list',
        '--session',
        'sess-cli-1',
        '--json',
      ], sessionId: null);
      expect(
        listExplicitSession.exitCode,
        0,
        reason: '${listExplicitSession.stderr}',
      );
      final explicitList = jsonDecode('${listExplicitSession.stdout}') as List;
      expect(explicitList.map((e) => (e as Map)['id']), [cronId]);

      // list scoped to BAOCODE_SESSION_ID sees only cronId
      final listScoped = await runCli(['list', '--json']);
      expect(listScoped.exitCode, 0, reason: '${listScoped.stderr}');
      final scopedList = jsonDecode('${listScoped.stdout}') as List;
      expect(scopedList.map((e) => (e as Map)['id']), [cronId]);

      // list --all sees both tasks
      final listAll = await runCli([
        'list',
        '--all',
        '--json',
      ], sessionId: null);
      expect(listAll.exitCode, 0, reason: '${listAll.stderr}');
      final allList = jsonDecode('${listAll.stdout}') as List;
      expect(
        allList.map((e) => (e as Map)['id']),
        containsAll([cronId, onceId]),
      );

      // get
      final getRes = await runCli(['get', cronId, '--json']);
      expect(getRes.exitCode, 0, reason: '${getRes.stderr}');
      expect((jsonDecode('${getRes.stdout}') as Map)['name'], 'CI Watcher');

      // pause
      final pauseRes = await runCli(['pause', cronId, '--json']);
      expect(pauseRes.exitCode, 0, reason: '${pauseRes.stderr}');
      expect((jsonDecode('${pauseRes.stdout}') as Map)['enabled'], isFalse);

      // resume
      final resumeRes = await runCli(['resume', cronId, '--json']);
      expect(resumeRes.exitCode, 0, reason: '${resumeRes.stderr}');
      final resumedJson = jsonDecode('${resumeRes.stdout}') as Map;
      expect(resumedJson['enabled'], isTrue);
      expect(resumedJson['nextRunAt'], isNotNull);

      // delete
      final delRes = await runCli(['delete', cronId]);
      expect(delRes.exitCode, 0, reason: '${delRes.stderr}');
      expect('${delRes.stdout}', contains('Deleted $cronId'));

      // get after delete fails cleanly without leaking token
      final getGone = await runCli(['get', cronId]);
      expect(getGone.exitCode, isNot(0));
      expect('${getGone.stderr}', contains('not found'));
      expect('${getGone.stderr}', isNot(contains(server.token)));

      // invalid --in delay fails cleanly with guidance
      final badDelay = await runCli([
        'create',
        '--in',
        '2s',
        '--prompt',
        'too fast',
      ]);
      expect(badDelay.exitCode, isNot(0));
      expect('${badDelay.stderr}', contains('minimum one-shot delay'));
      expect('${badDelay.stderr}', isNot(contains(server.token)));
    });

    test('generates valid Windows .cmd and POSIX wrappers and strips CR/LF from bundled Bun path', () {
      final posix = ScheduleCliInstaller.buildPosixWrapper(
        bunExecutable: "/Users/test/App Support/bun's/bun",
      );
      expect(posix, contains('baocode-schedule.mjs'));
      expect(posix, contains('exec "\$BUNDLED_BUN" "\$SCRIPT" "\$@"'));
      expect(posix, contains('command -v bun'));
      expect(posix, contains('command -v node'));

      final win = ScheduleCliInstaller.buildWindowsWrapper(
        bunExecutable: 'C:\\Program Files\\BaoCode\\bun.exe\r\necho pwned',
      );
      expect(win, contains(r'%~dp0baocode-schedule.mjs'));
      expect(
        win,
        contains(
          'set "BUNDLED_BUN=C:\\Program Files\\BaoCode\\bun.exeecho pwned"',
        ),
      );
      expect(win, isNot(contains('\r\necho pwned\r\n')));
      expect(win, contains('where bun'));
      expect(win, contains('where node'));
    });
  });
}

String? _findBunExecutable() {
  final result = Process.runSync(Platform.isWindows ? 'where' : 'which', [
    'bun',
  ]);
  if (result.exitCode != 0) return null;
  final line = '${result.stdout}'.trim().split('\n').first.trim();
  return line.isEmpty ? null : line;
}
