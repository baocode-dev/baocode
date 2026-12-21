import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/agent_kernel.dart' show KernelCapability;
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart'
    show IoKernelPluginManager;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeAccountsChannel implements PluginTransportChannel {
  _FakeAccountsChannel(this.onRequest);

  final Future<Object?> Function(String method, Map<String, Object?> params)
  onRequest;

  final _stdout = StreamController<String>.broadcast();
  final _stderr = StreamController<String>.broadcast();
  final _exit = Completer<int>();

  void pushNotification(String method, Object? params) {
    if (_stdout.isClosed) return;
    _stdout.add(
      jsonEncode({'jsonrpc': '2.0', 'method': method, 'params': params}),
    );
  }

  @override
  Stream<String> get stdoutLines => _stdout.stream;

  @override
  Stream<String> get stderrLines => _stderr.stream;

  @override
  void writeLine(String line) {
    final msg = jsonDecode(line) as Map<String, Object?>;
    final id = msg['id'];
    final method = msg['method'] as String?;
    if (id == null || method == null) return;
    final params = (msg['params'] as Map?)?.cast<String, Object?>() ?? const {};
    unawaited(() async {
      try {
        final result = await onRequest(method, params);
        if (!_stdout.isClosed) {
          _stdout.add(
            jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}),
          );
        }
      } on Object catch (error) {
        if (!_stdout.isClosed) {
          _stdout.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': id,
              'error': {'code': -32603, 'message': '$error'},
            }),
          );
        }
      }
    }());
  }

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Future<void> close() async {
    if (!_exit.isCompleted) _exit.complete(0);
    await _stdout.close();
    await _stderr.close();
  }
}

