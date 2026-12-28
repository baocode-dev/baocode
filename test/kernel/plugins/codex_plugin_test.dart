import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show SessionStore;
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/bun_runtime_io.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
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
  // Kept in a repository of its own, checked out next to this one.
  final codex = Directory(
    p.join(
      Platform.environment['BAOCODE_PLUGINS_DIR'] ??
          p.join('..', 'baocode-plugins'),
      'codex',
    ),
  ).absolute;
  test(
    'the Codex plugin has account, models, plan cards, workers and MCP toggle',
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
const notesDisabled=process.argv.includes("mcp_servers.notes.enabled=false");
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
  else if(method==="mcpServerStatus/list") ok({data:notesDisabled?[]:[{name:"notes",runtimeStatus:"connected",tools:{find:{}}}]});
  else if(method==="mcpServer/oauth/login") ok({authorizationUrl:"https://example.org/auth"});
  else if(method==="thread/backgroundTerminals/list") ok({data:background?[{itemId:"cmd",processId:"pid1",command:"example"}]:[]});
  else if(method==="thread/backgroundTerminals/terminate") {background=false;ok({terminated:params.processId==="pid1"});}
  else if(method==="turn/start") {
    const turn={id:"turn-"+params.clientUserMessageId,status:"completed"};
    if(params.clientUserMessageId==="reopen" && !resumed) turn.status="failed";
    ok({turn});
    event("turn/started",{threadId:"thread",turn});
    if(params.collaborationMode?.mode==="plan" && params.sandboxPolicy.type==="readOnly") {
      const item={id:"plan",type:"plan",text:"Review the change"};
      event("item/started",{item});
      event("item/completed",{item});
    } else if(params.collaborationMode?.mode==="default" && params.sandboxPolicy.type==="workspaceWrite") {
      event("item/completed",{item:{type:"agentMessage",id:"reply",text:"Build started"}});
      background=true;
      event("item/completed",{item:{type:"commandExecution",id:"cmd",command:"example",status:"completed",processId:"pid1",exitCode:null}});
      event("item/completed",{item:{type:"collabAgentToolCall",id:"spawn",tool:"spawnAgent",receiverThreadIds:["kid"],agentsStates:{kid:{status:"completed",message:"done"}}}});
    }
    event("turn/completed",{threadId:"thread",turn});
  } else if(id!==undefined) ok({});
}
''',
      );
      await Process.run('chmod', ['+x', binary.path]);
      await manager.initialize();
      final installed = await manager.install(LocalPluginSource(codex.path));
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
      expect(
        installed.manifest.capabilities,
        contains(KernelCapability.startPlans),
      );
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: temp.path,
          permissionMode: 'plan',
          model: 'mock',
          pluginId: 'codex',
        ),
        pluginId: 'codex',
        label: 'Codex',
        store: SessionStore(sessionId: 'shared', cwd: temp.path),
        environment: env,
        createKernel: (ctx) => manager.createSession('codex', ctx)!,
      );
      addTearDown(transport.close);
      final messages = <Map<String, Object?>>[];
      final sub = transport.messages.listen(messages.add);
      addTearDown(sub.cancel);
      Future<void> send(String id, String text) async {
        final done = transport.messages
            .firstWhere((m) => m['type'] == 'result')
            .timeout(const Duration(seconds: 12));
        transport.write({
          'type': 'user',
          'uuid': id,
          'message': {'role': 'user', 'content': text},
        });
        final result = await done;
        expect(result['is_error'], isNot(true), reason: result.toString());
      }

      await send('a', 'plan');
      expect(messages.toString(), contains('ExitPlanMode'));
      expect(messages.toString(), contains('Review the change'));
      expect(messages.toString(), contains(ClaudeTranslator.planPresented));
      transport.write({
        'type': 'control_request',
        'request_id': 'mode',
        'request': {'subtype': 'set_permission_mode', 'mode': 'default'},
      });
      await send('b', 'go');
      expect(messages.toString(), contains('Build started'));
      expect(messages.any((m) => m['subtype'] == 'swarm_update'), isTrue);
      Future<Map> control(String subtype, Map<String, Object?> fields) async {
        final response = transport.messages
            .firstWhere(
              (m) => (m['response'] as Map?)?['request_id'] == subtype,
            )
            .timeout(const Duration(seconds: 6));
        transport.write({
          'type': 'control_request',
          'request_id': subtype,
          'request': {'subtype': subtype, ...fields},
        });
        return (await response)['response'] as Map;
      }

      expect((await control('mcp_status', {})).toString(), contains('notes'));
      expect(
        (await control('mcp_authenticate', {'serverName': 'notes'})).toString(),
        contains('https://example.org/auth'),
      );
      expect(
        messages.where((m) => m['subtype'] == 'task_started').single['task_id'],
        'terminal:thread:cmd:pid1',
      );
      final stopped = transport.messages
          .firstWhere((m) => m['subtype'] == 'task_notification')
          .timeout(const Duration(seconds: 5));
      await control('stop_task', {'task_id': 'terminal:thread:cmd:pid1'});
      expect((await stopped)['task_id'], 'terminal:thread:cmd:pid1');
      final changed = await control('mcp_toggle', {
        'serverName': 'notes',
        'enabled': false,
      });
      expect(changed['subtype'], 'success');
      expect(
        (await control('mcp_status', {})).toString(),
        contains('disabled'),
      );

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
        : !codex.existsSync()
        ? 'needs baocode-plugins checked out next to this repo'
        : null,
  );
}
