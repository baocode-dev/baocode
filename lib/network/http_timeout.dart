import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Sends an HTTP request with [timeout] covering both opening the request and
/// waiting for the response headers (`request.close()`).
///
/// On timeout or [cancel], the underlying [HttpClientRequest] is aborted so
/// half-open sockets are torn down immediately rather than left hanging.
Future<HttpClientResponse> sendHttpRequest(
  HttpClient client,
  String method,
  Uri url, {
  required Duration timeout,
  void Function(HttpClientRequest request)? prepare,
  List<int>? body,
  Future<void>? cancel,
  Object Function()? cancelError,
  void Function(HttpClientRequest request)? onRequest,
}) async {
  final watch = Stopwatch()..start();
  Duration remaining() {
    final left = timeout - watch.elapsed;
    return left > Duration.zero ? left : const Duration(milliseconds: 1);
  }

  Object makeCancelError() =>
      cancelError?.call() ?? const HttpException('Request cancelled');

  var cancelled = false;
  HttpClientRequest? activeRequest;
  Completer<void>? cancelSignal;
  if (cancel != null) {
    cancelSignal = Completer<void>();
    unawaited(
      cancel.then((_) {
        cancelled = true;
        final error = makeCancelError();
        activeRequest?.abort(error);
        if (!cancelSignal!.isCompleted) cancelSignal.complete();
      }),
    );
  }

  Future<T> race<T>(Future<T> future, {void Function()? onTimeout}) {
    final result = Completer<T>();
    Timer? timer;
    void fail(Object error, [StackTrace? stack]) {
      timer?.cancel();
      if (!result.isCompleted) result.completeError(error, stack);
    }

    if (cancelled) {
      fail(makeCancelError());
      return result.future;
    }
    timer = Timer(remaining(), () {
      onTimeout?.call();
      fail(TimeoutException('HTTP $method ${url.host} timed out', timeout));
    });
    if (cancelSignal != null) {
      unawaited(cancelSignal.future.then((_) => fail(makeCancelError())));
    }
    future.then((value) {
      timer?.cancel();
      if (!result.isCompleted) {
        result.complete(value);
      } else if (value is HttpClientRequest) {
        value.abort(makeCancelError());
      } else if (value is HttpClientResponse) {
        unawaited(drainHttpResponse(value));
      }
    }, onError: (Object error, StackTrace stack) => fail(error, stack));
    return result.future;
  }

  final request = await race(client.openUrl(method, url));
  activeRequest = request;
  if (cancelled) {
    request.abort(makeCancelError());
    throw makeCancelError();
  }
  onRequest?.call(request);
  prepare?.call(request);
  if (body != null) {
    request.add(body);
    // Drop strong reference before awaiting upstream TTFB headers.
    body = null;
  }
  return race(
    request.close(),
    onTimeout: () => request.abort(
      TimeoutException(
        'Timed out waiting for response from ${url.host}',
        timeout,
      ),
    ),
  );
}

