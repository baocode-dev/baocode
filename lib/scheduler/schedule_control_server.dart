import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'scheduled_task.dart';
import 'task_scheduler_service.dart';

/// Outcome of resolving the calling BaoCode session from a working directory.
enum ScheduleSessionResolutionStatus {
  /// Exactly one active session matched.
  resolved,

  /// No active session matched the requested working directory.
  notFound,

  /// Multiple concurrent active sessions matched; caller must disambiguate.
  ambiguous,
}

typedef ScheduleSessionResolution = ({
  ScheduleSessionResolutionStatus status,
  String? sessionId,
});

/// Resolves an active BaoCode session ID from a working directory when a
/// request comes from a process without `BAOCODE_SESSION_ID`.
typedef ScheduleSessionResolver = ScheduleSessionResolution Function(
  String cwd,
);

/// Loopback-only (`127.0.0.1:0`) authenticated JSON REST control plane for
/// BaoCode's built-in CLI scheduler (`baocode-schedule`).
///
/// Generates a fresh 32-byte CSPRNG Bearer token per start, compares tokens in
/// constant time, binds exclusively to `127.0.0.1`, and always returns
/// actionable error messages without leaking Dart stack traces.
class ScheduleControlServer {
  ScheduleControlServer._({
    required this._server,
    required this.token,
    required this._scheduler,
    this._resolveSessionId,
  }) {
    _server.listen(_handleRequest, cancelOnError: false);
  }

  /// Maximum accepted JSON request body size (64 KiB).
  static const maxBodyBytes = 64 * 1024;

  final HttpServer _server;
  final TaskSchedulerService _scheduler;
  final ScheduleSessionResolver? _resolveSessionId;
  bool _closed = false;

  /// Per-launch 256-bit (64 hex char) Bearer token.
  final String token;

  /// Bound ephemeral port on `127.0.0.1`.
  int get port => _server.port;

  /// Base URL injected into child processes as `BAOCODE_SCHEDULE_URL`.
  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  bool get isClosed => _closed;

