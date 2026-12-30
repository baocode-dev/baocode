import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:bao_agent/bao_agent.dart' show FileIndex;
import 'package:bao_remote/local.dart' show runCommandOnProcessIsolate;
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:path/path.dart' as p;

import '../../platform/data_dir.dart';
import 'local_claude_io.dart';

/// ripgrep for BaoCode's own core where the machine has none (#883): as
/// Claude Code's own build carries one (it is ripgrep when run with
/// `ARGV0=rg`), the one BaoCode runs gives it. Without, a search on
/// Windows was cmd.exe's `findstr` or a script written for it: slow, and
/// short of what `rg` finds.
abstract final class CoreRipgrep {
  static const _maxCacheEntries = 16;

  /// In-flight/completed ripgrep probe per executable path (dedupes concurrent
  /// launches and avoids re-spawning `--version`).
  static final Map<String, Future<({bool isRipgrep, bool transientFailure})>>
  _ripgrepChecks = {};

  /// Cached resolution per `(effectivePath, binDir)` so repeated `session_new`
  /// calls never repeat `FileIndex.which` or shim I/O on the UI thread.
  static final Map<
    (String, String),
    Future<({String? bin, String? executable, bool transientFailure})>
  >
  _resolutions = {};

  /// Verified shim signatures `(dir, executable, windows)` already on disk.
  static final Set<(String, String, bool)> _verifiedShims = {};

  /// Test hook replacing [LocalClaude.locate] lookup.
  @visibleForTesting
  static Future<String?> Function()? locateExecutableForTesting;

  /// Test hook replacing `_isRipgrep` boolean probe.
  @visibleForTesting
  static Future<bool> Function(String executable)? isRipgrepForTesting;

  /// Test hook replacing `_probeRipgrep` with explicit transient-failure signal.
  @visibleForTesting
  static Future<({bool isRipgrep, bool transientFailure})> Function(
    String executable,
  )?
  probeRipgrepForTesting;

  /// Clears cached probes, PATH resolutions, and verified shim entries.
  @visibleForTesting
  static void resetCacheForTesting() {
    _ripgrepChecks.clear();
    _resolutions.clear();
    _verifiedShims.clear();
    locateExecutableForTesting = null;
    isRipgrepForTesting = null;
    probeRipgrepForTesting = null;
  }

  /// [environment] with `rg` on its `PATH` and Claude Code's build named
  /// for the core's own searches ([FileIndex.multicallVariable]), where it
  /// has no `rg` and that build gives one; else as it is.
  static Future<void> addTo(Map<String, String> environment) async {
    final key = _pathKeyOf(environment);
    final rawPath = environment[key];
    final effectivePath =
        environment['PATH'] ??
        environment['Path'] ??
        rawPath ??
        Platform.environment['PATH'] ??
        '';
    final binDir = p.join(DataDirectory.current.path, 'bin');
    final cacheKey = (effectivePath, binDir);

    final cached = _resolutions[cacheKey];
    final Future<({String? bin, String? executable, bool transientFailure})>
    pending;
    if (cached != null) {
      pending = cached;
    } else {
      if (_resolutions.length >= _maxCacheEntries) _resolutions.clear();
      final envSnapshot = Map<String, String>.of(environment);
      late final Future<
        ({String? bin, String? executable, bool transientFailure})
      >
      task;
      task = _resolve(envSnapshot, binDir)
          .then((value) {
            if (value.transientFailure &&
                identical(_resolutions[cacheKey], task)) {
              _resolutions.remove(cacheKey);
            }
            return value;
          })
          .catchError((Object error) {
            if (identical(_resolutions[cacheKey], task)) {
              _resolutions.remove(cacheKey);
            }
            // Searched without, as before.
            debugPrint('No ripgrep for the core: $error');
            return (bin: null, executable: null, transientFailure: true);
          });
      _resolutions[cacheKey] = pending = task;
    }

    final resolved = await pending;
    final bin = resolved.bin;
    final executable = resolved.executable;
    if (bin == null || executable == null) return;
    environment[FileIndex.multicallVariable] = executable;
    final currentPath = environment[key];
    final sep = Platform.isWindows ? ';' : ':';
    if (currentPath == null || currentPath.isEmpty) {
      environment[key] = bin;
    } else if (currentPath != bin && !currentPath.startsWith('$bin$sep')) {
      environment[key] = '$bin$sep$currentPath';
    }
  }

  static String _pathKeyOf(Map<String, String> environment) =>
      Platform.isWindows
      ? environment.keys.firstWhere(
          (name) => name.toUpperCase() == 'PATH',
          orElse: () => 'PATH',
        )
      : 'PATH';

