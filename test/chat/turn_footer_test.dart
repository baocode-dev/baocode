import 'dart:async';

import 'package:baocode/base/step_clock.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/widgets/copy_button.dart';
import 'package:baocode/chat/widgets/rolling_text.dart';
import 'package:baocode/chat/widgets/turn_footer.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/turn_stats.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_prices.dart';
import 'package:baocode/usage/usage_query.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  test('its runs: each digit alone, what is between them together', () {
    expect(RollingText.runsOf('342.15 tok/s'), [
      '3',
      '4',
      '2',
      '.',
      '1',
      '5',
      ' tok/s',
    ]);
    expect(RollingText.runsOf('↓ 1.2k tokens'), [
      '↓ ',
      '1',
      '.',
      '2',
      'k tokens',
    ]);
  });

  testWidgets('a digit changed rolls: the old one going as the new one '
      'comes, back and forth however fast', (tester) async {
    const style = TextStyle(fontSize: 12);
    await _pump(tester, const RollingText('12', style: style));
    expect(find.text('2'), findsOneWidget);
    await _pump(tester, const RollingText('13', style: style));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('2'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    // Back before it has gone: another child, no key twice.
    await _pump(tester, const RollingText('12', style: style));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    // On the shared clock's frames, not every vsync.
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pump(RollingText.duration + StepClock.frame);
    await tester.pump(StepClock.frame);
    expect(find.text('3'), findsNothing);
    expect(find.text('2'), findsOneWidget);
    // The one unchanged never moved.
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('where motion is turned down, one text, at once', (tester) async {
    await _pump(
      tester,
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: RollingText('12 tok/s', style: TextStyle()),
      ),
    );
    expect(find.text('12 tok/s'), findsOneWidget);
  });

  testWidgets('the turn under way\'s line turned off in settings, as it '
      'changes: none at all; a finished turn\'s stays', (tester) async {
    final shown = ValueNotifier(true);
    LiveTurnStatsSetting.current = () => shown.value;
    LiveTurnStatsSetting.changes = shown;
    addTearDown(() {
      LiveTurnStatsSetting.current = () => true;
      LiveTurnStatsSetting.changes = null;
    });

    await _pump(
      tester,
      TurnFooter(
        live: const TurnOutput(tokens: 1234, tokensPerSecond: 42),
        since: DateTime.now().subtract(const Duration(seconds: 3)),
      ),
    );
    expect(find.byType(RollingText), findsNWidgets(3));

    shown.value = false;
    await tester.pump();
    expect(find.byType(RollingText), findsNothing);
    expect(tester.getSize(find.byType(TurnFooter)), Size.zero);

    shown.value = true;
    await tester.pump();
    expect(find.byType(RollingText), findsNWidgets(3));

    shown.value = false;
    await _pump(
      tester,
      const TurnFooter(
        worked: Duration(seconds: 12),
        usage: TurnUsage(outputTokens: 234, tokensPerSecond: 50),
      ),
    );
    expect(find.text('12s'), findsOneWidget);
    expect(find.text('50.00 tok/s'), findsOneWidget);
  });

  testWidgets('a finished turn\'s time comes first, its tokens last', (
    tester,
  ) async {
    await _pump(
      tester,
      const TurnFooter(
        answer: 'Done.',
        worked: Duration(seconds: 12),
        usage: TurnUsage(
          inputTokens: 1000,
          outputTokens: 234,
          costUsd: 0.42,
          tokensPerSecond: 50,
        ),
      ),
    );
    final tokens = tester.getRect(find.text('1.23k tokens'));
    final rects = [
      for (final text in ['12s', '50.00 tok/s', r'$0.42'])
        tester.getRect(find.text(text)),
      tokens,
    ];
    for (var i = 1; i < rects.length; i++) {
      expect(rects[i - 1].right, lessThan(rects[i].left));
    }
  });

  testWidgets('a conversation too narrow for the line: the rest goes on '
      'under it, nothing cut', (tester) async {
    await _pump(
      tester,
      const SizedBox(
        width: 220,
        child: TurnFooter(
          answer: 'Done.',
          worked: Duration(seconds: 11),
          usage: TurnUsage(
            inputTokens: 90000,
            outputTokens: 2720,
            costUsd: 0.074,
            tokensPerSecond: 136.92,
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final first = tester.getRect(find.text('11s'));
    final last = tester.getRect(find.text('92.72k tokens'));
    expect(last.top, greaterThan(first.bottom - 1));
  });

  testWidgets(
    'duration stat omits clock icon in both live and finished footers',
    (tester) async {
      List<String> svgAssets() => [
        for (final svg in tester.widgetList<SvgPicture>(
          find.byType(SvgPicture),
        ))
          if (svg.bytesLoader case final SvgAssetLoader loader)
            loader.assetName,
      ];

      await _pump(
        tester,
        TurnFooter(
          live: const TurnOutput(tokens: 84, estimatedTokensPerSecond: 5.4),
          since: DateTime.now().subtract(const Duration(seconds: 18)),
        ),
      );
      expect(svgAssets(), isNot(contains('assets/icons/lucide-clock.svg')));
      expect(svgAssets(), contains('assets/icons/lucide-zap.svg'));
      expect(svgAssets(), contains('assets/icons/lucide-arrow-down.svg'));

      await _pump(
        tester,
        const TurnFooter(
          worked: Duration(seconds: 18),
          usage: TurnUsage(outputTokens: 84, tokensPerSecond: 5.4),
        ),
      );
      expect(svgAssets(), isNot(contains('assets/icons/lucide-clock.svg')));
      expect(svgAssets(), contains('assets/icons/lucide-zap.svg'));
    },
  );

  testWidgets(
    'TurnFooter prefers UsageCost and hides CLI \$0.00 when unpriced',
    (tester) async {
      final priced = UsageCost()..add('CNY', 1.25);
      await _pump(
        tester,
        TurnFooter(
          worked: const Duration(seconds: 5),
          usage: const TurnUsage(
            inputTokens: 1000,
            outputTokens: 200,
            costUsd: 0,
          ),
          cost: priced,
        ),
      );
      expect(find.text('¥1.25'), findsOneWidget);
      expect(find.text(r'$0.00'), findsNothing);

      final unpriced = UsageCost()..unpriced = 1;
      await _pump(
        tester,
        TurnFooter(
          worked: const Duration(seconds: 5),
          usage: const TurnUsage(
            inputTokens: 1000,
            outputTokens: 200,
            costUsd: 0,
          ),
          cost: unpriced,
        ),
      );
      expect(find.text(r'$0.00'), findsNothing);
      expect(find.text('1.20k tokens'), findsOneWidget);
    },
  );

  testWidgets('ChatHistoryView updates turn footer costs live as UsagePrices '
      'changes', (tester) async {
    final prevLedger = UsageLedger.current;
    final prevPrices = UsagePrices.current;
    final ledger = UsageLedger(MemoryUsageStorage());
    final prices = UsagePrices();
    UsageLedger.current = ledger;
    UsagePrices.current = prices;
    addTearDown(() {
      ledger.dispose();
      prices.dispose();
      UsageLedger.current = prevLedger;
      UsagePrices.current = prevPrices;
    });

    final cli = _TestCli();
    final descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) => ClaudeCodeKernel(
        MockKernels.claudeCode,
        context,
        start: (_) async => cli,
      ),
    );
    final session = ChatSession(
      kernel: descriptor,
      kernels: [descriptor],
      historyCount: 0,
    );
    addTearDown(session.dispose);

    await _pump(tester, ChatHistoryView(feed: session));
    await tester.pump();

    session.send(const ComposerMessage(text: 'hi'));
    await tester.pump();
    cli.push({
      'type': 'system',
      'subtype': 'init',
      'session_id': 'sess-live-price',
    });
    cli.push({
      'type': 'assistant',
      'parent_tool_use_id': null,
      'message': {
        'id': 'm1',
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': 'hello'},
        ],
      },
    });
    ledger.record(
      UsageCall(
        at: DateTime.now(),
        duration: const Duration(seconds: 1),
        status: 200,
        provider: 'provider-3',
        model: 'gemini-4-neon',
        session: 'sess-live-price',
        input: 100000,
        output: 10000,
      ),
    );
    cli.push({
      'type': 'result',
      'subtype': 'success',
      'is_error': false,
      'duration_ms': 1000,
      'total_cost_usd': 0,
      'usage': {'input_tokens': 100000, 'output_tokens': 10000},
    });
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();

    // Unpriced custom upstream: hides misleading $0.00.
    expect(find.text('hello'), findsOneWidget);
    expect(find.text(r'$0.00'), findsNothing);

    // Price added: footer updates immediately without reopening the chat.
    await prices.update({
      'provider-3/gemini-4-neon': const ModelPrice(input: 3, output: 15),
    });
    await tester.pump();
    expect(find.text(r'$0.450'), findsOneWidget);

    // Price changed again: footer updates immediately.
    await prices.update({
      'provider-3/gemini-4-neon': const ModelPrice(
        input: 10,
        output: 50,
        currency: 'CNY',
      ),
    });
    await tester.pump();
    expect(find.text('¥1.50'), findsOneWidget);
  });

  testWidgets(
    'live unprompted follow-up turn persists stats by reply uuid and gets its '
    'own TurnFooter with separate UsageLedger cost',
    (tester) async {
      final ledger = UsageLedger(MemoryUsageStorage());
      final prices = UsagePrices();
      final stats = _MemoryTurnStats();
      final previousLedger = UsageLedger.current;
      final previousPrices = UsagePrices.current;
      final previousStats = ClaudeCodeKernel.turnStats;
      UsageLedger.current = ledger;
      UsagePrices.current = prices;
      ClaudeCodeKernel.turnStats = stats;
      addTearDown(() {
        UsageLedger.current = previousLedger;
        UsagePrices.current = previousPrices;
        ClaudeCodeKernel.turnStats = previousStats;
        ledger.dispose();
        prices.dispose();
      });

      await prices.update({
        'provider-3/gemini-4-neon': const ModelPrice(input: 10, output: 50),
      });

      final cli = _TestCli();
      final descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => ClaudeCodeKernel(
          MockKernels.claudeCode,
          context,
          start: (_) async => cli,
        ),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);

      await _pump(
        tester,
        ChatHistoryView(feed: session, forkAfter: (index) => () {}),
      );
      await tester.pump();

      session.send(const ComposerMessage(text: 'start build'));
      await tester.pump();
      cli.push({
        'type': 'system',
        'subtype': 'init',
        'session_id': 'sess-unprompted',
      });
      final turn1CallAt = DateTime.now();
      cli.push({
        'type': 'assistant',
        'uuid': 'a-initial',
        'parent_tool_use_id': null,
        'message': {
          'id': 'm1',
          'role': 'assistant',
          'stop_reason': 'end_turn',
          'content': [
            {'type': 'text', 'text': 'Build started.'},
          ],
        },
      });
      ledger.record(
        UsageCall(
          at: turn1CallAt,
          duration: const Duration(seconds: 1),
          status: 200,
          provider: 'provider-3',
          model: 'gemini-4-neon',
          session: 'sess-unprompted',
          input: 100000, // $1.00
          output: 0,
        ),
      );
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': 2000,
        'total_cost_usd': 0,
        'usage': {'input_tokens': 100000, 'output_tokens': 100},
      });
      await tester.pump(const Duration(milliseconds: 50));

      // Background task completes and wakes the model in an unprompted turn.
      cli.push({
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
        'uuid': 'status-unprompted',
      });
      cli.push({
        'type': 'assistant',
        'uuid': 'a-follow-tool',
        'parent_tool_use_id': null,
        'message': {
          'id': 'm2',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'tu-links',
              'name': 'Bash',
              'input': {
                'command': 'echo links',
                'description': 'Get test build download links',
              },
            },
          ],
        },
      });
      cli.push({
        'type': 'user',
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'tu-links',
              'content': 'https://example.com/app.dmg',
            },
          ],
        },
      });
      // Record a UsageCall timestamped clearly after turn 1's window.
      final followUpAt = turn1CallAt.add(const Duration(seconds: 10));
      ledger.record(
        UsageCall(
          at: followUpAt.subtract(const Duration(seconds: 2)),
          duration: const Duration(seconds: 2),
          status: 200,
          provider: 'provider-3',
          model: 'gemini-4-neon',
          session: 'sess-unprompted',
          input: 20000, // $0.20
          output: 0,
        ),
      );
      cli.push({
        'type': 'assistant',
        'uuid': 'a-follow-reply',
        'timestamp': followUpAt.toUtc().toIso8601String(),
        'parent_tool_use_id': null,
        'message': {
          'id': 'm3',
          'role': 'assistant',
          'stop_reason': 'end_turn',
          'content': [
            {'type': 'text', 'text': 'Download links are ready.'},
          ],
        },
      });
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': 4000,
        'total_cost_usd': 0,
        'usage': {'input_tokens': 20000, 'output_tokens': 300},
      });
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();

      // TurnStats saved the unprompted turn under the reply message's uuid.
      final persisted = stats.records['sess-unprompted']?['a-follow-reply'];
      expect(persisted, isNotNull);
      expect(persisted!.worked, const Duration(seconds: 4));
      expect(persisted.usage?.totalTokens, 20300);

      // Both replies render full TurnFooters with independent stats and costs.
      expect(find.byType(TurnFooter), findsNWidgets(2));
      expect(find.byType(CopyButton), findsNWidgets(2));
      expect(
        find.byWidgetPredicate(
          (w) => w is IdeHover && w.message == 'Fork from here',
        ),
        findsNWidgets(2),
      );
      expect(find.text('2s'), findsOneWidget);
      expect(find.text('4s'), findsOneWidget);
      expect(find.text(r'$1.00'), findsOneWidget);
      expect(find.text(r'$0.200'), findsOneWidget);
    },
  );

  testWidgets(
    'live task_notification continuation folds intermediate work and renders '
    'a single TurnFooter with combined stats',
    (tester) async {
      final ledger = UsageLedger(MemoryUsageStorage());
      final prices = UsagePrices();
      final stats = _MemoryTurnStats();
      final previousLedger = UsageLedger.current;
      final previousPrices = UsagePrices.current;
      final previousStats = ClaudeCodeKernel.turnStats;
      UsageLedger.current = ledger;
      UsagePrices.current = prices;
      ClaudeCodeKernel.turnStats = stats;
      addTearDown(() {
        UsageLedger.current = previousLedger;
        UsagePrices.current = previousPrices;
        ClaudeCodeKernel.turnStats = previousStats;
        ledger.dispose();
        prices.dispose();
      });

      await prices.update({
        'provider-3/gemini-4-neon': const ModelPrice(input: 10, output: 50),
      });

      final cli = _TestCli();
      final descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => ClaudeCodeKernel(
          MockKernels.claudeCode,
          context,
          start: (_) async => cli,
        ),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);

      await _pump(
        tester,
        ChatHistoryView(feed: session, forkAfter: (index) => () {}),
      );
      await tester.pump();

      session.send(const ComposerMessage(text: 'fix and verify'));
      await tester.pump();
      cli.push({
        'type': 'system',
        'subtype': 'init',
        'session_id': 'sess-task-cont',
      });
      final turn1CallAt = DateTime.now();
      cli.push({
        'type': 'assistant',
        'uuid': 'a-tool-1',
        'parent_tool_use_id': null,
        'message': {
          'id': 'm0',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'tu-bg',
              'name': 'Bash',
              'input': {'command': 'npm test', 'description': 'Run tests'},
            },
          ],
        },
      });
      cli.push({
        'type': 'user',
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'tu-bg',
              'content': 'running in background',
            },
          ],
        },
      });
      cli.push({
        'type': 'assistant',
        'uuid': 'a-wait-1',
        'parent_tool_use_id': null,
        'message': {
          'id': 'm1',
          'role': 'assistant',
          'stop_reason': 'end_turn',
          'content': [
            {'type': 'text', 'text': 'Waiting for background tests.'},
          ],
        },
      });
      ledger.record(
        UsageCall(
          at: turn1CallAt,
          duration: const Duration(seconds: 1),
          status: 200,
          provider: 'provider-3',
          model: 'gemini-4-neon',
          session: 'sess-task-cont',
          input: 100000, // $1.00
          output: 0,
        ),
      );
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': 2000,
        'total_cost_usd': 0,
        'usage': {'input_tokens': 100000, 'output_tokens': 100},
      });
      await tester.pump(const Duration(milliseconds: 50));

      // Background task finishes via task_notification and wakes the model.
      cli.push({
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': 'bg1',
        'status': 'completed',
      });
      cli.push({
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
        'uuid': 'status-task-cont',
      });
      cli.push({
        'type': 'assistant',
        'uuid': 'a-tool-2',
        'parent_tool_use_id': null,
        'message': {
          'id': 'm2',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'tu-check',
              'name': 'Bash',
              'input': {'command': 'echo ok', 'description': 'Final check'},
            },
          ],
        },
      });
      cli.push({
        'type': 'user',
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'tu-check', 'content': 'ok'},
          ],
        },
      });
      final followUpAt = turn1CallAt.add(const Duration(seconds: 10));
      ledger.record(
        UsageCall(
          at: followUpAt.subtract(const Duration(seconds: 2)),
          duration: const Duration(seconds: 2),
          status: 200,
          provider: 'provider-3',
          model: 'gemini-4-neon',
          session: 'sess-task-cont',
          input: 20000, // $0.20
          output: 0,
        ),
      );
      cli.push({
        'type': 'assistant',
        'uuid': 'a-final',
        'timestamp': followUpAt.toUtc().toIso8601String(),
        'parent_tool_use_id': null,
        'message': {
          'id': 'm3',
          'role': 'assistant',
          'stop_reason': 'end_turn',
          'content': [
            {'type': 'text', 'text': 'All checks passed.'},
          ],
        },
      });
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': 4000,
        'total_cost_usd': 0,
        'usage': {'input_tokens': 20000, 'output_tokens': 300},
      });
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();

      // Combined duration and usage persisted under the prompt's turn id.
      final prompt = session.itemAt(0) as UserMessageItem;
      expect(prompt.worked, const Duration(seconds: 6));
      expect(prompt.usage?.totalTokens, 120400);

      // Intermediate waiting text is folded; only the final reply and one
      // TurnFooter remain visible.
      expect(find.text('Waiting for background tests.'), findsNothing);
      expect(find.text('All checks passed.'), findsOneWidget);
      expect(find.byType(TurnFooter), findsOneWidget);
      expect(find.byType(CopyButton), findsOneWidget);
      expect(find.text(r'$1.20'), findsOneWidget);
    },
  );

  testWidgets(
    'live TurnFooter shows ~estimated tok/s when exact speed is not sampled yet',
    (tester) async {
      await _pump(
        tester,
        TurnFooter(
          live: const TurnOutput(tokens: 70, estimatedTokensPerSecond: 68.4),
          since: DateTime.now().subtract(const Duration(seconds: 22)),
        ),
      );
      expect(find.byType(RollingText), findsNWidgets(3));
      expect(
        find.byWidgetPredicate(
          (w) => w is RollingText && w.text == '~68.4 tok/s',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'TurnFooter uses same-source ledgerUsage tokens, cost, unpriced marker, and worker breakdown tooltip',
    (tester) async {
      final summary = TurnUsageSummary()
        ..add(
          UsageCall(
            at: DateTime(2026, 12, 25, 20, 0),
            duration: const Duration(seconds: 1),
            status: 200,
            provider: 'claude-code',
            model: 'claude-sonnet-4-6',
            session: 'coord-1',
            input: 1000,
            output: 200,
          ),
          const ModelPrice(input: 1000, output: 1000),
        )
        ..add(
          UsageCall(
            at: DateTime(2026, 12, 25, 20, 1),
            duration: const Duration(seconds: 1),
            status: 200,
            provider: 'codex',
            model: 'gpt-5.4-codex',
            session: 'worker-1',
            parentSessionId: 'coord-1',
            workerId: 'worker-1',
            workerName: '后端',
            input: 3000,
            output: 800,
          ),
          null,
        );
      await _pump(
        tester,
        TurnFooter(
          worked: const Duration(seconds: 10),
          // Deliberately stale coordinator-only TurnUsage tokens.
          usage: const TurnUsage(
            inputTokens: 100,
            outputTokens: 50,
            tokensPerSecond: 42.5,
          ),
          ledgerUsage: summary,
        ),
      );
      expect(find.text('5.00k tokens'), findsOneWidget);
      expect(find.text(r'$1.20 (+1)'), findsOneWidget);
      expect(find.text('42.50 tok/s'), findsOneWidget);
    },
  );

  testWidgets(
    'ChatHistoryView reloads session usage even when settingsVersion changes in the same notification',
    (tester) async {
      final prevLedger = UsageLedger.current;
      final prevPrices = UsagePrices.current;
      final ledger = UsageLedger(MemoryUsageStorage());
      final prices = UsagePrices({
        'claude-code/claude-sonnet-4-6': const ModelPrice(
          input: 1000,
          output: 1000,
        ),
      });
      UsageLedger.current = ledger;
      UsagePrices.current = prices;
      addTearDown(() {
        ledger.dispose();
        prices.dispose();
        UsageLedger.current = prevLedger;
        UsagePrices.current = prevPrices;
      });

      final cli = _TestCli();
      final descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => ClaudeCodeKernel(
          MockKernels.claudeCode,
          context,
          start: (_) async => cli,
        ),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);

      await _pump(tester, ChatHistoryView(feed: session));
      await tester.pump();

      session.send(const ComposerMessage(text: 'hi'));
      await tester.pump();
      cli.push({
        'type': 'system',
        'subtype': 'init',
        'session_id': 'sess-dual-bump',
      });
      cli.push({
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': 'm1',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Hello.'},
          ],
        },
      });
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'duration_ms': 1000,
        'total_cost_usd': 0,
        'usage': {'input_tokens': 1000, 'output_tokens': 0},
      });
      await tester.pump();

      // Advance both settingsVersion and sessionVersion before the 250ms
      // notify timer fires so both change in the exact same notification.
      final prompt = session.itemAt(0) as UserMessageItem;
      ledger.record(
        UsageCall(
          at: prompt.sentAt!.add(const Duration(milliseconds: 100)),
          duration: const Duration(milliseconds: 200),
          status: 200,
          provider: 'claude-code',
          model: 'claude-sonnet-4-6',
          session: 'sess-dual-bump',
          input: 1000,
          output: 0,
        ),
      );
      await ledger.save(UsageLedger.auxiliaryKey, true);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();

      expect(find.text(r'$1.00'), findsOneWidget);
    },
  );
}

class _MemoryTurnStats implements TurnStats {
  final Map<String, Map<String, TurnRecord>> records = {};

  @override
  void write(String sessionId, String turnId, TurnRecord record) {
    (records[sessionId] ??= {})[turnId] = record;
  }

  @override
  Future<Map<String, TurnRecord>> read(String sessionId) async =>
      records[sessionId] ?? const {};
}

class _TestCli implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final Completer<void> _exited = Completer<void>();

  void push(Map<String, Object?> message) => _out.add(message);

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  void write(Map<String, Object?> message) {
    if (message['type'] == 'control_request') {
      _out.add({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': message['request_id'],
          'response': const <String, Object?>{},
        },
      });
    }
  }

  @override
  void close() {
    if (!_exited.isCompleted) _exited.complete();
    _out.close();
  }

  @override
  Future<void> get exited => _exited.future;
}
