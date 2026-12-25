import 'dart:io';

import 'package:baocode/usage/agy_usage_meter.dart';
import 'package:baocode/usage/claude_usage_meter.dart';
import 'package:baocode/usage/usage_capture.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_prices.dart';
import 'package:baocode/usage/usage_query.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:baocode/usage/usage_storage_io.dart';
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
    expect(decoded.labeled(parentSessionId: 'coord-2').parentSessionId, 'coord-2');
    expect(decoded.withQuota(const {'five_hour': 0.2}, const {}).parentSessionId, 'coord-1');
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
    expect(
      coordCalls.map((c) => c.session).toList(),
      ['coord-1', 'worker-be', 'worker-fe'],
    );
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
      _makeCall(t0, session: 'coord-main', input: 100, output: 20, costUsd: 0.05),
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
    final turnCosts = turnCostsOf(
      costCalls,
      [(sentAt: t0, worked: const Duration(seconds: 10))],
      prices: UsagePrices(),
    );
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
}
