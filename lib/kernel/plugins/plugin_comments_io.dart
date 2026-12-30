import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../forge/forge_accounts.dart';
import '../../forge/forge_api.dart';
import '../../network/network_proxy_io.dart';
import 'plugin_comments.dart';
import 'plugin_manifest.dart';

const _timeout = Duration(seconds: 10);
const _totalDeadline = Duration(seconds: 20);
const _maxRedirects = 3;
const _maxCommentsBytes = 512 * 1024;
const _githubApiVersion = '2022-11-28';

/// Reads and posts comments on a plugin's GitHub feedback issue, reusing
/// [ForgeAccounts] credentials (never storing a second copy of tokens).
class PluginCommentsService {
  PluginCommentsService({
    this._accounts,
    HttpClient Function()? client,
    Uri? apiBaseUrl,
  }) : _client = client ?? _defaultClient,
       _apiBaseUrl = apiBaseUrl ?? Uri.https('api.github.com', '');

  final ForgeAccounts? _accounts;
  final HttpClient Function() _client;
  final Uri _apiBaseUrl;

  static HttpClient _defaultClient() =>
      HttpClient()..findProxy = NetworkProxy.instance.findProxy;

  ForgeApi? _githubApi() =>
      (_accounts ?? ForgeAccounts.current)?.apiFor('github.com');

  Uri _commentsUri(PluginFeedbackRef ref, {Map<String, String>? query}) {
    final basePath = _apiBaseUrl.path.endsWith('/')
        ? _apiBaseUrl.path.substring(0, _apiBaseUrl.path.length - 1)
        : _apiBaseUrl.path;
    return _apiBaseUrl.replace(
      path:
          '$basePath/repos/${ref.owner}/${ref.repo}/issues/${ref.number}/comments',
      queryParameters: query == null || query.isEmpty ? null : query,
    );
  }

  /// Fetches comments from [ref], preferring authenticated requests via
  /// [ForgeAccounts] when signed in to `github.com` and falling back to public
  /// unauthenticated reads otherwise.
  Future<List<PluginComment>> fetchComments(
    PluginFeedbackRef ref, {
    String? pluginAuthor,
    int limit = 100,
  }) async {
    final perPage = limit.clamp(1, 100);
    final url = _commentsUri(ref, query: {'per_page': '$perPage'});
    final api = _githubApi();

    if (api != null) {
      try {
        return await _fetchAuthenticated(api, url, pluginAuthor: pluginAuthor);
      } on PluginCommentsException catch (error) {
        if (error.requiresAuth) {
          return _fetchPublic(url, pluginAuthor: pluginAuthor);
        }
        rethrow;
      }
    }
    return _fetchPublic(url, pluginAuthor: pluginAuthor);
  }

  /// Posts [body] to [ref] using the signed-in `github.com` account from
  /// [ForgeAccounts].
  Future<PluginComment> postComment(
    PluginFeedbackRef ref,
    String body, {
    String? pluginAuthor,
  }) async {
    final trimmed = body.trim();
    if (trimmed.isEmpty) {
      throw const PluginCommentsException('Comment body must not be empty.');
    }
    if (trimmed.length > maxPluginCommentLength) {
      throw const PluginCommentsException(
        'Comment body must not exceed $maxPluginCommentLength characters.',
      );
    }
    final api = _githubApi();
    if (api == null) {
      throw const PluginCommentsException(
        'Sign in with GitHub to post a comment.',
        requiresAuth: true,
      );
    }
    final token = await _readToken(api);
    final url = _commentsUri(ref);
    final ForgeResponse response;
    try {
      response = await api.http
          .send(
            'POST',
            url,
            headers: _headers(token: token),
            json: {'body': trimmed},
          )
          .timeout(_timeout);
    } on TimeoutException {
      throw const PluginCommentsException(
        'Timed out while posting comment to GitHub.',
      );
    } on ForgeException catch (error) {
      throw PluginCommentsException(
        error.message,
        statusCode: error.status,
        requiresAuth: error.unauthorized,
      );
    } on Object catch (error) {
      throw PluginCommentsException('Failed to post comment: $error');
    }

    if (!response.ok) {
      throw _exceptionForStatus(
        response.status,
        body: response.body,
        authenticated: true,
      );
    }
    final Object? decoded;
    try {
      decoded = response.json;
    } on FormatException {
      throw const PluginCommentsException(
        'Invalid JSON returned by GitHub when posting comment.',
      );
    }
    if (decoded is! Map) {
      throw const PluginCommentsException(
        'Unexpected response format from GitHub when posting comment.',
      );
    }
    try {
      return PluginComment.fromJson(decoded, pluginAuthor: pluginAuthor);
    } on FormatException catch (error) {
      throw PluginCommentsException(
        'Invalid comment payload: ${error.message}',
      );
    }
  }