  /// Binds exclusively to `127.0.0.1:0` and starts handling control requests.
  static Future<ScheduleControlServer> start(
    TaskSchedulerService scheduler, {
    ScheduleSessionResolver? resolveSessionId,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return ScheduleControlServer._(
      server: server,
      token: generateToken(),
      scheduler: scheduler,
      resolveSessionId: resolveSessionId,
    );
  }

  /// Generates a 32-byte (256-bit) CSPRNG hex token.
  @visibleForTesting
  static String generateToken() {
    final rng = math.Random.secure();
    final buf = StringBuffer();
    for (var i = 0; i < 32; i++) {
      buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  /// Constant-time comparison of UTF-8 strings (folds length difference into
  /// the accumulator without early exit).
  @visibleForTesting
  static bool constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    final maxLen = aBytes.length > bBytes.length
        ? aBytes.length
        : bBytes.length;
    var diff = aBytes.length ^ bBytes.length;
    for (var i = 0; i < maxLen; i++) {
      final av = i < aBytes.length ? aBytes[i] : 0;
      final bv = i < bBytes.length ? bBytes[i] : 0;
      diff |= av ^ bv;
    }
    return diff == 0;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _server.close(force: true);
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (!_isAuthorized(request)) {
        await _sendJson(request.response, HttpStatus.unauthorized, {
          'error':
              'Unauthorized. Ensure BAOCODE_SCHEDULE_TOKEN is set and matches '
              'the active BaoCode session.',
        });
        return;
      }

      final segments = request.uri.pathSegments;
      if (segments.length < 2 ||
          segments[0] != 'v1' ||
          segments[1] != 'schedules') {
        await _sendJson(request.response, HttpStatus.notFound, {
          'error':
              'Unknown endpoint "${request.uri.path}". Use the '
              'baocode-schedule CLI (run "baocode-schedule --help").',
        });
        return;
      }

      if (segments.length == 2) {
        switch (request.method) {
          case 'POST':
            await _handleCreate(request);
          case 'GET':
            await _handleList(request);
          default:
            await _sendJson(request.response, HttpStatus.methodNotAllowed, {
              'error':
                  'Method ${request.method} is not allowed on /v1/schedules. '
                  'Use GET to list or POST to create.',
            });
        }
        return;
      }

      final id = Uri.decodeComponent(segments[2]);
      if (segments.length == 3) {
        switch (request.method) {
          case 'GET':
            await _handleGet(request, id);
          case 'DELETE':
            await _handleDelete(request, id);
          default:
            await _sendJson(request.response, HttpStatus.methodNotAllowed, {
              'error':
                  'Method ${request.method} is not allowed on '
                  '/v1/schedules/$id. Use GET or DELETE.',
            });
        }
        return;
      }

      if (segments.length == 4 && request.method == 'POST') {
        switch (segments[3]) {
          case 'pause':
            await _handlePause(request, id);
            return;
          case 'resume':
            await _handleResume(request, id);
            return;
        }
      }

      await _sendJson(request.response, HttpStatus.notFound, {
        'error':
            'Unknown schedule action "${request.method} ${request.uri.path}". '
            'Valid actions are list, get, create, pause, resume, delete.',
      });
    } on ScheduleException catch (error) {
      await _sendJson(request.response, error.statusCode, {
        'error': error.message,
      });
    } on _BodyTooLargeException {
      await _sendJson(request.response, HttpStatus.requestEntityTooLarge, {
        'error':
            'Request body exceeds the ${maxBodyBytes ~/ 1024} KiB limit. '
            'Shorten --prompt and retry.',
      });
    } on FormatException catch (error) {
      await _sendJson(request.response, HttpStatus.badRequest, {
        'error': 'Invalid JSON payload: ${error.message}',
      });
    } on Object {
      // Never leak Dart stack traces or internal exception details.
      await _sendJson(request.response, HttpStatus.internalServerError, {
        'error': 'Internal scheduler error while processing request.',
      });
    }
  }

  bool _isAuthorized(HttpRequest request) {
    final header = request.headers.value(HttpHeaders.authorizationHeader);
    if (header == null) return false;
    const prefix = 'Bearer ';
    if (!header.startsWith(prefix)) return false;
    final candidate = header.substring(prefix.length);
    if (candidate.isEmpty) return false;
    return constantTimeEquals(candidate, token);
  }

  Future<void> _handleCreate(HttpRequest request) async {
    final body = await _readJsonObject(request);
    final prompt = _optionalString(body, 'prompt') ?? '';
    final cron = _optionalString(body, 'cron');
    final delay = _optionalString(body, 'in') ?? _optionalString(body, 'delay');
    final runAt = _optionalString(body, 'at') ?? _optionalString(body, 'runAt');
    final name = _optionalString(body, 'name');
    final cwd = _optionalString(body, 'cwd') ?? '';
    final newChat = _optionalBool(body, 'newChat') ?? false;
    final maxRuns = _optionalInt(body, 'maxRuns');
    final model = _optionalString(body, 'model');
    final effort = _optionalString(body, 'effort');

    var sessionId = _optionalString(body, 'sessionId')?.trim();
    if (sessionId != null && sessionId.isEmpty) sessionId = null;
    if (!newChat && sessionId == null) {
      final resolution =
          _resolveSessionId?.call(cwd) ??
          const (
            status: ScheduleSessionResolutionStatus.notFound,
            sessionId: null,
          );
      switch (resolution.status) {
        case ScheduleSessionResolutionStatus.resolved:
          final resolved = resolution.sessionId?.trim();
          if (resolved != null && resolved.isNotEmpty) {
            sessionId = resolved;
          }
        case ScheduleSessionResolutionStatus.ambiguous:
          final scope = cwd.trim().isEmpty ? 'BaoCode' : '"${cwd.trim()}"';
          throw ScheduleException(
            'Multiple concurrent sessions are active in $scope. Pass '
            '--session <id> to bind a specific session, or pass --new-chat to '
            'start a fresh chat when triggered.',
            statusCode: HttpStatus.conflict,
          );
        case ScheduleSessionResolutionStatus.notFound:
          break;
      }
      if (sessionId == null) {
        throw const ScheduleException(
          'Could not determine the target BaoCode session ID. Pass '
          '--session <id> to target a specific session, or pass --new-chat to '
          'start a fresh chat when triggered.',
          statusCode: HttpStatus.badRequest,
        );
      }
    }

    final task = await _scheduler.createTask(
      cron: cron,
      delay: delay,
      runAt: runAt,
      prompt: prompt,
      name: name,
      maxRuns: maxRuns,
      newChat: newChat,
      cwd: cwd,
      sessionId: sessionId,
      model: model,
      effort: effort,
    );
    await _sendJson(request.response, HttpStatus.created, {
      'task': task.toJson(),
    });
  }

  Future<void> _handleList(HttpRequest request) async {
    final params = request.uri.queryParameters;
    final allRaw = params['all']?.trim().toLowerCase();
    final includeAll = allRaw == '1' || allRaw == 'true';
    final sessionId = params['sessionId']?.trim();
    if (!includeAll && (sessionId == null || sessionId.isEmpty)) {
      throw const ScheduleException(
        'Missing session filter. Pass ?sessionId=<id> or ?all=1 '
        '(CLI: "baocode-schedule list --all" or '
        '"baocode-schedule list --session <id>").',
        statusCode: HttpStatus.badRequest,
      );
    }
    final tasks = _scheduler.listTasks(
      sessionId: sessionId,
      includeAll: includeAll,
    );
    await _sendJson(request.response, HttpStatus.ok, {
      'tasks': [for (final task in tasks) task.toJson()],
    });
  }

  Future<void> _handleGet(HttpRequest request, String id) async {
    final task = _scheduler.getTask(id);
    if (task == null) {
      throw ScheduleException(
        'Scheduled task "$id" not found. Run "baocode-schedule list --all" '
        'to see existing task IDs.',
        statusCode: HttpStatus.notFound,
      );
    }
    await _sendJson(request.response, HttpStatus.ok, {'task': task.toJson()});
  }

  Future<void> _handlePause(HttpRequest request, String id) async {
    final task = await _scheduler.pauseTask(id);
    await _sendJson(request.response, HttpStatus.ok, {'task': task.toJson()});
  }

  Future<void> _handleResume(HttpRequest request, String id) async {
    final task = await _scheduler.resumeTask(id);
    await _sendJson(request.response, HttpStatus.ok, {'task': task.toJson()});
  }

  Future<void> _handleDelete(HttpRequest request, String id) async {
    await _scheduler.deleteTask(id);
    await _sendJson(request.response, HttpStatus.ok, {
      'deleted': true,
      'id': id.trim(),
    });
  }

  Future<Map<String, Object?>> _readJsonObject(HttpRequest request) async {
    final chunks = <int>[];
    await for (final chunk in request) {
      if (chunks.length + chunk.length > maxBodyBytes) {
        throw const _BodyTooLargeException();
      }
      chunks.addAll(chunk);
    }
    if (chunks.isEmpty) return const {};
    final decoded = jsonDecode(utf8.decode(chunks));
    if (decoded is! Map) {
      throw const FormatException('Expected a JSON object body.');
    }
    return {
      for (final MapEntry(:key, :value) in decoded.entries)
        if (key is String) key: value,
    };
  }

  String? _optionalString(Map<String, Object?> map, String key) {
    final value = map[key];
    if (value == null) return null;
    if (value is String) return value;
    throw ScheduleException('Field "$key" must be a string.');
  }

  bool? _optionalBool(Map<String, Object?> map, String key) {
    final value = map[key];
    if (value == null) return null;
    if (value is bool) return value;
    throw ScheduleException('Field "$key" must be a boolean.');
  }

  int? _optionalInt(Map<String, Object?> map, String key) {
    final value = map[key];
    if (value == null) return null;
    if (value is int) return value;
    if (value is num && value == value.truncateToDouble()) {
      return value.toInt();
    }
    throw ScheduleException('Field "$key" must be an integer.');
  }

  Future<void> _sendJson(
    HttpResponse response,
    int statusCode,
    Map<String, Object?> body,
  ) async {
    try {
      response
        ..statusCode = statusCode
        ..headers.contentType = ContentType.json
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..write(jsonEncode(body));
      await response.close();
    } on Object {
      // Client disconnected before reading the response.
    }
  }
}

class _BodyTooLargeException implements Exception {
  const _BodyTooLargeException();
}
