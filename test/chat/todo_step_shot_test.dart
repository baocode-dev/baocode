// Widget check and offscreen visual mock for TodoStepCard + historical todo
// milestone degradation.
// Screenshots are written to $SHOTS (a folder) when set; skipped without it.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/step_folds.dart';
import 'package:baocode/chat/widgets/activity_row.dart';
import 'package:baocode/chat/widgets/chat_item_view.dart';
import 'package:baocode/chat/widgets/tool_call_row.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/code_font.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _out = Platform.environment['SHOTS'];

Future<void> _fonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    Future<void> load(List<String> families, String path) async {
      final file = File(path);
      if (!file.existsSync()) return;
      final bytes = file.readAsBytesSync();
      for (final family in families) {
        final loader = FontLoader(family)
          ..addFont(Future.value(ByteData.sublistView(bytes)));
        await loader.load();
      }
    }

    await load([
      'Roboto',
      '.SF UI Text',
      '.SF UI Display',
      '.AppleSystemUIFont',
      'FlutterTest',
      'Ahem',
    ], '/System/Library/Fonts/Hiragino Sans GB.ttc');
    await load(['Menlo'], '/System/Library/Fonts/Menlo.ttc');
    String? materialIconsPath() {
      // Walk up from the dart/flutter_tester executable to find the SDK's
      // bundled MaterialIcons font regardless of where Flutter is installed.
      var dir = File(Platform.resolvedExecutable).parent;
      for (var i = 0; i < 8; i++) {
        final candidate = File(
          '${dir.path}/material_fonts/MaterialIcons-Regular.otf',
        );
        if (candidate.existsSync()) return candidate.path;
        final fromRoot = File(
          '${dir.path}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        );
        if (fromRoot.existsSync()) return fromRoot.path;
        dir = dir.parent;
      }
      return '/opt/homebrew/share/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
    }

    await load(['MaterialIcons'], materialIconsPath()!);
  });
}

Future<void> _capture(
  WidgetTester tester, {
  required String filename,
  required String? themeName,
  required Size size,
  required Widget child,
}) async {
  if (themeName != null) {
    final themes = WorkbenchThemeService.instance;
    await tester.runAsync(themes.initialize);
    await tester.runAsync(() => themes.setColorTheme(themeName));
  }
  await _fonts(tester);
  CodeFont.families.value = ['Menlo', 'Roboto'];
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);

  final key = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, inner) => RepaintBoundary(
        key: key,
        child: DefaultTextStyle.merge(
          style: const TextStyle(fontFamily: 'Roboto'),
          child: inner!,
        ),
      ),
      home: Scaffold(
        backgroundColor: AppColors.conversationSurface,
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 22),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));

  if (_out == null) return;
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  });
  Directory(_out!).createSync(recursive: true);
  File('$_out/$filename').writeAsBytesSync(bytes!);
}

ToolCallItem _todoCall(int done) {
  final steps = [
    'Inspect PR 1440 and translator code',
    'Implement fix in translator and proxy',
    'Run related tests and format',
    'Push PR and explain rationale',
  ];
  final todos = [
    for (var i = 0; i < steps.length; i++)
      {
        'content': steps[i],
        'status': i < done
            ? 'completed'
            : i == done
            ? 'in_progress'
            : 'pending',
      },
  ];
  final target = done < steps.length ? steps[done] : '';
  return ToolCallItem(
    kind: ToolKind.todo,
    tool: 'TodoWrite',
    target: target,
    input: {'todos': todos},
    output: 'Todos updated',
  );
}

