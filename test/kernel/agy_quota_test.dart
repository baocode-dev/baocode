import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/acp.dart' show runAgyQuota;
import 'package:baocode/kernel/antigravity/agy_runtime.dart';
import 'package:baocode/kernel/antigravity/agy_runtime_io.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('parseAgyUsageOutput', () {
    test(
      'parses groups, orders 5h before weekly, and drops epoch-0 reset times',
      () {
        final raw = jsonEncode({
          'conversation_id': '',
          'status': 'SUCCESS',
          'response': '...',
          'duration_seconds': 0,
          'num_turns': 0,
          'usage': {'total_tokens': 0},
          'command': {
            'name': 'usage',
            'data': {
              'description': 'Within each group, models share limits.',
              'groups': [
                {
                  'name': 'Gemini Models',
                  'description': 'Models within this group: Gemini 4 Neon',
                  'buckets': [
                    {
                      'id': 'gemini-weekly',
                      'name': 'Weekly Limit Remaining',
                      'window': 'weekly',
                      'remaining_fraction': 0.64,
                      'reset_time': '2026-12-03T13:32:46Z',
                    },
                    {
                      'id': 'gemini-5h',
                      'name': 'Five Hour Limit Remaining',
                      'window': '5h',
                      'remaining_fraction': 0.85,
                      'reset_time': '2026-11-30T10:55:43Z',
                    },
                  ],
                },
                {
                  'name': 'Claude and GPT models',
                  'description': 'Claude Opus 5.5, Claude Sonnet 5.5',
                  'buckets': [
                    {
                      'id': '3p-weekly',
                      'name': 'Weekly Limit Remaining',
                      'window': 'weekly',
                      'remaining_fraction': 1.0,
                      'reset_time': '1970-01-01T00:00:00Z',
                    },
                    {
                      'id': '3p-5h',
                      'name': 'Five Hour Limit Remaining',
                      'window': '5h',
                      'remaining_fraction': 0.99,
                      'reset_time': '2026-11-30T10:53:47Z',
                    },
                  ],
                },
              ],
            },
          },
        });

        final now = DateTime.utc(2026, 11, 30, 6, 0);
        final quota = parseAgyUsageOutput(raw, now: now);
        expect(quota, isNotNull);
        expect(quota!.fetchedAt, now);
        expect(quota.groups, hasLength(2));

        final gemini = quota.groups[0];
        expect(gemini.name, 'Gemini Models');
        expect(gemini.buckets.map((b) => b.window), ['5h', 'weekly']);
        expect(gemini.buckets[0].usedFraction, closeTo(0.15, 1e-9));
        expect(
          gemini.buckets[0].resetTime,
          DateTime.utc(2026, 11, 30, 10, 55, 43),
        );
        expect(gemini.buckets[1].usedFraction, closeTo(0.36, 1e-9));

        final thirdParty = quota.groups[1];
        expect(thirdParty.name, 'Claude and GPT models');
        expect(thirdParty.buckets.map((b) => b.window), ['5h', 'weekly']);
        expect(thirdParty.buckets[0].resetTime, isNotNull);
        // Untouched bucket reports Unix epoch 0; must normalize to null.
        expect(thirdParty.buckets[1].resetTime, isNull);
        expect(thirdParty.buckets[1].usedFraction, closeTo(0.0, 1e-9));

        final limits = ClaudeCodeKernel.agyQuotaToLimits(quota);
        expect(limits.map((w) => w.label), [
          'Gemini · 5-hour',
          'Gemini · Weekly',
          'Claude & GPT · 5-hour',
          'Claude & GPT · Weekly',
        ]);
        expect(limits[0].utilization, closeTo(0.15, 1e-9));
        expect(limits[1].utilization, closeTo(0.36, 1e-9));
        expect(limits[3].resetsAt, isNull);
      },
    );

    test('parses JSON envelope even with preceding notice lines', () {
      final line = jsonEncode({
        'status': 'SUCCESS',
        'command': {
          'name': 'usage',
          'data': {
            'groups': [
              {
                'name': 'Gemini Models',
                'buckets': [
                  {
                    'id': 'gemini-5h',
                    'name': 'Five Hour Limit Remaining',
                    'window': '5h',
                    'remaining_fraction': 0.5,
                  },
                ],
              },
            ],
          },
        },
      });
      final quota = parseAgyUsageOutput('Some startup notice\n$line\n');
      expect(quota, isNotNull);
      expect(
        quota!.groups.single.buckets.single.usedFraction,
        closeTo(0.5, 1e-9),
      );
    });

    test('throws signIn AgyUnavailable on auth error payload', () {
      final raw = jsonEncode({
        'status': 'ERROR',
        'error': 'authentication required: please sign in first',
      });
      expect(
        () => parseAgyUsageOutput(raw),
        throwsA(
          isA<AgyUnavailable>().having((e) => e.signIn, 'signIn', isTrue),
        ),
      );
    });
  });

  group('LocalAgyRuntime quota cache', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('baocode-agy-quota-');
      final versionDir = Directory(p.join(tempDir.path, 'bin', '1.5.20'))
        ..createSync(recursive: true);
      File(p.join(tempDir.path, 'bin', 'current')).writeAsStringSync('1.5.20');
      final exeName = Platform.isWindows ? 'antigravity.exe' : 'antigravity';
      File(p.join(versionDir.path, exeName)).writeAsStringSync('');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    AgyQuota sampleQuota(double remaining, {DateTime? fetchedAt}) => AgyQuota(
      fetchedAt: fetchedAt ?? DateTime.now(),
      groups: [
        AgyQuotaGroup(
          name: 'Gemini Models',
          buckets: [
            AgyQuotaBucket(
              id: 'gemini-5h',
              window: '5h',
              name: 'Five Hour Limit Remaining',
              remainingFraction: remaining,
              resetTime: DateTime.now().add(const Duration(hours: 4)),
            ),
          ],
        ),
      ],
    );

    test('persists quota to disk, reuses fresh cache, deduplicates concurrent calls, and broadcasts updates', () async {
      var calls = 0;
      Map<String, String>? capturedEnv;
      final gate = Completer<void>();
      final seen = <AgyQuota?>[];
      final sub = agyLocalQuotaUpdates.listen(seen.add);
      addTearDown(sub.cancel);

      final runtime1 = LocalAgyRuntime(
        root: tempDir.path,
        environment: () async => const {},
        runQuota:
            ({
              required executable,
              required environment,
              timeout = const Duration(seconds: 60),
            }) async {
              calls++;
              capturedEnv = environment;
              await gate.future;
              return sampleQuota(0.75);
            },
      );

      expect(runtime1.cachedQuota, isNull);
      final f1 = runtime1.quota();
      final f2 = runtime1.quota();
      gate.complete();
      final results = await Future.wait([f1, f2]);
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      expect(capturedEnv?['AGY_CLI_DISABLE_AUTO_UPDATE'], 'true');
      expect(results[0].groups.single.buckets.single.remainingFraction, 0.75);
      expect(results[1].groups.single.buckets.single.remainingFraction, 0.75);
      expect(runtime1.cachedQuota, isNotNull);
      expect(seen.whereType<AgyQuota>(), isNotEmpty);

      // Second runtime reads persisted disk cache without spawning CLI when fresh.
      final runtime2 = LocalAgyRuntime(
        root: tempDir.path,
        environment: () async => const {},
        runQuota:
            ({
              required executable,
              required environment,
              timeout = const Duration(seconds: 60),
            }) async {
              calls++;
              return sampleQuota(0.4);
            },
      );
      expect(runtime2.cachedQuota, isNotNull);
      final cached = await runtime2.quota();
      expect(calls, 1);
      expect(cached.groups.single.buckets.single.remainingFraction, 0.75);

      // Forced refresh re-runs the CLI and overwrites disk cache.
      final refreshed = await runtime2.quota(refresh: true);
      expect(calls, 2);
      expect(refreshed.groups.single.buckets.single.remainingFraction, 0.4);
      expect(
        AgyQuotaCache(tempDir.path)
            .readSync()
            ?.groups
            .single
            .buckets
            .single
            .remainingFraction,
        0.4,
      );
    });

    test('clears quota cache when refresh reports sign-out', () async {
      await AgyQuotaCache(tempDir.path).write(sampleQuota(0.8));
      final runtime = LocalAgyRuntime(
        root: tempDir.path,
        environment: () async => const {},
        runQuota:
            ({
              required executable,
              required environment,
              timeout = const Duration(seconds: 60),
            }) async {
              throw const AgyUnavailable(
                'Sign in to Antigravity',
                signIn: true,
              );
            },
      );

      expect(runtime.cachedQuota, isNotNull);
      await expectLater(
        runtime.quota(refresh: true),
        throwsA(
          isA<AgyUnavailable>().having((e) => e.signIn, 'signIn', isTrue),
        ),
      );
      expect(runtime.cachedQuota, isNull);
      expect(AgyQuotaCache(tempDir.path).file.existsSync(), isFalse);
    });

    test('runAgyQuota always sets AGY_CLI_DISABLE_AUTO_UPDATE=true', () async {
      final script = File(p.join(tempDir.path, 'fake-agy'))
        ..writeAsStringSync(r'''#!/bin/sh
if [ "$AGY_CLI_DISABLE_AUTO_UPDATE" != "true" ]; then
  echo "unexpected AGY_CLI_DISABLE_AUTO_UPDATE=$AGY_CLI_DISABLE_AUTO_UPDATE" >&2
  exit 3
fi
printf '{"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.9}]}]}}}'
''');
      Process.runSync('chmod', ['+x', script.path]);

      final quota = await runAgyQuota(
        executable: script.path,
        environment: const {'AGY_CLI_DISABLE_AUTO_UPDATE': '1'},
      );
      expect(quota.groups.single.buckets.single.remainingFraction, 0.9);
    }, skip: Platform.isWindows ? 'POSIX shell test' : false);

    test('runAgyQuota maps ~/.gemini to geminiDir when file token storage is active', () async {
      final origHome = Directory(p.join(tempDir.path, 'orig-home'))
        ..createSync();
      final managedHome = Directory(p.join(tempDir.path, 'managed-home'))
        ..createSync();
      final tokenFile =
          File(
              p.join(
                managedHome.path,
                'antigravity-cli',
                'antigravity-oauth-token',
              ),
            )
            ..parent.createSync(recursive: true)
            ..writeAsStringSync('mock-oauth-token');

      final script = File(p.join(tempDir.path, 'fake-agy-quota-token'))
        ..writeAsStringSync(r'''#!/bin/sh
if [ ! -f "$HOME/.gemini/antigravity-cli/antigravity-oauth-token" ]; then
  printf '{"status":"ERROR","error":"authentication required"}'
  exit 1
fi
printf '{"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.75}]}]}}}'
''');
      Process.runSync('chmod', ['+x', script.path]);

      final quota = await runAgyQuota(
        executable: script.path,
        environment: {
          'HOME': origHome.path,
          'AGY_CLI_FORCE_FILE_TOKEN_STORAGE': '1',
        },
        geminiDir: managedHome.path,
      );
      expect(quota.groups.single.buckets.single.remainingFraction, 0.75);
      expect(tokenFile.existsSync(), isTrue);
    }, skip: Platform.isWindows ? 'POSIX shell test' : false);
  });
}
