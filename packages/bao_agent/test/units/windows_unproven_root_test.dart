import 'dart:io' show pid;

import 'package:bao_agent/bao_agent.dart'
    show WindowsProcessIdentity, snapshotProcessTreeSync;
import 'package:flutter_test/flutter_test.dart';

void main() {
  // #2009: a caller without a recorded creation time holds only a PID, which
  // may have passed to another process since.
  test('a root nothing was recorded for must be a child of this process', () {
    WindowsProcessIdentity identity(int target) =>
        (pid: target, creationTime: 1000 + target, executable: r'C:\a.exe');
    List<int> under(int parent) => snapshotProcessTreeSync(
      600,
      windows: true,
      windowsListRelations: () => [
        (pid: 600, ppid: parent, pgid: 0),
        (pid: 700, ppid: 600, pgid: 0),
      ],
      windowsIdentityOf: identity,
    ).descendants;

    expect(under(pid), [700]);
    expect(under(pid + 1), isEmpty);
  });
}
