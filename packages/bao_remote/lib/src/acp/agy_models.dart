import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'agy_runtime.dart';

final _signInHintPattern = RegExp(
  r'log ?in|sign ?in|logged',
  caseSensitive: false,
);

/// Runs `agy models` and returns the parsed models alongside the signed-in
/// account email observed in the CLI's temporary log file (if available).
///
/// Passes `--log-file <temp>` so the CLI's OAuth log line can be read without
/// touching the user's keyring or leaving stray log files behind. If the
/// binary rejects `--log-file` (no log file created and no sign-in error),
/// retries once with plain `['models']`.
Future<({List<AgyModel> models, String? account})> runAgyModels({
  required String executable,
  required Map<String, String> environment,
  Duration timeout = const Duration(seconds: 60),
}) async {
  Future<ProcessResult> invoke(List<String> args) async {
    try {
      return await Process.run(
        executable,
        args,
        environment: {
          ...environment,
          // `agy` only disables its background auto-updater on `'true'` (not
          // `'1'`); on Windows that updater spawns a visible console window.
          'AGY_CLI_DISABLE_AUTO_UPDATE': 'true',
        },
        includeParentEnvironment: Platform.isWindows,
        stdoutEncoding: const Utf8Codec(allowMalformed: true),
        stderrEncoding: const Utf8Codec(allowMalformed: true),
      ).timeout(timeout);
    } on TimeoutException {
      throw const AgyUnavailable('Antigravity did not list its models');
    } on ProcessException catch (error) {
      throw AgyUnavailable(
        'Antigravity could not start',
        detail: error.message,
      );
    }
  }

  Directory? tempDir;
  try {
    tempDir = await Directory.systemTemp.createTemp('baocode-agy-models-');
    final logFile = File(p.join(tempDir.path, 'models.log'));

    var result = await invoke(['--log-file', logFile.path, 'models']);
    var output = '${result.stdout}';
    var models = parseAgyModels(output);
    if (models.isNotEmpty) {
      String? account;
      try {
        if (logFile.existsSync()) {
          account = parseAgyAccountFromLog(
            await logFile.readAsString(
              encoding: const Utf8Codec(allowMalformed: true),
            ),
          );
        }
      } on Object {
        // Account display is best-effort; models already succeeded.
      }
      return (models: models, account: account);
    }

    var said = '$output\n${result.stderr}'.trim();
    if (!_signInHintPattern.hasMatch(said) && !logFile.existsSync()) {
      result = await invoke(const ['models']);
      output = '${result.stdout}';
      models = parseAgyModels(output);
      if (models.isNotEmpty) return (models: models, account: null);
      said = '$output\n${result.stderr}'.trim();
    }

    if (_signInHintPattern.hasMatch(said)) {
      throw AgyUnavailable(
        'Sign in to Antigravity',
        signIn: true,
        detail: said,
      );
    }
    throw AgyUnavailable('Antigravity listed no models', detail: said);
  } finally {
    if (tempDir != null) {
      try {
        await tempDir.delete(recursive: true);
      } on Object {
        // Best-effort cleanup.
      }
    }
  }
}

/// Disk persistence for the last successful `agy models` lookup under
/// `<root>/account_cache.json`.
///
/// Keeping this small JSON file avoids re-spawning `agy models` (which cold-starts
/// the Antigravity backend for ~10s and flashes a console window on Windows)
/// every time the user opens the Antigravity settings page or restarts the app.
class AgyAccountCache {
  AgyAccountCache(this.root);

  final String root;

  File get file => File(p.join(root, 'account_cache.json'));

  /// Reads the cached models and account synchronously; returns `null` when
  /// absent, empty, or malformed.
  AgyModelsCache? readSync() {
    try {
      final target = file;
      if (!target.existsSync()) return null;
      final decoded = jsonDecode(target.readAsStringSync());
      if (decoded is! Map) return null;
      final parsed = AgyModelsCache.fromJson(decoded.cast<String, Object?>());
      if (parsed.models.isEmpty) return null;
      return parsed;
    } on Object {
      return null;
    }
  }

  /// Writes [cache] atomically (temp file + rename). Best-effort: I/O errors
  /// are ignored so caching never blocks listing models.
  Future<void> write(AgyModelsCache cache) async {
    try {
      final dir = Directory(root);
      if (!dir.existsSync()) await dir.create(recursive: true);
      final target = file;
      final temp = File('${target.path}.tmp.$pid');
      await temp.writeAsString(jsonEncode(cache.toJson()));
      await temp.rename(target.path);
    } on Object {
      // Best-effort persistence.
    }
  }

  /// Removes any cached file (e.g. on sign-out or when `agy models` reports
  /// the account is signed out).
  Future<void> clear() async {
    try {
      final target = file;
      if (target.existsSync()) await target.delete();
    } on Object {
      // Best-effort cleanup.
    }
  }
}
