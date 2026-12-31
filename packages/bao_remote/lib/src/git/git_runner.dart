import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_agent/encoding.dart';
import 'package:path/path.dart' as p;

import '../files/ide_file.dart';
import '../files/recursive_watch.dart';
import '../platform/process_isolate.dart';
import '../platform/process_tree.dart';
import 'git_types.dart';

// `GIT_OPTIONAL_LOCKS=0` rather than `--no-optional-locks`: the same in Git
// 2.15+, and ignored by older ones, which fail on the option (#311).
const _gitEnvironment = {
  'GIT_TERMINAL_PROMPT': '0',
  'GIT_EDITOR': 'true',
  'GIT_OPTIONAL_LOCKS': '0',
};

List<String> _gitArguments(List<String> arguments) => [
  '-c',
  'core.fsmonitor=false',
  ...arguments,
];

/// Runs the local `git` without a shell, prompts or an editor, and without
/// optional index refreshes or a configured fsmonitor hook.
///
/// With [limit], the output is NUL-terminated records (`-z`) of which only
/// the first [limit] are read: Git is stopped at the one after, and the
/// output is [IdeGitOutput.truncated] (VS Code's `git.statusLimit`).
/// [stdin] is written to it, and [environment] added to its. It is started
/// from the isolate of [onProcessIsolate], not this one.
Future<IdeGitOutput> runGit(
  List<String> arguments, {
  required String workingDirectory,
  int? limit,
  String? stdin,
  Map<String, String>? environment,
}) => onProcessIsolate(
  () => _runGit(
    arguments,
    workingDirectory: workingDirectory,
    limit: limit,
    stdin: stdin,
    environment: environment,
  ),
);

Future<IdeGitOutput> _runGit(
  List<String> arguments, {
  required String workingDirectory,
  int? limit,
  String? stdin,
  Map<String, String>? environment,
}) async {
  try {
    if (stdin != null || environment != null) {
      return await _runWith(
        arguments,
        workingDirectory,
        stdin: stdin,
        environment: environment,
      );
    }
    if (limit != null) {
      return await _runLimited(arguments, workingDirectory, limit);
    }
    final process = await Process.start(
      'git',
      _gitArguments(arguments),
      workingDirectory: workingDirectory,
      environment: _gitEnvironment,
    );
    final childJob = WindowsChildJob.attach(process.pid);
    int? creationTime;
    if (childJob == null) {
      creationTime = Platform.isWindows
          ? windowsProcessIdentity(process.pid)?.creationTime
          : null;
      trackManagedChildProcess(process.pid);
    }
    var exited = false;
    unawaited(
      process.exitCode.then<void>(
        (_) => exited = true,
        onError: (Object _) => exited = true,
      ),
    );
    try {
      final stdout = BytesBuilder(copy: false);
      final stderr = BytesBuilder(copy: false);
      final reading = Future.wait<void>([
        process.stdout.listen(stdout.add).asFuture<void>(),
        process.stderr.listen(stderr.add).asFuture<void>(),
      ]);
      unawaited(process.stdin.close().catchError((Object _) {}));
      final int exitCode;
      try {
        exitCode = await process.exitCode.timeout(const Duration(seconds: 60));
      } on TimeoutException {
        _killGitProcess(
          process,
          ProcessSignal.sigkill,
          childJob: childJob,
          creationTime: creationTime,
          exited: exited,
        );
        unawaited(reading.catchError((Object _) => const <void>[]));
        rethrow;
      }
      await reading;
      return IdeGitOutput(
        exitCode,
        _decodeGitText(stdout.takeBytes()),
        utf8.decode(stderr.takeBytes(), allowMalformed: true),
      );
    } finally {
      childJob?.close();
    }
  } on ProcessException catch (error) {
    // Started in a folder there is not, the error is the same as for no Git.
    if (!Directory(workingDirectory).existsSync()) {
      throw IdeGitUnavailableException(
        'No such folder to run Git in: $workingDirectory',
      );
    }
    throw IdeGitUnavailableException(
      'Git is not installed or could not be started: ${error.message}',
      notInstalled: true,
    );
  } on TimeoutException {
    throw const IdeGitUnavailableException(
      'Git did not respond within 60 seconds.',
    );
  }
}

