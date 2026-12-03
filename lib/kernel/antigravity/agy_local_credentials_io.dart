import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:bao_remote/acp.dart' show extractJwtEmail;
import 'package:bao_remote/local.dart' show AppPaths;
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

/// Snapshot of the local Antigravity OAuth credential identity.
typedef LocalAgyCredential = ({String fingerprint, String? email});

/// Parses an Antigravity OAuth token JSON payload (from Windows Credential
/// Manager `gemini:antigravity` or a POSIX `antigravity-oauth-token` file)
/// into a stable SHA-256 fingerprint of `(id_token_email, refresh_token)` and
/// the email when present.
///
/// Using `(email, refresh_token)` rather than the full blob means periodic
/// `access_token` refreshes for the same account keep the same fingerprint,
/// while switching accounts produces a new one.
@visibleForTesting
LocalAgyCredential parseAgyCredentialJson(List<int> bytes) {
  try {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is Map) {
      final rawEmail = (decoded['id_token_email'] as String? ?? '').trim();
      final email = rawEmail.isNotEmpty
          ? rawEmail
          : (extractJwtEmail(decoded['id_token']) ?? '');
      final token = decoded['token'];
      final refresh = token is Map
          ? (token['refresh_token'] as String? ?? '').trim()
          : '';
      if (email.isNotEmpty || refresh.isNotEmpty) {
        return (
          fingerprint: sha256
              .convert(utf8.encode('$email\n$refresh'))
              .toString(),
          email: email.isEmpty ? null : email,
        );
      }
    }
  } on Object {
    // Fall back to hashing raw bytes for non-JSON payloads.
  }
  return (fingerprint: sha256.convert(bytes).toString(), email: null);
}

final _keychainMdatPattern = RegExp(
  r'"mdat"<timedate>=(?:0x[0-9A-Fa-f]+\s+)?"([^"]+)"',
);

/// Extracts the `mdat` (modification timestamp) attribute from
/// `security find-generic-password` output (run without `-w`, so macOS never
/// prompts for Keychain access).
@visibleForTesting
String? parseMacOsKeychainMdat(String output) {
  final match = _keychainMdatPattern.firstMatch(output);
  final value = match?.group(1)?.replaceAll(r'\000', '').trim();
  return value == null || value.isEmpty ? null : value;
}

/// Probes the current local Antigravity credential identity without prompting
/// the user or spawning `antigravity`:
/// - **Windows**: reads Generic Credential `gemini:antigravity` via
///   `advapi32.dll` `CredReadW` (in-process, zero prompts).
/// - **macOS**: reads the newer file token in `~/.gemini` or [geminiDir] when
///   present; otherwise checks Keychain item metadata (`mdat`) via
///   `security find-generic-password` without `-w` (zero prompts).
/// - **Linux**: reads the newer file token in [geminiDir] or `~/.gemini`.
Future<LocalAgyCredential?> probeLocalAgyCredential({
  required Map<String, String> environment,
  required String geminiDir,
}) async {
  if (Platform.isWindows) {
    return readWindowsAgyCredential();
  }
  final fileCred = readFileAgyCredential(
    environment: environment,
    geminiDir: geminiDir,
  );
  if (fileCred != null) return fileCred;
  if (Platform.isMacOS) {
    return readMacOsKeychainAgyMetadata();
  }
  return null;
}

const _primaryTokenRelative = 'antigravity-cli/antigravity-oauth-token';

/// Reads the newest non-empty `antigravity-oauth-token` file between
/// [geminiDir] and `<HOME>/.gemini`.
@visibleForTesting
LocalAgyCredential? readFileAgyCredential({
  required Map<String, String> environment,
  required String geminiDir,
}) {
  final userHome = AppPaths.home(environment).trim();
  final candidates = <File>[
    if (geminiDir.trim().isNotEmpty)
      File(p.joinAll([geminiDir, ..._primaryTokenRelative.split('/')])),
    if (userHome.isNotEmpty)
      File(
        p.joinAll([userHome, '.gemini', ..._primaryTokenRelative.split('/')]),
      ),
  ];

  File? newest;
  DateTime? newestModified;
  for (final file in candidates) {
    try {
      if (!file.existsSync()) continue;
      final stat = file.statSync();
      if (stat.size <= 0) continue;
      if (newest == null || stat.modified.isAfter(newestModified!)) {
        newest = file;
        newestModified = stat.modified;
      }
    } on Object {
      // Ignore transient filesystem errors.
    }
  }
  if (newest == null) return null;
  try {
    final bytes = newest.readAsBytesSync();
    if (bytes.isEmpty) return null;
    return parseAgyCredentialJson(bytes);
  } on Object {
    return null;
  }
}

