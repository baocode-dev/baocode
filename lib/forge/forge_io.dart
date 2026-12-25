import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import 'forge_address.dart';
import 'forge_api.dart';

/// [certificate]'s SHA-256, in hex: what the user confirms, and what is
/// kept.
String _fingerprint(X509Certificate certificate) =>
    sha256.convert(certificate.der).toString();

/// [ForgeHttp] with dart:io's client (through the app's proxy, as every
/// client is: see NetworkProxyOverrides).
class IoForgeHttp implements ForgeHttp, ForgeCertificateTrust {
  late final HttpClient _client = HttpClient()
    ..userAgent = 'BaoCode'
    ..connectionTimeout = const Duration(seconds: 15)
    ..badCertificateCallback = _isTrusted;

  /// The SHA-256 of the certificate trusted for each host: a self-signed
  /// one, or a private CA's, that the user confirmed.
  final Map<String, String> _trusted = {};

  @override
  void trustCertificate(String host, String sha256) =>
      _trusted[host.toLowerCase()] = sha256.toLowerCase();

  /// Whether [certificate] is the one trusted for [host], and only then:
  /// every other certificate is checked as usual.
  bool _isTrusted(X509Certificate certificate, String host, int port) =>
      _trusted[_authority(host, port)] == _fingerprint(certificate);

  static String _authority(String host, int port) {
    final name = host.toLowerCase();
    if (port == 443) return name;
    return '${name.contains(':') ? '[$name]' : name}:$port';
  }

  @override
  Future<ForgeResponse> send(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    Object? json,
    Map<String, String>? form,
    List<int>? bytes,
  }) async {
    try {
      final request = await _client.openUrl(method, url);
      headers.forEach(request.headers.set);
      if (form != null) {
        request.headers.contentType = ContentType(
          'application',
          'x-www-form-urlencoded',
          charset: 'utf-8',
        );
        request.write(Uri(queryParameters: form).query);
      } else if (json != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(json));
      } else if (bytes != null) {
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      // A picture uploaded may take its time.
      final response = await request.close().timeout(
        Duration(seconds: bytes == null ? 30 : 120),
      );
      final body = await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 30));
      return ForgeResponse(response.statusCode, body);
    } on HandshakeException catch (error) {
      throw await _certificateProblem(url) ?? ForgeException('$error');
    } on TlsException catch (error) {
      throw await _certificateProblem(url) ?? ForgeException('$error');
    } on TimeoutException {
      throw ForgeException('$url did not answer.');
    } on IOException catch (error) {
      throw ForgeException('$error');
    }
  }

  /// What [url]'s server presented when its certificate was refused: for
  /// the user to confirm. Null when nothing was captured (the connection
  /// failed for another reason).
  Future<ForgeException?> _certificateProblem(Uri url) async {
    if (!url.isScheme('https')) return null;
    X509Certificate? certificate;
    try {
      final socket = await SecureSocket.connect(
        url.host,
        url.port,
        onBadCertificate: (refused) {
          certificate = refused;
          return false;
        },
      ).timeout(const Duration(seconds: 10));
      socket.destroy();
    } on Object {
      // Refused, as asked; what it presented is in [certificate].
    }
    final found = certificate;
    if (found == null) return null;
    final host = forgeAuthority(url);
    final fingerprint = _fingerprint(found);
    return ForgeCertificateException(
      _trusted.containsKey(host)
          ? 'The certificate of $host has changed since it was trusted.'
          : 'The certificate of $host is not trusted.',
      host: host,
      sha256: fingerprint,
      subject: found.subject,
      issuer: found.issuer,
    );
  }
}

/// Maximum bytes read from a single Git config file to avoid reading
/// unexpected huge files.
const _maxGitConfigBytes = 2 * 1024 * 1024;

/// Maximum `[include]` nesting depth when parsing `.git/config`.
const _maxGitConfigIncludeDepth = 4;

/// Maximum parent directories climbed when searching for `.git`.
const _maxGitClimbDepth = 64;

