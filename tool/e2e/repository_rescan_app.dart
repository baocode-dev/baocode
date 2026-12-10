// Real macOS desktop repository discovery smoke test.
// Build: flutter build macos --debug --target tool/e2e/repository_rescan_app.dart
// Run with BAOCODE_E2E_OUT pointing to a new empty directory.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:baocode/chat/side_panel/side_panel_controller.dart';
import 'package:baocode/chat/side_panel/side_panel_view.dart';
import 'package:baocode/ide/git/ide_git_log_view.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/ide/ide_menu.dart';
import 'package:baocode/ide/ide_workbench.dart';
import 'package:baocode/main.dart' show BaoCodeApp;
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/remote/project_host.dart';
import 'package:baocode/settings/app_locale.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../perf/perf_input.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final target = Platform.environment['BAOCODE_E2E_OUT'];
  if (target == null) throw ArgumentError('Set BAOCODE_E2E_OUT');
  final out = Directory(target)..createSync(recursive: true);
  final data = Directory(p.join(out.path, 'data'))..createSync(recursive: true);
  DataDirectory.current = DataDirectory(data.path);
  final root = Directory(p.join(out.path, 'project'))..createSync();
  final empty = Directory(p.join(out.path, 'empty-project'))..createSync();
  final a = p.join(root.path, 'repo-a');
  final b = p.join(root.path, 'repo-b');
  final existing = p.join(root.path, 'repo-existing');
  final cloned = p.join(root.path, 'repo-cloned');
  await initRepository(a);
  await initRepository(existing);
  final project = Project('仓库扫描预览', root.path);
  final emptyProject = Project('空目录预览', empty.path);
  final workspace = Workspace(projects: [project, emptyProject]);
  final thread = workspace.startAgent(project);
  final emptyThread = workspace.startAgent(emptyProject);
  workspace.select(thread);
  workspace.layout = WorkspaceLayout.chat;
  final boundary = GlobalKey();
  final input = PerfInput();
  final checks = <Map<String, Object?>>[];
  final errors = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details.exceptionAsString());
    previous?.call(details);
  };
  final timer = Timer(const Duration(minutes: 3), () => exit(1));
  Completer<void>? hold;
  var scans = 0;
  var passed = false;
  try {
    WorkbenchThemeService.instance.restore();
    await WorkbenchThemeService.instance.initialize();
    runApp(
      RepaintBoundary(
        key: boundary,
        child: BaoCodeApp(
          workspace: workspace,
          appLocale: AppLocale(
            storage: MemoryLocaleStorage(AppLocale.simplifiedChinese),
          ),
          gitFor: (folder) {
            final host = ProjectHost.of(folder);
            return host.git(host.pathOf(folder));
          },
          repositoriesIn: (folder, scan) async {
            scans++;
            await hold?.future;
            final host = ProjectHost.of(folder);
            return host.repositoriesIn(host.pathOf(folder), scan);
          },
        ),
      ),
    );
    await until(() => find<AgentSidePanelArea>() != null, 'chat window');
    final panel =
        (find<AgentSidePanelArea>()!.widget as AgentSidePanelArea).panel;
    panel.showSection(thread.session, SidePanelSection.changes);
    await until(
      () => repositories().contains(a) && repositories().contains(existing),
      'two existing project repositories discovered',
    );
    await const MethodChannel('baocode/windows').invokeMethod(
      'focus',
      WidgetsBinding.instance.platformDispatcher.implicitView!.viewId,
    );
    await settle();
    final selected = logView().host.git;
    check(repositories().length == 2, 'Exactly two initial repositories');
    await repositoryMenu(input);
    await shot(boundary, p.join(out.path, '00-initial-repositories.png'));
    input.press(LogicalKeyboardKey.escape);
    await initRepository(b);
    await cloneRepository(a, cloned);
    check(
      repositories().length == 2,
      'New init and clone are not discovered yet',
    );
    final scansBeforeRefresh = scans;
    await more(input);
    check(
      find<Text>(
            where: (text) =>
                (text.data ?? text.textSpan?.toPlainText()) == '刷新当前仓库状态',
          ) !=
          null,
      'Menu names the current repository status refresh',
    );
    check(
      find<Text>(
            where: (text) =>
                (text.data ?? text.textSpan?.toPlainText()) == '重新扫描项目仓库',
          ) !=
          null,
      'Menu exposes project repository rescan',
    );
    await shot(boundary, p.join(out.path, '01-menu.png'));
    await clickText(input, '刷新当前仓库状态');
    await settle();
    check(
      scans == scansBeforeRefresh &&
          !repositories().contains(b) &&
          !repositories().contains(cloned),
      'Status refresh does not discover newly initialized repositories',
    );
    checks.add({
      'scenario': 'refresh-is-status-only',
      'passed': true,
      'initialRepositories': [a, existing],
      'newRepositories': [b, cloned],
      'listedAfterStatusRefresh': repositories().toList(),
    });

    hold = Completer<void>();
    await more(input);
    await clickText(input, '重新扫描项目仓库');
    await until(() => scans > scansBeforeRefresh, 'rescan started');
    await more(input);
    final menu =
        find<IdeMenuButton>(where: (button) => button.tooltip == '更多操作...')!
                .widget
            as IdeMenuButton;
    final entries = await menu.entries();
    final scanning = entries.whereType<IdeMenuAction>().firstWhere(
      (entry) => entry.label == '正在扫描项目仓库…',
    );
    check(
      !scanning.enabled && !repositories().contains(b),
      'In-flight scan keeps old choices and disables duplicate clicks',
    );
    await shot(boundary, p.join(out.path, '02-scanning.png'));
    checks.add({
      'scenario': 'loading-keeps-list-disables-repeat',
      'passed': true,
    });
    input.press(LogicalKeyboardKey.escape);
    hold.complete();
    hold = null;
    await until(
      () => repositories().contains(b) && repositories().contains(cloned),
      'initialized and cloned repositories added to dropdown',
    );
    check(
      repositories().length == 4,
      'All four repositories listed exactly once',
    );
    check(
      identical(logView().host.git, selected),
      'Existing selection preserved',
    );
    await until(
      () => logView().notifications.notifications.any(
        (note) => note.message == '发现 2 个新仓库。',
      ),
      'new repository notification',
    );
    await shot(boundary, p.join(out.path, '03-found.png'));
    checks.add({
      'scenario': 'chat-rescan-adds-initialized-and-cloned-repositories',
      'passed': true,
      'listedAfterRescan': repositories().toList(),
      'selectionPreserved': identical(logView().host.git, selected),
    });

    await repositoryMenu(input);
    await shot(boundary, p.join(out.path, '04-repository-dropdown.png'));
    await clickText(input, 'repo-b');
    await until(
      () => logView().host.git?.state?.root == b,
      'new repository selected',
    );
    checks.add({
      'scenario': 'initialized-repository-selectable',
      'passed': true,
    });
    await repositoryMenu(input);
    await clickText(input, 'repo-cloned');
    await until(
      () => logView().host.git?.state?.root == cloned,
      'cloned repository selected',
    );
    checks.add({'scenario': 'cloned-repository-selectable', 'passed': true});
    await repositoryMenu(input);
    await clickText(input, 'repo-b');
    await until(
      () => logView().host.git?.state?.root == b,
      'repo-b selected again',
    );
    final beforeRepeat = repositories();
    await more(input);
    await clickText(input, '重新扫描项目仓库');
    await until(
      () => logView().notifications.notifications.any(
        (note) => note.message == '仓库列表已是最新。',
      ),
      'repeat scan result',
    );
    check(
      repositories().length == beforeRepeat.length,
      'No duplicate repositories',
    );
    checks.add({'scenario': 'repeat-scan-no-duplicates', 'passed': true});

    await Directory(p.join(b, '.git')).delete(recursive: true);
    await more(input);
    await clickText(input, '重新扫描项目仓库');
    await until(
      () => !repositories().contains(b),
      'removed repository disappears',
    );
    check(
      logView().host.git?.state?.root == a,
      'Missing selection falls back to repo-a',
    );
    checks.add({'scenario': 'removed-repository-disappears', 'passed': true});

    workspace.select(emptyThread);
    panel.showSection(emptyThread.session, SidePanelSection.changes);
    await until(
      () =>
          find<Text>(
            where: (text) =>
                (text.data ?? text.textSpan?.toPlainText()) == '重新扫描项目仓库',
          ) !=
          null,
      'empty project rescan button',
    );
    await shot(boundary, p.join(out.path, '05-empty-project.png'));
    final first = p.join(empty.path, 'first-repo');
    await initRepository(first);
    await clickText(input, '重新扫描项目仓库');
    await until(
      () => repositories().contains(first),
      'empty project discovers first repository',
    );
    checks.add({
      'scenario': 'empty-project-can-discover-first-repository',
      'passed': true,
    });

    workspace.openIdeFolder(root.path);
    workspace.layout = WorkspaceLayout.ide;
    await until(() => find<IdeWorkbench>() != null, 'IDE mode');
    final activity = find<Icon>(
      where: (icon) => icon.icon == Codicons.sourceControl,
    );
    check(activity != null, 'Source control activity icon');
    await input.click(center(activity!));
    await until(() => repositories().contains(a), 'IDE initial repositories');
    final c = p.join(root.path, 'repo-ide');
    await initRepository(c);
    await more(input);
    await clickText(input, '重新扫描项目仓库');
    await until(
      () => repositories().contains(c),
      'IDE discovers new repository',
    );
    checks.add({
      'scenario': 'ide-rescan-discovers-new-repository',
      'passed': true,
    });
    await more(input);
    await shot(boundary, p.join(out.path, '06-ide-menu.png'));
    input.press(LogicalKeyboardKey.escape);
    await repositoryMenu(input);
    await shot(boundary, p.join(out.path, '07-ide-repositories.png'));
    input.press(LogicalKeyboardKey.escape);
    check(errors.isEmpty, 'No Flutter errors: $errors');
    passed = true;
  } catch (error, stack) {
    checks.add({'passed': false, 'error': '$error', 'stack': '$stack'});
    stderr.writeln('$error\n$stack');
    try {
      await shot(boundary, p.join(out.path, 'failure.png'));
    } catch (_) {}
  } finally {
    File(p.join(out.path, 'result.json')).writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'passed': passed,
        'scenarios': checks,
        'flutterErrors': errors,
        'scanCalls': scans,
        'project': root.path,
      }),
    );
    timer.cancel();
  }
  exit(passed ? 0 : 1);
}

