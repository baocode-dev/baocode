@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_editor/monaco/flutter/editor_surface_controller.dart';
import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart'
    show descendantPids, killProcessTree, parseDescendantPids, stopProcessTree;
import 'package:bao_remote/server.dart' show RemoteLspRegistry, RemoteServer;
import 'package:baocode/ide/file_service.dart';
import 'package:baocode/ide/ide_workspace.dart';
import 'package:baocode/ide/lsp/language_features.dart';
import 'package:baocode/ide/lsp/lsp_manager.dart';
import 'package:baocode/ide/lsp/lsp_process.dart';
import 'package:baocode/ide/lsp/lsp_process_io.dart';
import 'package:baocode/ide/lsp/lsp_protocol.dart';
import 'package:baocode/ide/lsp/lsp_server_definition.dart';
import 'package:baocode/ide/lsp_ui/editor_language_session.dart';
import 'package:baocode/kernel/claude_code/claude_environment.dart';
import 'package:baocode/platform/child_process_registry.dart';
import 'package:baocode/remote/remote_services.dart' show RemoteLspProcess;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../../fixtures/lsp/fake_lsp.dart';

class _MultiLangCatalog implements LspCatalog {
  _MultiLangCatalog(this._languages, this._servers);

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

class _SilentProcess implements LspProcess {
  _SilentProcess({this.onMessage});

  @override
  final int pid = 1;
  final void Function(Map<String, Object?> message)? onMessage;
  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _exit = Completer<int>();
  final _buffer = <int>[];
  bool _stopped = false;
  int killCount = 0;

  @override
  bool get stopRequested => _stopped;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  void send(Map<String, Object?> msg) {
    if (_stdout.isClosed) return;
    final body = utf8.encode(jsonEncode(msg));
    _stdout.add([
      ...ascii.encode('Content-Length: ${body.length}\r\n\r\n'),
      ...body,
    ]);
  }

  @override
  void write(List<int> bytes) {
    _buffer.addAll(bytes);
    while (true) {
      final text = latin1.decode(_buffer);
      final sep = text.indexOf('\r\n\r\n');
      if (sep < 0) return;
      final match = RegExp(r'Content-Length:\s*(\d+)').firstMatch(text);
      if (match == null) return;
      final len = int.parse(match.group(1)!);
      final start = sep + 4;
      if (_buffer.length < start + len) return;
      final body = utf8.decode(_buffer.sublist(start, start + len));
      _buffer.removeRange(0, start + len);
      final msg = jsonDecode(body) as Map<String, Object?>;
      onMessage?.call(msg);
      if (msg['method'] == 'initialize') {
        send({
          'jsonrpc': '2.0',
          'id': msg['id'],
          'result': {
            'capabilities': {
              'textDocumentSync': 2,
              'hoverProvider': true,
              'definitionProvider': true,
              'completionProvider': {'triggerCharacters': ['.']},
              'codeActionProvider': true,
              'semanticTokensProvider': {
                'full': true,
                'legend': {
                  'tokenTypes': ['keyword'],
                  'tokenModifiers': <String>[],
                },
              },
            },
          },
        });
      } else if (msg['method'] == 'shutdown') {
        send({'jsonrpc': '2.0', 'id': msg['id'], 'result': null});
      } else if (msg['method'] == 'exit') {
        kill();
      }
    }
  }

  @override
  Future<void> closeStdin() async {}

  @override
  void kill({bool force = false}) {
    killCount++;
    _stopped = true;
    if (!_exit.isCompleted) _exit.complete(0);
    if (!_stdout.isClosed) unawaited(_stdout.close());
    if (!_stderr.isClosed) unawaited(_stderr.close());
  }
}

class _HibernatableProcess extends _SilentProcess
    implements HibernatableLspProcess {
  bool _hibernatedRemotely = false;

  @override
  bool get hibernatedRemotely => _hibernatedRemotely;

  @override
  bool get stopRequested => super.stopRequested || _hibernatedRemotely;

  void hibernateRemotely() {
    _hibernatedRemotely = true;
    if (!_exit.isCompleted) _exit.complete(0);
    if (!_stdout.isClosed) unawaited(_stdout.close());
    if (!_stderr.isClosed) unawaited(_stderr.close());
  }
}

class _FoundProvider implements LspServerProvider {
  @override
  Future<LspServerLocation> locate(LspServerDefinition server) async =>
      LspServerFound(server.command);

