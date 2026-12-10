// Native actual-Windows-app smoke + screenshot entrypoint for Antigravity
// Swarm. NOT a flutter_test: it starts the whole BaoCodeApp in the real
// desktop embedder, with a temporary project and an in-memory fixture kernel.
//
//   flutter run -d windows -t tool/swarm_smoke.dart \
//     --dart-define=SWARM_SHOTS_DIR=C:/path/to/pr-shots
//
// SWARM_SHOTS_DIR may also be an environment variable. Optional:
// SWARM_LOCALES=zh,en (default zh).
//
// HONESTY: the swarm shown here is scripted fixture data from
// test/fixtures/swarm_reference_fixture.dart, injected with the documented
// ChatSession.setSwarmForTest hook. The fixture kernel emits in-memory events.
// This is a native app with a fixture, NOT a live model call;
// no API billing, no existing user conversations or preferences are read.
//
// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:baocode/chat/panels/swarm_graph_view.dart';
import 'package:baocode/chat/panels/swarm_pane.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/swarm/swarm_model.dart';
import 'package:baocode/swarm/swarm_export.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/main.dart' show BaoCodeApp;
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/settings/app_locale.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodChannel;

import '../test/fixtures/swarm_reference_fixture.dart';
import 'perf/perf_input.dart';

const _dirDefine = String.fromEnvironment('SWARM_SHOTS_DIR');
const _localesDefine = String.fromEnvironment('SWARM_LOCALES');

const _themes = [
  ('dark', ThemeSettingDefaults.colorThemeDark),
  ('light', ThemeSettingDefaults.colorThemeLight),
];

String? _setting(String name) {
  final fromEnv = Platform.environment[name];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  const defines = {
    'SWARM_SHOTS_DIR': _dirDefine,
    'SWARM_LOCALES': _localesDefine,
  };
  final value = defines[name]!;
  return value.isEmpty ? null : value;
}

final _checks = <String, bool>{};
final _shots = <String>[];
final _errors = <String>[];

void _recordError(Object error, StackTrace stack) =>
    _errors.add('$error\n$stack');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Overflow and paint exceptions must not be reported as a passing smoke.
  FlutterError.onError = (details) =>
      _recordError(details.exception, details.stack ?? StackTrace.empty);
  ui.PlatformDispatcher.instance.onError = (error, stack) {
    _recordError(error, stack);
    return true;
  };
  final out = _setting('SWARM_SHOTS_DIR');
  if (out == null) {
    stderr.writeln('Set SWARM_SHOTS_DIR (env or --dart-define).');
    exit(2);
  }
  final dir = Directory(out)..createSync(recursive: true);
  final resolved = Directory(dir.resolveSymbolicLinksSync()).path;
  stdout.writeln(
    'SWARM_SMOKE native app, scripted fixture data, no live model call',
  );

  final temp = Directory.systemTemp.createTempSync('baocode-swarm-smoke-');
  DataDirectory.current = DataDirectory('${temp.path}/data');
  // The isolated fixture kernel below never starts a process or model.
  await WorkbenchThemeService.instance.initialize();

  final locales = (_setting('SWARM_LOCALES') ?? 'zh')
      .split(',')
      .map((s) => AppLocale.normalize(s.trim()) ?? AppLocale.english)
      .toSet()
      .toList();
  final timer = Timer(const Duration(minutes: 10), () {
    stderr.writeln('SWARM_SMOKE timed out');
    exit(3);
  });

  try {
    for (final localeSetting in locales) {
      for (final (themeName, themeId) in _themes) {
        await _pass(
          out: resolved,
          localeSetting: localeSetting,
          themeName: themeName,
          themeId: themeId,
        );
      }
    }
  } catch (error, stack) {
    _errors.add('$error\n$stack');
  } finally {
    timer.cancel();
  }

  final report = {
    'app':
        'native Windows BaoCodeApp, scripted fixture data, '
        'no live model call',
    'fixture': {
      'source':
          'test/fixtures/swarm_reference_fixture.dart referenceSwarmSnapshot()',
      'injection': 'ChatSession.setSwarmForTest (documented testing hook)',
      'kernels': 'Swarm demo kernel (in-memory events only)',
      'liveModelCalls': 0,
    },
    'directory': resolved,
    'shots': _shots,
    'checks': _checks,
    'errors': _errors,
    'ok': _errors.isEmpty && _checks.values.every((pass) => pass),
  };
  File('$resolved/result.json')
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
  stdout.writeln('SWARM_SMOKE_RESULT $resolved/result.json');
  try {
    temp.deleteSync(recursive: true);
  } on FileSystemException {
    // A worker still holds a file; the system temp folder cleans it later.
  }
  exit(report['ok'] as bool ? 0 : 1);
}

