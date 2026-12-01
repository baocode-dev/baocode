import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/remote/remote_location.dart';
import 'package:baocode/workspace/workspace.dart';

void main() {
  test('only saved visible SSH projects can be reopened by a local launcher', () {
    const saved = 'ssh://dev/srv/app';
    const recent = 'ssh://dev/srv/recent';
    const hidden = 'ssh://dev/srv/hidden';
    final workspace = Workspace(
      projects: const [
        Project('app', saved),
        Project('hidden', hidden),
      ],
    );

    // A loaded sidebar/recent entry is a saved project even when it has no
    // session yet; the arbitrary sibling directory is not.
    workspace.openIdeFolder(saved);
    workspace.openIdeFolder(recent);
    workspace.hideProject(const Project('hidden', hidden));
    expect(workspace.isSavedVisibleProject(saved), isTrue);
    expect(workspace.isSavedVisibleProject(recent), isTrue);
    expect(workspace.isSavedVisibleProject('ssh://dev/srv/other'), isFalse);
    expect(workspace.isSavedVisibleProject('/local/project'), isFalse);
    expect(RemoteLocation.isRemote(saved), isTrue);
  });
}