/// The URLs of the Git remotes of the repository [folder] is in, `origin`
/// first; none for none (or no Git).
///
/// Reads `.git/config` directly via asynchronous Dart file I/O instead of
/// spawning `git`: on Windows, Dart's `Process.start`/`Process.run` calls
/// `CreateProcessW` synchronously on the calling isolate's thread (the UI
/// thread in Flutter), which can stall the UI for seconds on periodic scans.
Future<List<String>> gitRemoteUrls(String folder) async {
  if (folder.isEmpty) return const [];
  try {
    return await _readGitRemoteUrls(folder).timeout(const Duration(seconds: 5));
  } on Object {
    return const [];
  }
}

Future<List<String>> _readGitRemoteUrls(String folder) async {
  final gitDirs = await _findGitDirs(folder);
  if (gitDirs == null) return const [];
  final (:gitDir, :commonDir) = gitDirs;
  final configFiles = <String>[
    p.join(commonDir, 'config'),
    if (commonDir != gitDir) ...[
      p.join(gitDir, 'config'),
      p.join(gitDir, 'config.worktree'),
    ],
  ];
  final remotes = <(String, String)>[];
  final visited = <String>{};
  for (final configPath in configFiles) {
    await _collectRemotesFromConfig(configPath, remotes, visited, depth: 0);
  }
  if (remotes.isEmpty) return const [];
  return [
    for (final (name, url) in remotes)
      if (name == 'origin') url,
    for (final (name, url) in remotes)
      if (name != 'origin') url,
  ];
}

Future<({String gitDir, String commonDir})?> _findGitDirs(String folder) async {
  var current = folder;
  final initialType = await FileSystemEntity.type(current, followLinks: true);
  if (initialType == FileSystemEntityType.notFound) return null;
  if (initialType == FileSystemEntityType.file) {
    current = p.dirname(current);
  }

  for (var depth = 0; depth < _maxGitClimbDepth; depth++) {
    final dotGit = p.join(current, '.git');
    final type = await FileSystemEntity.type(dotGit, followLinks: true);
    if (type == FileSystemEntityType.directory) {
      return (gitDir: dotGit, commonDir: await _resolveCommonDir(dotGit));
    }
    if (type == FileSystemEntityType.file) {
      final resolved = await _readGitDirFile(dotGit, current);
      if (resolved != null) {
        return (gitDir: resolved, commonDir: await _resolveCommonDir(resolved));
      }
      return null;
    }
    if (depth == 0 && await _isBareGitDir(current)) {
      return (gitDir: current, commonDir: await _resolveCommonDir(current));
    }
    final parent = p.dirname(current);
    if (parent == current) break;
    current = parent;
  }
  return null;
}

Future<String?> _readGitDirFile(String dotGitFile, String baseDir) async {
  final text = await _readSmallTextFile(dotGitFile);
  if (text == null) return null;
  final firstLine = const LineSplitter().convert(text).firstOrNull?.trim();
  if (firstLine == null || !firstLine.toLowerCase().startsWith('gitdir:')) {
    return null;
  }
  final raw = firstLine.substring('gitdir:'.length).trim();
  if (raw.isEmpty) return null;
  return p.normalize(p.isAbsolute(raw) ? raw : p.join(baseDir, raw));
}

Future<String> _resolveCommonDir(String gitDir) async {
  final commonFile = p.join(gitDir, 'commondir');
  final text = await _readSmallTextFile(commonFile);
  if (text == null) return gitDir;
  final raw = const LineSplitter().convert(text).firstOrNull?.trim();
  if (raw == null || raw.isEmpty) return gitDir;
  return p.normalize(p.isAbsolute(raw) ? raw : p.join(gitDir, raw));
}

Future<bool> _isBareGitDir(String dir) async {
  final configType = await FileSystemEntity.type(
    p.join(dir, 'config'),
    followLinks: true,
  );
  if (configType != FileSystemEntityType.file) return false;
  final head = await _readSmallTextFile(p.join(dir, 'HEAD'));
  if (head == null) return false;
  final line = head.trim();
  return line.startsWith('ref:') || RegExp(r'^[0-9a-fA-F]{40,64}$').hasMatch(line);
}

