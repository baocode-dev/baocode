import 'package:bao_remote/acp.dart' show AgyLaunchOptions;
import 'package:baocode/chat/side_panel/file_link.dart';
import 'package:baocode/chat/widgets/markdown_view.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:path/path.dart' as p;

/// The links' addresses and the inline code in [markdown], as the chat
/// parses it.
({List<String> hrefs, List<String> code}) _parsed(String markdown) {
  final hrefs = <String>[], code = <String>[];
  void visit(md.Node node) {
    if (node is! md.Element) return;
    if (node.tag == 'a') hrefs.add(node.attributes['href']!);
    if (node.tag == 'code' && node.attributes['class'] == null) {
      code.add(node.textContent);
    }
    node.children?.forEach(visit);
  }

  MarkdownView.document().parse(markdown).forEach(visit);
  return (hrefs: hrefs, code: code);
}

void main() {
  group('a link\'s address', () {
    test('a path relative to where the agent works, alone or at lines', () {
      expect(FileLink.parseHref('lib/a.dart'), const FileLink('lib/a.dart'));
      expect(
        FileLink.parseHref('lib/a.dart#L12'),
        const FileLink('lib/a.dart', FileLineRange(12)),
      );
      expect(
        FileLink.parseHref('lib/a.dart#L12-L20'),
        const FileLink('lib/a.dart', FileLineRange(12, 20)),
      );
      expect(
        FileLink.parseHref('lib/a.dart#L12-20'),
        const FileLink('lib/a.dart', FileLineRange(12, 20)),
      );
      expect(
        FileLink.parseHref('lib/a.dart#L12C5'),
        const FileLink('lib/a.dart', FileLineRange(12, null, 5)),
      );
    });

    test('a line, a line and column, or lines after a colon', () {
      expect(
        FileLink.parseHref('lib/a.dart:12'),
        const FileLink('lib/a.dart', FileLineRange(12)),
      );
      expect(
        FileLink.parseHref('lib/a.dart:12:5'),
        const FileLink('lib/a.dart', FileLineRange(12, null, 5)),
      );
      expect(
        FileLink.parseHref('lib/a.dart:12-20'),
        const FileLink('lib/a.dart', FileLineRange(12, 20)),
      );
    });

    test('absolute paths, Windows\' and file:// ones', () {
      expect(
        FileLink.parseHref('/Users/me/p/lib/a.dart#L3'),
        const FileLink('/Users/me/p/lib/a.dart', FileLineRange(3)),
      );
      expect(
        FileLink.parseHref(r'C:\p\lib\a.dart:7'),
        const FileLink(r'C:\p\lib\a.dart', FileLineRange(7)),
      );
      expect(
        FileLink.parseHref('C:/p/lib/a.dart'),
        const FileLink('C:/p/lib/a.dart'),
      );
      expect(
        FileLink.parseHref('file:///Users/me/p/a%20b.dart#L2'),
        const FileLink('/Users/me/p/a b.dart', FileLineRange(2)),
      );
      expect(
        FileLink.parseHref('file:///C:/p/a.dart'),
        const FileLink('C:/p/a.dart'),
      );
      // A Windows model's, after the prompt's `/absolute/path`: opened as
      // `\D:\Desktop\…`, not found, before.
      expect(
        FileLink.parseHref('/D:/Desktop/ctf/pelican_bicycle.svg'),
        const FileLink('D:/Desktop/ctf/pelican_bicycle.svg'),
      );
      expect(
        FileLink.parseHref(r'/D:\p\a.dart#L4'),
        const FileLink(r'D:\p\a.dart', FileLineRange(4)),
      );
      expect(
        FileLink.parseHref('</D:/My Project/a.dart>'),
        const FileLink('D:/My Project/a.dart'),
      );
    });

    test('spaces, escaped or in angle brackets', () {
      expect(
        FileLink.parseHref('docs/release%20notes.md#L3'),
        const FileLink('docs/release notes.md', FileLineRange(3)),
      );
      expect(
        FileLink.parseHref('<docs/release notes.md>'),
        const FileLink('docs/release notes.md'),
      );
    });

    test('a heading\'s anchor in a file is the file', () {
      expect(
        FileLink.parseHref('README.md#usage'),
        const FileLink('README.md'),
      );
    });

    test('paths containing `#` in folder or file names (#1342)', () {
      expect(
        FileLink.parseHref('D:/#proj/sample.md'),
        const FileLink('D:/#proj/sample.md'),
      );
      expect(
        FileLink.parseHref(r'D:\#proj\sample.md'),
        const FileLink(r'D:\#proj\sample.md'),
      );
      expect(
        FileLink.parseHref('D:/#proj/sample.md#L12-L20'),
        const FileLink('D:/#proj/sample.md', FileLineRange(12, 20)),
      );
      expect(
        FileLink.parseHref('D:/#proj/sample.md:12'),
        const FileLink('D:/#proj/sample.md', FileLineRange(12)),
      );
      expect(
        FileLink.parseHref('D:/#proj/sample.md#usage'),
        const FileLink('D:/#proj/sample.md'),
      );
      expect(
        FileLink.parseHref('D:/#proj/#notes.md'),
        const FileLink('D:/#proj/#notes.md'),
      );
      expect(
        FileLink.parseHref('D:/#proj/#notes.md#L5'),
        const FileLink('D:/#proj/#notes.md', FileLineRange(5)),
      );
      expect(
        FileLink.parseHref('D:/#proj/issue#1.md'),
        const FileLink('D:/#proj/issue#1.md'),
      );
      expect(
        FileLink.parseHref('D:/#proj/issue#1.md#L7'),
        const FileLink('D:/#proj/issue#1.md', FileLineRange(7)),
      );
      expect(
        FileLink.parseHref('/Users/me/#proj/sample.md'),
        const FileLink('/Users/me/#proj/sample.md'),
      );
      expect(
        FileLink.parseHref('file:///D:/#proj/sample.md'),
        const FileLink('D:/#proj/sample.md'),
      );
      expect(
        FileLink.parseHref('file:///D:/%23proj/sample.md'),
        const FileLink('D:/#proj/sample.md'),
      );
      expect(
        FileLink.parseHref('file:///D:/#proj/sample.md#L12'),
        const FileLink('D:/#proj/sample.md', FileLineRange(12)),
      );
      expect(
        FileLink.parseHref('file:///D:/%23proj/sample.md#L12'),
        const FileLink('D:/#proj/sample.md', FileLineRange(12)),
      );
      expect(
        FileLink.parseHref('file://localhost/D:/#proj/sample.md'),
        const FileLink('D:/#proj/sample.md'),
      );
      expect(
        FileLink.parseHref('local:D:/#proj/sample.md'),
        const FileLink.on(FileLink.userComputer, 'D:/#proj/sample.md'),
      );
      expect(
        FileLink.parseHref('ssh://win/D:/#proj/sample.md#L4'),
        const FileLink.on('win', 'D:/#proj/sample.md', FileLineRange(4)),
      );
      final (:hrefs, code: _) = _parsed(
        '[sample.md](D:/#proj/sample.md) '
        '[line](D:/#proj/sample.md#L10) '
        '[uri](file:///D:/#proj/sample.md)',
      );
      expect(
        [for (final href in hrefs) FileLink.parseHref(href)],
        [
          const FileLink('D:/#proj/sample.md'),
          const FileLink('D:/#proj/sample.md', FileLineRange(10)),
          const FileLink('D:/#proj/sample.md'),
        ],
      );
    });

    test('not a file: the web, mail, other schemes, an anchor, nothing', () {
      for (final href in [
        'https://example.com/a.dart',
        'http://localhost:8080',
        'mailto:a@b.c',
        'vscode://file/a.dart',
        '#usage',
        '',
        '   ',
        null,
      ]) {
        expect(FileLink.parseHref(href), isNull, reason: '$href');
      }
    });

    test('another machine\'s: the user\'s computer, an SSH host', () {
      expect(
        FileLink.parseHref('local:/Users/me/Downloads/a.pdf'),
        const FileLink.on(FileLink.userComputer, '/Users/me/Downloads/a.pdf'),
      );
      expect(
        FileLink.parseHref('<local:///Users/me/My Files/a.md#L3>'),
        const FileLink.on(
          FileLink.userComputer,
          '/Users/me/My Files/a.md',
          FileLineRange(3),
        ),
      );
      expect(
        FileLink.parseHref('local:C:/Users/me/a.txt'),
        const FileLink.on(FileLink.userComputer, 'C:/Users/me/a.txt'),
      );
      expect(
        FileLink.parseHref('ssh://devbox/var/log/app.log#L120-L130'),
        const FileLink.on(
          'devbox',
          '/var/log/app.log',
          FileLineRange(120, 130),
        ),
      );
      expect(
        FileLink.parseHref('ssh://me@10.0.0.2:2222/srv/a.py:7'),
        const FileLink.on('me@10.0.0.2:2222', '/srv/a.py', FileLineRange(7)),
      );
      expect(
        FileLink.parseHref('ssh://win/C:/app/a.cs'),
        const FileLink.on('win', 'C:/app/a.cs'),
      );
      // Where a relative one is from is not known there; a host alone is
      // no file.
      for (final href in ['local:a/b.md', 'ssh://devbox', 'ssh:///a.md']) {
        expect(FileLink.parseHref(href), isNull, reason: href);
      }
    });
  });

  group('inline code', () {
    test('a path, with a line, a column or lines', () {
      expect(FileLink.parseText('lib/a.dart'), const FileLink('lib/a.dart'));
      expect(FileLink.parseText('README.md'), const FileLink('README.md'));
      expect(
        FileLink.parseText('lib/a.dart:42'),
        const FileLink('lib/a.dart', FileLineRange(42)),
      );
      expect(
        FileLink.parseText('lib/a.dart:42:7'),
        const FileLink('lib/a.dart', FileLineRange(42, null, 7)),
      );
      expect(
        FileLink.parseText('src/app.ts#L10-L12'),
        const FileLink('src/app.ts', FileLineRange(10, 12)),
      );
      expect(
        FileLink.parseText(r'C:\repo\main.rs:12:5'),
        const FileLink(r'C:\repo\main.rs', FileLineRange(12, null, 5)),
      );
      expect(
        FileLink.parseText(r'D:\#proj\sample.md'),
        const FileLink(r'D:\#proj\sample.md'),
      );
      expect(
        FileLink.parseText('D:/#proj/sample.md:12'),
        const FileLink('D:/#proj/sample.md', FileLineRange(12)),
      );
      expect(
        FileLink.parseText('D:/#proj/sample.md#L10-L12'),
        const FileLink('D:/#proj/sample.md', FileLineRange(10, 12)),
      );
      expect(FileLink.parseText('.github/workflows/ci.yml'), isNotNull);
    });

    test('code that is not a path', () {
      for (final code in [
        'foo',
        'setState()',
        'a = b',
        'x.y.z()',
        '1.5',
        '...',
        '--verbose',
        'flutter test lib/a.dart',
        'https://example.com/a.dart',
        '"lib/a.dart"',
        '/',
        'Map<String, int>',
      ]) {
        expect(FileLink.parseText(code), isNull, reason: code);
      }
    });

    test('a search\'s match may have spaces', () {
      expect(FileLink.parseText('docs/release notes.md:3'), isNull);
      expect(
        FileLink.parseText('docs/release notes.md:3', blanks: true),
        const FileLink('docs/release notes.md', FileLineRange(3)),
      );
    });
  });

  group('made absolute as the agent\'s tools take them', () {
    test('relative paths join where it works, out of it too; `~` is the '
        'home folder', () {
      final posix = p.Context(style: p.Style.posix);
      String? at(String path, {String? home}) =>
          FileLink(path).resolveIn('/p', paths: posix, home: home);
      expect(at('lib/a.dart'), '/p/lib/a.dart');
      expect(at('/p/lib/a.dart'), '/p/lib/a.dart');
      expect(at('../q/a.dart'), '/q/a.dart');
      expect(at('/etc/hosts'), '/etc/hosts');
      expect(at('lib/../../x'), '/x');
      expect(at('~/a.dart', home: '/home/me'), '/home/me/a.dart');
      expect(at('~', home: '/home/me'), '/home/me');
      // No home known, or another user's.
      expect(at('~/a.dart'), isNull);
      expect(at('~bob/a.dart', home: '/home/me'), isNull);
      expect(at(''), isNull);
    });

    test('a Windows project\'s paths, as its host spells them', () {
      final windows = p.Context(style: p.Style.windows);
      expect(
        const FileLink('lib/a.dart').resolveIn(r'C:\p', paths: windows),
        r'C:\p\lib\a.dart',
      );
      expect(
        const FileLink(r'C:\p\lib\a.dart').resolveIn(r'C:\p', paths: windows),
        r'C:\p\lib\a.dart',
      );
      expect(
        const FileLink(r'D:\other\a.dart').resolveIn(r'C:\p', paths: windows),
        r'D:\other\a.dart',
      );
      expect(
        const FileLink(r'~\a.dart')
            .resolveIn(r'C:\p', paths: windows, home: r'C:\Users\me'),
        r'C:\Users\me\a.dart',
      );
      // Another user's, not this one's.
      expect(
        const FileLink(r'~bob\a.dart')
            .resolveIn(r'C:\p', paths: windows, home: r'C:\Users\me'),
        isNull,
      );
      // A code citation's `/D:/…`, the drive's.
      expect(
        const FileLink('/D:/other/a.dart').resolveIn(r'C:\p', paths: windows),
        r'D:\other\a.dart',
      );
      // Git Bash's `/e/…` (issue #1145), not `\e\…` on the current drive.
      expect(
        const FileLink('/e/project/a.sql').resolveIn(r'C:\p', paths: windows),
        r'E:\project\a.sql',
      );
      expect(
        const FileLink('/cygdrive/e/a.sql').resolveIn(r'C:\p', paths: windows),
        r'E:\a.sql',
      );
      expect(const FileLink('/e').resolveIn(r'C:\p', paths: windows), r'E:\');
      // A folder's name longer than a letter is not a drive.
      expect(
        const FileLink('/etc/a.conf').resolveIn(r'C:\p', paths: windows),
        r'\etc\a.conf',
      );
      // Not on macOS or Linux, where `/e` is a folder.
      expect(
        const FileLink('/e/a.sql').resolveIn('/p', paths: p.posix),
        '/e/a.sql',
      );
    });
  });

  test('a Read\'s lines', () {
    expect(FileLineRange.parseDetail('L10-60'), const FileLineRange(10, 60));
    expect(FileLineRange.parseDetail('L3'), const FileLineRange(3));
    expect(FileLineRange.parseDetail('3 results'), isNull);
    expect(FileLineRange.parseDetail(null), isNull);
  });

  test('what the agent typically writes, as the chat parses it', () {
    const reply = '''
I changed [chat_screen.dart](lib/chat/chat_screen.dart#L42) and
[the strip](lib/chat/panels/activity_strip.dart#L10-L30), and added
[notes](<docs/release notes.md#L3>). The entry point is `lib/main.dart:12`,
see also `pubspec.yaml` and [the site](https://baocode.dev).

- [workbench.dart:2530](lib/workbench.dart#L2530)
- `flutter test` runs them
''';
    final (:hrefs, :code) = _parsed(reply);
    final links = [for (final href in hrefs) FileLink.parseHref(href)];
    expect(links, [
      const FileLink('lib/chat/chat_screen.dart', FileLineRange(42)),
      const FileLink(
        'lib/chat/panels/activity_strip.dart',
        FileLineRange(10, 30),
      ),
      const FileLink('docs/release notes.md', FileLineRange(3)),
      null,
      const FileLink('lib/workbench.dart', FileLineRange(2530)),
    ]);
    expect(
      [for (final text in code) FileLink.parseText(text)],
      [
        const FileLink('lib/main.dart', FileLineRange(12)),
        const FileLink('pubspec.yaml'),
        null,
      ],
    );
  });

  test('Claude Code is asked to point at files as links the chat opens', () {
    final arguments = const ClaudeLaunch(cwd: '/p').arguments;
    final at = arguments.indexOf('--append-system-prompt');
    expect(at, isNot(-1));
    // One flag: Claude Code takes the last of several.
    expect(arguments.where((a) => a == '--append-system-prompt'), hasLength(1));
    final prompt = arguments[at + 1];
    expect(prompt, contains(ClaudeLaunch.citingCode));
    expect(prompt, contains(ClaudeLaunch.fileLinks));
    expect(prompt, contains(ClaudeLaunch.formatting));
    expect(ClaudeLaunch.fileLinks, contains('#L42-L58'));
    expect(ClaudeLaunch.formatting, contains(r'\(...\)'));
    expect(
      ClaudeLaunch.appendedSystemPrompt,
      AgyLaunchOptions.defaultAppendedSystemPrompt,
    );
    // Its examples parse as it asks them to be written.
    expect(
      FileLink.parseHref('/absolute/path/to/file#L42'),
      const FileLink('/absolute/path/to/file', FileLineRange(42)),
    );
    expect(
      FileLink.parseHref('C:/Users/me/app/Program.cs#L12'),
      const FileLink('C:/Users/me/app/Program.cs', FileLineRange(12)),
    );
    final (:hrefs, code: _) = _parsed(
      '[notes.md](</Users/me/My Project/docs/notes.md#L3>) '
      '[chat_screen.dart:42](/Users/me/app/lib/chat/chat_screen.dart#L42)',
    );
    expect(
      [for (final href in hrefs) FileLink.parseHref(href)],
      [
        const FileLink('/Users/me/My Project/docs/notes.md', FileLineRange(3)),
        const FileLink(
          '/Users/me/app/lib/chat/chat_screen.dart',
          FileLineRange(42),
        ),
      ],
    );
  });
}