  @override
  Future<void> install(
    String package, {
    void Function(String message)? onProgress,
  }) async {}
}

void main() {
  late Directory tempDir;
  late String root;

  setUp(() {
    LspLifecycleCoordinator.instance.resetForTesting(maxWarmHidden: 1);
    tempDir = Directory.systemTemp.createTempSync('baocode-lsp-opt-');
    root = tempDir.resolveSymbolicLinksSync();
    ClaudeEnvironment.use(Platform.environment);
    LspProcesses.registry = ChildProcessRegistry(
      file: File(p.join(root, '.lsp-processes.json')),
    );
  });

  tearDown(() async {
    LspLifecycleCoordinator.instance.resetForTesting(maxWarmHidden: 1);
    await stopLspProcesses();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  void writeText(String rel, String content) {
    final file = File(p.join(root, rel));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }

  group('common-language workspace / monorepo root consolidation', () {
    test(
      'Rust Cargo workspace: 10 member crates share 1 rust-analyzer; excluded & standalone crates stay separate',
      () async {
        writeText('Cargo.toml', '''
[workspace]
resolver = "2"
# members glob
members = [
  "crates/*",
  "apps/cli",
]
exclude = ["xtask"]
''');
        writeText('Cargo.lock', '');
        for (var i = 0; i < 10; i++) {
          writeText('crates/crate_$i/Cargo.toml', '[package]\nname = "c$i"\n');
          writeText('crates/crate_$i/src/lib.rs', 'pub fn f$i() {}\n');
        }
        writeText('apps/cli/Cargo.toml', '[package]\nname = "cli"\n');
        writeText('apps/cli/src/main.rs', 'fn main() {}\n');
        writeText('xtask/Cargo.toml', '[package]\nname = "xtask"\n');
        writeText('xtask/Cargo.lock', '');
        writeText('xtask/src/main.rs', 'fn main() {}\n');

        final launches = <LspLaunch>[];
        final catalog = _MultiLangCatalog(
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
            ),
          },
        );
        final manager = LspManager(
          root,
          catalog,
          _FoundProvider(),
          startProcess: (launch) async {
            launches.add(launch);
            return _SilentProcess();
          },
        );
        addTearDown(() async {
          await manager.shutdown();
          manager.dispose();
        });

        for (var i = 0; i < 10; i++) {
          manager.openDocument(
            p.join(root, 'crates/crate_$i/src/lib.rs'),
            'pub fn f$i() {}',
          );
        }
        manager.openDocument(
          p.join(root, 'apps/cli/src/main.rs'),
          'fn main() {}',
        );
        await until(() => launches.length == 1);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        // All 11 workspace member files share ONE rust-analyzer at root.
        expect(launches, hasLength(1));
        expect(launches.single.workingDirectory, root);

        // Excluded xtask crate gets its own server at xtask/.
        manager.openDocument(
          p.join(root, 'xtask/src/main.rs'),
          'fn main() {}',
        );
        await until(() => launches.length == 2);
        expect(launches[1].workingDirectory, p.join(root, 'xtask'));
      },
    );

    test(
      'Go go.work multi-module workspace shares 1 gopls; unlisted module stays separate',
      () async {
        writeText('go.work', '''
go 1.23

use (
  ./svc-a
  ./svc-b
  ./pkg/common
)
''');
        for (final mod in ['svc-a', 'svc-b', 'pkg/common', 'tools/unlisted']) {
          writeText('$mod/go.mod', 'module example.com/$mod\n');
          writeText('$mod/main.go', 'package main\n');
        }
        final launches = <LspLaunch>[];
        final catalog = _MultiLangCatalog(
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
          _FoundProvider(),
          startProcess: (launch) async {
            launches.add(launch);
            return _SilentProcess();
          },
        );
        addTearDown(() async {
          await manager.shutdown();
          manager.dispose();
        });

        for (final mod in ['svc-a', 'svc-b', 'pkg/common']) {
          manager.openDocument(p.join(root, '$mod/main.go'), 'package main\n');
        }
        await until(() => launches.length == 1);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(launches, hasLength(1));
        expect(launches.single.workingDirectory, root);

        manager.openDocument(
          p.join(root, 'tools/unlisted/main.go'),
          'package main\n',
        );
        await until(() => launches.length == 2);
        expect(launches[1].workingDirectory, p.join(root, 'tools/unlisted'));
      },
    );

    test(
      'TypeScript/Vue pnpm monorepo shares 1 tsserver + 1 vuels across 8 packages',
      () async {
        writeText('pnpm-workspace.yaml', 'packages:\n  - "packages/*"\n');
        writeText('package.json', '{"name": "mono", "private": true}');
        for (var i = 0; i < 8; i++) {
          writeText('packages/pkg-$i/package.json', '{"name": "pkg-$i"}');
          writeText('packages/pkg-$i/tsconfig.json', '{}');
          writeText('packages/pkg-$i/src/index.ts', 'export const x = $i;');
        }
        writeText('packages/pkg-0/src/App.vue', '<template><div/></template>');

        final launches = <LspLaunch>[];
        final catalog = _MultiLangCatalog(
          const [
            LspLanguage(
              id: 'typescript',
              fileTypes: ['ts'],
              rootMarkers: ['package.json', 'tsconfig.json'],
              servers: ['typescript-language-server'],
            ),
            LspLanguage(
              id: 'vue',
              fileTypes: ['vue'],
              rootMarkers: ['package.json', 'tsconfig.json'],
              servers: ['vuels', 'typescript-language-server'],
            ),
          ],
          const {
            'typescript-language-server': LspServerDefinition(
              id: 'typescript-language-server',
              command: 'typescript-language-server',
            ),
            'vuels': LspServerDefinition(
              id: 'vuels',
              command: 'vue-language-server',
            ),
          },
        );
        final manager = LspManager(
          root,
          catalog,
          _FoundProvider(),
          startProcess: (launch) async {
            launches.add(launch);
            return _SilentProcess();
          },
        );
        addTearDown(() async {
          await manager.shutdown();
          manager.dispose();
        });

        for (var i = 0; i < 8; i++) {
          manager.openDocument(
            p.join(root, 'packages/pkg-$i/src/index.ts'),
            'export const x = $i;',
          );
        }
        manager.openDocument(
          p.join(root, 'packages/pkg-0/src/App.vue'),
          '<template><div/></template>',
        );
        await until(() => launches.length == 2);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(launches, hasLength(2));
        expect(
          launches.map((l) => (l.serverId, l.workingDirectory)).toSet(),
          {
            ('typescript-language-server', root),
            ('vuels', root),
          },
        );
      },
    );

    test(
      'Dart pub workspace, C# .sln, Python uv workspace, Elixir umbrella, PHP composer all consolidate to 1 server',
      () async {
        // Dart workspace
        writeText('dart_ws/pubspec.yaml', 'name: root\nworkspace:\n  - packages/a\n  - packages/b\n');
        writeText('dart_ws/packages/a/pubspec.yaml', 'name: a\n');
        writeText('dart_ws/packages/b/pubspec.yaml', 'name: b\n');
        // C# solution
        writeText('dotnet_ws/App.sln', '');
        writeText('dotnet_ws/Web/Web.csproj', '');
        writeText('dotnet_ws/Core/Core.csproj', '');
        // Python uv workspace
        writeText('py_ws/pyproject.toml', '[tool.uv.workspace]\nmembers = ["pkgs/*"]\n');
        writeText('py_ws/pkgs/a/pyproject.toml', '[project]\nname = "a"\n');
        writeText('py_ws/pkgs/b/pyproject.toml', '[project]\nname = "b"\n');
        // Elixir umbrella
        writeText('ex_ws/mix.exs', 'def project, do: [apps_path: "apps"]\n');
        writeText('ex_ws/apps/a/mix.exs', 'def project, do: [app: :a]\n');
        // PHP composer vs public/index.php
        writeText('php_ws/composer.json', '{}');
        writeText('php_ws/public/index.php', '<?php');

        final catalog = _MultiLangCatalog(
          const [
            LspLanguage(
              id: 'dart',
              fileTypes: ['dart'],
              rootMarkers: ['pubspec.yaml'],
              servers: ['dart'],
            ),
            LspLanguage(
              id: 'c-sharp',
              fileTypes: ['cs'],
              rootMarkers: ['*.slnx', '*.sln', '*.csproj'],
              servers: ['roslyn'],
            ),
            LspLanguage(
              id: 'python',
              fileTypes: ['py'],
              rootMarkers: ['pyproject.toml', 'setup.py'],
              servers: ['pyright'],
            ),
            LspLanguage(
              id: 'elixir',
              fileTypes: ['ex'],
              rootMarkers: ['mix.exs', 'mix.lock'],
              servers: ['elixir-ls'],
            ),
            LspLanguage(
              id: 'php',
              fileTypes: ['php'],
              rootMarkers: ['composer.json', 'index.php'],
              servers: ['intelephense'],
            ),
          ],
          const {
            'dart': LspServerDefinition(id: 'dart', command: 'dart'),
            'roslyn': LspServerDefinition(id: 'roslyn', command: 'roslyn'),
            'pyright': LspServerDefinition(id: 'pyright', command: 'pyright'),
            'elixir-ls': LspServerDefinition(
              id: 'elixir-ls',
              command: 'elixir-ls',
            ),
            'intelephense': LspServerDefinition(
              id: 'intelephense',
              command: 'intelephense',
            ),
          },
        );

        final launches = <LspLaunch>[];
        final manager = LspManager(
          root,
          catalog,
          _FoundProvider(),
          startProcess: (launch) async {
            launches.add(launch);
            return _SilentProcess();
          },
        );
        addTearDown(() async {
          await manager.shutdown();
          manager.dispose();
        });

        manager
          ..openDocument(p.join(root, 'dart_ws/packages/a/lib/a.dart'), '')
          ..openDocument(p.join(root, 'dart_ws/packages/b/lib/b.dart'), '')
          ..openDocument(p.join(root, 'dotnet_ws/Web/Program.cs'), '')
          ..openDocument(p.join(root, 'dotnet_ws/Core/Model.cs'), '')
          ..openDocument(p.join(root, 'py_ws/pkgs/a/main.py'), '')
          ..openDocument(p.join(root, 'py_ws/pkgs/b/main.py'), '')
          ..openDocument(p.join(root, 'ex_ws/apps/a/lib/a.ex'), '')
          ..openDocument(p.join(root, 'php_ws/public/index.php'), '');

        await until(() => launches.length == 5);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(launches, hasLength(5));
        expect(
          {for (final l in launches) l.serverId: l.workingDirectory},
          {
            'dart': p.join(root, 'dart_ws'),
            'roslyn': p.join(root, 'dotnet_ws'),
            'pyright': p.join(root, 'py_ws'),
            'elixir-ls': p.join(root, 'ex_ws'),
            'intelephense': p.join(root, 'php_ws'),
          },
        );
      },
    );

    test(
      'async remote root lookup caches directory/manifest probes across workspace members',
      () async {
        var statCalls = 0;
        var readCalls = 0;
        final wsFiles = <String, String>{
          '/repo/Cargo.toml': '[workspace]\nmembers = ["crates/*"]\n',
          '/repo/Cargo.lock': '',
          for (var i = 0; i < 6; i++)
            '/repo/crates/c$i/Cargo.toml': '[package]\nname = "c$i"\n',
        };
        final launches = <LspLaunch>[];
        final catalog = _MultiLangCatalog(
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
            ),
          },
        );
        final manager = LspManager(
          '/repo',
          catalog,
          _FoundProvider(),
          paths: p.posix,
          pathExists: (path) async {
            statCalls++;
            return wsFiles.containsKey(path);
          },
          readFile: (path) async {
            readCalls++;
            return wsFiles[path];
          },
          startProcess: (launch) async {
            launches.add(launch);
            return _SilentProcess();
          },
        );
        addTearDown(() async {
          await manager.shutdown();
          manager.dispose();
        });

        // Open 3 files inside each of 6 crates (18 files total).
        for (var i = 0; i < 6; i++) {
          for (var j = 0; j < 3; j++) {
            manager.openDocument(
              '/repo/crates/c$i/src/f$j.rs',
              'fn f$j() {}',
            );
          }
        }
        await until(() => launches.length == 1);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(launches, hasLength(1));
        expect(launches.single.workingDirectory, '/repo');
        // `/repo/Cargo.toml` is read at most once across all 18 files!
        expect(readCalls, 1);
        expect(statCalls, lessThan(40));
      },
    );
  });

  group('third-party dependency and external navigation protection', () {
    test(
      'opening third-party crates, rustup stdlib, go/pkg/mod, node_modules, .venv, .pub-cache NEVER spawns an LSP',
      () async {
        final launches = <LspLaunch>[];
        final openedUris = <String>[];
        final catalog = _MultiLangCatalog(
          const [
            LspLanguage(
              id: 'rust',
              fileTypes: ['rs'],
              rootMarkers: ['Cargo.toml', 'Cargo.lock'],
              servers: ['rust-analyzer'],
            ),
            LspLanguage(
              id: 'go',
              fileTypes: ['go'],
              rootMarkers: ['go.work', 'go.mod'],
              servers: ['gopls'],
            ),
            LspLanguage(
              id: 'typescript',
              fileTypes: ['ts'],
              rootMarkers: ['package.json', 'tsconfig.json'],
              servers: ['ts'],
            ),
            LspLanguage(
              id: 'python',
              fileTypes: ['py'],
              rootMarkers: ['pyproject.toml'],
              servers: ['pyright'],
            ),
            LspLanguage(
              id: 'dart',
              fileTypes: ['dart'],
              rootMarkers: ['pubspec.yaml'],
              servers: ['dart'],
            ),
          ],
          const {
            'rust-analyzer': LspServerDefinition(
              id: 'rust-analyzer',
              command: 'rust-analyzer',
            ),
            'gopls': LspServerDefinition(id: 'gopls', command: 'gopls'),
            'ts': LspServerDefinition(id: 'ts', command: 'ts'),
            'pyright': LspServerDefinition(id: 'pyright', command: 'pyright'),
            'dart': LspServerDefinition(id: 'dart', command: 'dart'),
          },
        );
        final manager = LspManager(
          '/workspace/my-app',
          catalog,
          _FoundProvider(),
          paths: p.posix,
          pathExists: (_) => true,
          startProcess: (launch) async {
            launches.add(launch);
            return _SilentProcess(
              onMessage: (msg) {
                if (msg['method'] == 'textDocument/didOpen') {
                  final td = (msg['params']! as Map)['textDocument']! as Map;
                  openedUris.add(td['uri'] as String);
                }
              },
            );
          },
        );
        addTearDown(() async {
          await manager.shutdown();
          manager.dispose();
        });

        // 1. With NO workspace servers started yet, opening third-party files
        //    must spawn ZERO language servers.
        const thirdPartyPaths = [
          '/home/me/.cargo/registry/src/index.crates.io-abc/tokio-1.40.0/src/lib.rs',
          '/home/me/.rustup/toolchains/stable-aarch64-apple-darwin/lib/rustlib/src/rust/library/alloc/src/vec/mod.rs',
          '/custom/cargo/registry/src/serde-1.0.0/src/lib.rs',
          '/workspace/my-app/target/debug/build/foo/out/bindings.rs',
          '/home/me/go/pkg/mod/github.com/gin-gonic/gin@v1.9.1/gin.go',
          '/usr/local/go/src/fmt/print.go',
          '/workspace/my-app/vendor/github.com/pkg/errors/errors.go',
          '/workspace/my-app/node_modules/react/index.d.ts',
          '/workspace/my-app/.venv/lib/python3.12/site-packages/requests/api.py',
          '/home/me/.pub-cache/hosted/pub.dev/path-1.9.0/lib/path.dart',
        ];
        for (final dep in thirdPartyPaths) {
          manager.openDocument(dep, '// third party');
        }
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(launches, isEmpty);

        // 2. Now open a real project Rust file -> spawns 1 rust-analyzer.
        manager.openDocument('/workspace/my-app/src/main.rs', 'fn main() {}');
        await until(
          () =>
              manager
                  .statusFor('/workspace/my-app/src/main.rs')
                  .single
                  .state ==
              LanguageServerState.running,
        );
        expect(launches, hasLength(1));
        expect(launches.single.workingDirectory, '/workspace/my-app');

        // 3. Open another third-party crate file -> reuses the EXISTING
        //    project rust-analyzer (didOpen sent there) without spawning #2!
        const serdeFile =
            '/home/me/.cargo/registry/src/index.crates.io-abc/serde-1.0.200/src/lib.rs';
        manager.openDocument(serdeFile, 'pub trait Serialize {}');
        await until(() => openedUris.contains(Uri.file(serdeFile).toString()));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(launches, hasLength(1));
      },
    );

    test(
      'Go-to-Definition into an external path dependency reuses the originating server instead of spawning another',
      () async {
        final launches = <LspLaunch>[];
        const externalCrate = '/outside/local-dep/src/lib.rs';
        final catalog = _MultiLangCatalog(
          const [
            LspLanguage(
              id: 'rust',
              fileTypes: ['rs'],
              rootMarkers: ['Cargo.toml'],
              servers: ['rust-analyzer'],
            ),
          ],
          const {
            'rust-analyzer': LspServerDefinition(
              id: 'rust-analyzer',
              command: 'rust-analyzer',
            ),
          },
        );
        final manager = LspManager(
          '/workspace/app',
          catalog,
          _FoundProvider(),
          paths: p.posix,
          pathExists: (path) =>
              path == '/workspace/app/Cargo.toml' ||
              path == '/outside/local-dep/Cargo.toml',
          startProcess: (launch) async {
            launches.add(launch);
            late final _SilentProcess proc;
            proc = _SilentProcess(
              onMessage: (msg) {
                if (msg['method'] == 'textDocument/definition') {
                  proc.send({
                    'jsonrpc': '2.0',
                    'id': msg['id'],
                    'result': [
                      {
                        'uri': Uri.file(externalCrate).toString(),
                        'range': {
                          'start': {'line': 0, 'character': 0},
                          'end': {'line': 0, 'character': 5},
                        },
                      },
                    ],
                  });
                }
              },
            );
            return proc;
          },
        );
        addTearDown(() async {
          await manager.shutdown();
          manager.dispose();
        });

        manager.openDocument('/workspace/app/src/main.rs', 'use dep::foo;');
        await until(
          () =>
              manager.statusFor('/workspace/app/src/main.rs').single.state ==
              LanguageServerState.running,
        );
        final defs = await manager.definition(
          '/workspace/app/src/main.rs',
          const LspPosition(0, 9),
        );
        expect(defs, hasLength(1));

        // Opening the navigated target reuses `/workspace/app`'s server.
        manager.openDocument(externalCrate, 'pub fn foo() {}');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(launches, hasLength(1));
        expect(
          manager.clientFor('rust-analyzer', path: externalCrate),
          same(manager.clientFor('rust-analyzer', path: '/workspace/app/src/main.rs')),
        );
      },
    );
  });

  group('foreground/background hibernation, LRU budget, and lazy tab restore', () {
    test(
      'short hide keeps server warm (0ms resume), long hide hibernates cleanly and wakes active tab on return',
      () async {
        final watchEvents = StreamController<LspFileEvent>.broadcast();
        addTearDown(watchEvents.close);
        final lsp = LspManager(
          root,
          FakeCatalog([
            fakeServer(
              'fake',
              options: {
                'watchers': [
                  {'globPattern': '**/*.fake'},
                ],
              },
            ),
          ]),
          FakeProvider(),
          watchDirectory: (_) => watchEvents.stream,
          hiddenHibernateTimeout: const Duration(milliseconds: 250),
          backgroundHibernateTimeout: const Duration(milliseconds: 600),
          shutdownTimeout: const Duration(seconds: 2),
        );
        addTearDown(() async {
          await lsp.shutdown();
          lsp.dispose();
        });

        final aPath = p.join(root, 'a.fake');
        lsp
          ..openDocument(aPath, 'class A\n')
          ..setActiveDocument(aPath);
        await until(
          () => lsp.statusFor(aPath).single.state == LanguageServerState.running,
        );
        await until(() => lsp.isWatching);
        final firstPid = lsp.clientFor('fake')!.process.pid;

        // 1. Short hide (< 250ms): watcher pauses immediately, process stays warm.
        lsp.setVisible(false);
        expect(lsp.isWatching, isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        lsp.setVisible(true);
        expect(lsp.clientFor('fake')!.process.pid, firstPid);
        await until(() => lsp.isWatching);

        // 2. Long hide (> 250ms): hibernates and kills OS process cleanly.
        lsp.setVisible(false);
        expect(lsp.isWatching, isFalse);
        await until(
          () => !processRunning(firstPid) && lsp.liveServerCount == 0,
          reason: 'hidden workspace hibernated and process exited',
        );
        expect(lsp.statusFor(aPath).single.state, LanguageServerState.stopped);

        // Unsaved edits made while hidden do not wake a stopped server.
        lsp.changeDocument(aPath, 'class Updated\n', version: 2);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(lsp.liveServerCount, 0);

        // 3. Returning to foreground wakes the active tab with latest text!
        lsp.setVisible(true);
        await until(
          () => lsp.statusFor(aPath).single.state == LanguageServerState.running,
        );
        final secondPid = lsp.clientFor('fake')!.process.pid;
        expect(secondPid, isNot(firstPid));
        final state =
            (await lsp.clientFor('fake')!.request('fake/state', {}))! as Map;
        expect((state['docs']! as Map)[Uri.file(aPath).toString()], 'class Updated\n');
      },
    );

    test(
      'multi-project coordinator enforces warm hidden budget via LRU eviction',
      () async {
        LspLifecycleCoordinator.instance.resetForTesting(maxWarmHidden: 1);
        final managers = <LspManager>[];
        for (var i = 0; i < 3; i++) {
          final dir = Directory(p.join(root, 'proj_$i'))..createSync();
          final m = LspManager(
            dir.path,
            FakeCatalog([fakeServer('fake')]),
            FakeProvider(),
            hiddenHibernateTimeout: const Duration(minutes: 5),
            shutdownTimeout: const Duration(seconds: 2),
          );
          managers.add(m);
          addTearDown(() async {
            await m.shutdown();
            m.dispose();
          });
        }

        // Open and start project 0, then hide it.
        final p0 = p.join(root, 'proj_0', 'a.fake');
        managers[0].openDocument(p0, 'a');
        await until(
          () =>
              managers[0].statusFor(p0).single.state ==
              LanguageServerState.running,
        );
        final pid0 = managers[0].clientFor('fake')!.process.pid;
        managers[0].setVisible(false);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // Open and start project 1 (hidden budget=1 keeps proj_0 warm for A<->B!).
        final p1 = p.join(root, 'proj_1', 'a.fake');
        managers[1].openDocument(p1, 'b');
        await until(
          () =>
              managers[1].statusFor(p1).single.state ==
              LanguageServerState.running,
        );
        expect(managers[0].liveServerCount, 1);

        // Hide project 1 and open project 2 -> proj_0 is oldest hidden -> evicted!
        managers[1].setVisible(false);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final p2 = p.join(root, 'proj_2', 'a.fake');
        managers[2].openDocument(p2, 'c');
        await until(
          () =>
              managers[2].statusFor(p2).single.state ==
              LanguageServerState.running,
        );

        await until(
          () => !processRunning(pid0) && managers[0].liveServerCount == 0,
          reason: 'oldest hidden workspace evicted past LRU budget',
        );
        // Active proj_2 and most-recent hidden proj_1 stay warm.
        expect(managers[1].liveServerCount, 1);
        expect(managers[2].liveServerCount, 1);
      },
    );

    test(
      'IdeWorkspace.restore defers LSP sync for inactive tabs until selected or edited',
      () async {
        writeText('a.rs', 'fn a() {}');
        writeText('b.ts', 'const b = 1;');
        writeText('c.py', 'c = 1');

        final launches = <LspLaunch>[];
        final catalog = _MultiLangCatalog(
          const [
            LspLanguage(id: 'rust', fileTypes: ['rs'], servers: ['rust']),
            LspLanguage(id: 'ts', fileTypes: ['ts'], servers: ['ts']),
            LspLanguage(id: 'py', fileTypes: ['py'], servers: ['py']),
          ],
          const {
            'rust': LspServerDefinition(id: 'rust', command: 'rust'),
            'ts': LspServerDefinition(id: 'ts', command: 'ts'),
            'py': LspServerDefinition(id: 'py', command: 'py'),
          },
        );
        final lsp = LspManager(
          root,
          catalog,
          _FoundProvider(),
          startProcess: (launch) async {
            launches.add(launch);
            return _SilentProcess();
          },
        );
        final workspace = IdeWorkspace(
          root,
          files: IdeFileService(root),
          languages: lsp,
        );
        addTearDown(() async {
          workspace.dispose();
          await lsp.shutdown();
          lsp.dispose();
        });

        final a = p.join(root, 'a.rs');
        final b = p.join(root, 'b.ts');
        final c = p.join(root, 'c.py');
        await workspace.restore([a, b, c], active: a);
        await until(() => launches.length == 1);
        await Future<void>.delayed(const Duration(milliseconds: 60));

        // Only the active Rust tab started its LSP; TS and Python stayed idle!
        expect(launches.map((l) => l.serverId), ['rust']);

        // Selecting b.ts wakes TS lazily.
        workspace.select(b);
        await until(() => launches.length == 2);
        expect(launches.map((l) => l.serverId), ['rust', 'ts']);

        // Editing c.py wakes Python lazily.
        workspace.edit(c, 'c = 2');
        await until(() => launches.length == 3);
        expect(launches.map((l) => l.serverId), ['rust', 'ts', 'py']);
      },
    );
  });

  group('process tree termination & remote reconnect lifecycle', () {
    test('parseDescendantPids finds full multi-level process tree safely', () {
      const sample = '''
  1    0
100    1
101  100
102  100
103  101
104  103
200    1
''';
      expect(parseDescendantPids(100, sample, ownPid: 999), [101, 102, 103, 104]);
      expect(parseDescendantPids(200, sample, ownPid: 999), isEmpty);
      // Never includes ownPid even if somehow listed as a descendant.
      expect(parseDescendantPids(100, sample, ownPid: 103), [101, 102]);
    });

    test(
      'stopProcessTree kills both parent and spawned helper child process (no orphan proc-macro/cargo)',
      () async {
        final childPidFile = File(p.join(root, 'child.pid'));
        // Spawn a parent shell that spawns a long-lived child sleeper (simulating
        // rust-analyzer -> proc-macro-srv / cargo).
        final parent = await Process.start('/bin/sh', [
          '-c',
          'sleep 60 & echo \$! > "${childPidFile.path}"; wait',
        ]);
        await until(() => childPidFile.existsSync() && childPidFile.readAsStringSync().trim().isNotEmpty);
        final childPid = int.parse(childPidFile.readAsStringSync().trim());
        expect(processRunning(parent.pid), isTrue);
        expect(processRunning(childPid), isTrue);
        expect(await descendantPids(parent.pid), contains(childPid));

        await stopProcessTree(
          parent.pid,
          exited: parent.exitCode.then<void>((_) {}),
          timeout: const Duration(seconds: 2),
        );
        await until(() => !processRunning(parent.pid));
        await until(() => !processRunning(childPid));
        expect(processRunning(parent.pid), isFalse);
        expect(processRunning(childPid), isFalse);
      },
    );

    test(
      'RemoteServer hibernates unlinked LSPs after timeout while keeping agents/other processes alive',
      () async {
        final dataDir = Directory(p.join(root, 'remote-data'))..createSync();
        final serverChannel = ResumableChannel(
          heartbeat: const Duration(milliseconds: 100),
          silence: const Duration(seconds: 5),
        );
        final clientChannel = ResumableChannel(
          heartbeat: const Duration(milliseconds: 100),
          silence: const Duration(seconds: 5),
        );
        final serverPeer = RpcPeer(serverChannel.messages, serverChannel.send);
        final clientPeer = RpcPeer(clientChannel.messages, clientChannel.send);
        final server = RemoteServer(
          serverPeer,
          dataDir: dataDir.path,
          sessionId: 'sess00001',
          lspUnlinkedTimeout: const Duration(milliseconds: 250),
        )..attachChannel(serverChannel);
        final client = RemoteClient(clientPeer);
        addTearDown(() async {
          clientChannel.close();
          serverChannel.close();
          await server.shutdown();
        });

        StreamController<List<int>>? c2s;
        StreamController<List<int>>? s2c;
        void link() {
          c2s = StreamController<List<int>>();
          s2c = StreamController<List<int>>();
          unawaited(
            serverChannel.attach(
              ChannelLink(
                input: c2s!.stream,
                write: (b) => s2c!.add(b),
                close: () => unawaited(s2c!.close()),
              ),
            ),
          );
          unawaited(
            clientChannel.attach(
              ChannelLink(
                input: s2c!.stream,
                write: (b) => c2s!.add(b),
                close: () => unawaited(c2s!.close()),
              ),
            ),
          );
        }

        link();
        await client.initialize();

        // Start 1 LSP process (role: 'lsp') and 1 non-LSP process (role: null).
        final lspProc = await client.start(
          dartExecutable,
          [fakeServerScript],
          cwd: root,
          login: false,
          role: 'lsp',
          serverId: 'rust-analyzer',
        );
        final agentProc = await client.start(
          '/bin/sh',
          ['-c', 'sleep 60'],
          cwd: root,
          login: false,
        );
        final wrappedLsp = RemoteLspProcess(lspProc);
        expect(processRunning(lspProc.pid), isTrue);
        expect(processRunning(agentProc.pid), isTrue);

        // Detach the link -> after 250ms, LSP is hibernated with exitReason='idle_unlinked'
        // while the non-LSP process stays alive!
        serverChannel.detach();
        clientChannel.detach();
        await until(
          () => !processRunning(lspProc.pid),
          reason: 'unlinked LSP process reaped',
        );
        expect(processRunning(agentProc.pid), isTrue);

        // Re-link the session -> client receives clean exitReason='idle_unlinked'
        // (treated as stopRequested=true & hibernatedRemotely=true, NOT a crash!).
        link();
        await lspProc.exitCode.timeout(const Duration(seconds: 5));
        expect(lspProc.exitReason, 'idle_unlinked');
        expect(wrappedLsp.stopRequested, isTrue);
        expect(wrappedLsp.hibernatedRemotely, isTrue);
        expect(processRunning(agentProc.pid), isTrue);

        agentProc.kill(force: true);
      },
    );

    test(
      'LspManager seamlessly wakes active document when remote daemon hibernates LSP via idle_unlinked',
      () async {
        final launches = <LspLaunch>[];
        var runs = 0;
        late _HibernatableProcess firstProc;
        final catalog = _MultiLangCatalog(
          const [
            LspLanguage(id: 'rust', fileTypes: ['rs'], servers: ['ra']),
          ],
          const {'ra': LspServerDefinition(id: 'ra', command: 'ra')},
        );
        final lsp = LspManager(
          root,
          catalog,
          _FoundProvider(),
          startProcess: (launch) async {
            launches.add(launch);
            runs++;
            final proc = _HibernatableProcess();
            if (runs == 1) firstProc = proc;
            return proc;
          },
        );
        addTearDown(() async {
          await lsp.shutdown();
          lsp.dispose();
        });

        final file = p.join(root, 'src', 'main.rs');
        lsp.openDocument(file, 'fn main() {}');
        lsp.setActiveDocument(file);
        await until(
          () => lsp.statusFor(file).single.state == LanguageServerState.running,
        );
        expect(launches, hasLength(1));

        // Remote daemon hibernates the LSP while unlinked, and the replayed
        // exit arrives right after SSH link comes back up.
        firstProc.hibernateRemotely();
        await until(() => launches.length == 2);
        await until(
          () => lsp.statusFor(file).single.state == LanguageServerState.running,
        );
        expect(lsp.statusFor(file).single.message, isNull);
      },
    );

    test(
      'RemoteLspRegistry reaps conflicting LSP tree from an unlinked old session on reconnect',
      () async {
        final regFile = File(p.join(root, 'lsp-processes.json'));
        final childPidFile = File(p.join(root, 'remote-child.pid'));
        // Start a fake "old LSP" with a child process.
        final oldLsp = await Process.start('/bin/sh', [
          '-c',
          'sleep 60 & echo \$! > "${childPidFile.path}"; wait',
        ]);
        addTearDown(() => killProcessTree(oldLsp.pid, ProcessSignal.sigkill));
        await until(() => childPidFile.existsSync() && childPidFile.readAsStringSync().trim().isNotEmpty);
        final childPid = int.parse(childPidFile.readAsStringSync().trim());

        // Session 1 registered the LSP and then went unlinked (simulating
        // reconnect while old daemon sits in its 3-hour grace).
        final oldReg = RemoteLspRegistry(
          file: regFile,
          sessionId: 'old-session',
          daemonPid: pid, // Still alive!
        );
        await oldReg.register(
          processPid: oldLsp.pid,
          serverId: 'rust-analyzer',
          cwd: root,
          executable: 'sh',
        );
        await oldReg.setLinked(false);

        // Session 2 connects and starts `rust-analyzer` for the same `cwd`.
        final newReg = RemoteLspRegistry(
          file: regFile,
          sessionId: 'new-session',
          daemonPid: pid + 99999, // Different daemon id for conflict check
          isAlive: (p) async => p == pid || processRunning(p),
        );
        final reaped = await newReg.reapConflicting(
          serverId: 'rust-analyzer',
          cwd: root,
        );
        expect(reaped, 1);
        await until(() => !processRunning(oldLsp.pid));
        await until(() => !processRunning(childPid));
      },
    );
  });

  group('large-project performance: watch exclusion, cancellation, and storm suppression', () {
    test(
      'file watch exclusion drops 2000+ build-artifact events while forwarding source changes',
      () async {
        final events = StreamController<LspFileEvent>.broadcast();
        addTearDown(events.close);
        final lsp = LspManager(
          root,
          FakeCatalog([
            fakeServer(
              'fake',
              options: {
                'watchers': [
                  {'globPattern': '**/*'},
                ],
              },
            ),
          ]),
          FakeProvider(),
          watchDirectory: (_) => events.stream,
          watchDebounce: const Duration(milliseconds: 40),
          shutdownTimeout: const Duration(seconds: 2),
        );
        addTearDown(() async {
          await lsp.shutdown();
          lsp.dispose();
        });

        final src = p.join(root, 'src', 'main.fake');
        lsp.openDocument(src, 'fn main() {}');
        await until(
          () => lsp.statusFor(src).single.state == LanguageServerState.running,
        );
        await until(() => events.hasListener);

        // Blast 2,000 build-artifact events across Rust/JS/Dart/Python/CMake/Git dirs.
        for (var i = 0; i < 400; i++) {
          events
            ..add(LspFileEvent(p.join(root, 'target', 'debug', 'deps', 'f$i.rmeta'), LspFileChangeType.changed))
            ..add(LspFileEvent(p.join(root, 'target', 'release', 'incremental', 'f$i.o'), LspFileChangeType.created))
            ..add(LspFileEvent(p.join(root, 'node_modules', 'pkg', 'dist', 'f$i.js'), LspFileChangeType.changed))
            ..add(LspFileEvent(p.join(root, '.dart_tool', 'build', 'f$i.dart'), LspFileChangeType.changed))
            ..add(LspFileEvent(p.join(root, '.venv', 'lib', 'f$i.py'), LspFileChangeType.changed));
        }
        // Plus one real source file change.
        final realChange = p.join(root, 'src', 'lib.fake');
        events.add(LspFileEvent(realChange, LspFileChangeType.changed));

        await until(() async {
          final st =
              (await lsp.clientFor('fake')!.request('fake/state', {}))! as Map;
          return (st['watched']! as List).isNotEmpty;
        });
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final watched =
            ((await lsp.clientFor('fake')!.request('fake/state', {}))!
                    as Map)['watched']!
                as List;
        expect(watched, [
          {'uri': Uri.file(realChange).toString(), 'type': 2},
        ]);
      },
    );

    test(
      'superseding hover/semanticTokens requests send \$/cancelRequest immediately',
      () async {
        final cancelledIds = <Object>[];
        final hoverIds = <Object>[];
        late _SilentProcess proc;
        final catalog = _MultiLangCatalog(
          const [
            LspLanguage(id: 'rust', fileTypes: ['rs'], servers: ['ra']),
          ],
          const {'ra': LspServerDefinition(id: 'ra', command: 'ra')},
        );
        final lsp = LspManager(
          root,
          catalog,
          _FoundProvider(),
          startProcess: (_) async => proc = _SilentProcess(
            onMessage: (msg) {
              if (msg['method'] == 'textDocument/hover') {
                hoverIds.add(msg['id']!);
                // Deliberately answer only the 5th request so 1..4 are in-flight.
                if (hoverIds.length == 5) {
                  proc.send({
                    'jsonrpc': '2.0',
                    'id': msg['id'],
                    'result': {'contents': 'latest'},
                  });
                }
              } else if (msg['method'] == r'$/cancelRequest') {
                cancelledIds.add((msg['params']! as Map)['id']!);
              }
            },
          ),
        );
        addTearDown(() async {
          await lsp.shutdown();
          lsp.dispose();
        });

        final file = p.join(root, 'a.rs');
        lsp.openDocument(file, 'fn main() {}');
        await until(
          () => lsp.statusFor(file).single.state == LanguageServerState.running,
        );

        final futures = <Future<LspHover?>>[];
        for (var i = 0; i < 5; i++) {
          futures.add(lsp.hover(file, LspPosition(0, i)));
          await until(
            () => hoverIds.length == i + 1,
            reason: 'hover request $i reaches server before being superseded',
          );
        }
        final results = await Future.wait(futures);
        expect(results.take(4), everyElement(isNull));
        expect(results.last?.markdown, 'latest');
        expect(cancelledIds, hasLength(4));
      },
    );

    test(
      'burst of 200 unopened workspace diagnostics coalesces notifications and drops unopened third-party diagnostics',
      () async {
        late _SilentProcess proc;
        final catalog = _MultiLangCatalog(
          const [
            LspLanguage(id: 'rust', fileTypes: ['rs'], servers: ['ra']),
          ],
          const {'ra': LspServerDefinition(id: 'ra', command: 'ra')},
        );
        final lsp = LspManager(
          root,
          catalog,
          _FoundProvider(),
          diagnosticsDebounce: const Duration(milliseconds: 50),
          startProcess: (_) async => proc = _SilentProcess(),
        );
        addTearDown(() async {
          await lsp.shutdown();
          lsp.dispose();
        });

        final active = p.join(root, 'src', 'main.rs');
        lsp.openDocument(active, 'fn main() {}');
        await until(
          () =>
              lsp.statusFor(active).single.state == LanguageServerState.running,
        );

        var notifications = 0;
        lsp.addListener(() => notifications++);

        // Burst 200 unopened project files + 50 third-party cargo registry files.
        for (var i = 0; i < 200; i++) {
          proc.send({
            'jsonrpc': '2.0',
            'method': 'textDocument/publishDiagnostics',
            'params': {
              'uri': Uri.file(p.join(root, 'src', 'f$i.rs')).toString(),
              'diagnostics': [
                {
                  'range': {
                    'start': {'line': 0, 'character': 0},
                    'end': {'line': 0, 'character': 1},
                  },
                  'message': 'warn $i',
                },
              ],
            },
          });
        }
        for (var i = 0; i < 50; i++) {
          proc.send({
            'jsonrpc': '2.0',
            'method': 'textDocument/publishDiagnostics',
            'params': {
              'uri': Uri.file(
                '/home/me/.cargo/registry/src/tokio/src/f$i.rs',
              ).toString(),
              'diagnostics': [
                {
                  'range': {
                    'start': {'line': 0, 'character': 0},
                    'end': {'line': 0, 'character': 1},
                  },
                  'message': 'dep warn $i',
                },
              ],
            },
          });
        }

        await until(() => lsp.allDiagnostics.length == 200);
        await Future<void>.delayed(const Duration(milliseconds: 100));

        // 200 diagnostic pushes coalesced into just a handful of UI notifications!
        expect(notifications, lessThan(15));
        // None of the 50 unopened third-party diagnostics polluted Problems panel.
        expect(
          lsp.allDiagnostics.keys.where((k) => k.contains('.cargo/registry')),
          isEmpty,
        );
      },
    );

    test(
      'EditorLanguageSession ignores unrelated file diagnostic bursts without re-requesting codeActions or semanticTokens',
      () async {
        late _SilentProcess proc;
        var codeActionCalls = 0;
        var semanticTokenCalls = 0;
        final catalog = _MultiLangCatalog(
          const [
            LspLanguage(id: 'rust', fileTypes: ['rs'], servers: ['ra']),
          ],
          const {'ra': LspServerDefinition(id: 'ra', command: 'ra')},
        );
        final lsp = LspManager(
          root,
          catalog,
          _FoundProvider(),
          diagnosticsDebounce: Duration.zero,
          startProcess: (_) async => proc = _SilentProcess(
            onMessage: (msg) {
              if (msg['method'] == 'textDocument/codeAction') {
                codeActionCalls++;
                proc.send({
                  'jsonrpc': '2.0',
                  'id': msg['id'],
                  'result': <Object?>[],
                });
              } else if (msg['method'] == 'textDocument/semanticTokens/full') {
                semanticTokenCalls++;
                proc.send({
                  'jsonrpc': '2.0',
                  'id': msg['id'],
                  'result': {'data': <int>[]},
                });
              }
            },
          ),
        );
        final doc = IdeDocument(p.join(root, 'src', 'a.rs'), 'fn main() {}');
        final controller = EditorSurfaceController(document: doc.model);
        lsp.openDocument(doc.path, doc.text);
        await until(
          () =>
              lsp.statusFor(doc.path).single.state ==
              LanguageServerState.running,
        );

        final session = EditorLanguageSession(
          languages: lsp,
          document: doc,
          controller: controller,
          onError: (_) {},
          onOpenLocation: (_) async {},
          onShowReferences: (_, _) {},
          onApplyWorkspaceEdit: (_) async => false,
          onFocusEditor: () {},
        );
        addTearDown(() async {
          session.dispose();
          controller.dispose();
          doc.dispose();
          await lsp.shutdown();
          lsp.dispose();
        });

        // Wait for initial semantic tokens request to complete.
        await until(() => semanticTokenCalls == 1);
        await Future<void>.delayed(const Duration(milliseconds: 350));
        final baselineCodeActions = codeActionCalls;
        final baselineSemantic = semanticTokenCalls;

        // Publish diagnostics for 30 UNRELATED workspace files.
        for (var i = 0; i < 30; i++) {
          proc.send({
            'jsonrpc': '2.0',
            'method': 'textDocument/publishDiagnostics',
            'params': {
              'uri': Uri.file(p.join(root, 'src', 'other_$i.rs')).toString(),
              'diagnostics': [
                {
                  'range': {
                    'start': {'line': 0, 'character': 0},
                    'end': {'line': 0, 'character': 1},
                  },
                  'message': 'other error $i',
                },
              ],
            },
          });
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));

        // Zero extra codeAction or semanticTokens calls on the active editor!
        expect(codeActionCalls, baselineCodeActions);
        expect(semanticTokenCalls, baselineSemantic);
      },
    );
  });
}
