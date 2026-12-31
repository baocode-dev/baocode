import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/remote/port_forwards.dart';
import 'package:baocode/remote/remote_mcp_server.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';

class _FakeToolClient extends RemoteClient {
  _FakeToolClient({RemoteHello? hello})
    : _hello =
          hello ??
          const RemoteHello(
            protocol: RemoteProtocol.version,
            version: 'test',
            platform: RemotePlatform('linux', 'x64', libc: 'gnu'),
            pid: 123,
            home: '/home/dev',
            dataDir: '/home/dev/.baocode-server/data',
          ),
      super(RpcPeer(StreamController<String>.broadcast().stream, (_) {}));

  final RemoteHello _hello;
  final StreamController<RemoteTaskUpdate> taskUpdatesController =
      StreamController<RemoteTaskUpdate>.broadcast();

  @override
  RemoteHello? get hello => _hello;

  @override
  Stream<RemoteTaskUpdate> get toolTaskUpdates => taskUpdatesController.stream;

  Future<({List<Map<String, Object?>> content, String path, bool isError})?>
  Function({
    required String sessionId,
    required String filePath,
    String? cwd,
    int? offset,
    int? limit,
    String? pages,
    Future<void>? cancel,
  })?
  onRead;

  Future<
    ({
      List<Map<String, Object?>> content,
      String path,
      bool isError,
      bool created,
      String? originalFile,
      List<Map<String, Object?>> structuredPatch,
    })?
  >
  Function({
    required String sessionId,
    required String filePath,
    required String oldString,
    required String newString,
    String? cwd,
    bool replaceAll,
    Future<void>? cancel,
  })?
  onEdit;

  Future<
    ({
      List<Map<String, Object?>> content,
      String path,
      bool isError,
      bool created,
      String? originalFile,
      List<Map<String, Object?>> structuredPatch,
    })?
  >
  Function({
    required String sessionId,
    required String filePath,
    required String content,
    String? cwd,
    Future<void>? cancel,
  })?
  onWrite;

  Future<
    ({
      List<Map<String, Object?>> content,
      String output,
      String stdout,
      String stderr,
      int? exitCode,
      bool timedOut,
      bool interrupted,
      String cwd,
      String shellKind,
      bool isError,
      String? taskId,
      String? outputFile,
      String? status,
      int? pid,
    })?
  >
  Function({
    required String sessionId,
    required String command,
    String? cwd,
    String? workdir,
    bool overrideCwd,
    int? timeout,
    String? description,
    bool runInBackground,
    Future<void>? cancel,
  })?
  onBash;

  Future<
    ({
      List<Map<String, Object?>> content,
      bool isError,
      String message,
      String taskId,
      String taskType,
      String command,
    })?
  >
  Function({
    required String sessionId,
    String? taskId,
    String? shellId,
    Future<void>? cancel,
  })?
  onTaskStop;

  Future<RemoteBashInfo?> Function({
    bool allowDownload,
    String? manifestUrl,
    Future<void>? cancel,
  })?
  onEnsureBash;

  Future<RemoteBashInfo?> Function({
    required String version,
    required String sha256,
    required List<int> gzippedBytes,
    int? unpackedSize,
    int chunkSize,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  })?
  onInstallBash;

  final List<String> closedSessions = [];

  @override
  Future<({List<Map<String, Object?>> content, String path, bool isError})?>
  toolRead({
    required String sessionId,
    required String filePath,
    String? cwd,
    int? offset,
    int? limit,
    String? pages,
    Future<void>? cancel,
  }) async => onRead?.call(
    sessionId: sessionId,
    filePath: filePath,
    cwd: cwd,
    offset: offset,
    limit: limit,
    pages: pages,
    cancel: cancel,
  );

  @override
  Future<
    ({
      List<Map<String, Object?>> content,
      String path,
      bool isError,
      bool created,
      String? originalFile,
      List<Map<String, Object?>> structuredPatch,
    })?
  >
  toolEdit({
    required String sessionId,
    required String filePath,
    required String oldString,
    required String newString,
    String? cwd,
    bool replaceAll = false,
    Future<void>? cancel,
  }) async => onEdit?.call(
    sessionId: sessionId,
    filePath: filePath,
    oldString: oldString,
    newString: newString,
    cwd: cwd,
    replaceAll: replaceAll,
    cancel: cancel,
  );

  @override
  Future<
    ({
      List<Map<String, Object?>> content,
      String path,
      bool isError,
      bool created,
      String? originalFile,
      List<Map<String, Object?>> structuredPatch,
    })?
  >
  toolWrite({
    required String sessionId,
    required String filePath,
    required String content,
    String? cwd,
    Future<void>? cancel,
  }) async => onWrite?.call(
    sessionId: sessionId,
    filePath: filePath,
    content: content,
    cwd: cwd,
    cancel: cancel,
  );

  @override
  Future<
    ({
      List<Map<String, Object?>> content,
      String output,
      String stdout,
      String stderr,
      int? exitCode,
      bool timedOut,
      bool interrupted,
      String cwd,
      String shellKind,
      bool isError,
      String? taskId,
      String? outputFile,
      String? status,
      int? pid,
    })?
  >
  toolBash({
    required String sessionId,
    required String command,
    String? cwd,
    String? workdir,
    bool overrideCwd = false,
    int? timeout,
    String? description,
    bool runInBackground = false,
    Future<void>? cancel,
  }) async => onBash?.call(
    sessionId: sessionId,
    command: command,
    cwd: cwd,
    workdir: workdir,
    overrideCwd: overrideCwd,
    timeout: timeout,
    description: description,
    runInBackground: runInBackground,
    cancel: cancel,
  );

  @override
  Future<
    ({
      List<Map<String, Object?>> content,
      bool isError,
      String message,
      String taskId,
      String taskType,
      String command,
    })?
  >
  toolTaskStop({
    required String sessionId,
    String? taskId,
    String? shellId,
    Future<void>? cancel,
  }) async => onTaskStop?.call(
    sessionId: sessionId,
    taskId: taskId,
    shellId: shellId,
    cancel: cancel,
  );

  @override
  Future<RemoteBashInfo?> toolEnsureBash({
    bool allowDownload = true,
    String? manifestUrl,
    Future<void>? cancel,
  }) async => onEnsureBash?.call(
    allowDownload: allowDownload,
    manifestUrl: manifestUrl,
    cancel: cancel,
  );

  @override
  Future<RemoteBashInfo?> toolInstallBash({
    required String version,
    required String sha256,
    required List<int> gzippedBytes,
    int? unpackedSize,
    int chunkSize = 1 << 20,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  }) async => onInstallBash?.call(
    version: version,
    sha256: sha256,
    gzippedBytes: gzippedBytes,
    unpackedSize: unpackedSize,
    chunkSize: chunkSize,
    onProgress: onProgress,
    cancel: cancel,
  );

  @override
  Future<void> toolCloseSession(String sessionId) async {
    closedSessions.add(sessionId);
  }
}

class _RecordingPortForwards extends PortForwards {
  _RecordingPortForwards() : super(adbPort: null);

  final List<(String, String)> noticed = [];

  @override
  void notice(String host, String text) {
    noticed.add((host, text));
  }
}

RemoteWorkspaceHostCallbacks _callbacks({
  String Function()? mode,
  bool approvesAll = false,
  Future<RemotePermissionDecision> Function(
    String toolName,
    Map<String, Object?> input, {
    String? callId,
    bool alwaysAllow,
  })?
  ask,
  Future<String?> Function(String path)? beforeEdit,
  Future<void> Function(String path)? afterEdit,
  void Function(RemoteMcpCallStart call)? onStart,
  void Function(RemoteMcpCallResult result)? onFinish,
}) => RemoteWorkspaceHostCallbacks(
  permissionMode: mode ?? () => 'default',
  approvesAll: approvesAll,
  askPermission:
      ask ??
      (_, _, {callId, alwaysAllow = true}) async =>
          (allowed: false, allowAlways: false, message: null),
  beforeEdit: beforeEdit ?? (_) async => null,
  afterEdit: afterEdit ?? (_) async {},
  onCallStarted: onStart ?? (_) {},
  onCallFinished: onFinish ?? (_) {},
);

({
  List<Map<String, Object?>> content,
  String output,
  String stdout,
  String stderr,
  int? exitCode,
  bool timedOut,
  bool interrupted,
  String cwd,
  String shellKind,
  bool isError,
  String? taskId,
  String? outputFile,
  String? status,
  int? pid,
})
_okBash({String output = 'ok', String cwd = '/srv/repo'}) => (
  content: [
    {'type': 'text', 'text': output},
  ],
  output: output,
  stdout: output,
  stderr: '',
  exitCode: 0,
  timedOut: false,
  interrupted: false,
  cwd: cwd,
  shellKind: 'posix',
  isError: false,
  taskId: null,
  outputFile: null,
  status: null,
  pid: null,
);

