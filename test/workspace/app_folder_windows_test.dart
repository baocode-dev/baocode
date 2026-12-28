import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('Workspace.normalizeWindowsAbsolutePath', () {
    test('normalizes drive-letter and UNC paths without Directory.current', () {
      expect(
        Workspace.normalizeWindowsAbsolutePath(r'C:\Users\Alice\App'),
        'c:/users/alice/app',
      );
      expect(
        Workspace.normalizeWindowsAbsolutePath('c:/Users\\Alice/App/'),
        'c:/users/alice/app',
      );
      expect(Workspace.normalizeWindowsAbsolutePath(r'C:\'), 'c:/');
      expect(Workspace.normalizeWindowsAbsolutePath('D:/'), 'd:/');
      expect(
        Workspace.normalizeWindowsAbsolutePath(r'\\Server\Share\Bots\Bot1'),
        '//server/share/bots/bot1',
      );
      expect(
        Workspace.normalizeWindowsAbsolutePath('//SERVER/Share/Bots/'),
        '//server/share/bots',
      );
      expect(
        Workspace.normalizeWindowsAbsolutePath(r'\\Server\Share'),
        '//server/share',
      );
      expect(
        Workspace.normalizeWindowsAbsolutePath(r'C:\Users\Alice\.hidden'),
        'c:/users/alice/.hidden',
      );
    });

    test('returns null for non-normalized, relative, or special paths', () {
      expect(Workspace.normalizeWindowsAbsolutePath(r'relative\path'), isNull);
      expect(Workspace.normalizeWindowsAbsolutePath('C:relative'), isNull);
      expect(Workspace.normalizeWindowsAbsolutePath(r'\root\relative'), isNull);
      expect(
        Workspace.normalizeWindowsAbsolutePath(r'C:\Users\app\..\app2'),
        isNull,
      );
      expect(Workspace.normalizeWindowsAbsolutePath(r'C:\Users\.\app'), isNull);
      expect(
        Workspace.normalizeWindowsAbsolutePath(r'\\?\C:\Users\app'),
        isNull,
      );
      expect(Workspace.normalizeWindowsAbsolutePath(r'\\.\pipe\foo'), isNull);
      expect(Workspace.normalizeWindowsAbsolutePath(r'\\server'), isNull);
      expect(
        Workspace.normalizeWindowsAbsolutePath(r'\\server\\share'),
        isNull,
      );
      expect(
        Workspace.normalizeWindowsAbsolutePath('ssh://dev/home/me/app'),
        isNull,
      );
    });
  });

  group('Workspace.isPathWithinOrEqual (Windows)', () {
    final win = p.windows;

    test(
      'matches drive-letter paths case-insensitively with mixed slashes',
      () {
        const root = r'C:\Users\Alice\AppData\Roaming\baocode\bots';
        expect(Workspace.isPathWithinOrEqual(root, root, context: win), isTrue);
        expect(
          Workspace.isPathWithinOrEqual(
            root,
            r'c:\users\alice\appdata\roaming\baocode\bots',
            context: win,
          ),
          isTrue,
        );
        expect(
          Workspace.isPathWithinOrEqual(
            root,
            'c:/Users/Alice/AppData/Roaming/baocode/bots/bot-1',
            context: win,
          ),
          isTrue,
        );
        expect(
          Workspace.isPathWithinOrEqual(
            '$root\\',
            r'C:\Users\Alice\AppData\Roaming\baocode\bots\bot-1\sub',
            context: win,
          ),
          isTrue,
        );
        expect(
          Workspace.isPathWithinOrEqual(
            r'C:\',
            r'c:\Users\Alice',
            context: win,
          ),
          isTrue,
        );
        expect(
          Workspace.isPathWithinOrEqual(
            r'C:\',
            r'D:\Users\Alice',
            context: win,
          ),
          isFalse,
        );
      },
    );

    test('enforces path segment boundary safety on Windows drive paths', () {
      const root = r'C:\Users\app';
      expect(
        Workspace.isPathWithinOrEqual(root, r'C:\Users\app2', context: win),
        isFalse,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          r'C:\Users\app2\nested',
          context: win,
        ),
        isFalse,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          'c:/users/app_extra/file',
          context: win,
        ),
        isFalse,
      );
      expect(
        Workspace.isPathWithinOrEqual(root, r'D:\Users\app\sub', context: win),
        isFalse,
      );
    });

    test('matches UNC paths case-insensitively with boundary safety', () {
      const root = r'\\Fileserver\TeamShare\app';
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          r'\\fileserver\teamshare\app',
          context: win,
        ),
        isTrue,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          '//FILESERVER/TeamShare/app/bot1',
          context: win,
        ),
        isTrue,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          r'\\fileserver\teamshare\app2',
          context: win,
        ),
        isFalse,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          r'\\fileserver\teamshare\app2\bot1',
          context: win,
        ),
        isFalse,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          r'\\Fileserver\Share',
          r'\\fileserver\share\bot1',
          context: win,
        ),
        isTrue,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          r'\\Fileserver\Share',
          r'\\fileserver\share2\bot1',
          context: win,
        ),
        isFalse,
      );
    });

    test('handles dot-segment fallback and remote ssh:// locations safely', () {
      const root = r'C:\Users\app';
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          r'C:\Users\app\..\app2',
          context: win,
        ),
        isFalse,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          r'C:\Users\other\..\app\sub',
          context: win,
        ),
        isTrue,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          'ssh://dev/home/me/app',
          context: win,
        ),
        isFalse,
      );
    });
  });

  group('Workspace.isPathWithinOrEqual (POSIX)', () {
    final posix = p.posix;

    test('preserves POSIX behavior and boundary safety', () {
      const root = '/Users/alice/app';
      expect(Workspace.isPathWithinOrEqual(root, root, context: posix), isTrue);
      expect(
        Workspace.isPathWithinOrEqual('$root/', root, context: posix),
        isTrue,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          '/Users/alice/app/bot',
          context: posix,
        ),
        isTrue,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          '/Users/alice/app2',
          context: posix,
        ),
        isFalse,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          '/Users/alice/App/bot',
          context: posix,
        ),
        isFalse,
      );
      expect(
        Workspace.isPathWithinOrEqual(
          root,
          'ssh://dev/Users/alice/app/bot',
          context: posix,
        ),
        isFalse,
      );
    });
  });

  group('Workspace.isVisibleInSidebar', () {
    test('evaluates isAppFolder at most once per thread', () {
      final project = const Project('demo', '/Users/alice/demo');
      final workspace = Workspace(
        projects: [project],
        kernels: [MockKernels.claudeCode],
      );
      addTearDown(workspace.dispose);
      workspace.appFolderRoot = '/Users/alice/bots';
      var setupChecks = 0;
      workspace.agentSetup = (path) {
        setupChecks++;
        return null;
      };
      final thread = workspace.create(project: project);
      setupChecks = 0;

      expect(workspace.isVisibleInSidebar(thread), isTrue);
      expect(setupChecks, 1);

      // Hidden project short-circuits before calling isAppFolder at all.
      workspace.hideProject(project);
      setupChecks = 0;
      expect(workspace.isVisibleInSidebar(thread), isFalse);
      expect(setupChecks, 0);
    });
  });
}