IdeGitLogView logView() => find<IdeGitLogView>()!.widget as IdeGitLogView;
Set<String> repositories() {
  final view = find<IdeGitLogView>()?.widget as IdeGitLogView?;
  if (view == null) return {};
  return {
    for (final (_, git) in view.host.repositories)
      if (git.state case final state?) state.root,
    if (view.host.repositories.isEmpty)
      if (view.host.git?.state case final state?) state.root,
  };
}

Future<void> cloneRepository(String source, String root) async {
  final result = await Process.run('git', [
    '-c',
    'core.hooksPath=/dev/null',
    'clone',
    '--no-hardlinks',
    source,
    root,
  ]);
  if (result.exitCode != 0) throw StateError('${result.stderr}');
}

Future<void> initRepository(String root) async {
  Directory(root).createSync(recursive: true);
  File(p.join(root, 'README.md'))
      .writeAsStringSync('Repository rescan preview\n');
  for (final args in [
    ['init', '-b', 'main', root],
    ['-C', root, 'add', 'README.md'],
    [
      '-C',
      root,
      '-c',
      'user.name=Preview',
      '-c',
      'user.email=preview@localhost',
      '-c',
      'core.hooksPath=/dev/null',
      'commit',
      '--no-gpg-sign',
      '-m',
      'Initial fixture',
    ],
  ]) {
    final result = await Process.run('git', args);
    if (result.exitCode != 0) throw StateError('${result.stderr}');
  }
}

