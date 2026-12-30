import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:baocode/models/antigravity/antigravity_accounts_io.dart';
import 'package:baocode/models/codex/codex_accounts_io.dart';
import 'package:baocode/models/codex/codex_api.dart';
import 'package:baocode/models/codex/codex_balancer.dart';
import 'package:baocode/models/codex/codex_oauth.dart';
import 'package:baocode/models/codex/codex_service.dart';
import 'package:baocode/models/codex/codex_usage.dart';
import 'package:baocode/models/image_api.dart';
import 'package:baocode/models/image_generation_io.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/models/model_runtime.dart' show UpstreamException;
import 'package:baocode/models/proxy/model_proxy.dart';
import 'package:baocode/models/proxy/prompt_cache_key.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/models/upstream.dart';
import 'package:flutter_test/flutter_test.dart';

String jwt(Map<String, Object?> claims) {
  String part(Object json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part({'alg': 'none'})}.${part(claims)}.sig';
}

String idToken({
  String email = 'a@example.com',
  String account = 'ws-a',
  String user = 'user-a',
  String plan = 'plus',
}) => jwt({
  'email': email,
  'https://api.openai.com/auth': {
    'chatgpt_account_id': account,
    'chatgpt_user_id': user,
    'chatgpt_plan_type': plan,
  },
});

/// The shape of an OpenAI reasoning `encrypted_content` (Fernet's).
String gptSignature() {
  final payload = List<int>.filled(1 + 8 + 16 + 16 + 32, 0);
  payload[0] = 0x80;
  for (var i = 9; i < payload.length; i++) {
    payload[i] = i;
  }
  return base64Url.encode(payload).replaceAll('=', '');
}

typedef Answer = (int status, Map<String, String> headers, List<String> lines);

/// OpenAI's auth and ChatGPT's backend, on this machine.
class FakeOpenAI {
  FakeOpenAI._(this._server);

  static Future<FakeOpenAI> start() async {
    final fake = FakeOpenAI._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    fake._server.listen(fake._handle);
    return fake;
  }

  final HttpServer _server;
  final List<
    ({
      String path,
      Map<String, String> query,
      Map<String, String> headers,
      String body,
    })
  >
  requests = [];

  Answer Function(String path, Map<String, String> headers, String body) reply =
      (_, _, _) => (404, const {}, const []);

  FutureOr<Answer> Function(
    String path,
    Map<String, String> headers,
    String body,
  )?
  delayedReply;

  String get base => 'http://127.0.0.1:${_server.port}';

  CodexEndpoints endpoints({int callbackPort = 1455}) => CodexEndpoints(
    auth: base,
    backend: '$base/backend-api',
    callbackPort: callbackPort,
  );

  Iterable<
    ({
      String path,
      Map<String, String> query,
      Map<String, String> headers,
      String body,
    })
  >
  to(String path) => requests.where((r) => r.path == path);

  Future<void> _handle(HttpRequest request) async {
    final body = await utf8.decodeStream(request);
    final headers = <String, String>{};
    request.headers.forEach((name, values) => headers[name] = values.join(','));
    requests.add((
      path: request.uri.path,
      query: request.uri.queryParameters,
      headers: headers,
      body: body,
    ));
    final Answer answer =
        await (delayedReply?.call(request.uri.path, headers, body) ??
            reply(request.uri.path, headers, body));
    final (status, answerHeaders, lines) = answer;
    request.response.statusCode = status;
    answerHeaders.forEach(request.response.headers.set);
    for (final line in lines) {
      request.response.write('$line\n');
    }
    await request.response.close();
  }

  Future<void> close() => _server.close(force: true);
}

Answer tokens(String access, {String? refresh, String? id}) => (
  200,
  const {},
  [
    jsonEncode({
      'access_token': access,
      'refresh_token': ?refresh,
      'id_token': ?id,
      'expires_in': 3600,
    }),
  ],
);

Map<String, String> form(String body) => Uri.splitQueryString(body);

const _stream = [
  'data: {"type":"response.created","response":{"id":"resp_1","model":"gpt-5"}}',
  '',
  'data: {"type":"response.output_text.delta","delta":"hi","output_index":0}',
  'data: {"type":"response.completed","response":{"usage":{"input_tokens":5,"output_tokens":1}}}',
];

