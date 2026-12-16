import 'dart:io';

import 'package:baocode/kernel/antigravity/agy_runtime_io.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'LocalAgyRuntime.signIn patches onboarding URL via PATH shim and cleans up',
    () async {
      final temp = await Directory.systemTemp.createTemp('agy-local-signin-');
      addTearDown(() async {
        if (temp.existsSync()) await temp.delete(recursive: true);
      });
      final previousDataDir = DataDirectory.current;
      DataDirectory.current = DataDirectory(p.join(temp.path, 'data'));
      addTearDown(() => DataDirectory.current = previousDataDir);

      final launcherName = Platform.isMacOS ? 'open' : 'xdg-open';
      final fakeBin = await Directory(p.join(temp.path, 'fakebin')).create();
      final openLog = File(p.join(temp.path, 'open.log'));
      final fakeLauncher = File(p.join(fakeBin.path, launcherName));
      await fakeLauncher.writeAsString('''#!/bin/sh
printf '%s' "\$1" > "\$FAKE_OPEN_LOG"
''');
      await Process.run('chmod', ['700', fakeLauncher.path]);

      final agyRoot = p.join(temp.path, 'agy');
      final binDir = await Directory(p.join(agyRoot, 'bin', '1.5.32'))
          .create(recursive: true);
      await File(p.join(agyRoot, 'bin', 'current')).writeAsString('1.5.32');
      final shimDirLog = File(p.join(temp.path, 'shim_dir.txt'));
      final fakeAgy = File(p.join(binDir.path, 'antigravity'));
      await fakeAgy.writeAsString('''#!/bin/sh
printf '%s' "\${PATH%%:*}" > "\$SHIM_DIR_LOG"
while IFS= read -r line; do
  case "\$line" in
    *'"method":"initialize"'*)
      printf '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}\\n'
      ;;
    *'"method":"authenticate"'*)
      $launcherName 'http://127.0.0.1:43210/onboarding?login=true&acpOnboarding=1'
      printf '{"jsonrpc":"2.0","id":2,"result":{}}\\n'
      exit 0
      ;;
  esac
done
''');
      await Process.run('chmod', ['700', fakeAgy.path]);

      final runtime = LocalAgyRuntime(
        root: agyRoot,
        environment: () async => {
          'PATH': '${fakeBin.path}:/usr/bin:/bin',
          'FAKE_OPEN_LOG': openLog.path,
          'SHIM_DIR_LOG': shimDirLog.path,
        },
      );

      await runtime.signIn();

      expect(
        await openLog.readAsString(),
        'http://127.0.0.1:43210/onboarding?login=true&acpOnboarding=1&useWebSocket=false',
      );
      final shimDir = (await shimDirLog.readAsString()).trim();
      expect(p.basename(shimDir), startsWith('baocode-agy-open-'));
      expect(Directory(shimDir).existsSync(), isFalse);
    },
    skip: Platform.isWindows ? 'POSIX shell shim' : false,
  );
}
