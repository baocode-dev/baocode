import 'dart:convert';
import 'dart:io';

Future<void> sendPluginSlotHttp(
  Uri url, {
  String method = 'POST',
  Map<String, String> headers = const {},
  String? body,
}) async {
  const t = Duration(seconds: 5);
  final c = HttpClient()
    ..connectionTimeout = t
    ..findProxy = (_) => 'DIRECT';
  try {
    final req = await c.openUrl(method.toUpperCase(), url).timeout(t)
      ..followRedirects = false;
    headers.forEach((key, value) {
      final name = key.trim();
      if (name.isEmpty ||
          name.toLowerCase() == 'host' ||
          name.contains('\r') ||
          name.contains('\n') ||
          value.contains('\r') ||
          value.contains('\n')) {
        return;
      }
      req.headers.set(name, value);
    });
    if (body != null) {
      req.headers.contentType ??= ContentType.json;
      req.add(utf8.encode(body));
    }
    final res = await req.close().timeout(t);
    await res.drain<void>().timeout(t);
    final s = res.statusCode;
    if (s >= 400) throw HttpException('HTTP $s', uri: url);
  } finally {
    c.close(force: true);
  }
}
