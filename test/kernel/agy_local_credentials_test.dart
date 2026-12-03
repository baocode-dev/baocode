import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/antigravity/agy_local_credentials_io.dart';
import 'package:baocode/kernel/antigravity/agy_runtime.dart';
import 'package:baocode/kernel/antigravity/agy_runtime_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String _tokenJson({
  required String email,
  required String refresh,
  String access = 'access-1',
}) => jsonEncode({
  'token': {
    'access_token': access,
    'token_type': 'Bearer',
    'refresh_token': refresh,
    'expiry': '2026-12-02T11:00:00Z',
    'expires_in': 3600,
  },
  'auth_method': 'oauth',
  'id_token_email': email,
});

void main() {
  group('agy_local_credentials_io helpers', () {
    test('parseAgyCredentialJson ignores access_token refreshes and detects switches', () {
      final a1 = parseAgyCredentialJson(
        utf8.encode(
          _tokenJson(
            email: 'alice@gmail.com',
            refresh: 'ref-a',
            access: 'tok-1',
          ),
        ),
      );
      final a2 = parseAgyCredentialJson(
        utf8.encode(
          _tokenJson(
            email: 'alice@gmail.com',
            refresh: 'ref-a',
            access: 'tok-2',
          ),
        ),
      );
      final b = parseAgyCredentialJson(
        utf8.encode(_tokenJson(email: 'bob@gmail.com', refresh: 'ref-b')),
      );

      expect(a1.email, 'alice@gmail.com');
      expect(a1.fingerprint, a2.fingerprint);
      expect(b.email, 'bob@gmail.com');
      expect(b.fingerprint, isNot(a1.fingerprint));

      final raw = parseAgyCredentialJson(utf8.encode('opaque-token'));
      expect(raw.email, isNull);
      expect(raw.fingerprint, isNotEmpty);

      // Cockpit Tools writes a JWT `id_token` without `id_token_email`.
      final header = base64Url.encode(utf8.encode('{"alg":"RS256"}'));
      final payload = base64Url.encode(
        utf8.encode('{"sub":"123","email":"cockpit@gmail.com"}'),
      );
      final jwtBlob = jsonEncode({
        'token': {
          'access_token': 'acc-1',
          'token_type': 'Bearer',
          'refresh_token': 'ref-cockpit',
          'expiry': '2026-12-03T11:00:00Z',
        },
        'auth_method': 'oauth',
        'id_token': '$header.$payload.sig',
      });
      final cockpit = parseAgyCredentialJson(utf8.encode(jwtBlob));
      expect(cockpit.email, 'cockpit@gmail.com');
      expect(cockpit.fingerprint, isNotEmpty);
    });

    test('parseMacOsKeychainMdat extracts modification timestamp', () {
      const sample = '''
keychain: "/Users/me/Library/Keychains/login.keychain-db"
class: "genp"
attributes:
    "acct"<blob>="antigravity"
    "mdat"<timedate>=0x32303236313230323032313530305A00  "20261202021500Z\\000"
    "svce"<blob>="gemini"
''';
      expect(parseMacOsKeychainMdat(sample), '20261202021500Z');
      expect(parseMacOsKeychainMdat('no mdat here'), isNull);
    });

    test('readFileAgyCredential returns newest non-empty token between geminiDir and ~/.gemini', () {
      final tmp = Directory.systemTemp.createTempSync('agy-local-cred-');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final userHome = Directory(p.join(tmp.path, 'home'))..createSync();
      final geminiDir = Directory(p.join(tmp.path, 'isolated'))..createSync();
      final env = {'HOME': userHome.path, 'USERPROFILE': userHome.path};

      expect(
        readFileAgyCredential(environment: env, geminiDir: geminiDir.path),
        isNull,
      );

      final userToken =
          File(
              p.join(
                userHome.path,
                '.gemini',
                'antigravity-cli',
                'antigravity-oauth-token',
              ),
            )
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(
              _tokenJson(email: 'alice@gmail.com', refresh: 'ref-a'),
            );
      final t1 = DateTime.now().toUtc().subtract(const Duration(minutes: 5));
      userToken.setLastModifiedSync(t1);

      final first = readFileAgyCredential(
        environment: env,
        geminiDir: geminiDir.path,
      );
      expect(first?.email, 'alice@gmail.com');

      final isoToken =
          File(
              p.join(
                geminiDir.path,
                'antigravity-cli',
                'antigravity-oauth-token',
              ),
            )
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(
              _tokenJson(email: 'bob@gmail.com', refresh: 'ref-b'),
            );
      isoToken.setLastModifiedSync(
        DateTime.now().toUtc().add(const Duration(seconds: 10)),
      );

      final second = readFileAgyCredential(
        environment: env,
        geminiDir: geminiDir.path,
      );
      expect(second?.email, 'bob@gmail.com');
    });

    test('readWindowsAgyCredential returns null for missing target', () {
      expect(
        readWindowsAgyCredential(target: 'baocode:nonexistent-test-target'),
        isNull,
      );
    });
  });

  group('LocalAgyRuntime.syncCredentials', () {
    test('detects local account switch and ignores same fingerprint', () async {
      final tmp = Directory.systemTemp.createTempSync('agy-local-sync-');
      addTearDown(() => tmp.deleteSync(recursive: true));

      LocalAgyCredential? current = (
        fingerprint: 'fp-alice',
        email: 'alice@gmail.com',
      );
      final runtime = LocalAgyRuntime(
        root: tmp.path,
        environment: () async => const {},
        probeCredential: ({required environment, required geminiDir}) async =>
            current,
      );

      // Baseline observation: records fingerprint without reporting a switch.
      final first = await runtime.syncCredentials();
      expect(first.changed, isFalse);
      expect(first.switched, isFalse);
      expect(first.account, 'alice@gmail.com');
      expect(first.fingerprint, 'fp-alice');

      // Same credential: no-op.
      final second = await runtime.syncCredentials();
      expect(second.changed, isFalse);
      expect(second.fingerprint, 'fp-alice');

      // Switched to bob: reports changed + switched with new account & fp.
      current = (fingerprint: 'fp-bob', email: 'bob@gmail.com');
      final third = await runtime.syncCredentials();
      expect(third.changed, isTrue);
      expect(third.switched, isTrue);
      expect(third.account, 'bob@gmail.com');
      expect(third.fingerprint, 'fp-bob');

      // Subsequent poll on bob: steady state.
      final fourth = await runtime.syncCredentials();
      expect(fourth.changed, isFalse);
      expect(fourth.fingerprint, 'fp-bob');
    });

    test(
      'invalidates stale disk cache when account switched while app was closed',
      () async {
        final tmp = Directory.systemTemp.createTempSync('agy-local-stale-');
        addTearDown(() => tmp.deleteSync(recursive: true));

        await AgyAccountCache(tmp.path).write(
          const AgyModelsCache(
            models: [AgyModel('gemini-4-neon', 'Gemini 4 Neon')],
            account: 'old@gmail.com',
          ),
        );
        final runtime = LocalAgyRuntime(
          root: tmp.path,
          environment: () async => const {},
          probeCredential: ({required environment, required geminiDir}) async =>
              (fingerprint: 'fp-new', email: 'new@gmail.com'),
        );

        final result = await runtime.syncCredentials();
        expect(result.changed, isTrue);
        expect(result.switched, isFalse);
        expect(result.account, 'new@gmail.com');
        expect(runtime.cachedModels, isNull);
        expect(runtime.signedInAccount, 'new@gmail.com');
      },
    );

    test('metadata-only probe (macOS Keychain mdat) ignores same-account refresh and detects switch', () async {
      final tmp = Directory.systemTemp.createTempSync('agy-local-mdat-');
      addTearDown(() => tmp.deleteSync(recursive: true));

      // Place a dummy installed executable so _executable() succeeds.
      final bin =
          File(
              p.join(
                tmp.path,
                'bin',
                '1.5.20',
                Platform.isWindows ? 'antigravity.exe' : 'antigravity',
              ),
            )
            ..parent.createSync(recursive: true)
            ..writeAsStringSync('stub');
      File(p.join(tmp.path, 'bin', 'current')).writeAsStringSync('1.5.20');
      expect(bin.existsSync(), isTrue);

      var mdat = 'keychain-mdat:20261202010000Z';
      var activeEmail = 'alice@gmail.com';
      final runtime = LocalAgyRuntime(
        root: tmp.path,
        environment: () async => const {},
        runModels:
            ({
              required executable,
              required environment,
              timeout = const Duration(seconds: 60),
            }) async => (
              models: const [AgyModel('gemini-4-neon', 'Gemini 4 Neon')],
              account: activeEmail,
            ),
        probeCredential: ({required environment, required geminiDir}) async =>
            (fingerprint: mdat, email: null),
      );

      // Populate initial cached account.
      await runtime.models(refresh: true);
      final baseline = await runtime.syncCredentials();
      expect(baseline.changed, isFalse);
      expect(baseline.account, 'alice@gmail.com');

      // Keychain mdat updated, but still alice (access_token refresh): no switch.
      mdat = 'keychain-mdat:20261202020000Z';
      final refreshed = await runtime.syncCredentials();
      expect(refreshed.changed, isFalse);
      expect(refreshed.switched, isFalse);
      expect(refreshed.account, 'alice@gmail.com');

      // Keychain mdat updated AND account changed to bob: reports switch!
      mdat = 'keychain-mdat:20261202030000Z';
      activeEmail = 'bob@gmail.com';
      final switched = await runtime.syncCredentials();
      expect(switched.changed, isTrue);
      expect(switched.switched, isTrue);
      expect(switched.account, 'bob@gmail.com');
      expect(runtime.signedInAccount, 'bob@gmail.com');
    });

    test(
      'coalesces concurrent syncCredentials calls and reuses refreshed models',
      () async {
        final tmp = Directory.systemTemp.createTempSync('agy-local-coalesce-');
        addTearDown(() => tmp.deleteSync(recursive: true));

        File(
            p.join(
              tmp.path,
              'bin',
              '1.5.20',
              Platform.isWindows ? 'antigravity.exe' : 'antigravity',
            ),
          )
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('stub');
        File(p.join(tmp.path, 'bin', 'current')).writeAsStringSync('1.5.20');

        var mdat = 'keychain-mdat:20261202010000Z';
        var activeEmail = 'alice@gmail.com';
        var fetchCalls = 0;
        final runtime = LocalAgyRuntime(
          root: tmp.path,
          environment: () async => const {},
          runModels:
              ({
                required executable,
                required environment,
                timeout = const Duration(seconds: 60),
              }) async {
                fetchCalls++;
                await Future<void>.delayed(const Duration(milliseconds: 20));
                return (
                  models: [AgyModel('m-$activeEmail', activeEmail)],
                  account: activeEmail,
                );
              },
          probeCredential: ({required environment, required geminiDir}) async =>
              (fingerprint: mdat, email: null),
        );

        await runtime.models(refresh: true);
        expect(fetchCalls, 1);

        // Concurrent syncCredentials calls on switch coalesce to one fetch
        // and both callers receive the updated fingerprint.
        mdat = 'keychain-mdat:20261202020000Z';
        activeEmail = 'bob@gmail.com';
        final results = await Future.wait([
          runtime.syncCredentials(),
          runtime.syncCredentials(),
        ]);
        expect(fetchCalls, 2);
        expect(results[0].switched, isTrue);
        expect(results[1].switched, isTrue);
        expect(results[0].fingerprint, 'account:bob@gmail.com');
        expect(results[1].fingerprint, 'account:bob@gmail.com');

        // Calling models() on a metadata-only switch fetches only once.
        mdat = 'keychain-mdat:20261202030000Z';
        activeEmail = 'carol@gmail.com';
        final models = await runtime.models();
        expect(fetchCalls, 3);
        expect(models.single.id, 'm-carol@gmail.com');
      },
    );
  });
}
