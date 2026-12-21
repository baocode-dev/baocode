import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show ForeignBrief, SessionStore;
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/plugins/plugin_channel.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/kernel/plugins/plugin_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_process.dart';
import 'package:baocode/remote/remote_plugin_host.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _MockChannel implements PluginTransportChannel {
  _MockChannel(this.onFrame);

  final void Function(_MockChannel ch, Map<String, Object?> msg) onFrame;
  final StreamController<String> _stdout = StreamController<String>();
  final StreamController<String> _stderr = StreamController<String>();
  final Completer<int> _exit = Completer<int>();

  @override
  Stream<String> get stdoutLines => _stdout.stream;

  @override
  Stream<String> get stderrLines => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  void sendResult(Object id, Object? result) {
    if (!_stdout.isClosed) {
      _stdout.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
    }
  }

  @override
  void writeLine(String line) {
    onFrame(this, jsonDecode(line) as Map<String, Object?>);
  }

  @override
  Future<void> close() async {
    if (!_stdout.isClosed) await _stdout.close();
    if (!_stderr.isClosed) await _stderr.close();
    if (!_exit.isCompleted) _exit.complete(0);
  }
}

void main() {
  test(
    'legacy remote brief without commands preserves brief.skills fallback',
    () async {
      final legacy = RemotePluginHost.decodeForeignBrief({
        'files': const <Object?>[],
        'skills': const [
          {
            'name': 'legacy-skill',
            'text': '- legacy-skill: Desc (/s/SKILL.md)',
          },
        ],
      });
      expect(legacy.commandsKnown, isFalse);
      expect(legacy.commands, isEmpty);

      final modern = RemotePluginHost.decodeForeignBrief({
        'files': const <Object?>[],
        'skills': const <Object?>[],
        'commands': const <Object?>[],
      });
      expect(modern.commandsKnown, isTrue);

      final cwd = Directory.systemTemp.createTempSync('brief-compat-');
      addTearDown(() => cwd.deleteSync(recursive: true));

      Future<Map<String, Object?>> captureBrief(ForeignBrief brief) async {
        Map<String, Object?>? captured;
        final process = PluginProcess(
          pluginId: 'test-plg',
          pluginDir: cwd.path,
          entryPath: 'src/index.ts',
          pluginDataDir: p.join(cwd.path, 'data'),
          logsDir: p.join(cwd.path, 'logs'),
          channelFactory: (_) async => _MockChannel((ch, msg) {
            final id = msg['id'];
            if (id == null) return;
            switch (msg['method']) {
              case 'initialize':
                ch.sendResult(id, {'protocolVersion': 2});
              case 'session/create':
                captured = ((msg['params']! as Map)['brief']! as Map).cast();
                ch.sendResult(id, {'ok': true});
              default:
                ch.sendResult(id, const <String, Object?>{});
            }
          }),
        );
        addTearDown(process.stop);
        final transport = await PluginClaudeTransport.start(
          ClaudeLaunch(cwd: cwd.path),
          pluginId: 'test-plg',
          label: 'TestPlg',
          protocolMode: 'claude-stream',
          store: SessionStore(
            sessionId: 's-${brief.commandsKnown}',
            cwd: cwd.path,
          ),
          environment: const {},
          brief: brief,
          createKernel: (ctx) => PluginKernel(
            descriptor: KernelDescriptor(
              id: 'test-plg',
              label: 'TestPlg',
              icon: Icons.hub_outlined,
              description: 'Test',
              create: (_) => throw UnimplementedError(),
            ),
            context: ctx,
            process: process,
            instanceId: 'inst-${brief.commandsKnown}',
          ),
        );
        addTearDown(transport.close);
        transport.write({
          'type': 'control_request',
          'request_id': 'init-1',
          'request': {'subtype': 'initialize'},
        });
        for (var i = 0; i < 50 && captured == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        return captured!;
      }

      final legacyPayload = await captureBrief(legacy);
      expect(legacyPayload.containsKey('commands'), isFalse);
      expect((legacyPayload['skills']! as List).length, 1);

      final modernPayload = await captureBrief(modern);
      expect(modernPayload.containsKey('commands'), isTrue);
      expect(modernPayload['commands'], isEmpty);
    },
  );
}
