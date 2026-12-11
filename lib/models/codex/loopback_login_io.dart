import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_plugin_host/bao_plugin_host.dart';

import '../model_provider.dart';
import 'codex_service.dart';

/// Binds this machine's loopback, IPv4 and IPv6, at [port]: none when
/// another program has it (the browser lands there all the same, and its
/// address is pasted). When [port] is `0`, IPv6 binds the same ephemeral
/// port assigned to IPv4.
Future<List<HttpServer>> bindLoopback(int port) async {
  final servers = <HttpServer>[];
  try {
    final ipv4 = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    servers.add(ipv4);
    // `localhost` may be ::1 first.
    try {
      servers.add(
        await HttpServer.bind(
          InternetAddress.loopbackIPv6,
          port == 0 ? ipv4.port : port,
          v6Only: true,
        ),
      );
    } on SocketException {
      // No IPv6 here.
    }
  } on SocketException {
    // Taken.
  }
  return servers;
}

/// Opens [authorizeUrl] in the browser (via [openBrowser]) and waits on a
/// loopback listener for a single OAuth callback at [callbackPath].
///
/// Matches [LoopbackAuthHandler] in `bao_plugin_host` so it can be wired into
/// [PluginHostServices.openLoopback].
Future<LoopbackAuthResult> openLoopbackAuth({
  required String pluginId,
  required Uri authorizeUrl,
  String? callbackPath,
  int? port,
  Duration? timeout,
  Future<void> Function(String url)? openBrowser,
  PluginCancellationToken? cancelToken,
}) async {
  cancelToken?.throwIfCancelled();
  final requestedPort = port ?? _loopbackPortFromRedirect(authorizeUrl) ?? 0;
  final servers = await bindLoopback(requestedPort);
  if (servers.isEmpty) {
    throw PluginHostException(
      code: 'LOOPBACK_BIND_FAILED',
      message: 'Could not bind loopback port $requestedPort for $pluginId.',
    );
  }
  final boundPort = servers.first.port;
  final expectedPath = _normalizeCallbackPath(callbackPath);
  final completer = Completer<LoopbackAuthResult>();

  Future<void> closeServers({bool delay = false}) async {
    if (delay) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    for (final server in servers) {
      unawaited(server.close(force: true));
    }
  }

  for (final server in servers) {
    server.listen((request) {
      unawaited(() async {
        final response = request.response;
        final path = request.uri.path;
        final matches = expectedPath != null
            ? path == expectedPath
            : path != '/favicon.ico';
        if (!matches) {
          response.statusCode = HttpStatus.notFound;
          await response.close();
          return;
        }
        final query = Map<String, String>.of(request.uri.queryParameters);
        final hasError = (query['error'] ?? '').isNotEmpty;
        final callbackUri = Uri(
          scheme: 'http',
          host: request.requestedUri.host.isEmpty
              ? '127.0.0.1'
              : request.requestedUri.host,
          port: boundPort,
          path: path,
          query: request.uri.hasQuery ? request.uri.query : null,
        );
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.html;
        response.write(
          LoopbackLogin._page(
            hasError ? 'Sign-in returned' : 'Signed in',
            'You can close this page and go back to BaoCode.',
          ),
        );
        await response.close();
        if (!completer.isCompleted) {
          completer.complete(
            LoopbackAuthResult(
              callbackUrl: callbackUri,
              queryParameters: query,
            ),
          );
        }
      }());
    });
  }

  final timer = Timer(timeout ?? const Duration(minutes: 3), () {
    if (!completer.isCompleted) {
      completer.completeError(
        PluginTimeoutException('Loopback sign-in for $pluginId timed out.'),
      );
    }
  });
  final detachCancel = cancelToken?.addListener((reason) {
    if (!completer.isCompleted) {
      completer.completeError(
        PluginCancelledException(reason ?? 'Loopback sign-in cancelled.'),
      );
    }
  });

  try {
    final launchUrl = _withBoundPort(authorizeUrl, boundPort);
    if (openBrowser != null) {
      await openBrowser(launchUrl.toString());
    }
    final result = await completer.future;
    unawaited(closeServers(delay: true));
    return result;
  } catch (_) {
    await closeServers();
    rethrow;
  } finally {
    timer.cancel();
    detachCancel?.call();
  }
}

