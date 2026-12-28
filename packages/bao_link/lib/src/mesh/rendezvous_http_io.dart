/// `dart:io` HTTP transport implementation for [RendezvousClient].
library;

import 'dart:io';
import 'dart:typed_data';

import 'pairing_v3.dart';

/// Default upper bound for `/v1/rendezvous` HTTP response bodies (64 KiB) to
/// prevent unbounded memory growth on hostile responses.
const int rendezvousMaxResponseBytes = 64 * 1024;

/// Default [RendezvousHttpTransport] backed by `dart:io`'s [HttpClient].
class IoRendezvousHttpTransport implements RendezvousHttpTransport {
  IoRendezvousHttpTransport({
    HttpClient? client,
    this.maxResponseBytes = rendezvousMaxResponseBytes,
  }) : _client = client ?? HttpClient(),
       _ownsClient = client == null;

  final HttpClient _client;
  final bool _ownsClient;
  final int maxResponseBytes;

  @override
  Future<RendezvousHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    Uint8List? body,
    Duration? timeout,
  }) async {
    HttpClientRequest? activeRequest;
    var timedOut = false;
    final future = () async {
      final request = await _client.openUrl(method, uri);
      if (timedOut) {
        request.abort();
        throw const RendezvousException(
          408,
          'Rendezvous HTTP request timed out',
        );
      }
      activeRequest = request;
      headers.forEach(request.headers.set);
      if (body != null) {
        request.contentLength = body.length;
        request.add(body);
      }
      final response = await request.close();
      if (response.contentLength > maxResponseBytes) {
        request.abort();
        throw RendezvousException(
          response.statusCode,
          'Response Content-Length ${response.contentLength} exceeds '
          '$maxResponseBytes byte limit',
        );
      }
      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in response) {
        total += chunk.length;
        if (total > maxResponseBytes) {
          request.abort();
          throw RendezvousException(
            response.statusCode,
            'Response body exceeds $maxResponseBytes byte limit',
          );
        }
        builder.add(chunk);
      }
      return RendezvousHttpResponse(
        statusCode: response.statusCode,
        body: builder.takeBytes(),
      );
    }();
    if (timeout == null) return future;
    return future.timeout(
      timeout,
      onTimeout: () {
        timedOut = true;
        activeRequest?.abort();
        throw const RendezvousException(
          408,
          'Rendezvous HTTP request timed out',
        );
      },
    );
  }

  /// Closes the underlying [HttpClient] if owned by this instance.
  void close({bool force = false}) {
    if (_ownsClient) {
      _client.close(force: force);
    }
  }
}
