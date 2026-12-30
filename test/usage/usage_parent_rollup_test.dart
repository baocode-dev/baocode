import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/usage/agy_usage_meter.dart';
import 'package:baocode/usage/claude_usage_meter.dart';
import 'package:baocode/usage/usage_capture.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_prices.dart';
import 'package:baocode/usage/usage_query.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:baocode/usage/usage_storage_io.dart';
import 'package:baocode/usage/usage_tools.dart';
import 'package:flutter_test/flutter_test.dart';

UsageCall _makeCall(
  DateTime at, {
  required String session,
  String? parentSessionId,
  String? sessionTitle,
  String? project,
  int input = 100,
  int output = 50,
  double? costUsd,
}) => UsageCall(
  at: at,
  duration: const Duration(seconds: 1),
  status: 200,
  provider: 'anthropic',
  providerName: 'Anthropic',
  model: 'claude-sonnet-4-6',
  session: session,
  parentSessionId: parentSessionId,
  sessionTitle: sessionTitle,
  project: project,
  input: input,
  output: output,
  costUsd: costUsd,
);

void main() {
  tearDown(() {
    UsageLedger.clearParentSessions();
    UsageLedger.parentSessionOf = null;
    UsageLedger.childSessionsOf = null;
    UsageLedger.titleOf = null;
    UsageLedger.projectOf = null;
  });

  test('UsageCall preserves parentSessionId across JSON, brief, labeled, and '
      'withQuota', () {
    final call = _makeCall(
      DateTime(2026, 12, 25, 10, 0),
      session: 'worker-1',
      parentSessionId: 'coord-1',
      costUsd: 0.12,
    );
    final decoded = UsageCall.decode(call.encode())!;
    expect(decoded.parentSessionId, 'coord-1');
    expect(decoded.toJson()['psid'], 'coord-1');
    expect(decoded.brief.parentSessionId, 'coord-1');
    expect(decoded.labeled(sessionTitle: '后端').parentSessionId, 'coord-1');
    expect(
      decoded.labeled(parentSessionId: 'coord-2').parentSessionId,
      'coord-2',
    );
    expect(
      decoded.withQuota(const {'five_hour': 0.2}, const {}).parentSessionId,
      'coord-1',
    );
  });

  test('UsageMeter propagates parentSessionId into finished UsageCall', () {
    final meter = UsageMeter(
      provider: 'anthropic',
      model: 'claude-sonnet-4-6',
      session: 'worker-2',
      parentSessionId: 'coord-2',
      info: const UsageRequestInfo(requestClass: UsageClass.main),
      clock: () => DateTime(2026, 12, 25, 10, 5),
    );
    meter.message({
      'usage': {'input_tokens': 200, 'output_tokens': 80},
    });
    final call = meter.finish(200)!;
    expect(call.session, 'worker-2');
    expect(call.parentSessionId, 'coord-2');
    expect(call.input, 200);
    expect(call.output, 80);
  });

  test('MemoryUsageStorage rolls up child session usage into parent without '
      'double-counting global totals', () async {
    final now = DateTime(2026, 12, 25, 11, 0);
    final ledger = UsageLedger(MemoryUsageStorage(), clock: () => now);
    addTearDown(ledger.dispose);

    UsageLedger.titleOf = (sid) => switch (sid) {
      'coord-1' => 'Implement Auth',
      'worker-be' => '后端',
      'worker-fe' => '前端',
      _ => null,
    };
    UsageLedger.projectOf = (sid) => sid == 'coord-1' ? 'baocode' : null;
    UsageLedger.registerParentSession('worker-be', 'coord-1');
    UsageLedger.parentSessionOf = (sid) =>
        sid == 'worker-fe' ? 'coord-1' : null;

    final v0 = ledger.sessionVersion('coord-1');
    ledger.record(
      _makeCall(
        now,
        session: 'coord-1',
        input: 300,
        output: 100,
        costUsd: 0.10,
      ),
    );
    final v1 = ledger.sessionVersion('coord-1');
    expect(v1, greaterThan(v0));

    ledger.record(
      _makeCall(
        now.add(const Duration(seconds: 5)),
        session: 'worker-be',
        input: 500,
        output: 200,
        costUsd: 0.25,
      ),
    );
    final v2 = ledger.sessionVersion('coord-1');
    expect(v2, greaterThan(v1));

    ledger.record(
      _makeCall(
        now.add(const Duration(seconds: 10)),
        session: 'worker-fe',
        input: 400,
        output: 150,
        costUsd: 0.15,
      ),
    );
    ledger.flush();

    expect(ledger.hasCalls('coord-1'), isTrue);
    expect(ledger.hasCalls('worker-be'), isTrue);

    final coordCalls = await ledger.ofSession('coord-1');
    expect(coordCalls, hasLength(3));
    expect(coordCalls.map((c) => c.session).toList(), [
      'coord-1',
      'worker-be',
      'worker-fe',
    ]);
    expect(coordCalls[1].parentSessionId, 'coord-1');
    expect(coordCalls[1].project, 'baocode');
    expect(coordCalls[2].parentSessionId, 'coord-1');

    // Child's own query still sees only its own calls.
    final workerCalls = await ledger.ofSession('worker-be');
    expect(workerCalls, hasLength(1));
    expect(workerCalls.single.input, 500);

    // Dashboard summary counts each call once and rolls bySession into coord-1
    // without letting child worker titles overwrite the coordinator's label.
    final all = await ledger.range();
    final dashboard = UsageSummary.of(all, const UsageFilter(), now: now);
    expect(dashboard.totals.calls, 3);
    expect(dashboard.totals.input, 1200);
    expect(dashboard.totals.output, 450);
    expect(dashboard.totals.cost.byCurrency['USD'], closeTo(0.50, 1e-6));
    expect(dashboard.bySession.keys, ['coord-1']);
    expect(dashboard.bySession['coord-1']!.label, 'Implement Auth');
    expect(dashboard.bySession['coord-1']!.totals.calls, 3);
    expect(
      dashboard.bySession['coord-1']!.totals.cost.byCurrency['USD'],
      closeTo(0.50, 1e-6),
    );

    // Session filter matches both coordinator and child calls.
    final filtered = UsageSummary.of(
      all,
      const UsageFilter(session: 'coord-1'),
      now: now,
    );
    expect(filtered.totals.calls, 3);
    expect(filtered.totals.total, 1650);

    // Underway calls of child sessions show under coordinator too.
    final key = Object();
    ledger.begin(
      key,
      () => _makeCall(
        now.add(const Duration(seconds: 20)),
        session: 'worker-be',
        input: 50,
        output: 10,
      ),
    );
    expect(ledger.underway('coord-1'), hasLength(1));
    ledger.end(key);
    expect(ledger.underway('coord-1'), isEmpty);

    // Clearing the coordinator clears rolled-up child calls and index entries too.
    await ledger.clear(const UsageClearSpec(session: 'coord-1'));
    expect(ledger.hasCalls('coord-1'), isFalse);
    expect(ledger.hasCalls('worker-be'), isFalse);
    expect(await ledger.ofSession('coord-1'), isEmpty);
    expect(await ledger.range(), isEmpty);
  });

  test('UsageFiles per-session shards & cold-start backfill roll up child '
      'usage and turn costs into coordinator', () async {
    final dir = Directory.systemTemp.createTempSync('usage-parent-rollup');
    addTearDown(() => dir.deleteSync(recursive: true));
    final t0 = DateTime(2026, 12, 25, 14, 0);

    UsageLedger.registerParentSession('worker-1', 'coord-main');
    final writer = UsageLedger(UsageFiles(dir.path), clock: () => t0);
    writer.record(
      _makeCall(
        t0,
        session: 'coord-main',
        input: 100,
        output: 20,
        costUsd: 0.05,
      ),
    );
    writer.record(
      _makeCall(
        t0.add(const Duration(seconds: 4)),
        session: 'worker-1',
        input: 600,
        output: 300,
        costUsd: 0.30,
      ),
    );
    writer.flush();
    writer.dispose();

    // Cold-start reader without any in-memory cache or parent mapping.
    UsageLedger.clearParentSessions();
    final reader = UsageLedger(UsageFiles(dir.path), clock: () => t0);
    addTearDown(reader.dispose);

    final fullCalls = await reader.ofSession('coord-main');
    expect(fullCalls, hasLength(2));
    expect(fullCalls.map((c) => c.session), ['coord-main', 'worker-1']);

    final costCalls = await reader.ofSessionCosts('coord-main');
    expect(costCalls, hasLength(2));
    final turnCosts = turnCostsOf(costCalls, [
      (sentAt: t0, worked: const Duration(seconds: 10)),
    ], prices: UsagePrices());
    expect(turnCosts.single!.byCurrency['USD'], closeTo(0.35, 1e-6));

    // Incremental append onto an already materialized shard updates coordinator
    // shard live as well.
    reader.record(
      _makeCall(
        t0.add(const Duration(seconds: 8)),
        session: 'worker-1',
        parentSessionId: 'coord-main',
        input: 200,
        output: 100,
        costUsd: 0.10,
      ),
    );
    reader.flush();

    final reader2 = UsageLedger(UsageFiles(dir.path), clock: () => t0);
    addTearDown(reader2.dispose);
    final afterAppend = await reader2.ofSessionCosts('coord-main');
    expect(afterAppend, hasLength(3));
    expect(
      afterAppend.fold<double>(0, (sum, c) => sum + (c.costUsd ?? 0)),
      closeTo(0.45, 1e-6),
    );
  });

  test('ClaudeUsageMeter and AgyUsageMeter stamp parentSessionId immediately on first call even before child sessionId arrives', () {
    final recorded = <UsageCall>[];
    final now = DateTime(2026, 12, 25, 16, 0);

    final agyMeter = AgyUsageMeter(
      record: (call, {trace}) => recorded.add(call),
      session: () => null, // Worker session id not emitted yet!
      parentSessionId: 'coord-first-packet',
      provider: 'antigravity',
      providerName: 'Antigravity',
      clock: () => now,
    );
    agyMeter.requested();
    agyMeter.receive({
      'type': 'result',
      'is_error': false,
      'model': 'gemini-4-neon',
      'usage': {'input_tokens': 300, 'output_tokens': 120},
    });
    expect(recorded, hasLength(1));
    expect(recorded.single.session, isNull);
    expect(recorded.single.parentSessionId, 'coord-first-packet');

    final claudeRecorded = <UsageCall>[];
    final claudeMeter = ClaudeUsageMeter(
      record: (call, {trace}) => claudeRecorded.add(call),
      session: () => null,
      parentSessionId: 'coord-first-packet',
      providerName: 'Claude Code',
      clock: () => now,
    );
    claudeMeter.requested();
    claudeMeter.receive({
      'type': 'system',
      'subtype': 'api_retry',
      'error_status': 429,
      'error': 'rate_limit',
    });
    expect(claudeRecorded, hasLength(1));
    expect(claudeRecorded.single.parentSessionId, 'coord-first-packet');
  });

  test(
    'UsageCall worker attribution, byAgent separation, and UsageScope header',
    () {
      final now = DateTime(2026, 12, 25, 17, 0);
      final coordCall = UsageCall(
        at: now,
        duration: const Duration(seconds: 1),
        status: 200,
        provider: 'claude-code',
        model: 'claude-sonnet-4-6',
        session: 'coord-1',
        input: 100,
        output: 50,
      );
      final workerCall = UsageCall(
        at: now.add(const Duration(seconds: 1)),
        duration: const Duration(seconds: 1),
        status: 200,
        provider: 'codex',
        model: 'gpt-5.4-codex',
        session: 'worker-be',
        parentSessionId: 'coord-1',
        workerId: 'worker-be',
        workerName: '后端',
        input: 400,
        output: 120,
        unclassifiedTokens: 30,
      );
      final workerSubCall = UsageCall(
        at: now.add(const Duration(seconds: 2)),
        duration: const Duration(seconds: 1),
        status: 200,
        provider: 'claude-code',
        model: 'claude-sonnet-4-6',
        session: 'worker-fe',
        parentSessionId: 'coord-1',
        sessionTitle: '前端',
        agentId: 'sub-1',
        requestClass: UsageClass.subagent,
        input: 200,
        output: 80,
      );
      final decoded = UsageCall.decode(workerCall.encode())!;
      expect(decoded.workerId, 'worker-be');
      expect(decoded.workerName, '后端');
      expect(decoded.unclassifiedTokens, 30);
      expect(decoded.total, 550);
      expect(decoded.agentKey, 'worker:worker-be');

      // Legacy row without explicit wk/wn derives worker id/name cleanly.
      expect(workerSubCall.effectiveWorkerId, 'worker-fe');
      expect(workerSubCall.effectiveWorkerName, '前端');
      expect(workerSubCall.agentKey, 'worker:worker-fe/sub-1');

      final summary = UsageSummary.of(
        [coordCall, workerCall, workerSubCall],
        const UsageFilter(),
        now: now,
      );
      expect(
        summary.byAgent.keys,
        unorderedEquals(['', 'worker:worker-be', 'worker:worker-fe/sub-1']),
      );
      expect(summary.byAgent['worker:worker-be']!.label, '后端');
      expect(summary.byAgent['worker:worker-fe/sub-1']!.label, '前端');

      const scope = UsageScope(
        parentSessionId: 'coord-1',
        workerId: 'worker-be',
        workerName: '后端',
      );
      final parsedScope = UsageScope.parseHeaderValue(scope.toHeaderValue())!;
      expect(parsedScope.parentSessionId, 'coord-1');
      expect(parsedScope.workerId, 'worker-be');
      expect(parsedScope.workerName, '后端');
      expect(UsageHeaders.hintsOnly, contains(UsageHeaders.usageScope));
    },
  );

  test('UsageMeter extracts ephemeral_1h_input_tokens into cacheWriteLong', () {
    final meter = UsageMeter(
      provider: 'anthropic',
      model: 'claude-sonnet-4-6',
      session: 'worker-cache',
      parentSessionId: 'coord-cache',
      workerId: 'worker-cache',
      workerName: '缓存验证',
      info: const UsageRequestInfo(requestClass: UsageClass.main),
      clock: () => DateTime(2026, 12, 25, 17, 15),
    );
    meter.message({
      'usage': {
        'input_tokens': 100,
        'output_tokens': 50,
        'cache_creation_input_tokens': 1000,
        'cache_creation': {'ephemeral_1h_input_tokens': 600},
      },
    });
    final call = meter.finish(200)!;
    expect(call.cacheWrite, 1000);
    expect(call.cacheWriteLong, 600);
    expect(call.workerId, 'worker-cache');
    expect(call.workerName, '缓存验证');
  });

  test('BC02 shard preserves metadata, rebuilds legacy BC01, and cold-start clear cascades', () async {
    final dir = Directory.systemTemp.createTempSync('usage-bc02');
    addTearDown(() => dir.deleteSync(recursive: true));
    final t0 = DateTime(2026, 12, 25, 18, 0);
    final dayFile = File('${dir.path}/2026-12-25.jsonl');
    final coordMain = UsageCall(
      at: t0,
      duration: const Duration(seconds: 1),
      status: 200,
      provider: 'claude-code',
      model: 'claude-sonnet-4-6',
      session: 'coord-x',
      input: 100,
      output: 20,
    );
    final coordAux = UsageCall(
      at: t0.add(const Duration(seconds: 2)),
      duration: Duration.zero,
      status: 200,
      provider: 'claude-code',
      model: 'claude-haiku-4-5',
      session: 'coord-x',
      requestClass: UsageClass.auxiliary,
      input: 50,
      output: 10,
    );
    final workerCall = UsageCall(
      at: t0.add(const Duration(seconds: 3)),
      duration: const Duration(seconds: 1),
      status: 200,
      provider: 'codex',
      model: 'gpt-5.4-codex',
      session: 'worker-x',
      parentSessionId: 'coord-x',
      workerId: 'worker-x',
      workerName: '后端',
      reasoning: 40,
      unclassifiedTokens: 15,
      input: 300,
      output: 80,
    );
    dayFile.writeAsStringSync(
      '${[coordMain.encode(), coordAux.encode(), workerCall.encode()].join('\n')}\n',
    );
    File('${dir.path}/index.json').writeAsStringSync(
      jsonEncode({
        'v': 1,
        's': {
          'coord-x': ['2026-12-25'],
          'worker-x': ['2026-12-25'],
        },
      }),
    );

    final files = UsageFiles(dir.path);
    final ledger = UsageLedger(files, clock: () => t0);
    addTearDown(ledger.dispose);

    final costs = await ledger.ofSessionCosts('coord-x');
    expect(costs, hasLength(3));
    expect(costs[1].requestClass, UsageClass.auxiliary);
    expect(costs[2].session, 'worker-x');
    expect(costs[2].parentSessionId, 'coord-x');
    expect(costs[2].workerId, 'worker-x');
    expect(costs[2].workerName, '后端');
    expect(costs[2].reasoning, 40);
    expect(costs[2].unclassifiedTokens, 15);

    // Simulate a legacy BC01 header in `.cost` and verify lazy rebuild to BC02.
    final costFile = File(files.sessionCostPath('coord-x'));
    final raw = Uint8List.fromList(costFile.readAsBytesSync());
    raw[3] = 0x31; // 'BC01'
    costFile.writeAsBytesSync(raw);

    final coldLedger = UsageLedger(UsageFiles(dir.path), clock: () => t0);
    addTearDown(coldLedger.dispose);
    final rebuilt = await coldLedger.ofSessionCosts('coord-x');
    expect(rebuilt, hasLength(3));
    expect(rebuilt[1].requestClass, UsageClass.auxiliary);
    expect(rebuilt[2].workerName, '后端');
    expect(costFile.readAsBytesSync()[3], 0x32); // rebuilt to 'BC02'

    // Materialize worker shard too, clear in-memory parent map, then clear coord-x.
    await coldLedger.ofSessionCosts('worker-x');
    expect(File(files.sessionMetaPath('worker-x')).existsSync(), isTrue);
    UsageLedger.clearParentSessions();
    await coldLedger.clear(const UsageClearSpec(session: 'coord-x'));
    expect(File(files.sessionMetaPath('coord-x')).existsSync(), isFalse);
    expect(File(files.sessionMetaPath('worker-x')).existsSync(), isFalse);
    expect(coldLedger.hasCalls('worker-x'), isFalse);
  });

  test('ofSession childSessionIds fallback, unified shown(), and turnUsageOf alignment', () async {
    final now = DateTime(2026, 12, 25, 19, 0);
    final ledger = UsageLedger(MemoryUsageStorage(), clock: () => now);
    addTearDown(ledger.dispose);

    final prices = UsagePrices({
      'claude-code/claude-sonnet-4-6': const ModelPrice(input: 10, output: 20),
    });

    ledger.record(
      UsageCall(
        at: now.subtract(const Duration(seconds: 2)), // orphan before turn 0
        duration: const Duration(seconds: 1),
        status: 200,
        provider: 'claude-code',
        model: 'claude-sonnet-4-6',
        session: 'coord-u',
        input: 100,
        output: 50,
      ),
    );
    ledger.record(
      UsageCall(
        at: now.add(const Duration(seconds: 1)),
        duration: Duration.zero,
        status: 200,
        provider: 'claude-code',
        model: 'claude-haiku-4-5',
        session: 'coord-u',
        requestClass: UsageClass.auxiliary,
        input: 999,
        output: 111,
      ),
    );
    // Worker call missing psid (cold-start early packet)
    ledger.record(
      UsageCall(
        at: now.add(const Duration(seconds: 3)),
        duration: const Duration(seconds: 1),
        status: 200,
        provider: 'codex',
        model: 'gpt-5.4-codex',
        session: 'worker-legacy',
        input: 500,
        output: 100,
      ),
    );
    // Worker call with psid already set (must not be double-counted).
    ledger.record(
      UsageCall(
        at: now.add(const Duration(seconds: 5)),
        duration: const Duration(seconds: 1),
        status: 200,
        provider: 'claude-code',
        model: 'claude-sonnet-4-6',
        session: 'worker-ok',
        parentSessionId: 'coord-u',
        workerId: 'worker-ok',
        workerName: '主工',
        input: 200,
        output: 100,
      ),
    );

    // Wire dynamic parent/child hooks (no explicit childSessionIds passed by
    // ConversationUsageView / usage_report / UsageDashboard).
    UsageLedger.parentSessionOf = (sid) =>
        sid == 'worker-legacy' ? 'coord-u' : null;
    UsageLedger.childSessionsOf = (parent) =>
        parent == 'coord-u' ? {'worker-legacy', 'worker-ok'} : const {};

    final merged = await ledger.ofSession('coord-u');
    expect(merged, hasLength(4));
    final legacyMerged = merged.singleWhere(
      (c) => c.session == 'worker-legacy',
    );
    expect(legacyMerged.parentSessionId, 'coord-u');
    expect(legacyMerged.workerId, 'worker-legacy');
    expect(legacyMerged.agentKey, 'worker:worker-legacy');

    final visible = ledger.shown(merged);
    expect(visible, hasLength(3)); // auxiliary excluded

    // Four-way parity check: TurnFooter (turnUsageOf), ConversationUsageView
    // (UsageSummary of ofSession), UsageDashboard (UsageSummary of range with
    // session filter), and usage_report (reportOf).
    final turnTotals = turnUsageOf(visible, [
      (sentAt: now, worked: null),
    ], prices: prices);
    final t = turnTotals.single!;
    // Orphan call before sentAt - 500ms stays in session total, NOT inflated
    // into turn 0.
    expect(t.calls, 2);
    expect(t.workerCalls, 2);
    expect(t.total, 600 + 300);
    expect(t.coordinatorTokens, 0);
    expect(t.workerTokens, 900);
    expect(t.cost.unpriced, 1);
    expect(t.unpricedModels, {'gpt-5.4-codex'});

    final convSummary = UsageSummary.of(visible, const UsageFilter(), now: now);
    final dashboardCalls = ledger.shown(await ledger.range());
    final dashSummary = UsageSummary.of(
      dashboardCalls,
      const UsageFilter(session: 'coord-u'),
      now: now,
    );
    final reportOff = await UsageTools.reportOf(
      {'session': 'coord-u'},
      current: 'coord-u',
      ledger: ledger,
      prices: prices,
      now: now,
    );
    final reportTotals = (reportOff['totals'] as Map);
    final reportTokenSum =
        (reportTotals['input'] as int) +
        (reportTotals['cacheRead'] as int) +
        (reportTotals['cacheWrite'] as int) +
        (reportTotals['output'] as int) +
        ((reportTotals['unclassified'] as int?) ?? 0);
    expect(convSummary.totals.calls, 3);
    expect(dashSummary.totals.calls, 3);
    expect(reportTotals['calls'], 3);
    expect(convSummary.totals.total, 150 + 600 + 300);
    expect(dashSummary.totals.total, 150 + 600 + 300);
    expect(reportTokenSum, 150 + 600 + 300);
    expect(convSummary.byAgent.keys, contains('worker:worker-legacy'));
    expect(dashSummary.byAgent.keys, contains('worker:worker-legacy'));
    expect(reportOff['auxiliaryCalls'], 1);

    final reportAgents = (reportOff['byAgent'] as List).cast<Map>();
    final legacyReportAgent = reportAgents.singleWhere(
      (a) => a['agent'] == 'worker-legacy'.substring(0, 8),
    );
    expect(legacyReportAgent['kind'], 'worker');

    // Finished turn with boundFinishedTurns excludes unrelated calls after end.
    final bounded = turnUsageOf(
      visible,
      [(sentAt: now, worked: const Duration(seconds: 4))],
      prices: prices,
      boundFinishedTurns: true,
    );
    expect(bounded.single!.calls, 1);
    expect(bounded.single!.total, 600);

    // Canonical model id normalization matches across provider/suffix variants.
    final normPrices = UsagePrices({
      '*/claude-sonnet-4-6': const ModelPrice(input: 3, output: 15),
    });
    expect(
      normPrices
          .of('custom', '@plugin:cc/claude-sonnet-4-6-20250514[1m]')
          ?.input,
      3,
    );

    final reportOn = await UsageTools.reportOf(
      {'session': 'coord-u', 'includeAuxiliary': true},
      current: 'coord-u',
      ledger: ledger,
      prices: prices,
      now: now,
    );
    expect((reportOn['totals'] as Map)['calls'], 4);
  });

  test('clear(session: coordId) removes legacy child rows missing psid from day files', () async {
    final dir = Directory.systemTemp.createTempSync('usage-clear-legacy');
    addTearDown(() => dir.deleteSync(recursive: true));
    final t0 = DateTime(2026, 12, 25, 20, 0);
    final coordCall = UsageCall(
      at: t0,
      duration: const Duration(seconds: 1),
      status: 200,
      provider: 'claude-code',
      model: 'claude-sonnet-4-6',
      session: 'coord-clr',
      input: 100,
      output: 20,
    );
    final legacyChildCall = UsageCall(
      at: t0.add(const Duration(seconds: 2)),
      duration: const Duration(seconds: 1),
      status: 200,
      provider: 'codex',
      model: 'gpt-5.4-codex',
      session: 'worker-clr',
      input: 300,
      output: 50,
    );
    final otherCall = UsageCall(
      at: t0.add(const Duration(seconds: 3)),
      duration: const Duration(seconds: 1),
      status: 200,
      provider: 'claude-code',
      model: 'claude-sonnet-4-6',
      session: 'unrelated-s',
      input: 50,
      output: 10,
    );
    File('${dir.path}/2026-12-25.jsonl').writeAsStringSync(
      '${[coordCall.encode(), legacyChildCall.encode(), otherCall.encode()].join('\n')}\n',
    );
    File('${dir.path}/index.json').writeAsStringSync(
      jsonEncode({
        'v': 1,
        's': {
          'coord-clr': ['2026-12-25'],
          'worker-clr': ['2026-12-25'],
          'unrelated-s': ['2026-12-25'],
        },
      }),
    );

    UsageLedger.parentSessionOf = (sid) =>
        sid == 'worker-clr' ? 'coord-clr' : null;
    UsageLedger.childSessionsOf = (parent) =>
        parent == 'coord-clr' ? {'worker-clr'} : const {};

    final ledger = UsageLedger(UsageFiles(dir.path), clock: () => t0);
    addTearDown(ledger.dispose);

    // Materialize shards before clearing.
    expect(await ledger.ofSession('coord-clr'), hasLength(2));
    await ledger.clear(const UsageClearSpec(session: 'coord-clr'));

    final remaining = await ledger.range();
    expect(remaining.map((c) => c.session).toList(), ['unrelated-s']);
    expect(await ledger.ofSession('coord-clr'), isEmpty);
    expect(await ledger.ofSession('worker-clr'), isEmpty);
  });

  test('UsageScope.toHeaderValue emits printable ASCII safe for dart:io '
      'HttpHeaders and round-trips losslessly with legacy raw JSON', () async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevOverrides);
    final ascii = RegExp(r'^[\x20-\x7E]+$');
    final samples = <UsageScope>[
      const UsageScope(
        parentSessionId: 'coord-1',
        workerId: 'w-1',
        workerName: '调研员-GPT-M2',
      ),
      const UsageScope(
        parentSessionId: 'coord-2',
        workerId: 'w-2',
        workerName: '指挥官',
      ),
      const UsageScope(
        parentSessionId: 'coord-3',
        workerId: 'w-3',
        workerName: '調査員-α🚀✨',
      ),
      const UsageScope(
        parentSessionId: 'coord\r\n-4',
        workerId: 'w\t-4\x00',
        workerName: 'a"b:c\\d\r\nX-Injected: 1',
      ),
    ];

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <String?>[];
    server.listen((request) async {
      seen.add(request.headers.value(UsageHeaders.usageScope));
      request.response.statusCode = 200;
      await request.response.close();
    });

    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    for (final sample in samples) {
      final headerValue = sample.toHeaderValue();
      expect(ascii.hasMatch(headerValue), isTrue, reason: headerValue);
      final parsed = UsageScope.parseHeaderValue(headerValue)!;
      expect(parsed.parentSessionId, sample.parentSessionId);
      expect(parsed.workerId, sample.workerId);
      expect(parsed.workerName, sample.workerName);

      // Must be accepted by dart:io HttpHeaders.set over real HTTP.
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.port}/'),
      );
      req.headers.set(UsageHeaders.usageScope, headerValue);
      final resp = await req.close();
      await resp.drain<void>();
      expect(resp.statusCode, 200);
    }

    expect(seen, hasLength(samples.length));
    for (var i = 0; i < samples.length; i++) {
      final parsed = UsageScope.parseHeaderValue(seen[i])!;
      expect(parsed.parentSessionId, samples[i].parentSessionId);
      expect(parsed.workerId, samples[i].workerId);
      expect(parsed.workerName, samples[i].workerName);
    }

    // Legacy unescaped UTF-8 JSON remains decodable.
    final legacy = UsageScope.parseHeaderValue(
      '{"psid":"coord-legacy","wk":"w-legacy","wn":"调研员-旧"}',
    )!;
    expect(legacy.parentSessionId, 'coord-legacy');
    expect(legacy.workerId, 'w-legacy');
    expect(legacy.workerName, '调研员-旧');
  });

  test('ofSession and ofSessionCosts terminate cleanly on A -> B -> A parent/child cycles', () async {
    final dir = Directory.systemTemp.createTempSync('usage-cycle-test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final now = DateTime.utc(2026, 12, 30, 12, 0);
    final writer = UsageLedger(UsageFiles(dir.path), clock: () => now);
    writer.record(_makeCall(now, session: 'sess-a', input: 10));
    writer.record(
      _makeCall(
        now.add(const Duration(seconds: 1)),
        session: 'sess-b',
        input: 20,
      ),
    );
    writer.flush();
    writer.dispose();

    final prevChildren = UsageLedger.childSessionsOf;
    addTearDown(() => UsageLedger.childSessionsOf = prevChildren);
    UsageLedger.childSessionsOf = (parent) => switch (parent) {
      'sess-a' => {'sess-b'},
      'sess-b' => {'sess-a'},
      _ => const {},
    };
    final ledger = UsageLedger(UsageFiles(dir.path), clock: () => now);
    addTearDown(ledger.dispose);
    final calls = await ledger.ofSession('sess-a');
    expect(calls.map((c) => c.session).toList(), ['sess-a', 'sess-b']);
    final costs = await ledger.ofSessionCosts('sess-a');
    expect(costs.map((c) => c.session).toList(), ['sess-a', 'sess-b']);
  });
}