void main() {
  test('initialize, notifications, ping, unknown method/tools, and exact 5 tools/list', () async {
    final client = _FakeToolClient();
    final server = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's1',
      client: client,
      localToolsEnabled: true,
    );
    addTearDown(server.close);

    final init = await server.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {'protocolVersion': '2025-06-18'},
    });
    final initResult = init!['result']! as Map<String, Object?>;
    expect(initResult['protocolVersion'], '2025-06-18');
    expect(initResult['serverInfo'], {
      'name': 'baocode-remote',
      'version': RemoteMcpServer.serverVersion,
    });
    expect(initResult['capabilities'], {'tools': <String, Object?>{}});
    final instructions = initResult['instructions']! as String;
    expect(instructions, contains('/srv/repo'));
    expect(instructions, contains('devbox'));
    expect(instructions, contains('Read'));
    expect(instructions, contains('Edit'));
    expect(instructions, contains('Write'));
    expect(instructions, contains('Bash'));
    expect(instructions, contains('TaskStop'));
    expect(instructions, contains('run_in_background'));
    expect(instructions, contains('output_file'));
    expect(instructions, isNot(contains('strReplace')));

    expect(
      await server.handle({
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      }),
      isNull,
    );
    expect(await server.handle({'jsonrpc': '2.0', 'method': 'ping'}), isNull);

    final ping = await server.handle({
      'jsonrpc': '2.0',
      'id': 'p1',
      'method': 'ping',
    });
    expect(ping, {'jsonrpc': '2.0', 'id': 'p1', 'result': <String, Object?>{}});

    final listed = await server.handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/list',
    });
    final tools = ((listed!['result']! as Map)['tools']! as List)
        .cast<Map<String, Object?>>();
    expect(tools.map((t) => t['name']).toList(), [
      'Read',
      'Edit',
      'Write',
      'Bash',
      'TaskStop',
    ]);
    final byName = {for (final t in tools) t['name'] as String: t};
    expect((byName['Read']!['inputSchema']! as Map)['required'], ['file_path']);
    expect((byName['Edit']!['inputSchema']! as Map)['required'], [
      'file_path',
      'old_string',
      'new_string',
    ]);
    expect((byName['Write']!['inputSchema']! as Map)['required'], [
      'file_path',
      'content',
    ]);
    expect((byName['Bash']!['inputSchema']! as Map)['required'], ['command']);
    expect(
      ((byName['Bash']!['inputSchema']! as Map)['properties']! as Map)
          .containsKey('run_in_background'),
      isTrue,
    );
    expect(
      ((byName['TaskStop']!['inputSchema']! as Map)['properties']! as Map).keys,
      unorderedEquals(['task_id', 'shell_id']),
    );
    expect(byName['Read']!['description'], contains('PNG'));
    expect(byName['Read']!['description'], contains('PDF'));
    expect(byName['Read']!['description'], contains('.ipynb'));
    expect(byName['Bash']!['description'], contains('output_file'));
    expect(byName['Read']!['annotations'], {
      'readOnlyHint': true,
      'destructiveHint': false,
      'idempotentHint': true,
      'openWorldHint': false,
    });
    expect(byName['Edit']!['annotations'], {
      'readOnlyHint': false,
      'destructiveHint': false,
      'idempotentHint': false,
      'openWorldHint': false,
    });
    expect(byName['Write']!['annotations'], {
      'readOnlyHint': false,
      'destructiveHint': true,
      'idempotentHint': true,
      'openWorldHint': false,
    });
    expect(byName['Bash']!['annotations'], {
      'readOnlyHint': false,
      'destructiveHint': true,
      'idempotentHint': false,
      'openWorldHint': true,
    });
    expect(byName['TaskStop']!['annotations'], {
      'readOnlyHint': false,
      'destructiveHint': false,
      'idempotentHint': true,
      'openWorldHint': false,
    });
    expect(byName['Bash']!['description'], contains('TaskStop'));
    expect(
      byName['Bash']!['description'],
      isNot(contains('you are woken when it ends')),
    );

    // Removed legacy names are rejected as unknown tools.
    for (final legacy in ['bash', 'strReplace']) {
      final resp = await server.handle({
        'jsonrpc': '2.0',
        'id': 99,
        'method': 'tools/call',
        'params': {'name': legacy, 'arguments': const <String, Object?>{}},
      });
      expect((resp!['result']! as Map)['isError'], isTrue);
    }

    final missing = await server.handle({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'resources/list',
    });
    expect((missing!['error']! as Map)['code'], RpcError.methodNotFound);
  });

  test(
    'Read passes image blocks verbatim and fires side-channel hooks',
    () async {
      final client = _FakeToolClient();
      client.onRead =
          ({
            required sessionId,
            required filePath,
            cwd,
            offset,
            limit,
            pages,
            cancel,
          }) async {
            expect(sessionId, 's1');
            expect(filePath, 'logo.png');
            expect(cwd, '/srv/repo');
            return (
              content: [
                {
                  'type': 'image',
                  'data': 'iVBORw0KGgo=',
                  'mimeType': 'image/png',
                },
                {'type': 'text', 'text': '[Image: original 400x200]'},
              ],
              path: '/srv/repo/logo.png',
              isError: false,
            );
          };

      final starts = <RemoteMcpCallStart>[];
      final finishes = <RemoteMcpCallResult>[];
      final server = RemoteMcpServer(
        host: 'devbox',
        remoteCwd: '/srv/repo',
        sessionId: 's1',
        client: client,
      );
      addTearDown(server.close);
      final handle = server.attach(
        _callbacks(onStart: starts.add, onFinish: finishes.add),
      );

      final resp = await handle({
        'jsonrpc': '2.0',
        'id': 10,
        'method': 'tools/call',
        'params': {
          'name': 'Read',
          'arguments': {'file_path': 'logo.png'},
          '_meta': {'claudecode/toolUseId': 'tu-read-1'},
        },
      });
      final result = resp!['result']! as Map<String, Object?>;
      expect(result['isError'], isNull);
      expect(result['content'], [
        {'type': 'image', 'data': 'iVBORw0KGgo=', 'mimeType': 'image/png'},
        {'type': 'text', 'text': '[Image: original 400x200]'},
      ]);
      expect(starts.single.callId, 'tu-read-1');
      expect(starts.single.claudeToolName, 'Read');
      expect(finishes.single.resolvedPath, '/srv/repo/logo.png');
    },
  );

  test('Write handles create, overwrite, unread/stale error, hooks, and permissions', () async {
    final client = _FakeToolClient();
    final events = <String>[];
    var writeScenario = 'create';
    client.onWrite =
        ({
          required sessionId,
          required filePath,
          required content,
          cwd,
          cancel,
        }) async {
          events.add('rpc:$filePath');
          return switch (writeScenario) {
            'create' => (
              content: const [
                {'type': 'text', 'text': 'Made /srv/repo/new.txt'},
              ],
              path: '/srv/repo/new.txt',
              isError: false,
              created: true,
              originalFile: null,
              structuredPatch: const <Map<String, Object?>>[],
            ),
            'overwrite' => (
              content: const [
                {'type': 'text', 'text': 'Updated /srv/repo/old.txt'},
              ],
              path: '/srv/repo/old.txt',
              isError: false,
              created: false,
              originalFile: 'before',
              structuredPatch: const [
                {
                  'oldStart': 1,
                  'oldLines': 1,
                  'newStart': 1,
                  'newLines': 1,
                  'lines': ['-before', '+after'],
                },
              ],
            ),
            _ => (
              content: const [
                {'type': 'text', 'text': 'File must be read before writing.'},
              ],
              path: '/srv/repo/unread.txt',
              isError: true,
              created: false,
              originalFile: null,
              structuredPatch: const <Map<String, Object?>>[],
            ),
          };
        };

    var mode = 'default';
    final prompts = <({String tool, Map<String, Object?> input})>[];
    final finishes = <RemoteMcpCallResult>[];
    final server = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's-write',
      client: client,
      callbacks: _callbacks(
        mode: () => mode,
        ask: (tool, input, {callId, alwaysAllow = true}) async {
          prompts.add((tool: tool, input: input));
          return (allowed: true, allowAlways: false, message: null);
        },
        beforeEdit: (p) async {
          events.add('before:$p');
          return null;
        },
        afterEdit: (p) async => events.add('after:$p'),
        onFinish: finishes.add,
      ),
    );
    addTearDown(server.close);

    // Invalid args rejected before prompting.
    final bad = await server.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'Write',
        'arguments': {'file_path': 'x.txt'},
      },
    });
    expect((bad!['result']! as Map)['isError'], isTrue);
    expect(prompts, isEmpty);

    // plan blocks Write without prompting.
    mode = 'plan';
    final planResp = await server.handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {
        'name': 'Write',
        'arguments': {'file_path': 'new.txt', 'content': 'hi'},
      },
    });
    expect((planResp!['result']! as Map)['isError'], isTrue);
    expect(prompts, isEmpty);

    // default asks with ('Write', {file_path, content}); create sets createdContent.
    mode = 'default';
    await server.handle({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {
        'name': 'Write',
        'arguments': {'file_path': 'new.txt', 'content': 'hi'},
      },
    });
    expect(prompts.single.tool, 'Write');
    expect(prompts.single.input, {'file_path': 'new.txt', 'content': 'hi'});
    expect(events, [
      'before:/srv/repo/new.txt',
      'rpc:new.txt',
      'after:/srv/repo/new.txt',
    ]);
    expect(finishes.last.claudeToolName, 'Write');
    expect(finishes.last.created, isTrue);
    expect(finishes.last.createdContent, 'hi');
    expect(finishes.last.originalFile, isNull);
    prompts.clear();
    events.clear();

    // acceptEdits auto-allows Write; overwrite returns originalFile & patch.
    mode = 'acceptEdits';
    writeScenario = 'overwrite';
    await server.handle({
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'tools/call',
      'params': {
        'name': 'Write',
        'arguments': {'file_path': 'old.txt', 'content': 'after'},
      },
    });
    expect(prompts, isEmpty);
    expect(finishes.last.created, isFalse);
    expect(finishes.last.originalFile, 'before');
    expect(finishes.last.structuredPatch, hasLength(1));
    events.clear();

    // Unread/stale error skips afterEdit.
    writeScenario = 'error';
    final errResp = await server.handle({
      'jsonrpc': '2.0',
      'id': 5,
      'method': 'tools/call',
      'params': {
        'name': 'Write',
        'arguments': {'file_path': 'unread.txt', 'content': 'x'},
      },
    });
    expect((errResp!['result']! as Map)['isError'], isTrue);
    expect(events, ['before:/srv/repo/unread.txt', 'rpc:unread.txt']);
  });

  test('Bash read-only auto-allow, acceptEdits fileSystemPrograms, and unsafe/outside-cwd/dangerous prompts', () async {
    final client = _FakeToolClient();
    client.onBash = ({
      required sessionId,
      required command,
      cwd,
      workdir,
      overrideCwd = false,
      timeout,
      description,
      runInBackground = false,
      cancel,
    }) async => _okBash(cwd: workdir ?? '/srv/repo');

    var mode = 'default';
    final prompts =
        <({String tool, Map<String, Object?> input, bool always})>[];
    var allow = false;
    var allowAlways = false;
    final server = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      extraDirectories: const ['/srv/shared'],
      sessionId: 's-ro',
      client: client,
      portForwards: _RecordingPortForwards(),
      callbacks: _callbacks(
        mode: () => mode,
        ask: (tool, input, {callId, alwaysAllow = true}) async {
          prompts.add((tool: tool, input: input, always: alwaysAllow));
          return (allowed: allow, allowAlways: allowAlways, message: null);
        },
      ),
    );
    addTearDown(server.close);

    Future<Map<String, Object?>> runBash(String command, {String? cwd}) async {
      final resp = await server.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'Bash',
          'arguments': {'command': command, 'cwd': ?cwd},
        },
      });
      return resp!['result']! as Map<String, Object?>;
    }

    // Read-only commands inside workspace auto-allow in default, plan,
    // acceptEdits, and dontAsk.
    for (final m in ['default', 'plan', 'acceptEdits', 'dontAsk']) {
      mode = m;
      for (final cmd in [
        'ls -la',
        'rg TODO src',
        'find src -name "*.dart"',
        'git status',
        'git diff --stat',
        'git log -n 5',
        'ls /srv/shared',
        'ls 2>/dev/null',
      ]) {
        final r = await runBash(cmd);
        expect(r['isError'], isNull, reason: 'mode=$m cmd=$cmd');
      }
    }
    expect(prompts, isEmpty);

    // Unsafe patterns still prompt in default: file redirect, substitution,
    // outside-cwd argument, outside-cwd workdir, unbalanced quotes.
    mode = 'default';
    allow = false;
    for (final (cmd, dir) in [
      ('echo hi > out.txt', null),
      (r'echo $(id)', null),
      ('cat /etc/passwd', null),
      ('ls', '/etc'),
      ('echo "unterminated', null),
    ]) {
      final r = await runBash(cmd, cwd: dir);
      expect(r['isError'], isTrue, reason: 'cmd=$cmd dir=$dir');
      expect(prompts, hasLength(1), reason: 'cmd=$cmd dir=$dir');
      prompts.clear();
    }

    // Dangerous command prompts with alwaysAllow: false and ignores prior
    // session allowAlways.
    allow = true;
    allowAlways = true;
    expect((await runBash('npm test'))['isError'], isNull);
    expect(prompts, hasLength(1));
    prompts.clear();
    // Subsequent normal command uses session allowAlways.
    expect((await runBash('npm run build'))['isError'], isNull);
    expect(prompts, isEmpty);
    // Dangerous command STILL prompts with alwaysAllow: false!
    allow = false;
    allowAlways = false;
    expect((await runBash('rm -rf /'))['isError'], isTrue);
    expect(prompts, hasLength(1));
    expect(prompts.single.always, isFalse);
    prompts.clear();

    // acceptEdits auto-allows safe in-cwd fileSystemPrograms (e.g. mkdir),
    // but rejects outside-cwd or in plan mode.
    final fresh = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's-fs',
      client: client,
      portForwards: _RecordingPortForwards(),
      callbacks: _callbacks(
        mode: () => mode,
        ask: (tool, input, {callId, alwaysAllow = true}) async {
          prompts.add((tool: tool, input: input, always: alwaysAllow));
          return (allowed: false, allowAlways: false, message: null);
        },
      ),
    );
    addTearDown(fresh.close);

    mode = 'acceptEdits';
    final mkIn = await fresh.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'mkdir -p build/out'},
      },
    });
    expect((mkIn!['result']! as Map)['isError'], isNull);
    expect(prompts, isEmpty);

    final mkOut = await fresh.handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'mkdir -p /tmp/outside'},
      },
    });
    expect((mkOut!['result']! as Map)['isError'], isTrue);
    expect(prompts, hasLength(1));
    prompts.clear();

    mode = 'plan';
    final mkPlan = await fresh.handle({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'mkdir -p build/out'},
      },
    });
    expect((mkPlan!['result']! as Map)['isError'], isTrue);
    expect(prompts, hasLength(1));
    expect(prompts.single.always, isFalse);
  });

  test('enforces all 5 permission modes, approvesAll, allowAlways, and arg validation before prompting', () async {
    final client = _FakeToolClient();
    client.onRead =
        ({
          required sessionId,
          required filePath,
          cwd,
          offset,
          limit,
          pages,
          cancel,
        }) async => (
          content: [
            {'type': 'text', 'text': '1\tok'},
          ],
          path: '/srv/repo/a.txt',
          isError: false,
        );
    client.onEdit =
        ({
          required sessionId,
          required filePath,
          required oldString,
          required newString,
          cwd,
          replaceAll = false,
          cancel,
        }) async => (
          content: [
            {'type': 'text', 'text': 'edited'},
          ],
          path: '/srv/repo/a.txt',
          isError: false,
          created: false,
          originalFile: 'old',
          structuredPatch: const <Map<String, Object?>>[],
        );
    client.onBash = ({
      required sessionId,
      required command,
      cwd,
      workdir,
      overrideCwd = false,
      timeout,
      description,
      runInBackground = false,
      cancel,
    }) async => _okBash(output: 'ran');

    var mode = 'default';
    final prompts =
        <({String tool, Map<String, Object?> input, bool always})>[];
    var nextDecision = (
      allowed: false,
      allowAlways: false,
      message: null as String?,
    );
    final server = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's1',
      client: client,
      portForwards: _RecordingPortForwards(),
      callbacks: _callbacks(
        mode: () => mode,
        ask: (tool, input, {callId, alwaysAllow = true}) async {
          prompts.add((tool: tool, input: input, always: alwaysAllow));
          return nextDecision;
        },
      ),
    );
    addTearDown(server.close);

    Future<Map<String, Object?>> call(
      String name,
      Map<String, Object?> args,
    ) async {
      final resp = await server.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': name, 'arguments': args},
      });
      return resp!['result']! as Map<String, Object?>;
    }

    // Invalid args rejected BEFORE prompting.
    expect((await call('Bash', {'command': '   '}))['isError'], isTrue);
    expect((await call('Edit', {'file_path': 'a'}))['isError'], isTrue);
    expect(prompts, isEmpty);

    // Read is always auto-allowed in every mode.
    for (final m in [
      'default',
      'plan',
      'acceptEdits',
      'dontAsk',
      'bypassPermissions',
    ]) {
      mode = m;
      expect((await call('Read', {'file_path': 'a.txt'}))['isError'], isNull);
    }
    expect(prompts, isEmpty);

    // plan: blocks Edit without prompting; prompts for non-read-only Bash (alwaysAllow: false).
    mode = 'plan';
    final planEdit = await call('Edit', {
      'file_path': 'a.txt',
      'old_string': 'a',
      'new_string': 'b',
    });
    expect(planEdit['isError'], isTrue);
    expect(
      ((planEdit['content']! as List).first as Map)['text'],
      contains('Plan mode is active'),
    );
    expect(prompts, isEmpty);

    nextDecision = (allowed: true, allowAlways: false, message: null);
    final planBash = await call('Bash', {
      'command': 'npm test',
      'description': 'run tests',
    });
    expect(planBash['isError'], isNull);
    expect(prompts.single.tool, 'Bash');
    expect(prompts.single.input, {
      'command': 'npm test',
      'description': 'run tests',
    });
    expect(prompts.single.always, isFalse);
    prompts.clear();

    // acceptEdits: auto-allows Edit; prompts for mutating Bash.
    mode = 'acceptEdits';
    expect(
      (await call('Edit', {
        'file_path': 'a.txt',
        'old_string': 'a',
        'new_string': 'b',
      }))['isError'],
      isNull,
    );
    expect(prompts, isEmpty);
    nextDecision = (allowed: false, allowAlways: false, message: 'no shell');
    final deniedBash = await call('Bash', {'command': 'npm publish'});
    expect(deniedBash['isError'], isTrue);
    expect(((deniedBash['content']! as List).first as Map)['text'], 'no shell');
    expect(prompts, hasLength(1));
    prompts.clear();

    // dontAsk: denies Edit and mutating Bash when not previously allowAlways'd.
    mode = 'dontAsk';
    expect(
      (await call('Edit', {
        'file_path': 'a.txt',
        'old_string': 'a',
        'new_string': 'b',
      }))['isError'],
      isTrue,
    );
    expect((await call('Bash', {'command': 'npm test'}))['isError'], isTrue);
    expect(prompts, isEmpty);

    // default: prompts for both; allowAlways remembers per tool for the session.
    mode = 'default';
    nextDecision = (allowed: true, allowAlways: true, message: null);
    expect(
      (await call('Edit', {
        'file_path': 'a.txt',
        'old_string': 'a',
        'new_string': 'b',
        'replace_all': true,
      }))['isError'],
      isNull,
    );
    expect(prompts.single.tool, 'Edit');
    expect(prompts.single.input['replace_all'], isTrue);
    prompts.clear();

    // Subsequent Edit in default & dontAsk requires no prompt.
    expect(
      (await call('Edit', {
        'file_path': 'a.txt',
        'old_string': 'a',
        'new_string': 'b',
      }))['isError'],
      isNull,
    );
    mode = 'dontAsk';
    expect(
      (await call('Edit', {
        'file_path': 'a.txt',
        'old_string': 'a',
        'new_string': 'b',
      }))['isError'],
      isNull,
    );
    expect(prompts, isEmpty);

    // bypassPermissions & approvesAll auto-allow both without prompting.
    final fresh = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's2',
      client: client,
      portForwards: _RecordingPortForwards(),
      callbacks: _callbacks(
        mode: () => 'bypassPermissions',
        ask: (tool, input, {callId, alwaysAllow = true}) async {
          prompts.add((tool: tool, input: input, always: alwaysAllow));
          return (allowed: false, allowAlways: false, message: null);
        },
      ),
    );
    addTearDown(fresh.close);
    final bypassResp = await fresh.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'npm publish'},
      },
    });
    expect((bypassResp!['result']! as Map)['isError'], isNull);
    expect(prompts, isEmpty);

    final auto = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's3',
      client: client,
      portForwards: _RecordingPortForwards(),
      callbacks: _callbacks(
        mode: () => 'dontAsk',
        approvesAll: true,
        ask: (tool, input, {callId, alwaysAllow = true}) async {
          prompts.add((tool: tool, input: input, always: alwaysAllow));
          return (allowed: false, allowAlways: false, message: null);
        },
      ),
    );
    addTearDown(auto.close);
    final autoResp = await auto.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'Edit',
        'arguments': {
          'file_path': 'a.txt',
          'old_string': 'a',
          'new_string': 'b',
        },
      },
    });
    expect((autoResp!['result']! as Map)['isError'], isNull);
    expect(prompts, isEmpty);
  });

  test('Bash(run_in_background: true) uses 30m/2h timeout, survives cancelActive, forwards taskId/outputFile, and TaskStop works', () async {
    final client = _FakeToolClient();
    final spawnGate = Completer<void>();
    var spawnCancelFired = false;
    int? capturedTimeout;
    bool? capturedBg;
    client.onBash =
        ({
          required sessionId,
          required command,
          cwd,
          workdir,
          overrideCwd = false,
          timeout,
          description,
          runInBackground = false,
          cancel,
        }) async {
          capturedTimeout = timeout;
          capturedBg = runInBackground;
          unawaited(cancel?.then((_) => spawnCancelFired = true));
          await spawnGate.future;
          return (
            content: const [
              {
                'type': 'text',
                'text': 'Running task t-1; read /tmp/bao-task-t-1.log',
              },
            ],
            output: 'Running task t-1; read /tmp/bao-task-t-1.log',
            stdout: '',
            stderr: '',
            exitCode: null,
            timedOut: false,
            interrupted: false,
            cwd: '/srv/other', // Must NOT overwrite _trackedCwd!
            shellKind: 'posix',
            isError: false,
            taskId: 't-1',
            outputFile: '/tmp/bao-task-t-1.log',
            status: 'running',
            pid: 999,
          );
        };
    final stopped = <({String? taskId, String? shellId})>[];
    client.onTaskStop = ({required sessionId, taskId, shellId, cancel}) async {
      stopped.add((taskId: taskId, shellId: shellId));
      if (taskId == 'done-1') {
        return (
          content: const [
            {
              'type': 'text',
              'text': 'Task done-1 is not running (it is completed).',
            },
          ],
          isError: true,
          message: 'Task done-1 is not running (it is completed).',
          taskId: 'done-1',
          taskType: 'local_bash',
          command: 'echo hi',
        );
      }
      final id = taskId ?? shellId!;
      return (
        content: [
          {'type': 'text', 'text': 'Successfully stopped task: $id'},
        ],
        isError: false,
        message: 'Successfully stopped task: $id',
        taskId: id,
        taskType: 'local_bash',
        command: 'npm run dev',
      );
    };

    var promptCount = 0;
    final forwards = _RecordingPortForwards();
    final finishes = <RemoteMcpCallResult>[];
    final server = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's-bg',
      client: client,
      portForwards: forwards,
      callbacks: _callbacks(
        mode: () => 'dontAsk',
        approvesAll: true,
        ask: (_, _, {callId, alwaysAllow = true}) async {
          promptCount++;
          return (allowed: false, allowAlways: false, message: null);
        },
        onFinish: finishes.add,
      ),
    );
    addTearDown(server.close);

    final pending = server.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {
          'command': 'npm run dev',
          'run_in_background': true,
          'timeout': 99999999,
        },
      },
    });
    await Future<void>.delayed(Duration.zero);
    server.cancelActive();
    await Future<void>.delayed(Duration.zero);
    expect(spawnCancelFired, isFalse);

    spawnGate.complete();
    final resp = await pending;
    expect((resp!['result']! as Map)['isError'], isNull);
    expect(capturedBg, isTrue);
    expect(capturedTimeout, 7200000);
    expect(finishes.last.taskId, 't-1');
    expect(finishes.last.outputFile, '/tmp/bao-task-t-1.log');
    expect(finishes.last.input['run_in_background'], isTrue);

    // Background Bash returning `cwd: '/srv/other'` must NOT mutate _trackedCwd.
    client.onRead =
        ({
          required sessionId,
          required filePath,
          cwd,
          offset,
          limit,
          pages,
          cancel,
        }) async =>
            (content: const <Map<String, Object?>>[], path: '', isError: false);
    await server.handle({
      'jsonrpc': '2.0',
      'id': 11,
      'method': 'tools/call',
      'params': {
        'name': 'Read',
        'arguments': {'file_path': 'x.txt'},
      },
    });
    expect(finishes.last.resolvedPath, '/srv/repo/x.txt');

    // tool/taskUpdate notifies PortForwards for matching sessionId only.
    client.taskUpdatesController.add((
      sessionId: 'other-session',
      taskId: 't-x',
      status: 'running',
      command: 'dev',
      description: 'dev',
      outputFile: '/tmp/x.log',
      exitCode: null,
      outputChunk: 'http://localhost:9999',
    ));
    client.taskUpdatesController.add((
      sessionId: 's-bg',
      taskId: 't-1',
      status: 'running',
      command: 'npm run dev',
      description: 'dev',
      outputFile: '/tmp/bao-task-t-1.log',
      exitCode: null,
      outputChunk: 'Local: http://localhost:3000/',
    ));
    await Future<void>.delayed(Duration.zero);
    expect(forwards.noticed, [('devbox', 'Local: http://localhost:3000/')]);

    // TaskStop is always auto-allowed even in dontAsk (without approvesAll).
    final strictServer = RemoteMcpServer(
      host: 'wsl+Ubuntu',
      remoteCwd: '/home/dev/repo',
      sessionId: 's-wsl-bg',
      client: client,
      portForwards: forwards,
      callbacks: _callbacks(
        mode: () => 'dontAsk',
        ask: (_, _, {callId, alwaysAllow = true}) async {
          promptCount++;
          return (allowed: false, allowAlways: false, message: null);
        },
        onFinish: finishes.add,
      ),
    );
    addTearDown(strictServer.close);

    // WSL ignores taskUpdate port forwarding.
    forwards.noticed.clear();
    client.taskUpdatesController.add((
      sessionId: 's-wsl-bg',
      taskId: 't-1',
      status: 'running',
      command: 'dev',
      description: 'dev',
      outputFile: '/tmp/x.log',
      exitCode: null,
      outputChunk: 'http://localhost:4000',
    ));
    await Future<void>.delayed(Duration.zero);
    expect(forwards.noticed, isEmpty);

    // Missing both task_id and shell_id -> error.
    final missingId = await strictServer.handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {'name': 'TaskStop', 'arguments': const <String, Object?>{}},
    });
    expect((missingId!['result']! as Map)['isError'], isTrue);

    // shell_id alias works and is auto-allowed.
    final byShell = await strictServer.handle({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {
        'name': 'TaskStop',
        'arguments': {'shell_id': 't-1'},
      },
    });
    expect((byShell!['result']! as Map)['isError'], isNull);
    expect(stopped.single, (taskId: null, shellId: 't-1'));
    expect(finishes.last.claudeToolName, 'TaskStop');
    expect(promptCount, 0);

    // Not-running error propagated.
    final notRunning = await strictServer.handle({
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'tools/call',
      'params': {
        'name': 'TaskStop',
        'arguments': {'task_id': 'done-1'},
      },
    });
    expect((notRunning!['result']! as Map)['isError'], isTrue);
    expect(
      ((notRunning['result']! as Map)['content']! as List).first,
      containsPair('text', contains('not running')),
    );
  });

  test('Edit fires beforeEdit/afterEdit with resolved path (incl. ~) and skips afterEdit on error', () async {
    final client = _FakeToolClient();
    final events = <String>[];
    var failEdit = false;
    client.onEdit =
        ({
          required sessionId,
          required filePath,
          required oldString,
          required newString,
          cwd,
          replaceAll = false,
          cancel,
        }) async {
          events.add('rpc:$filePath');
          return (
            content: [
              {'type': 'text', 'text': failEdit ? 'not found' : 'ok'},
            ],
            path: filePath.startsWith('~')
                ? '/home/dev/notes.txt'
                : '/srv/repo/src/a.dart',
            isError: failEdit,
            created: false,
            originalFile: 'x',
            structuredPatch: const [
              {
                'oldStart': 1,
                'oldLines': 1,
                'newStart': 1,
                'newLines': 1,
                'lines': ['-x', '+y'],
              },
            ],
          );
        };

    RemoteMcpCallResult? lastFinish;
    final server = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's1',
      client: client,
      callbacks: _callbacks(
        mode: () => 'acceptEdits',
        beforeEdit: (path) async {
          events.add('before:$path');
          return null;
        },
        afterEdit: (path) async => events.add('after:$path'),
        onFinish: (r) => lastFinish = r,
      ),
    );
    addTearDown(server.close);

    await server.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'Edit',
        'arguments': {
          'file_path': 'src/../src/a.dart',
          'old_string': 'x',
          'new_string': 'y',
        },
      },
    });
    expect(events, [
      'before:/srv/repo/src/a.dart',
      'rpc:src/../src/a.dart',
      'after:/srv/repo/src/a.dart',
    ]);
    expect(lastFinish!.structuredPatch, hasLength(1));

    events.clear();
    failEdit = true;
    await server.handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {
        'name': 'Edit',
        'arguments': {
          'file_path': '~/notes.txt',
          'old_string': 'missing',
          'new_string': 'y',
        },
      },
    });
    expect(events, ['before:/home/dev/notes.txt', 'rpc:~/notes.txt']);
    expect(lastFinish!.isError, isTrue);
    expect(lastFinish!.structuredPatch, isNull);
  });

  test(
    'Bash notifies PortForwards for SSH hosts and skips WSL hosts',
    () async {
      final client = _FakeToolClient();
      client.onBash = ({
        required sessionId,
        required command,
        cwd,
        workdir,
        overrideCwd = false,
        timeout,
        description,
        runInBackground = false,
        cancel,
      }) async => _okBash(output: 'listening on http://localhost:5173');

      final forwards = _RecordingPortForwards();
      final sshServer = RemoteMcpServer(
        host: 'devbox',
        remoteCwd: '/srv/repo',
        sessionId: 's1',
        client: client,
        portForwards: forwards,
        callbacks: _callbacks(approvesAll: true),
      );
      addTearDown(sshServer.close);
      await sshServer.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'Bash',
          'arguments': {'command': 'npm run dev'},
        },
      });
      expect(forwards.noticed, [
        ('devbox', 'listening on http://localhost:5173'),
      ]);

      forwards.noticed.clear();
      final wslServer = RemoteMcpServer(
        host: 'wsl+Ubuntu',
        remoteCwd: '/home/dev/repo',
        sessionId: 's2',
        client: client,
        portForwards: forwards,
        callbacks: _callbacks(approvesAll: true),
      );
      addTearDown(wslServer.close);
      await wslServer.handle({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {
          'name': 'Bash',
          'arguments': {'command': 'npm run dev'},
        },
      });
      expect(forwards.noticed, isEmpty);
    },
  );

  test('Windows ensureRemoteBash deduplicates, downloads + verifies SHA-256 + uploads on needsUpload', () async {
    final prevHttp = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevHttp);

    final exeBytes = utf8.encode('fake-bash-exe-binary');
    final gzBytes = gzip.encode(exeBytes);
    final sha = crypto.sha256.convert(gzBytes).toString();

    final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => httpServer.close(force: true));
    final baseUrl = 'http://127.0.0.1:${httpServer.port}';
    var serveCorrupt = false;
    httpServer.listen((req) async {
      if (req.uri.path == '/latest.json') {
        final body = utf8.encode(
          jsonEncode({
            'version': '5.3.1',
            'files': {
              'x64': {
                'url': '$baseUrl/bash-windows-x64.exe.gz',
                'size': gzBytes.length,
                'sha256': sha,
                'unpacked': exeBytes.length,
              },
            },
          }),
        );
        req.response.headers
          ..contentType = ContentType.json
          ..contentLength = body.length;
        req.response.add(body);
      } else if (req.uri.path == '/bash-windows-x64.exe.gz') {
        final payload = serveCorrupt
            ? List<int>.filled(gzBytes.length, 0x42)
            : gzBytes;
        req.response.contentLength = payload.length;
        req.response.add(payload);
      } else {
        req.response.statusCode = HttpStatus.notFound;
      }
      await req.response.close();
    });

    const winHello = RemoteHello(
      protocol: RemoteProtocol.version,
      version: 'test',
      platform: RemotePlatform('win', 'x64'),
      pid: 42,
      home: r'C:\Users\dev',
      dataDir: r'C:\Users\dev\.baocode-server\data',
    );
    final client = _FakeToolClient(hello: winHello);
    final ensureGate = Completer<void>();
    var ensureCalls = 0;
    var installCalls = 0;
    List<int>? uploadedBytes;
    client.onEnsureBash = ({allowDownload = true, manifestUrl, cancel}) async {
      ensureCalls++;
      await ensureGate.future;
      return (
        kind: 'powershell',
        executable: 'powershell.exe',
        source: 'powershell',
        note: 'fallback note',
        version: null,
        needsUpload: true,
        arch: 'x64',
        error: 'offline',
      );
    };
    client.onInstallBash =
        ({
          required version,
          required sha256,
          required gzippedBytes,
          unpackedSize,
          chunkSize = 1 << 20,
          onProgress,
          cancel,
        }) async {
          installCalls++;
          expect(version, '5.3.1');
          expect(sha256, sha);
          expect(unpackedSize, exeBytes.length);
          uploadedBytes = gzippedBytes;
          return (
            kind: 'bash',
            executable: r'C:\Users\dev\.baocode-server\data\tools\bash-exe\5.3.1\bash.exe',
            source: 'bao-bash',
            note: 'bao bash note',
            version: '5.3.1',
            needsUpload: false,
            arch: 'x64',
            error: null,
          );
        };
    client.onBash = ({
      required sessionId,
      required command,
      cwd,
      workdir,
      overrideCwd = false,
      timeout,
      description,
      runInBackground = false,
      cancel,
    }) async => _okBash(cwd: r'C:\repo');

    final notes = <String?>[];
    final server = RemoteMcpServer(
      host: 'winbox',
      remoteCwd: r'C:\repo',
      sessionId: 's-win',
      client: client,
      portForwards: _RecordingPortForwards(),
      manifestUrl: Uri.parse('$baseUrl/latest.json'),
      allowInsecureHttp: true,
      onShellNoteChanged: notes.add,
      callbacks: _callbacks(approvesAll: true),
    );
    addTearDown(server.close);

    final f1 = server.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'echo 1'},
      },
    });
    final f2 = server.handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'echo 2'},
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(ensureCalls, 1);
    ensureGate.complete();
    expect(((await f1)!['result']! as Map)['isError'], isNull);
    expect(((await f2)!['result']! as Map)['isError'], isNull);
    expect(ensureCalls, 1);
    expect(installCalls, 1);
    expect(uploadedBytes, gzBytes);
    expect(server.shellNote, 'bao bash note');
    expect(notes, ['fallback note', 'bao bash note']);

    // Corrupt SHA-256 fails cleanly and keeps fallback shell without throwing.
    serveCorrupt = true;
    final client2 = _FakeToolClient(hello: winHello);
    var installCalls2 = 0;
    client2.onEnsureBash =
        ({allowDownload = true, manifestUrl, cancel}) async => (
          kind: 'powershell',
          executable: 'powershell.exe',
          source: 'powershell',
          note: 'ps fallback',
          version: null,
          needsUpload: true,
          arch: 'x64',
          error: 'blocked',
        );
    client2.onInstallBash =
        ({
          required version,
          required sha256,
          required gzippedBytes,
          unpackedSize,
          chunkSize = 1 << 20,
          onProgress,
          cancel,
        }) async {
          installCalls2++;
          return null;
        };
    final server2 = RemoteMcpServer(
      host: 'winbox',
      remoteCwd: r'C:\repo',
      sessionId: 's-win-2',
      client: client2,
      manifestUrl: Uri.parse('$baseUrl/latest.json'),
      allowInsecureHttp: true,
    );
    addTearDown(server2.close);
    await server2.ensureRemoteBash();
    expect(installCalls2, 0);
    expect(server2.shellNote, 'ps fallback');
  });

  test('cancelActive and close cancel in-flight foreground Bash, unsubscribe taskUpdates, and close session idempotently', () async {
    final client = _FakeToolClient();
    final started = Completer<void>();
    var cancelFired = false;
    client.onBash =
        ({
          required sessionId,
          required command,
          cwd,
          workdir,
          overrideCwd = false,
          timeout,
          description,
          runInBackground = false,
          cancel,
        }) async {
          started.complete();
          await cancel;
          cancelFired = true;
          throw const RpcCancelled();
        };

    RemoteMcpCallResult? finished;
    final server = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's-cancel',
      client: client,
      callbacks: _callbacks(approvesAll: true, onFinish: (r) => finished = r),
    );
    expect(client.taskUpdatesController.hasListener, isTrue);

    final pending = server.handle({
      'jsonrpc': '2.0',
      'id': 77,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'sleep 60'},
      },
    });
    await started.future;
    server.cancelActive();
    final resp = await pending;
    expect(cancelFired, isTrue);
    expect((resp!['result']! as Map)['isError'], isTrue);
    expect(finished!.interrupted, isTrue);

    await server.close();
    await server.close();
    expect(client.closedSessions, ['s-cancel']);
    expect(client.taskUpdatesController.hasListener, isFalse);

    final afterClose = await server.handle({
      'jsonrpc': '2.0',
      'id': 78,
      'method': 'tools/call',
      'params': {
        'name': 'Read',
        'arguments': {'file_path': 'a.txt'},
      },
    });
    expect((afterClose!['result']! as Map)['isError'], isTrue);
  });

  test('sanitizes errors without throwing or leaking stack traces or secrets', () async {
    final client = _FakeToolClient();
    client.onRead =
        ({
          required sessionId,
          required filePath,
          cwd,
          offset,
          limit,
          pages,
          cancel,
        }) async {
          throw StateError(
            'Request failed with Bearer secret-token-123 and sk-ant-api03-abcdef123456\n'
            '#0      _FakeToolClient.toolRead (file:///secret/path.dart:42:7)\n'
            '#1      RemoteMcpServer._callRead (package:baocode/remote/remote_mcp_server.dart:1:1)',
          );
        };

    final server = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's-err',
      client: client,
    );
    addTearDown(server.close);
    final resp = await server.handle({
      'jsonrpc': '2.0',
      'id': 9,
      'method': 'tools/call',
      'params': {
        'name': 'Read',
        'arguments': {'file_path': 'a.txt'},
      },
    });
    final result = resp!['result']! as Map<String, Object?>;
    expect(result['isError'], isTrue);
    final text = ((result['content']! as List).first as Map)['text']! as String;
    expect(text, isNot(contains('secret-token-123')));
    expect(text, isNot(contains('sk-ant-api03')));
    expect(text, isNot(contains('#0')));
    expect(text, isNot(contains('remote_mcp_server.dart')));
    expect(text, contains('[REDACTED]'));
  });

  test('remoteWorkspaceInstructions includes platform, scratch warning, extras, shellNote, localTools, and 5 tool names', () {
    final text = remoteWorkspaceInstructions(
      host: 'win-box',
      remoteCwd: r'C:\Users\dev\app',
      os: 'win',
      arch: 'x64',
      shellNote: 'Use bash.',
      extraDirectories: const [r'C:\Users\dev\shared'],
      localToolsEnabled: true,
    );
    expect(text, contains('win-box (win/x64) over SSH'));
    expect(text, contains(r'C:\Users\dev\app'));
    expect(text, contains('scratch'));
    expect(text, contains('`remote`'));
    expect(text, contains('Read'));
    expect(text, contains('Edit'));
    expect(text, contains('Write'));
    expect(text, contains('Bash'));
    expect(text, contains('TaskStop'));
    expect(text, contains('SKILL.md'));
    expect(text, contains('RemoteDrops'));
    expect(text, contains('handoff'));
    expect(text, contains('Use bash.'));
    expect(text, contains(r'C:\Users\dev\shared'));
    expect(text, contains('local_run'));
    expect(text, contains('Windows paths'));
    expect(text, isNot(contains('strReplace')));
  });

  test('Edit omits default replace_all: false in side-channel input and tracks Bash cwd + Windows drive paths + resolved afterEdit', () async {
    final client = _FakeToolClient();
    client.onBash = ({
      required sessionId,
      required command,
      cwd,
      workdir,
      overrideCwd = false,
      timeout,
      description,
      runInBackground = false,
      cancel,
    }) async => _okBash(cwd: workdir ?? '/srv/repo/packages/sub');
    client.onEdit =
        ({
          required sessionId,
          required filePath,
          required oldString,
          required newString,
          cwd,
          replaceAll = false,
          cancel,
        }) async => (
          content: const [
            {'type': 'text', 'text': 'ok'},
          ],
          path: '/srv/repo/packages/real/a.dart',
          isError: false,
          created: false,
          originalFile: 'x',
          structuredPatch: const <Map<String, Object?>>[],
        );

    final starts = <RemoteMcpCallStart>[];
    final finishes = <RemoteMcpCallResult>[];
    final edits = <String>[];
    final server = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's-cwd',
      client: client,
      portForwards: _RecordingPortForwards(),
      callbacks: _callbacks(
        approvesAll: true,
        beforeEdit: (path) async {
          edits.add('before:$path');
          return null;
        },
        afterEdit: (path) async => edits.add('after:$path'),
        onStart: starts.add,
        onFinish: finishes.add,
      ),
    );
    addTearDown(server.close);

    // Non-override Bash updates tracked cwd; run_in_background: false omitted from input.
    await server.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'cd packages/sub', 'run_in_background': false},
      },
    });
    expect(starts.last.input.containsKey('run_in_background'), isFalse);
    // One-off cwd override must NOT overwrite tracked cwd.
    await server.handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'pwd', 'cwd': '/tmp'},
      },
    });
    await server.handle({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {
        'name': 'Edit',
        'arguments': {
          'file_path': 'a.dart',
          'old_string': 'x',
          'new_string': 'y',
        },
      },
    });
    expect(edits, [
      'before:/srv/repo/packages/sub/a.dart',
      'after:/srv/repo/packages/real/a.dart',
    ]);
    expect(starts.last.input.containsKey('replace_all'), isFalse);
    expect(finishes.last.input.containsKey('replace_all'), isFalse);

    await server.handle({
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'tools/call',
      'params': {
        'name': 'Edit',
        'arguments': {
          'file_path': 'a.dart',
          'old_string': 'x',
          'new_string': 'y',
          'replace_all': false,
        },
      },
    });
    expect(starts.last.input.containsKey('replace_all'), isFalse);
    await server.handle({
      'jsonrpc': '2.0',
      'id': 5,
      'method': 'tools/call',
      'params': {
        'name': 'Edit',
        'arguments': {
          'file_path': 'a.dart',
          'old_string': 'x',
          'new_string': 'y',
          'replace_all': true,
        },
      },
    });
    expect(starts.last.input['replace_all'], isTrue);

    // Windows: `/c/other/a.txt` resolves to `C:\other\a.txt` via windowsDrivePath.
    final winClient = _FakeToolClient(
      hello: const RemoteHello(
        protocol: RemoteProtocol.version,
        version: 'test',
        platform: RemotePlatform('win', 'x64'),
        pid: 1,
        home: r'C:\Users\dev',
        dataDir: r'C:\Users\dev\.baocode-server\data',
      ),
    );
    winClient.onEdit =
        ({
          required sessionId,
          required filePath,
          required oldString,
          required newString,
          cwd,
          replaceAll = false,
          cancel,
        }) async => (
          content: const [
            {'type': 'text', 'text': 'ok'},
          ],
          path: r'C:\other\a.txt',
          isError: false,
          created: false,
          originalFile: 'x',
          structuredPatch: const <Map<String, Object?>>[],
        );
    final winEdits = <String>[];
    final winServer = RemoteMcpServer(
      host: 'winbox',
      remoteCwd: r'C:\repo',
      sessionId: 's-win-path',
      client: winClient,
      callbacks: _callbacks(
        approvesAll: true,
        beforeEdit: (path) async {
          winEdits.add('before:$path');
          return null;
        },
        afterEdit: (path) async => winEdits.add('after:$path'),
      ),
    );
    addTearDown(winServer.close);
    await winServer.handle({
      'jsonrpc': '2.0',
      'id': 6,
      'method': 'tools/call',
      'params': {
        'name': 'Edit',
        'arguments': {
          'file_path': '/c/other/a.txt',
          'old_string': 'x',
          'new_string': 'y',
        },
      },
    });
    expect(winEdits, [r'before:C:\other\a.txt', r'after:C:\other\a.txt']);
  });

  test('notifications/cancelled unblocks pending askPermission, Bash prompt discloses cwd, and errors strip URL credentials/query', () async {
    final client = _FakeToolClient();
    var bashCalled = false;
    client.onBash =
        ({
          required sessionId,
          required command,
          cwd,
          workdir,
          overrideCwd = false,
          timeout,
          description,
          runInBackground = false,
          cancel,
        }) async {
          bashCalled = true;
          return null;
        };
    client.onRead =
        ({
          required sessionId,
          required filePath,
          cwd,
          offset,
          limit,
          pages,
          cancel,
        }) async {
          throw const HttpException(
            'HTTP 403, uri = https://alice:s3cr3t@example.com/file?token=tok123&x=1',
          );
        };

    final askStarted = Completer<void>();
    final pendingAsk = Completer<RemotePermissionDecision>();
    final prompts = <Map<String, Object?>>[];
    RemoteMcpCallResult? finished;
    final server = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's-perm',
      client: client,
      callbacks: _callbacks(
        mode: () => 'default',
        ask: (tool, input, {callId, alwaysAllow = true}) {
          prompts.add(input);
          if (!askStarted.isCompleted) askStarted.complete();
          return pendingAsk.future;
        },
        onFinish: (r) => finished = r,
      ),
    );
    addTearDown(server.close);

    final pendingCall = server.handle({
      'jsonrpc': '2.0',
      'id': 'req-42',
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {
          'command': 'rm -rf .',
          'cwd': '/etc',
          'description': 'clean',
        },
      },
    });
    await askStarted.future;
    expect(prompts.single['cwd'], '/etc');
    expect(prompts.single['description'], 'clean (cwd: /etc)');

    await server.handle({
      'jsonrpc': '2.0',
      'method': 'notifications/cancelled',
      'params': {'requestId': 'req-42'},
    });
    final resp = await pendingCall.timeout(const Duration(seconds: 2));
    expect((resp!['result']! as Map)['isError'], isTrue);
    expect(finished!.interrupted, isTrue);
    expect(bashCalled, isFalse);

    final errResp = await server.handle({
      'jsonrpc': '2.0',
      'id': 'req-43',
      'method': 'tools/call',
      'params': {
        'name': 'Read',
        'arguments': {'file_path': 'x'},
      },
    });
    final errText =
        (((errResp!['result']! as Map)['content']! as List).first
                as Map)['text']!
            as String;
    expect(errText, isNot(contains('alice')));
    expect(errText, isNot(contains('s3cr3t')));
    expect(errText, isNot(contains('tok123')));
    expect(errText, contains('https://[REDACTED]@example.com/file'));
  });

  test('ensureRemoteBash aborts in-flight HTTP download on close and enforces release.size cap', () async {
    final prevHttp = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevHttp);

    final reqReceived = Completer<void>();
    final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => httpServer.close(force: true));
    final baseUrl = 'http://127.0.0.1:${httpServer.port}';
    var mode = 'hang';
    httpServer.listen((req) async {
      if (mode == 'hang') {
        if (!reqReceived.isCompleted) reqReceived.complete();
        return;
      }
      if (req.uri.path == '/latest.json') {
        final body = utf8.encode(
          jsonEncode({
            'version': '5.3.1',
            'files': {
              'x64': {'url': '$baseUrl/big.gz', 'size': 16, 'sha256': 'a' * 64},
            },
          }),
        );
        req.response.headers
          ..contentType = ContentType.json
          ..contentLength = body.length;
        req.response.add(body);
        await req.response.close();
      } else {
        req.response.add(List<int>.filled(1024, 0x7f));
        await req.response.close();
      }
    });

    const winHello = RemoteHello(
      protocol: RemoteProtocol.version,
      version: 'test',
      platform: RemotePlatform('win', 'x64'),
      pid: 1,
      home: r'C:\Users\dev',
      dataDir: r'C:\Users\dev\.baocode-server\data',
    );
    final client = _FakeToolClient(hello: winHello);
    client.onEnsureBash = ({allowDownload = true, manifestUrl, cancel}) async =>
        (
          kind: 'powershell',
          executable: 'powershell.exe',
          source: 'powershell',
          note: 'ps',
          version: null,
          needsUpload: true,
          arch: 'x64',
          error: 'offline',
        );
    final server = RemoteMcpServer(
      host: 'winbox',
      remoteCwd: r'C:\repo',
      sessionId: 's-abort',
      client: client,
      manifestUrl: Uri.parse('$baseUrl/latest.json'),
      allowInsecureHttp: true,
      downloadTimeout: const Duration(seconds: 30),
    );
    final ensureFuture = server.ensureRemoteBash();
    await reqReceived.future.timeout(const Duration(seconds: 2));
    await server.close();
    await ensureFuture.timeout(const Duration(seconds: 2));

    mode = 'oversize';
    var installed = 0;
    final client2 = _FakeToolClient(hello: winHello);
    client2.onEnsureBash = client.onEnsureBash;
    client2.onInstallBash =
        ({
          required version,
          required sha256,
          required gzippedBytes,
          unpackedSize,
          chunkSize = 1 << 20,
          onProgress,
          cancel,
        }) async {
          installed++;
          return null;
        };
    final server2 = RemoteMcpServer(
      host: 'winbox',
      remoteCwd: r'C:\repo',
      sessionId: 's-big',
      client: client2,
      manifestUrl: Uri.parse('$baseUrl/latest.json'),
      allowInsecureHttp: true,
      maxBashDownloadBytes: 64 * 1024 * 1024,
    );
    addTearDown(server2.close);
    await server2.ensureRemoteBash();
    expect(installed, 0);
  });

  test('Windows Bash auto-allow is disabled until POSIX/bash shell is confirmed (blocks PowerShell/cmd/null backslash traversal) and background fallback populates output', () async {
    const winHello = RemoteHello(
      protocol: RemoteProtocol.version,
      version: 'test',
      platform: RemotePlatform('win', 'x64'),
      pid: 7,
      home: r'C:\Users\dev',
      dataDir: r'C:\Users\dev\.baocode-server\data',
    );

    for (final kind in <String?>[null, 'powershell', 'cmd']) {
      final client = _FakeToolClient(hello: winHello);
      if (kind != null) {
        client.onEnsureBash =
            ({allowDownload = true, manifestUrl, cancel}) async => (
              kind: kind,
              executable: '$kind.exe',
              source: kind,
              note: null,
              version: null,
              needsUpload: false,
              arch: 'x64',
              error: null,
            );
      }
      client.onBash = ({
        required sessionId,
        required command,
        cwd,
        workdir,
        overrideCwd = false,
        timeout,
        description,
        runInBackground = false,
        cancel,
      }) async => _okBash(cwd: r'C:\repo');

      final prompts = <({String tool, bool always})>[];
      var mode = 'default';
      final server = RemoteMcpServer(
        host: 'winbox',
        remoteCwd: r'C:\repo',
        sessionId: 's-win-$kind',
        client: client,
        portForwards: _RecordingPortForwards(),
        callbacks: _callbacks(
          mode: () => mode,
          ask: (tool, input, {callId, alwaysAllow = true}) async {
            prompts.add((tool: tool, always: alwaysAllow));
            return (allowed: false, allowAlways: false, message: null);
          },
        ),
      );
      addTearDown(server.close);
      if (kind != null) await server.ensureRemoteBash();

      for (final cmd in [
        r'type ..\secret.txt',
        r'ls ..\secret',
        r'cat a\..\..\secret',
        'ls -la',
      ]) {
        mode = 'default';
        prompts.clear();
        final resp = await server.handle({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {
            'name': 'Bash',
            'arguments': {'command': cmd},
          },
        });
        expect(
          (resp!['result']! as Map)['isError'],
          isTrue,
          reason: 'kind=$kind cmd=$cmd should prompt/deny',
        );
        expect(prompts, hasLength(1), reason: 'kind=$kind cmd=$cmd');

        mode = 'dontAsk';
        prompts.clear();
        final dontAskResp = await server.handle({
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': {
            'name': 'Bash',
            'arguments': {'command': cmd},
          },
        });
        expect(
          (dontAskResp!['result']! as Map)['isError'],
          isTrue,
          reason: 'kind=$kind cmd=$cmd should deny in dontAsk',
        );
        expect(prompts, isEmpty);
      }
    }

    // Confirmed `bash` shell on Windows allows in-workspace read-only commands
    // and still prompts for outside-workspace paths.
    final bashClient = _FakeToolClient(hello: winHello);
    bashClient.onEnsureBash =
        ({allowDownload = true, manifestUrl, cancel}) async => (
          kind: 'bash',
          executable: r'C:\tools\bash.exe',
          source: 'bao-bash',
          note: null,
          version: '5.3.1',
          needsUpload: false,
          arch: 'x64',
          error: null,
        );
    bashClient.onBash =
        ({
          required sessionId,
          required command,
          cwd,
          workdir,
          overrideCwd = false,
          timeout,
          description,
          runInBackground = false,
          cancel,
        }) async {
          if (runInBackground) {
            return (
              content: const <Map<String, Object?>>[],
              output: '',
              stdout: '',
              stderr: '',
              exitCode: null,
              timedOut: false,
              interrupted: false,
              cwd: r'C:\repo',
              shellKind: 'bash',
              isError: false,
              taskId: 'bg-9',
              outputFile: r'C:\Temp\bao-task-bg-9.log',
              status: 'running',
              pid: 55,
            );
          }
          return _okBash(cwd: r'C:\repo');
        };
    var prompts = 0;
    final finishes = <RemoteMcpCallResult>[];
    final bashServer = RemoteMcpServer(
      host: 'winbox',
      remoteCwd: r'C:\repo',
      sessionId: 's-win-bash',
      client: bashClient,
      portForwards: _RecordingPortForwards(),
      callbacks: _callbacks(
        mode: () => 'default',
        ask: (_, _, {callId, alwaysAllow = true}) async {
          prompts++;
          return (allowed: true, allowAlways: false, message: null);
        },
        onFinish: finishes.add,
      ),
    );
    addTearDown(bashServer.close);
    await bashServer.ensureRemoteBash();

    final okResp = await bashServer.handle({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'ls -la'},
      },
    });
    expect((okResp!['result']! as Map)['isError'], isNull);
    expect(prompts, 0);

    await bashServer.handle({
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'cat /c/other/secret.txt'},
      },
    });
    expect(prompts, 1);

    // Background start with empty `output` populates `RemoteMcpCallResult.output`
    // with synthesized `fallbackText`.
    await bashServer.handle({
      'jsonrpc': '2.0',
      'id': 5,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'npm run dev', 'run_in_background': true},
      },
    });
    expect(finishes.last.output, contains('bg-9'));
    expect(finishes.last.output, contains(r'C:\Temp\bao-task-bg-9.log'));
  });

  test('beforeEdit denial blocks remote Edit and Write without calling remote server or afterEdit', () async {
    final client = _FakeToolClient();
    var editCalls = 0;
    var writeCalls = 0;
    client.onEdit =
        ({
          required sessionId,
          required filePath,
          required oldString,
          required newString,
          cwd,
          replaceAll = false,
          cancel,
        }) async {
          editCalls++;
          return (
            content: const [
              {'type': 'text', 'text': 'edited'},
            ],
            path: filePath,
            isError: false,
            created: false,
            originalFile: oldString,
            structuredPatch: const <Map<String, Object?>>[],
          );
        };
    client.onWrite =
        ({
          required sessionId,
          required filePath,
          required content,
          cwd,
          cancel,
        }) async {
          writeCalls++;
          return (
            content: const [
              {'type': 'text', 'text': 'written'},
            ],
            path: filePath,
            isError: false,
            created: true,
            originalFile: null,
            structuredPatch: const <Map<String, Object?>>[],
          );
        };

    final events = <String>[];
    final finishes = <RemoteMcpCallResult>[];
    final server = RemoteMcpServer(
      host: 'devbox',
      remoteCwd: '/srv/repo',
      sessionId: 's-deny',
      client: client,
      callbacks: _callbacks(
        approvesAll: true,
        beforeEdit: (path) async {
          events.add('before:$path');
          return 'Blocked edit to "$path": locked by worker "backend".';
        },
        afterEdit: (path) async => events.add('after:$path'),
        onFinish: finishes.add,
      ),
    );
    addTearDown(server.close);

    final editResp = await server.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'Edit',
        'arguments': {
          'file_path': 'lib/locked.dart',
          'old_string': 'a',
          'new_string': 'b',
        },
      },
    });
    final editResult = editResp!['result']! as Map;
    expect(editResult['isError'], isTrue);
    expect(
      ((editResult['content'] as List).first as Map)['text'],
      contains('locked by worker "backend"'),
    );
    expect(editCalls, 0);
    expect(finishes.last.isError, isTrue);

    final writeResp = await server.handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {
        'name': 'Write',
        'arguments': {'file_path': 'lib/locked.dart', 'content': 'new'},
      },
    });
    final writeResult = writeResp!['result']! as Map;
    expect(writeResult['isError'], isTrue);
    expect(
      ((writeResult['content'] as List).first as Map)['text'],
      contains('locked by worker "backend"'),
    );
    expect(writeCalls, 0);
    expect(events, [
      'before:/srv/repo/lib/locked.dart',
      'before:/srv/repo/lib/locked.dart',
    ]);
  });
}
