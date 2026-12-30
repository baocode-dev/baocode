import 'dart:convert';
import 'dart:math';

/// One leg of a request's way: its line (a request's method and address,
/// or an answer's status), its headers, its body as it went (an answer's
/// events as they came, whole), when it started.
class UsageTraceMessage {
  UsageTraceMessage({
    this.method,
    this.url,
    this.status,
    Map<String, String>? headers,
    this.at,
    String body = '',
    bool truncated = false,
    int? length,
    int maxBody = UsageTraceMessage.maxBody,
  }) : headers = headers ?? {},
       _maxBody = max(0, maxBody),
       _body = StringBuffer(),
       _length = 0,
       _keptChars = 0,
       truncated = false {
    if (body.isNotEmpty) {
      write(body);
    }
    if (truncated && !this.truncated) {
      _body.write(truncationMarker);
      this.truncated = true;
    }
    if (length != null && length > _length) {
      _length = length;
      if (!this.truncated) {
        _body.write(truncationMarker);
        this.truncated = true;
      }
    }
  }

  /// Restores an already-persisted or already-truncated message without
  /// re-truncating or appending a duplicate [truncationMarker].
  UsageTraceMessage.restored({
    this.method,
    this.url,
    this.status,
    Map<String, String>? headers,
    this.at,
    String body = '',
    this.truncated = false,
    int? length,
    int maxBody = UsageTraceMessage.maxBody,
  }) : headers = headers ?? {},
       _maxBody = max(0, maxBody),
       _body = StringBuffer(body),
       _length = length ?? body.length,
       _keptChars = body.length;

  final String? method;
  final String? url;
  int? status;
  final Map<String, String> headers;

  /// From the request's start.
  Duration? at;
  final int _maxBody;
  final StringBuffer _body;
  int _length;
  int _keptChars;

  /// Cut at [maxBody] (or the trace's total body budget): the rest was not kept.
  bool truncated;

  /// How much of a single message body is kept, in characters (2M chars).
  static const maxBody = 2 * 1024 * 1024;

  /// Marker appended once when a message body is truncated.
  static const truncationMarker = '\n...[truncated]';

  String get body => _body.toString();

  /// The body's length as it went, kept or not.
  int get length => _length;

  /// Payload characters kept from the original body (excluding [truncationMarker]).
  int get keptChars => _keptChars;

  /// Appends [text] up to [_maxBody] (and optional [maxRemaining] budget),
  /// returning how many payload characters were kept.
  int write(String text, {int? maxRemaining}) {
    if (text.isEmpty) return 0;
    _length += text.length;
    if (truncated) return 0;
    var room = _maxBody - _keptChars;
    if (maxRemaining != null && maxRemaining < room) {
      room = maxRemaining;
    }
    if (room < 0) room = 0;
    if (text.length <= room) {
      _body.write(text);
      _keptChars += text.length;
      return text.length;
    }
    if (room > 0) {
      _body.write(text.substring(0, room));
      _keptChars += room;
    }
    _body.write(truncationMarker);
    truncated = true;
    return room;
  }

  Map<String, Object?> toJson() => {
    'method': ?method,
    'url': ?url,
    'status': ?status,
    if (headers.isNotEmpty) 'headers': headers,
    'at': ?at?.inMicroseconds,
    'body': body,
    if (truncated) 'truncated': true,
    'length': _length,
  };

  static UsageTraceMessage? fromJson(Object? json) {
    if (json is! Map) return null;
    return UsageTraceMessage.restored(
      method: json['method'] as String?,
      url: json['url'] as String?,
      status: (json['status'] as num?)?.toInt(),
      headers: switch (json['headers']) {
        final Map<Object?, Object?> map => {
          for (final MapEntry(:key, :value) in map.entries) '$key': '$value',
        },
        _ => null,
      },
      at: switch (json['at']) {
        final num us => Duration(microseconds: us.toInt()),
        _ => null,
      },
      body: '${json['body'] ?? ''}',
      truncated: json['truncated'] == true,
      length: (json['length'] as num?)?.toInt(),
    );
  }

