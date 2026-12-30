import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_remote/local.dart'
    show
        IsolateProcess,
        isolateProcessJobTerminator,
        runCommandOnProcessIsolate,
        stopProcessTree,
        trackManagedChildProcess;
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart';
import 'secret_store.dart';
import 'windows_dpapi.dart';

/// The system's keychain: the login keychain on macOS, the user's DPAPI
/// on Windows, the Secret Service on Linux; a file only the user reads
/// where it cannot be used (a system stripped of it, a keychain that will
/// not open).
SecretStore systemSecretStore() {
  final directory = p.join(DataDirectory.current.path, 'secrets');
  final file = FileSecretStore(directory);
  final SecretStore system;
  if (Platform.isMacOS) {
    system = KeychainSecretStore();
  } else if (Platform.isWindows) {
    system = DpapiSecretStore(directory);
  } else {
    system = SecretServiceStore();
  }
  return FallbackSecretStore(system, fallback: file);
}

/// [primary], and [fallback] for what it fails to keep: a key goes to the
/// fallback only when the primary will not take it, and leaves it when
/// the primary next does.
class FallbackSecretStore implements SecretStore {
  FallbackSecretStore(this.primary, {required this.fallback});

  final SecretStore primary;
  final SecretStore fallback;

  @override
  Future<String?> read(String id) async {
    Object? failure;
    try {
      final value = await primary.read(id);
      if (value != null) return value;
    } catch (error) {
      // Missing altogether too: `security` not there (ProcessException),
      // crypt32.dll not there (ArgumentError).
      failure = error;
    }
    final value = await fallback.read(id);
    if (value == null && failure != null) throw _wrapped('read', failure);
    return value;
  }

  @override
  Future<void> write(String id, String value) async {
    try {
      await primary.write(id, value);
    } catch (error) {
      debugPrint('Key of $id kept in fallback file: $error');
      await fallback.write(id, value);
      return;
    }
    await fallback.delete(id);
  }

  @override
  Future<void> delete(String id) async {
    try {
      await primary.delete(id);
    } catch (_) {}
    await fallback.delete(id);
  }

  static SecretStoreException _wrapped(String what, Object error) =>
      error is SecretStoreException
      ? error
      : SecretStoreException('The key could not be $what: $error');
}

/// Runs [executable] with [arguments], [input] on its stdin.
typedef SecretCommand = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  String? input,
});

Future<ProcessResult> _run(
  String executable,
  List<String> arguments, {
  String? input,
}) async {
  final process = await IsolateProcess.start(executable, arguments);
  if (process is! IsolateProcess) {
    trackManagedChildProcess(process.pid);
  }
  // Leniently: what goes to stderr is not always UTF-8 (PowerShell's
  // progress, in the system's code page on a Chinese Windows).
  const decoder = Utf8Decoder(allowMalformed: true);
  final stdout = process.stdout.transform(decoder).join();
  final stderr = process.stderr.transform(decoder).join();
  if (input != null) process.stdin.add(utf8.encode(input));
  await process.stdin.close();
  final code = await process.exitCode.timeout(
    const Duration(seconds: 30),
    onTimeout: () {
      unawaited(
        stopProcessTree(
          process.pid,
          exited: process.exitCode.then<void>((_) {}),
          force: true,
          terminateJob: isolateProcessJobTerminator(process),
        ),
      );
      return -1;
    },
  );
  return ProcessResult(process.pid, code, await stdout, await stderr);
}

/// The macOS login keychain, through `security`: generic passwords of
/// the service `BaoCode`, by account. The secret goes on its stdin (in
/// hex), never in a command line.
class KeychainSecretStore implements SecretStore {
  KeychainSecretStore({@visibleForTesting SecretCommand? run})
    : _command = run ?? _run;

  final SecretCommand _command;

  static const service = 'BaoCode';

  /// `security`'s "not found".
  static const _notFound = 44;

  /// The keychain new items go in, named in every command. Unnamed, `find`
  /// and the search of `add -U` go by the search list, which need not hold
  /// it (or stops at a keychain it cannot open): the keys read as none, and
  /// the add meets the item already there (-25299).
  late final Future<String?> _keychain =
      _command('/usr/bin/security', ['default-keychain', '-d', 'user']).then((
        result,
      ) {
        if (result.exitCode != 0) return null;
        final path = '${result.stdout}'.trim().replaceAll('"', '');
        return path.isEmpty ? null : path;
      }, onError: (_) => null);

  Future<ProcessResult> _find(String id, String? keychain) => _command(
    '/usr/bin/security',
    ['find-generic-password', '-s', service, '-a', id, '-w', ?keychain],
  );

  @override
  Future<String?> read(String id) async {
    final keychain = await _keychain;
    var result = await _find(id, keychain);
    if (keychain != null && result.exitCode != 0) {
      // Kept elsewhere in the search list, by an older version.
      final listed = await _find(id, null);
      if (listed.exitCode == 0 || result.exitCode == _notFound) result = listed;
    }
    if (result.exitCode == _notFound) return null;
    if (result.exitCode != 0) throw _failed('read', result);
    final value = '${result.stdout}'.replaceFirst(RegExp(r'\r?\n$'), '');
    return value.isEmpty ? null : value;
  }

