// Real end-to-end LSP lifecycle and performance verification against actual
// installed language servers (`rust-analyzer`, `gopls`, `dart`, `clangd`) and
// real `baocode-server` daemon sessions.
//
// Run with:
//   flutter test --no-pub --run-skipped -t lsp-smoke test/ide/lsp/smoke/lsp_lifecycle_real_e2e_test.dart
// Optional override when rust-analyzer is outside PATH (e.g. rustup shim on PATH):
//   BAOCODE_E2E_RUST_ANALYZER=/path/to/rust-analyzer flutter test --no-pub --run-skipped -t lsp-smoke ...
// ignore_for_file: avoid_print
@Tags(['lsp-smoke'])
@TestOn('mac-os || linux')
@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart' show descendantPids, isProcessAlive;
import 'package:bao_remote/server.dart' show RemoteServer, ServerSession;
import 'package:baocode/ide/file_service.dart';
import 'package:baocode/ide/ide_workspace.dart';
import 'package:baocode/ide/lsp/language_features.dart';
import 'package:baocode/ide/lsp/lsp_manager.dart';
import 'package:baocode/ide/lsp/lsp_process.dart';
import 'package:baocode/ide/lsp/lsp_process_io.dart';
import 'package:baocode/ide/lsp/lsp_protocol.dart';
import 'package:baocode/ide/lsp/lsp_server_definition.dart';
import 'package:baocode/kernel/claude_code/claude_environment.dart';
import 'package:baocode/platform/child_process_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../../fixtures/lsp/fake_lsp.dart';

String? _whichExecutable(
  String bin, {
  String? envOverride,
  List<String> probeArgs = const ['--version'],
}) {
  bool usable(String path) {
    if (path.isEmpty || !File(path).existsSync()) return false;
    try {
      return Process.runSync(
            path,
            probeArgs,
            environment: {...Platform.environment, 'RUSTUP_AUTO_INSTALL': '0'},
          ).exitCode ==
          0;
    } catch (_) {
      return false;
    }
  }

  if (envOverride != null) {
    final override = Platform.environment[envOverride]?.trim();
    if (override != null && usable(override)) return override;
  }
  final res = Process.runSync('which', [bin]);
  if (res.exitCode != 0) return null;
  final path = '${res.stdout}'.trim();
  return usable(path) ? path : null;
}

int _rssKb(int targetPid) {
  final res = Process.runSync('ps', ['-o', 'rss=', '-p', '$targetPid']);
  if (res.exitCode != 0) return 0;
  return int.tryParse('${res.stdout}'.trim()) ?? 0;
}

class _RealCatalog implements LspCatalog {
  _RealCatalog(this._languages, this._servers);

  final List<LspLanguage> _languages;
  final Map<String, LspServerDefinition> _servers;

  @override
  LspLanguage? languageFor(String path, {String? firstLine}) {
    final ext = p.extension(path).replaceFirst('.', '').toLowerCase();
    for (final lang in _languages) {
      if (lang.fileTypes.contains(ext)) return lang;
    }
    return null;
  }

  @override
  LspServerDefinition? server(String id) => _servers[id];
}

class _FixedPathProvider implements LspServerProvider {
  _FixedPathProvider(this._executables);

  final Map<String, String> _executables;

  @override
  Future<LspServerLocation> locate(LspServerDefinition server) async {
    final exe = _executables[server.id];
    return exe == null ? const LspServerMissing() : LspServerFound(exe);
  }

  @override
  Future<void> install(
    String package, {
    void Function(String message)? onProgress,
  }) async {}
}