  /// [name]'s [value], as kept: a key, a token, a cookie only by its ends.
  static String redact(String name, String value) {
    final lower = name.toLowerCase();
    final secret =
        lower == 'authorization' ||
        lower == 'proxy-authorization' ||
        lower.contains('cookie') ||
        lower.contains('key') ||
        lower.contains('token') ||
        lower.contains('secret') ||
        lower.contains('password');
    if (!secret) return value;
    final bearer = value.startsWith('Bearer ') ? 'Bearer ' : '';
    final key = value.substring(bearer.length);
    if (key.length <= 12) return '$bearer••••';
    return '$bearer${key.substring(0, 4)}••••${key.substring(key.length - 4)}';
  }

  /// [each]'s headers, their secrets cut down ([redact]).
  static Map<String, String> headersOf(
    void Function(void Function(String name, List<String> values)) each,
  ) {
    final headers = <String, String>{};
    each((name, values) => headers[name] = redact(name, values.join(', ')));
    return headers;
  }
}

/// A request through the model proxy, kept whole while debugging: as
/// Claude Code sent it, as it went to the upstream (each try: a ChatGPT
/// account out of quota gives way to the next), as the upstream answered,
/// and as it was answered back. Large; kept apart from the calls, a file
/// each (UsageLedger), and only while [UsageLedger.trace] is on.
class UsageTrace {
  UsageTrace(
    this.id, {
    DateTime? at,
    int maxMessageBody = UsageTraceMessage.maxBody,
    int maxTotalBody = UsageTrace.maxTotalBody,
    int responseReserve = _defaultResponseReserve,
  }) : at = at ?? DateTime.now(),
       _maxMessageBody = max(0, maxMessageBody),
       _maxTotalBody = max(0, maxTotalBody),
       _responseReserve = min(max(0, responseReserve), max(0, maxTotalBody)) {
    _watch.start();
  }

  /// One of Claude Code's own calls (a Claude plan's, Anthropic's API),
  /// which go to Anthropic without the proxy: only its answer is seen, as
  /// the CLI printed it ([body]: its events, else its message).
  UsageTrace.answerOnly(
    this.id, {
    required this.at,
    required Duration duration,
    required String body,
    bool truncated = false,
    int? length,
  }) : _maxMessageBody = UsageTraceMessage.maxBody,
       _maxTotalBody = UsageTrace.maxTotalBody,
       _responseReserve = _defaultResponseReserve {
    _duration = duration;
    if (truncated) {
      final message = UsageTraceMessage.restored(
        at: Duration.zero,
        body: body,
        truncated: true,
        length: length,
        maxBody: _maxMessageBody,
      );
      _keptResponseChars += message.keptChars;
      received.add(message);
    } else {
      final message = UsageTraceMessage(
        at: Duration.zero,
        maxBody: _maxMessageBody,
      );
      received.add(message);
      _writeResponse(message, body);
    }
  }

  /// Total kept body characters across all legs of a single trace (4M chars).
  static const maxTotalBody = 4 * 1024 * 1024;

  /// Characters reserved for response legs (`received` + `answer`) so large
  /// request/sent bodies never starve debugging of the upstream reply.
  static const _defaultResponseReserve = 1 * 1024 * 1024;

  final String id;
  final DateTime at;
  final int _maxMessageBody;
  final int _maxTotalBody;
  final int _responseReserve;
  final Stopwatch _watch = Stopwatch();
  int _keptRequestChars = 0;
  int _keptResponseChars = 0;

  /// From Claude Code.
  UsageTraceMessage? request;

  /// To the upstream, and its answers, a try each.
  final List<UsageTraceMessage> sent = [];
  final List<UsageTraceMessage> received = [];

  /// Back to Claude Code; [passedOn] where it is the upstream's own.
  UsageTraceMessage? answer;
  bool passedOn = false;

  final _utf8 = const Utf8Decoder(allowMalformed: true);
  ByteConversionSink? _bytes;

  static String newId(DateTime at) {
    final random = Random();
    return '${at.millisecondsSinceEpoch.toRadixString(36)}'
        '${random.nextInt(1 << 30).toRadixString(36).padLeft(6, '0')}';
  }

  Duration get _now => _watch.elapsed;

  int get _requestRemaining =>
      max(0, (_maxTotalBody - _responseReserve) - _keptRequestChars);

  int get _totalRemaining =>
      max(0, _maxTotalBody - _keptRequestChars - _keptResponseChars);

  void _writeResponse(UsageTraceMessage target, String text) {
    if (text.isEmpty) return;
    final added = target.write(text, maxRemaining: _totalRemaining);
    _keptResponseChars += added;
  }

