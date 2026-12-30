import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show FileIndex;
import 'package:baocode/kernel/claude_code/core_ripgrep_io.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  tearDown(CoreRipgrep.resetCacheForTesting);

  test(
    'rg on the core\'s PATH runs Claude Code\'s build as ripgrep (#883)',
    () async {
      final temp = await Directory.systemTemp.createTemp('core_ripgrep');
      addTearDown(() => temp.delete(recursive: true));
      // Says what it was run as, and with what.
      final build = File(p.join(temp.path, "it's claude"))
        ..writeAsStringSync('#!/bin/sh\necho "\$ARGV0" "\$@"\n');
      await Process.run('chmod', ['755', build.path]);

      final bin = await CoreRipgrep.writeShims(
        p.join(temp.path, 'bin'),
        build.path,
      );
      final result = await Process.run(
        'sh',
        ['-c', 'rg --files "a b"'],
        environment: {'PATH': '$bin:/usr/bin:/bin'},
      );
      expect(result.stdout, 'rg --files a b\n');

      // Written again only where it changed.
      final shim = File(p.join(bin, 'rg'));
      final written = shim.lastModifiedSync();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await CoreRipgrep.writeShims(bin, build.path);
      expect(shim.lastModifiedSync(), written);

      // cmd.exe's too, on Windows.
      await CoreRipgrep.writeShims(bin, r'C:\b\claude.exe', windows: true);
      expect(
        File(p.join(bin, 'rg.cmd')).readAsStringSync(),
        contains(r'"C:\b\claude.exe" %*'),
      );
    },
    skip: Platform.isWindows ? 'POSIX shell scripts' : null,
  );

  test('addTo caches and deduplicates concurrent PATH/shim probes and does not '
      'poison cache on transient errors', () async {
    final temp = await Directory.systemTemp.createTemp('core_rg_cache');
    addTearDown(() => temp.delete(recursive: true));
    final emptyDir = await Directory(p.join(temp.path, 'empty')).create();
    final dataDir = await Directory(p.join(temp.path, 'data')).create();
    final fakeExe = File(p.join(temp.path, 'claude'))..writeAsStringSync('bin');
    final previousDataDir = DataDirectory.current;
    DataDirectory.current = DataDirectory(dataDir.path);
    addTearDown(() => DataDirectory.current = previousDataDir);

    // 1. Transient failure must not poison cache for subsequent calls.
    var locateCalls = 0;
    CoreRipgrep.locateExecutableForTesting = () async {
      locateCalls++;
      if (locateCalls == 1) throw StateError('transient locate failure');
      return fakeExe.path;
    };
    var probeCalls = 0;
    CoreRipgrep.isRipgrepForTesting = (exe) async {
      probeCalls++;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return exe == fakeExe.path;
    };

    final failedEnv = {'PATH': emptyDir.path};
    await CoreRipgrep.addTo(failedEnv);
    expect(failedEnv.containsKey(FileIndex.multicallVariable), isFalse);
    expect(locateCalls, 1);

    // 2. Five concurrent session_new calls share one resolution and shim write.
    final envs = [
      for (var i = 0; i < 5; i++) {'PATH': emptyDir.path},
    ];
    await Future.wait([for (final env in envs) CoreRipgrep.addTo(env)]);
    expect(locateCalls, 2);
    expect(probeCalls, 1);
    final expectedBin = p.join(dataDir.path, 'bin');
    for (final env in envs) {
      expect(env[FileIndex.multicallVariable], fakeExe.path);
      expect(env['PATH'], startsWith(expectedBin));
    }

    // 3. Subsequent call hits cache with zero extra locate/probe calls.
    final cachedEnv = {'PATH': emptyDir.path};
    await CoreRipgrep.addTo(cachedEnv);
    expect(locateCalls, 2);
    expect(probeCalls, 1);
    expect(cachedEnv[FileIndex.multicallVariable], fakeExe.path);

    // 4. When rg already exists on PATH, addTo short-circuits without probing.
    if (!Platform.isWindows) {
      final rgBinDir = await Directory(p.join(temp.path, 'has_rg')).create();
      final rgFile = File(p.join(rgBinDir.path, 'rg'))
        ..writeAsStringSync('#!/bin/sh\necho ripgrep\n');
      await Process.run('chmod', ['755', rgFile.path]);
      final existingEnv = {'PATH': rgBinDir.path};
      await CoreRipgrep.addTo(existingEnv);
      expect(locateCalls, 2);
      expect(existingEnv.containsKey(FileIndex.multicallVariable), isFalse);
      expect(existingEnv['PATH'], rgBinDir.path);
    }
  });

  test(
    'addTo evicts resolution cache on transient _probeRipgrep timeout and '
    'recovers on next call, while caching permanent non-ripgrep results',
    () async {
      final temp = await Directory.systemTemp.createTemp('core_rg_transient');
      addTearDown(() => temp.delete(recursive: true));
      final emptyDir = await Directory(p.join(temp.path, 'empty')).create();
      final dataDir = await Directory(p.join(temp.path, 'data')).create();
      final fakeExe = File(p.join(temp.path, 'claude'))
        ..writeAsStringSync('bin');
      final nonRgExe = File(p.join(temp.path, 'other'))
        ..writeAsStringSync('bin');
      final previousDataDir = DataDirectory.current;
      DataDirectory.current = DataDirectory(dataDir.path);
      addTearDown(() => DataDirectory.current = previousDataDir);

      var probeAttempts = 0;
      CoreRipgrep.locateExecutableForTesting = () async => fakeExe.path;
      CoreRipgrep.probeRipgrepForTesting = (exe) async {
        probeAttempts++;
        if (probeAttempts == 1) {
          return (isRipgrep: false, transientFailure: true);
        }
        return (isRipgrep: true, transientFailure: false);
      };

      // 1. First call hits a transient probe timeout: leaves env untouched AND
      // must NOT permanently cache null in _resolutions or _ripgrepChecks.
      final firstEnv = {'PATH': emptyDir.path};
      await CoreRipgrep.addTo(firstEnv);
      expect(firstEnv.containsKey(FileIndex.multicallVariable), isFalse);
      expect(probeAttempts, 1);

      // 2. Next call retries probe and succeeds.
      final secondEnv = {'PATH': emptyDir.path};
      await CoreRipgrep.addTo(secondEnv);
      expect(probeAttempts, 2);
      expect(secondEnv[FileIndex.multicallVariable], fakeExe.path);
      expect(secondEnv['PATH'], startsWith(p.join(dataDir.path, 'bin')));

      // 3. Permanent non-ripgrep probe IS cached and does not re-probe.
      CoreRipgrep.resetCacheForTesting();
      var nonRgProbes = 0;
      CoreRipgrep.locateExecutableForTesting = () async => nonRgExe.path;
      CoreRipgrep.probeRipgrepForTesting = (exe) async {
        nonRgProbes++;
        return (isRipgrep: false, transientFailure: false);
      };
      await CoreRipgrep.addTo({'PATH': emptyDir.path});
      await CoreRipgrep.addTo({'PATH': emptyDir.path});
      expect(nonRgProbes, 1);
    },
  );
}
