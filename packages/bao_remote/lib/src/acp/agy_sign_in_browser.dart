import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Log prefix emitted by `antigravity acp` (`hubOnboarding`) right before it
/// opens the local onboarding page in the user's browser.
const _onboardingLogPrefix = 'Opening browser for Google sign-in: ';

const _origPathVar = 'BAOCODE_AGY_ORIG_PATH';

/// Minimum Antigravity CLI version whose embedded Hub frontend defaults to
/// `/connect-websocket` without falling back to HTTP on `http://` (which the
/// local `ACPOnboardingHost` server does not register).
const _firstAffectedVersion = (1, 5, 32);

final _semverPrefix = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)');

bool _isLoopbackHost(String host) {
  var normalized = host.trim().toLowerCase();
  if (normalized.startsWith('[') && normalized.endsWith(']')) {
    normalized = normalized.substring(1, normalized.length - 1);
  }
  return normalized == '127.0.0.1' ||
      normalized == 'localhost' ||
      normalized == '::1';
}

/// Returns [raw] with `useWebSocket=false` appended when it is a local
/// Antigravity ACP onboarding URL (`http://<loopback>:<port>/onboarding?...`
/// with `acpOnboarding=1`) that does not already specify `useWebSocket`.
///
/// Returns `null` when [raw] is not an affected onboarding URL or already sets
/// `useWebSocket`. Preserves all existing query encoding verbatim and inserts
/// the parameter before any `#fragment`.
String? patchAgyOnboardingUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      uri.scheme != 'http' ||
      !uri.hasPort ||
      uri.port <= 0 ||
      !_isLoopbackHost(uri.host) ||
      uri.path != '/onboarding') {
    return null;
  }
  final params = uri.queryParameters;
  if (params['acpOnboarding'] != '1' || params.containsKey('useWebSocket')) {
    return null;
  }
  final hashIndex = trimmed.indexOf('#');
  if (hashIndex < 0) return '$trimmed&useWebSocket=false';
  return '${trimmed.substring(0, hashIndex)}'
      '&useWebSocket=false'
      '${trimmed.substring(hashIndex)}';
}

/// Extracts and patches the onboarding URL from one `antigravity acp` log line,
/// returning `null` if the line is not an affected browser-open log entry.
String? extractAgyOnboardingLogUrl(String line) {
  final idx = line.indexOf(_onboardingLogPrefix);
  if (idx < 0) return null;
  final rest = line.substring(idx + _onboardingLogPrefix.length).trimLeft();
  if (rest.isEmpty) return null;
  final token = rest.split(RegExp(r'\s+')).first;
  return patchAgyOnboardingUrl(token);
}

/// Whether [version] is at or above `1.5.32` (the release that dropped the
/// HTTP fallback in the embedded onboarding Hub frontend). Unknown or missing
/// versions return `true` so callers remain protected until proven otherwise.
bool isAgyWebSocketOnboardingRegression(String? version) {
  final trimmed = version?.trim() ?? '';
  if (trimmed.isEmpty) return true;
  final match = _semverPrefix.firstMatch(trimmed);
  if (match == null) return true;
  final major = int.parse(match.group(1)!);
  final minor = int.parse(match.group(2)!);
  final patch = int.parse(match.group(3)!);
  final (minMajor, minMinor, minPatch) = _firstAffectedVersion;
  if (major != minMajor) return major > minMajor;
  if (minor != minMinor) return minor > minMinor;
  return patch >= minPatch;
}

/// Probes the local `ACPOnboardingHost` behind [onboardingUrl] to confirm that
/// `/connect-websocket` is unregistered and falls through to the SPA HTML page
/// (`200 text/html`), bypassing any configured HTTP proxy.
Future<bool> isAgyOnboardingWebSocketMissing(
  Uri onboardingUrl, {
  HttpClient Function()? clientFactory,
  Duration timeout = const Duration(seconds: 2),
}) async {
  final client = (clientFactory ?? HttpClient.new)();
  client.findProxy = (_) => 'DIRECT';
  client.connectionTimeout = timeout;
  try {
    final target = Uri(
      scheme: onboardingUrl.scheme,
      host: onboardingUrl.host,
      port: onboardingUrl.port,
      path: '/connect-websocket',
    );
    final request = await client.getUrl(target).timeout(timeout);
    request.headers.set(HttpHeaders.connectionHeader, 'Upgrade');
    request.headers.set(HttpHeaders.upgradeHeader, 'websocket');
    final response = await request.close().timeout(timeout);
    final mime = response.headers.contentType?.mimeType.toLowerCase();
    final isHtmlFallback =
        response.statusCode == HttpStatus.ok && mime == 'text/html';
    await response.drain<void>().timeout(timeout);
    return isHtmlFallback;
  } on Object {
    return false;
  } finally {
    client.close(force: true);
  }
}