Future<void> _pass({
  required String out,
  required String localeSetting,
  required String themeName,
  required String themeId,
}) async {
  final prefix =
      '${localeSetting == AppLocale.english ? 'en' : 'zh'}-$themeName';
  final l10n = lookupAppLocalizations(AppLocale.localeOf(localeSetting)!);
  final locale = AppLocale(storage: MemoryLocaleStorage(localeSetting));
  final projectDir = Directory('${DataDirectory.current.path}/swarm-demo')
    ..createSync(recursive: true);
  late final KernelDescriptor descriptor;
  late _SwarmDemoKernel kernel;
  descriptor = KernelDescriptor(
    id: 'swarm-demo',
    label: 'Antigravity · 演示',
    icon: Icons.hub_outlined,
    description: 'Isolated swarm UI fixture',
    create: (_) => kernel = _SwarmDemoKernel(descriptor),
  );
  final workspace = Workspace(
    projects: [Project('蜂群模式示例', projectDir.path)],
    kernels: [descriptor],
  );
  final thread = workspace.create(project: workspace.projects.first);
  final snapshot = referenceSwarmSnapshot();
  thread.session.setSwarmForTest(snapshot);
  kernel.seed(snapshot);
  workspace.rename(thread, 'Antigravity 蜂群协作 · 界面样例');

  final shotKey = GlobalKey();
  final input = PerfInput();
  runApp(
    RepaintBoundary(
      key: shotKey,
      child: BaoCodeApp(
        key: UniqueKey(),
        workspace: workspace,
        appLocale: locale,
      ),
    ),
  );
  try {
    await _focusWindow();
    await _settle(const Duration(milliseconds: 1500));
    // The app resets the shared theme service at startup; apply the pass's
    // theme now, after runApp, so shots really are this theme.
    await WorkbenchThemeService.instance.setColorTheme(themeId, preview: true);
    await _settle();
    // Keep the synthetic snapshot on the session the workbench shows.
    workspace.current?.session.setSwarmForTest(snapshot);
    await _settle();
    await _capture(shotKey, out, '$prefix-00-full-app');

    final button = _waitKey('open-swarm-pane', 'the swarm pane button');
    await _click(input, button, 'open-swarm-pane');
    _check('$prefix/pane-open', _paneSnapshotId == snapshot.swarmId);
    await _widenSidePanel(input);
    await _settle(const Duration(milliseconds: 600));
    await _capture(shotKey, out, '$prefix-01-overview', pane: '01-overview');
    _check('$prefix/overview-goal', _key('swarm-goal-title') != null);

    // TabBar rebuilds on selection: always re-find from the live tree.
    final tabs = _live<Tab>(count: 4, label: 'four swarm tabs');
    await _click(input, tabs[1], 'board tab');
    await _settle();
    _check('$prefix/board-rows', _key('swarm-message-1') != null);
    final board = _first<ListView>(
      where: (w) => w.key == const PageStorageKey('swarm-board'),
    );
    if (board != null) {
      input.wheel(_center(board), 1400);
      await _settle();
    }
    await _capture(shotKey, out, '$prefix-02-board', pane: '02-board');

    await _click(
      input,
      _live<Tab>(count: 4, label: 'members tab')[2],
      'members tab',
    );
    await _settle();
    _check('$prefix/member-rows', _key('swarm-open-coordinator') != null);
    await _capture(shotKey, out, '$prefix-03-members', pane: '03-members');

    await _click(
      input,
      _live<Tab>(count: 4, label: 'graph tab')[3],
      'graph tab',
    );
    await _settle();
    await _capture(
      shotKey,
      out,
      '$prefix-04-graph-plan',
      pane: '04-graph-plan',
    );

    final selectedThread = _first<Semantics>(
      root: _first<SwarmGraphView>(),
      where: (w) =>
          w.properties.label ==
          l10n.swarmGraphSelectThreadAccessibility('门户与活动页'),
    );
    if (selectedThread != null) {
      await _click(input, selectedThread, 'thread details');
      await _capture(
        shotKey,
        out,
        '$prefix-04b-thread-details',
        pane: '04b-thread-details',
      );
      final close = _key('swarm-close-details');
      if (close != null) await _click(input, close, 'close thread details');
    }
    final chips = _live<ChoiceChip>(count: 2, label: 'graph modes');
    _check('$prefix/graph-modes', chips.length == 2);
    await _click(input, chips[1], 'mentions mode chip');
    await _settle();
    _check('$prefix/mentions-mode', _hasText(l10n.swarmGraphExpandAll));
    await _capture(
      shotKey,
      out,
      '$prefix-05-graph-mentions',
      pane: '05-graph-mentions',
    );

    // Five playback buttons: first, previous, play, next, latest.
    final play = _first<Tooltip>(
      where: (w) => w.message == l10n.swarmGraphPlay,
    );
    _check('$prefix/playback-controls', play != null);
    if (play == null) throw StateError('No play button');
    await _click(input, play, 'play');
    await _settle(const Duration(milliseconds: 1100));
    _check('$prefix/playback-advanced', _graphState.seqForTest > 0);
    await _capture(
      shotKey,
      out,
      '$prefix-06-graph-playback',
      pane: '06-graph-playback',
    );

    await _click(
      input,
      _first<Tooltip>(where: (w) => w.message == l10n.swarmGraphFirst)!,
      'first frame',
    );
    await _settle();
    _check('$prefix/graph-historical', _graphState.seqForTest == 0);
    await _capture(
      shotKey,
      out,
      '$prefix-07-graph-first',
      pane: '07-graph-first',
    );
    if (themeName == 'dark') {
      final graph = _graphState;
      final savedSeq = graph.seqForTest;
      final bytes = await captureSwarmGif(
        boundaryKey: graph.exportBoundaryKey,
        sequences: snapshot.messages.map((m) => m.seq).toList(),
        maxFrames: 12,
        maxWidth: 720,
        showFrame: (seq) async => graph.seekTo(seq),
        isCancelled: () => !graph.mounted,
      );
      await exportSwarmBytes('$out/$prefix-replay.gif', bytes);
      _check(
        '$prefix/gif-encoded',
        String.fromCharCodes(bytes.take(6)) == 'GIF89a',
      );
      graph.seekTo(savedSeq);
    }
  } finally {
    input.leave();
    // BaoCodeApp owns (and disposes) the workspace we injected. Do not
    // dispose it here: that double-disposes ChatSession's ChangeReview.
    runApp(const SizedBox.shrink());
    await _settle(const Duration(milliseconds: 300));
  }
}