void _killGitProcess(
  Process process,
  ProcessSignal signal, {
  required WindowsChildJob? childJob,
  required int? creationTime,
  required bool exited,
}) {
  if (childJob?.terminateAndClose() ?? false) return;
  if (exited) return;
  if (Platform.isWindows && (creationTime == null || creationTime <= 0)) {
    // Fail-closed: never kill a bare PID on Windows without a Job Object or a
    // verified FILETIME creationTime.
    return;
  }
  killProcessTree(process.pid, signal, null, creationTime);
}

String _decodeGitText(List<int> bytes) {
  if (bytes.isEmpty) return '';
  if (checkUtf8(bytes).valid) return utf8.decode(bytes);
  if (isBinaryBytes(bytes)) return utf8.decode(bytes, allowMalformed: true);
  return decodeTextBytes(bytes).text;
}

/// [runGit] with [stdin] written to it and [environment] added.
Future<IdeGitOutput> _runWith(
  List<String> arguments,
  String workingDirectory, {
  String? stdin,
  Map<String, String>? environment,
}) async {
  final process = await Process.start(
    'git',
    _gitArguments(arguments),
    workingDirectory: workingDirectory,
    environment: {..._gitEnvironment, ...?environment},
  );
  final childJob = WindowsChildJob.attach(process.pid);
  int? creationTime;
  if (childJob == null) {
    creationTime = Platform.isWindows
        ? windowsProcessIdentity(process.pid)?.creationTime
        : null;
    trackManagedChildProcess(process.pid);
  }
  var exited = false;
  unawaited(
    process.exitCode.then<void>(
      (_) => exited = true,
      onError: (Object _) => exited = true,
    ),
  );
  try {
    final stdout = process.stdout.transform(utf8.decoder).join();
    final stderr = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    unawaited(process.stdin.done.catchError((Object _) {}));
    if (stdin != null) process.stdin.add(utf8.encode(stdin));
    await process.stdin.close().catchError((Object _) {});
    try {
      final exitCode = await process.exitCode.timeout(
        const Duration(seconds: 60),
      );
      return IdeGitOutput(exitCode, await stdout, await stderr);
    } on TimeoutException {
      _killGitProcess(
        process,
        ProcessSignal.sigkill,
        childJob: childJob,
        creationTime: creationTime,
        exited: exited,
      );
      unawaited(stdout.catchError((Object _) => ''));
      unawaited(stderr.catchError((Object _) => ''));
      rethrow;
    }
  } finally {
    childJob?.close();
  }
}