void main() {
  final now = DateTime(2026, 10, 10, 12);

  group('sign-in', () {
    test('PKCE: the challenge is the S256 of the verifier', () {
      final pkce = CodexPkce.generate(Random(1));
      expect(pkce.verifier, matches(RegExp(r'^[A-Za-z0-9_-]{128}$')));
      expect(pkce.challenge, CodexPkce.challengeOf(pkce.verifier));
      // RFC 7636's example.
      expect(
        CodexPkce.challengeOf('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
        'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
      );
    });

    test('the authorize URL is the Codex CLI\'s', () {
      final url = codexAuthorizeUrl(
        const CodexEndpoints(),
        state: 's',
        challenge: 'c',
      );
      expect(url.origin, 'https://auth.openai.com');
      expect(url.path, '/oauth/authorize');
      expect(url.queryParameters, {
        'client_id': codexClientId,
        'response_type': 'code',
        'redirect_uri': 'http://localhost:1455/auth/callback',
        'scope': 'openid email profile offline_access',
        'state': 's',
        'code_challenge': 'c',
        'code_challenge_method': 'S256',
        'prompt': 'login',
        'id_token_add_organizations': 'true',
        'codex_cli_simplified_flow': 'true',
      });
    });

    test('who an ID token is of; the same key signing in again', () {
      final identity = CodexIdentity.fromIdToken(idToken());
      expect(identity.email, 'a@example.com');
      expect(identity.accountId, 'ws-a');
      expect(identity.userId, 'user-a');
      expect(identity.plan, 'plus');
      expect(identity.key, matches(RegExp(r'^[0-9a-f]{12}$')));
      expect(CodexIdentity.fromIdToken(idToken()).key, identity.key);
      expect(
        CodexIdentity.fromIdToken(idToken(account: 'ws-b')).key,
        isNot(identity.key),
      );
      expect(CodexIdentity.fromIdToken('nonsense').email, isNull);
    });

    test('tokens expire as told, else as the JWT says', () {
      final told = CodexTokens.fromJson({
        'access_token': 'a',
        'refresh_token': 'r',
        'expires_in': 60,
      }, now)!;
      expect(told.refresh, 'r');
      expect(told.expiresAt, now.add(const Duration(minutes: 1)));
      final exp = now.add(const Duration(hours: 5));
      final fromJwt = CodexTokens.fromJson({
        'access_token': jwt({'exp': exp.millisecondsSinceEpoch ~/ 1000}),
      }, now)!;
      expect(fromJwt.expiresAt, exp);
      expect(CodexTokens.fromJson({'refresh_token': 'r'}, now), isNull);
    });
  });

  group('quota', () {
    test('as /wham/usage answers', () {
      final usage = CodexUsage.fromJson({
        'plan_type': 'pro',
        'rate_limit': {
          'allowed': true,
          'limit_reached': false,
          'primary_window': {
            'used_percent': 42,
            'limit_window_seconds': 18000,
            'reset_after_seconds': 600,
          },
          'secondary_window': {
            'used_percent': 100,
            'limit_window_seconds': 604800,
            'reset_at':
                now.add(const Duration(days: 2)).millisecondsSinceEpoch ~/ 1000,
          },
        },
        'credits': {'has_credits': true, 'balance': '12.5'},
      }, now);
      expect(usage.plan, 'pro');
      expect(usage.primary!.usedPercent, 42);
      expect(usage.primary!.minutes, 300);
      expect(usage.primary!.resetsAt, now.add(const Duration(minutes: 10)));
      expect(usage.secondary!.minutes, 10080);
      expect(usage.mostUsed, 100);
      expect(usage.credits, '12.5');
      // The week used up: until it starts over.
      expect(usage.limitedUntil, now.add(const Duration(days: 2)));
      expect(usage.resetCredits, isNull);
      // Worth a reset credit: not five hours, which start over soon.
      expect(usage.usedUp(now), isTrue);
    });

    test('a server limit uses the reset of the exhausted windows', () {
      final short = now.add(const Duration(minutes: 10));
      final week = now.add(const Duration(days: 2));
      CodexUsage usage(double hoursUsed, double weekUsed) => CodexUsage(
        at: now,
        limitReached: true,
        primary: CodexWindow(usedPercent: hoursUsed, resetsAt: short),
        secondary: CodexWindow(usedPercent: weekUsed, resetsAt: week),
      );

      expect(usage(100, 40).limitedUntil, short);
      expect(usage(40, 100).limitedUntil, week);
      expect(usage(100, 100).limitedUntil, week);
      // No window explains the rejection: keep the conservative deadline.
      expect(usage(99, 40).limitedUntil, week);
    });

    test('extra credits relax a full five-hour window only when opted in', () {
      CodexUsage fiveHoursFull({
        bool allowed = true,
        bool limitReached = false,
        int? primaryMinutes = 300,
        int resetAfterSeconds = 600,
        double secondaryUsed = 40,
        Map<String, Object?>? credits = const {
          'has_credits': true,
          'balance': '12.5',
        },
      }) => CodexUsage.fromJson({
        'plan_type': 'plus',
        'rate_limit': {
          'allowed': allowed,
          'limit_reached': limitReached,
          'primary_window': {
            'used_percent': 100,
            if (primaryMinutes != null)
              'limit_window_seconds': primaryMinutes * 60,
            'reset_after_seconds': resetAfterSeconds,
          },
          'secondary_window': {
            'used_percent': secondaryUsed,
            'limit_window_seconds': 604800,
            'reset_after_seconds': 2 * 86400,
          },
        },
        'credits': ?credits,
      }, now);

      final withCredits = fiveHoursFull();
      expect(withCredits.hasCredits, isTrue);
      // Default off: still excluded locally until five-hour reset.
      expect(withCredits.limitedUntil, now.add(const Duration(minutes: 10)));
      expect(
        withCredits.limitedUntilWhen(useCreditsAfterFiveHours: true),
        isNull,
      );

      final unlimited = fiveHoursFull(credits: const {'unlimited': true});
      expect(unlimited.hasCredits, isTrue);
      expect(
        unlimited.limitedUntilWhen(useCreditsAfterFiveHours: true),
        isNull,
      );

      // Missing, zero, or negative credits do not relax the limit.
      for (final empty in <Map<String, Object?>?>[
        null,
        const {'has_credits': false, 'balance': '12.5'},
        const {'has_credits': true, 'balance': '0'},
        const {'has_credits': true, 'balance': '-1'},
      ]) {
        final usage = fiveHoursFull(credits: empty);
        expect(usage.hasCredits, isFalse);
        expect(
          usage.limitedUntilWhen(useCreditsAfterFiveHours: true),
          now.add(const Duration(minutes: 10)),
        );
      }

      // Server rejection and full weekly window still block.
      expect(
        fiveHoursFull(allowed: false)
            .limitedUntilWhen(useCreditsAfterFiveHours: true),
        now.add(const Duration(minutes: 10)),
      );
      expect(
        fiveHoursFull(limitReached: true)
            .limitedUntilWhen(useCreditsAfterFiveHours: true),
        now.add(const Duration(minutes: 10)),
      );
      expect(
        fiveHoursFull(secondaryUsed: 100)
            .limitedUntilWhen(useCreditsAfterFiveHours: true),
        now.add(const Duration(days: 2)),
      );

      // Without window minutes, falls back to reset duration from snapshot time.
      expect(
        fiveHoursFull(
          primaryMinutes: null,
          resetAfterSeconds: 3 * 3600,
        ).limitedUntilWhen(useCreditsAfterFiveHours: true),
        isNull,
      );
      expect(
        fiveHoursFull(
          primaryMinutes: null,
          resetAfterSeconds: 6 * 3600,
        ).limitedUntilWhen(useCreditsAfterFiveHours: true),
        now.add(const Duration(hours: 6)),
      );
    });

    test('reset credits: their count, those that can be used', () {
      CodexUsage usage(int minutes) => CodexUsage.fromJson({
        'rate_limit': {
          'primary_window': {
            'used_percent': 100,
            'limit_window_seconds': minutes * 60,
            'reset_after_seconds': 600,
          },
        },
        'rate_limit_reset_credits': {
          'available_count': 2,
          'applicable_available_count': 0,
        },
      }, now);
      expect(usage(300).resetCredits, 2);
      expect(usage(300).usedUp(now), isFalse);
      expect(usage(300).usedUp(now, fiveHours: true), isTrue);
      expect(usage(43200).usedUp(now), isTrue);
      expect(usage(300).withResetCredits(1).resetCredits, 1);

      final later = now.add(const Duration(days: 3)).toUtc();
      final sooner = now.add(const Duration(days: 1)).toUtc();
      final credits = CodexResetCredit.listFromJson({
        'available_count': 2,
        'credits': [
          {
            'id': 'c1',
            'reset_type': 'codex_rate_limits',
            'status': 'available',
            'granted_at': '2026-10-01T00:00:00Z',
            'consumable_until': later.toIso8601String(),
          },
          {
            'id': 'c2',
            'reset_type': 'codex_rate_limits',
            'status': 'available',
            'expires_at': sooner.toIso8601String(),
          },
          {
            'id': 'used',
            'reset_type': 'codex_rate_limits',
            'status': 'redeemed',
            'expires_at': later.toIso8601String(),
          },
          {
            'id': 'other',
            'reset_type': 'something_else',
            'status': 'available',
          },
          {
            'id': 'expired',
            'reset_type': 'codex_rate_limits',
            'status': 'available',
            'expires_at': now
                .subtract(const Duration(hours: 1))
                .toUtc()
                .toIso8601String(),
          },
        ],
      }, now);
      expect(credits.map((c) => c.id), ['c2', 'c1']);
      expect(credits.last.expiresAt, later);
      expect(credits.last.grantedAt, DateTime.utc(2026, 10));
    });

    test('as a reply\'s headers tell, over what was known', () {
      final previous = CodexUsage.fromJson({
        'plan_type': 'plus',
        'rate_limit': {
          'secondary_window': {'used_percent': 10},
        },
      }, now);
      final headers = {
        'x-codex-primary-used-percent': '55.5',
        'x-codex-primary-window-minutes': '300',
        'x-codex-primary-reset-after-seconds': '120',
      };
      final usage = CodexUsage.fromHeaders(
        (name) => headers[name],
        now,
        previous: previous,
      )!;
      expect(usage.primary!.usedPercent, 55.5);
      expect(usage.primary!.resetsAt, now.add(const Duration(minutes: 2)));
      expect(usage.secondary!.usedPercent, 10);
      expect(usage.plan, 'plus');
      expect(usage.limitedUntil, isNull);
      expect(CodexUsage.fromHeaders((_) => null, now), isNull);
    });

    test('a usage limit reached, as an answer or an event', () {
      final at = now.add(const Duration(hours: 3));
      expect(
        codexLimitReset(
          429,
          jsonEncode({
            'error': {
              'type': 'usage_limit_reached',
              'resets_at': at.millisecondsSinceEpoch ~/ 1000,
            },
          }),
          now,
        ),
        at,
      );
      expect(
        codexLimitResetOf({
          'type': 'response.failed',
          'response': {
            'error': {'code': 'usage_limit_reached', 'resets_in_seconds': 30},
          },
        }, now),
        now.add(const Duration(seconds: 30)),
      );
      expect(
        codexLimitReset(429, '{"error":{"type":"usage_limit_reached"}}', now),
        now.add(const Duration(minutes: 5)),
      );
      expect(codexLimitReset(429, '{"error":{"type":"other"}}', now), isNull);
      expect(codexLimitReset(429, 'not json', now), isNull);
    });
  });

  group('balance', () {
    const a = ProviderAccount(id: 'a');
    const b = ProviderAccount(id: 'b');
    const c = ProviderAccount(id: 'c');

    test('round robin takes turns; a conversation stays where it went', () {
      final balancer = CodexBalancer();
      final picks = [
        for (var i = 0; i < 4; i++)
          balancer.pick('p', [a, b, c], AccountBalance.roundRobin)!.id,
      ];
      expect(picks, ['a', 'b', 'c', 'a']);
      final first = balancer.pick(
        'p',
        [a, b, c],
        AccountBalance.roundRobin,
        session: 's',
      );
      for (var i = 0; i < 3; i++) {
        expect(
          balancer.pick(
            'p',
            [a, b, c],
            AccountBalance.roundRobin,
            session: 's',
          ),
          first,
        );
      }
      // Its account gone: another, kept from then on.
      final others = [a, b, c].where((x) => x != first).toList();
      final moved = balancer.pick(
        'p',
        others,
        AccountBalance.roundRobin,
        session: 's',
      );
      expect(others, contains(moved));
      expect(
        balancer.pick('p', [a, b, c], AccountBalance.roundRobin, session: 's'),
        moved,
      );
      balancer.forget('p', moved!.id);
      expect(
        balancer.pick('p', [a, b, c], AccountBalance.roundRobin, session: 't'),
        isNotNull,
      );
    });

    test('fill first takes the first that can', () {
      final balancer = CodexBalancer();
      expect(balancer.pick('p', [a, b], AccountBalance.fillFirst), a);
      expect(
        balancer.pick('p', [a, b], AccountBalance.fillFirst, session: 's'),
        a,
      );
      expect(
        balancer.pick('p', [b, c], AccountBalance.fillFirst, session: 's'),
        b,
      );
      expect(balancer.pick('p', [], AccountBalance.fillFirst), isNull);
    });

    test('most remaining takes the least used, unknown as unused', () {
      final balancer = CodexBalancer();
      final used = {'a': 80.0, 'b': 20.0};
      expect(
        balancer.pick(
          'p',
          [a, b],
          AccountBalance.mostRemaining,
          used: (x) => used[x.id],
        ),
        b,
      );
      expect(
        balancer.pick(
          'p',
          [a, b, c],
          AccountBalance.mostRemaining,
          used: (x) => used[x.id],
        ),
        c,
      );
    });

    test('a provider keeps its accounts and balance', () {
      final provider = ModelProvider(
        id: 'cx',
        name: 'ChatGPT',
        protocol: ProviderProtocol.codex,
        balance: AccountBalance.mostRemaining,
        useCreditsAfterFiveHours: true,
        accounts: const [
          ProviderAccount(id: 'a', email: 'a@x', plan: 'plus', accountId: 'w'),
          ProviderAccount(id: 'b', enabled: false),
        ],
      );
      final again = ModelProvider.fromJson(
        jsonDecode(jsonEncode(provider.toJson())) as Map<String, Object?>,
      )!;
      expect(again.protocol, ProviderProtocol.codex);
      expect(again.balance, AccountBalance.mostRemaining);
      expect(again.useCreditsAfterFiveHours, isTrue);
      expect(again.accounts, provider.accounts);
      expect(again.connected, isTrue);
      expect(again.host, 'chatgpt.com');
      expect(provider.copyWith(accounts: const []).connected, isFalse);
      expect(AccountBalance.parse('nonsense'), AccountBalance.roundRobin);
    });
  });

  group('requests', () {
    test('as the backend takes them', () {
      final request = prepareCodexRequest({
        'model': 'gpt-5',
        'stream': false,
        'service_tier': 'auto',
        'max_output_tokens': 100,
        'temperature': 1,
        'previous_response_id': 'r',
        'tools': [
          {'type': 'web_search'},
        ],
      });
      expect(request['instructions'], '');
      expect(request['stream'], isTrue);
      expect(request['store'], isFalse);
      expect(request.containsKey('service_tier'), isFalse);
      expect(request.containsKey('max_output_tokens'), isFalse);
      expect(request.containsKey('temperature'), isFalse);
      expect(request.containsKey('previous_response_id'), isFalse);
      expect(request['include'], [
        'reasoning.encrypted_content',
        'web_search_call.action.sources',
      ]);
      expect(
        prepareCodexRequest({'service_tier': 'priority'})['service_tier'],
        'priority',
      );
    });

    test('Persistent and Ultra normalize reasoning effort without touching instructions', () {
      final request = prepareCodexRequest({
        'instructions': 'Be brief.',
        'reasoning': const {'effort': 'persistent', 'summary': 'detailed'},
      });
      expect(request['reasoning'], {
        'effort': 'disabled',
        'summary': 'detailed',
      });
      expect(request['instructions'], 'Be brief.');

      final capitalized = prepareCodexRequest({
        'reasoning': const {'effort': 'Persistent', 'summary': 'auto'},
      });
      expect(capitalized['reasoning'], {
        'effort': 'disabled',
        'summary': 'auto',
      });
      expect(capitalized['instructions'], '');

      expect(
        prepareCodexRequest(
          {
            'reasoning': const {'effort': 'ultra', 'summary': 'auto'},
          },
          supportedEfforts: const ['low', 'high', 'max', 'persistent', 'ultra'],
        )['reasoning'],
        {'effort': 'max', 'summary': 'auto'},
      );
      expect(
        prepareCodexRequest(
          {
            'reasoning': const {'effort': 'ultra'},
          },
          supportedEfforts: const ['low', 'high', 'xhigh', 'ultra'],
        )['reasoning'],
        {'effort': 'xhigh'},
      );
      expect(
        prepareCodexRequest({
          'reasoning': const {'effort': 'ultra'},
        })['reasoning'],
        {'effort': 'medium'},
      );
    });

    test('reasoning items are dropped for another account', () {
      final request = <String, Object?>{
        'input': [
          {'type': 'message', 'role': 'user'},
          {'type': 'reasoning', 'encrypted_content': 'x'},
        ],
      };
      expect(stripReasoningItems(request), isTrue);
      expect(request['input'], [
        {'type': 'message', 'role': 'user'},
      ]);
      expect(stripReasoningItems(request), isFalse);
      expect(
        isInvalidEncryptedContent(
          '{"error":{"code":"invalid_encrypted_content"}}',
        ),
        isTrue,
      );
    });

    test("baocode.dev's Codex version, none where it has none", () {
      expect(parseCodexVersion('{"clientVersion": " 0.170.0 "}'), '0.170.0');
      expect(parseCodexVersion('{"clientVersion": ""}'), isNull);
      expect(parseCodexVersion('{"clientVersion": 170}'), isNull);
      expect(parseCodexVersion('<html>'), isNull);
    });

    test('the models it lists, with their efforts', () {
      final models = parseCodexModels({
        'models': [
          {
            'slug': 'gpt-5.5',
            'display_name': 'GPT-5.5',
            'context_window': 272000,
            'visibility': 'list',
            'supported_reasoning_levels': [
              {'effort': 'low'},
              {'effort': 'high'},
              {'effort': 'persistent'},
              {'effort': 'ultra'},
            ],
            'input_modalities': ['text', 'image'],
          },
          {'slug': 'hidden', 'visibility': 'hide'},
          {'slug': 'internal', 'supported_in_api': false},
          {'slug': 'gpt-5.5'},
        ],
      });
      expect(models.map((m) => m.id), ['gpt-5.5']);
      final model = models.single;
      expect(model.label, 'GPT-5.5');
      expect(model.contextWindow, 272000);
      expect(model.efforts, ['low', 'high', 'persistent']);
      expect(model.images, isTrue);
    });
  });

  group('accounts', () {
    late FakeOpenAI openai;
    late MemorySecretStore secrets;
    late ModelProviders providers;
    late CodexAccounts accounts;
    const a = ProviderAccount(id: 'a', email: 'a@x', accountId: 'ws-a');
    const b = ProviderAccount(id: 'b', email: 'b@x', accountId: 'ws-b');

    ModelProvider provider() => providers.provider('cx')!;

    setUp(() async {
      HttpOverrides.global = null;
      openai = await FakeOpenAI.start();
      secrets = MemorySecretStore({
        ModelProvider.accountRefFor('cx', 'a'): 'refresh-a',
        ModelProvider.accountRefFor('cx', 'b'): 'refresh-b',
      });
      providers = ModelProviders.memory(
        secrets: secrets,
        providers: [
          const ModelProvider(
            id: 'cx',
            name: 'ChatGPT',
            protocol: ProviderProtocol.codex,
            balance: AccountBalance.fillFirst,
            accounts: [a, b],
            models: [ProviderModel(id: 'gpt-5')],
          ),
        ],
      );
      accounts = CodexAccounts(
        providers: () => providers,
        endpoints: openai.endpoints(),
      );
    });

    tearDown(() async {
      accounts.close();
      await openai.close();
    });

    group('Codex images', () {
      const edits = '/backend-api/codex/images/edits';
      const generations = '/backend-api/codex/images/generations';
      const responses = '/backend-api/codex/responses';
      const success = (
        200,
        <String, String>{},
        ['{"data":[{"b64_json":"AQID"}]}'],
      );
      final edit = ImageRequest(
        prompt: 'combine',
        quality: 'high',
        size: '1536x896',
        references: [
          ImageInput(base64Decode('AQI='), mediaType: 'image/png'),
          ImageInput(base64Decode('AwQ='), mediaType: 'image/jpeg'),
        ],
      );
      late ImageGenerator generator;
      setUp(() {
        final ag = AntigravityAccounts(providers: () => providers);
        addTearDown(ag.close);
        generator = ImageGenerator(
          codex: accounts,
          antigravity: ag,
          key: (_) async => null,
        );
        openai.reply = (path, _, _) => switch (path) {
          '/oauth/token' => tokens('access'),
          edits || generations => success,
          responses => (
            200,
            const {},
            const [
              'data: {"type":"response.output_item.done","item":{"type":"image_generation_call","result":"AQID"}}',
            ],
          ),
          _ => (404, const {}, const []),
        };
      });

      Future<List<GeneratedImage>> generate(ImageRequest request) =>
          generator.generate(
            provider(),
            const ProviderModel(id: codexImageModel),
            request,
          );

      test(
        'edits send ordered JSON references; generations omit them',
        () async {
          expect((await generate(edit)).single.bytes, [1, 2, 3]);
          final sent = openai.to(edits).single;
          expect(sent.headers['content-type'], startsWith('application/json'));
          expect(jsonDecode(sent.body), {
            'model': codexImageModel,
            'prompt': 'combine',
            'size': '1536x896',
            'quality': 'high',
            'images': [
              {'image_url': 'data:image/png;base64,AQI='},
              {'image_url': 'data:image/jpeg;base64,AwQ='},
            ],
          });
          await generate(const ImageRequest(prompt: 'draw'));
          expect(jsonDecode(openai.to(generations).single.body), {
            'model': codexImageModel,
            'prompt': 'draw',
          });
          expect(openai.to(responses), isEmpty);
        },
      );

      for (final status in [400, 415, 404, 405]) {
        test(
          'unsupported edit ($status) keeps references on fallback',
          () async {
            final reply = openai.reply;
            openai.reply = (path, headers, body) => path == edits
                ? (
                    status,
                    const {},
                    status == 400
                        ? ['{"detail":"Unsupported content type"}']
                        : const [],
                  )
                : reply(path, headers, body);
            expect((await generate(edit)).single.bytes, [1, 2, 3]);
            expect(openai.to(edits), hasLength(1));
            final body = jsonDecode(openai.to(responses).single.body);
            expect(body, responsesImageBody('gpt-5', edit));
          },
        );
      }

      test('invalid parameters and unrelated 400s are not retried', () async {
        openai.reply = (path, _, _) => path == '/oauth/token'
            ? tokens('access')
            : (
                400,
                const {},
                [
                  path == edits
                      ? '{"detail":"Invalid size"}'
                      : '{"detail":"Unsupported content type"}',
                ],
              );
        for (final request in [edit, const ImageRequest(prompt: 'draw')]) {
          await expectLater(
            generate(request),
            throwsA(isA<UpstreamException>()),
          );
        }
        expect(openai.to(edits), hasLength(1));
        expect(openai.to(generations), hasLength(1));
        expect(openai.to(responses), isEmpty);
      });
    });

    test('imports with consent, deduplicates and delays refresh', () async {
      final access = jwt({
        'exp':
            DateTime.now()
                .add(const Duration(hours: 1))
                .millisecondsSinceEpoch ~/
            1000,
        'https://api.openai.com/auth': {'chatgpt_account_id': 'ws-a'},
      });
      final contents = jsonEncode({
        'auth_mode': 'chatgpt',
        'OPENAI_API_KEY': null,
        'tokens': {
          'id_token': idToken(),
          'access_token': access,
          'refresh_token': 'import-secret',
          'account_id': 'ws-a',
        },
      });
      await expectLater(
        accounts.importAccountsJson('cx', contents, confirmed: false),
        throwsA(isA<CodexException>()),
      );
      expect(provider().accounts, [a, b]);
      final results = await accounts.importAccountsJson(
        'cx',
        contents,
        confirmed: true,
      );
      final imported = results.single.account!;
      expect(await accounts.accessToken(provider(), imported), access);
      expect(openai.requests, isEmpty);
      expect(
        await secrets.read(ModelProvider.accountRefFor('cx', imported.id)),
        'import-secret',
      );
      openai.reply = (_, _, _) => tokens('new-access', refresh: 'rotated');
      expect(
        await accounts.accessToken(provider(), imported, rejected: access),
        'new-access',
      );
      final again = await accounts.importAccountsJson(
        'cx',
        contents,
        confirmed: true,
      );
      expect(again.single.account!.id, imported.id);
      expect(results.single.known, isFalse);
      expect(again.single.known, isTrue);
      expect(
        provider().accounts.where((a) => a.id == imported.id),
        hasLength(1),
      );
      expect(
        await secrets.read(ModelProvider.accountRefFor('cx', imported.id)),
        'rotated',
      );
      expect(await accounts.accessToken(provider(), imported), 'new-access');
    });

    test('imports CPA and Sub2API entries with individual failures', () async {
      final results = await accounts.importAccountsJson(
        'cx',
        jsonEncode([
          {
            'type': 'codex',
            'id_token': idToken(),
            'refresh_token': 'cpa-refresh',
          },
          {
            'platform': 'openai',
            'type': 'oauth',
            'credentials': {
              'email': 'a@example.com',
              'id_token': idToken(account: 'ws-team'),
              'chatgpt_account_id': 'ws-team',
              'refresh_token': 'sub-refresh',
            },
          },
          {'platform': 'anthropic', 'type': 'oauth', 'credentials': {}},
          {'type': 'codex', 'access_token': 'secret-access'},
        ]),
        confirmed: true,
      );
      expect(results.map((r) => r.account?.accountId), [
        'ws-a',
        'ws-team',
        null,
        null,
      ]);
      expect(results[2].error, isNotNull);
      expect(results[3].error, isNot(contains('secret-access')));
      expect(provider().accounts, hasLength(4));
      expect(openai.requests, isEmpty);
      final imported = results.first.account!;
      expect(
        await secrets.read(ModelProvider.accountRefFor('cx', imported.id)),
        'cpa-refresh',
      );
      openai.reply = (_, _, _) => tokens('refreshed', refresh: 'next');
      expect(await accounts.accessToken(provider(), imported), 'refreshed');
      expect(
        form(openai.to('/oauth/token').single.body)['refresh_token'],
        'cpa-refresh',
      );
    });

    test(
      'invalid imports do not expose credentials or change accounts',
      () async {
        await expectLater(
          accounts.importAccountsJson(
            'cx',
            'secret-invalid-json',
            confirmed: true,
          ),
          throwsA(
            isA<CodexException>().having(
              (e) => e.message,
              'message',
              isNot(contains('secret')),
            ),
          ),
        );
        for (final json in [
          {'OPENAI_API_KEY': 'secret-key'},
          {
            'tokens': {'refresh_token': 'secret-refresh'},
          },
          {
            'tokens': {
              'id_token': idToken(),
              'access_token': idToken(),
              'refresh_token': 'secret-refresh',
              'account_id': 'wrong',
            },
          },
        ]) {
          final results = await accounts.importAccountsJson(
            'cx',
            jsonEncode(json),
            confirmed: true,
          );
          expect(results.single.account, isNull);
          expect(results.single.error, isNotNull);
          expect(results.single.error, isNot(contains('secret')));
        }
        expect(provider().accounts, [a, b]);
        expect(openai.requests, isEmpty);
      },
    );

    test('a token is refreshed once at a time, its successor kept', () async {
      var n = 0;
      openai.reply = (path, _, body) {
        final token = form(body)['refresh_token']!;
        n++;
        return tokens('access-$n', refresh: '$token-next');
      };
      final both = await Future.wait([
        accounts.accessToken(provider(), a),
        accounts.accessToken(provider(), a),
      ]);
      expect(both, ['access-1', 'access-1']);
      expect(openai.to('/oauth/token'), hasLength(1));
      final sent = form(openai.to('/oauth/token').single.body);
      expect(sent['grant_type'], 'refresh_token');
      expect(sent['client_id'], codexClientId);
      expect(
        await secrets.read(ModelProvider.accountRefFor('cx', 'a')),
        'refresh-a-next',
      );
      // Held: not refreshed again, unless refused.
      expect(await accounts.accessToken(provider(), a), 'access-1');
      expect(
        await accounts.accessToken(provider(), a, rejected: 'access-1'),
        'access-2',
      );
      expect(
        form(openai.to('/oauth/token').last.body)['refresh_token'],
        'refresh-a-next',
      );
    });

    test('a refresh token refused signs the account out', () async {
      openai.reply = (_, _, _) =>
          (401, const {}, ['{"error":{"message":"refresh_token_reused"}}']);
      await expectLater(
        accounts.accessToken(provider(), a),
        throwsA(isA<CodexException>()),
      );
      expect(accounts.signedOut('cx', 'a'), isTrue);
      expect(accounts.error('cx', 'a'), contains('sign in again'));
      expect(accounts.available(provider()), [b]);
    });

    test('quota and models, asked as an account', () async {
      openai.reply = (path, headers, _) => switch (path) {
        '/oauth/token' => tokens('access'),
        '/backend-api/wham/usage' => (
          200,
          const {},
          [
            jsonEncode({
              'plan_type': 'pro',
              'rate_limit': {
                'primary_window': {'used_percent': 30},
              },
            }),
          ],
        ),
        '/backend-api/codex/models' => (
          200,
          const {},
          [
            jsonEncode({
              'models': [
                {'slug': 'gpt-5', 'visibility': 'list'},
              ],
            }),
          ],
        ),
        _ => (404, const {}, const []),
      };
      await accounts.refreshUsage(provider());
      expect(accounts.usage('cx', 'a')!.primary!.usedPercent, 30);
      expect(accounts.usage('cx', 'b')!.plan, 'pro');
      final usage = openai.to('/backend-api/wham/usage').first.headers;
      expect(usage['authorization'], 'Bearer access');
      expect(usage['originator'], codexOriginator);
      expect(usage['user-agent'], codexUserAgent());
      expect(usage['user-agent'], contains(codexClientVersion));
      expect(['ws-a', 'ws-b'], contains(usage['chatgpt-account-id']));

      final models = await accounts.listModels(provider());
      // Its pictures' model beside them, as the Codex CLI makes them.
      expect(models.map((m) => m.id), ['gpt-5', codexImageModel]);
      final asked = openai.to('/backend-api/codex/models').single;
      expect(asked.headers['chatgpt-account-id'], 'ws-a');
      expect(asked.query['client_version'], codexClientVersion);

      // A version baocode.dev says now: asked as that Codex CLI.
      codexFeed = (url) async {
        expect(url, codexVersionFeed);
        return '{"clientVersion": "0.170.0"}';
      };
      await accounts.listModels(provider());
      final newer = openai.to('/backend-api/codex/models').last;
      expect(newer.query['client_version'], '0.170.0');
      expect(newer.headers['user-agent'], contains('codex-tui/0.170.0'));
    });

    group('reset credits', () {
      const usagePath = '/backend-api/wham/usage';
      const listPath = '/backend-api/wham/rate-limit-reset-credits';
      const consumePath = '/backend-api/wham/rate-limit-reset-credits/consume';
      late int credits;
      late bool weekUsedUp;
      late bool fiveHoursUsedUp;
      var consumeStatus = 200;

      String usage() => jsonEncode({
        'rate_limit': {
          'limit_reached': weekUsedUp || fiveHoursUsedUp,
          'primary_window': {
            'used_percent': fiveHoursUsedUp ? 100 : 10,
            'limit_window_seconds': 18000,
            'reset_after_seconds': 600,
          },
          'secondary_window': {
            'used_percent': weekUsedUp ? 100 : 0,
            'limit_window_seconds': 604800,
            'reset_after_seconds': 3 * 86400,
          },
        },
        'rate_limit_reset_credits': {'available_count': credits},
      });

      String list() => jsonEncode({
        'available_count': credits,
        'credits': [
          for (var i = 0; i < credits; i++)
            {
              'id': 'c$i',
              'reset_type': 'codex_rate_limits',
              'status': 'available',
              'consumable_until': DateTime.now()
                  .add(Duration(days: i + 1))
                  .toUtc()
                  .toIso8601String(),
            },
        ],
      });

      Answer? backend(String path) => switch (path) {
        '/oauth/token' => tokens('access'),
        usagePath => (200, const {}, [usage()]),
        listPath => (200, const {}, [list()]),
        consumePath when consumeStatus != 200 => (
          consumeStatus,
          const {},
          ['{"error":{"message":"no credit"}}'],
        ),
        consumePath => () {
          credits--;
          weekUsedUp = false;
          fiveHoursUsedUp = false;
          return (
            200,
            const <String, String>{},
            ['{"code":"ok","windows_reset":2}'],
          );
        }(),
        _ => null,
      };

      setUp(() {
        credits = 2;
        weekUsedUp = true;
        fiveHoursUsedUp = false;
        consumeStatus = 200;
        openai.reply = (path, _, _) =>
            backend(path) ?? (404, const {}, const []);
      });

      Future<void> settle() async {
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      test('listed as their count is learned; one used by hand', () async {
        await accounts.refreshUsage(provider());
        await settle();
        expect(accounts.usage('cx', 'a')!.resetCredits, 2);
        expect(accounts.resetCredits('cx', 'a')!.map((c) => c.id), [
          'c0',
          'c1',
        ]);
        // Off: none used by itself.
        expect(openai.to(consumePath), isEmpty);
        expect(accounts.limitedUntil('cx', 'a'), isNotNull);

        await accounts.useResetCredit(provider(), 'a');
        final sent = openai.to(consumePath).single;
        expect(sent.headers['authorization'], 'Bearer access');
        expect(sent.headers['chatgpt-account-id'], 'ws-a');
        expect(
          (jsonDecode(sent.body) as Map)['redeem_request_id'],
          matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-')),
        );
        await settle();
        expect(accounts.limitedUntil('cx', 'a'), isNull);
        expect(accounts.usage('cx', 'a')!.resetCredits, 1);
        expect(accounts.resetCredits('cx', 'a'), hasLength(1));
        expect(accounts.resetting('cx', 'a'), isFalse);
      });

      test('one that could not be used says why', () async {
        consumeStatus = 400;
        await expectLater(
          accounts.useResetCredit(provider(), 'a'),
          throwsA(isA<CodexException>()),
        );
        expect(accounts.error('cx', 'a'), contains('no credit'));
      });

      test('on: one used by itself once the week is used up', () async {
        await providers.save(provider().copyWith(autoResetCredits: true));
        await accounts.refreshUsage(provider());
        await settle();
        // Once each: the next not till its quota shows started over.
        expect(openai.to(consumePath), hasLength(2));
        expect(accounts.limitedUntil('cx', 'a'), isNull);
        expect(accounts.usage('cx', 'a')!.resetCredits, 0);
      });

      test('five hours used up: one used only if they are to be', () async {
        weekUsedUp = false;
        fiveHoursUsedUp = true;
        await providers.save(provider().copyWith(autoResetCredits: true));
        await accounts.refreshUsage(provider());
        await settle();
        expect(openai.to(consumePath), isEmpty);

        await providers.save(provider().copyWith(resetCreditsFiveHours: true));
        await accounts.refreshUsage(provider());
        await settle();
        expect(openai.to(consumePath), hasLength(2));
        expect(accounts.limitedUntil('cx', 'a'), isNull);
      });

      test('extra credits option keeps account available locally when only five hours are full', () async {
        weekUsedUp = false;
        fiveHoursUsedUp = true;
        var allowed = true;
        var limitReached = false;
        openai.reply = (path, _, _) => switch (path) {
          '/oauth/token' => tokens('access'),
          usagePath => (
            200,
            const {},
            [
              jsonEncode({
                'rate_limit': {
                  'allowed': allowed,
                  'limit_reached': limitReached,
                  'primary_window': {
                    'used_percent': 100,
                    'limit_window_seconds': 18000,
                    'reset_after_seconds': 600,
                  },
                  'secondary_window': {
                    'used_percent': 20,
                    'limit_window_seconds': 604800,
                    'reset_after_seconds': 3 * 86400,
                  },
                },
                'credits': {'has_credits': true, 'balance': '10'},
              }),
            ],
          ),
          _ => (404, const {}, const []),
        };

        await providers.save(provider().copyWith(accounts: const [a]));
        await accounts.refreshUsage(provider());
        await settle();
        // Default off: account excluded.
        expect(accounts.available(provider()), isEmpty);

        // Opted in: account becomes available without consuming a reset credit.
        await providers.save(
          provider().copyWith(useCreditsAfterFiveHours: true),
        );
        expect(accounts.available(provider()).map((a) => a.id), ['a']);
        expect(openai.to(consumePath), isEmpty);

        // Explicit server rejection still excludes it.
        allowed = false;
        limitReached = true;
        await accounts.refreshUsage(provider());
        await settle();
        expect(accounts.available(provider()), isEmpty);

        // Explicit 429 cooldown also still excludes it even when server allows.
        allowed = true;
        limitReached = false;
        await accounts.refreshUsage(provider());
        await settle();
        expect(accounts.available(provider()).map((a) => a.id), ['a']);
        accounts.markLimited(
          provider(),
          a,
          DateTime.now().add(const Duration(minutes: 5)),
        );
        expect(accounts.available(provider()), isEmpty);
      });

      test('on: a request out of quota goes on, a credit used', () async {
        await providers.save(provider().copyWith(autoResetCredits: true));
        openai.reply = (path, headers, _) {
          if (backend(path) case final answer?) return answer;
          return weekUsedUp
              ? (
                  429,
                  const {},
                  [
                    jsonEncode({
                      'error': {
                        'type': 'usage_limit_reached',
                        'resets_in_seconds': 3 * 86400,
                      },
                    }),
                  ],
                )
              : (200, const {}, _stream);
        };
        final (status, _) = await accounts.post(
          provider(),
          const CodexEndpoints().responses.replace(
            scheme: 'http',
            host: '127.0.0.1',
            port: Uri.parse(openai.base).port,
            path: '/backend-api/codex/responses',
          ),
          utf8.encode('{}'),
          contentType: ContentType.json,
        );
        expect(status, 200);
        expect(openai.to(consumePath), hasLength(1));
        // Went on the account the credit was used for.
        expect(
          openai
              .to('/backend-api/codex/responses')
              .map((r) => r.headers['chatgpt-account-id']),
          ['ws-a', 'ws-a'],
        );
      });
    });

    group('usage refresh', () {
      const usagePath = '/backend-api/wham/usage';
      late DateTime clock;

      Answer quota(num percent) => (
        200,
        const {},
        [
          jsonEncode({
            'rate_limit': {
              'primary_window': {'used_percent': percent},
            },
          }),
        ],
      );

      setUp(() {
        clock = now;
        accounts = CodexAccounts(
          providers: () => providers,
          endpoints: openai.endpoints(),
          now: () => clock,
        );
        openai.reply = (path, _, _) =>
            path == '/oauth/token' ? tokens('access') : quota(30);
      });

      test(
        'refreshing one account leaves every other account untouched',
        () async {
          accounts.markError(provider(), a, 'Keep this account error.');
          await accounts.refreshAccountUsage(provider(), 'b');
          expect(
            openai.to(usagePath).map((r) => r.headers['chatgpt-account-id']),
            ['ws-b'],
          );
          expect(openai.to('/oauth/token'), hasLength(1));
          expect(
            form(openai.to('/oauth/token').single.body)['refresh_token'],
            'refresh-b',
          );
          expect(accounts.usage('cx', 'a'), isNull);
          expect(accounts.error('cx', 'a'), 'Keep this account error.');
          expect(accounts.usage('cx', 'b')!.mostUsed, 30);
          expect(
            await secrets.read(ModelProvider.accountRefFor('cx', 'a')),
            'refresh-a',
          );
          expect(provider().accounts, [a, b]);
        },
      );

      test(
        'a refused refresh token affects only the selected account',
        () async {
          openai.reply = (_, _, _) =>
              (401, const {}, ['{"error":{"message":"refresh_token_reused"}}']);
          await accounts.refreshAccountUsage(provider(), 'b');
          expect(accounts.signedOut('cx', 'b'), isTrue);
          expect(accounts.error('cx', 'b'), contains('refresh_token_reused'));
          expect(accounts.signedOut('cx', 'a'), isFalse);
          expect(accounts.error('cx', 'a'), isNull);
          expect(accounts.available(provider()), [a]);
          expect(openai.to('/oauth/token'), hasLength(1));
          expect(
            form(openai.to('/oauth/token').single.body)['refresh_token'],
            'refresh-b',
          );
          expect(openai.to(usagePath), isEmpty);
          expect(
            await secrets.read(ModelProvider.accountRefFor('cx', 'a')),
            'refresh-a',
          );
        },
      );

      test('a missing account does not cause any request', () async {
        await accounts.refreshAccountUsage(provider(), 'missing');
        expect(openai.requests, isEmpty);
      });

      test('single account refresh honors the cache unless forced', () async {
        await accounts.refreshAccountUsage(provider(), 'a', force: false);
        await accounts.refreshAccountUsage(provider(), 'a', force: false);
        expect(openai.to(usagePath), hasLength(1));
        await accounts.refreshAccountUsage(provider(), 'a');
        expect(openai.to(usagePath), hasLength(2));
        expect(accounts.usage('cx', 'b'), isNull);
      });

      test(
        'single and all account refreshes share an in-flight request',
        () async {
          final received = Completer<void>();
          final answer = Completer<Answer>();
          openai.delayedReply = (path, _, _) {
            if (path == '/oauth/token') return tokens('access');
            if (!received.isCompleted) received.complete();
            return answer.future;
          };
          final first = accounts.refreshAccountUsage(provider(), 'b');
          await received.future;
          final second = accounts.refreshAccountUsage(provider(), 'b');
          final all = accounts.refreshUsage(provider());
          answer.complete(quota(30));
          await Future.wait([first, second, all]);
          expect(
            openai.to(usagePath).map((r) => r.headers['chatgpt-account-id']),
            unorderedEquals(['ws-a', 'ws-b']),
          );
          expect(openai.to('/oauth/token'), hasLength(2));
        },
      );

      test(
        'concurrent forced and automatic refreshes share each account',
        () async {
          final received = Completer<void>();
          final answer = Completer<Answer>();
          var asked = 0;
          openai.delayedReply = (path, _, _) {
            if (path == '/oauth/token') return tokens('access');
            if (++asked == 2) received.complete();
            return answer.future;
          };
          final first = accounts.refreshUsage(provider());
          await received.future;
          final second = accounts.refreshUsage(provider());
          final automatic = accounts.refreshUsage(provider(), force: false);
          answer.complete(quota(30));
          await Future.wait([first, second, automatic]);
          expect(openai.to(usagePath), hasLength(2));
          expect(accounts.usage('cx', 'a')!.mostUsed, 30);
          expect(accounts.usage('cx', 'b')!.mostUsed, 30);
        },
      );

      test(
        'automatic refreshes wait five minutes; default stays forced',
        () async {
          await accounts.refreshUsage(provider(), force: false);
          await accounts.refreshUsage(provider(), force: false);
          expect(openai.to(usagePath), hasLength(2));
          clock = clock.add(const Duration(minutes: 4, seconds: 59));
          await accounts.refreshUsage(provider(), force: false);
          expect(openai.to(usagePath), hasLength(2));
          clock = clock.add(const Duration(seconds: 1));
          await accounts.refreshUsage(provider(), force: false);
          expect(openai.to(usagePath), hasLength(4));
          await accounts.refreshUsage(provider());
          expect(openai.to(usagePath), hasLength(6));
          await accounts.refreshUsage(provider(), force: false);
          expect(openai.to(usagePath), hasLength(6));
        },
      );

      test(
        'header snapshots are fresh independently for each account',
        () async {
          accounts.record(
            provider(),
            a,
            (name) => name == 'x-codex-primary-used-percent' ? '55' : null,
          );
          await accounts.refreshUsage(provider(), force: false);
          expect(openai.to(usagePath), hasLength(1));
          expect(
            openai.to(usagePath).single.headers['chatgpt-account-id'],
            'ws-b',
          );
          expect(accounts.usage('cx', 'a')!.mostUsed, 55);
          clock = clock.add(const Duration(minutes: 4));
          accounts.record(
            provider(),
            b,
            (name) => name == 'x-codex-primary-used-percent' ? '20' : null,
          );
          clock = clock.add(const Duration(minutes: 1));
          await accounts.refreshUsage(provider(), force: false);
          expect(openai.to(usagePath), hasLength(2));
          expect(
            openai.to(usagePath).last.headers['chatgpt-account-id'],
            'ws-a',
          );
          expect(accounts.usage('cx', 'b')!.mostUsed, 20);
        },
      );

      test('failed attempts cool down, but forced refreshes retry', () async {
        openai.reply = (path, _, _) => path == '/oauth/token'
            ? tokens('access')
            : (503, const {}, ['{"error":{"message":"unavailable"}}']);
        await accounts.refreshUsage(provider(), force: false);
        expect(accounts.error('cx', 'a'), contains('unavailable'));
        await accounts.refreshUsage(provider(), force: false);
        expect(openai.to(usagePath), hasLength(2));
        clock = clock.add(const Duration(minutes: 4, seconds: 59));
        await accounts.refreshUsage(provider(), force: false);
        expect(openai.to(usagePath), hasLength(2));
        await accounts.refreshUsage(provider());
        expect(openai.to(usagePath), hasLength(4));
        clock = clock.add(const Duration(minutes: 5));
        openai.reply = (_, _, _) => quota(40);
        await accounts.refreshUsage(provider(), force: false);
        expect(openai.to(usagePath), hasLength(6));
        expect(accounts.error('cx', 'a'), isNull);
        expect(accounts.usage('cx', 'a')!.mostUsed, 40);
      });

      test('a window started over is asked again, once', () async {
        openai.reply = (path, _, _) => path == '/oauth/token'
            ? tokens('access')
            : (
                200,
                const {},
                [
                  jsonEncode({
                    'rate_limit': {
                      'primary_window': {
                        'used_percent': 100,
                        'reset_after_seconds': 60,
                      },
                    },
                  }),
                ],
              );
        await accounts.refreshUsage(provider(), force: false);
        expect(openai.to(usagePath), hasLength(2));
        clock = clock.add(const Duration(seconds: 59));
        await accounts.refreshUsage(provider(), force: false);
        expect(openai.to(usagePath), hasLength(2));
        // Before five minutes are up: it has started over.
        clock = clock.add(const Duration(seconds: 2));
        openai.reply = (_, _, _) => quota(0);
        await accounts.refreshUsage(provider(), force: false);
        expect(openai.to(usagePath), hasLength(4));
        expect(accounts.usage('cx', 'a')!.mostUsed, 0);
        await accounts.refreshUsage(provider(), force: false);
        expect(openai.to(usagePath), hasLength(4));
      });

      test('back as the first account in use is', () async {
        expect(accounts.backAt(provider()), isNull);
        final soon = clock.add(const Duration(hours: 1));
        final later = clock.add(const Duration(hours: 3));
        accounts.markLimited(provider(), a, later);
        // One can still take a request.
        expect(accounts.backAt(provider()), isNull);
        accounts.markLimited(provider(), b, soon);
        expect(accounts.backAt(provider()), soon);
        // One not in use is not waited for.
        await providers.save(
          provider().copyWith(accounts: [a, b.copyWith(enabled: false)]),
        );
        expect(accounts.backAt(provider()), later);
        clock = later;
        expect(accounts.backAt(provider()), isNull);
      });

      test('a conversation is shown the account it is kept on', () async {
        await providers.save(
          provider().copyWith(balance: AccountBalance.roundRobin),
        );
        // Asking does not take a turn: the next is still the first.
        expect(accounts.accountFor(provider()), a);
        expect(accounts.accountFor(provider()), a);
        accounts.pick(provider());
        expect(
          accounts.pick(provider(), session: promptCacheKeyOf('s'))?.id,
          'b',
        );
        expect(accounts.accountFor(provider(), session: 's'), b);
        expect(accounts.accountFor(provider(), session: 't'), a);
        accounts.markLimited(
          provider(),
          b,
          clock.add(const Duration(hours: 1)),
        );
        expect(accounts.accountFor(provider(), session: 's'), a);
      });

      test(
        'providers with the same account ids do not share refreshes',
        () async {
          await providers.save(
            const ModelProvider(
              id: 'other',
              name: 'Other ChatGPT',
              protocol: ProviderProtocol.codex,
              accounts: [a, b],
            ),
          );
          await secrets.write(
            ModelProvider.accountRefFor('other', 'a'),
            'other-a',
          );
          await secrets.write(
            ModelProvider.accountRefFor('other', 'b'),
            'other-b',
          );
          await Future.wait([
            accounts.refreshUsage(provider(), force: false),
            accounts.refreshUsage(providers.provider('other')!, force: false),
          ]);
          expect(openai.to(usagePath), hasLength(4));
          expect(accounts.usage('other', 'a')!.mostUsed, 30);
          expect(accounts.usage('cx', 'a')!.mostUsed, 30);
        },
      );

      for (final succeeds in [true, false]) {
        test(
          'a late ${succeeds ? 'answer' : 'error'} keeps newer headers',
          () async {
            final received = Completer<void>();
            final answer = Completer<Answer>();
            openai.delayedReply = (path, _, _) {
              if (path == '/oauth/token') return tokens('access');
              received.complete();
              return answer.future;
            };
            final running = accounts.refreshUsage(
              provider().copyWith(accounts: [a]),
            );
            await received.future;
            // The clock deliberately has not advanced: arrival order matters.
            accounts.record(
              provider(),
              a,
              (name) => name == 'x-codex-primary-used-percent' ? '75' : null,
            );
            final snapshot = accounts.usage('cx', 'a');
            accounts.markError(provider(), a, 'newer error');
            final until = clock.add(const Duration(hours: 1));
            accounts.markLimited(provider(), a, until);
            answer.complete(
              succeeds
                  ? quota(10)
                  : (503, const <String, String>{}, ['failed']),
            );
            await running;
            expect(accounts.usage('cx', 'a'), same(snapshot));
            expect(accounts.error('cx', 'a'), 'newer error');
            expect(accounts.limitedUntil('cx', 'a'), until);
          },
        );
      }

      for (final stage in ['usage', 'token']) {
        for (final succeeds in [true, false]) {
          test(
            'removal invalidates a pending $stage ${succeeds ? 'answer' : 'error'}',
            () async {
              final received = Completer<void>();
              final answer = Completer<Answer>();
              openai.delayedReply = (path, _, _) {
                if (stage == 'usage' && path == '/oauth/token') {
                  return tokens('access');
                }
                received.complete();
                return answer.future;
              };
              final stale = provider().copyWith(accounts: [a]);
              final running = accounts.refreshUsage(stale, force: false);
              await received.future;
              await accounts.removeAccount('cx', 'a');
              answer.complete(
                succeeds
                    ? stage == 'token'
                          ? tokens('old-access', refresh: 'old-refresh')
                          : quota(10)
                    : (403, const <String, String>{}, ['refused']),
              );
              await running;
              await accounts.refreshUsage(stale, force: false);
              expect(accounts.usage('cx', 'a'), isNull);
              expect(accounts.error('cx', 'a'), isNull);
              expect(accounts.signedOut('cx', 'a'), isFalse);
              expect(
                await secrets.read(ModelProvider.accountRefFor('cx', 'a')),
                isNull,
              );
              expect(openai.to(usagePath), hasLength(stage == 'usage' ? 1 : 0));
            },
          );
        }
      }

      for (final stage in ['usage', 'token']) {
        for (final succeeds in [true, false]) {
          test(
            'relogin invalidates a pending $stage ${succeeds ? 'answer' : 'error'}',
            () async {
              final account = ProviderAccount(
                id: CodexIdentity.fromIdToken(idToken()).key,
                accountId: 'ws-a',
              );
              await providers.save(provider().copyWith(accounts: [account]));
              await secrets.write(
                ModelProvider.accountRefFor('cx', account.id),
                'refresh-old',
              );
              final taken = await ServerSocket.bind(
                InternetAddress.loopbackIPv4,
                0,
              );
              addTearDown(taken.close);
              accounts = CodexAccounts(
                providers: () => providers,
                endpoints: openai.endpoints(callbackPort: taken.port),
                now: () => clock,
              );
              final receivedOld = Completer<void>();
              final receivedNew = Completer<void>();
              final oldAnswer = Completer<Answer>();
              final newAnswer = Completer<Answer>();
              openai.delayedReply = (path, headers, body) {
                if (path == '/oauth/token') {
                  if (form(body)['grant_type'] == 'authorization_code') {
                    return tokens(
                      'access-new',
                      refresh: 'refresh-new',
                      id: idToken(),
                    );
                  }
                  if (stage == 'token') {
                    receivedOld.complete();
                    return oldAnswer.future;
                  }
                  return tokens('access-old');
                }
                if (headers['authorization'] == 'Bearer access-old') {
                  receivedOld.complete();
                  return oldAnswer.future;
                }
                receivedNew.complete();
                return newAnswer.future;
              };
              final old = accounts.refreshUsage(provider(), force: false);
              await receivedOld.future;
              final login = await accounts.login('cx');
              login.submit(
                'http://localhost:${taken.port}/auth/callback'
                '?code=new&state=${login.url.queryParameters['state']}',
              );
              expect((await login.result).id, account.id);
              // Login's automatic fetch must not join the old account's query.
              await receivedNew.future;
              oldAnswer.complete(
                succeeds
                    ? stage == 'token'
                          ? tokens('access-old', refresh: 'rotated-old')
                          : quota(10)
                    : (403, const <String, String>{}, ['refused']),
              );
              await old;
              final joined = accounts.refreshUsage(provider(), force: false);
              newAnswer.complete(quota(80));
              await joined;
              expect(openai.to(usagePath), hasLength(stage == 'usage' ? 2 : 1));
              expect(accounts.usage('cx', account.id)!.mostUsed, 80);
              expect(accounts.error('cx', account.id), isNull);
              expect(accounts.signedOut('cx', account.id), isFalse);
              expect(
                await accounts.accessToken(provider(), account),
                'access-new',
              );
              expect(
                await secrets.read(
                  ModelProvider.accountRefFor('cx', account.id),
                ),
                'refresh-new',
              );
            },
          );
        }
      }
    });

    test('signing in: the browser comes back, the account is added', () async {
      final port = await () async {
        final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final port = socket.port;
        await socket.close();
        return port;
      }();
      Uri? opened;
      accounts = CodexAccounts(
        providers: () => providers,
        endpoints: openai.endpoints(callbackPort: port),
        openBrowser: (url) async {
          opened = Uri.parse(url);
          return true;
        },
      );
      openai.reply = (path, _, body) => switch (path) {
        '/oauth/token' => tokens(
          'access-c',
          refresh: 'refresh-c',
          id: idToken(email: 'c@x', account: 'ws-c', user: 'user-c'),
        ),
        _ => (
          200,
          const {},
          [
            jsonEncode({
              'rate_limit': {
                'primary_window': {'used_percent': 5},
              },
            }),
          ],
        ),
      };
      final login = await accounts.login('cx');
      expect(opened, login.url);
      final state = login.url.queryParameters['state']!;
      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final wrong = await (await client.getUrl(
        Uri.parse('http://127.0.0.1:$port/auth/callback?code=x&state=nope'),
      )).close();
      expect(wrong.statusCode, 400);
      await wrong.drain<void>();

      final page = await (await client.getUrl(
        Uri.parse(
          'http://127.0.0.1:$port/auth/callback?code=c0de&state=$state',
        ),
      )).close();
      expect(page.statusCode, 200);
      await page.drain<void>();

      final account = await login.result;
      expect(account.email, 'c@x');
      expect(account.accountId, 'ws-c');
      expect(account.plan, 'plus');
      final exchanged = form(openai.to('/oauth/token').single.body);
      expect(exchanged['grant_type'], 'authorization_code');
      expect(exchanged['code'], 'c0de');
      expect(
        CodexPkce.challengeOf(exchanged['code_verifier']!),
        login.url.queryParameters['code_challenge'],
      );
      expect(provider().accounts.map((x) => x.id), ['a', 'b', account.id]);
      expect(
        await secrets.read(ModelProvider.accountRefFor('cx', account.id)),
        'refresh-c',
      );

      await accounts.removeAccount('cx', account.id);
      expect(provider().accounts, [a, b]);
      expect(
        await secrets.read(ModelProvider.accountRefFor('cx', account.id)),
        isNull,
      );
    });

    test('signing in can be cancelled', () async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      accounts = CodexAccounts(
        providers: () => providers,
        endpoints: openai.endpoints(callbackPort: port),
      );
      final login = await accounts.login('cx');
      login.cancel();
      await expectLater(login.result, throwsA(isA<CodexCancelled>()));
    });

    test('with the port taken, the address signed in to is pasted', () async {
      final taken = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(taken.close);
      accounts = CodexAccounts(
        providers: () => providers,
        endpoints: openai.endpoints(callbackPort: taken.port),
        openBrowser: (_) async => true,
      );
      openai.reply = (path, _, body) => switch (path) {
        '/oauth/token' => tokens(
          'access-c',
          refresh: 'refresh-c',
          id: idToken(email: 'c@x', account: 'ws-c', user: 'user-c'),
        ),
        _ => (200, const {}, ['{}']),
      };
      final login = await accounts.login('cx');
      expect(login.listening, isFalse);
      final state = login.url.queryParameters['state']!;
      final back = 'http://localhost:${taken.port}/auth/callback';
      expect(
        () => login.submit('$back?code=c0de'),
        throwsA(isA<CodexException>()),
      );
      expect(
        () => login.submit('$back?code=c0de&state=nope'),
        throwsA(isA<CodexException>()),
      );
      login.submit('  $back?code=c0de&state=$state  ');
      final account = await login.result;
      expect(account.email, 'c@x');
      expect(form(openai.to('/oauth/token').single.body)['code'], 'c0de');
      expect(provider().accounts.map((x) => x.id), ['a', 'b', account.id]);
    });

    test('a pasted address that says sign-in failed fails it', () async {
      final taken = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(taken.close);
      accounts = CodexAccounts(
        providers: () => providers,
        endpoints: openai.endpoints(callbackPort: taken.port),
      );
      final login = await accounts.login('cx');
      final state = login.url.queryParameters['state']!;
      login.submit(
        'http://localhost:${taken.port}/auth/callback'
        '?error=access_denied&state=$state',
      );
      await expectLater(
        login.result,
        throwsA(
          isA<CodexException>().having(
            (e) => e.message,
            'message',
            contains('access_denied'),
          ),
        ),
      );
      expect(openai.to('/oauth/token'), isEmpty);
    });

    group('through the proxy', () {
      late ModelProxy proxy;
      final errors = <String?>[];

      setUp(() {
        errors.clear();
        proxy = ModelProxy(
          provider: (id) => providers.provider(id),
          key: (_) async => null,
          onError: (_, error) => errors.add(error),
          findProxy: (_) => 'DIRECT',
          codex: accounts,
          token: 'tok',
        );
      });

      tearDown(() => proxy.close());

      Future<({int status, String text, HttpHeaders headers})> ask({
        String model = 'gpt-5(high)',
        String? serviceTier,
      }) async {
        final endpoint = await proxy.endpoint('cx');
        final client = HttpClient();
        try {
          final request = await client.postUrl(
            Uri.parse('${endpoint.baseUrl}/v1/messages'),
          );
          request.headers
            ..set('authorization', 'Bearer tok')
            ..contentType = ContentType.json;
          request.write(
            jsonEncode({
              'model': model,
              'stream': true,
              'service_tier': ?serviceTier,
              'max_tokens': 1000,
              'system': 'Be brief.',
              'messages': [
                {'role': 'user', 'content': 'hi'},
              ],
            }),
          );
          final response = await request.close();
          return (
            status: response.statusCode,
            text: await utf8.decodeStream(response),
            headers: response.headers,
          );
        } finally {
          client.close(force: true);
        }
      }

      test('goes as the Codex CLI, its quota learned from the reply', () async {
        openai.reply = (path, _, _) => switch (path) {
          '/oauth/token' => tokens('access-a'),
          _ => (
            200,
            const {
              'content-type': 'text/event-stream',
              'x-codex-primary-used-percent': '12',
              'x-codex-primary-window-minutes': '300',
            },
            _stream,
          ),
        };
        final answer = await ask();
        expect(answer.status, 200);
        expect(answer.text, contains('"text":"hi"'));
        final sent = openai.to('/backend-api/codex/responses').single;
        expect(sent.headers['authorization'], 'Bearer access-a');
        expect(sent.headers['chatgpt-account-id'], 'ws-a');
        expect(sent.headers['originator'], codexOriginator);
        expect(sent.headers['accept'], 'text/event-stream');
        final body = jsonDecode(sent.body) as Map;
        expect(body['model'], 'gpt-5');
        expect(body['reasoning'], containsPair('effort', 'high'));
        expect(body['store'], isFalse);
        expect(body['stream'], isTrue);
        expect(body['include'], ['reasoning.encrypted_content']);
        expect(body.containsKey('service_tier'), isFalse);
        expect(body.containsKey('max_output_tokens'), isFalse);
        expect(accounts.usage('cx', 'a')!.primary!.usedPercent, 12);
        expect(errors.last, isNull);
      });

      test('Persistent applies only to the selected request', () async {
        openai.reply = (path, _, _) => switch (path) {
          '/oauth/token' => tokens('access-a'),
          _ => (200, const {'content-type': 'text/event-stream'}, _stream),
        };

        for (final (suffix, tier) in const [
          ('persistent', null),
          ('persistent;fast', 'priority'),
        ]) {
          final answer = await ask(model: 'gpt-6.3-astra($suffix)');
          expect(answer.status, 200);
          final sent = openai.to('/backend-api/codex/responses').last;
          final body = jsonDecode(sent.body) as Map;
          expect(body['model'], 'gpt-6.3-astra');
          expect(body['reasoning'], {'effort': 'disabled', 'summary': 'auto'});
          expect(body['instructions'], isEmpty);
          expect(body['service_tier'], tier);
        }

        expect((await ask(model: 'gpt-6.3-astra(max)')).status, 200);
        final sent = openai.to('/backend-api/codex/responses').last;
        final body = jsonDecode(sent.body) as Map;
        expect(body['reasoning'], containsPair('effort', 'max'));
        expect(body['instructions'], isEmpty);
      });

      test('per-request Fast reaches Codex unless overridden', () async {
        openai.reply = (path, _, _) => switch (path) {
          '/oauth/token' => tokens('access-a'),
          _ => (200, const {'content-type': 'text/event-stream'}, _stream),
        };

        expect((await ask(model: 'gpt-5(high;fast)')).status, 200);
        final fast = jsonDecode(
          openai.to('/backend-api/codex/responses').last.body,
        ) as Map;
        expect(fast['model'], 'gpt-5');
        expect(fast['reasoning'], containsPair('effort', 'high'));
        expect(fast['service_tier'], 'priority');

        expect(
          (await ask(model: 'gpt-5(high;fast)', serviceTier: 'auto')).status,
          200,
        );
        expect(
          jsonDecode(openai.to('/backend-api/codex/responses').last.body)
              as Map,
          isNot(contains('service_tier')),
        );
        expect((await ask()).status, 200);
        expect(
          jsonDecode(openai.to('/backend-api/codex/responses').last.body)
              as Map,
          isNot(contains('service_tier')),
        );
      });

      test(
        'a token refused is refreshed, and the request sent again',
        () async {
          var refreshed = 0;
          openai.reply = (path, headers, _) {
            if (path == '/oauth/token') {
              refreshed++;
              return tokens('access-$refreshed');
            }
            return headers['authorization'] == 'Bearer access-1'
                ? (401, const {}, const ['{"error":{"message":"expired"}}'])
                : (200, const {}, _stream);
          };
          final answer = await ask();
          expect(answer.status, 200);
          expect(refreshed, 2);
          expect(
            openai
                .to('/backend-api/codex/responses')
                .map((r) => r.headers['authorization']),
            ['Bearer access-1', 'Bearer access-2'],
          );
        },
      );

      test('an account out of quota gives way to the next', () async {
        openai.reply = (path, headers, body) {
          if (path == '/oauth/token') {
            return tokens('access-${form(body)['refresh_token']}');
          }
          return headers['chatgpt-account-id'] == 'ws-a'
              ? (
                  429,
                  const {},
                  [
                    jsonEncode({
                      'error': {
                        'type': 'usage_limit_reached',
                        'message': 'You have hit your usage limit.',
                        'resets_in_seconds': 7200,
                      },
                    }),
                  ],
                )
              : (200, const {}, _stream);
        };
        final answer = await ask();
        // The accounts here keep the real time: two hours from the reply.
        final resets = DateTime.now().add(const Duration(hours: 2));
        expect(answer.status, 200);
        expect(
          openai
              .to('/backend-api/codex/responses')
              .map((r) => r.headers['chatgpt-account-id']),
          ['ws-a', 'ws-b'],
        );
        expect(accounts.limitedUntil('cx', 'a'), isNotNull);
        expect(accounts.limitedUntil('cx', 'a')!.isAfter(resets), isFalse);
        expect(accounts.available(provider()), [b]);

        // Then straight to the one that can.
        await ask();
        expect(
          openai
              .to('/backend-api/codex/responses')
              .last
              .headers['chatgpt-account-id'],
          'ws-b',
        );
      });

      test('so does one whose stream says so first', () async {
        openai.reply = (path, headers, body) {
          if (path == '/oauth/token') {
            return tokens('access-${form(body)['refresh_token']}');
          }
          return headers['chatgpt-account-id'] == 'ws-a'
              ? (
                  200,
                  const {},
                  [
                    'event: error',
                    'data: {"type":"error","error":{"type":"usage_limit_reached","message":"limit","resets_in_seconds":60}}',
                  ],
                )
              : (200, const {}, _stream);
        };
        final answer = await ask();
        expect(answer.status, 200);
        expect(answer.text, contains('"text":"hi"'));
        expect(accounts.limitedUntil('cx', 'a'), isNotNull);
      });

      test('none left: the last account\'s error', () async {
        openai.reply = (path, _, _) => path == '/oauth/token'
            ? tokens('access')
            : (
                429,
                const {},
                ['{"error":{"type":"usage_limit_reached","message":"limit"}}'],
              );
        final answer = await ask();
        expect(answer.status, 429);
        expect(answer.text, contains('limit'));
        // Each out of quota: when the first is back, and Claude Code not to
        // ask again and again till then.
        expect(answer.text, contains('out of quota until'));
        expect(answer.headers.value('x-should-retry'), 'false');
        expect(openai.to('/backend-api/codex/responses'), hasLength(2));
        expect(errors.last, isNotNull);
      });

      test('all out of quota as last learned: asked again first', () async {
        openai.reply = (path, _, _) => switch (path) {
          '/oauth/token' => tokens('access'),
          '/backend-api/wham/usage' => (
            200,
            const {},
            [
              jsonEncode({
                'rate_limit': {
                  'primary_window': {'used_percent': 0},
                },
              }),
            ],
          ),
          _ => (200, const {}, _stream),
        };
        // Started over early, as nothing here watched.
        final later = DateTime.now().add(const Duration(days: 3));
        accounts
          ..markLimited(provider(), a, later)
          ..markLimited(provider(), b, later);
        final answer = await ask();
        expect(answer.status, 200);
        expect(answer.text, contains('"text":"hi"'));
        expect(openai.to('/backend-api/wham/usage'), hasLength(2));
        expect(accounts.backAt(provider()), isNull);
      });

      test('reasoning another account encrypted is dropped', () async {
        openai.reply = (path, _, body) {
          if (path == '/oauth/token') return tokens('access');
          final input = (jsonDecode(body) as Map)['input'] as List;
          return input.any((item) => item is Map && item['type'] == 'reasoning')
              ? (
                  400,
                  const {},
                  ['{"error":{"code":"invalid_encrypted_content"}}'],
                )
              : (200, const {}, _stream);
        };
        final endpoint = await proxy.endpoint('cx');
        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final request = await client.postUrl(
          Uri.parse('${endpoint.baseUrl}/v1/messages'),
        );
        request.headers
          ..set('authorization', 'Bearer tok')
          ..contentType = ContentType.json;
        request.write(
          jsonEncode({
            'model': 'gpt-5(high)',
            'stream': true,
            'messages': [
              {'role': 'user', 'content': 'hi'},
              {
                'role': 'assistant',
                'content': [
                  {
                    'type': 'thinking',
                    'thinking': 'hmm',
                    'signature': gptSignature(),
                  },
                  {'type': 'text', 'text': 'ok'},
                ],
              },
              {'role': 'user', 'content': 'again'},
            ],
          }),
        );
        final response = await request.close();
        await response.drain<void>();
        expect(response.statusCode, 200);
        final sent = [
          for (final r in openai.to('/backend-api/codex/responses'))
            ((jsonDecode(r.body) as Map)['input'] as List)
                .whereType<Map>()
                .map((item) => item['type'] ?? item['role'])
                .toList(),
        ];
        expect(sent, hasLength(2));
        expect(sent.first, contains('reasoning'));
        expect(sent.last, isNot(contains('reasoning')));
      });
    });
  });

  test('upstream URLs of a Codex provider are the backend\'s', () {
    const provider = ModelProvider(
      id: 'cx',
      name: 'ChatGPT',
      protocol: ProviderProtocol.codex,
    );
    expect(
      UpstreamUrls.conversation(provider),
      const CodexEndpoints().responses,
    );
    expect(UpstreamUrls.models(provider), [const CodexEndpoints().models]);
  });
}
