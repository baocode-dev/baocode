import 'dart:io';

import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/bun_runtime_io.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/models/plugin_quota_windows.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  final bun =
      Platform.environment['BAOCODE_BUN_PATH'] ??
      (Platform.environment['PATH'] ?? '')
          .split(':')
          .map((dir) => p.join(dir, 'bun'))
          .where((path) => File(path).existsSync())
          .firstOrNull;
  test(
    'bundled Codex v2 resumes its thread immediately after release',
    () async {
      final temp = await Directory.systemTemp.createTemp('codex-bundled-');
      final env = {
        ...Platform.environment,
        'HOME': temp.path,
        'CODEX_HOME': p.join(temp.path, 'codex-home'),
      };
      await Directory(env['CODEX_HOME']!).create();
      final runtime = IoBunRuntime(
        root: p.join(temp.path, 'bun'),
        environment: () async => env,
      )..configuredPath = bun!;
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        bun: runtime,
        kernelsDir: p.join(temp.path, 'kernels'),
        logsDir: p.join(temp.path, 'logs'),
        dataDir: p.join(temp.path, 'data'),
        hostDirOverride: p.absolute('assets/kernel_host'),
        environment: () async => env,
        readLocale: () => 'zh',
      );
      addTearDown(() async {
        await manager.disposeAll();
        manager.dispose();
        await disposeAllPluginProcesses();
        if (temp.existsSync()) await temp.delete(recursive: true);
      });
      final binary = File(p.join(temp.path, 'fake-codex'));
      await binary.writeAsString(
        '#!$bun\n'
        r'''
if (process.argv.includes("--version")) { console.log("codex-cli 0.179.0");process.exit(0); }
let resumed=false;
let background=false;
for await (const line of console) {
  const {id,method,params}=JSON.parse(line);
  const ok=(result)=>console.log(JSON.stringify({id,result}));
  const event=(method,params)=>console.log(JSON.stringify({method,params}));
  if(method==="initialize") ok({});
  else if(method==="account/read") ok({account:{type:"chatgpt",email:"someone@example.org"},requiresOpenaiAuth:true});
  else if(method==="account/rateLimits/read") ok({rateLimits:{primary:{usedPercent:25,windowDurationMins:300}}});
  else if(method==="model/list") ok({data:[{id:"mock",isDefault:true}]});
  else if(method==="thread/start") ok({thread:{id:"thread"}});
  else if(method==="thread/resume") {resumed=params.threadId==="thread";ok({thread:{id:params.threadId}});}
  else if(method==="mcpServerStatus/list") ok({data:[{name:"notes",runtimeStatus:"connected",tools:{find:{}}}]});
  else if(method==="mcpServer/oauth/login") ok({authorizationUrl:"https://example.org/auth"});
  else if(method==="thread/backgroundTerminals/list") ok({data:background?[{itemId:"cmd",processId:"pid1",command:"example"}]:[]});
  else if(method==="thread/backgroundTerminals/terminate") {background=false;ok({terminated:params.processId==="pid1"});}
  else if(method==="turn/start") {
    const turn={id:"turn-"+params.clientUserMessageId,status:"completed"};
    if(params.clientUserMessageId==="reopen" && !resumed) turn.status="failed";
    ok({turn});
    event("turn/started",{threadId:"thread",turn});
    event("turn/completed",{threadId:"thread",turn});
  } else if(id!==undefined) ok({});
}
''',
      );
      await Process.run('chmod', ['+x', binary.path]);
      await manager.initialize();
      await manager.install(const BundledPluginSource('codex'));
      await manager.updateConfig('codex', {'binaryPath': binary.path});
      final panel = await manager.refreshPluginStatus('codex', refresh: true);
      expect(panel?.setupStage?.name, 'ready');
      expect(panel?.account, 's***@example.org');
      expect(
        panel?.cards
            .expand((card) => card.quotaGroups)
            .single
            .buckets
            .single
            .remainingFraction,
        .75,
      );
      final quota = await manager.refreshPluginQuota('codex', force: true);
      expect(
        pluginQuotaWindowsFor(
          quota!,
          '@plugin:codex/gpt-5.5',
        ).single.usedPercent,
        25,
      );
      await manager.refreshPluginModels('codex', cwd: temp.path);
      expect(manager.cachedModelsOf('codex').map((m) => m.id), ['mock']);
      final direct = manager.createSession(
        'codex',
        KernelContext(cwd: temp.path),
      )!;
      addTearDown(direct.dispose);
      Future<void> directSend(String id) async {
        final done = direct.events
            .firstWhere((e) => e is TurnEnded && e.turnId == id)
            .timeout(const Duration(seconds: 5));
        direct.send(KernelTurn(id: id, text: id));
        expect((await done as TurnEnded).interrupted, isFalse);
      }

      await directSend('initial');
      expect(direct.sessionId, 'thread');
      direct.release();
      await directSend('reopen');
    },
    skip: Platform.isWindows || bun == null
        ? 'Needs a POSIX Bun executable'
        : null,
  );
}
