import 'package:path/path.dart' as p;

/// [path] as [paths] (this machine's when null) has it: on Windows, a drive
/// as Git Bash writes it (`/c/a.dart`, `/cygdrive/c/a.dart`) or as a URL's
/// path has it (`/C:/a.dart`, a code citation's) is `C:/a.dart`, not
/// `\c\a.dart` on whatever drive is the current one. An agent in Git Bash
/// names files so (issue #1145).
String nativePath(String path, [p.Context? paths]) {
  if ((paths ?? p.context).style != p.Style.windows) return path;
  final match = _posixDrive.firstMatch(path);
  if (match == null) return path;
  final rest = path.substring(match.end);
  return '${match[1]!.toUpperCase()}:${rest.isEmpty ? '/' : rest}';
}

/// Converts a `file://` (or `file:/`) URI string to a filesystem path without
/// letting unencoded `#` characters truncate the path as a URL fragment;
/// returns null when [value] does not use the `file:` scheme.
String? fileUriToPath(String value) {
  final scheme = _uriScheme.firstMatch(value);
  if (scheme == null || _windowsDrive.hasMatch(value)) return null;
  if (scheme[1]!.toLowerCase() != 'file') return null;
  var rest = value.substring(scheme.end);
  if (rest.startsWith('//')) {
    rest = rest.substring(2);
    if (rest.startsWith('/')) {
      // `file:///C:/a.dart`, `file:///Users/me/a.dart`
    } else if (rest.length >= 10 &&
        rest.substring(0, 10).toLowerCase() == 'localhost/') {
      rest = rest.substring(9);
    } else if (_windowsDrive.hasMatch(rest)) {
      // `file://C:/a.dart`
    } else if (rest.contains('/')) {
      // UNC share: `file://server/share/a.txt` -> `//server/share/a.txt`
      rest = '//$rest';
    } else {
      return null;
    }
  } else if (!rest.startsWith('/') && !_windowsDrive.hasMatch(rest)) {
    return null;
  }
  final decoded = _decodePercent(rest);
  final path = _slashedDrive.hasMatch(decoded) ? decoded.substring(1) : decoded;
  return path.isEmpty ? null : path;
}

/// Normalizes a local filesystem [path] (or `file://` URI) into [paths]'s
/// native spelling (this machine's when null) — e.g. `D:\#proj\sample.md` on
/// Windows — before handing it to the OS shell or copying it to the clipboard.
String normalizeLocalShellPath(String path, {p.Context? paths}) {
  if (path.isEmpty) return path;
  final context = paths ?? p.context;
  var raw = fileUriToPath(path) ?? path;
  if (context.style == p.Style.windows &&
      raw.startsWith('//') &&
      !raw.startsWith('///')) {
    // `package:path`'s Windows context recognizes `\\server\share`, not
    // `//server/share`, as a UNC root.
    raw = r'\\' + raw.substring(2).replaceAll('/', r'\');
  }
  final native = nativePath(raw, context);
  return context.normalize(native);
}

/// Normalizes [target] when it is a local path or `file://` URI, while
/// leaving non-file URLs (`https://`, `mailto:`, `baocode://`, …) unchanged.
String normalizeExternalTarget(String target, {p.Context? paths}) {
  if (target.isEmpty) return target;
  final scheme = _uriScheme.firstMatch(target);
  if (scheme != null && !_windowsDrive.hasMatch(target)) {
    if (scheme[1]!.toLowerCase() != 'file') return target;
  }
  return normalizeLocalShellPath(target, paths: paths);
}

String _decodePercent(String text) {
  if (!text.contains('%')) return text;
  try {
    return Uri.decodeComponent(text);
  } on ArgumentError {
    return text;
  } on FormatException {
    return text;
  }
}

final _posixDrive = RegExp(r'^(?:/cygdrive)?/([A-Za-z]):?(?=[/\\]|$)');
final _uriScheme = RegExp(r'^([A-Za-z][A-Za-z0-9+.-]*):');
final _windowsDrive = RegExp(r'^[A-Za-z]:([/\\]|$)');
final _slashedDrive = RegExp(r'^/[A-Za-z]:([/\\]|$)');
