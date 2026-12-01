import 'package:baocode/workspace/workspace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'only saved visible SSH projects can be reopened by a local launcher',
    () {
      const saved = 'ssh://dev/srv/app';
      const recent = 'ssh://dev/srv/recent';
      const hidden = 'ssh://dev/srv/hidden';
      final workspace = Workspace(
        projects: const [Project('app', saved), Project('hidden', hidden)],
      );

      // A loaded sidebar/recent entry is a saved project even when it has no
      // session yet; hidden, unknown, malformed, or local paths are rejected.
      workspace.openIdeFolder(saved);
      workspace.openIdeFolder(recent);
      workspace.hideProject(const Project('hidden', hidden));
      expect(workspace.isSavedVisibleRemoteProject(saved), isTrue);
      expect(workspace.isSavedVisibleRemoteProject(recent), isTrue);
      expect(workspace.isSavedVisibleRemoteProject(hidden), isFalse);
      expect(
        workspace.isSavedVisibleRemoteProject('ssh://dev/srv/other'),
        isFalse,
      );
      expect(workspace.isSavedVisibleRemoteProject('ssh:///srv/app'), isFalse);
      expect(workspace.isSavedVisibleRemoteProject('/local/project'), isFalse);
    },
  );

  test(
    'removing an SSH host hides recent IDE folders and files on that host',
    () async {
      const saved = 'ssh://dev/srv/app';
      const recent = 'ssh://dev/srv/recent';
      const manuallyHidden = 'ssh://dev/srv/hidden';
      const recentFile = 'ssh://dev/srv/app/lib/main.dart';
      final workspace = Workspace(
        projects: const [
          Project('app', saved),
          Project('hidden', manuallyHidden),
        ],
      );

      workspace.addSshHost('dev');
      workspace.openIdeFolder(recent);
      workspace.addRecentFile(recentFile);
      workspace.hideProject(const Project('hidden', manuallyHidden));

      expect(workspace.isSavedVisibleRemoteProject(saved), isTrue);
      expect(workspace.isSavedVisibleRemoteProject(recent), isTrue);
      expect(workspace.isSavedVisibleRemoteProject(manuallyHidden), isFalse);
      expect(workspace.isSavedVisibleRemoteFile(recentFile), isTrue);
      expect(
        workspace.isSavedVisibleRemoteFile('ssh://dev/srv/app/lib/other.dart'),
        isFalse,
      );

      // Ensure removeSshHost records a strictly newer timestamp than the
      // earlier manual hideProject call.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      workspace.removeSshHost('dev');
      expect(workspace.isSavedVisibleRemoteProject(saved), isFalse);
      expect(workspace.isSavedVisibleRemoteProject(recent), isFalse);
      expect(workspace.isSavedVisibleRemoteFile(recentFile), isFalse);

      // Adding the host back restores what went with it, not what was hidden
      // individually beforehand.
      workspace.addSshHost('dev');
      expect(workspace.isSavedVisibleRemoteProject(saved), isTrue);
      expect(workspace.isSavedVisibleRemoteProject(recent), isTrue);
      expect(workspace.isSavedVisibleRemoteProject(manuallyHidden), isFalse);
      expect(workspace.isSavedVisibleRemoteFile(recentFile), isTrue);
    },
  );
}