Future<void> _focusWindow() async {
  try {
    await const MethodChannel('baocode/windows').invokeMethod(
      'focus',
      WidgetsBinding.instance.platformDispatcher.implicitView?.viewId ?? 0,
    );
  } on Object catch (error) {
    stdout.writeln('SWARM_SMOKE focus skipped: $error');
  }
}

void _check(String name, bool pass) {
  _checks[name] = pass;
  if (!pass) stdout.writeln('SWARM_SMOKE FAIL $name');
}

Future<void> _settle([
  Duration time = const Duration(milliseconds: 450),
]) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < time) {
    await nextFrame();
    await Future<void>.delayed(const Duration(milliseconds: 16));
  }
}

Element? _first<T extends Widget>({
  Element? root,
  bool Function(T widget)? where,
}) {
  Element? found;
  void visit(Element element) {
    if (found != null) return;
    if (element.widget case final T widget when where?.call(widget) ?? true) {
      if (_isHittable(element)) found = element;
    }
    if (found == null) element.visitChildren(visit);
  }

  final top = root ?? WidgetsBinding.instance.rootElement;
  if (top != null) visit(top);
  return found;
}

List<Element> _all<T extends Widget>({
  Element? root,
  bool Function(T widget)? where,
}) {
  final found = <Element>[];
  void visit(Element element) {
    if (element.widget case final T widget when where?.call(widget) ?? true) {
      if (_isHittable(element)) found.add(element);
    }
    element.visitChildren(visit);
  }

  final top = root ?? WidgetsBinding.instance.rootElement;
  if (top != null) visit(top);
  return found;
}