  /// Convenience wrapper around [PluginComment.formatReplyPrefix].
  static String formatReplyPrefix(PluginComment target) =>
      PluginComment.formatReplyPrefix(target);

  Future<List<PluginComment>> _fetchAuthenticated(
    ForgeApi api,
    Uri url, {
    String? pluginAuthor,
  }) async {
    final token = await _readToken(api);
    final ForgeResponse response;
    try {
      response = await api.http
          .send('GET', url, headers: _headers(token: token))
          .timeout(_timeout);
    } on TimeoutException {
      throw const PluginCommentsException(
        'Timed out while loading comments from GitHub.',
      );
    } on ForgeException catch (error) {
      throw PluginCommentsException(
        error.message,
        statusCode: error.status,
        requiresAuth: error.unauthorized,
      );
    } on Object catch (error) {
      throw PluginCommentsException('Failed to load comments: $error');
    }

    if (!response.ok) {
      throw _exceptionForStatus(
        response.status,
        body: response.body,
        authenticated: true,
      );
    }
    if (utf8.encode(response.body).length > _maxCommentsBytes) {
      throw const PluginCommentsException(
        'GitHub comments response exceeded maximum allowed size.',
      );
    }
    return _parseCommentList(response.body, pluginAuthor: pluginAuthor);
  }

