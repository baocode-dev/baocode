// Recognizes a web or mail link in selected conversation text.

const _maxLinkLength = 2048;

final _disallowedChars = RegExp(r'[\x00-\x1F\x7F\s<>"`\\]');
final _bareWww = RegExp(r'^www\.', caseSensitive: false);
final _hostLabel = RegExp(
  r'^(?:[a-zA-Z0-9]|%[0-9a-fA-F]{2})(?:[a-zA-Z0-9_-]|%[0-9a-fA-F]{2})*$',
);
final _hostPercentAscii = RegExp(r'%[0-7][0-9a-fA-F]');
final _bareWwwTld = RegExp(r'^(?:[a-zA-Z]{2,}|xn--[a-zA-Z0-9-]{2,})$');
final _mailtoPath = RegExp(r'^[^@\s/]+@[^@\s./]+(?:\.[^@\s./]+)+$');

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

  while (candidate.length >= 2 && _isMatchingWrapper(candidate)) {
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

bool _isMatchingWrapper(String value) {
  final first = value.codeUnitAt(0);
  final last = value.codeUnitAt(value.length - 1);
  // Symmetric quotes: unwrap only when the same quote does not appear inside.
  if (first == last && (first == 0x22 || first == 0x27 || first == 0x60)) {
    return !value.substring(1, value.length - 1).contains(value[0]);
  }
  // Asymmetric brackets: unwrap only when the opener matches the final closer.
  final isBracket =
      (first == 0x3C && last == 0x3E) || // <...>
      (first == 0x28 && last == 0x29) || // (...)
      (first == 0x5B && last == 0x5D); // [...]
  if (!isBracket) return false;
  var depth = 0;
  for (var i = 0; i < value.length; i++) {
    final unit = value.codeUnitAt(i);
    if (unit == first) {
      depth++;
    } else if (unit == last) {
      depth--;
      if (depth == 0 && i < value.length - 1) return false;
      if (depth < 0) return false;
    }
  }
  return depth == 0;
}

bool _isValidWebUri(Uri uri, {required bool bareWww}) {
  if (!uri.hasAuthority) return false;
  final host = uri.host;
  if (host.isEmpty) return false;
  // Reject percent-encoded ASCII (such as %20 or control bytes) in hosts.
  if (_hostPercentAscii.hasMatch(host)) return false;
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
    if (uri.userInfo.isNotEmpty) return false;
    if (!host.toLowerCase().startsWith('www.')) return false;
    return labels.length >= 3 && _bareWwwTld.hasMatch(labels.last);
  }
  return true;
}

bool _isValidMailtoUri(Uri uri) {
  if (uri.hasAuthority) return false;
  final path = uri.path;
  if (path.isEmpty ||
      path.contains('/') ||
      path.contains('..') ||
      !_mailtoPath.hasMatch(path)) {
    return false;
  }
  final domain = path.substring(path.indexOf('@') + 1);
  if (_hostPercentAscii.hasMatch(domain)) return false;
  for (final label in domain.split('.')) {
    if (label.isEmpty || label.endsWith('-')) return false;
  }
  return true;
}