/// Wraps an [HttpClientResponse] (or any byte stream) with a per-chunk
/// [idleTimeout], an optional [totalTimeout], and an optional [cancel] future.
///
/// When a timeout or cancellation fires, the upstream subscription is
/// cancelled immediately and an error is emitted before closing the stream so
/// callers exit `await for` and free the underlying socket promptly.
Stream<List<int>> watchHttpResponseStream(
  Stream<List<int>> source, {
  required Duration idleTimeout,
  Duration? totalTimeout,
  Future<void>? cancel,
  Object Function()? cancelError,
  String? label,
}) {
  StreamSubscription<List<int>>? subscription;
  Timer? idleTimer;
  Timer? totalTimer;
  late final StreamController<List<int>> controller;

  void stopTimers() {
    idleTimer?.cancel();
    idleTimer = null;
    totalTimer?.cancel();
    totalTimer = null;
  }

  void abortWith(Object error) {
    stopTimers();
    final sub = subscription;
    subscription = null;
    if (sub != null) unawaited(sub.cancel().catchError((_) {}));
    if (!controller.isClosed) {
      controller
        ..addError(error)
        ..close();
    }
  }

  void armIdle() {
    idleTimer?.cancel();
    idleTimer = Timer(idleTimeout, () {
      abortWith(
        TimeoutException(
          label == null
              ? 'Stream stalled: no data received within ${idleTimeout.inSeconds}s'
              : '$label stalled: no data received within ${idleTimeout.inSeconds}s',
          idleTimeout,
        ),
      );
    });
  }

  controller = StreamController<List<int>>(
    onListen: () {
      armIdle();
      if (totalTimeout != null) {
        totalTimer = Timer(totalTimeout, () {
          abortWith(
            TimeoutException(
              label == null
                  ? 'Stream exceeded total timeout of ${totalTimeout.inSeconds}s'
                  : '$label exceeded total timeout of ${totalTimeout.inSeconds}s',
              totalTimeout,
            ),
          );
        });
      }
      if (cancel != null) {
        unawaited(
          cancel.then((_) {
            abortWith(
              cancelError?.call() ?? const HttpException('Stream cancelled'),
            );
          }),
        );
      }
      subscription = source.listen(
        (chunk) {
          if (chunk.isNotEmpty) armIdle();
          if (!controller.isClosed) controller.add(chunk);
        },
        onError: (Object error, StackTrace stack) {
          stopTimers();
          if (!controller.isClosed) controller.addError(error, stack);
        },
        onDone: () {
          stopTimers();
          if (!controller.isClosed) controller.close();
        },
        cancelOnError: true,
      );
    },
    onPause: () {
      idleTimer?.cancel();
      subscription?.pause();
    },
    onResume: () {
      if (subscription != null && !controller.isClosed) armIdle();
      subscription?.resume();
    },
    onCancel: () {
      stopTimers();
      final sub = subscription;
      subscription = null;
      return sub?.cancel();
    },
  );
  return controller.stream;
}

/// Wraps [source] with a progress-based idle timeout that ONLY resets its
/// timer when [isProgress] returns true for an item (so SSE comments, `ping`
/// keep-alives, and empty deltas cannot keep a stalled stream alive forever).
///
/// Before the first meaningful progress item arrives, [initialTimeout] (or
/// [idleTimeout] when omitted) bounds the wait (e.g. long-context prefill or
/// hidden reasoning before TTFT); afterwards, [idleTimeout] bounds gaps
/// between meaningful progress events.
Stream<T> watchProgressStream<T>(
  Stream<T> source, {
  required Duration idleTimeout,
  Duration? initialTimeout,
  required bool Function(T item) isProgress,
  Duration? totalTimeout,
  Future<void>? cancel,
  Object Function()? cancelError,
  String? label,
}) {
  StreamSubscription<T>? subscription;
  Timer? idleTimer;
  Timer? totalTimer;
  var sawProgress = false;
  final progressWatch = Stopwatch()..start();
  late final StreamController<T> controller;

  Duration currentIdleLimit() =>
      sawProgress ? idleTimeout : (initialTimeout ?? idleTimeout);

  void stopTimers() {
    idleTimer?.cancel();
    idleTimer = null;
    totalTimer?.cancel();
    totalTimer = null;
  }

  void abortWith(Object error) {
    stopTimers();
    final sub = subscription;
    subscription = null;
    if (sub != null) unawaited(sub.cancel().catchError((_) {}));
    if (!controller.isClosed) {
      controller
        ..addError(error)
        ..close();
    }
  }

  void armIdle() {
    idleTimer?.cancel();
    final limit = currentIdleLimit();
    final remaining = limit - progressWatch.elapsed;
    final delay = remaining > Duration.zero
        ? remaining
        : const Duration(milliseconds: 1);
    idleTimer = Timer(delay, () {
      abortWith(
        TimeoutException(
          label == null
              ? 'Stream stalled: no progress received within ${limit.inSeconds}s'
              : '$label stalled: no progress received within ${limit.inSeconds}s',
          limit,
        ),
      );
    });
  }

  controller = StreamController<T>(
    onListen: () {
      progressWatch.reset();
      armIdle();
      if (totalTimeout != null) {
        totalTimer = Timer(totalTimeout, () {
          abortWith(
            TimeoutException(
              label == null
                  ? 'Stream exceeded total timeout of ${totalTimeout.inSeconds}s'
                  : '$label exceeded total timeout of ${totalTimeout.inSeconds}s',
              totalTimeout,
            ),
          );
        });
      }
      if (cancel != null) {
        unawaited(
          cancel.then((_) {
            abortWith(
              cancelError?.call() ?? const HttpException('Stream cancelled'),
            );
          }),
        );
      }
      subscription = source.listen(
        (item) {
          if (isProgress(item)) {
            sawProgress = true;
            progressWatch.reset();
            armIdle();
          }
          if (!controller.isClosed) controller.add(item);
        },
        onError: (Object error, StackTrace stack) {
          stopTimers();
          if (!controller.isClosed) controller.addError(error, stack);
        },
        onDone: () {
          stopTimers();
          if (!controller.isClosed) controller.close();
        },
        cancelOnError: true,
      );
    },
    onPause: () {
      idleTimer?.cancel();
      subscription?.pause();
    },
    onResume: () {
      if (subscription != null && !controller.isClosed) armIdle();
      subscription?.resume();
    },
    onCancel: () {
      stopTimers();
      final sub = subscription;
      subscription = null;
      return sub?.cancel();
    },
  );
  return controller.stream;
}