  Future<List<PluginComment>> _fetchPublic(
    Uri url, {
    String? pluginAuthor,
  }) async {
    final httpClient = _client()..connectionTimeout = _timeout;
    final deadline = DateTime.now().add(_totalDeadline);
    Duration remaining() {
      final rem = deadline.difference(DateTime.now());
      if (rem <= Duration.zero) {
        throw const PluginCommentsException(
          'Timed out while loading comments from GitHub.',
        );
      }
      return rem < _timeout ? rem : _timeout;
    }

    try {
      var currentUrl = url;
      for (var hop = 0; hop <= _maxRedirects; hop++) {
        final request = await httpClient
            .getUrl(currentUrl)
            .timeout(remaining());
        request.followRedirects = false;
        _headers().forEach(request.headers.set);
        request.headers.set(HttpHeaders.userAgentHeader, 'BaoCode');
        final response = await request.close().timeout(remaining());

        if (_isRedirectStatus(response.statusCode)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await _safeDrain(response);
          if (location == null || location.isEmpty || hop >= _maxRedirects) {
            throw const PluginCommentsException(
              'GitHub API returned too many or invalid redirects.',
            );
          }
          final next = currentUrl.resolve(location);
          if (!next.isScheme('https') ||
              next.host.isEmpty ||
              next.userInfo.isNotEmpty) {
            throw const PluginCommentsException(
              'Refused unsafe redirect from GitHub API.',
            );
          }
          currentUrl = next;
          continue;
        }

        final remainingHeader = response.headers.value('x-ratelimit-remaining');
        if (response.statusCode >= 200 &&
            response.statusCode < 300 &&
            response.contentLength > _maxCommentsBytes) {
          await _safeDrain(response);
          throw const PluginCommentsException(
            'GitHub comments response exceeded maximum allowed size.',
          );
        }

        final totalRem = deadline.difference(DateTime.now());
        if (totalRem <= Duration.zero) {
          await _safeDrain(response);
          throw const PluginCommentsException(
            'Timed out while loading comments from GitHub.',
          );
        }

        Future<({String body, bool tooLarge})> readBody() async {
          final builder = BytesBuilder(copy: false);
          var tooLarge = false;
          await for (final chunk in response.timeout(_timeout)) {
            if (DateTime.now().isAfter(deadline)) {
              throw const PluginCommentsException(
                'Timed out while loading comments from GitHub.',
              );
            }
            builder.add(chunk);
            if (builder.length > _maxCommentsBytes) {
              tooLarge = true;
              break;
            }
          }
          return (
            body: utf8.decode(builder.takeBytes(), allowMalformed: true),
            tooLarge: tooLarge,
          );
        }

        final (:body, :tooLarge) = await readBody().timeout(totalRem);
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw _exceptionForStatus(
            response.statusCode,
            body: body,
            authenticated: false,
            rateLimitRemaining: remainingHeader,
          );
        }
        if (tooLarge) {
          throw const PluginCommentsException(
            'GitHub comments response exceeded maximum allowed size.',
          );
        }
        return _parseCommentList(body, pluginAuthor: pluginAuthor);
      }
      throw const PluginCommentsException(
        'GitHub API returned too many redirects.',
      );
    } on PluginCommentsException {
      rethrow;
    } on TimeoutException {
      throw const PluginCommentsException(
        'Timed out while loading comments from GitHub.',
      );
    } on SocketException catch (error) {
      throw PluginCommentsException('Network error: ${error.message}');
    } on HttpException catch (error) {
      throw PluginCommentsException('HTTP error: ${error.message}');
    } on HandshakeException catch (error) {
      throw PluginCommentsException('TLS error: ${error.message}');
    } finally {
      httpClient.close(force: true);
    }
  }

  static Future<void> _safeDrain(HttpClientResponse response) async {
    try {
      await response.drain<void>().timeout(_timeout);
    } on Object {
      // Ignore drain errors on rejected or redirected responses.
    }
  }

  static bool _isRedirectStatus(int statusCode) =>
      statusCode == HttpStatus.movedPermanently ||
      statusCode == HttpStatus.found ||
      statusCode == HttpStatus.seeOther ||
      statusCode == HttpStatus.temporaryRedirect ||
      statusCode == HttpStatus.permanentRedirect;

  Future<String> _readToken(ForgeApi api) async {
    try {
      return await api.token();
    } on ForgeException catch (error) {
      throw PluginCommentsException(
        error.message,
        statusCode: error.status ?? 401,
        requiresAuth: true,
      );
    }
  }

  List<PluginComment> _parseCommentList(String body, {String? pluginAuthor}) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      throw const PluginCommentsException(
        'Invalid JSON returned by GitHub comments API.',
      );
    }
    if (decoded is! List) {
      throw const PluginCommentsException(
        'Unexpected response format from GitHub comments API.',
      );
    }
    final out = <PluginComment>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      try {
        out.add(PluginComment.fromJson(item, pluginAuthor: pluginAuthor));
      } on FormatException {
        // Skip malformed individual comments.
      }
    }
    return List.unmodifiable(out);
  }

  static Map<String, String> _headers({String? token}) => {
    if (token != null) 'Authorization': 'Bearer $token',
    'Accept': 'application/vnd.github+json',
    'X-GitHub-Api-Version': _githubApiVersion,
  };

  static PluginCommentsException _exceptionForStatus(
    int status, {
    required String body,
    required bool authenticated,
    String? rateLimitRemaining,
  }) {
    String? apiMessage;
    try {
      final decoded = body.isEmpty ? null : jsonDecode(body);
      if (decoded case {'message': final String msg}
          when msg.trim().isNotEmpty) {
        apiMessage = msg.trim();
      }
    } on FormatException {
      // Ignore non-JSON error bodies.
    }
    final lower = apiMessage?.toLowerCase() ?? '';
    final isRateLimited =
        status == HttpStatus.tooManyRequests ||
        (status == HttpStatus.forbidden &&
            (rateLimitRemaining == '0' || lower.contains('rate limit')));
    if (status == HttpStatus.unauthorized) {
      return PluginCommentsException(
        apiMessage ?? 'GitHub authentication required or expired.',
        statusCode: status,
        requiresAuth: true,
      );
    }
    if (isRateLimited) {
      return PluginCommentsException(
        apiMessage ?? 'GitHub API rate limit exceeded.',
        statusCode: status,
        rateLimited: true,
      );
    }
    if (status == HttpStatus.notFound) {
      return PluginCommentsException(
        apiMessage ?? 'Feedback issue not found.',
        statusCode: status,
      );
    }
    return PluginCommentsException(
      apiMessage ?? 'GitHub API returned HTTP $status.',
      statusCode: status,
    );
  }
}