void main() {
  test('KernelPluginManifest parses declarative and custom accounts manifest fields and round-trips JSON', () {
    final manifest = KernelPluginManifest.parse({
      'name': '@example/kernel-multi',
      'version': '1.0.0',
      'baocode': {
        'type': 'kernel',
        'apiVersion': 2,
        'id': 'multi-demo',
        'label': 'Multi Demo',
        'entry': './index.ts',
        'capabilities': ['model', 'quota', 'accounts'],
        'accounts': {
          'strategies': [
            'manual',
            'fill-first',
            'round-robin',
            'most-remaining',
          ],
          'customStrategies': [
            {
              'id': 'workspace-priority',
              'label': {'en': 'Workspace first', 'zh': '工作号优先'},
              'description': {'en': 'Prefer team seats', 'zh': '优先团队账号'},
            },
          ],
          'defaultStrategy': 'manual',
          'canToggle': true,
          'canActivate': true,
          'canRename': true,
          'canReorder': true,
          'supportsConcurrent': false,
        },
      },
    });

    expect(manifest.capabilities, contains(KernelCapability.accounts));
    expect(manifest.accounts, isNotNull);
    expect(
      manifest.accounts!.strategies,
      equals(['manual', 'fill-first', 'round-robin', 'most-remaining']),
    );
    expect(manifest.accounts!.customStrategies.length, equals(1));
    expect(
      manifest.accounts!.resolvedBalanceOptions.map((o) => o.id),
      equals([
        'manual',
        'fill-first',
        'round-robin',
        'most-remaining',
        'workspace-priority',
      ]),
    );
    expect(manifest.accounts!.canRename, isTrue);
    expect(manifest.accounts!.canReorder, isTrue);

    final roundTripped = KernelPluginManifest.fromJson(manifest.toJson());
    expect(roundTripped.accounts, equals(manifest.accounts));
    expect(roundTripped.capabilities, contains(KernelCapability.accounts));
  });

  test('IoKernelPluginManager handles plugin/accounts, plugin/accountAction, plugin/selectAccount, and push updates', () async {
    final tempDir = Directory.systemTemp.createTempSync('baocode-plug-acct-');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final pkgDir = Directory(p.join(tempDir.path, 'pkg'))..createSync();
    File(p.join(pkgDir.path, 'index.js'))
        .writeAsStringSync('export default {};');
    File(p.join(pkgDir.path, 'package.json')).writeAsStringSync(
      jsonEncode({
        'name': '@example/kernel-multi',
        'version': '1.0.0',
        'baocode': {
          'type': 'kernel',
          'apiVersion': 2,
          'id': 'multi-demo',
          'label': 'Multi Demo',
          'entry': './index.js',
          'capabilities': ['model', 'quota', 'accounts'],
          'accounts': {
            'strategies': ['manual', 'most-remaining'],
            'customStrategies': [
              {'id': 'vip-first', 'label': 'VIP first'},
            ],
          },
        },
      }),
    );

    var strategy = 'manual';
    var activeId = 'a1';
    final accounts = [
      {
        'id': 'a1',
        'label': '大王',
        'email': 'k***g@gmail.com',
        'enabled': true,
        'active': true,
      },
      {
        'id': 'a2',
        'label': '小王',
        'email': 'm***r@gmail.com',
        'enabled': true,
        'active': false,
      },
    ];
    Map<String, Object?> snap() => {
      'accounts': [
        for (final a in accounts) {...a, 'active': a['id'] == activeId},
      ],
      'activeAccountId': activeId,
      'balanceStrategy': strategy,
    };

    late _FakeAccountsChannel channel;
    final manager = IoKernelPluginManager(
      kernelsDir: p.join(tempDir.path, 'kernels'),
      logsDir: p.join(tempDir.path, 'logs'),
      dataDir: tempDir.path,
      channelFactoryFor: (_) => (_) async {
        channel = _FakeAccountsChannel((method, params) async {
          switch (method) {
            case 'initialize':
              return {
                'protocolVersion': 2,
                'capabilities': ['model', 'quota', 'accounts'],
                'hasAccounts': true,
              };
            case 'plugin/accounts':
              return snap();
            case 'plugin/accountAction':
              final action = params['action'] as String;
              if (action == 'setBalance') {
                strategy = params['strategy'] as String;
              } else if (action == 'activate') {
                activeId = params['accountId'] as String;
              } else if (action == 'rename') {
                for (final a in accounts) {
                  if (a['id'] == params['accountId']) {
                    a['label'] = params['label']!;
                  }
                }
              }
              return {'ok': true, 'accounts': snap()};
            case 'plugin/selectAccount':
              return {
                'accountId': strategy == 'vip-first' ? 'a2' : activeId,
                'strategy': strategy,
                'reason': strategy == 'vip-first' ? 'custom-vip' : null,
              };
            case 'shutdown':
              return {'ok': true};
            default:
              return {'ok': true};
          }
        });
        return channel;
      },
    );
    addTearDown(manager.disposeAll);

    await manager.initialize();
    await manager.install(LocalPluginSource(pkgDir.path));

    final loaded = await manager.refreshPluginAccounts('multi-demo');
    expect(loaded, isNotNull);
    expect(loaded!.accounts.map((a) => a.label), equals(['大王', '小王']));
    expect(loaded.activeAccount?.id, equals('a1'));

    // Switch to plugin-custom strategy
    final setBal = await manager.runPluginAccountAction(
      'multi-demo',
      action: 'setBalance',
      strategy: 'vip-first',
    );
    expect(setBal.ok, isTrue);
    expect(
      manager.accountsOf('multi-demo')?.balanceStrategy,
      equals('vip-first'),
    );

    // Query selection under custom strategy
    final pick = await manager.selectPluginAccount(
      'multi-demo',
      sessionId: 'sess-1',
    );
    expect(pick?.accountId, equals('a2'));
    expect(pick?.strategy, equals('vip-first'));
    expect(pick?.reason, equals('custom-vip'));

    // Push notification updates manager state immediately
    var quotaNotified = 0;
    manager.quotaChanges.addListener(() => quotaNotified++);
    activeId = 'a2';
    channel.pushNotification('plugin/accountsUpdated', {'accounts': snap()});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(manager.accountsOf('multi-demo')?.activeAccountId, equals('a2'));
    expect(quotaNotified, greaterThan(0));
  });
}
