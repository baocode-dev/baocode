import 'dart:async';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/git.dart';
import 'package:baocode/remote/remote_command_proxy.dart';
import 'package:baocode/tool_plugins/tool_plugins.dart';
import 'package:baocode/tool_plugins/tool_spec.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool_plugins/rtk_entry.dart';

class _Host extends RemoteClient {
  _Host() : super(RpcPeer(const Stream.empty(), (_) {}));

  IdeGitOutput response = const IdeGitOutput(0, 'rtk 1.2.1');
  final calls = <List<String>>[];

  @override
  Future<IdeGitOutput> run(
    String executable,
    List<String> arguments, {
    String? cwd,
    Map<String, String>? environment,
    String? stdin,
    bool login = true,
    Future<void>? cancel,
  }) async {
    calls.add([executable, ...arguments]);
    return response;
  }
}

void main() {
  late _Host host;
  setUp(() {
    host = _Host();
    ToolPlugins.remoteTools['rtk'] = ToolSpec.parse(rtkEntry['tool'])!;
  });
  tearDown(() => ToolPlugins.remoteTools.clear());

  test(
    'missing, incompatible and unrelated binaries never get a hook',
    () async {
      for (final output in [
        const IdeGitOutput(127, ''),
        const IdeGitOutput(1, '', 'GLIBC not found'),
        const IdeGitOutput(0, 'another tool'),
      ]) {
        host.response = output;
        expect(await RemoteCommandProxy.find(host, 'claude-code'), isNull);
        expect(await RemoteCommandProxy.find(host, 'codex'), isNull);
      }
      expect(await RemoteCommandProxy.find(host, 'unrelated'), isNull);
      expect(host.calls, hasLength(6));
    },
  );

  test('rewrite accepts a prefix only and respects a policy denial', () async {
    final proxy = (await RemoteCommandProxy.find(host, 'codex'))!;
    final stop = Completer<void>();
    Future<String> rewrite() =>
        proxy.rewrite('git status', '/project', stop.future);
    for (final code in [0, 3]) {
      host.response = IdeGitOutput(code, 'rtk git status\n');
      expect(await rewrite(), 'rtk git status');
      expect(host.calls.last, ['rtk', 'rewrite', '--', 'git status']);
    }
    for (final output in [
      const IdeGitOutput(3, 'rtk git status; echo unexpected'),
      const IdeGitOutput(1, 'rtk git status'),
      const IdeGitOutput(2, ''),
      const IdeGitOutput(127, ''),
    ]) {
      host.response = output;
      expect(await rewrite(), 'git status');
    }
    host.response = const IdeGitOutput(2, 'blocked');
    await expectLater(rewrite(), throwsStateError);
    final count = host.calls.length;
    expect(await proxy.rewrite('rtk ls', '/project', stop.future), 'rtk ls');
    expect(host.calls.length, count);
    stop.complete();
  });
}