/// Only elements the user could actually click: no stale, offstage or
/// zero-sized render objects left over from an earlier pass or tab.
bool _isHittable(Element element) {
  if (!element.mounted) return false;
  RenderObject? render = element.renderObject;
  while (render != null && render is! RenderBox) {
    render = render.parent;
  }
  if (render is! RenderBox || !render.hasSize || render.size.isEmpty) {
    return false;
  }
  while (render != null) {
    if (render is RenderOffstage && render.offstage) return false;
    render = render.parent;
  }
  return true;
}

Element? _key(String key) =>
    _first<Widget>(where: (widget) => widget.key == ValueKey(key));

List<Element> _live<T extends Widget>({
  required int count,
  required String label,
}) {
  final found = _all<T>().where(_isHittable).toList();
  if (found.length != count) {
    throw StateError('expected $count live $label, found ${found.length}');
  }
  return found;
}

String get _paneSnapshotId {
  final element = _first<SwarmPane>();
  if (element == null || !_isHittable(element)) {
    throw StateError('no live SwarmPane');
  }
  return (element.widget as SwarmPane).snapshot.swarmId;
}

SwarmGraphViewState get _graphState {
  final element = _first<SwarmGraphView>();
  if (element is! StatefulElement || !_isHittable(element)) {
    throw StateError('no live SwarmGraphView');
  }
  return element.state as SwarmGraphViewState;
}

Element _waitKey(String key, String what) {
  final element = _key(key);
  if (element == null || !_isHittable(element)) {
    throw StateError('did not find live $what (ValueKey($key))');
  }
  return element;
}

bool _hasText(String text) =>
    _all<Text>().any((e) => (e.widget as Text).data == text);

Offset _center(Element element) {
  RenderObject? render = element.renderObject;
  while (render != null && render is! RenderBox) {
    render = render.parent;
  }
  if (render is! RenderBox || !render.hasSize) {
    throw StateError('no bounds for ${element.widget}');
  }
  return render.localToGlobal(render.size.center(Offset.zero));
}

Future<void> _click(PerfInput input, Element element, String what) async {
  await input.click(_center(element));
  await _settle(const Duration(milliseconds: 350));
  stdout.writeln('SWARM_SMOKE clicked $what');
}

/// Widen the side panel with a real pointer drag on its sash, so the pane
/// screenshots are legible instead of a narrow column beside the chat.
Future<void> _widenSidePanel(PerfInput input) async {
  final sash = _key('side-panel-sash');
  if (sash == null) return;
  final from = _center(sash);
  await input.drag(from, from - const Offset(420, 0), steps: 30);
  await _settle(const Duration(milliseconds: 400));
  stdout.writeln('SWARM_SMOKE widened side panel');
}