Future<String?> _readSmallTextFile(String path) async {
  final file = File(path);
  try {
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file || stat.size > _maxGitConfigBytes) {
      return null;
    }
    final bytes = await file.readAsBytes();
    return const Utf8Decoder(allowMalformed: true).convert(bytes);
  } on Object {
    return null;
  }
}

Future<void> _collectRemotesFromConfig(
  String configPath,
  List<(String, String)> remotes,
  Set<String> visited, {
  required int depth,
}) async {
  if (depth > _maxGitConfigIncludeDepth) return;
  final normalized = p.normalize(configPath);
  if (!visited.add(normalized)) return;
  final content = await _readSmallTextFile(normalized);
  if (content == null) return;
  final parsed = parseGitConfigRemotes(content);
  remotes.addAll(parsed.remotes);
  final baseDir = p.dirname(normalized);
  for (final include in parsed.includes) {
    final resolved = _resolveIncludePath(include, baseDir);
    if (resolved != null) {
      await _collectRemotesFromConfig(
        resolved,
        remotes,
        visited,
        depth: depth + 1,
      );
    }
  }
}

String? _resolveIncludePath(String raw, String baseDir) {
  if (raw.isEmpty) return null;
  if (raw.startsWith('~/') || raw.startsWith(r'~\')) {
    final home = Platform.isWindows
        ? Platform.environment['USERPROFILE']
        : Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return p.normalize(p.join(home, raw.substring(2)));
  }
  return p.normalize(p.isAbsolute(raw) ? raw : p.join(baseDir, raw));
}

/// Parses `[remote "<name>"]` `url = ...` entries and `[include]` `path = ...`
/// directives from Git config [content].
@visibleForTesting
({List<(String, String)> remotes, List<String> includes}) parseGitConfigRemotes(
  String content,
) {
  final remotes = <(String, String)>[];
  final includes = <String>[];
  String? currentRemote;
  var inInclude = false;

  for (final line in _logicalGitConfigLines(content)) {
    var rest = line.trimLeft();
    if (rest.isEmpty || rest.startsWith('#') || rest.startsWith(';')) continue;

    if (rest.startsWith('[')) {
      final parsedHeader = _parseSectionHeader(rest);
      if (parsedHeader == null) {
        currentRemote = null;
        inInclude = false;
        continue;
      }
      final section = parsedHeader.section.toLowerCase();
      if (section == 'remote' &&
          parsedHeader.subsection != null &&
          parsedHeader.subsection!.isNotEmpty) {
        currentRemote = parsedHeader.subsection;
        inInclude = false;
      } else if (section == 'include' && parsedHeader.subsection == null) {
        currentRemote = null;
        inInclude = true;
      } else {
        currentRemote = null;
        inInclude = false;
      }
      rest = parsedHeader.remainder.trimLeft();
      if (rest.isEmpty || rest.startsWith('#') || rest.startsWith(';')) {
        continue;
      }
    }

    if (currentRemote == null && !inInclude) continue;
    final eq = rest.indexOf('=');
    if (eq < 0) continue;
    final key = rest.substring(0, eq).trim().toLowerCase();
    final value = _parseGitConfigValue(rest.substring(eq + 1));
    if (value == null || value.isEmpty) continue;
    if (currentRemote != null && key == 'url') {
      remotes.add((currentRemote, value));
    } else if (inInclude && key == 'path') {
      includes.add(value);
    }
  }

  return (remotes: remotes, includes: includes);
}

Iterable<String> _logicalGitConfigLines(String content) sync* {
  final physical = const LineSplitter().convert(content);
  final buffer = StringBuffer();
  var continuing = false;
  for (final raw in physical) {
    // Strip trailing unescaped backslash that continues the line.
    var trailingBackslashes = 0;
    for (var i = raw.length - 1; i >= 0 && raw.codeUnitAt(i) == 0x5c; i--) {
      trailingBackslashes++;
    }
    if (trailingBackslashes.isOdd) {
      buffer.write(raw.substring(0, raw.length - 1));
      continuing = true;
    } else if (continuing) {
      buffer.write(raw);
      yield buffer.toString();
      buffer.clear();
      continuing = false;
    } else {
      yield raw;
    }
  }
  if (continuing) yield buffer.toString();
}

({String section, String? subsection, String remainder})? _parseSectionHeader(
  String line,
) {
  // Starts with '['. Supports `[section]`, `[section "sub"]`, and legacy
  // `[section.sub]`.
  var i = 1;
  while (i < line.length && _isSpace(line.codeUnitAt(i))) {
    i++;
  }
  final nameStart = i;
  while (i < line.length) {
    final c = line.codeUnitAt(i);
    final valid =
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        (c >= 0x30 && c <= 0x39) ||
        c == 0x2d; // '-'
    if (!valid) break;
    i++;
  }
  if (i == nameStart) return null;
  final section = line.substring(nameStart, i);

  if (i < line.length && line.codeUnitAt(i) == 0x2e) {
    // Legacy `[section.subsection]` syntax.
    final close = line.indexOf(']', i + 1);
    if (close < 0) return null;
    final sub = line.substring(i + 1, close).trim();
    return (
      section: section,
      subsection: sub.isEmpty ? null : sub,
      remainder: line.substring(close + 1),
    );
  }

  while (i < line.length && _isSpace(line.codeUnitAt(i))) {
    i++;
  }
  if (i < line.length && line.codeUnitAt(i) == 0x5d) {
    // ']'
    return (
      section: section,
      subsection: null,
      remainder: line.substring(i + 1),
    );
  }
  if (i >= line.length || line.codeUnitAt(i) != 0x22) return null; // '"'
  i++;
  final sub = StringBuffer();
  var closedQuote = false;
  while (i < line.length) {
    final c = line.codeUnitAt(i);
    if (c == 0x5c && i + 1 < line.length) {
      sub.writeCharCode(line.codeUnitAt(i + 1));
      i += 2;
      continue;
    }
    if (c == 0x22) {
      closedQuote = true;
      i++;
      break;
    }
    sub.writeCharCode(c);
    i++;
  }
  if (!closedQuote) return null;
  while (i < line.length && _isSpace(line.codeUnitAt(i))) {
    i++;
  }
  if (i >= line.length || line.codeUnitAt(i) != 0x5d) return null;
  return (
    section: section,
    subsection: sub.toString(),
    remainder: line.substring(i + 1),
  );
}

String? _parseGitConfigValue(String raw) {
  final out = StringBuffer();
  final trailingSpaces = StringBuffer();
  var inQuotes = false;
  var started = false;
  for (var i = 0; i < raw.length; i++) {
    final c = raw.codeUnitAt(i);
    if (!inQuotes) {
      if (c == 0x23 || c == 0x3b) break; // '#' or ';'
      if (c == 0x22) {
        if (started && trailingSpaces.isNotEmpty) {
          out.write(trailingSpaces);
          trailingSpaces.clear();
        }
        inQuotes = true;
        started = true;
        continue;
      }
      if (_isSpace(c)) {
        if (started) trailingSpaces.writeCharCode(c);
        continue;
      }
      if (trailingSpaces.isNotEmpty) {
        out.write(trailingSpaces);
        trailingSpaces.clear();
      }
      started = true;
      if (c == 0x5c && i + 1 < raw.length) {
        out.write(_unescapeGitValueChar(raw.codeUnitAt(++i)));
      } else {
        out.writeCharCode(c);
      }
    } else {
      if (c == 0x22) {
        inQuotes = false;
        continue;
      }
      if (c == 0x5c && i + 1 < raw.length) {
        out.write(_unescapeGitValueChar(raw.codeUnitAt(++i)));
      } else {
        out.writeCharCode(c);
      }
    }
  }
  if (inQuotes) return null;
  return out.toString();
}

String _unescapeGitValueChar(int codeUnit) => switch (codeUnit) {
  0x6e => '\n', // n
  0x74 => '\t', // t
  0x62 => '\b', // b
  _ => String.fromCharCode(codeUnit),
};

bool _isSpace(int codeUnit) => codeUnit == 0x20 || codeUnit == 0x09;