Future<void> more(PerfInput input) async {
  final button = find<IdeMenuButton>(
    where: (button) => button.tooltip == '更多操作...',
  );
  check(button != null, 'More actions button');
  await input.click(center(button!));
  await settle();
}

Future<void> repositoryMenu(PerfInput input) async {
  final button = find<IdeHover>(where: (hover) => hover.message == '仓库');
  check(button != null, 'Repository dropdown visible');
  await input.click(center(button!));
  await settle();
}

Future<void> clickText(PerfInput input, String label) async {
  final element = find<Text>(
    where: (text) => (text.data ?? text.textSpan?.toPlainText()) == label,
  );
  check(element != null, 'Visible action: $label');
  await input.click(center(element!));
  await settle();
}

Element? find<T extends Widget>({bool Function(T widget)? where}) {
  Element? result;
  void visit(Element element) {
    if (result != null) return;
    if (element.widget case Offstage(offstage: true)) return;
    if (element.widget case final T widget when where?.call(widget) ?? true) {
      result = element;
    } else {
      element.visitChildren(visit);
    }
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return result;
}

Offset center(Element element) {
  final box = element.findRenderObject()! as RenderBox;
  return box.localToGlobal(box.size.center(Offset.zero));
}

void check(bool value, String message) {
  if (!value) throw StateError(message);
}

Future<void> until(bool Function() ready, String description) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!ready()) {
    if (DateTime.now().isAfter(deadline)) throw TimeoutException(description);
    WidgetsBinding.instance.scheduleFrame();
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

Future<void> settle() async {
  for (var i = 0; i < 10; i++) {
    WidgetsBinding.instance.scheduleFrame();
    await WidgetsBinding.instance.endOfFrame;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

Future<void> shot(GlobalKey key, String path) async {
  await settle();
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage(pixelRatio: 1);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  File(path).writeAsBytesSync(bytes!.buffer.asUint8List());
}