/// Temporary `PATH` shim (`open` on macOS, `xdg-open` on Linux) scoped to a
/// single `antigravity acp` sign-in process.
///
/// Antigravity 1.5.32 launches `http://127.0.0.1:<port>/onboarding?login=true&acpOnboarding=1`
/// directly via `os/exec.Command("open" | "xdg-open", url)`, and its embedded
/// Hub frontend tries `/connect-websocket` which the local onboarding server
/// does not serve. This shim intercepts that single onboarding URL, appends
/// `&useWebSocket=false`, restores the original `PATH`, and delegates every
/// other invocation (including Google OAuth redirects) untouched.
class AgySignInBrowserShim {
  AgySignInBrowserShim._(this.directory, this.environment);

  final Directory directory;

  /// Process environment with [directory] prepended to `PATH` and the original
  /// `PATH` stashed in `BAOCODE_AGY_ORIG_PATH`.
  final Map<String, String> environment;

  static Future<AgySignInBrowserShim?> prepare(
    Map<String, String> baseEnvironment, {
    Directory? parent,
    String? launcher,
  }) async {
    final name =
        launcher ??
        (Platform.isMacOS
            ? 'open'
            : Platform.isLinux
            ? 'xdg-open'
            : null);
    if (name == null) return null;

    final Directory dir;
    try {
      dir = await (parent ?? Directory.systemTemp).createTemp(
        'baocode-agy-open-',
      );
    } on FileSystemException {
      return null;
    }

    try {
      final script = File(p.join(dir.path, name));
      await script.writeAsString(_posixShimScript(name));
      final chmod = await Process.run('chmod', ['700', script.path]);
      if (chmod.exitCode != 0) {
        await _deleteQuietly(dir);
        return null;
      }
      final origPath = baseEnvironment['PATH'] ?? '';
      final nextEnv = <String, String>{
        ...baseEnvironment,
        'PATH': origPath.isEmpty ? dir.path : '${dir.path}:$origPath',
        _origPathVar: origPath,
      };
      return AgySignInBrowserShim._(dir, nextEnv);
    } on Object {
      await _deleteQuietly(dir);
      return null;
    }
  }

  Future<void> dispose() => _deleteQuietly(directory);

  static String _posixShimScript(String launcher) =>
      '''#!/bin/sh
if [ -n "\${$_origPathVar+x}" ]; then
  export PATH="\$$_origPathVar"
  unset $_origPathVar
fi
if [ -z "\$PATH" ]; then
  export PATH='/usr/bin:/bin'
fi
if [ "\$#" -eq 1 ]; then
  q="\${1%%#*}"
  case "\$q" in
    http://*)
      rest="\${q#http://}"
      hp="\${rest%%/*}"
      pathq="/\${rest#*/}"
      case "\$hp" in
        127.0.0.1:*|localhost:*|'[::1]:'*)
          port="\${hp##*:}"
          case "\$port" in
            ''|0|*[!0-9]*) ;;
            *)
              case "\$pathq" in
                '/onboarding?'*)
                  case "\$pathq" in
                    *'?'useWebSocket=*|*'&'useWebSocket=*) ;;
                    *'?'acpOnboarding=1|*'&'acpOnboarding=1|*'?'acpOnboarding=1'&'*|*'&'acpOnboarding=1'&'*)
                      case "\$1" in
                        *'#'*) set -- "\$q&useWebSocket=false#\${1#*#}" ;;
                        *) set -- "\$1&useWebSocket=false" ;;
                      esac
                      ;;
                  esac
                  ;;
              esac
              ;;
          esac
          ;;
      esac
      ;;
  esac
fi
exec $launcher "\$@"
''';
}