  @override
  Future<void> write(String id, String value) async {
    final keychain = await _keychain;
    final hex = [
      for (final byte in utf8.encode(value))
        byte.toRadixString(16).padLeft(2, '0'),
    ].join();
    final target = keychain == null ? '' : ' ${_quote(keychain)}';
    // Interactive: the command, the secret in it, read from stdin.
    Future<ProcessResult> add() => _command(
      '/usr/bin/security',
      ['-i'],
      input:
          'add-generic-password -U -s $service -a ${_quote(id)} -X $hex$target\n',
    );
    bool failed(ProcessResult result) =>
        result.exitCode != 0 || '${result.stderr}'.contains('error');
    var result = await add();
    if (failed(result) && '${result.stderr}'.contains('-25299')) {
      // There and not found all the same: replaced.
      await _delete(id, keychain);
      result = await add();
    }
    if (failed(result)) throw _failed('kept', result);
  }

  Future<void> _delete(String id, String? keychain) async {
    final result = await _command('/usr/bin/security', [
      'delete-generic-password',
      '-s',
      service,
      '-a',
      id,
      ?keychain,
    ]);
    if (result.exitCode != 0 && result.exitCode != _notFound) {
      throw _failed('removed', result);
    }
  }

  @override
  Future<void> delete(String id) async {
    final keychain = await _keychain;
    await _delete(id, keychain);
    if (keychain == null) return;
    // A copy an older version left elsewhere; a search list that fails is
    // no reason the key was not removed.
    try {
      await _delete(id, null);
    } on SecretStoreException catch (_) {}
  }

  static String _quote(String text) => '"${text.replaceAll('"', '')}"';
}

/// The user's DPAPI on Windows, called in the process: each secret
/// encrypted for the user, in base64, in a file of [directory].
class DpapiSecretStore implements SecretStore {
  DpapiSecretStore(this.directory);

  final String directory;

  File _file(String id) => File(p.join(directory, '${_safe(id)}.dpapi'));

  @override
  Future<String?> read(String id) async {
    final file = _file(id);
    if (!file.existsSync()) return null;
    final Uint8List encrypted;
    try {
      encrypted = base64.decode((await file.readAsString()).trim());
    } on FormatException {
      throw SecretStoreException(
        'The key could not be read: ${file.path} is damaged',
      );
    }
    return utf8.decode(dpapiUnprotect(encrypted));
  }

  @override
  Future<void> write(String id, String value) async {
    final encrypted = dpapiProtect(utf8.encode(value));
    final file = _file(id);
    await file.parent.create(recursive: true);
    await file.writeAsString(base64.encode(encrypted), flush: true);
  }

  @override
  Future<void> delete(String id) async {
    final file = _file(id);
    if (file.existsSync()) await file.delete();
  }
}

/// The Secret Service (GNOME Keyring, KWallet), through `secret-tool`.
class SecretServiceStore implements SecretStore {
  SecretServiceStore({@visibleForTesting SecretCommand? run})
    : _command = run ?? _run;

  final SecretCommand _command;

  Future<bool>? _available;

  Future<bool> get _hasTool => _available ??= _command('which', [
    'secret-tool',
  ]).then((result) => result.exitCode == 0, onError: (_) => false);

  List<String> _attributes(String id) => ['service', 'baocode', 'account', id];

  @override
  Future<String?> read(String id) async {
    if (!await _hasTool) return null;
    final result = await _command('secret-tool', [
      'lookup',
      ..._attributes(id),
    ]);
    // Not found: exit 1 and nothing said.
    if (result.exitCode != 0) {
      if ('${result.stderr}'.trim().isEmpty) return null;
      throw _failed('read', result);
    }
    final value = '${result.stdout}';
    return value.isEmpty ? null : value;
  }

  @override
  Future<void> write(String id, String value) async {
    if (!await _hasTool) {
      throw const SecretStoreException(
        'The key could not be kept: secret-tool is not installed',
      );
    }
    final result = await _command('secret-tool', [
      'store',
      '--label=BaoCode: $id',
      ..._attributes(id),
    ], input: value);
    if (result.exitCode != 0) throw _failed('kept', result);
  }

  @override
  Future<void> delete(String id) async {
    if (!await _hasTool) return;
    await _command('secret-tool', ['clear', ..._attributes(id)]);
  }
}

/// Files only the user reads (0600, in a folder of 0700; on Windows, the
/// profile's own: the data folder is the user's alone): for where the
/// system keeps no secrets.
class FileSecretStore implements SecretStore {
  FileSecretStore(this.directory);

  final String directory;

  File _file(String id) => File(p.join(directory, _safe(id)));

  @override
  Future<String?> read(String id) async {
    final file = _file(id);
    if (!file.existsSync()) return null;
    final value = await file.readAsString();
    return value.isEmpty ? null : value;
  }

  @override
  Future<void> write(String id, String value) async {
    final folder = Directory(directory);
    // No chmod on Windows (nor a process at all: a policy may refuse one).
    final posix = !Platform.isWindows;
    if (!folder.existsSync()) {
      await folder.create(recursive: true);
      if (posix) await runCommandOnProcessIsolate('chmod', ['700', directory]);
    }
    final file = _file(id);
    // Made empty and closed to others before the secret goes in.
    await file.writeAsString('');
    if (posix) await runCommandOnProcessIsolate('chmod', ['600', file.path]);
    await file.writeAsString(value, flush: true);
  }

  @override
  Future<void> delete(String id) async {
    final file = _file(id);
    if (file.existsSync()) await file.delete();
  }
}

/// [id] as a file name.
String _safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

SecretStoreException _failed(String what, ProcessResult result) {
  final said = '${result.stderr}'.trim();
  return SecretStoreException(
    'The key could not be $what${said.isEmpty ? ' (exit ${result.exitCode})' : ': $said'}',
  );
}