/// Decodes [response] as UTF-8 text bounded by [timeout] (and optional
/// [cancel]). Throws [TimeoutException] if the body stalls or exceeds
/// [timeout], cancelling the underlying response stream immediately.
Future<String> readHttpResponseText(
  Stream<List<int>> response, {
  required Duration timeout,
  Future<void>? cancel,
  Object Function()? cancelError,
  String? label,
}) {
  final watched = watchHttpResponseStream(
    response,
    idleTimeout: timeout,
    totalTimeout: timeout,
    cancel: cancel,
    cancelError: cancelError,
    label: label,
  );
  return watched.transform(const Utf8Decoder(allowMalformed: true)).join();
}

/// Sends a non-streaming HTTP request and reads the entire response body as
/// UTF-8 within a single [timeout] budget covering connection, headers, and
/// body transfer.
Future<({int statusCode, HttpHeaders headers, String body})> fetchHttpText(
  HttpClient client,
  String method,
  Uri url, {
  Duration timeout = const Duration(seconds: 30),
  void Function(HttpClientRequest request)? prepare,
  List<int>? body,
  Future<void>? cancel,
  Object Function()? cancelError,
}) async {
  final watch = Stopwatch()..start();
  final response = await sendHttpRequest(
    client,
    method,
    url,
    timeout: timeout,
    prepare: prepare,
    body: body,
    cancel: cancel,
    cancelError: cancelError,
  );
  final left = timeout - watch.elapsed;
  final text = await readHttpResponseText(
    response,
    timeout: left > Duration.zero ? left : const Duration(milliseconds: 1),
    cancel: cancel,
    cancelError: cancelError,
    label: 'HTTP $method ${url.host}',
  );
  return (
    statusCode: response.statusCode,
    headers: response.headers,
    body: text,
  );
}

/// Drains [response] with a bounded timeout so an unresponsive server cannot
/// block cleanup.
Future<void> drainHttpResponse(
  HttpClientResponse response, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final completer = Completer<void>();
  late final StreamSubscription<List<int>> sub;
  Timer? timer;
  void finish() {
    timer?.cancel();
    if (!completer.isCompleted) completer.complete();
  }

  timer = Timer(timeout, () {
    unawaited(sub.cancel().catchError((_) {}));
    finish();
  });
  sub = response.listen(
    (_) {},
    onError: (_) => finish(),
    onDone: finish,
    cancelOnError: true,
  );
  return completer.future;
}
