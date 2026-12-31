import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/src/config/foreign_brief.dart';
import 'package:bao_agent/src/config/frontmatter.dart';
import 'package:bao_agent/src/config/memory.dart';
import 'package:bao_agent/src/config/paths.dart';
import 'package:bao_agent/src/config/settings.dart';
import 'package:bao_agent/src/prompts/system_prompt.dart';
import 'package:bao_agent/src/tools/diff.dart';
import 'package:bao_agent/src/tools/glob_pattern.dart';
import 'package:bao_agent/src/util/cancel.dart';
import 'package:bao_agent/src/util/html_markdown.dart';
import 'package:bao_agent/src/engine/transcript.dart';
import 'package:bao_agent/src/util/json.dart';
import 'package:bao_agent/src/util/processes.dart';
import 'package:bao_agent/src/util/windows_paths.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('GlobPattern', () {
    test('stars, double stars, sets, groups', () {
      bool m(String glob, String path) => GlobPattern(glob).matches(path);
      expect(m('*.dart', 'a.dart'), isTrue);
      expect(m('*.dart', 'lib/a.dart'), isFalse);
      expect(m('**/*.dart', 'lib/src/a.dart'), isTrue);
      expect(m('**/*.dart', 'a.dart'), isTrue);
      expect(m('lib/**', 'lib/a/b/c'), isTrue);
      expect(m('a?c', 'abc'), isTrue);
      expect(m('a?c', 'a/c'), isFalse);
      expect(m('[ab].txt', 'b.txt'), isTrue);
      expect(m('[!ab].txt', 'c.txt'), isTrue);
      expect(m('*.{js,ts}', 'x.ts'), isTrue);
      expect(m('*.{js,ts}', 'x.rs'), isFalse);
      expect(m('a.b', 'aXb'), isFalse);
      expect(m('lib/*.dart', r'lib\a.dart'), isTrue);
      expect(
        GlobPattern('*.MD', caseSensitive: false).matches('read.md'),
        isTrue,
      );
      expect(GlobPattern.isGlob('src/a.dart'), isFalse);
      expect(GlobPattern.isGlob('src/*.dart'), isTrue);
      expect(GlobPattern.base('src/lib/**/*.dart'), 'src/lib');
      expect(GlobPattern.base('a.dart'), '');
    });
  });

  group('Frontmatter', () {
    test('YAML, or a line at a time when it is not quite', () {
      final yaml = Frontmatter.parse(
        '---\nname: x\ntools: [Read, Grep]\nflag: true\nn: 3\n---\nBody\n',
      );
      expect(yaml.string('name'), 'x');
      expect(yaml.list('tools'), ['Read', 'Grep']);
      expect(yaml.flag('flag'), isTrue);
      expect(yaml.body, 'Body\n');
      final loose = Frontmatter.parse(
        '---\ndescription: Use it: when "needed"\ntools: Read, Grep\n---\n',
      );
      expect(loose.string('description'), 'Use it: when "needed"');
      expect(loose.list('tools'), ['Read', 'Grep']);
      final none = Frontmatter.parse('No header\n---\n');
      expect(none.fields, isEmpty);
      expect(none.body, 'No header\n---\n');
      expect(Frontmatter.parse('---\nunclosed: 1\n').fields, isEmpty);
      expect(Frontmatter.parse('---\r\na: "q"\r\n---\r\nB').string('a'), 'q');
      expect(Frontmatter.parse('---\nflag: "yes"\n---\n').flag('flag'), isNull);
    });
  });

  group('htmlToMarkdown', () {
    test('a page as Markdown: headings, links, lists, code, tables', () {
      const html = '''
<html><head><title>The Title</title><style>.x{}</style><script>alert(1)</script></head>
<body>
<nav>menu</nav>
<h1>Main</h1>
<p>Some <strong>bold</strong> and <em>italic</em> with <a href="/docs">a link</a> and <code>code()</code>.</p>
<ul><li>one</li><li>two<ul><li>nested</li></ul></li></ul>
<ol><li>first</li><li>second</li></ol>
<pre><code class="language-dart">void main() {}
</code></pre>
<blockquote>quoted</blockquote>
<img src="pic.png" alt="A picture">
<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>
<hr>
<p>a&amp;b &lt;tag&gt;</p>
</body></html>''';
      final md = htmlToMarkdown(html, base: Uri.parse('https://site.dev/page'));
      expect(htmlTitle(html), 'The Title');
      expect(md, contains('# Main'));
      expect(md, contains('**bold**'));
      expect(md, contains('*italic*'));
      expect(md, contains('[a link](https://site.dev/docs)'));
      expect(md, contains('`code()`'));
      expect(md, contains('- one'));
      expect(md, contains('nested'));
      expect(md, contains('1. first'));
      expect(md, contains('```dart\nvoid main() {}'));
      expect(md, contains('> quoted'));
      expect(md, contains('![A picture](https://site.dev/pic.png)'));
      expect(md, contains('| A | B |'));
      expect(md, contains('| 1 | 2 |'));
      expect(md, contains('a&b <tag>'));
      expect(md, isNot(contains('alert')));
      expect(md, isNot(contains('.x{}')));
      expect(md, startsWith('The Title\n\n# Main'));
    });

    test('the title once, when the page opens with it', () {
      expect(
        htmlToMarkdown(
          '<head><title>Docs</title></head><body><h1>Docs</h1><p>x</p></body>',
        ),
        '# Docs\n\nx',
      );
      expect(
        htmlToMarkdown('<head><title>Only</title></head><body></body>'),
        'Only',
      );
    });
  });

  group('diffLines', () {
    test('hunks with context; added and removed', () {
      final before = [for (var i = 1; i <= 20; i++) 'line $i'].join('\n');
      final after = before
          .replaceFirst('line 10', 'changed')
          .replaceFirst('line 20', 'line 20\nadded');
      final hunks = diffLines(before, after);
      expect(hunks, hasLength(2));
      expect(hunks.first.oldStart, 7);
      expect(hunks.first.lines, contains('-line 10'));
      expect(hunks.first.lines, contains('+changed'));
      expect(hunks.first.added, 1);
      expect(hunks.first.removed, 1);
      expect(hunks.last.lines.last, '+added');
      expect(patchJson(hunks).first, containsPair('oldLines', 7));
      expect(diffLines('same', 'same'), isEmpty);
      expect(diffLines('', 'new\n').single.lines, ['+new']);
      expect(diffLines('gone\n', '').single.lines, ['-gone']);
    });
  });

  group('MemoryLoader', () {
    late Directory root;
    late AgentPaths paths;

    setUp(() {
      root = Directory.systemTemp.createTempSync('memory_');
      paths = AgentPaths(
        home: p.join(root.path, 'home'),
        configDir: p.join(root.path, 'home', '.claude'),
      );
    });
    tearDown(() => root.deleteSync(recursive: true));

    void write(String path, String text) {
      final file = File(p.join(root.path, path));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(text);
    }

    test('user, project up the tree, rules, local; imports after', () {
      write('home/.claude/CLAUDE.md', 'User memory.');
      write('home/.claude/rules/style.md', 'User rule.');
      write('work/CLAUDE.md', 'Workspace memory.');
      write(
        'work/app/CLAUDE.md',
        'App memory. See @docs/more.md and `@not/this.md`.',
      );
      write('work/app/docs/more.md', 'More, with @deeper.md');
      write('work/app/docs/deeper.md', 'Deepest.');
      write(
        'work/app/.claude/rules/dart.md',
        '---\npaths:\n  - "lib/**/*.dart"\n---\nDart rule.',
      );
      write('work/app/CLAUDE.local.md', 'Local memory.');
      write('work/app/lib/CLAUDE.md', 'Nested memory.');
      write('work/app/self.md', 'Loops @self.md');
      final files = MemoryLoader(paths).load(p.join(root.path, 'work', 'app'));
      final byName = {
        for (final f in files) p.relative(f.path, from: root.path): f,
      };
      expect(byName.keys, [
        'home/.claude/CLAUDE.md',
        'home/.claude/rules/style.md',
        'work/CLAUDE.md',
        'work/app/CLAUDE.md',
        // What a file imports comes after it, a file of its own.
        'work/app/docs/more.md',
        'work/app/docs/deeper.md',
        'work/app/.claude/rules/dart.md',
        'work/app/CLAUDE.local.md',
      ]);
      expect(byName['home/.claude/CLAUDE.md']!.type, MemoryType.user);
      expect(byName['work/app/CLAUDE.local.md']!.type, MemoryType.local);
      final app = byName['work/app/CLAUDE.md']!.content;
      expect(app, contains('See @docs/more.md'));
      expect(app, contains('`@not/this.md`'));
      expect(byName['work/app/docs/deeper.md']!.content, 'Deepest.');
      final rule = byName['work/app/.claude/rules/dart.md']!;
      expect(rule.conditional, isTrue);
      final cwd = p.join(root.path, 'work', 'app');
      expect(MemoryLoader.rulesFor(files, p.join(cwd, 'lib', 'a.dart'), cwd), [
        rule,
      ]);
      expect(
        MemoryLoader.rulesFor(files, p.join(cwd, 'test', 'a.dart'), cwd),
        isEmpty,
      );
      final nested = MemoryLoader(paths).nested(p.join(cwd, 'lib'), {});
      expect(nested.single.content, 'Nested memory.');
      for (final type in MemoryType.values) {
        expect(MemoryFile('x', type, 'y').description, isNotEmpty);
      }
    });

    test('a rule not text is passed over, linked ones read', () {
      write('work/.claude/rules/a.md', 'Rule A.');
      // As a Finder alias named `.md` is: not UTF-8.
      File(p.join(root.path, 'work/.claude/rules/alias.md'))
          .writeAsBytesSync([0x62, 0x6f, 0x6f, 0x6b, 0xff, 0xfe, 0x00, 0x81]);
      write('work/.claude/rules/z.md', 'Rule Z.');
      write('work/lib/CLAUDE.md', '');
      File(p.join(root.path, 'work/lib/CLAUDE.md'))
          .writeAsBytesSync([0xff, 0xfe, 0x81]);
      final linked = !Platform.isWindows;
      if (linked) {
        write('shared/one.md', 'Linked file.');
        write('shared/folder/two.md', 'Linked folder.');
        Link(p.join(root.path, 'work/.claude/rules/one.md'))
            .createSync(p.join(root.path, 'shared/one.md'));
        Link(p.join(root.path, 'work/.claude/rules/folder'))
            .createSync(p.join(root.path, 'shared/folder'));
      }
      final cwd = p.join(root.path, 'work');
      final files = MemoryLoader(paths).load(cwd);
      expect(files.map((f) => f.content), [
        'Rule A.',
        if (linked) ...['Linked folder.', 'Linked file.'],
        'Rule Z.',
      ]);
      expect(MemoryLoader(paths).nested(p.join(cwd, 'lib'), {}), isEmpty);
    });

    test(
      'ForeignBrief includes auto memory index, instructions, and toggles',
      () {
        final cwd = p.join(root.path, 'work', 'app');
        Directory(cwd).createSync(recursive: true);
        final env = {'HOME': paths.home, 'CLAUDE_CONFIG_DIR': paths.configDir};
        final realCwd = Directory(cwd).resolveSymbolicLinksSync();
        final expectedDir = p.join(paths.projectDir(realCwd), 'memory');

        // prepareAutoMemory: false does not create the folder yet.
        final dry = ForeignBrief.of(
          environment: env,
          cwd: cwd,
          prepareAutoMemory: false,
        );
        expect(dry.autoMemoryDir, expectedDir);
        expect(Directory(expectedDir).existsSync(), isFalse);
        expect(dry.text, allOf(contains('# Memory'), contains(expectedDir)));

        // Default prepares the folder and includes # Memory instructions.
        final fresh = ForeignBrief.of(environment: env, cwd: cwd);
        expect(Directory(expectedDir).existsSync(), isTrue);
        expect(fresh.text, allOf(contains('# Memory'), contains(expectedDir)));
        expect(fresh.files, isEmpty);

        // Existing MEMORY.md is loaded as an auto memory file.
        final indexFile = File(p.join(expectedDir, 'MEMORY.md'));
        indexFile.writeAsStringSync('- [Prefs](prefs.md) — speak Chinese\n');
        final loaded = ForeignBrief.of(environment: env, cwd: cwd);
        expect(
          loaded.files.any((f) => f.type == 'auto' && f.path == indexFile.path),
          isTrue,
        );
        expect(
          loaded.text,
          allOf(contains('speak Chinese'), contains('# Memory')),
        );

        // Disabled via flagSettings.autoMemoryEnabled = false.
        final offBySetting = ForeignBrief.of(
          environment: env,
          cwd: cwd,
          flagSettings: const {'autoMemoryEnabled': false},
        );
        expect(offBySetting.autoMemoryDir, isNull);
        expect(offBySetting.files, isEmpty);
        expect(offBySetting.text, isNull);

        // Disabled via CLAUDE_CODE_DISABLE_AUTO_MEMORY env var.
        final offByEnv = ForeignBrief.of(
          environment: {...env, 'CLAUDE_CODE_DISABLE_AUTO_MEMORY': '1'},
          cwd: cwd,
        );
        expect(offByEnv.autoMemoryDir, isNull);
        expect(offByEnv.text, isNull);

        // Custom autoMemoryDirectory setting.
        final customDir = p.join(root.path, 'custom-mem');
        Directory(customDir).createSync(recursive: true);
        File(p.join(customDir, 'MEMORY.md')).writeAsStringSync('- [X](x.md)\n');
        final custom = ForeignBrief.of(
          environment: env,
          cwd: cwd,
          flagSettings: {'autoMemoryDirectory': customDir},
        );
        expect(custom.autoMemoryDir, p.normalize(customDir));
        expect(
          custom.text,
          allOf(contains('- [X](x.md)'), contains(customDir)),
        );
      },
    );
  });

  group('settings', () {
    late Directory root;
    late AgentPaths paths;

    setUp(() {
      root = Directory.systemTemp.createTempSync('settings_');
      paths = AgentPaths(
        home: root.path,
        configDir: p.join(root.path, '.claude'),
      );
    });
    tearDown(() => root.deleteSync(recursive: true));

    void write(String path, Map<String, Object?> json) {
      final file = File(p.join(root.path, path));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode(json));
    }

    test('layered: user, project, local, flag; rules from all', () {
      write('.claude/settings.json', {
        'model': 'opus',
        'permissions': {
          'allow': ['Read'],
        },
        'env': {'A': '1'},
      });
      write('app/.claude/settings.json', {
        'model': 'sonnet',
        'permissions': {
          'deny': ['WebFetch'],
          'additionalDirectories': ['../shared', '~/notes'],
        },
        'attribution': {'commit': '', 'pr': 'PR line'},
      });
      write('app/.claude/settings.local.json', {
        'permissions': {
          'allow': ['Bash(ls:*)'],
        },
        'env': {'B': '2'},
      });
      final settings = AgentSettings(
        paths: paths,
        cwd: p.join(root.path, 'app'),
        flag: {'effortLevel': 'high', 'alwaysThinkingEnabled': true},
      );
      expect(settings.model, 'sonnet');
      expect(settings['env'], {'A': '1', 'B': '2'});
      expect(settings.alwaysThinkingEnabled, isTrue);
      expect(
        settings.rules.map((r) => '${r.behavior}:${r.rule}'),
        containsAll(['allow:Read', 'deny:WebFetch', 'allow:Bash(ls:*)']),
      );
      expect(settings.additionalDirectories, [
        p.join(root.path, 'shared'),
        p.join(root.path, 'notes'),
      ]);
      expect(settings.attribution, (commit: '', pr: 'PR line'));
      settings.addRules(['Bash(make:*)'], 'allow', SettingsSource.local);
      expect(settings.rules.map((r) => r.rule), contains('Bash(make:*)'));
      settings.addRules(['Edit'], 'allow', SettingsSource.session);
      expect(settings.rules.last.source, SettingsSource.session);
      settings.applyFlag({'model': 'haiku'});
      expect(settings.model, 'haiku');
      settings.addDirectories(['/extra'], SettingsSource.local);
      settings.reload();
      expect(settings.additionalDirectories, contains('/extra'));
      expect(SettingsSource.parse('localSettings'), SettingsSource.local);
      expect(SettingsSource.parse('nope'), isNull);
    });

    test('mergeSettings and the JSON helpers', () {
      expect(
        mergeSettings(
          {
            'a': {'x': 1},
            'l': [1, 2],
            's': 'old',
          },
          {
            'a': {'y': 2},
            'l': [2, 3],
            's': 'new',
          },
        ),
        {
          'a': {'x': 1, 'y': 2},
          'l': [1, 2, 3],
          's': 'new',
        },
      );
      expect(asInt('12'), 12);
      expect(asInt(3.0), 3);
      expect(asInt('x'), isNull);
      expect(asBool('true'), isTrue);
      expect(asBool('no'), isNull);
      expect(asText('  '), isNull);
      expect(asMap('x'), isEmpty);
      expect(asList(null), isEmpty);
      final original = {
        'a': [
          {'b': 1},
        ],
      };
      final copy = deepCopy(original) as Map;
      ((copy['a'] as List).first as Map)['b'] = 2;
      expect(original['a']!.first['b'], 1);
    });
  });

  group('CancelToken', () {
    test('cancelled once, told, guarded', () async {
      final token = CancelToken();
      expect(token.isCancelled, isFalse);
      token.check();
      final told = token.whenCancelled;
      token.cancel('why');
      token.cancel('again');
      await told;
      expect(token.reason, 'why');
      expect(token.check, throwsA(isA<Cancelled>()));
      await expectLater(
        token.guard(Future<void>.delayed(const Duration(seconds: 5))),
        throwsA(isA<Cancelled>()),
      );
      expect('${const Cancelled('x')}', contains('x'));
    });

    test('guarded: its value, its error, or cancelled', () async {
      final token = CancelToken();
      expect(await token.guard(Future.value(1)), 1);
      await expectLater(
        token.guard(Future<int>.error(StateError('no'))),
        throwsStateError,
      );
      token.cancel('stop');
      await expectLater(
        token.guard(Future.value(1)),
        throwsA(isA<Cancelled>()),
      );
    });
  });

  group('Shell', () {
    Shell windows(Map<String, String> env, Set<String> files) =>
        Shell.find(env, windows: true, exists: files.contains);

    test('on Windows: Git\'s bash, as set, by the git on the PATH, where '
        'installed; else cmd', () {
      expect(
        windows(
          {'CLAUDE_CODE_GIT_BASH_PATH': r'D:\git\bash.exe'},
          {r'D:\git\bash.exe'},
        ).executable,
        r'D:\git\bash.exe',
      );
      expect(
        windows(
          {'Path': r'C:\Windows;D:\Tools\Git\cmd'},
          {r'D:\Tools\Git\cmd\git.exe', r'D:\Tools\Git\bin\bash.exe'},
        ).executable,
        r'D:\Tools\Git\bin\bash.exe',
      );
      expect(
        windows({}, {r'C:\Program Files\Git\bin\bash.exe'}).executable,
        r'C:\Program Files\Git\bin\bash.exe',
      );
      expect(
        windows(
          {'LOCALAPPDATA': r'C:\Users\me\AppData\Local'},
          {r'C:\Users\me\AppData\Local\Programs\Git\bin\bash.exe'},
        ).executable,
        r'C:\Users\me\AppData\Local\Programs\Git\bin\bash.exe',
      );
      final cmd = windows({'COMSPEC': r'C:\Windows\system32\cmd.exe'}, {});
      expect(
        (cmd.executable, cmd.posix),
        (r'C:\Windows\system32\cmd.exe', false),
      );
      expect(cmd.arguments('dir', 'x'), ['/d', '/s', '/c', 'dir']);
      expect(windows({}, {}).executable, 'cmd.exe');
    });

    test('on Windows: BaoCode Bash, where the app installed it, before '
        'Git\'s; the one set before both', () {
      const bao =
          r'C:\Users\me\AppData\Roaming\BaoCode\tools\bash-exe\bash.exe';
      const git = r'C:\Program Files\Git\bin\bash.exe';
      final found = windows({Shell.baoBashVariable: bao}, {bao, git});
      expect((found.executable, found.posix, found.baoBash), (bao, true, true));
      // Uninstalled since.
      expect(windows({Shell.baoBashVariable: bao}, {git}).executable, git);
      expect(windows({Shell.baoBashVariable: bao}, {git}).baoBash, isFalse);
      expect(
        windows(
          {Shell.baoBashVariable: bao, 'CLAUDE_CODE_GIT_BASH_PATH': git},
          {bao, git},
        ).executable,
        git,
      );
    });

    test('on Windows: the shell the app\'s settings pick, before all', () {
      const bao =
          r'C:\Users\me\AppData\Roaming\BaoCode\tools\bash-exe\bash.exe';
      const git = r'C:\Program Files\Git\bin\bash.exe';
      const ps = r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe';
      final env = {
        Shell.baoBashVariable: bao,
        'CLAUDE_CODE_GIT_BASH_PATH': git,
      };
      final picked = windows({...env, Shell.chosenVariable: bao}, {bao, git});
      expect((picked.executable, picked.baoBash), (bao, true));
      final cmd = windows(
        {...env, Shell.chosenVariable: r'C:\Windows\system32\cmd.exe'},
        {bao, git, r'C:\Windows\system32\cmd.exe'},
      );
      expect(cmd.kind, ShellKind.cmd);
      final powershell = windows(
        {...env, Shell.chosenVariable: ps},
        {bao, git, ps},
      );
      expect(
        (powershell.kind, powershell.posix),
        (ShellKind.powershell, false),
      );
      // A bare name is looked for on the PATH.
      expect(
        windows({Shell.chosenVariable: 'pwsh.exe'}, {}).kind,
        ShellKind.powershell,
      );
      // Gone since: as if none were picked.
      expect(
        windows({...env, Shell.chosenVariable: ps}, {bao, git}).executable,
        git,
      );
    });

    test('PowerShell runs the command as a string, as written', () {
      const shell = Shell('powershell.exe', kind: ShellKind.powershell);
      final args = shell.arguments("echo 'it''s' \"x\"", r'C:\t\cwd');
      expect(args.take(5), [
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
      ]);
      expect(args.last, contains("Invoke-Expression 'echo ''it''''s'' \"x\"'"));
      expect(args.last, contains(r"WriteAllText('C:\t\cwd'"));
      expect(shell.run('dir').last, isNot(contains('WriteAllText')));
    });

    test('elsewhere: the user\'s bash or zsh, else bash, else sh', () {
      Shell find(Map<String, String> env, Set<String> files) =>
          Shell.find(env, windows: false, exists: files.contains);
      expect(find({'SHELL': '/opt/zsh'}, {'/opt/zsh'}).executable, '/opt/zsh');
      expect(
        find(
          {'SHELL': '/usr/bin/fish'},
          {'/usr/bin/fish', '/bin/bash'},
        ).executable,
        '/bin/bash',
      );
      expect(find({}, {}).executable, '/bin/sh');
      final bash = find({}, {'/bin/bash'});
      expect(bash.arguments('ls', '/tmp/cwd'), [
        '-c',
        isA<String>(),
        'bash',
        'ls',
        '/tmp/cwd',
      ]);
    });
  });

  test('windowsDrivePath', () {
    expect(windowsDrivePath('/e/project/a.sql'), 'E:/project/a.sql');
    expect(windowsDrivePath('/cygdrive/c/Users'), 'C:/Users');
    expect(windowsDrivePath('/C:/Users'), 'C:/Users');
    expect(windowsDrivePath('/d'), 'D:/');
    expect(windowsDrivePath('/tmp/a'), '/tmp/a');
    expect(windowsDrivePath(r'C:\a'), r'C:\a');
    expect(windowsDrivePath('a/b'), 'a/b');
  });

  group('caseFoldedEnvironment', () {
    const environment = {
      'Path': r'C:\Windows',
      'NO_PROXY': 'localhost',
      'HTTPS_PROXY': 'http://127.0.0.1:7897',
      'https_proxy': 'http://127.0.0.1:7897',
      'PATH': r'C:\rg;C:\Windows',
      'no_proxy': 'localhost,127.0.0.1',
    };

    test('on Windows, one of names that differ only in case: the last', () {
      expect(caseFoldedEnvironment(environment, windows: true), {
        'https_proxy': 'http://127.0.0.1:7897',
        'PATH': r'C:\rg;C:\Windows',
        'no_proxy': 'localhost,127.0.0.1',
      });
    });

    test('elsewhere, as it is', () {
      expect(caseFoldedEnvironment(environment, windows: false), environment);
    });
  });

  group('killTree', () {
    test('a command and what it started, ended', () async {
      final process = await Process.start('/bin/sh', [
        '-c',
        'sleep 30 & sleep 30; wait',
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await killTree(process.pid);
      expect(
        await process.exitCode.timeout(const Duration(seconds: 5)),
        isNot(0),
      );
    });

    test('already-exited process with completed exited future does not '
        'signal a reused PID', () async {
      final unrelated = await Process.start('sleep', ['30']);
      addTearDown(() async {
        unrelated.kill(ProcessSignal.sigkill);
        await unrelated.exitCode;
      });
      // Pass a completed exited future alongside an unrelated live PID to
      // prove killTree never signals a recycled PID after root exit.
      await killTree(
        unrelated.pid,
        exited: Future<void>.value(),
        escalationDelay: const Duration(milliseconds: 50),
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(posixIsProcessAlive(unrelated.pid), isTrue);
    });

    test('Windows\' way, where there is no taskkill: the process', () async {
      final process = await Process.start('sleep', ['30']);
      await killTree(process.pid, windows: true);
      expect(
        await process.exitCode.timeout(const Duration(seconds: 5)),
        isNot(0),
      );
    });
  }, skip: Platform.isWindows);

  group('killTree Windows exit-timing guards', () {
    test('completed exited future skips snapshot and terminate on Windows '
        'when no initialSnapshot is provided', () async {
      var snapshotCalled = false;
      var terminateCalled = false;
      var reapCalled = false;

      await killTree(
        42424,
        windows: true,
        exited: Future<void>.value(),
        windowsSnapshot: (targetPid) {
          snapshotCalled = true;
          return ProcessTreeSnapshot(rootPid: targetPid);
        },
        windowsTerminate: (_, {expectedCreationTime}) {
          terminateCalled = true;
          return true;
        },
        windowsReapSurvivors: (_) {
          reapCalled = true;
        },
      );

      expect(snapshotCalled, isFalse);
      expect(terminateCalled, isFalse);
      expect(reapCalled, isFalse);
    });

    test(
      'chained completed exited future with pre-exit initialSnapshot skips '
      'snapshot/root terminate and reaps only matching snapshot survivors',
      () async {
        var snapshotCalled = false;
        var rootTerminateCalled = false;
        final reaped = <ProcessTreeSnapshot>[];
        final terminated = <int>[];

        final preExitSnapshot = ProcessTreeSnapshot(
          rootPid: 5000,
          descendants: const [5001, 5002, 5003],
          windowsCreationTimes: const {5001: 111, 5002: 222, 5003: 333},
          rootWindowsCreationTime: 100,
        );
        // Simulates `process.exitCode.then<void>((_) {})` where the underlying
        // exitCode is already resolved (requiring >1 microtask turn).
        final chainedExited = Future<int>.value(0).then<void>((_) {});

        await killTree(
          5000,
          windows: true,
          exited: chainedExited,
          initialSnapshot: preExitSnapshot,
          windowsSnapshot: (targetPid) {
            snapshotCalled = true;
            return ProcessTreeSnapshot(rootPid: targetPid);
          },
          windowsTerminate: (_, {expectedCreationTime}) {
            rootTerminateCalled = true;
            return true;
          },
          windowsReapSurvivors: (snapshot) {
            reaped.add(snapshot);
            reapWindowsSnapshotSurvivors(
              snapshot,
              identityOf: (targetPid) => switch (targetPid) {
                // 5001 still running with exact creationTime -> must terminate.
                5001 => (
                  pid: 5001,
                  creationTime: 111,
                  executable: r'C:\node\node.exe',
                ),
                // 5002 recycled by a newer process -> must skip.
                5002 => (
                  pid: 5002,
                  creationTime: 999,
                  executable: r'C:\Windows\notepad.exe',
                ),
                // 5003 already exited -> must skip.
                _ => null,
              },
              terminate: (targetPid, {expectedCreationTime}) {
                expect(expectedCreationTime, 111);
                terminated.add(targetPid);
                return true;
              },
            );
          },
        );

        expect(snapshotCalled, isFalse);
        expect(rootTerminateCalled, isFalse);
        expect(reaped, [same(preExitSnapshot)]);
        expect(terminated, [5001]);
      },
    );

    test('running process (pending exited future) snapshots, reaps survivors, '
        'and terminates root with verified creationTime on Windows', () async {
      final events = <String>[];
      final pending = Completer<void>();
      final captured = ProcessTreeSnapshot(
        rootPid: 6000,
        descendants: const [6001],
        windowsCreationTimes: const {6001: 777},
        rootWindowsCreationTime: 700,
      );

      await killTree(
        6000,
        windows: true,
        exited: pending.future,
        windowsSnapshot: (targetPid) {
          events.add('snapshot:$targetPid');
          return captured;
        },
        windowsReapSurvivors: (snapshot) {
          events.add('reap:${snapshot.descendants.join(",")}');
        },
        windowsTerminate: (targetPid, {expectedCreationTime}) {
          events.add('terminate:$targetPid@$expectedCreationTime');
          return true;
        },
      );

      expect(events, ['snapshot:6000', 'reap:6001', 'terminate:6000@700']);

      // Without a verified root creationTime, root termination fails closed.
      final unverifiedEvents = <String>[];
      await killTree(
        6002,
        windows: true,
        exited: pending.future,
        windowsSnapshot: (targetPid) {
          unverifiedEvents.add('snapshot:$targetPid');
          return ProcessTreeSnapshot(
            rootPid: targetPid,
            descendants: const [6003],
            windowsCreationTimes: const {6003: 888},
          );
        },
        windowsReapSurvivors: (snapshot) {
          unverifiedEvents.add('reap:${snapshot.descendants.join(",")}');
        },
        windowsTerminate: (targetPid, {expectedCreationTime}) {
          unverifiedEvents.add('terminate:$targetPid@$expectedCreationTime');
          return true;
        },
      );
      expect(unverifiedEvents, ['snapshot:6002', 'reap:6003']);
    });

    test('WindowsChildJob terminateAndClose and close are idempotent and '
        'never double-close handles', () {
      final terminated = <int>[];
      final closed = <int>[];
      final job = WindowsChildJob.forTest(
        rootPid: 7001,
        handle: 101,
        terminateHandle: (h) {
          terminated.add(h);
          return true;
        },
        closeHandle: closed.add,
      );

      expect(job.isClosed, isFalse);
      expect(job.wasTerminated, isFalse);
      expect(job.terminateAndClose(), isTrue);
      expect(job.isClosed, isTrue);
      expect(job.wasTerminated, isTrue);
      // Second call returns cached result without calling Win32 APIs again.
      expect(job.terminateAndClose(), isTrue);
      job.close();
      expect(terminated, [101]);
      expect(closed, [101]);

      // Standalone close() also closes exactly once.
      final closedOnly = <int>[];
      final job2 = WindowsChildJob.forTest(
        rootPid: 7002,
        handle: 202,
        terminateHandle: (_) => false,
        closeHandle: closedOnly.add,
      );
      job2.close();
      job2.close();
      expect(job2.isClosed, isTrue);
      expect(job2.wasTerminated, isFalse);
      expect(closedOnly, [202]);
    });

    test('killTree on Windows terminates WindowsChildJob first and skips '
        'taskkill when process exits cleanly, falling back on failure', () async {
      final events = <String>[];
      final pending = Completer<void>();
      final jobOk = WindowsChildJob.forTest(
        rootPid: 8000,
        handle: 303,
        terminateHandle: (h) {
          events.add('job-terminate:$h');
          return true;
        },
        closeHandle: (h) => events.add('job-close:$h'),
      );

      await killTree(
        8000,
        windows: true,
        exited: pending.future,
        childJob: jobOk,
        initialSnapshot: const ProcessTreeSnapshot(
          rootPid: 8000,
          descendants: [8001],
          windowsCreationTimes: {8001: 555},
          rootWindowsCreationTime: 500,
        ),
        windowsSnapshot: (pid) {
          events.add('snapshot:$pid');
          return ProcessTreeSnapshot(
            rootPid: pid,
            descendants: const [8001],
            windowsCreationTimes: const {8001: 555},
            rootWindowsCreationTime: 500,
          );
        },
        windowsReapSurvivors: (snap) =>
            events.add('reap:${snap.descendants.join(",")}'),
        windowsTerminate: (pid, {expectedCreationTime}) {
          events.add('terminate:$pid@$expectedCreationTime');
          return true;
        },
      );

      // Job terminated atomically -> reuse initialSnapshot with NO second
      // snapshot and NO root terminate, while precisely sweeping pre-job
      // verified descendants (e.g. escaped Process.start -> Job.attach).
      expect(events, ['job-terminate:303', 'job-close:303', 'reap:8001']);

      // When no initialSnapshot is provided, take one snapshot BEFORE
      // terminating the job, never re-scan after, and sweep only if non-empty.
      final preJobEvents = <String>[];
      final jobPre = WindowsChildJob.forTest(
        rootPid: 8050,
        handle: 353,
        terminateHandle: (h) {
          preJobEvents.add('job-terminate:$h');
          return true;
        },
        closeHandle: (h) => preJobEvents.add('job-close:$h'),
      );
      await killTree(
        8050,
        windows: true,
        exited: pending.future,
        childJob: jobPre,
        windowsSnapshot: (pid) {
          preJobEvents.add('snapshot:$pid');
          return ProcessTreeSnapshot(
            rootPid: pid,
            descendants: const [8051],
            windowsCreationTimes: const {8051: 560},
            rootWindowsCreationTime: 550,
          );
        },
        windowsReapSurvivors: (snap) =>
            preJobEvents.add('reap:${snap.descendants.join(",")}'),
        windowsTerminate: (pid, {expectedCreationTime}) {
          preJobEvents.add('terminate:$pid@$expectedCreationTime');
          return true;
        },
      );
      expect(preJobEvents, [
        'snapshot:8050',
        'job-terminate:353',
        'job-close:353',
        'reap:8051',
      ]);

      // When job termination fails, fall back to preJobSnapshot + verified
      // reap + verified root termination (no duplicate snapshot).
      final fallbackEvents = <String>[];
      final jobFail = WindowsChildJob.forTest(
        rootPid: 8100,
        handle: 404,
        terminateHandle: (h) {
          fallbackEvents.add('job-terminate:$h');
          return false;
        },
        closeHandle: (h) => fallbackEvents.add('job-close:$h'),
      );

      await killTree(
        8100,
        windows: true,
        exited: pending.future,
        childJob: jobFail,
        windowsSnapshot: (pid) {
          fallbackEvents.add('snapshot:$pid');
          return ProcessTreeSnapshot(
            rootPid: pid,
            descendants: const [8101],
            windowsCreationTimes: const {8101: 601},
            rootWindowsCreationTime: 600,
          );
        },
        windowsReapSurvivors: (snap) =>
            fallbackEvents.add('reap:${snap.descendants.join(",")}'),
        windowsTerminate: (pid, {expectedCreationTime}) {
          fallbackEvents.add('terminate:$pid@$expectedCreationTime');
          return true;
        },
      );

      expect(fallbackEvents, [
        'snapshot:8100',
        'job-terminate:404',
        'job-close:404',
        'reap:8101',
        'terminate:8100@600',
      ]);

      // When `exited` resolves asynchronously shortly after
      // TerminateJobObject (within the 150ms grace window), no second
      // snapshot, reap (empty descendants), or terminate runs.
      var terminateRan = false;
      final asyncExit = Completer<void>();
      final jobAsync = WindowsChildJob.forTest(
        rootPid: 8200,
        handle: 505,
        terminateHandle: (_) {
          Future<void>.delayed(
            const Duration(milliseconds: 10),
            asyncExit.complete,
          );
          return true;
        },
        closeHandle: (_) {},
      );
      await killTree(
        8200,
        windows: true,
        exited: asyncExit.future,
        childJob: jobAsync,
        windowsSnapshot: (pid) => ProcessTreeSnapshot(rootPid: pid),
        windowsReapSurvivors: (_) => terminateRan = true,
        windowsTerminate: (_, {expectedCreationTime}) {
          terminateRan = true;
          return true;
        },
      );
      expect(terminateRan, isFalse);

      // Invalid PID early-return still terminates & closes the child job.
      var invalidClosed = false;
      final jobInvalid = WindowsChildJob.forTest(
        rootPid: 0,
        handle: 606,
        terminateHandle: (_) => true,
        closeHandle: (_) => invalidClosed = true,
      );
      await killTree(0, windows: true, childJob: jobInvalid);
      expect(invalidClosed, isTrue);
    });

    test('killTree completed exited future never calls windowsSnapshot '
        'or windowsTerminate', () async {
      var snapshotCalled = false;
      var terminateCalled = false;
      var reapCalled = false;

      await killTree(
        42424,
        windows: true,
        exited: Future<void>.value(),
        windowsSnapshot: (targetPid) {
          snapshotCalled = true;
          return ProcessTreeSnapshot(rootPid: targetPid);
        },
        windowsReapSurvivors: (_) => reapCalled = true,
        windowsTerminate: (_, {expectedCreationTime}) {
          terminateCalled = true;
          return true;
        },
      );

      expect(snapshotCalled, isFalse);
      expect(terminateCalled, isFalse);
      expect(reapCalled, isFalse);
    });

    test('UnsupportedError from detached exitCode does not skip termination '
        'in killTree', () async {
      final events = <String>[];
      await killTree(
        9001,
        windows: true,
        creationTime: 12345,
        exited: Future<void>.error(
          UnsupportedError('Cannot get exitCode of detached process'),
        ),
        windowsSnapshot: (targetPid) {
          events.add('snapshot:$targetPid');
          return ProcessTreeSnapshot(
            rootPid: targetPid,
            rootWindowsCreationTime: 12345,
          );
        },
        windowsReapSurvivors: (_) => events.add('reap'),
        windowsTerminate: (targetPid, {expectedCreationTime}) {
          events.add('terminate:$targetPid@$expectedCreationTime');
          return true;
        },
      );
      expect(events, ['snapshot:9001', 'reap', 'terminate:9001@12345']);
    });

    test('#2009 regression: snapshotProcessTreeSync & collectProcessTree '
        'enforce monotonic creationTime and stop dead-parent smss.exe -> '
        'wininit -> services -> svchost traversal', () {
      const table = <ProcessTableEntry>[
        (pid: 600, ppid: 4, pgid: 0), // child reusing exited smss.exe PID
        (pid: 700, ppid: 600, pgid: 0), // wininit.exe (boot time)
        (pid: 1440, ppid: 700, pgid: 0), // services.exe (boot time)
        (pid: 4404, ppid: 1440, pgid: 0), // svchost.exe (boot time)
        (pid: 5555, ppid: 4404, pgid: 0), // sihost.exe (boot time)
        (pid: 25000, ppid: 600, pgid: 0), // real node.exe child
        (pid: 25001, ppid: 25000, pgid: 0), // real mcp.exe grandchild
        (pid: 25006, ppid: 25001, pgid: 0), // same 100ns tick child (allowed)
        (pid: 25002, ppid: 25000, pgid: 0), // ACCESS_DENIED child
        (pid: 25003, ppid: 25002, pgid: 0), // descendant of inaccessible child
        (pid: 25004, ppid: 25001, pgid: 0), // older than parent 25001
        (pid: 25005, ppid: 25004, pgid: 0), // child of non-monotonic 25004
      ];
      final identities = <int, WindowsProcessIdentity>{
        600: (pid: 600, creationTime: 10000, executable: r'C:\app\child.exe'),
        700: (
          pid: 700,
          creationTime: 100,
          executable: r'C:\Windows\System32\wininit.exe',
        ),
        1440: (
          pid: 1440,
          creationTime: 110,
          executable: r'C:\Windows\System32\services.exe',
        ),
        4404: (
          pid: 4404,
          creationTime: 120,
          executable: r'C:\Windows\System32\svchost.exe',
        ),
        5555: (
          pid: 5555,
          creationTime: 130,
          executable: r'C:\Windows\System32\sihost.exe',
        ),
        25000: (
          pid: 25000,
          creationTime: 10005,
          executable: r'C:\node\node.exe',
        ),
        25001: (
          pid: 25001,
          creationTime: 10010,
          executable: r'C:\node\mcp.exe',
        ),
        25006: (
          pid: 25006,
          creationTime: 10010,
          executable: r'C:\node\same-tick.exe',
        ),
        25003: (
          pid: 25003,
          creationTime: 10020,
          executable: r'C:\node\hidden.exe',
        ),
        25004: (
          pid: 25004,
          creationTime: 10008,
          executable: r'C:\other\older.exe',
        ),
        25005: (
          pid: 25005,
          creationTime: 10050,
          executable: r'C:\other\child.exe',
        ),
      };
      final queried = <int>[];
      final snapshot = snapshotProcessTreeSync(
        600,
        windows: true,
        expectedCreationTime: 10000,
        windowsListRelations: () => table,
        windowsIdentityOf: (targetPid) {
          queried.add(targetPid);
          return identities[targetPid];
        },
      );

      expect(snapshot.rootWindowsCreationTime, 10000);
      expect(snapshot.descendants, [25000, 25001, 25006]);
      expect(snapshot.windowsCreationTimes, {
        25000: 10005,
        25001: 10010,
        25006: 10010,
      });
      // Never traversed past wininit (700), inaccessible (25002), or older (25004).
      expect(queried, isNot(contains(1440)));
      expect(queried, isNot(contains(4404)));
      expect(queried, isNot(contains(5555)));
      expect(queried, isNot(contains(25003)));
      expect(queried, isNot(contains(25005)));

      // Verify reap order is bottom-up and passes exact expectedCreationTime.
      final killed = <(int, int?)>[];
      reapWindowsSnapshotSurvivors(
        snapshot,
        identityOf: (targetPid) => identities[targetPid],
        terminate: (targetPid, {expectedCreationTime}) {
          killed.add((targetPid, expectedCreationTime));
          return true;
        },
      );
      expect(killed, [(25006, 10010), (25001, 10010), (25000, 10005)]);

      // Mismatched expectedCreationTime returns empty snapshot without listing.
      var listed = false;
      final mismatched = snapshotProcessTreeSync(
        600,
        windows: true,
        expectedCreationTime: 9999,
        windowsListRelations: () {
          listed = true;
          return table;
        },
        windowsIdentityOf: (targetPid) => identities[targetPid],
      );
      expect(listed, isFalse);
      expect(mismatched.descendants, isEmpty);
      expect(mismatched.rootWindowsCreationTime, isNull);

      // Unreadable root identity fails closed without listing.
      final missingRoot = snapshotProcessTreeSync(
        600,
        windows: true,
        windowsListRelations: () {
          listed = true;
          return table;
        },
        windowsIdentityOf: (_) => null,
      );
      expect(listed, isFalse);
      expect(missingRoot.descendants, isEmpty);
      expect(missingRoot.rootWindowsCreationTime, isNull);
    });

    test('evaluateWindowsTerminateGuard enforces creationTime, '
        'IsProcessCritical, and protected system process names', () {
      var terminated = false;
      final blocked = <String>[];

      bool run({
        int targetPid = 25000,
        int? expectedCreationTime = 10005,
        int? liveCreationTime = 10005,
        bool? isCritical = false,
        String executable = r'C:\Program Files\nodejs\node.exe',
      }) {
        terminated = false;
        blocked.clear();
        return evaluateWindowsTerminateGuard(
          targetPid: targetPid,
          expectedCreationTime: expectedCreationTime,
          liveCreationTime: liveCreationTime,
          isCritical: isCritical,
          executable: executable,
          terminateHandle: () {
            terminated = true;
            return true;
          },
          onBlocked: blocked.add,
        );
      }

      // Allowed: matching creationTime, non-critical, non-system executable.
      expect(run(), isTrue);
      expect(terminated, isTrue);
      expect(blocked, isEmpty);

      // Refused: missing / invalid expectedCreationTime.
      expect(run(expectedCreationTime: null), isFalse);
      expect(terminated, isFalse);
      expect(blocked.single, contains('missing expectedCreationTime'));

      expect(run(expectedCreationTime: 0), isFalse);
      expect(terminated, isFalse);

      // Refused: mismatched liveCreationTime.
      expect(run(liveCreationTime: 99999), isFalse);
      expect(terminated, isFalse);
      expect(blocked.single, contains('creationTime mismatch'));

      // Refused: IsProcessCritical == true.
      expect(run(isCritical: true), isFalse);
      expect(terminated, isFalse);
      expect(blocked.single, contains('IsProcessCritical'));

      // Refused: IsProcessCritical query failed (null).
      expect(run(isCritical: null), isFalse);
      expect(terminated, isFalse);
      expect(blocked.single, contains('IsProcessCritical check failed'));

      // Refused: protected system process names (case-insensitive full paths).
      for (final name in const [
        r'C:\Windows\System32\csrss.exe',
        r'C:\Windows\System32\WININIT.EXE',
        r'C:\Windows\System32\services.exe',
        r'C:\Windows\System32\lsass.exe',
        r'C:\Windows\System32\smss.exe',
        r'C:\Windows\System32\winlogon.exe',
        r'C:\Windows\System32\svchost.exe',
        r'C:\Windows\System32\sihost.exe',
        r'C:\Windows\System32\dwm.exe',
        r'C:\Windows\System32\fontdrvhost.exe',
        'System',
      ]) {
        expect(isProtectedWindowsProcessName(name), isTrue, reason: name);
        expect(run(executable: name), isFalse, reason: name);
        expect(terminated, isFalse, reason: name);
        expect(blocked.single, contains('protected'), reason: name);
      }

      // windowsTerminatePid itself fails closed without expectedCreationTime.
      final apiBlocked = <String>[];
      expect(windowsTerminatePid(25000, onBlocked: apiBlocked.add), isFalse);
      expect(apiBlocked.single, contains('missing expectedCreationTime'));

      // reapWindowsSnapshotSurvivors also refuses protected executables even
      // in a forged snapshot.
      final killed = <int>[];
      reapWindowsSnapshotSurvivors(
        const ProcessTreeSnapshot(
          rootPid: 600,
          descendants: [4404, 25000],
          windowsCreationTimes: {4404: 120, 25000: 10005},
        ),
        identityOf: (targetPid) => targetPid == 4404
            ? (
                pid: 4404,
                creationTime: 120,
                executable: r'C:\Windows\System32\svchost.exe',
              )
            : (
                pid: 25000,
                creationTime: 10005,
                executable: r'C:\node\node.exe',
              ),
        terminate: (targetPid, {expectedCreationTime}) {
          killed.add(targetPid);
          return true;
        },
      );
      expect(killed, [25000]);
    });
  });

  test('a conversation told as text: tools, pictures, notes left out', () {
    final text = transcriptText([
      {'role': 'user', 'content': 'Fix it'},
      {'role': 'user', 'content': '<system-reminder>x</system-reminder>'},
      {
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': 'Looking'},
          {
            'type': 'tool_use',
            'name': 'Read',
            'input': {'file_path': 'a'},
          },
        ],
      },
      {
        'role': 'user',
        'content': [
          {
            'type': 'tool_result',
            'is_error': true,
            'content': [
              {'type': 'text', 'text': 'gone'},
              {'type': 'image', 'source': {}},
            ],
          },
        ],
      },
    ]);
    expect(text, contains('User: Fix it'));
    expect(text, isNot(contains('system-reminder')));
    expect(text, contains('Assistant called Read: {"file_path":"a"}'));
    expect(text, contains('Tool result (error): gone\n[image]'));
    expect(
      transcriptText([
        {'role': 'user', 'content': 'x' * 50},
      ], maxChars: 10),
      '…${'x' * 10}',
    );
  });

  test('attributionReminder explicitly forbids trailers when empty', () {
    final disabled = attributionReminder(commit: '', pr: '');
    expect(disabled, contains('Do not add any Co-Authored-By trailer'));
    expect(disabled, contains('Do not add any attribution'));

    final enabled = attributionReminder(
      commit: 'Co-Authored-By: BaoCode <noreply@baocode.dev>',
      pr: 'Generated with BaoCode',
    );
    expect(enabled, contains('Co-Authored-By: BaoCode'));
    expect(enabled, contains('Generated with BaoCode'));
    expect(enabled, isNot(contains('Do not add')));
  });
}
