@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart' show ClaudeEnvironment;
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/remote/remote_claude.dart';
import 'package:baocode/remote/remote_location.dart';
import 'package:baocode/remote/remote_plugin_host.dart';
import 'package:baocode/remote/remote_skills.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'remote_harness.dart';

class _FakeRuntimeAssets implements PluginRuntimeAssets {
  _FakeRuntimeAssets(this._paths);

  final KernelHostRuntimePaths _paths;

  @override
  Future<KernelHostRuntimePaths?> ensureExtracted() async => _paths;

  @override
  Future<List<CatalogEntry>> loadCatalog() async => const [];

  @override
  Future<String?> ensureCatalogIcons() async => null;

  @override
  Future<void> extractBundledPlugin(String id, String destDir) async {}
}

class _InlineChannel implements PluginTransportChannel {
  _InlineChannel({
    required this.stdoutLines,
    required this.stderrLines,
    required this.exitCode,
    required this.onWrite,
    required this.onClose,
  });

  @override
  final Stream<String> stdoutLines;

  @override
  final Stream<String> stderrLines;

  @override
  final Future<int> exitCode;

  final void Function(String line) onWrite;
  final Future<void> Function() onClose;

  @override
  void writeLine(String line) => onWrite(line);

  @override
  Future<void> close() => onClose();
}

Future<Map<String, Object?>> _postMcp(
  Map<String, Object?> entry,
  Map<String, Object?> message,
) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse(entry['url']! as String));
    req.headers.contentType = ContentType.json;
    final headers = (entry['headers'] as Map?)?.cast<String, String>() ?? {};
    for (final header in headers.entries) {
      req.headers.set(header.key, header.value);
    }
    final bytes = utf8.encode(jsonEncode(message));
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close();
    expect(resp.statusCode, HttpStatus.ok);
    return jsonDecode(await utf8.decodeStream(resp)) as Map<String, Object?>;
  } finally {
    client.close(force: true);
  }
}