Future<void> _capture(
  GlobalKey key,
  String out,
  String name, {
  String? pane,
}) async {
  final render = key.currentContext?.findRenderObject();
  if (render is! RenderRepaintBoundary) {
    throw StateError('no RepaintBoundary for $name');
  }
  final image = await render.toImage();
  final width = image.width;
  final height = image.height;

  // Pane crop from the same native image, using live pane bounds. No
  // production change, no isolated widget tree, no fake screenshot.
  if (pane != null) {
    final paneElement = _first<SwarmPane>();
    final box = paneElement == null ? null : _renderBox(paneElement);
    if (box != null && _isHittable(paneElement!)) {
      final scaleX = width / render.size.width;
      final scaleY = height / render.size.height;
      final topLeft = box.localToGlobal(Offset.zero);
      final x = (topLeft.dx * scaleX).round().clamp(0, width - 1);
      final y = (topLeft.dy * scaleY).round().clamp(0, height - 1);
      final w = (box.size.width * scaleX).round().clamp(1, width - x);
      final h = (box.size.height * scaleY).round().clamp(1, height - y);
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawImageRect(
        image,
        ui.Rect.fromLTWH(
          x.toDouble(),
          y.toDouble(),
          w.toDouble(),
          h.toDouble(),
        ),
        ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        ui.Paint(),
      );
      final cropped = recorder.endRecording().toImageSync(w, h);
      final croppedBytes = await cropped.toByteData(
        format: ui.ImageByteFormat.png,
      );
      cropped.dispose();
      final panePng = croppedBytes?.buffer.asUint8List();
      if (panePng != null && panePng.length >= 8000) {
        final panePath = '$out/$name-pane.png';
        File(panePath).writeAsBytesSync(panePng);
        _shots.add(panePath);
        stdout.writeln(
          'SWARM_SMOKE pane shot $panePath ${w}x$h ${panePng.length} bytes',
        );
      }
    }
  }

  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  final size = '${width}x$height';
  image.dispose();
  final png = bytes?.buffer.asUint8List();
  if (png == null || png.length < 8000 || width < 100) {
    throw StateError(
      'blank screenshot $name ($size, ${png?.length ?? 0} bytes)',
    );
  }
  final path = '$out/$name.png';
  File(path).writeAsBytesSync(png);
  _shots.add(path);
  stdout.writeln('SWARM_SMOKE shot $path $size ${png.length} bytes');
}

class _SwarmDemoKernel with KernelEventSource implements AgentKernel {
  _SwarmDemoKernel(this.descriptor);

  @override
  final KernelDescriptor descriptor;
  @override
  KernelHealth get health => KernelHealth.ready;
  @override
  String get sessionId => 'swarm-reference-demo';
  @override
  Future<void> get stopped async {}

  void seed(SwarmSnapshot snapshot) {
    emit(
      ItemUpserted(
        nextSeq,
        'demo-request',
        const UserMessageItem(text: '/swarm 完善接口、门户、画布与测试。自动选择工蜂，分轮协作并交叉复核。'),
      ),
    );
    emit(
      ItemUpserted(
        nextSeq,
        'demo-reply',
        const AssistantTextItem(
          '这是 **Antigravity 蜂群模式界面样例**。\n\n'
          '- 各任务在独立工蜂会话中处理，通过共享讨论板交接。\n'
          '- 可在蜂巢图查看任务分组、等待关系和完成进度。\n'
          '- 关系图支持历史回放、调速与 GIF 导出。\n\n'
          '当前界面使用 10 个工蜂、31 条留言的演示数据；不发起模型调用。',
          finalReply: true,
        ),
      ),
    );
    for (final member in snapshot.members.where(
      (m) => m.role == SwarmMemberRole.worker,
    )) {
      final id = 'swarm-worker:${member.name}';
      emit(
        ItemUpserted(
          nextSeq,
          id,
          AgentItem(
            id: id,
            description: '@${member.name}',
            prompt: member.brief,
            model: member.model,
            status: member.isWorking
                ? CommandStatus.running
                : CommandStatus.succeeded,
            children: [AssistantTextItem(member.currentActivity ?? '暂无动态')],
          ),
        ),
      );
    }
  }

  @override
  void prepare() {}
  @override
  void release() {}
  @override
  void restart() {}
  @override
  void cancel() {}
  @override
  void send(KernelTurn turn) {}
  @override
  void answer(String requestId, InteractionAnswer answer) {}
  @override
  void dispose() => closeEvents();
}

RenderBox? _renderBox(Element element) {
  RenderObject? render = element.renderObject;
  while (render != null && render is! RenderBox) {
    render = render.parent;
  }
  return render is RenderBox ? render : null;
}
