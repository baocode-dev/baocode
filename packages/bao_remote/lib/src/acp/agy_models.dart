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
        environment: environment,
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