/// Reads macOS Keychain metadata (`mdat`) for `gemini` / `antigravity` without
/// `-w`, avoiding any interactive Keychain prompt.
Future<LocalAgyCredential?> readMacOsKeychainAgyMetadata() async {
  try {
    final result = await Process.run('/usr/bin/security', const [
      'find-generic-password',
      '-s',
      'gemini',
      '-a',
      'antigravity',
    ]).timeout(const Duration(seconds: 2));
    if (result.exitCode != 0) return null;
    final mdat = parseMacOsKeychainMdat('${result.stdout}\n${result.stderr}');
    if (mdat == null) return null;
    return (fingerprint: 'keychain-mdat:$mdat', email: null);
  } on Object {
    return null;
  }
}

/// Reads the Antigravity OAuth credential (`gemini:antigravity`) from Windows
/// Credential Manager via `advapi32.dll` `CredReadW` without any prompt or
/// subprocess. Returns `null` on non-Windows or when absent.
@visibleForTesting
LocalAgyCredential? readWindowsAgyCredential({
  String target = 'gemini:antigravity',
}) {
  if (!Platform.isWindows) return null;
  final heap = _getProcessHeap();
  final targetPtr = _allocUtf16(heap, target);
  final outPtr = _heapAlloc(
    heap,
    _heapZeroMemory,
    sizeOf<Pointer<_CredentialW>>(),
  ).cast<Pointer<_CredentialW>>();
  if (targetPtr == nullptr || outPtr == nullptr) {
    if (targetPtr != nullptr) _heapFree(heap, 0, targetPtr.cast());
    if (outPtr != nullptr) _heapFree(heap, 0, outPtr.cast());
    return null;
  }
  try {
    final ok = _credReadW(targetPtr, _credTypeGeneric, 0, outPtr);
    if (ok == 0) return null;
    final credPtr = outPtr.value;
    if (credPtr == nullptr) return null;
    try {
      final cred = credPtr.ref;
      final size = cred.credentialBlobSize;
      final blobPtr = cred.credentialBlob;
      if (size <= 0 || blobPtr == nullptr) return null;
      final bytes = blobPtr.asTypedList(size).toList(growable: false);
      return parseAgyCredentialJson(bytes);
    } finally {
      _credFree(credPtr.cast());
    }
  } on Object {
    return null;
  } finally {
    _heapFree(heap, 0, targetPtr.cast());
    _heapFree(heap, 0, outPtr.cast());
  }
}

Pointer<Uint16> _allocUtf16(int heap, String value) {
  final units = value.codeUnits;
  final ptr = _heapAlloc(
    heap,
    _heapZeroMemory,
    (units.length + 1) * 2,
  ).cast<Uint16>();
  if (ptr == nullptr) return nullptr;
  for (var i = 0; i < units.length; i++) {
    ptr[i] = units[i];
  }
  ptr[units.length] = 0;
  return ptr;
}

const _credTypeGeneric = 1;
const _heapZeroMemory = 0x00000008;

final _advapi32 = DynamicLibrary.open('advapi32.dll');
final _kernel32 = DynamicLibrary.open('kernel32.dll');

final _credReadW = _advapi32
    .lookupFunction<
      Int32 Function(
        Pointer<Uint16>,
        Uint32,
        Uint32,
        Pointer<Pointer<_CredentialW>>,
      ),
      int Function(Pointer<Uint16>, int, int, Pointer<Pointer<_CredentialW>>)
    >('CredReadW');

final _credFree = _advapi32
    .lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
      'CredFree',
    );

final _getProcessHeap = _kernel32
    .lookupFunction<IntPtr Function(), int Function()>('GetProcessHeap');

final _heapAlloc = _kernel32
    .lookupFunction<
      Pointer<Void> Function(IntPtr, Uint32, IntPtr),
      Pointer<Void> Function(int, int, int)
    >('HeapAlloc');

final _heapFree = _kernel32
    .lookupFunction<
      Int32 Function(IntPtr, Uint32, Pointer<Void>),
      int Function(int, int, Pointer<Void>)
    >('HeapFree');

final class _FileTime extends Struct {
  @Uint32()
  external int dwLowDateTime;

  @Uint32()
  external int dwHighDateTime;
}

final class _CredentialW extends Struct {
  @Uint32()
  external int flags;

  @Uint32()
  external int type;

  external Pointer<Uint16> targetName;

  external Pointer<Uint16> comment;

  external _FileTime lastWritten;

  @Uint32()
  external int credentialBlobSize;

  external Pointer<Uint8> credentialBlob;

  @Uint32()
  external int persist;

  @Uint32()
  external int attributeCount;

  external Pointer<Void> attributes;

  external Pointer<Uint16> targetAlias;

  external Pointer<Uint16> userName;
}