/// [runGit] reading at most [limit] NUL-terminated records.
Future<IdeGitOutput> _runLimited(
  List<String> arguments,
  String workingDirectory,
  int limit,
) async {
  assert(limit > 0);
  final process = await Process.start(
    'git',
    _gitArguments(arguments),
    workingDirectory: workingDirectory,
    environment: _gitEnvironment,
  );
  final childJob = WindowsChildJob.attach(process.pid);
  int? creationTime;
  if (childJob == null) {
    creationTime = Platform.isWindows
        ? windowsProcessIdentity(process.pid)?.creationTime
        : null;
    trackManagedChildProcess(process.pid);
  }
  var exited = false;
  unawaited(
    process.exitCode.then<void>(
      (_) => exited = true,
      onError: (Object _) => exited = true,
    ),
  );
  try {
    unawaited(process.stdin.close().catchError((Object _) {}));
    final stdout = BytesBuilder(copy: false);
    final stderr = BytesBuilder(copy: false);
    var records = 0;
    // Where the [limit]th record ends.
    var end = -1;
    final more = Completer<bool>();
    late final StreamSubscription<List<int>> reading;
    reading = process.stdout.listen(
      (chunk) {
        var at = 0;
        while (true) {
          at = chunk.indexOf(0, at);
          if (at < 0) break;
          records++;
          if (records == limit) end = stdout.length + at + 1;
          if (records > limit) {
            stdout.add(chunk);
            unawaited(reading.cancel());
            _killGitProcess(
              process,
              ProcessSignal.sigterm,
              childJob: childJob,
              creationTime: creationTime,
              exited: exited,
            );
            more.complete(true);
            return;
          }
          at++;
        }
        stdout.add(chunk);
      },
      onDone: () {
        if (!more.isCompleted) more.complete(false);
      },
      onError: (Object error) {
        if (!more.isCompleted) more.completeError(error);
      },
      cancelOnError: true,
    );
    final errors = process.stderr.listen(stderr.add).asFuture<void>();
    try {
      final truncated = await more.future.timeout(const Duration(seconds: 60));
      if (truncated) {
        final bytes = stdout.takeBytes();
        unawaited(errors.catchError((Object _) {}));
        return IdeGitOutput.truncated(
          utf8.decode(Uint8List.sublistView(bytes, 0, end)),
        );
      }
      final exitCode = await process.exitCode.timeout(
        const Duration(seconds: 60),
      );
      await errors.timeout(const Duration(seconds: 5), onTimeout: () {});
      return IdeGitOutput(
        exitCode,
        utf8.decode(stdout.takeBytes()),
        utf8.decode(stderr.takeBytes(), allowMalformed: true),
      );
    } on TimeoutException {
      _killGitProcess(
        process,
        ProcessSignal.sigkill,
        childJob: childJob,
        creationTime: creationTime,
        exited: exited,
      );
      unawaited(reading.cancel());
      unawaited(errors.catchError((Object _) {}));
      rethrow;
    }
  } finally {
    childJob?.close();
  }
}

/// File changes under [repositoryRoot] that can change the status: the
/// working tree, and the index, HEAD and refs of `.git` (not its objects
/// or logs), each as the path changed. An error (changes lost) is passed
/// on.
Stream<String> watchRepository(String repositoryRoot) {
  final gitDir = p.join(repositoryRoot, '.git');
  bool relevant(String path) {
    if (!p.isWithin(gitDir, path)) return true;
    final inside = p.split(p.relative(path, from: gitDir));
    return switch (inside.first) {
      'index' || 'HEAD' || 'refs' || 'packed-refs' || 'MERGE_HEAD' => true,
      _ => false,
    };
  }

  try {
    return Directory(repositoryRoot)
        .watch(recursive: true)
        .where(
          (event) =>
              relevant(event.path) ||
              // `index.lock` renamed to `index`, as Git writes it.
              (event is FileSystemMoveEvent &&
                  event.destination != null &&
                  relevant(event.destination!)),
        )
        .map(
          (event) => switch (event) {
            FileSystemMoveEvent(:final destination?)
                when relevant(destination) =>
              destination,
            _ => event.path,
          },
        );
  } on FileSystemException {
    return const Stream.empty();
  } on UnsupportedError {
    return const Stream.empty();
  }
}

/// [watchRepository] where a tree cannot be watched whole (Linux): each
/// folder on its own, but not those of `.git` other than `refs`, nor the
/// dependency and build folders Quick Open skips.
Stream<String> watchRepositoryRecursively(String repositoryRoot) {
  final gitDir = p.join(repositoryRoot, '.git');
  bool relevant(String path) {
    if (!p.isWithin(gitDir, path)) return true;
    final inside = p.split(p.relative(path, from: gitDir));
    return switch (inside.first) {
      'index' || 'HEAD' || 'refs' || 'packed-refs' || 'MERGE_HEAD' => true,
      _ => false,
    };
  }

  return watchRecursively(
    repositoryRoot,
    skip: (dir) {
      if (p.isWithin(gitDir, dir)) {
        return p.split(p.relative(dir, from: gitDir)).first != 'refs';
      }
      return dir != gitDir &&
          ideIndexExcludedDirectories.contains(p.basename(dir));
    },
  ).where((event) => relevant(event.path)).map((event) => event.path);
}
