/// `dart:io` HTTP transport implementation for [RendezvousClient].
library;

import 'dart:io';
import 'dart:typed_data';

import 'pairing_v3.dart';

/// Default [RendezvousHttpTransport] backed by `dart:io`'s [HttpClient].
class IoRendezvousHttpTransport implements RendezvousHttpTransport {
  IoRendezvousHttpTransport({HttpClient? client})
    : _client = client ?? HttpClient(),
      _ownsClient = client == null;

  final HttpClient _client;
  final bool _ownsClient;

  @override
  Future<RendezvousHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    Uint8List? body,
    Duration? timeout,
  }) async {
    final future = () async {
      final request = await _client.openUrl(method, uri);
      headers.forEach(request.headers.set);
      if (body != null) {
        request.contentLength = body.length;
        request.add(body);
      }
      final response = await request.close();
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        builder.add(chunk);
      }
      return RendezvousHttpResponse(
        statusCode: response.statusCode,
        body: builder.takeBytes(),
      );
    }();
    return timeout == null ? future : future.timeout(timeout);
  }

  /// Closes the underlying [HttpClient] if owned by this instance.
  void close({bool force = false}) {
    if (_ownsClient) {
      _client.close(force: force);
    }
  }
}
