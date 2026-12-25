import 'dart:convert';
import 'dart:io';

import 'package:baocode/settings/user_settings.dart';
import 'package:baocode/usage/usage_capture.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_prices.dart';
import 'package:baocode/usage/usage_query.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:baocode/usage/usage_storage_io.dart';
import 'package:baocode/usage/usage_tools.dart';
import 'package:baocode/usage/usage_trace.dart';
import 'package:flutter_test/flutter_test.dart';

UsageCall _call(
  DateTime at, {
  String provider = 'gw',
  String model = 'gpt-5',
  String? session = 's1',
  UsageClass kind = UsageClass.main,
  String? agent,
  int input = 100,
  int output = 10,
  int cacheRead = 0,
  int cacheWrite = 0,
  int status = 200,
  Map<String, int> results = const {},
  String? prompt,
}) => UsageCall(
  at: at,
  duration: const Duration(seconds: 2),
  firstToken: const Duration(milliseconds: 400),
  status: status,
  provider: provider,
  providerName: provider.toUpperCase(),
  model: model,
  session: session,
  requestClass: kind,
  agentId: agent,
  input: input,
  output: output,
  cacheRead: cacheRead,
  cacheWrite: cacheWrite,
  toolResults: results,
  toolCalls: results.map((key, _) => MapEntry(key, 1)),
  promptId: prompt,
  context: const UsageContext(system: 10, toolResult: 50),
);

