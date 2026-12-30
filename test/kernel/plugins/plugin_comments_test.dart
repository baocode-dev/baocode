import 'dart:convert';
import 'dart:io';

import 'package:baocode/forge/forge_accounts.dart';
import 'package:baocode/forge/forge_api.dart';
import 'package:baocode/forge/forge_ref.dart';
import 'package:baocode/kernel/plugins/plugin_comments.dart';
import 'package:baocode/kernel/plugins/plugin_manifest.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeForgeHttp implements ForgeHttp {
  _FakeForgeHttp(this.handler);

  final Future<ForgeResponse> Function(
    String method,
    Uri url,
    Map<String, String> headers,
    Object? json,
  )
  handler;

  @override
  Future<ForgeResponse> send(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    Object? json,
    Map<String, String>? form,
    List<int>? bytes,
  }) => handler(method, url, headers, json);
}

void main() {
  final previousHttpOverrides = HttpOverrides.current;
  setUpAll(() => HttpOverrides.global = null);
  tearDownAll(() => HttpOverrides.global = previousHttpOverrides);

  const feedbackRef = PluginFeedbackRef(
    owner: 'baocode-dev',
    repo: 'baocode',
    number: 77,
  );

  Map<String, Object?> sampleCommentJson({
    int id = 101,
    String login = 'alice',
    String body = 'Works great!',
    String avatarUrl = 'https://avatars.githubusercontent.com/u/1?v=4',
    String htmlUrl =
        'https://github.com/baocode-dev/baocode/issues/77#issuecomment-101',
    String association = 'NONE',
  }) => {
    'id': id,
    'body': body,
    'created_at': '2026-12-30T10:00:00Z',
    'updated_at': '2026-12-30T10:05:00Z',
    'html_url': htmlUrl,
    'author_association': association,
    'user': {'login': login, 'avatar_url': avatarUrl},
  };

  group('PluginComment', () {
    test('parses comment and matches pluginAuthor case-insensitively', () {
      final authorComment = PluginComment.fromJson(
        sampleCommentJson(login: 'Alice', association: 'CONTRIBUTOR'),
        pluginAuthor: 'alice',
      );
      expect(authorComment.id, 101);
      expect(authorComment.author, 'Alice');
      expect(authorComment.isPluginAuthor, isTrue);
      expect(authorComment.authorAssociation, 'CONTRIBUTOR');
      expect(
        authorComment.avatarUrl,
        'https://avatars.githubusercontent.com/u/1?v=4',
      );
      expect(authorComment.htmlUrl?.scheme, 'https');

      final other = PluginComment.fromJson(
        sampleCommentJson(login: 'bob'),
        pluginAuthor: 'alice',
      );
      expect(other.isPluginAuthor, isFalse);
    });

    test('drops non-https avatar and html URLs', () {
      final comment = PluginComment.fromJson(
        sampleCommentJson(
          avatarUrl: 'http://evil.example/a.png',
          htmlUrl: 'javascript:alert(1)',
        ),
      );
      expect(comment.avatarUrl, isNull);
      expect(comment.htmlUrl, isNull);
    });

    test(
      'formatReplyPrefix handles short, multiline, long, and empty body',
      () {
        final short = PluginComment.fromJson(
          sampleCommentJson(login: 'alice', body: 'Nice plugin!'),
        );
        expect(
          PluginCommentsService.formatReplyPrefix(short),
          '> @alice: Nice plugin!\n\n@alice ',
        );

        final multiline = PluginComment.fromJson(
          sampleCommentJson(
            login: 'bob',
            body: '\n\r\nFirst line\nSecond line',
          ),
        );
        expect(
          PluginCommentsService.formatReplyPrefix(multiline),
          '> @bob: First line\n\n@bob ',
        );

        final longText = 'a' * 100;
        final long = PluginComment.fromJson(
          sampleCommentJson(login: 'carol', body: longText),
        );
        expect(
          PluginCommentsService.formatReplyPrefix(long),
          '> @carol: ${'a' * 80}…\n\n@carol ',
        );

        final empty = PluginComment.fromJson(
          sampleCommentJson(login: 'dan', body: '   \n  '),
        );
        expect(
          PluginCommentsService.formatReplyPrefix(empty),
          '> @dan\n\n@dan ',
        );
      },
    );
  });

  group('PluginCommentsService', () {
    test('fetches public comments without auth header', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      String? authHeader;
      String? requestedPath;
      String? perPage;
      server.listen((req) async {
        authHeader = req.headers.value(HttpHeaders.authorizationHeader);
        requestedPath = req.uri.path;
        perPage = req.uri.queryParameters['per_page'];
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode([
              sampleCommentJson(id: 1, login: 'Alice'),
              sampleCommentJson(id: 2, login: 'bob'),
            ]),
          );
        await req.response.close();
      });

      final service = PluginCommentsService(
        accounts: ForgeAccounts(
          http: _FakeForgeHttp(
            (_, _, _, _) async => const ForgeResponse(500, ''),
          ),
          secrets: MemorySecretStore(),
        ),
        client: HttpClient.new,
        apiBaseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
      );

      final comments = await service.fetchComments(
        feedbackRef,
        pluginAuthor: 'alice',
        limit: 200,
      );
      expect(authHeader, isNull);
      expect(requestedPath, '/repos/baocode-dev/baocode/issues/77/comments');
      expect(perPage, '100');
      expect(comments, hasLength(2));
      expect(comments[0].isPluginAuthor, isTrue);
      expect(comments[1].isPluginAuthor, isFalse);
    });

    test(
      'prefers authenticated ForgeAccounts request for fetchComments',
      () async {
        String? sentAuth;
        final fakeHttp = _FakeForgeHttp((method, url, headers, json) async {
          if (url.path == '/user') {
            return ForgeResponse(200, jsonEncode({'login': 'alice'}));
          }
          sentAuth = headers['Authorization'];
          return ForgeResponse(
            200,
            jsonEncode([sampleCommentJson(id: 9, login: 'alice')]),
          );
        });
        final accounts = ForgeAccounts(
          http: fakeHttp,
          secrets: MemorySecretStore(),
        );
        await accounts.signInWithToken(
          ForgeKind.github,
          'github.com',
          'ghp_test123',
        );

        final service = PluginCommentsService(
          accounts: accounts,
          client: () =>
              throw StateError('Should not use unauthenticated client'),
        );
        final comments = await service.fetchComments(
          feedbackRef,
          pluginAuthor: 'ALICE',
        );
        expect(sentAuth, 'Bearer ghp_test123');
        expect(comments.single.id, 9);
        expect(comments.single.isPluginAuthor, isTrue);
      },
    );

    test(
      'postComment succeeds when signed in and rejects unauthenticated',
      () async {
        final unauthAccounts = ForgeAccounts(
          http: _FakeForgeHttp(
            (_, _, _, _) async => const ForgeResponse(500, ''),
          ),
          secrets: MemorySecretStore(),
        );
        final unauthService = PluginCommentsService(accounts: unauthAccounts);

        await expectLater(
          unauthService.postComment(feedbackRef, 'Hello'),
          throwsA(
            isA<PluginCommentsException>().having(
              (e) => e.requiresAuth,
              'requiresAuth',
              isTrue,
            ),
          ),
        );

        String? postedBody;
        final fakeHttp = _FakeForgeHttp((method, url, headers, json) async {
          if (url.path == '/user') {
            return ForgeResponse(200, jsonEncode({'login': 'alice'}));
          }
          expect(method, 'POST');
          expect(url.path, '/repos/baocode-dev/baocode/issues/77/comments');
          expect(headers['Authorization'], 'Bearer ghp_post');
          postedBody = (json as Map)['body'] as String?;
          return ForgeResponse(
            201,
            jsonEncode(
              sampleCommentJson(id: 55, login: 'alice', body: postedBody!),
            ),
          );
        });
        final accounts = ForgeAccounts(
          http: fakeHttp,
          secrets: MemorySecretStore(),
        );
        await accounts.signInWithToken(
          ForgeKind.github,
          'github.com',
          'ghp_post',
        );

        final service = PluginCommentsService(accounts: accounts);
        final created = await service.postComment(
          feedbackRef,
          '  New feedback!  ',
          pluginAuthor: 'alice',
        );
        expect(postedBody, 'New feedback!');
        expect(created.id, 55);
        expect(created.isPluginAuthor, isTrue);

        await expectLater(
          service.postComment(feedbackRef, '   '),
          throwsA(isA<PluginCommentsException>()),
        );
        await expectLater(
          service.postComment(feedbackRef, 'x' * 4001),
          throwsA(isA<PluginCommentsException>()),
        );
      },
    );

    test('maps 403/429 rate limit, 404, and 401 cleanly', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      var status = HttpStatus.forbidden;
      var body = jsonEncode({'message': 'API rate limit exceeded'});
      server.listen((req) async {
        req.response.statusCode = status;
        if (status == HttpStatus.forbidden) {
          req.response.headers.set('x-ratelimit-remaining', '0');
        }
        req.response.write(body);
        await req.response.close();
      });

      final service = PluginCommentsService(
        accounts: ForgeAccounts(
          http: _FakeForgeHttp(
            (_, _, _, _) async => const ForgeResponse(500, ''),
          ),
          secrets: MemorySecretStore(),
        ),
        client: HttpClient.new,
        apiBaseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
      );

      // 403 rate limited
      await expectLater(
        service.fetchComments(feedbackRef),
        throwsA(
          isA<PluginCommentsException>()
              .having((e) => e.statusCode, 'statusCode', 403)
              .having((e) => e.rateLimited, 'rateLimited', isTrue),
        ),
      );

      // 429 rate limited
      status = HttpStatus.tooManyRequests;
      body = jsonEncode({'message': 'Too many requests'});
      await expectLater(
        service.fetchComments(feedbackRef),
        throwsA(
          isA<PluginCommentsException>()
              .having((e) => e.statusCode, 'statusCode', 429)
              .having((e) => e.rateLimited, 'rateLimited', isTrue),
        ),
      );

      // 404 not found
      status = HttpStatus.notFound;
      body = jsonEncode({'message': 'Not Found'});
      await expectLater(
        service.fetchComments(feedbackRef),
        throwsA(
          isA<PluginCommentsException>()
              .having((e) => e.statusCode, 'statusCode', 404)
              .having((e) => e.rateLimited, 'rateLimited', isFalse),
        ),
      );

      // 401 requiresAuth
      status = HttpStatus.unauthorized;
      body = jsonEncode({'message': 'Bad credentials'});
      await expectLater(
        service.fetchComments(feedbackRef),
        throwsA(
          isA<PluginCommentsException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.requiresAuth, 'requiresAuth', isTrue),
        ),
      );
    });

    test(
      'falls back to public comments when authenticated fetch returns 401',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        var publicHits = 0;
        server.listen((req) async {
          publicHits++;
          expect(req.headers.value(HttpHeaders.authorizationHeader), isNull);
          req.response
            ..statusCode = HttpStatus.ok
            ..write(jsonEncode([sampleCommentJson(id: 77, login: 'bob')]));
          await req.response.close();
        });

        final fakeHttp = _FakeForgeHttp((method, url, headers, json) async {
          if (url.path == '/user') {
            return ForgeResponse(200, jsonEncode({'login': 'alice'}));
          }
          return ForgeResponse(401, jsonEncode({'message': 'Bad credentials'}));
        });
        final accounts = ForgeAccounts(
          http: fakeHttp,
          secrets: MemorySecretStore(),
        );
        await accounts.signInWithToken(
          ForgeKind.github,
          'github.com',
          'ghp_expired',
        );

        final service = PluginCommentsService(
          accounts: accounts,
          client: HttpClient.new,
          apiBaseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        );
        final comments = await service.fetchComments(feedbackRef);
        expect(publicHits, 1);
        expect(comments.single.id, 77);
        expect(comments.single.author, 'bob');
      },
    );

    test('treats non-rate-limit unauthenticated 403 as regular error and blocks unsafe redirects', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var redirectMode = false;
      server.listen((req) async {
        if (redirectMode) {
          req.response
            ..statusCode = HttpStatus.found
            ..headers.set(
              HttpHeaders.locationHeader,
              'http://127.0.0.1:${server.port}/other',
            );
        } else {
          req.response
            ..statusCode = HttpStatus.forbidden
            ..headers.set('x-ratelimit-remaining', '50')
            ..write(jsonEncode({'message': 'Repository access blocked'}));
        }
        await req.response.close();
      });

      final service = PluginCommentsService(
        accounts: ForgeAccounts(
          http: _FakeForgeHttp(
            (_, _, _, _) async => const ForgeResponse(500, ''),
          ),
          secrets: MemorySecretStore(),
        ),
        client: HttpClient.new,
        apiBaseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
      );

      await expectLater(
        service.fetchComments(feedbackRef),
        throwsA(
          isA<PluginCommentsException>()
              .having((e) => e.statusCode, 'statusCode', 403)
              .having((e) => e.rateLimited, 'rateLimited', isFalse),
        ),
      );

      redirectMode = true;
      await expectLater(
        service.fetchComments(feedbackRef),
        throwsA(isA<PluginCommentsException>()),
      );
    });
  });
}