int? _loopbackPortFromRedirect(Uri authorizeUrl) {
  final raw = authorizeUrl.queryParameters['redirect_uri'];
  if (raw == null || raw.isEmpty) return null;
  final redirect = Uri.tryParse(raw);
  if (redirect == null || !redirect.hasPort || redirect.port <= 0) return null;
  final host = redirect.host.toLowerCase();
  if (host == 'localhost' || host == '127.0.0.1' || host == '::1') {
    return redirect.port;
  }
  return null;
}

String? _normalizeCallbackPath(String? raw) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  return trimmed.startsWith('/') ? trimmed : '/$trimmed';
}

Uri _withBoundPort(Uri uri, int port) {
  final text = uri.toString();
  if (!text.contains('{port}') && !text.contains('%7Bport%7D')) return uri;
  final replaced = text
      .replaceAll('{port}', '$port')
      .replaceAll('%7Bport%7D', '$port');
  return Uri.tryParse(replaced) ?? uri;
}

/// A sign-in waiting for the browser to come back to this machine.
class LoopbackLogin implements CodexLogin {
  /// Waits on [servers] for the browser at [path], with [state]; the code
  /// it brings is given to [exchange] for the account.
  LoopbackLogin(
    this.url,
    this._servers,
    this._state,
    Duration timeout, {
    required this.path,
    required Future<ProviderAccount> Function(String code) exchange,
  }) {
    _result = _code.future.then(exchange);
    for (final server in _servers) {
      server.listen((request) => unawaited(_handle(request)));
    }
    _timer = Timer(timeout, () {
      _finish(const CodexException('Sign-in took too long.'));
    });
  }

  @override
  final Uri url;
  final List<HttpServer> _servers;
  final String _state;
  final Completer<String> _code = Completer();
  late final Timer _timer;
  late final Future<ProviderAccount> _result;

  /// Where the browser comes back to.
  final String path;

  @override
  Future<ProviderAccount> get result => _result;

  @override
  bool get listening => _servers.isNotEmpty;

  @override
  void submit(String callback) {
    final uri = Uri.tryParse(callback.trim());
    final query = uri?.queryParameters ?? const {};
    if (uri == null || !query.containsKey('state')) {
      throw const CodexException(
        'That is not the address sign-in came back to: it has no state.',
      );
    }
    if (query['state'] != _state) {
      throw const CodexException(
        'That address is of another sign-in: start again.',
      );
    }
    final code = query['code'];
    if (code == null || code.isEmpty) {
      final reason =
          query['error_description'] ?? query['error'] ?? 'No code was given.';
      _finish(CodexException('Sign-in failed: $reason'));
      return;
    }
    _finish(code);
  }

  @override
  void cancel() => _finish(const CodexCancelled());

  void _finish(Object outcome) {
    _timer.cancel();
    if (!_code.isCompleted) {
      if (outcome is String) {
        _code.complete(outcome);
      } else {
        _code.completeError(outcome);
      }
    }
    // After the page is answered.
    Future<void>.delayed(const Duration(milliseconds: 200), () {
      for (final server in _servers) {
        unawaited(server.close(force: true));
      }
    });
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    if (request.uri.path != path) {
      response.statusCode = HttpStatus.notFound;
      return response.close();
    }
    final query = request.uri.queryParameters;
    final error = query['error'];
    final code = query['code'];
    final String page;
    if (query['state'] != _state) {
      response.statusCode = HttpStatus.badRequest;
      page = _page('Sign-in did not match', 'Start it again from BaoCode.');
    } else if (error != null || code == null || code.isEmpty) {
      response.statusCode = HttpStatus.badRequest;
      final reason =
          query['error_description'] ?? error ?? 'No code was given.';
      page = _page('Sign-in failed', reason);
      _finish(CodexException('Sign-in failed: $reason'));
    } else {
      page = _page(
        'Signed in',
        'You can close this page and go back to BaoCode.',
      );
      _finish(code);
    }
    response.headers.contentType = ContentType.html;
    response.write(page);
    await response.close();
  }

  static String _page(String title, String detail) {
    const escape = HtmlEscape();
    return '<!doctype html><meta charset="utf-8"><title>BaoCode</title>'
        '<body style="font-family:system-ui;text-align:center;margin-top:20vh">'
        '<h2>${escape.convert(title)}</h2><p>${escape.convert(detail)}</p>';
  }
}
