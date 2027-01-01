import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/local.dart'
    show
        ProcessTableEntry,
        WindowsProcessIdentity,
        snapshotProcessTreeSync,
        stopProcessTree;
import 'package:bao_remote/server.dart' show RemoteLspRegistry;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('bao-remote-lsp-registry-');
    file = File(p.join(dir.path, 'lsp-processes.json'));
  });

  tearDown(() => dir.deleteSync(recursive: true));

  List<Map<String, Object?>> readProcesses() {
    final decoded = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    return (decoded['processes'] as List).cast<Map<String, Object?>>();
  }

  Future<void> Function(int pid, {int? creationTime}) wiredWindowsStopTree({
    required List<ProcessTableEntry> table,
    required Map<int, WindowsProcessIdentity> ids,
    required List<(int, int?)> terminated,
  }) =>
      (targetPid, {int? creationTime}) => stopProcessTree(
        targetPid,
        creationTime: creationTime,
        windows: true,
        windowsSnapshot: (snapPid, {expectedCreationTime}) =>
            snapshotProcessTreeSync(
              snapPid,
              windows: true,
              expectedCreationTime: expectedCreationTime,
              windowsListRelations: () => table,
              windowsIdentityOf: (idPid) => ids[idPid],
            ),
        windowsReapSurvivors: (snap) {
          for (final descPid in snap.descendants.reversed) {
            terminated.add((descPid, snap.windowsCreationTimes[descPid]));
          }
        },
        windowsTerminate: (termPid, {expectedCreationTime}) {
          terminated.add((termPid, expectedCreationTime));
          return true;
        },
      );

  group('RemoteLspRegistry Windows creationTime verification', () {
    test(
      'records creationTime and reaps orphaned LSP tree from a dead daemon',
      () async {
        final ids = <int, WindowsProcessIdentity>{
          900: (
            pid: 900,
            creationTime: 10000,
            executable: r'C:\tools\rust-analyzer.exe',
          ),
          950: (
            pid: 950,
            creationTime: 10050,
            executable: r'C:\tools\worker.exe',
          ),
        };
        // Root 900 is owned by dead daemon 4000 (not a child of current pid).
        const table = [
          (pid: 900, ppid: 4000, pgid: 0),
          (pid: 950, ppid: 900, pgid: 0),
        ];

        final oldReg = RemoteLspRegistry(
          file: file,
          sessionId: 'old-session',
          daemonPid: 4000,
          windows: true,
          commandOf: (_) async => r'C:\tools\rust-analyzer.exe',
          creationTimeOf: (idPid) => ids[idPid]?.creationTime,
        );
        await oldReg.register(
          processPid: 900,
          serverId: 'rust-analyzer',
          cwd: dir.path,
          executable: 'rust-analyzer.exe',
        );

        final saved = readProcesses();
        expect(saved, hasLength(1));
        expect(saved.single['creationTime'], 10000);

        final terminated = <(int, int?)>[];
        final newReg = RemoteLspRegistry(
          file: file,
          sessionId: 'new-session',
          daemonPid: 5000,
          windows: true,
          isAlive: (targetPid) async => targetPid == 900 || targetPid == 950,
          creationTimeOf: (idPid) => ids[idPid]?.creationTime,
          stopTree: wiredWindowsStopTree(
            table: table,
            ids: ids,
            terminated: terminated,
          ),
        );

        final reaped = await newReg.reapDeadOrphans();
        expect(reaped, 1);
        expect(terminated, [(950, 10050), (900, 10000)]);
        expect(readProcesses(), isEmpty);
      },
    );

    test(
      'reaps conflicting LSP tree from an unlinked alive daemon on Windows',
      () async {
        final ids = <int, WindowsProcessIdentity>{
          910: (
            pid: 910,
            creationTime: 20000,
            executable: r'C:\tools\tsserver.exe',
          ),
          960: (
            pid: 960,
            creationTime: 20010,
            executable: r'C:\tools\node.exe',
          ),
        };
        const table = [
          (pid: 910, ppid: 4100, pgid: 0),
          (pid: 960, ppid: 910, pgid: 0),
        ];

        final oldReg = RemoteLspRegistry(
          file: file,
          sessionId: 'old-session',
          daemonPid: 4100,
          windows: true,
          commandOf: (_) async => r'C:\tools\tsserver.exe',
          creationTimeOf: (idPid) => ids[idPid]?.creationTime,
        );
        await oldReg.register(
          processPid: 910,
          serverId: 'typescript',
          cwd: dir.path,
          executable: 'tsserver.exe',
        );
        await oldReg.setLinked(false);

        final terminated = <(int, int?)>[];
        final newReg = RemoteLspRegistry(
          file: file,
          sessionId: 'new-session',
          daemonPid: 5100,
          windows: true,
          isAlive: (targetPid) async =>
              targetPid == 4100 || targetPid == 910 || targetPid == 960,
          creationTimeOf: (idPid) => ids[idPid]?.creationTime,
          stopTree: wiredWindowsStopTree(
            table: table,
            ids: ids,
            terminated: terminated,
          ),
        );

        final reaped = await newReg.reapConflicting(
          serverId: 'typescript',
          cwd: dir.path,
        );
        expect(reaped, 1);
        expect(terminated, [(960, 20010), (910, 20000)]);
        expect(readProcesses(), isEmpty);
      },
    );

    test('never kills a reused PID whose live creationTime differs', () async {
      final oldReg = RemoteLspRegistry(
        file: file,
        sessionId: 'old-session',
        daemonPid: 4000,
        windows: true,
        commandOf: (_) async => r'C:\tools\rust-analyzer.exe',
        creationTimeOf: (_) => 10000,
      );
      await oldReg.register(
        processPid: 900,
        serverId: 'rust-analyzer',
        cwd: dir.path,
        executable: 'rust-analyzer.exe',
      );

      // PID 900 was reused by an unrelated process with a newer creationTime.
      final liveIds = <int, WindowsProcessIdentity>{
        900: (
          pid: 900,
          creationTime: 99999,
          executable: r'C:\Windows\notepad.exe',
        ),
        950: (
          pid: 950,
          creationTime: 100000,
          executable: r'C:\Windows\child.exe',
        ),
      };
      const liveTable = [
        (pid: 900, ppid: 7777, pgid: 0),
        (pid: 950, ppid: 900, pgid: 0),
      ];

      final terminated = <(int, int?)>[];
      var stopCalled = false;
      final newReg = RemoteLspRegistry(
        file: file,
        sessionId: 'new-session',
        daemonPid: 5000,
        windows: true,
        isAlive: (targetPid) async => targetPid == 900 || targetPid == 950,
        commandOf: (_) async => r'C:\tools\rust-analyzer.exe',
        creationTimeOf: (idPid) => liveIds[idPid]?.creationTime,
        stopTree: (targetPid, {int? creationTime}) {
          stopCalled = true;
          return wiredWindowsStopTree(
            table: liveTable,
            ids: liveIds,
            terminated: terminated,
          )(targetPid, creationTime: creationTime);
        },
      );

      final reaped = await newReg.reapDeadOrphans();
      expect(reaped, 0);
      expect(stopCalled, isFalse);
      expect(terminated, isEmpty);
      // The stale record for the replaced PID is pruned.
      expect(readProcesses(), isEmpty);
    });

    test(
      'reads legacy registry without creationTime, refuses to kill while alive '
      'without erasing the entry, and prunes once exited',
      () async {
        file.writeAsStringSync(
          jsonEncode({
            'sessions': {
              'legacy-session': {
                'daemonPid': 4000,
                'linked': false,
                'updatedAt': 1700000000000,
              },
            },
            'processes': [
              {
                'pid': 900,
                'daemonPid': 4000,
                'sessionId': 'legacy-session',
                'serverId': 'rust-analyzer',
                'cwd': dir.path,
                'executable': 'rust-analyzer.exe',
                'command': r'C:\tools\rust-analyzer.exe',
                'startedAt': 1700000000000,
              },
            ],
          }),
        );

        var alive = true;
        var stopCalled = false;
        final newReg = RemoteLspRegistry(
          file: file,
          sessionId: 'new-session',
          daemonPid: 5000,
          windows: true,
          isAlive: (targetPid) async => alive && targetPid == 900,
          commandOf: (_) async => r'C:\tools\rust-analyzer.exe',
          creationTimeOf: (_) => 12345,
          stopTree: (_, {int? creationTime}) async {
            stopCalled = true;
          },
        );

        // Alive legacy entry: not killed, not counted as reaped, and kept on disk.
        expect(await newReg.reapDeadOrphans(), 0);
        expect(stopCalled, isFalse);
        final kept = readProcesses();
        expect(kept, hasLength(1));
        expect(kept.single['pid'], 900);
        expect(kept.single.containsKey('creationTime'), isFalse);

        // Once the legacy PID actually exits, the next pass prunes it cleanly.
        alive = false;
        expect(await newReg.reapDeadOrphans(), 0);
        expect(stopCalled, isFalse);
        expect(readProcesses(), isEmpty);
      },
    );

    test(
      'keeps alive legacy Windows entry untouched on reapConflicting too',
      () async {
        final normalizedCwd = Platform.isWindows
            ? p.normalize(p.absolute(dir.path)).toLowerCase()
            : p.normalize(p.absolute(dir.path));
        file.writeAsStringSync(
          jsonEncode({
            'sessions': {
              'legacy-session': {
                'daemonPid': 4200,
                'linked': false,
                'updatedAt': 1700000000000,
              },
            },
            'processes': [
              {
                'pid': 920,
                'daemonPid': 4200,
                'sessionId': 'legacy-session',
                'serverId': 'rust-analyzer',
                'cwd': normalizedCwd,
                'executable': 'rust-analyzer.exe',
                'command': r'C:\tools\rust-analyzer.exe',
                'startedAt': 1700000000000,
              },
            ],
          }),
        );

        var stopCalled = false;
        final newReg = RemoteLspRegistry(
          file: file,
          sessionId: 'new-session',
          daemonPid: 5200,
          windows: true,
          isAlive: (targetPid) async => targetPid == 4200 || targetPid == 920,
          commandOf: (_) async => r'C:\tools\rust-analyzer.exe',
          creationTimeOf: (_) => 12345,
          stopTree: (_, {int? creationTime}) async {
            stopCalled = true;
          },
        );

        expect(
          await newReg.reapConflicting(
            serverId: 'rust-analyzer',
            cwd: dir.path,
          ),
          0,
        );
        expect(stopCalled, isFalse);
        expect(readProcesses(), hasLength(1));
      },
    );

    test(
      'POSIX mode continues to verify by command line without creationTime',
      () async {
        final oldReg = RemoteLspRegistry(
          file: file,
          sessionId: 'old-posix',
          daemonPid: 4300,
          windows: false,
          commandOf: (_) async => '/usr/bin/rust-analyzer --stdio',
        );
        await oldReg.register(
          processPid: 930,
          serverId: 'rust-analyzer',
          cwd: dir.path,
          executable: 'rust-analyzer',
        );
        expect(readProcesses().single.containsKey('creationTime'), isFalse);

        final stopped = <(int, int?)>[];
        final newReg = RemoteLspRegistry(
          file: file,
          sessionId: 'new-posix',
          daemonPid: 5300,
          windows: false,
          isAlive: (targetPid) async => targetPid == 930,
          commandOf: (_) async => '/usr/bin/rust-analyzer --stdio',
          stopTree: (targetPid, {int? creationTime}) async {
            stopped.add((targetPid, creationTime));
          },
        );

        expect(await newReg.reapDeadOrphans(), 1);
        expect(stopped, [(930, null)]);
        expect(readProcesses(), isEmpty);
      },
    );
  });
}