void main() {
  testWidgets('mock shot: in-progress stream (dark)', (tester) async {
    final items = <ChatItem>[
      UserMessageItem(text: '修一下消费侧防撞和代理层空 id 兜底'),
      _todoCall(0),
      const ToolCallItem(
        kind: ToolKind.edit,
        target: 'claude_code_translator.dart',
        detail: '+39 -36',
      ),
      const ToolCallItem(
        kind: ToolKind.edit,
        target: 'util.dart',
        detail: '+10',
      ),
      _todoCall(1),
      const ToolCallItem(
        kind: ToolKind.edit,
        target: 'responses_response_test.dart',
        detail: '+34 -27',
      ),
      const ToolCallItem(
        kind: ToolKind.edit,
        target: 'kernel_test.dart',
        detail: '+114',
      ),
      const ThinkingItem(text: '验证测试覆盖范围', tokens: 12, seconds: 1),
      _todoCall(2),
      const TerminalItem(
        command: 'dart format && flutter test',
        description: 'Format touched files and run related tests',
        output: '',
        background: true,
      ),
      const AssistantTextItem(
        '已在临时 worktree 中按这个思路完成了消费侧防撞和代理层空 id 兜底的修改与测试补充，',
      ),
    ];
    final folds = StepFolds.of(items.length, (i) => items[i], live: true);

    await _capture(
      tester,
      filename: 'todo_flow_dark.png',
      themeName: 'Bao Dark',
      size: const Size(1480, 1080),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 1; i < items.length; i++)
            if (folds.rowAt(i, items[i], (_) => false).item) ...[
              if (i > 1) const SizedBox(height: 3),
              ChatItemView(
                item: items[i],
                expanded: folds.isLatestTodo(i),
                latestTodo: folds.isLatestTodo(i),
                historicalTodo: folds.isSupersededTodo(i),
                onToggle: () {},
              ),
            ],
          const SizedBox(height: 6),
          const ActivityRow(label: '打磨计划', whimsical: true, visible: true),
        ],
      ),
    );

    expect(find.byType(TodoStepCard), findsOneWidget);
    expect(find.byType(TodoMilestoneRow), findsNWidgets(2));
    expect(find.text('2/4'), findsOneWidget);
  });

  testWidgets('mock shot: completed state (dark)', (tester) async {
    final items = <ChatItem>[
      UserMessageItem(text: '继续完成收尾并推送 PR'),
      _todoCall(1),
      const ToolCallItem(
        kind: ToolKind.edit,
        target: 'responses_response_test.dart',
        detail: '+12 -2',
      ),
      _todoCall(4),
      const AssistantTextItem('所有相关测试和格式化均已通过，PR 分支已推送并附上了改动说明。'),
    ];
    final folds = StepFolds.of(items.length, (i) => items[i], live: true);

    await _capture(
      tester,
      filename: 'todo_done_dark.png',
      themeName: 'Bao Dark',
      size: const Size(1480, 820),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 1; i < items.length; i++)
            if (folds.rowAt(i, items[i], (_) => false).item) ...[
              if (i > 1) const SizedBox(height: 4),
              ChatItemView(
                item: items[i],
                expanded: folds.isLatestTodo(i),
                latestTodo: folds.isLatestTodo(i),
                historicalTodo: folds.isSupersededTodo(i),
                onToggle: () {},
              ),
            ],
        ],
      ),
    );

    expect(find.byType(TodoStepCard), findsOneWidget);
    expect(find.byType(TodoMilestoneRow), findsOneWidget);
    expect(find.text('4/4'), findsOneWidget);
  });

  testWidgets('mock shot: completed state + light theme comparison', (
    tester,
  ) async {
    final items = <ChatItem>[
      UserMessageItem(text: '继续完成收尾并推送 PR'),
      _todoCall(2),
      const ToolCallItem(
        kind: ToolKind.edit,
        target: 'responses_response_test.dart',
        detail: '+12 -2',
      ),
      _todoCall(4),
      const AssistantTextItem('所有相关测试和格式化均已通过，PR 分支已推送并附上了改动说明。'),
    ];
    final folds = StepFolds.of(items.length, (i) => items[i], live: true);

    await _capture(
      tester,
      filename: 'todo_done_light.png',
      themeName: 'Bao Light',
      size: const Size(1480, 820),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 1; i < items.length; i++)
            if (folds.rowAt(i, items[i], (_) => false).item) ...[
              if (i > 1) const SizedBox(height: 4),
              ChatItemView(
                item: items[i],
                expanded: folds.isLatestTodo(i),
                latestTodo: folds.isLatestTodo(i),
                historicalTodo: folds.isSupersededTodo(i),
                onToggle: () {},
              ),
            ],
        ],
      ),
    );

    expect(find.byType(TodoStepCard), findsOneWidget);
    expect(find.byType(TodoMilestoneRow), findsOneWidget);
    expect(find.text('4/4'), findsOneWidget);
  });
}
