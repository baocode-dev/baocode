// Recognizes a web or mail link in selected conversation text.

const _maxLinkLength = 2048;

final _disallowedChars = RegExp(r'[\s<>"`\\]');
final _bareWww = RegExp(r'^www\.', caseSensitive: false);
final _hostLabel = RegExp(
  r'^(?:[a-zA-Z0-9]|%[0-9a-fA-F]{2})(?:[a-zA-Z0-9_-]|%[0-9a-fA-F]{2})*$',
);
final _bareWwwTld = RegExp(r'^(?:[a-zA-Z]{2,}|xn--[a-zA-Z0-9-]{2,})$');
final _mailtoPath = RegExp(r'^[^@\s]+@[^@\s.]+\.[^@\s]+$');

/// Parses [text] selected in a conversation as an external web or mail link,
/// or returns `null` when it is not a single valid link.
///
/// Only `http`, `https` (including bare `www.` addresses) and `mailto` links
/// are accepted: local schemes like `file:` could launch files or apps from
/// untrusted text.
Uri? parseSelectedLink(String? text) {
  if (text == null) return null;
  var candidate = text.trim();
  if (candidate.isEmpty || candidate.length > _maxLinkLength) return null;

  while (candidate.length >= 2) {
    final first = candidate.codeUnitAt(0);
    final last = candidate.codeUnitAt(candidate.length - 1);
    final paired =
        (first == 0x22 && last == 0x22) || // "..."
        (first == 0x27 && last == 0x27) || // '...'
        (first == 0x60 && last == 0x60) || // `...`
        (first == 0x3C && last == 0x3E) || // <...>
        (first == 0x28 && last == 0x29) || // (...)
        (first == 0x5B && last == 0x5D); // [...]
    if (!paired) break;
    candidate = candidate.substring(1, candidate.length - 1).trim();
  }
  if (candidate.isEmpty || _disallowedChars.hasMatch(candidate)) return null;

  final bareWww = _bareWww.hasMatch(candidate);
  final raw = bareWww ? 'https://$candidate' : candidate;
  final uri = Uri.tryParse(raw);
  if (uri == null) return null;

  return switch (uri.scheme.toLowerCase()) {
    'http' || 'https' => _isValidWebUri(uri, bareWww: bareWww) ? uri : null,
    'mailto' => _isValidMailtoUri(uri) ? uri : null,
    _ => null,
  };
}

bool _isValidWebUri(Uri uri, {required bool bareWww}) {
  if (!uri.hasAuthority) return false;
  final host = uri.host;
  if (host.isEmpty) return false;
  // Bracketed IPv6 literals are already validated by [Uri.tryParse].
  if (host.contains(':')) return !bareWww;
  if (host.startsWith('.') || host.endsWith('.') || host.contains('..')) {
    return false;
  }
  final labels = host.split('.');
  for (final label in labels) {
    if (label.isEmpty || label.endsWith('-') || !_hostLabel.hasMatch(label)) {
      return false;
    }
  }
  if (bareWww) {
    return labels.length >= 3 && _bareWwwTld.hasMatch(labels.last);
  }
  return true;
}

bool _isValidMailtoUri(Uri uri) {
  final path = uri.path;
  if (path.isEmpty || path.contains('..')) return false;
  return _mailtoPath.hasMatch(path);
}