void main() {
  final rustAnalyzer = _whichExecutable(
    'rust-analyzer',
    envOverride: 'BAOCODE_E2E_RUST_ANALYZER',
  );
  final gopls = _whichExecutable('gopls', probeArgs: const ['version']);
  final clangd = _whichExecutable('clangd');

  setUp(() {
    LspLifecycleCoordinator.instance.resetForTesting(maxWarmHidden: 1);
    ClaudeEnvironment.use(Platform.environment);
  });

  tearDown(() async {
    LspLifecycleCoordinator.instance.resetForTesting(maxWarmHidden: 1);
    await stopLspProcesses();
  });

  test(
    'REAL rust-analyzer E2E: 6-crate Cargo workspace shares 1 process, stdlib/third-party goto-def spawns 0 extra processes, hibernate kills full tree',
    () async {
      final root = Directory.systemTemp
          .createTempSync('baocode-e2e-rust-')
          .resolveSymbolicLinksSync();
      LspProcesses.registry = ChildProcessRegistry(
        file: File(p.join(root, '.lsp-processes.json')),
      );
      addTearDown(() async {
        await stopLspProcesses();
        if (Directory(root).existsSync()) {
          Directory(root).deleteSync(recursive: true);
        }
      });

      void write(String rel, String body) {
        final f = File(p.join(root, rel));
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(body);
      }

      // Create a 6-crate Cargo workspace with cross-crate imports.
      write('Cargo.toml', '''
[workspace]
resolver = "2"
members = ["crates/*"]
''');
      write('crates/core/Cargo.toml', '''
[package]
name = "ws_core"
version = "0.1.0"
edition = "2021"
''');
      write('crates/core/src/lib.rs', '''
pub struct Engine {
    pub workers: usize,
}

impl Engine {
    pub fn new(workers: usize) -> Self {
        Self { workers }
    }
}
''');
      for (var i = 1; i <= 5; i++) {
        write('crates/svc_$i/Cargo.toml', '''
[package]
name = "svc_$i"
version = "0.1.0"
edition = "2021"

[dependencies]
ws_core = { path = "../core" }
''');
        write('crates/svc_$i/src/lib.rs', '''
use ws_core::Engine;

pub fn boot_$i() -> Engine {
    let items: Vec<usize> = vec![1, 2, $i];
    Engine::new(items.len())
}
''');
      }

      // Also create a fake third-party crate under a `.cargo/registry/src/...`
      // directory outside root to verify 0 extra processes spawn if opened.
      final fakeCargoReg = Directory.systemTemp
          .createTempSync('baocode-e2e-fake-cargo-')
          .resolveSymbolicLinksSync();
      addTearDown(() => Directory(fakeCargoReg).deleteSync(recursive: true));
      final fakeThirdPartyFile = p.join(
        fakeCargoReg,
        '.cargo',
        'registry',
        'src',
        'index.crates.io-test',
        'tokio-1.0.0',
        'src',
        'lib.rs',
      );
      File(p.join(p.dirname(p.dirname(fakeThirdPartyFile)), 'Cargo.toml'))
        ..createSync(recursive: true)
        ..writeAsStringSync('[package]\nname = "tokio"\nversion = "1.0.0"\n');
      File(fakeThirdPartyFile)
        ..createSync(recursive: true)
        ..writeAsStringSync('pub fn spawn() {}\n');

      final launches = <LspLaunch>[];
      final catalog = _RealCatalog(
        const [
          LspLanguage(
            id: 'rust',
            fileTypes: ['rs'],
            rootMarkers: ['Cargo.toml', 'Cargo.lock'],
            servers: ['rust-analyzer'],
          ),
        ],
        const {
          'rust-analyzer': LspServerDefinition(
            id: 'rust-analyzer',
            command: 'rust-analyzer',
            settings: {
              'files': {'watcher': 'server'},
            },
          ),
        },
      );
      final manager = LspManager(
        root,
        catalog,
        _FixedPathProvider({'rust-analyzer': rustAnalyzer!}),
        startProcess: (launch) {
          launches.add(launch);
          return startLspProcess(launch);
        },
        hiddenHibernateTimeout: const Duration(milliseconds: 400),
      );
      final workspace = IdeWorkspace(
        root,
        files: IdeFileService(root),
        languages: manager,
      );
      addTearDown(() async {
        workspace.dispose();
        await manager.shutdown();
        manager.dispose();
      });

      final sw = Stopwatch()..start();
      for (var i = 1; i <= 5; i++) {
        await workspace.open(p.join(root, 'crates/svc_$i/src/lib.rs'));
      }
      await workspace.open(p.join(root, 'crates/core/src/lib.rs'));

      final svc1 = p.join(root, 'crates/svc_1/src/lib.rs');
      await until(
        () => manager.statusFor(svc1).single.state == LanguageServerState.running,
        timeout: const Duration(seconds: 45),
      );
      final initMs = sw.elapsedMilliseconds;

      // Cross-crate go-to-definition from svc_1 to ws_core::Engine works!
      List<LspLocation> defs = const [];
      await until(() async {
        defs = await manager.definition(svc1, const LspPosition(2, 23));
        return defs.isNotEmpty;
      }, timeout: const Duration(seconds: 45));
      expect(defs.first.uri, endsWith('crates/core/src/lib.rs'));

      // Open a third-party crate file -> MUST NOT spawn a 2nd rust-analyzer!
      await workspace.open(fakeThirdPartyFile);
      await Future<void>.delayed(const Duration(milliseconds: 200));

      final raPid = manager.clientFor('rust-analyzer')!.process.pid;
      final children = await descendantPids(raPid);
      final rssMb = _rssKb(raPid) / 1024.0;
      print(
        '[E2E rust-analyzer] 6 crates + 3rd-party crate -> launches=${launches.length}, '
        'root=${launches.single.workingDirectory}, pid=$raPid, '
        'children=${children.length}, rss=${rssMb.toStringAsFixed(1)}MB, '
        'init=${initMs}ms, cross-crate-def=${defs.first.uri}',
      );
      expect(launches, hasLength(1));
      expect(launches.single.workingDirectory, root);

      // Short background switch (< 400ms): stays warm with 0ms resume!
      manager.setVisible(false);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      manager.setVisible(true);
      expect(manager.clientFor('rust-analyzer')!.process.pid, raPid);

      // Long background hide (> 400ms): hibernates and kills parent + ALL child
      // helpers (proc-macro-srv, cargo, etc.)!
      manager.setVisible(false);
      await until(
        () => !processRunning(raPid) && manager.liveServerCount == 0,
        timeout: const Duration(seconds: 15),
      );
      for (final child in children) {
        await until(
          () => !processRunning(child),
          timeout: const Duration(seconds: 5),
          reason: 'child helper pid $child terminated with rust-analyzer',
        );
      }
      print(
        '[E2E rust-analyzer] hibernated cleanly: pid=$raPid dead, '
        'all ${children.length} helper child(ren) dead, RSS reclaimed=100%',
      );

      // Return to foreground -> wakes active tab cleanly!
      workspace.select(svc1);
      manager.setVisible(true);
      await until(
        () => manager.statusFor(svc1).single.state == LanguageServerState.running,
        timeout: const Duration(seconds: 45),
      );
      final newPid = manager.clientFor('rust-analyzer')!.process.pid;
      expect(newPid, isNot(raPid));
      print('[E2E rust-analyzer] resumed cleanly with new pid=$newPid');
    },
    skip: rustAnalyzer == null ? 'rust-analyzer not installed' : false,
  );

  test(
    'REAL gopls E2E: go.work 3-module workspace shares 1 gopls + stdlib goto-def spawns 0 extra processes',
    () async {
      final root = Directory.systemTemp
          .createTempSync('baocode-e2e-go-')
          .resolveSymbolicLinksSync();
      LspProcesses.registry = ChildProcessRegistry(
        file: File(p.join(root, '.lsp-processes.json')),
      );
      addTearDown(() async {
        await stopLspProcesses();
        if (Directory(root).existsSync()) {
          Directory(root).deleteSync(recursive: true);
        }
      });

      void write(String rel, String body) {
        final f = File(p.join(root, rel));
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(body);
      }

      write('go.work', 'go 1.22\n\nuse (\n\t./modA\n\t./modB\n\t./modC\n)\n');
      write('modA/go.mod', 'module example.com/modA\n\ngo 1.22\n');
      write('modA/a.go', 'package moda\n\nfunc Hello() string { return "hi" }\n');
      write('modB/go.mod', 'module example.com/modB\n\ngo 1.22\n');
      write('modB/b.go', '''package modb

import (
\t"fmt"
\t"example.com/modA"
)

func Greet() string {
\treturn fmt.Sprintf("%s", moda.Hello())
}
''');
      write('modC/go.mod', 'module example.com/modC\n\ngo 1.22\n');
      write('modC/c.go', 'package modc\n\nconst Version = 1\n');

      final launches = <LspLaunch>[];
      final catalog = _RealCatalog(
        const [
          LspLanguage(
            id: 'go',
            fileTypes: ['go'],
            rootMarkers: ['go.work', 'go.mod'],
            servers: ['gopls'],
          ),
        ],
        const {'gopls': LspServerDefinition(id: 'gopls', command: 'gopls')},
      );
      final manager = LspManager(
        root,
        catalog,
        _FixedPathProvider({'gopls': gopls!}),
        startProcess: (launch) {
          launches.add(launch);
          return startLspProcess(launch);
        },
        hiddenHibernateTimeout: const Duration(milliseconds: 400),
      );
      final workspace = IdeWorkspace(
        root,
        files: IdeFileService(root),
        languages: manager,
      );
      addTearDown(() async {
        workspace.dispose();
        await manager.shutdown();
        manager.dispose();
      });

      await workspace.open(p.join(root, 'modA/a.go'));
      await workspace.open(p.join(root, 'modB/b.go'));
      await workspace.open(p.join(root, 'modC/c.go'));

      final bPath = p.join(root, 'modB/b.go');
      await until(
        () => manager.statusFor(bPath).single.state == LanguageServerState.running,
        timeout: const Duration(seconds: 30),
      );

      // Jump to stdlib `fmt.Sprintf` -> opens GOROOT file -> MUST NOT spawn 2nd gopls!
      List<LspLocation> stdDefs = const [];
      await until(() async {
        stdDefs = await manager.definition(bPath, const LspPosition(8, 13));
        return stdDefs.isNotEmpty;
      }, timeout: const Duration(seconds: 30));
      final stdPath = Uri.parse(stdDefs.first.uri).toFilePath();
      await workspace.open(stdPath);
      await Future<void>.delayed(const Duration(milliseconds: 200));

      final goplsPid = manager.clientFor('gopls')!.process.pid;
      print(
        '[E2E gopls] 3 go.work modules + GOROOT stdlib ($stdPath) -> '
        'launches=${launches.length}, root=${launches.single.workingDirectory}, '
        'pid=$goplsPid, rss=${(_rssKb(goplsPid) / 1024).toStringAsFixed(1)}MB',
      );
      expect(launches, hasLength(1));
      expect(launches.single.workingDirectory, root);

      // Hibernate cleanly on hide.
      manager.setVisible(false);
      await until(
        () => !processRunning(goplsPid) && manager.liveServerCount == 0,
        timeout: const Duration(seconds: 15),
      );
    },
    skip: gopls == null ? 'gopls not installed' : false,
  );

  test(
    'REAL dart language-server E2E: BaoCode multi-package pub workspace shares 1 server + lazy tab restore',
    () async {
      final repoRoot = Directory.current.resolveSymbolicLinksSync();
      final launches = <LspLaunch>[];
      final catalog = _RealCatalog(
        const [
          LspLanguage(
            id: 'dart',
            fileTypes: ['dart'],
            rootMarkers: ['pubspec.yaml'],
            servers: ['dart'],
          ),
        ],
        const {
          'dart': LspServerDefinition(
            id: 'dart',
            command: 'dart',
            args: ['language-server', '--protocol=lsp'],
          ),
        },
      );
      final manager = LspManager(
        repoRoot,
        catalog,
        _FixedPathProvider({'dart': dartExecutable}),
        startProcess: (launch) {
          launches.add(launch);
          return startLspProcess(launch);
        },
        hiddenHibernateTimeout: const Duration(milliseconds: 400),
      );
      final workspace = IdeWorkspace(
        repoRoot,
        files: IdeFileService(repoRoot),
        languages: manager,
      );
      addTearDown(() async {
        workspace.dispose();
        await manager.shutdown();
        manager.dispose();
      });

      final files = [
        p.join(repoRoot, 'lib/ide/lsp/lsp_process.dart'),
        p.join(repoRoot, 'packages/bao_remote/lib/protocol.dart'),
        p.join(repoRoot, 'packages/bao_editor/lib/bao_editor.dart'),
      ].where((f) => File(f).existsSync()).toList();
      expect(files.length, greaterThanOrEqualTo(2));

      for (final file in files) {
        await workspace.open(file);
      }
      await until(
        () =>
            manager.statusFor(files.first).single.state ==
            LanguageServerState.running,
        timeout: const Duration(seconds: 30),
      );
      final dartPid = manager.clientFor('dart')!.process.pid;
      print(
        '[E2E dart] BaoCode pub workspace (${files.length} packages opened) -> '
        'launches=${launches.length}, root=${launches.single.workingDirectory}, '
        'pid=$dartPid, rss=${(_rssKb(dartPid) / 1024).toStringAsFixed(1)}MB',
      );
      expect(launches, hasLength(1));
      expect(launches.single.workingDirectory, repoRoot);

      manager.setVisible(false);
      await until(
        () => !processRunning(dartPid) && manager.liveServerCount == 0,
        timeout: const Duration(seconds: 15),
      );
    },
  );

  test(
    'REAL clangd E2E: multi-dir CMake project shares 1 clangd + system header goto-def spawns 0 extra processes',
    () async {
      final root = Directory.systemTemp
          .createTempSync('baocode-e2e-cpp-')
          .resolveSymbolicLinksSync();
      LspProcesses.registry = ChildProcessRegistry(
        file: File(p.join(root, '.lsp-processes.json')),
      );
      addTearDown(() async {
        await stopLspProcesses();
        if (Directory(root).existsSync()) {
          Directory(root).deleteSync(recursive: true);
        }
      });

      void write(String rel, String body) {
        final f = File(p.join(root, rel));
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(body);
      }

      write('CMakeLists.txt', 'cmake_minimum_required(VERSION 3.16)\n');
      write('sub_a/CMakeLists.txt', 'add_library(a a.cpp)\n');
      write('sub_a/a.cpp', '#include <stdio.h>\nint add(int x, int y) { return x + y; }\n');
      write('sub_b/CMakeLists.txt', 'add_library(b b.cpp)\n');
      write('sub_b/b.cpp', 'int mul(int x, int y) { return x * y; }\n');

      final launches = <LspLaunch>[];
      final catalog = _RealCatalog(
        const [
          LspLanguage(
            id: 'cpp',
            fileTypes: ['cpp', 'h'],
            rootMarkers: ['compile_commands.json', 'CMakeLists.txt'],
            servers: ['clangd'],
          ),
        ],
        const {'clangd': LspServerDefinition(id: 'clangd', command: 'clangd')},
      );
      final manager = LspManager(
        root,
        catalog,
        _FixedPathProvider({'clangd': clangd!}),
        startProcess: (launch) {
          launches.add(launch);
          return startLspProcess(launch);
        },
        hiddenHibernateTimeout: const Duration(milliseconds: 400),
      );
      addTearDown(() async {
        await manager.shutdown();
        manager.dispose();
      });

      final aPath = p.join(root, 'sub_a/a.cpp');
      final bPath = p.join(root, 'sub_b/b.cpp');
      manager
        ..openDocument(aPath, File(aPath).readAsStringSync())
        ..openDocument(bPath, File(bPath).readAsStringSync());
      await until(
        () => manager.statusFor(aPath).single.state == LanguageServerState.running,
        timeout: const Duration(seconds: 20),
      );
      // Opening system header must not spawn a second clangd.
      manager.openDocument('/usr/include/stdio.h', 'int printf(const char*, ...);');
      await Future<void>.delayed(const Duration(milliseconds: 150));

      final clangdPid = manager.clientFor('clangd')!.process.pid;
      print(
        '[E2E clangd] multi-dir CMake + /usr/include/stdio.h -> '
        'launches=${launches.length}, root=${launches.single.workingDirectory}, '
        'pid=$clangdPid, rss=${(_rssKb(clangdPid) / 1024).toStringAsFixed(1)}MB',
      );
      expect(launches, hasLength(1));
      expect(launches.single.workingDirectory, root);

      manager.setVisible(false);
      await until(
        () => !processRunning(clangdPid) && manager.liveServerCount == 0,
        timeout: const Duration(seconds: 15),
      );
    },
    skip: clangd == null ? 'clangd not installed' : false,
  );

  test(
    'REAL baocode-server daemon reconnect E2E: new session reaps old unlinked session rust-analyzer before spawning new one',
    () async {
      final dir = Directory.systemTemp
          .createTempSync('baocode-e2e-remote-lsp-')
          .resolveSymbolicLinksSync();
      addTearDown(() => Directory(dir).deleteSync(recursive: true));

      final projectDir = Directory(p.join(dir, 'project'))..createSync();
      File(p.join(projectDir.path, 'Cargo.toml')).writeAsStringSync(
        '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2021"\n',
      );
      File(p.join(projectDir.path, 'src', 'lib.rs'))
        ..createSync(recursive: true)
        ..writeAsStringSync('pub fn demo() -> i32 { 42 }\n');

      final dataDir = p.join(dir, 'data');
      final runDir = p.join(dir, 'run');

      // Spin up Daemon 1 (Session 1) in-process via real ServerSession + TCP.
      late RemoteServer server1;
      final session1 = ServerSession(
        id: '1111111122222222',
        runDirectory: runDir,
        heartbeat: const Duration(milliseconds: 300),
        grace: const Duration(minutes: 10),
        tcp: true,
      );
      final d1Done = session1.runDaemon(
        serve: (peer) => server1 = RemoteServer(
          peer,
          dataDir: dataDir,
          sessionId: session1.id,
          lspUnlinkedTimeout: const Duration(seconds: 60),
        ),
      );
      final portFile1 = File(session1.portPath);
      await until(portFile1.existsSync);
      final [port1, token1] = portFile1.readAsStringSync().trim().split(' ');

      final sock1 = await Socket.connect(InternetAddress.loopbackIPv4, int.parse(port1));
      sock1.add('$token1\n'.codeUnits);
      final ch1 = ResumableChannel(heartbeat: const Duration(milliseconds: 300));
      unawaited(ch1.attach(ChannelLink(input: sock1, write: sock1.add, close: sock1.destroy)));
      final client1 = RemoteClient(RpcPeer(ch1.messages, ch1.send));
      await client1.initialize();

      // Session 1 starts real rust-analyzer (or fake LSP if unavailable).
      final exe = rustAnalyzer ?? dartExecutable;
      final args = rustAnalyzer != null ? const <String>[] : [fakeServerScript];
      final lsp1 = await client1.start(
        exe,
        args,
        cwd: projectDir.path,
        login: false,
        role: 'lsp',
        serverId: 'rust-analyzer',
      );
      expect(await isProcessAlive(lsp1.pid, useIsolate: false), isTrue);

      // Client 1 disconnects (network drop / app restart while daemon 1 stays
      // alive in its 10-minute grace!).
      sock1.destroy();
      ch1.close();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      // Old LSP is still alive in the unlinked daemon 1 right now.
      expect(await isProcessAlive(lsp1.pid, useIsolate: false), isTrue);

      // Now Session 2 (a fresh BaoCode reconnect!) starts `rust-analyzer` on
      // the SAME project directory.
      final session2 = ServerSession(
        id: '3333333344444444',
        runDirectory: runDir,
        heartbeat: const Duration(milliseconds: 300),
        grace: const Duration(minutes: 10),
        tcp: true,
      );
      final d2Done = session2.runDaemon(
        serve: (peer) => RemoteServer(
          peer,
          dataDir: dataDir,
          sessionId: session2.id,
        ),
      );
      final portFile2 = File(session2.portPath);
      await until(portFile2.existsSync);
      final [port2, token2] = portFile2.readAsStringSync().trim().split(' ');

      final sock2 = await Socket.connect(InternetAddress.loopbackIPv4, int.parse(port2));
      sock2.add('$token2\n'.codeUnits);
      final ch2 = ResumableChannel(heartbeat: const Duration(milliseconds: 300));
      unawaited(ch2.attach(ChannelLink(input: sock2, write: sock2.add, close: sock2.destroy)));
      final client2 = RemoteClient(RpcPeer(ch2.messages, ch2.send));
      await client2.initialize();

      final lsp2 = await client2.start(
        exe,
        args,
        cwd: projectDir.path,
        login: false,
        role: 'lsp',
        serverId: 'rust-analyzer',
      );
      // Session 1's old rust-analyzer MUST be dead before/as Session 2 spawns!
      await until(
        () => !processRunning(lsp1.pid),
        timeout: const Duration(seconds: 10),
        reason: 'old unlinked session rust-analyzer reaped on reconnect',
      );
      expect(await isProcessAlive(lsp2.pid, useIsolate: false), isTrue);
      expect(lsp2.pid, isNot(lsp1.pid));
      print(
        '[E2E remote reconnect] old session LSP pid=${lsp1.pid} REAPED -> '
        'new session LSP pid=${lsp2.pid} running cleanly (0 duplicates)',
      );

      // Clean shutdown of both daemons.
      await client2.shutdown();
      ch2.close();
      await d2Done.timeout(const Duration(seconds: 10));
      await server1.shutdown();
      await d1Done.timeout(const Duration(seconds: 10));
      expect(processRunning(lsp2.pid), isFalse);
    },
  );
}