void main() {
  late Directory temp;
  late Directory remoteHome;
  late Directory remoteProj;
  late Directory extraDir;
  late RemoteHarness harness;
  late SshHosts hosts;
  late RemotePluginHost pluginHost;
  late IoKernelPluginManager manager;
  late HttpServer upstreamMcp;
  late List<Map<String, Object?>> capturedCreates;
  late int localChannelStarts;
  late List<String> openChannelCalls;
  late List<int> forwardedRemotePorts;

  final previousHosts = SshHosts.instance;
  final previousManager = KernelPluginManager.current;
  final previousPluginHost = RemotePluginHost.instance;
  final previousSkillsSetting = RemoteSkillsSetting.current;

  List<Map<String, Object?>> sentRpc() => [
    for (final line in harness.sent)
      if (jsonDecode(line) case {'method': String()} && final Map m)
        m.cast<String, Object?>(),
  ];

  setUp(() async {
    final prevHttp = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevHttp);

    temp = Directory.systemTemp.createTempSync('baocode-remote-routing-');
    remoteHome = Directory(p.join(temp.path, 'rhome'))..createSync();
    remoteProj = Directory(p.join(remoteHome.path, 'proj'))..createSync();
    extraDir = Directory(p.join(remoteHome.path, 'shared'))..createSync();
    File(p.join(remoteProj.path, 'CLAUDE.md'))
        .writeAsStringSync('REMOTE_CLAUDE_RULE');
    File(p.join(remoteProj.path, 'hello.txt')).writeAsStringSync('hello world');

    upstreamMcp = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstreamMcp.listen((req) async {
      final msg =
          jsonDecode(await utf8.decodeStream(req)) as Map<String, Object?>;
      final id = msg['id'];
      if (id == null) {
        req.response.statusCode = HttpStatus.accepted;
        await req.response.close();
        return;
      }
      final reply = switch (msg['method']) {
        'initialize' => {
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'protocolVersion': '2025-06-18',
            'capabilities': {'tools': <String, Object?>{}},
          },
        },
        'tools/list' => {
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'tools': [
              {'name': 'ping_${req.uri.path.replaceAll('/', '_')}'},
            ],
          },
        },
        _ => {
          'jsonrpc': '2.0',
          'id': id,
          'result': {'ok': true},
        },
      };
      final bytes = utf8.encode(jsonEncode(reply));
      req.response.headers
        ..contentType = ContentType.json
        ..contentLength = bytes.length;
      req.response.add(bytes);
      await req.response.close();
    });

    File(p.join(remoteHome.path, '.claude.json')).writeAsStringSync(
      jsonEncode({
        'mcpServers': {
          'rmcp': {
            'type': 'http',
            'url': 'http://127.0.0.1:${upstreamMcp.port}/a',
          },
          'rmcp2': {
            'type': 'http',
            'url': 'http://127.0.0.1:${upstreamMcp.port}/b',
          },
          // Must be excluded so the desktop internal `remote` server wins.
          'remote': {
            'type': 'http',
            'url': 'http://127.0.0.1:${upstreamMcp.port}/shadow',
          },
        },
      }),
    );

    ClaudeEnvironment.use({'HOME': remoteHome.path});
    RemoteSkillsSetting.current = () => false;

    harness = await RemoteHarness.start();
    hosts = SshHosts(
      connect: (target, {onProgress}) async =>
          SshConnection.over(target, harness.client),
    );
    SshHosts.instance = hosts;

    final runtimeDir = Directory(p.join(temp.path, 'runtime'))..createSync();
    for (final name in ['runner.js', 'sdk.js', 'acp.js']) {
      File(p.join(runtimeDir.path, name)).writeAsStringSync('');
    }
    final runtimeAssets = _FakeRuntimeAssets(
      KernelHostRuntimePaths(
        directory: runtimeDir.path,
        version: 'test',
        runnerPath: p.join(runtimeDir.path, 'runner.js'),
        sdkPath: p.join(runtimeDir.path, 'sdk.js'),
        acpPath: p.join(runtimeDir.path, 'acp.js'),
      ),
    );

    final pkg = Directory(p.join(temp.path, 'demo-pkg'))..createSync();
    File(p.join(pkg.path, 'src', 'index.ts'))
      ..createSync(recursive: true)
      ..writeAsStringSync('export default {};');
    File(p.join(pkg.path, 'package.json')).writeAsStringSync(
      jsonEncode({
        'name': 'demo-pkg',
        'version': '0.1.0',
        'main': './src/index.ts',
        'baocode': {
          'type': 'kernel',
          'apiVersion': 2,
          'id': 'demo',
          'label': 'Demo',
          // Explicitly false to confirm ALL local plugins run on SSH.
          'supportsRemote': false,
        },
      }),
    );

    capturedCreates = [];
    localChannelStarts = 0;
    openChannelCalls = [];
    forwardedRemotePorts = [];

    manager = IoKernelPluginManager(
      secrets: MemorySecretStore(),
      kernelsDir: p.join(temp.path, 'kernels'),
      dataDir: p.join(temp.path, 'pdata'),
      logsDir: p.join(temp.path, 'plogs'),
      runtimeAssets: runtimeAssets,
      environment: () async => {'HOME': temp.path},
      channelFactoryFor: (_) => (_) async {
        localChannelStarts++;
        final out = StreamController<String>.broadcast();
        final err = StreamController<String>.broadcast();
        final exitCode = Completer<int>();
        return _InlineChannel(
          stdoutLines: out.stream,
          stderrLines: err.stream,
          exitCode: exitCode.future,
          onWrite: (line) {
            final msg = jsonDecode(line) as Map<String, Object?>;
            final reqId = msg['id'];
            if (reqId == null) return;
            switch (msg['method']) {
              case 'initialize':
                out.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': reqId,
                    'result': {'protocolVersion': 2, 'capabilities': const []},
                  }),
                );
              case 'session/create':
                capturedCreates.add(
                  (msg['params'] as Map).cast<String, Object?>(),
                );
                out.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': reqId,
                    'result': {'sessionId': 'local-s1'},
                  }),
                );
              case 'session/send':
                final params = (msg['params'] as Map).cast<String, Object?>();
                final turn = (params['turn'] as Map).cast<String, Object?>();
                out.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': reqId,
                    'result': <String, Object?>{},
                  }),
                );
                out.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'method': 'session/event',
                    'params': {
                      'instanceId': params['instanceId'],
                      'event': {
                        'type': 'turnEnded',
                        'turnId': turn['id'],
                      },
                    },
                  }),
                );
              default:
                out.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': reqId,
                    'result': <String, Object?>{},
                  }),
                );
            }
          },
          onClose: () async {
            if (!exitCode.isCompleted) exitCode.complete(0);
            if (!out.isClosed) await out.close();
            if (!err.isClosed) await err.close();
          },
        );
      },
    );
    await manager.initialize();
    await manager.install(LocalPluginSource(pkg.path, link: true));

    pluginHost = _SpyRemotePluginHost(
      hosts: hosts,
      manager: () => manager,
      runtimeAssets: runtimeAssets,
      dataDir: p.join(temp.path, 'host-data'),
      onOpenChannel: (h, id) => openChannelCalls.add('$h:$id'),
      onForwardLoopback: forwardedRemotePorts.add,
    );
    manager.remoteBridge = pluginHost;
    RemotePluginHost.instance = pluginHost;
    KernelPluginManager.current = manager;
  });

  tearDown(() async {
    KernelPluginManager.current = previousManager;
    RemotePluginHost.instance = previousPluginHost;
    SshHosts.instance = previousHosts;
    RemoteSkillsSetting.current = previousSkillsSetting;
    ClaudeEnvironment.use(null);
    await pluginHost.dispose();
    await manager.disposeAll();
    manager.dispose();
    await hosts.closeAll();
    await harness.close();
    await upstreamMcp.close(force: true);
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('routes remote plugin locally with scratch dir, remote MCP, forwarded user MCPs, brief, session persistence, and cleanup', () async {
    final location = RemoteLocation.of('dev', remoteProj.path);
    final extraLocation = RemoteLocation.of('dev', extraDir.path);
    final transport = await startClaude(
      ClaudeLaunch(
        cwd: location,
        pluginId: 'demo',
        resume: 'sess-routing-1',
        directories: [extraLocation],
        readable: [extraLocation],
        instructions: 'USER_NOTE',
      ),
    );

    final done = transport.messages.firstWhere((m) => m['type'] == 'result');
    transport.write({
      'type': 'user',
      'uuid': 'u1',
      'message': {'role': 'user', 'content': 'hi'},
    });
    await done.timeout(const Duration(seconds: 5));

    // Plugin ran locally; remote plugin runtime was never started.
    expect(localChannelStarts, 1);
    expect(openChannelCalls, isEmpty);
    final methods = sentRpc().map((r) => r['method']).toList();
    expect(methods, isNot(contains(RemoteProtocol.pluginStart)));
    expect(methods, isNot(contains(RemoteProtocol.pluginStatus)));

    // Scratch cwd is local, empty, and isolated from remoteProj.
    final create = capturedCreates.single;
    final scratchCwd = create['cwd']! as String;
    expect(scratchCwd.startsWith('ssh://'), isFalse);
    expect(scratchCwd, isNot(remoteProj.path));
    expect(Directory(scratchCwd).existsSync(), isTrue);
    expect(Directory(scratchCwd).listSync(), isEmpty);

    // Local built-ins & additional directories/readable suppressed.
    final workspace = (create['workspace'] as Map?)?.cast<String, Object?>();
    expect(workspace?['tools'], isEmpty);
    final brief = (create['brief']! as Map).cast<String, Object?>();
    expect(brief['directories'], isEmpty);
    expect(brief['readable'], isEmpty);
    expect(brief['text'], contains('REMOTE_CLAUDE_RULE'));
    expect(brief['instructions'], contains('USER_NOTE'));
    expect(brief['instructions'], contains(remoteProj.path));
    expect(brief['instructions'], contains(extraDir.path));
    expect(brief['instructions'], contains('scratch'));

    // plugin.mcpOpen received strict: false (omitted on the wire when false,
    // derived from original launch.tools == null) and excluded `remote`.
    final openReq = sentRpc().lastWhere(
      (r) => r['method'] == RemoteProtocol.pluginMcpOpen,
    );
    final openParams = (openReq['params']! as Map).cast<String, Object?>();
    expect(openParams['strict'], isNot(isTrue));
    expect(openParams['excludeServers'], contains('remote'));

    // MCP servers include internal `remote` + forwarded `rmcp` and `rmcp2`.
    final servers = {
      for (final raw in (create['mcpServers']! as List))
        ((raw as Map)['name']! as String): raw.cast<String, Object?>(),
    };
    expect(servers.keys, unorderedEquals(['remote', 'rmcp', 'rmcp2']));

    // Internal `remote` MCP exposes exactly Read, Edit, Write, Bash, TaskStop,
    // and reads the remote file.
    final remoteListed = await _postMcp(servers['remote']!, {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/list',
    });
    expect(
      ((remoteListed['result']! as Map)['tools']! as List)
          .map((t) => (t as Map)['name'])
          .toList(),
      ['Read', 'Edit', 'Write', 'Bash', 'TaskStop'],
    );
    final readResp = await _postMcp(servers['remote']!, {
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {
        'name': 'Read',
        'arguments': {'file_path': 'hello.txt'},
      },
    });
    final readText =
        (((readResp['result']! as Map)['content']! as List).first
            as Map)['text'];
    expect(readText, contains('hello world'));

    // `rmcp` and `rmcp2` share one forwarded ephemeral loopback port (different
    // from the remote `McpHttpServer` port) and work with preserved headers.
    expect(forwardedRemotePorts, hasLength(1));
    final rmcpUri = Uri.parse(servers['rmcp']!['url']! as String);
    final rmcp2Uri = Uri.parse(servers['rmcp2']!['url']! as String);
    expect(rmcpUri.host, '127.0.0.1');
    expect(rmcp2Uri.host, '127.0.0.1');
    expect(rmcpUri.port, rmcp2Uri.port);
    expect(rmcpUri.port, isNot(forwardedRemotePorts.single));
    final userListed = await _postMcp(servers['rmcp']!, {
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/list',
    });
    expect(
      (((userListed['result']! as Map)['tools']! as List).first
          as Map)['name'],
      'ping__a',
    );

    // Closing cleans up tool session, remote MCP session, forwarded port, and
    // flushes remote session JSONL.
    transport.close();
    await transport.exited.timeout(const Duration(seconds: 5));
    await until(
      () {
        final m = sentRpc().map((r) => r['method']).toSet();
        return m.contains(RemoteProtocol.toolCloseSession) &&
            m.contains(RemoteProtocol.pluginMcpClose);
      },
    );
    await expectLater(
      () => _postMcp(servers['rmcp']!, {
        'jsonrpc': '2.0',
        'id': 4,
        'method': 'tools/list',
      }),
      throwsA(isA<SocketException>()),
    );
    final stored = await harness.client.claudeReadRaw(
      remoteProj.path,
      'sess-routing-1',
    );
    expect(stored, isNotNull);
    expect(stored!.text, contains('hi'));

    // Reopening the same `(host, remoteProj)` reuses the scratch directory.
    final reopened = await startClaude(
      ClaudeLaunch(cwd: location, pluginId: 'demo', resume: 'sess-routing-1'),
    );
    final done2 = reopened.messages.firstWhere((m) => m['type'] == 'result');
    reopened.write({
      'type': 'user',
      'uuid': 'u2',
      'message': {'role': 'user', 'content': 'again'},
    });
    await done2.timeout(const Duration(seconds: 5));
    expect(capturedCreates.last['cwd'], scratchCwd);
    reopened.close();
    await reopened.exited.timeout(const Duration(seconds: 5));
  });

  test('cleans up remote tool session when startPluginTransport fails', () async {
    final location = RemoteLocation.of('dev', remoteProj.path);
    await expectLater(
      startClaude(ClaudeLaunch(cwd: location, pluginId: 'missing-plugin')),
      throwsA(isA<ClaudeUnavailable>()),
    );
    expect(localChannelStarts, 0);
    await until(
      () => sentRpc().any((r) => r['method'] == RemoteProtocol.toolCloseSession),
    );
  });

  test('RemotePluginHost.createSessionBridge writeHandoff writes incrementing files under remote dataDir', () async {
    final bridge = pluginHost.createSessionBridge(
      'dev',
      ClaudeLaunch(cwd: RemoteLocation.of('dev', remoteProj.path)),
      sessionId: 'sess-h1',
    );
    addTearDown(bridge.close);

    final first = await bridge.writeHandoff('# Handoff 1');
    final second = await bridge.writeHandoff('# Handoff 2');
    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(first, endsWith('handoff-1.md'));
    expect(second, endsWith('handoff-2.md'));
    expect(File(first!).readAsStringSync(), '# Handoff 1');
    expect(File(second!).readAsStringSync(), '# Handoff 2');
  });

  test('leaves pluginId == null routed to RemoteClaudeTransport unchanged', () async {
    final location = RemoteLocation.of('dev', remoteProj.path);
    var claudeStartCalled = false;
    harness.server.peer.handlers[RemoteProtocol.claudeStart] = (params, call) {
      claudeStartCalled = true;
      throw const RpcError(RpcError.internalError, 'stop');
    };
    await expectLater(
      startClaude(ClaudeLaunch(cwd: location)),
      throwsA(isA<Object>()),
    );
    expect(claudeStartCalled, isTrue);
    expect(localChannelStarts, 0);
    final methods = sentRpc().map((r) => r['method']).toSet();
    expect(methods, isNot(contains(RemoteProtocol.toolRead)));
    expect(methods, isNot(contains(RemoteProtocol.pluginMcpOpen)));
  });

  test('preserves strict mode when original launch restricts tools without userServers', () async {
    final location = RemoteLocation.of('dev', remoteProj.path);
    final transport = await startClaude(
      ClaudeLaunch(
        cwd: location,
        pluginId: 'demo',
        tools: const ['Read'],
        userServers: false,
        ownPrompt: true,
        instructions: 'BOT_PROMPT',
      ),
    );
    final done = transport.messages.firstWhere((m) => m['type'] == 'result');
    transport.write({
      'type': 'user',
      'uuid': 'u1',
      'message': {'role': 'user', 'content': 'go'},
    });
    await done.timeout(const Duration(seconds: 5));

    final openReq = sentRpc().lastWhere(
      (r) => r['method'] == RemoteProtocol.pluginMcpOpen,
    );
    expect((openReq['params']! as Map)['strict'], isTrue);
    final brief = (capturedCreates.last['brief']! as Map).cast<String, Object?>();
    expect(brief['ownPrompt'], isTrue);
    expect(brief['instructions'], contains('BOT_PROMPT'));
    expect(brief['instructions'], contains(remoteProj.path));
    final names = (capturedCreates.last['mcpServers']! as List)
        .map((s) => (s as Map)['name'])
        .toList();
    expect(names, ['remote']);

    transport.close();
    await transport.exited.timeout(const Duration(seconds: 5));
  });

  test('cleanup still closes tool session, remote MCP, and loopback forward when claude/append stalls', () async {
    final location = RemoteLocation.of('dev', remoteProj.path);
    final appendStalled = Completer<Object?>();
    harness.server.peer.handlers[RemoteProtocol.claudeAppend] = (_, _) =>
        appendStalled.future;

    final transport = await startClaude(
      ClaudeLaunch(cwd: location, pluginId: 'demo', resume: 'sess-stall'),
    );
    transport.write({
      'type': 'user',
      'uuid': 'u1',
      'message': {'role': 'user', 'content': 'hi'},
    });
    // Wait until session/create has run (turn's flushStore may stall up to 5s).
    await until(() => capturedCreates.isNotEmpty);
    final servers = {
      for (final raw in (capturedCreates.last['mcpServers']! as List))
        ((raw as Map)['name']! as String): raw.cast<String, Object?>(),
    };
    expect(servers.containsKey('rmcp'), isTrue);

    transport.close();
    await transport.exited.timeout(const Duration(seconds: 15));

    await until(() {
      final m = sentRpc().map((r) => r['method']).toSet();
      return m.contains(RemoteProtocol.toolCloseSession) &&
          m.contains(RemoteProtocol.pluginMcpClose);
    });
    await expectLater(
      () => _postMcp(servers['rmcp']!, {
        'jsonrpc': '2.0',
        'id': 9,
        'method': 'tools/list',
      }),
      throwsA(isA<SocketException>()),
    );
  });

  test('executes Write, Edit, Bash(run_in_background), and TaskStop end-to-end against RemoteServer', () async {
    final location = RemoteLocation.of('dev', remoteProj.path);
    final transport = await startClaude(
      ClaudeLaunch(
        cwd: location,
        pluginId: 'demo',
        permissionMode: 'bypassPermissions',
      ),
    );
    final done = transport.messages.firstWhere((m) => m['type'] == 'result');
    transport.write({
      'type': 'user',
      'uuid': 'u1',
      'message': {'role': 'user', 'content': 'go'},
    });
    await done.timeout(const Duration(seconds: 5));

    final remoteEntry = (capturedCreates.last['mcpServers']! as List)
        .cast<Map<Object?, Object?>>()
        .firstWhere((s) => s['name'] == 'remote')
        .cast<String, Object?>();

    // Write creates a new file with nested parents.
    final writeResp = await _postMcp(remoteEntry, {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'Write',
        'arguments': {'file_path': 'sub/created.txt', 'content': 'alpha\n'},
      },
    });
    expect((writeResp['result']! as Map)['isError'], isNull);
    final createdFile = File(p.join(remoteProj.path, 'sub', 'created.txt'));
    expect(createdFile.readAsStringSync(), 'alpha\n');

    // Edit modifies it (ReadFileState updated by Write).
    final editResp = await _postMcp(remoteEntry, {
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {
        'name': 'Edit',
        'arguments': {
          'file_path': 'sub/created.txt',
          'old_string': 'alpha',
          'new_string': 'beta',
        },
      },
    });
    expect((editResp['result']! as Map)['isError'], isNull);
    expect(createdFile.readAsStringSync(), 'beta\n');

    // Bash(run_in_background: true) returns immediately and TaskStop stops it.
    final bgResp = await _postMcp(remoteEntry, {
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {
        'name': 'Bash',
        'arguments': {'command': 'sleep 30', 'run_in_background': true},
      },
    });
    final bgResult = bgResp['result']! as Map<String, Object?>;
    expect(bgResult['isError'], isNull);
    final bgText =
        ((bgResult['content']! as List).first as Map)['text']! as String;
    final taskIdMatch = RegExp(
      r'(?:task[_ ]?id|task)\s*[:=]\s*([A-Za-z0-9_-]+)',
      caseSensitive: false,
    ).firstMatch(bgText);
    expect(taskIdMatch, isNotNull, reason: 'bgText was: $bgText');
    final taskId = taskIdMatch!.group(1)!;

    final stopResp = await _postMcp(remoteEntry, {
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'tools/call',
      'params': {
        'name': 'TaskStop',
        'arguments': {'task_id': taskId},
      },
    });
    expect((stopResp['result']! as Map)['isError'], isNull);

    transport.close();
    await transport.exited.timeout(const Duration(seconds: 5));
  });
}

class _SpyRemotePluginHost extends RemotePluginHost {
  _SpyRemotePluginHost({
    required super.hosts,
    required super.manager,
    required super.runtimeAssets,
    required super.dataDir,
    required this.onOpenChannel,
    required this.onForwardLoopback,
  });

  final void Function(String host, String pluginId) onOpenChannel;
  final void Function(int remotePort) onForwardLoopback;

  @override
  Future<PluginLoopbackForward> forwardLoopbackForHost(
    SshHost host,
    int remotePort, {
    int? localPort,
  }) {
    onForwardLoopback(remotePort);
    return super.forwardLoopbackForHost(host, remotePort, localPort: localPort);
  }

  @override
  Future<RemotePluginLaunch> openChannel(
    String hostName,
    String pluginId, {
    void Function(String stage, double? progress)? onProgress,
  }) {
    onOpenChannel(hostName, pluginId);
    return super.openChannel(hostName, pluginId, onProgress: onProgress);
  }
}