  static Future<({String? bin, String? executable, bool transientFailure})>
  _resolve(Map<String, String> envSnapshot, String binDir) async {
    final existing = await Isolate.run(
      () => FileIndex(envSnapshot).which('rg', scripts: false),
    );
    if (existing != null) {
      return (bin: null, executable: null, transientFailure: false);
    }
    final executable = locateExecutableForTesting != null
        ? await locateExecutableForTesting!()
        : (await LocalClaude.locate(install: false)).executable;
    if (executable == null || executable.isEmpty) {
      return (bin: null, executable: null, transientFailure: false);
    }
    final probe = await _isRipgrep(executable);
    if (!probe.isRipgrep) {
      return (
        bin: null,
        executable: null,
        transientFailure: probe.transientFailure,
      );
    }
    final bin = await _ensureShims(binDir, executable);
    return (bin: bin, executable: executable, transientFailure: false);
  }

  static Future<({bool isRipgrep, bool transientFailure})> _isRipgrep(
    String executable,
  ) {
    if (isRipgrepForTesting case final override?) {
      return override(executable)
          .then((ok) => (isRipgrep: ok, transientFailure: false));
    }
    final cached = _ripgrepChecks[executable];
    if (cached != null) return cached;
    if (_ripgrepChecks.length >= _maxCacheEntries) _ripgrepChecks.clear();
    late final Future<({bool isRipgrep, bool transientFailure})> pending;
    pending =
        (probeRipgrepForTesting != null
                ? probeRipgrepForTesting!(executable)
                : _probeRipgrep(executable))
            .then((result) {
              if (result.transientFailure &&
                  identical(_ripgrepChecks[executable], pending)) {
                _ripgrepChecks.remove(executable);
              }
              return result;
            })
            .catchError((Object _) {
              if (identical(_ripgrepChecks[executable], pending)) {
                _ripgrepChecks.remove(executable);
              }
              return (isRipgrep: false, transientFailure: true);
            });
    return _ripgrepChecks[executable] = pending;
  }

  static Future<({bool isRipgrep, bool transientFailure})> _probeRipgrep(
    String executable,
  ) async {
    try {
      // A native build: not a script, nor npm's, that has no ripgrep in it
      // and would be run as Claude Code.
      if (!await _native(executable)) {
        return (isRipgrep: false, transientFailure: false);
      }
      final result = await runCommandOnProcessIsolate(
        executable,
        const ['--version'],
        environment: const {'ARGV0': 'rg'},
        timeout: const Duration(seconds: 10),
      );
      return (
        isRipgrep:
            result.exitCode == 0 && '${result.stdout}'.startsWith('ripgrep'),
        transientFailure: false,
      );
    } on TimeoutException {
      return (isRipgrep: false, transientFailure: true);
    } on Object {
      return (isRipgrep: false, transientFailure: true);
    }
  }

  /// Whether [path] starts as a program built for a machine does: ELF,
  /// Mach-O, or Windows' MZ.
  static Future<bool> _native(String path) async {
    final file = await File(path).open();
    try {
      final head = await file.read(4);
      if (head.length < 4) return false;
      final magic =
          (head[0] << 24) | (head[1] << 16) | (head[2] << 8) | head[3];
      return magic == 0x7f454c46 ||
          const {
            0xcffaedfe,
            0xcefaedfe,
            0xfeedfacf,
            0xcafebabe,
          }.contains(magic) ||
          (head[0] == 0x4d && head[1] == 0x5a);
    } finally {
      await file.close();
    }
  }

  static Future<String> _ensureShims(
    String dir,
    String executable, {
    bool? windows,
  }) async {
    final isWindows = windows ?? Platform.isWindows;
    final key = (dir, executable, isWindows);
    if (_verifiedShims.contains(key)) return dir;
    final written = await writeShims(dir, executable, windows: isWindows);
    if (_verifiedShims.length >= _maxCacheEntries) _verifiedShims.clear();
    _verifiedShims.add(key);
    return written;
  }

  /// `rg` in [dir], running [executable] as ripgrep: a POSIX shell's, and
  /// on Windows cmd.exe's too. Written only where not already so. Returns
  /// [dir].
  @visibleForTesting
  static Future<String> writeShims(
    String dir,
    String executable, {
    bool? windows,
  }) async {
    windows ??= Platform.isWindows;
    await Directory(dir).create(recursive: true);
    final quoted = "'${executable.replaceAll("'", r"'\''")}'";
    final shims = {
      'rg': '#!/bin/sh\nARGV0=rg exec $quoted "\$@"\n',
      if (windows)
        'rg.cmd':
            '@echo off\r\nsetlocal\r\nset "ARGV0=rg"\r\n"$executable" %*\r\n',
    };
    for (final MapEntry(key: name, value: text) in shims.entries) {
      final file = File(p.join(dir, name));
      if (await file.exists() && await file.readAsString() == text) continue;
      await file.writeAsString(text, flush: true);
      if (!windows) {
        await runCommandOnProcessIsolate(
          Platform.isMacOS ? '/bin/chmod' : 'chmod',
          ['755', file.path],
        );
      }
    }
    return dir;
  }
}