/// Watches an `antigravity acp --log-file` log and opens the patched
/// `useWebSocket=false` onboarding URL via [onUrl] when the local server lacks
/// `/connect-websocket`.
///
/// Used on Windows instead of a `PATH` shim: Go's `syscall.EscapeArg` does not
/// quote `&` on Windows, so a `rundll32.cmd` shim splits query strings in
/// `cmd.exe`, and placing an unsigned `rundll32.exe` outside `System32` trips
/// endpoint security. Waiting briefly before calling [onUrl] keeps the working
/// tab in the foreground after `antigravity`'s own `rundll32` call.
class AgyOnboardingLogWatcher {
  AgyOnboardingLogWatcher._({
    required this.directory,
    required this.logFile,
    required this._onUrl,
    required this._isWebSocketMissing,
    required Duration pollInterval,
    required this._openDelay,
  }) {
    _timer = Timer.periodic(pollInterval, (_) => unawaited(_poll()));
  }

  final Directory directory;
  final File logFile;
  final Future<void> Function(String url) _onUrl;
  final Future<bool> Function(Uri url) _isWebSocketMissing;
  final Duration _openDelay;

  final Set<String> _seen = {};
  late final Timer _timer;
  int _offset = 0;
  bool _polling = false;
  bool _closed = false;

  /// Extra CLI arguments to pass to `antigravity acp`.
  List<String> get arguments => ['--log-file', logFile.path];

  static Future<AgyOnboardingLogWatcher?> start({
    required Future<void> Function(String url) onUrl,
    Future<bool> Function(Uri url)? isWebSocketMissing,
    Duration pollInterval = const Duration(milliseconds: 50),
    Duration openDelay = const Duration(milliseconds: 250),
    Directory? parent,
  }) async {
    final Directory dir;
    try {
      dir = await (parent ?? Directory.systemTemp).createTemp(
        'baocode-agy-signin-',
      );
    } on FileSystemException {
      return null;
    }
    return AgyOnboardingLogWatcher._(
      directory: dir,
      logFile: File(p.join(dir.path, 'acp.log')),
      onUrl: onUrl,
      isWebSocketMissing: isWebSocketMissing ?? isAgyOnboardingWebSocketMissing,
      pollInterval: pollInterval,
      openDelay: openDelay,
    );
  }

  Future<void> _poll() async {
    if (_closed || _polling) return;
    _polling = true;
    try {
      if (!logFile.existsSync()) return;
      final bytes = await logFile.readAsBytes();
      if (_closed || bytes.length <= _offset) return;
      final lastNewline = bytes.lastIndexOf(0x0A);
      if (lastNewline < _offset) return;
      final chunk = const Utf8Decoder(allowMalformed: true)
          .convert(bytes, _offset, lastNewline + 1);
      _offset = lastNewline + 1;
      for (final line in const LineSplitter().convert(chunk)) {
        final patched = extractAgyOnboardingLogUrl(line);
        if (patched != null && _seen.add(patched)) {
          unawaited(_handleUrl(patched));
        }
      }
    } on FileSystemException {
      // File may be concurrently created, rotated, or removed on shutdown.
    } finally {
      _polling = false;
    }
  }

  Future<void> _handleUrl(String patchedUrl) async {
    final uri = Uri.tryParse(patchedUrl);
    if (uri == null || _closed) return;
    final missing = await _isWebSocketMissing(uri);
    if (!missing || _closed) return;
    if (_openDelay > Duration.zero) {
      await Future<void>.delayed(_openDelay);
      if (_closed) return;
    }
    try {
      await _onUrl(patchedUrl);
    } on Object {
      // Best-effort: leave the authenticate session alive.
    }
  }

  Future<void> dispose() async {
    _closed = true;
    _timer.cancel();
    await _deleteQuietly(directory);
  }
}

Future<void> _deleteQuietly(Directory dir) async {
  try {
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
  } on FileSystemException {
    // Best-effort cleanup; Windows may briefly retain the log handle on exit.
  }
}