  void asked({
    required String method,
    required String url,
    required Map<String, String> headers,
    required String body,
    int? fullLength,
  }) {
    final budget = min(_maxMessageBody, _requestRemaining);
    final message = UsageTraceMessage(
      method: method,
      url: url,
      headers: headers,
      body: body,
      length: fullLength,
      at: Duration.zero,
      maxBody: budget,
    );
    _keptRequestChars += message.keptChars;
    request = message;
  }

  /// A try to the upstream, as it goes.
  void sending({
    required String method,
    required Uri url,
    required Map<String, String> headers,
    required String body,
    int? fullLength,
  }) {
    _bytes?.close();
    _bytes = null;
    final budget = min(_maxMessageBody, _requestRemaining);
    final message = UsageTraceMessage(
      method: method,
      url: url.toString(),
      headers: headers,
      body: body,
      length: fullLength,
      at: _now,
      maxBody: budget,
    );
    _keptRequestChars += message.keptChars;
    sent.add(message);
  }

  /// Its answer's status and headers.
  void answered(int status, Map<String, String> headers) => received.add(
    UsageTraceMessage(
      status: status,
      headers: headers,
      at: _now,
      maxBody: _maxMessageBody,
    ),
  );

  UsageTraceMessage get _received => received.isEmpty
      ? (received..add(UsageTraceMessage(at: _now, maxBody: _maxMessageBody)))
            .last
      : received.last;

  /// Its answer's body, text as it comes.
  void upstreamText(String text) => _writeResponse(_received, text);

  /// Its answer's body, bytes as they come (an upstream of Anthropic's API,
  /// passed on as they are).
  void upstreamBytes(List<int> chunk) {
    final target = _received;
    _bytes ??= _utf8.startChunkedConversion(
      _Sink((text) => _writeResponse(target, text)),
    );
    _bytes!.add(chunk);
  }

  /// What went back to Claude Code: text as it went.
  void answerText(String text) {
    final target = answer ??= UsageTraceMessage(
      at: _now,
      maxBody: _maxMessageBody,
    );
    _writeResponse(target, text);
  }

  /// Done: what Claude Code was answered with.
  void finish(int status, Map<String, String> headers) {
    _bytes?.close();
    _bytes = null;
    _watch.stop();
    final kept = answer;
    if (kept == null) {
      answer = UsageTraceMessage(
        status: status,
        headers: headers,
        at: _now,
        maxBody: _maxMessageBody,
      );
    } else {
      kept.status = status;
      kept.headers
        ..clear()
        ..addAll(headers);
    }
  }

  /// How long it took, all of it.
  Duration get elapsed => _watch.elapsed;

  Map<String, Object?> toJson() => {
    'v': 1,
    'id': id,
    't': at.millisecondsSinceEpoch,
    'd': duration.inMicroseconds,
    'request': ?request?.toJson(),
    'sent': [for (final message in sent) message.toJson()],
    'received': [for (final message in received) message.toJson()],
    'answer': ?answer?.toJson(),
    if (passedOn) 'passedOn': true,
  };

  /// As read back.
  static UsageTrace? fromJson(Object? json) {
    if (json is! Map || json['id'] is! String) return null;
    final trace = UsageTrace(
      json['id'] as String,
      at: DateTime.fromMillisecondsSinceEpoch(
        (json['t'] as num?)?.toInt() ?? 0,
      ),
    ).._watch.stop();
    trace._duration = Duration(microseconds: (json['d'] as num?)?.toInt() ?? 0);
    trace.request = UsageTraceMessage.fromJson(json['request']);
    for (final message in (json['sent'] as List?) ?? const []) {
      if (UsageTraceMessage.fromJson(message) case final read?) {
        trace.sent.add(read);
      }
    }
    for (final message in (json['received'] as List?) ?? const []) {
      if (UsageTraceMessage.fromJson(message) case final read?) {
        trace.received.add(read);
      }
    }
    trace.answer = UsageTraceMessage.fromJson(json['answer']);
    trace.passedOn = json['passedOn'] == true;
    return trace;
  }

  Duration? _duration;

  /// Only its answer kept (see [UsageTrace.answerOnly]).
  bool get answerOnly =>
      request == null && sent.isEmpty && answer == null && received.isNotEmpty;

  /// How long it took, as kept.
  Duration get duration => _duration ?? elapsed;
}

class _Sink implements Sink<String> {
  _Sink(this._add);

  final void Function(String text) _add;

  @override
  void add(String data) => _add(data);

  @override
  void close() {}
}