void main() {
  test('a call reads back as it was kept, in brief without the details', () {
    final call = _call(
      DateTime(2026, 11, 1, 9),
      agent: 'a1',
      kind: UsageClass.subagent,
      results: {'Read': 300},
    );
    final back = UsageCall.decode(call.encode())!;
    expect(back.toJson(), call.toJson());
    expect(back.brief.context, isNull);
    expect(back.brief.toolResults, isEmpty);
    expect(UsageCall.decode('{"t":1'), isNull);
  });

  test('tool durations are read as Claude Code writes them', () {
    expect(parseToolDurations('Read=12;Bash=40;Read=8;bad;x=y'), {
      'Read': 20,
      'Bash': 40,
    });
    expect(parseToolDurations(null), isEmpty);
  });

  test('a request is told apart by its headers, else by what it is', () {
    final compaction = analyzeRequest({
      'messages': [
        {
          'role': 'user',
          'content': 'Your task is to create a detailed summary of the conversation so far.',
        },
      ],
      'tools': [{}],
    }, (_) => null);
    expect(compaction.requestClass, UsageClass.compaction);
    final aside = analyzeRequest({
      'messages': [
        {'role': 'user', 'content': 'Title this'},
      ],
    }, (_) => null);
    expect(aside.requestClass, UsageClass.auxiliary);
    final agent = analyzeRequest({
      'messages': [
        {'role': 'user', 'content': 'Look around'},
      ],
      'tools': [{}],
    }, (name) => name == UsageHeaders.agentId ? 'a9' : null);
    expect(agent.requestClass, UsageClass.subagent);
    expect(agent.task, 'Look around');
  });

  test('a context is told apart: CLAUDE.md, the skills, MCP servers and '
      'each tool', () {
    final info = analyzeRequest({
      'system': [
        {'type': 'text', 'text': 'You are Claude Code.'},
        {
          'type': 'text',
          'text':
              'Rules.\n\n# MCP Server Instructions\n\nThe following MCP '
              'servers have provided instructions:\n\n## claude.ai Docs\n'
              '${'Use the docs. ' * 40}\n\n## baocode\nDo not scrape.\n\n'
              '# Environment\nYou run on macOS.',
        },
      ],
      'tools': [
        {
          'name': 'Read',
          'description': 'Reads a file. ' * 20,
          'input_schema': {'type': 'object'},
        },
        {
          'name': 'mcp__claude_ai_Docs__batch',
          'description': 'Many docs at once. ' * 30,
          'input_schema': {'type': 'object'},
        },
      ],
      'messages': [
        {
          'role': 'user',
          'content': [
            {
              'type': 'text',
              'text':
                  '<system-reminder>\nAs you answer, use this context:\n'
                  '# claudeMd\nContents of /a/CLAUDE.md (project):\n\n'
                  '${'Run the tests. ' * 30}\n\nContents of /b/rules.md:\n\n'
                  'Speak Chinese.\n</system-reminder>',
            },
            {
              'type': 'text',
              'text':
                  '<system-reminder>\nThe following skills are available '
                  'for use with the Skill tool:\n\n- dataviz: Charts. '
                  '${'More. ' * 30}\n- plugin:deploy: Deploys.\n'
                  '</system-reminder>',
            },
            {
              'type': 'text',
              'text':
                  '<system-reminder>\nThe following deferred tools are now '
                  'available via ToolSearch:\nCronCreate\n'
                  'mcp__github__search\n</system-reminder>',
            },
            {'type': 'text', 'text': 'Make the chart stacked.'},
          ],
        },
        {
          'role': 'assistant',
          'content': [
            {'type': 'tool_use', 'id': 't1', 'name': 'Read', 'input': {}},
          ],
        },
        {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': 't1', 'content': 'x' * 800},
          ],
        },
      ],
    }, (_) => null);
    final context = info.context!;
    final shape = context.detail!.shape!;
    expect(shape.memory.keys, ['/a/CLAUDE.md', '/b/rules.md']);
    expect(
      shape.memory['/a/CLAUDE.md'],
      greaterThan(shape.memory['/b/rules.md']!),
    );
    expect(shape.skills.keys, ['dataviz', 'plugin:deploy']);
    expect(shape.mcpNotes.keys, ['claude.ai Docs', 'baocode']);
    expect(shape.tools.keys, [
      'CronCreate',
      'mcp__github__search',
      'Read',
      'mcp__claude_ai_Docs__batch',
    ]);
    expect(UsageShape.mcpTool('mcp__claude_ai_Docs__batch'), (
      server: 'claude_ai_Docs',
      tool: 'batch',
    ));
    expect(context.memory, greaterThan(100));
    expect(context.skills, greaterThan(40));
    expect(
      context.mcp,
      greaterThan(shape.tools['mcp__claude_ai_Docs__batch']!),
    );
    // What was left of the user's own words, and the system's.
    expect(context.user, lessThan(20));
    expect(context.system, lessThan(40));
    expect(context.detail!.results, {'Read': 200});
    expect(context.detail!.uses.keys, ['Read']);
  });

  group('ledger', () {
    late DateTime now;
    late MemoryUsageStorage storage;
    late UsageLedger ledger;

    setUp(() {
      now = DateTime(2026, 11, 1, 15);
      storage = MemoryUsageStorage();
      ledger = UsageLedger(storage, clock: () => now);
      UsageLedger.titleOf = (session) => 'Title of $session';
      UsageLedger.projectOf = (_) => 'monad';
    });

    tearDown(() {
      UsageLedger.titleOf = null;
      UsageLedger.projectOf = null;
      ledger.dispose();
    });

    test('keeps calls by day, the session labeled once a day', () async {
      ledger
        ..record(_call(DateTime(2026, 10, 30, 10)))
        ..record(_call(DateTime(2026, 11, 1, 10)))
        ..record(_call(DateTime(2026, 11, 1, 11), session: 's2'))
        ..record(_call(DateTime(2026, 11, 1, 12)))
        ..flush();
      expect(storage.lines.keys, ['2026-10-30', '2026-11-01']);
      final today = await ledger.range(from: DateTime(2026, 11, 1));
      expect(today, hasLength(3));
      expect(today.first.sessionTitle, 'Title of s1');
      expect(today.last.sessionTitle, isNull);
      expect((await ledger.ofSession('s1')), hasLength(3));
      expect((await ledger.ofSession('s2')), hasLength(1));
      final space = await ledger.space();
      expect(space.days, 2);
      expect(space.oldest, '2026-10-30');
    });

    test('keeps the calls beside the conversation, shown only when asked '
        'for', () async {
      ledger
        ..record(_call(DateTime(2026, 11, 1, 10)))
        ..record(_call(DateTime(2026, 11, 1, 11), kind: UsageClass.auxiliary))
        ..flush();
      final calls = await ledger.ofSession('s1');
      expect(calls, hasLength(2));
      expect(ledger.showAuxiliary, isFalse);
      expect(ledger.shown(calls).map((call) => call.requestClass), [
        UsageClass.main,
      ]);
      await ledger.save(UsageLedger.auxiliaryKey, true);
      expect(ledger.shown(calls), hasLength(2));
    });

    test('labels a conversation once it is named, and again as renamed; '
        'its group by its last name', () async {
      String? title;
      UsageLedger.titleOf = (_) => title;
      ledger.record(_call(DateTime(2026, 11, 1, 10)));
      title = 'Fix the parser';
      ledger
        ..record(_call(DateTime(2026, 11, 1, 11)))
        ..record(_call(DateTime(2026, 11, 1, 12)));
      title = 'Parser rewrite';
      ledger
        ..record(_call(DateTime(2026, 11, 1, 13)))
        ..flush();
      final today = await ledger.range(from: DateTime(2026, 11, 1));
      expect(
        [for (final call in today) call.sessionTitle],
        [null, 'Fix the parser', null, 'Parser rewrite'],
      );
      final summary = UsageSummary.of(
        today,
        UsageFilter(from: DateTime(2026, 11, 1)),
        now: now,
      );
      expect(summary.bySession['s1']?.label, 'Parser rewrite');
    });

    test('keeps what stays of a context once a day, read back with each '
        'call', () async {
      final shape = UsageShape(
        tools: {'Read': 300, 'mcp__gh__search': 120},
        skills: {'dataviz': 80},
      );
      UsageCall withShape(DateTime at) => UsageCall(
        at: at,
        duration: Duration.zero,
        status: 200,
        provider: 'gw',
        model: 'm',
        session: 's1',
        input: 900,
        context: UsageContext(
          tools: 300,
          mcp: 120,
          skills: 80,
          user: 400,
          detail: UsageContextDetail(shape: shape, results: {'Read': 50}),
        ),
      );
      ledger
        ..record(withShape(DateTime(2026, 11, 1, 9)))
        ..record(withShape(DateTime(2026, 11, 1, 10)))
        ..flush();
      final lines = storage.lines['2026-11-01']!;
      expect(lines, hasLength(3));
      expect(
        lines.where((line) => line.contains('"sh":"${shape.id}","td"')),
        hasLength(1),
      );
      // Read again, from the lines.
      final again = UsageLedger(storage, clock: () => now);
      addTearDown(again.dispose);
      final calls = await again.range();
      expect(calls, hasLength(2));
      for (final call in calls) {
        expect(call.context!.detail!.shape!.tools, shape.tools);
        expect(call.context!.detail!.shape!.skills, shape.skills);
        expect(call.context!.detail!.results, {'Read': 50});
      }
      // Its calls gone, the shape goes with them.
      await again.clear(UsageClearSpec(session: 's1'));
      expect(storage.lines, isEmpty);
    });

    test('keeps a trace apart from its call, and deletes it with it', () async {
      final trace = UsageTrace('tr1', at: now)
        ..asked(
          method: 'POST',
          url: '/p/gw/v1/messages',
          headers: {'authorization': 'Bearer ••••'},
          body: '{"model":"m"}',
        );
      UsageCall traced(String session, String? id) => UsageCall(
        at: now,
        duration: Duration.zero,
        status: 200,
        provider: 'gw',
        model: 'm',
        session: session,
        traceId: id,
      );
      ledger
        ..record(traced('s1', 'tr1'), trace: trace)
        ..record(traced('s2', null))
        ..flush();
      final call = (await ledger.ofSession('s1')).single;
      expect(call.traceId, 'tr1');
      final back = await ledger.traceOf(call);
      expect(back!.request!.body, '{"model":"m"}');
      expect((await ledger.space()).traces, 1);
      await ledger.clear(const UsageClearSpec(session: 's1'));
      expect(storage.traces['2026-11-01'], isEmpty);
      expect(await ledger.traceOf(call), isNull);
      // The traces alone.
      ledger
        ..record(traced('s3', 'tr1'), trace: trace)
        ..flush();
      await ledger.clearTraces();
      expect((await ledger.space()).traces, 0);
      expect(await ledger.ofSession('s3'), hasLength(1));
    });

    test('keeps only the brief of a call without details, nothing when '
        'off', () async {
      ledger.detailed = false;
      ledger.record(_call(now, results: {'Read': 1}));
      ledger.enabled = false;
      ledger.record(_call(now));
      ledger.flush();
      final calls = await ledger.range();
      expect(calls, hasLength(1));
      expect(calls.single.context, isNull);
      expect(calls.single.toolResults, isEmpty);
    });

    test('clears by time, upstream and conversation', () async {
      for (var day = 1; day <= 5; day++) {
        ledger.record(_call(DateTime(2026, 10, 26 + day, 9)));
        ledger.record(_call(DateTime(2026, 10, 26 + day, 10), provider: 'b'));
      }
      expect(ledger.hasCalls('s9'), isFalse);
      ledger.record(_call(now, session: 's9'));
      ledger.flush();
      // Whether a conversation has any: its usage page offered.
      expect(ledger.hasCalls('s9'), isTrue);
      await ledger.clear(UsageClearSpec(until: DateTime(2026, 10, 29)));
      expect(await storage.days(), [
        '2026-10-29',
        '2026-10-30',
        '2026-10-31',
        '2026-11-01',
      ]);
      await ledger.clear(const UsageClearSpec(providers: {'b'}));
      final left = await ledger.range();
      expect(left.every((call) => call.provider == 'gw'), isTrue);
      expect(left, hasLength(4));
      await ledger.clear(const UsageClearSpec(session: 's9'));
      expect(await ledger.ofSession('s9'), isEmpty);
      expect(ledger.hasCalls('s9'), isFalse);
      expect(ledger.hasCalls('s1'), isTrue);
      await ledger.clear(const UsageClearSpec());
      expect(await ledger.range(), isEmpty);
      expect(ledger.hasCalls('s1'), isFalse);
    });

    test('deletes what is kept longer than the retention', () async {
      ledger
        ..record(_call(DateTime(2026, 9, 1)))
        ..record(_call(DateTime(2026, 10, 20)))
        ..record(_call(now))
        ..flush();
      ledger.retentionDays = 30;
      await ledger.prune();
      expect(await storage.days(), ['2026-10-20', '2026-11-01']);
      ledger.retentionDays = 0;
      await ledger.prune();
      expect(await storage.days(), hasLength(2));
    });
  });

  test('a summary counts by bucket, model, kind, agent, tool and turn', () {
    final start = DateTime(2026, 11, 1, 10);
    final calls = [
      _call(start, cacheRead: 900, results: {'Read': 200}, prompt: 'p1'),
      _call(
        start.add(const Duration(minutes: 30)),
        kind: UsageClass.subagent,
        agent: 'a1',
        model: 'glm',
        results: {'Grep': 50},
        prompt: 'p1',
      ),
      _call(start.add(const Duration(hours: 2)), status: 500, prompt: 'p2'),
      _call(start.add(const Duration(hours: 3)), provider: 'other'),
    ];
    final summary = UsageSummary.of(
      calls,
      UsageFilter(
        from: start,
        until: start.add(const Duration(hours: 4)),
        providers: const {'gw'},
      ),
    );
    expect(summary.step, UsageStep.hour);
    expect(summary.buckets, hasLength(4));
    expect(summary.buckets[0].totals.calls, 2);
    expect(summary.buckets[3].totals.calls, 0);
    expect(summary.totals.calls, 3);
    expect(summary.totals.failed, 1);
    expect(summary.totals.cacheRead, 900);
    // (gw, glm) never reported cache counts, so its 100 prompt tokens stay out
    // of the hit-rate denominator while (gw, gpt-5)'s 1000 + 100 stay in.
    expect(summary.totals.cacheHitRate, closeTo(900 / 1100, 1e-9));
    expect(summary.byModel['glm']!.totals.cacheHitRate, isNull);
    expect(
      summary.byModel['gpt-5']!.totals.cacheHitRate,
      closeTo(900 / 1100, 1e-9),
    );
    expect(summary.byModel.keys, unorderedEquals(['gpt-5', 'glm']));
    expect(summary.byClass[UsageClass.subagent]!.calls, 1);
    expect(summary.byAgent.keys, unorderedEquals(['', 'a1']));
    expect(summary.byTool['Read']!.resultTokens, 200);
    expect(summary.byTool['Grep']!.calls, 1);
    expect(summary.byPrompt['p1']!.totals.calls, 2);
    // The filters' choices: every upstream of the time, not just those
    // picked.
    expect(summary.providers.keys, unorderedEquals(['gw', 'other']));
    expect(summary.context, hasLength(2));
  });

  test('the files keep a day a file, read off the UI isolate', () async {
    final folder = await Directory.systemTemp.createTemp('usage');
    addTearDown(() => folder.delete(recursive: true));
    final files = UsageFiles(folder.path);
    final ledger = UsageLedger(files);
    addTearDown(ledger.dispose);
    ledger
      ..record(_call(DateTime(2026, 10, 31, 9)))
      ..record(_call(DateTime(2026, 11, 1, 9), session: 's2'))
      ..flush();
    expect(File('${folder.path}/2026-10-31.jsonl').existsSync(), isTrue);
    expect(File('${folder.path}/index.json').existsSync(), isTrue);
    // Another run: read back from the files, the index too.
    final again = UsageLedger(UsageFiles(folder.path));
    addTearDown(again.dispose);
    expect(await again.range(), hasLength(2));
    expect(await again.ofSession('s2'), hasLength(1));
    await again.clear(const UsageClearSpec(session: 's2'));
    expect(File('${folder.path}/2026-11-01.jsonl').existsSync(), isFalse);
    expect((await again.space()).days, 1);
  });

  test('the files keep a trace squeezed, a file each', () async {
    final folder = await Directory.systemTemp.createTemp('usage');
    addTearDown(() => folder.delete(recursive: true));
    final files = UsageFiles(folder.path);
    files.writeTrace('2026-11-01', 'abc', {
      'id': 'abc',
      't': 0,
      'request': {'body': 'x' * 10000},
    });
    // Written off the UI isolate.
    final file = File('${folder.path}/traces/2026-11-01/abc.json.gz');
    for (var i = 0; i < 50 && !file.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(file.lengthSync(), lessThan(1000));
    final trace = await files.readTrace('2026-11-01', 'abc');
    expect(trace!.request!.body, hasLength(10000));
    expect((await files.traceSizes())['2026-11-01']!.count, 1);
    await files.deleteTraces('2026-11-01', {'abc'});
    expect(file.existsSync(), isFalse);
  });

  test('a header\'s secret is kept by its ends only', () {
    expect(
      UsageTraceMessage.redact('authorization', 'Bearer sk-abcdefghijklmnop'),
      'Bearer sk-a••••mnop',
    );
    expect(UsageTraceMessage.redact('x-api-key', 'short'), '••••');
    expect(
      UsageTraceMessage.redact('content-type', 'text/plain'),
      'text/plain',
    );
  });

  test('turnCostsOf attributes calls to turns, handles queued prompts and '
      'prices dynamically', () {
    final t0 = DateTime(2026, 11, 21, 10, 0, 0);
    final calls = [
      // Earlier than the first visible turn: ignored.
      _call(
        t0.subtract(const Duration(seconds: 5)),
        provider: 'p3',
        model: 'gemini-4-neon',
        input: 100000,
        output: 10000,
      ),
      // Turn 0: two calls, second arrives while Turn 1 was already queued.
      _call(
        t0.add(const Duration(seconds: 1)),
        provider: 'p3',
        model: 'gemini-4-neon',
        input: 1000000,
        output: 0,
      ),
      _call(
        t0.add(const Duration(seconds: 40)),
        provider: 'p3',
        model: 'gemini-4-neon',
        input: 0,
        output: 100000,
      ),
      // Turn 1 (queued at +30s, starts at +60s when Turn 0 ends).
      _call(
        t0.add(const Duration(seconds: 65)),
        provider: 'p3',
        model: 'gemini-4-neon',
        input: 500000,
        output: 0,
      ),
      // Turn 2: unpriced model.
      _call(
        t0.add(const Duration(minutes: 2, seconds: 2)),
        provider: 'p3',
        model: 'unknown-model',
        input: 10000,
        output: 1000,
      ),
    ];
    final turns = <TurnSpan>[
      (sentAt: t0, worked: const Duration(seconds: 60)),
      (
        sentAt: t0.add(const Duration(seconds: 30)),
        worked: const Duration(seconds: 10),
      ),
      (
        sentAt: t0.add(const Duration(minutes: 2)),
        worked: const Duration(seconds: 5),
      ),
      (sentAt: null, worked: const Duration(seconds: 5)),
    ];
    final prices = UsagePrices({
      'p3/gemini-4-neon': const ModelPrice(input: 3, output: 15),
    });

    final costs = turnCostsOf(calls, turns, prices: prices);
    expect(costs[0]?.text, r'$4.50');
    expect(costs[1]?.text, r'$1.50');
    expect(costs[2]?.isEmpty, isTrue);
    expect(costs[2]?.unpriced, 1);
    expect(costs[3], isNull);

    // Updating prices recomputes immediately.
    prices.update({
      'p3/gemini-4-neon': const ModelPrice(
        input: 20,
        output: 100,
        currency: 'CNY',
      ),
    });
    final updated = turnCostsOf(calls, turns, prices: prices);
    expect(updated[0]?.text, '¥30.00');
    expect(updated[1]?.text, '¥10.00');
  });

  test('sessionVersion only advances for that session and caches today reads', () async {
    final now = DateTime(2026, 11, 21, 10);
    var reads = 0;
    final storage = _CountingStorage(() => reads++);
    final ledger = UsageLedger(storage, clock: () => now);
    addTearDown(ledger.dispose);

    final v1Before = ledger.sessionVersion('s1');
    final v2Before = ledger.sessionVersion('s2');
    ledger.record(_call(now, session: 's1'));
    expect(ledger.sessionVersion('s1'), greaterThan(v1Before));
    expect(ledger.sessionVersion('s2'), v2Before);

    expect(await ledger.ofSession('s1'), hasLength(1));
    expect(reads, 1);
    // Recording another call today serves from memory without re-reading disk.
    ledger.record(_call(now.add(const Duration(seconds: 10)), session: 's1'));
    expect(await ledger.ofSession('s1'), hasLength(2));
    expect(reads, 1);

    await ledger.clear(const UsageClearSpec(session: 's1'));
    expect(await ledger.ofSession('s1'), isEmpty);
  });

  group('cache hit rate excludes upstreams/models that never report cache', () {
    test(
      'all-unknown calls report null hit rate and omit it in reportOf',
      () async {
        final now = DateTime(2026, 11, 20, 10);
        final calls = [
          _call(now, provider: 'trae', model: 'deepseek', input: 20000),
          _call(
            now.add(const Duration(minutes: 1)),
            provider: 'trae',
            model: 'deepseek',
            input: 25000,
          ),
        ];
        final summary = UsageSummary.of(calls, const UsageFilter(), now: now);
        expect(summary.totals.prompt, 45000);
        expect(summary.totals.cachePrompt, 0);
        expect(summary.totals.cacheHitRate, isNull);
        expect(summary.reportsCache(calls.first), isFalse);
        expect(summary.cacheHitRateOf(calls.first), isNull);

        final ledger = UsageLedger(MemoryUsageStorage(), clock: () => now);
        addTearDown(ledger.dispose);
        for (final c in calls) {
          ledger.record(c);
        }
        final report = await UsageTools.reportOf(
          const {'session': 'all', 'days': 7},
          current: null,
          ledger: ledger,
          prices: UsagePrices(const {}),
          now: now.add(const Duration(minutes: 5)),
        );
        final totals = report['totals']! as Map<String, Object?>;
        expect(totals.containsKey('cacheHitRate'), isFalse);
      },
    );

    test('mixed known and unknown upstreams/models keep unknown out of denominator', () {
      final now = DateTime(2026, 11, 20, 10);
      final unknownCall = _call(
        now,
        provider: 'magpie',
        model: 'deepseek-v4.1-flash-max',
        input: 50000000,
      );
      final knownHit = _call(
        now.add(const Duration(minutes: 1)),
        provider: 'magpie',
        model: 'claude-sonnet',
        input: 2000,
        cacheRead: 8000,
      );
      final knownMiss = _call(
        now.add(const Duration(minutes: 2)),
        provider: 'magpie',
        model: 'claude-sonnet',
        input: 1000,
      );
      final coldWrite = _call(
        now.add(const Duration(minutes: 3)),
        provider: 'anthropic',
        model: 'claude-opus',
        input: 100,
        cacheWrite: 900,
      );
      final calls = [unknownCall, knownHit, knownMiss, coldWrite];
      final summary = UsageSummary.of(calls, const UsageFilter(), now: now);

      // Total prompt includes everything; cache denominator excludes unknownCall.
      expect(summary.totals.prompt, 50000000 + 10000 + 1000 + 1000);
      expect(summary.totals.cachePrompt, 10000 + 1000 + 1000);
      expect(summary.totals.cacheHitRate, closeTo(8000 / 12000, 1e-9));

      // Per-model breakdown separates known and unknown on the same gateway.
      expect(
        summary.byModel['deepseek-v4.1-flash-max']!.totals.cacheHitRate,
        isNull,
      );
      expect(
        summary.byModel['claude-sonnet']!.totals.cacheHitRate,
        closeTo(8000 / 11000, 1e-9),
      );
      // Cold cache write reports 0.0 (known miss), not null.
      expect(summary.byModel['claude-opus']!.totals.cacheHitRate, 0.0);

      // Single-call helpers reflect whether each call's (provider, model) reports cache.
      expect(summary.cacheHitRateOf(unknownCall), isNull);
      expect(summary.cacheHitRateOf(knownHit), closeTo(0.8, 1e-9));
      expect(summary.cacheHitRateOf(knownMiss), 0.0);
      expect(summary.cacheHitRateOf(coldWrite), 0.0);

      // Narrowing filter to just the miss still knows (magpie, claude-sonnet)
      // reports cache because all calls include knownHit.
      final filtered = UsageSummary.of(
        calls,
        UsageFilter(
          from: now.add(const Duration(minutes: 2)),
          until: now.add(const Duration(minutes: 3)),
        ),
        now: now,
      );
      expect(filtered.totals.calls, 1);
      expect(filtered.totals.cacheHitRate, 0.0);
    });
  });

  group('UsageFiles per-session shards, binary cost cache, and turnCostsOf', () {
    test(
      'lazily backfills legacy day files into per-session shards and preserves '
      'exact turnCostsOf parity and context shapes across cold restarts',
      () async {
        final folder = await Directory.systemTemp.createTemp('usage_shards');
        addTearDown(() => folder.delete(recursive: true));

        final shape = UsageShape(
          tools: {'Read': 300, 'mcp__gh__search': 120},
          skills: {'dataviz': 80},
        );
        final day1 = DateTime(2026, 10, 30, 10, 0, 0);
        final day2 = DateTime(2026, 10, 31, 11, 0, 0);

        // Write legacy day files + index.json directly WITHOUT any `sessions/` dir.
        final s1Calls = [
          UsageCall(
            at: day1.add(const Duration(seconds: 2)),
            duration: const Duration(milliseconds: 800),
            status: 200,
            provider: 'gw',
            model: 'claude-sonnet-4-6',
            fast: true,
            serviceTier: 'priority',
            geo: 'us',
            serverTools: const {'web_search': 2},
            session: 's1',
            input: 100000,
            output: 20000,
            cacheRead: 50000,
            cacheWrite: 10000,
            cacheWriteLong: 5000,
            context: UsageContext(
              tools: 300,
              mcp: 120,
              skills: 80,
              user: 400,
              detail: UsageContextDetail(shape: shape, results: {'Read': 50}),
            ),
          ),
          // Failed zero-token 499 error call (common in bursts).
          UsageCall(
            at: day1.add(const Duration(seconds: 5)),
            duration: const Duration(milliseconds: 50),
            status: UsageCall.cancelledStatus,
            provider: 'gw',
            model: 'claude-sonnet-4-6',
            session: 's1',
            error: 'cancelled',
          ),
          // Explicit upstream costUsd on day 2.
          UsageCall(
            at: day2.add(const Duration(seconds: 3)),
            duration: const Duration(milliseconds: 400),
            status: 200,
            provider: 'agy',
            model: 'gemini-4-neon',
            session: 's1',
            input: 1000,
            output: 500,
            costUsd: 0.1234,
          ),
        ];
        final otherCalls = [
          for (var i = 0; i < 40; i++)
            _call(day1.add(Duration(minutes: i)), session: 's-other'),
        ];

        File('${folder.path}/2026-10-30.jsonl').writeAsStringSync(
          '${[shape.encode(), s1Calls[0].encode(), s1Calls[1].encode(), ...otherCalls.map((c) => c.encode())].join('\n')}\n',
        );
        File('${folder.path}/2026-10-31.jsonl')
            .writeAsStringSync('${s1Calls[2].encode()}\n');
        File('${folder.path}/index.json').writeAsStringSync(
          jsonEncode({
            'v': 1,
            's': {
              's1': ['2026-10-30', '2026-10-31'],
              's-other': ['2026-10-30'],
            },
          }),
        );

        final files = UsageFiles(folder.path);
        final ledger = UsageLedger(files, clock: () => DateTime(2026, 11, 1));
        addTearDown(ledger.dispose);

        // Cold cost-only read materializes `.meta`, `.jsonl`, `.cost`.
        final costCalls = await ledger.ofSessionCosts('s1');
        expect(costCalls, hasLength(3));
        expect(File(files.sessionMetaPath('s1')).existsSync(), isTrue);
        expect(File(files.sessionShardPath('s1')).existsSync(), isTrue);
        expect(File(files.sessionCostPath('s1')).existsSync(), isTrue);
        // Unrelated session was NOT materialized.
        expect(File(files.sessionMetaPath('s-other')).existsSync(), isFalse);

        // Cold restart: read from `.cost` and from `.jsonl` independently.
        final coldCostLedger = UsageLedger(
          UsageFiles(folder.path),
          clock: () => DateTime(2026, 11, 1),
        );
        addTearDown(coldCostLedger.dispose);
        final coldCosts = await coldCostLedger.ofSessionCosts('s1');

        final coldFullLedger = UsageLedger(
          UsageFiles(folder.path),
          clock: () => DateTime(2026, 11, 1),
        );
        addTearDown(coldFullLedger.dispose);
        final coldFull = await coldFullLedger.ofSession('s1');

        expect(coldFull, hasLength(3));
        expect(coldFull.first.context?.detail?.shape?.tools, shape.tools);
        expect(coldFull.first.context?.detail?.shape?.skills, shape.skills);
        expect(coldFull.first.context?.detail?.results, {'Read': 50});
        expect(coldCosts, hasLength(3));
        expect(coldCosts[0].fast, isTrue);
        expect(coldCosts[0].serviceTier, 'priority');
        expect(coldCosts[0].geo, 'us');
        expect(coldCosts[0].serverTools, {'web_search': 2});
        expect(coldCosts[0].cacheWriteLong, 5000);
        expect(coldCosts[2].costUsd, closeTo(0.1234, 1e-9));

        // turnCostsOf on binary `.cost` matches full `ofSession` identically.
        final prices = UsagePrices({
          'gw/claude-sonnet-4-6': const ModelPrice(
            input: 3,
            output: 15,
            cacheRead: 0.3,
            cacheWrite: 3.75,
            cacheWriteLong: 6,
            fast: 2,
            serviceTiers: {'priority': 1.5},
            geo: {'us': 1.1},
            tools: {'web_search': 0.01},
          ),
        });
        final turns = <TurnSpan>[
          (sentAt: day1, worked: const Duration(seconds: 30)),
          (sentAt: day2, worked: const Duration(seconds: 30)),
        ];
        final fromFull = turnCostsOf(coldFull, turns, prices: prices);
        final fromCosts = turnCostsOf(coldCosts, turns, prices: prices);
        expect(fromCosts.length, fromFull.length);
        for (var i = 0; i < fromFull.length; i++) {
          expect(fromCosts[i]?.text, fromFull[i]?.text);
          expect(fromCosts[i]?.byCurrency, fromFull[i]?.byCurrency);
          expect(fromCosts[i]?.unpriced, fromFull[i]?.unpriced);
        }
      },
    );

    test(
      'never creates a partial shard when recording on an unbackfilled legacy '
      'session, and preserves all history on subsequent read',
      () async {
        final folder = await Directory.systemTemp.createTemp('usage_legacy');
        addTearDown(() => folder.delete(recursive: true));

        final oldDay = DateTime(2026, 10, 29, 9);
        final today = DateTime(2026, 11, 1, 10);
        File('${folder.path}/2026-10-29.jsonl').writeAsStringSync(
          '${_call(oldDay, session: 's-legacy', input: 500).encode()}\n',
        );
        File('${folder.path}/index.json').writeAsStringSync(
          jsonEncode({
            'v': 1,
            's': {
              's-legacy': ['2026-10-29'],
            },
          }),
        );

        final files = UsageFiles(folder.path);
        final ledger = UsageLedger(files, clock: () => today);
        addTearDown(ledger.dispose);

        // Record today BEFORE any `ofSession` read has materialized the shard.
        ledger
          ..record(_call(today, session: 's-legacy', input: 700))
          ..flush();

        // Must NOT have created a partial shard missing 2026-10-29!
        expect(File(files.sessionMetaPath('s-legacy')).existsSync(), isFalse);

        // First read backfills BOTH 2026-10-29 and 2026-11-01 completely.
        final calls = await ledger.ofSession('s-legacy');
        expect(calls.map((c) => c.input).toList(), [500, 700]);
        expect(File(files.sessionMetaPath('s-legacy')).existsSync(), isTrue);

        // Cold restart still returns both calls from the materialized shard.
        final again = UsageLedger(UsageFiles(folder.path), clock: () => today);
        addTearDown(again.dispose);
        expect((await again.ofSessionCosts('s-legacy')).map((c) => c.input), [
          500,
          700,
        ]);
      },
    );

    test(
      'handles incremental appends, interleaved multi-session tail scans, '
      'shape backfill on tail scan, clear/prune invalidation, and corrupt '
      'shard recovery',
      () async {
        final folder = await Directory.systemTemp.createTemp('usage_interleave');
        addTearDown(() => folder.delete(recursive: true));
        final today = DateTime(2026, 11, 1, 10);
        final files = UsageFiles(folder.path);
        final ledger = UsageLedger(files, clock: () => today);
        addTearDown(ledger.dispose);

        final shape = UsageShape(tools: {'Bash': 250});
        UsageCall shaped(DateTime at, String session, int input) => UsageCall(
          at: at,
          duration: Duration.zero,
          status: 200,
          provider: 'gw',
          model: 'm',
          session: session,
          input: input,
          context: UsageContext(
            tools: 250,
            detail: UsageContextDetail(shape: shape),
          ),
        );

        // Seed and materialize shards for s1 and s2.
        ledger
          ..record(shaped(today, 's1', 100))
          ..record(shaped(today.add(const Duration(seconds: 1)), 's2', 200))
          ..flush();
        expect(await ledger.ofSession('s1'), hasLength(1));
        expect(await ledger.ofSession('s2'), hasLength(1));

        // Direct incremental append on s1 (day file offset matches s1 meta).
        ledger
          ..record(_call(today.add(const Duration(seconds: 2)), session: 's1', input: 101))
          ..flush();
        // Interleaved append on s2 (s1 grew day file first -> s2 skips direct
        // shard write; cold restart tail-scans only the delta bytes!).
        ledger
          ..record(
            shaped(today.add(const Duration(seconds: 3)), 's2', 201),
          )
          ..flush();

        // Verify cold restart reads exact counts & shapes for both sessions.
        final cold = UsageLedger(UsageFiles(folder.path), clock: () => today);
        addTearDown(cold.dispose);
        final s1Calls = await cold.ofSession('s1');
        final s2Calls = await cold.ofSession('s2');
        expect(s1Calls.map((c) => c.input).toList(), [100, 101]);
        expect(s2Calls.map((c) => c.input).toList(), [200, 201]);
        expect(s2Calls.last.context?.detail?.shape?.tools, shape.tools);

        // Corrupt s1's `.cost` file -> cold restart detects corruption and rebuilds.
        File(files.sessionCostPath('s1')).writeAsBytesSync([0x00, 0x01, 0x02]);
        final recovered = UsageLedger(
          UsageFiles(folder.path),
          clock: () => today,
        );
        addTearDown(recovered.dispose);
        expect(
          (await recovered.ofSessionCosts('s1')).map((c) => c.input).toList(),
          [100, 101],
        );

        // Clear s1 only: removes s1 shard, keeps s2 shard intact.
        await recovered.clear(const UsageClearSpec(session: 's1'));
        expect(File(files.sessionMetaPath('s1')).existsSync(), isFalse);
        expect(File(files.sessionCostPath('s1')).existsSync(), isFalse);
        expect(File(files.sessionMetaPath('s2')).existsSync(), isTrue);
        expect(await recovered.ofSessionCosts('s1'), isEmpty);
        expect(await recovered.ofSessionCosts('s2'), hasLength(2));

        // Clear by provider invalidates overlapping shards.
        await recovered.clear(const UsageClearSpec(providers: {'gw'}));
        expect(File(files.sessionMetaPath('s2')).existsSync(), isFalse);
        expect(await recovered.ofSessionCosts('s2'), isEmpty);
      },
    );

    test(
      'turnCostsOf handles unsorted input and dated price versions accurately',
      () {
        final t1 = DateTime(2026, 11, 1, 10, 0, 0);
        final t2 = DateTime(2026, 11, 10, 10, 0, 0);
        final prices = UsagePrices();
        prices
          ..put(
            'gw/m',
            ModelPrice(input: 1, output: 1, from: DateTime(2026, 11, 1)),
          )
          ..put(
            'gw/m',
            ModelPrice(input: 5, output: 5, from: DateTime(2026, 11, 5)),
          );
        expect(prices.isTimeInvariant('gw', 'm'), isFalse);

        // Deliberately unsorted calls across the price change boundary.
        final calls = [
          _call(
            t2.add(const Duration(seconds: 1)),
            provider: 'gw',
            model: 'm',
            input: 1000000,
            output: 0,
          ),
          _call(
            t1.add(const Duration(seconds: 1)),
            provider: 'gw',
            model: 'm',
            input: 1000000,
            output: 0,
          ),
        ];
        final turns = <TurnSpan>[
          (sentAt: t1, worked: const Duration(seconds: 10)),
          (sentAt: t2, worked: const Duration(seconds: 10)),
        ];
        final costs = turnCostsOf(calls, turns, prices: prices);
        expect(costs[0]?.text, r'$1.00');
        expect(costs[1]?.text, r'$5.00');
      },
    );

    test(
      'raw content capture defaults on, backfills previously disabled settings once, and respects later manual off',
      () async {
        final dir = Directory.systemTemp.createTempSync('usage-trace-default-');
        addTearDown(() => dir.deleteSync(recursive: true));

        final settingsFile = File('${dir.path}/settings.json')
          ..writeAsStringSync('{"usage.trace": false}\n');
        final storageFile = File('${dir.path}/storage.json')
          ..writeAsStringSync('{}\n');

        final settings = UserSettings(settingsFile.path);
        final storage = GlobalStorage(storageFile.path);
        addTearDown(() {
          settings.dispose();
          storage.dispose();
        });
        await settings.load();
        await storage.load();

        // Fresh ledger defaults trace to true.
        final now = DateTime(2026, 11, 1, 12);
        final migrated = UsageLedger(MemoryUsageStorage(), clock: () => now);
        addTearDown(migrated.dispose);
        expect(migrated.trace, isTrue);

        // Following pre-existing settings where usage.trace was false migrates
        // it to ON once and records the migration marker in global storage.
        migrated.follow(settings, storage: storage);
        expect(migrated.trace, isTrue);

        // Wait for async persistence of migration writes.
        for (var i = 0; i < 40; i++) {
          if (storage.get<bool>(UsageLedger.traceDefaultOnMigratedKey) == true &&
              settings[UsageLedger.traceKey] == null) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(settings[UsageLedger.traceKey], isNull);
        expect(
          storage.get<bool>(UsageLedger.traceDefaultOnMigratedKey),
          isTrue,
        );

        // Manually turning it off persists false and stays off across restarts.
        await migrated.save(UsageLedger.traceKey, false);
        expect(migrated.trace, isFalse);
        expect(settings[UsageLedger.traceKey], isFalse);

        final settings2 = UserSettings(settingsFile.path);
        final storage2 = GlobalStorage(storageFile.path);
        addTearDown(() {
          settings2.dispose();
          storage2.dispose();
        });
        await settings2.load();
        await storage2.load();

        final restarted = UsageLedger(MemoryUsageStorage(), clock: () => now);
        addTearDown(restarted.dispose);
        restarted.follow(settings2, storage: storage2);
        expect(restarted.trace, isFalse);

        // Manually turning it back on removes the explicit false override.
        await restarted.save(UsageLedger.traceKey, null);
        expect(restarted.trace, isTrue);
        expect(settings2[UsageLedger.traceKey], isNull);
      },
    );

    test(
      'previously unset usage.trace starts on, marks migration done, and stays off after manual disable',
      () async {
        final dir = Directory.systemTemp.createTempSync('usage-trace-unset-');
        addTearDown(() => dir.deleteSync(recursive: true));

        final settingsFile = File('${dir.path}/settings.json')
          ..writeAsStringSync('{}\n');
        final storageFile = File('${dir.path}/storage.json')
          ..writeAsStringSync('{}\n');

        final settings = UserSettings(settingsFile.path);
        final storage = GlobalStorage(storageFile.path);
        addTearDown(() {
          settings.dispose();
          storage.dispose();
        });
        await settings.load();
        await storage.load();

        final now = DateTime(2026, 11, 1, 12);
        final ledger = UsageLedger(MemoryUsageStorage(), clock: () => now);
        addTearDown(ledger.dispose);
        ledger.follow(settings, storage: storage);
        expect(ledger.trace, isTrue);

        for (var i = 0; i < 40; i++) {
          if (storage.get<bool>(UsageLedger.traceDefaultOnMigratedKey) == true) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(
          storage.get<bool>(UsageLedger.traceDefaultOnMigratedKey),
          isTrue,
        );

        await ledger.save(UsageLedger.traceKey, false);
        expect(ledger.trace, isFalse);

        final settings2 = UserSettings(settingsFile.path);
        final storage2 = GlobalStorage(storageFile.path);
        addTearDown(() {
          settings2.dispose();
          storage2.dispose();
        });
        await settings2.load();
        await storage2.load();

        final restarted = UsageLedger(MemoryUsageStorage(), clock: () => now);
        addTearDown(restarted.dispose);
        restarted.follow(settings2, storage: storage2);
        expect(restarted.trace, isFalse);
      },
    );
  });
}

class _CountingStorage extends MemoryUsageStorage {
  _CountingStorage(this.onRead);
  final void Function() onRead;

  @override
  Future<List<UsageCall>> read(List<String> days) {
    onRead();
    return super.read(days);
  }
}
