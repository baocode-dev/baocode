import 'dart:convert';
import 'dart:typed_data';

/// Machine-readable reason a webhook URL or header was rejected.
enum WebhookUrlError {
  empty,
  invalidUrl,
  controlCharacters,
  unsupportedScheme,
  userInfoNotAllowed,
  httpsRequired,
  missingHost,
  loopbackBlocked,
  linkLocalOrMetadataBlocked,
  reservedOrMulticastBlocked,
  privateNetworkBlocked,
}

/// Raised when a webhook URL, resolved address, or header violates security
/// policy. Messages intentionally omit full URLs, query strings, and tokens.
class WebhookValidationException implements Exception {
  const WebhookValidationException(this.error, this.message);

  final WebhookUrlError error;
  final String message;

  @override
  String toString() => 'WebhookValidationException(${error.name}): $message';
}

/// Address classification used by SSRF validation.
enum WebhookIpClass {
  publicAddress,
  privateAddress,
  loopback,
  linkLocalOrMetadata,
  reservedOrMulticast,
}

/// Pure-Dart security guards for outbound webhook notifications:
/// URL scheme/host/IP/port validation, DNS result enforcement, header injection
/// protection, RFC 2047 ntfy title encoding, UTF-16-safe truncation, and
/// secret/log redaction.
abstract final class WebhookSecurity {
  static const int maxTitleLength = 80;
  static const int maxNtfyHeaderEncodedLength = 240;

  static final RegExp _controlCharPattern = RegExp(r'[\x00-\x1F\x7F]');
  static final RegExp _whitespacePattern = RegExp(r'\s+');
  static final RegExp _httpUrlPattern = RegExp(
    r'https?://[^\s<>"]+',
    caseSensitive: false,
  );
  static final RegExp _nonCanonicalIpv4Pattern = RegExp(
    r'^(?:0x[0-9a-f]+|\d+)(?:\.(?:0x[0-9a-f]+|\d+)){0,3}$',
    caseSensitive: false,
  );
  static final RegExp _canonicalIpv4Pattern = RegExp(
    r'^(?:0|[1-9]\d{0,2})\.(?:0|[1-9]\d{0,2})\.(?:0|[1-9]\d{0,2})\.(?:0|[1-9]\d{0,2})$',
  );
  static final RegExp _headerNamePattern = RegExp(
    r'^[!#$%&'
    "'"
    r'*+\-.^_`|~0-9A-Za-z]+$',
  );
  static final RegExp _printableAsciiPattern = RegExp(r'^[\x20-\x7E]*$');

  static final List<(RegExp, String)> _secretRedactions = [
    (
      RegExp(r'\bBearer\s+[A-Za-z0-9._~+/=-]+', caseSensitive: false),
      'Bearer [REDACTED]',
    ),
    (
      RegExp(r'\bBasic\s+[A-Za-z0-9+/=]{8,}', caseSensitive: false),
      'Basic [REDACTED]',
    ),
    // JWTs (header.payload.signature)
    (
      RegExp(r'\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}'),
      '[REDACTED]',
    ),
    (RegExp(r'\bgithub_pat_[A-Za-z0-9_]{8,}'), '[REDACTED]'),
    (RegExp(r'\bgh[pousr]_[A-Za-z0-9]{8,}'), '[REDACTED]'),
    (RegExp(r'\bsk-[A-Za-z0-9_-]{8,}'), '[REDACTED]'),
    (RegExp(r'\bAIza[A-Za-z0-9_-]{12,}'), '[REDACTED]'),
    (RegExp(r'\b(?:AKIA|ASIA)[0-9A-Z]{12,}'), '[REDACTED]'),
    (RegExp(r'\bxox[abprs]-[A-Za-z0-9-]{8,}'), '[REDACTED]'),
    (RegExp(r'\bglpat-[A-Za-z0-9_-]{8,}'), '[REDACTED]'),
    (RegExp(r'\bnpm_[A-Za-z0-9]{8,}'), '[REDACTED]'),
    // ntfy access tokens
    (RegExp(r'\btk_[A-Za-z0-9]{12,}'), '[REDACTED]'),
    // ServerChan SendKeys
    (RegExp(r'\bSCT[A-Za-z0-9]{8,}'), '[REDACTED]'),
  ];

  static const Set<String> _permanentBlockedHosts = {
    'localhost',
    'metadata.google.internal',
    'metadata.goog',
  };

  /// Returns only `scheme://host[:port]` for safe logging and error messages.
  static String safeOrigin(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    if (uri.hasPort) {
      final isDefault =
          (scheme == 'https' && uri.port == 443) ||
          (scheme == 'http' && uri.port == 80);
      if (!isDefault && uri.port >= 1 && uri.port <= 65535) {
        return '$scheme://$host:${uri.port}';
      }
    }
    return '$scheme://$host';
  }

  /// Maps an arbitrary thrown error to a fixed, non-sensitive category code.
  /// Never includes exception messages, URLs, paths, or credentials.
  static String safeErrorCategory(Object error) {
    if (error is WebhookValidationException) {
      return 'validation_error:${error.error.name}';
    }
    final typeName = error.runtimeType.toString();
    return switch (typeName) {
      'TimeoutException' => 'timeout',
      'HandshakeException' || 'TlsException' => 'tls_error',
      'SocketException' || 'OSError' => 'network_error',
      'HttpException' => 'http_error',
      'SecretStoreException' => 'secret_store_error',
      'FormatException' => 'format_error',
      _ => 'network_error',
    };
  }

  /// Validates a raw webhook endpoint URL statically before saving or sending.
  static Uri validateWebhookUri(
    String raw, {
    required bool allowPrivateNetwork,
  }) {
    if (_controlCharPattern.hasMatch(raw)) {
      throw const WebhookValidationException(
        WebhookUrlError.controlCharacters,
        'Webhook URL must not contain control characters.',
      );
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const WebhookValidationException(
        WebhookUrlError.empty,
        'Webhook URL is empty.',
      );
    }
    if (trimmed.contains(RegExp(r'\s'))) {
      throw const WebhookValidationException(
        WebhookUrlError.invalidUrl,
        'Webhook URL must not contain whitespace.',
      );
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) {
      throw const WebhookValidationException(
        WebhookUrlError.invalidUrl,
        'Webhook URL is not a valid URL.',
      );
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      throw const WebhookValidationException(
        WebhookUrlError.unsupportedScheme,
        'Only http:// and https:// webhook URLs are supported.',
      );
    }
    if (uri.userInfo.isNotEmpty ||
        (trimmed.contains('@') && _hasAuthorityAt(trimmed))) {
      throw const WebhookValidationException(
        WebhookUrlError.userInfoNotAllowed,
        'Webhook URL must not include embedded credentials.',
      );
    }
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) {
      throw const WebhookValidationException(
        WebhookUrlError.invalidUrl,
        'Webhook URL port must be between 1 and 65535.',
      );
    }
    if (uri.host.isEmpty) {
      throw const WebhookValidationException(
        WebhookUrlError.missingHost,
        'Webhook URL must include a host.',
      );
    }

    final host = _normalizeHost(uri.host);
    if (host.isEmpty) {
      throw const WebhookValidationException(
        WebhookUrlError.missingHost,
        'Webhook URL must include a host.',
      );
    }
    if (host.contains('%')) {
      throw const WebhookValidationException(
        WebhookUrlError.invalidUrl,
        'Webhook URL host must not contain an IPv6 zone identifier.',
      );
    }

    if (_isPermanentBlockedHostname(host)) {
      if (host == 'localhost' || host.endsWith('.localhost')) {
        throw const WebhookValidationException(
          WebhookUrlError.loopbackBlocked,
          'Loopback addresses are blocked for webhook delivery.',
        );
      }
      throw const WebhookValidationException(
        WebhookUrlError.linkLocalOrMetadataBlocked,
        'Cloud metadata hosts are blocked for webhook delivery.',
      );
    }

    if (!allowPrivateNetwork && _isPrivateHostname(host)) {
      throw const WebhookValidationException(
        WebhookUrlError.privateNetworkBlocked,
        'Private network hosts are blocked unless LAN access is enabled.',
      );
    }

    // Reject non-canonical numeric IPv4 forms (e.g. 2130706433, 0x7f000001,
    // 0177.0.0.1, 127.1) that could evade literal checks in some resolvers.
    if (_nonCanonicalIpv4Pattern.hasMatch(host) &&
        !_canonicalIpv4Pattern.hasMatch(host)) {
      throw const WebhookValidationException(
        WebhookUrlError.invalidUrl,
        'Use a standard hostname or dotted-decimal IPv4 address.',
      );
    }

    final ipBytes = tryParseIpBytes(host);
    if (ipBytes != null) {
      final ipClass = classifyIpBytes(ipBytes);
      _enforceIpPolicy(
        ipClass,
        scheme: scheme,
        allowPrivateNetwork: allowPrivateNetwork,
      );
      return uri;
    }

    if (!allowPrivateNetwork && scheme != 'https') {
      throw const WebhookValidationException(
        WebhookUrlError.httpsRequired,
        'Webhook URL must use https:// when private networks are disallowed.',
      );
    }
    return uri;
  }

  /// Validates every DNS-resolved IP address returned for [uri].
  ///
  /// Fails closed if [addresses] is empty or if ANY address violates policy.
  /// When [allowPrivateNetwork] is `true`, `http://` is permitted ONLY if
  /// EVERY resolved address is private (RFC1918 / ULA / CGNAT excluding
  /// Alibaba IMDS); any public address still forces `https://`.
  static void validateResolvedAddresses(
    Uri uri,
    List<String> addresses, {
    required bool allowPrivateNetwork,
  }) {
    if (addresses.isEmpty) {
      throw const WebhookValidationException(
        WebhookUrlError.missingHost,
        'Webhook host resolved to no addresses.',
      );
    }
    final scheme = uri.scheme.toLowerCase();
    var allPrivate = true;
    for (final raw in addresses) {
      final normalized = _normalizeHost(raw);
      final zoneStripped = normalized.split('%').first;
      final bytes = tryParseIpBytes(zoneStripped);
      if (bytes == null) {
        throw const WebhookValidationException(
          WebhookUrlError.invalidUrl,
          'Webhook host resolved to an unrecognized address format.',
        );
      }
      final ipClass = classifyIpBytes(bytes);
      _enforcePermanentBlocks(ipClass);
      if (ipClass == WebhookIpClass.privateAddress) {
        if (!allowPrivateNetwork) {
          throw const WebhookValidationException(
            WebhookUrlError.privateNetworkBlocked,
            'Private network addresses are blocked unless LAN access is enabled.',
          );
        }
      } else {
        allPrivate = false;
      }
    }
    if (scheme != 'https') {
      if (!allowPrivateNetwork || !allPrivate) {
        throw const WebhookValidationException(
          WebhookUrlError.httpsRequired,
          'Webhook URL must use https:// for public addresses.',
        );
      }
    }
  }

  static void _enforcePermanentBlocks(WebhookIpClass ipClass) {
    switch (ipClass) {
      case WebhookIpClass.loopback:
        throw const WebhookValidationException(
          WebhookUrlError.loopbackBlocked,
          'Loopback addresses are blocked for webhook delivery.',
        );
      case WebhookIpClass.linkLocalOrMetadata:
        throw const WebhookValidationException(
          WebhookUrlError.linkLocalOrMetadataBlocked,
          'Link-local and cloud metadata addresses are blocked.',
        );
      case WebhookIpClass.reservedOrMulticast:
        throw const WebhookValidationException(
          WebhookUrlError.reservedOrMulticastBlocked,
          'Reserved, unspecified, or multicast addresses are blocked.',
        );
      case WebhookIpClass.privateAddress:
      case WebhookIpClass.publicAddress:
        return;
    }
  }

  static void _enforceIpPolicy(
    WebhookIpClass ipClass, {
    required String scheme,
    required bool allowPrivateNetwork,
  }) {
    _enforcePermanentBlocks(ipClass);
    if (ipClass == WebhookIpClass.privateAddress) {
      if (!allowPrivateNetwork) {
        throw const WebhookValidationException(
          WebhookUrlError.privateNetworkBlocked,
          'Private network addresses are blocked unless LAN access is enabled.',
        );
      }
      return;
    }
    if (scheme != 'https') {
      throw const WebhookValidationException(
        WebhookUrlError.httpsRequired,
        'Webhook URL must use https:// for public addresses.',
      );
    }
  }

  /// Classifies a literal IPv4 or IPv6 address string.
  static WebhookIpClass? classifyIp(String raw) {
    final normalized = _normalizeHost(raw).split('%').first;
    final bytes = tryParseIpBytes(normalized);
    return bytes == null ? null : classifyIpBytes(bytes);
  }

  /// Classifies parsed raw IP bytes (length 4 for IPv4, 16 for IPv6).
  static WebhookIpClass classifyIpBytes(Uint8List bytes) {
    if (bytes.length == 4) {
      return _classifyIpv4(bytes[0], bytes[1], bytes[2], bytes[3]);
    }
    if (bytes.length == 16) {
      return _classifyIpv6(bytes);
    }
    return WebhookIpClass.reservedOrMulticast;
  }

  static WebhookIpClass _classifyIpv4(int a, int b, int c, int d) {
    // 0.0.0.0/8 (current network / unspecified)
    if (a == 0) return WebhookIpClass.reservedOrMulticast;
    // 127.0.0.0/8 (loopback)
    if (a == 127) return WebhookIpClass.loopback;
    // 169.254.0.0/16 (link-local + AWS/GCP/Azure IMDS)
    if (a == 169 && b == 254) return WebhookIpClass.linkLocalOrMetadata;
    // 100.100.100.200/32 (Alibaba Cloud IMDS — checked BEFORE CGNAT)
    if (a == 100 && b == 100 && c == 100 && d == 200) {
      return WebhookIpClass.linkLocalOrMetadata;
    }
    // Documentation / benchmark ranges (RFC 5737): TEST-NET-1/2/3.
    // Intentionally does NOT block 198.18.0.0/15 because Clash/Surge/Mihomo
    // use it as the default fake-ip pool on desktop networks.
    if (a == 192 && b == 0 && c == 2) {
      return WebhookIpClass.reservedOrMulticast;
    }
    if (a == 198 && b == 51 && c == 100) {
      return WebhookIpClass.reservedOrMulticast;
    }
    if (a == 203 && b == 0 && c == 113) {
      return WebhookIpClass.reservedOrMulticast;
    }
    // 224.0.0.0/4 (multicast) and 240.0.0.0/4 (reserved / broadcast)
    if (a >= 224) return WebhookIpClass.reservedOrMulticast;
    // 10.0.0.0/8 (RFC1918)
    if (a == 10) return WebhookIpClass.privateAddress;
    // 172.16.0.0/12 (RFC1918)
    if (a == 172 && b >= 16 && b <= 31) return WebhookIpClass.privateAddress;
    // 192.168.0.0/16 (RFC1918)
    if (a == 192 && b == 168) return WebhookIpClass.privateAddress;
    // 100.64.0.0/10 (CGNAT)
    if (a == 100 && b >= 64 && b <= 127) return WebhookIpClass.privateAddress;
    return WebhookIpClass.publicAddress;
  }

  static WebhookIpClass _classifyIpv6(Uint8List b) {
    var allZero = true;
    for (var i = 0; i < 16; i++) {
      if (b[i] != 0) {
        allZero = false;
        break;
      }
    }
    // :: (unspecified)
    if (allZero) return WebhookIpClass.reservedOrMulticast;

    var prefixZero = true;
    for (var i = 0; i < 15; i++) {
      if (b[i] != 0) {
        prefixZero = false;
        break;
      }
    }
    // ::1 (loopback)
    if (prefixZero && b[15] == 1) return WebhookIpClass.loopback;

    // ::ffff:0:0/96 (IPv4-mapped IPv6)
    var first10Zero = true;
    for (var i = 0; i < 10; i++) {
      if (b[i] != 0) {
        first10Zero = false;
        break;
      }
    }
    if (first10Zero && b[10] == 0xff && b[11] == 0xff) {
      return _classifyIpv4(b[12], b[13], b[14], b[15]);
    }

    // ::ffff:0:0:0/96 (IPv4-translated IPv6, RFC 2765)
    var first8Zero = true;
    for (var i = 0; i < 8; i++) {
      if (b[i] != 0) {
        first8Zero = false;
        break;
      }
    }
    if (first8Zero &&
        b[8] == 0xff &&
        b[9] == 0xff &&
        b[10] == 0 &&
        b[11] == 0) {
      return WebhookIpClass.reservedOrMulticast;
    }

    // ::/96 (deprecated IPv4-compatible IPv6; :: and ::1 handled above)
    if (first10Zero && b[10] == 0 && b[11] == 0) {
      return _classifyIpv4(b[12], b[13], b[14], b[15]);
    }

    // 64:ff9b::/96 (NAT64 well-known prefix embedding IPv4)
    if (b[0] == 0x00 &&
        b[1] == 0x64 &&
        b[2] == 0xff &&
        b[3] == 0x9b &&
        b[4] == 0 &&
        b[5] == 0 &&
        b[6] == 0 &&
        b[7] == 0 &&
        b[8] == 0 &&
        b[9] == 0 &&
        b[10] == 0 &&
        b[11] == 0) {
      return _classifyIpv4(b[12], b[13], b[14], b[15]);
    }

    // 64:ff9b:1::/48 (local-use NAT64, RFC 8215)
    if (b[0] == 0x00 &&
        b[1] == 0x64 &&
        b[2] == 0xff &&
        b[3] == 0x9b &&
        b[4] == 0x00 &&
        b[5] == 0x01) {
      return WebhookIpClass.reservedOrMulticast;
    }

    // 100::/64 (discard-only, RFC 6666)
    if (b[0] == 0x01 &&
        b[1] == 0x00 &&
        b[2] == 0 &&
        b[3] == 0 &&
        b[4] == 0 &&
        b[5] == 0 &&
        b[6] == 0 &&
        b[7] == 0) {
      return WebhookIpClass.reservedOrMulticast;
    }

    // 2001:0000::/32 (Teredo, RFC 4380)
    if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x00 && b[3] == 0x00) {
      return WebhookIpClass.reservedOrMulticast;
    }

    // 2001:db8::/32 (documentation, RFC 3849)
    if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) {
      return WebhookIpClass.reservedOrMulticast;
    }

    // 3fff::/20 (documentation, RFC 9637)
    if (b[0] == 0x3f && b[1] == 0xff && (b[2] & 0xf0) == 0x00) {
      return WebhookIpClass.reservedOrMulticast;
    }

    // 2002::/16 (6to4 embedding IPv4 in bytes 2..5)
    if (b[0] == 0x20 && b[1] == 0x02) {
      return _classifyIpv4(b[2], b[3], b[4], b[5]);
    }

    // ff00::/8 (multicast)
    if (b[0] == 0xff) return WebhookIpClass.reservedOrMulticast;

    // fe80::/10 (link-local)
    if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) {
      return WebhookIpClass.linkLocalOrMetadata;
    }

    // fec0::/10 (deprecated site-local, RFC 3879)
    if (b[0] == 0xfe && (b[1] & 0xc0) == 0xc0) {
      return WebhookIpClass.reservedOrMulticast;
    }

    // fc00::/7 (unique local address)
    if ((b[0] & 0xfe) == 0xfc) return WebhookIpClass.privateAddress;

    return WebhookIpClass.publicAddress;
  }

  /// Parses a canonical IPv4 or IPv6 literal into 4 or 16 raw bytes.
  /// Returns `null` for domain names or malformed addresses.
  static Uint8List? tryParseIpBytes(String raw) {
    final host = _normalizeHost(raw);
    if (host.isEmpty || host.contains('%')) return null;
    if (host.contains(':')) return _tryParseIpv6Bytes(host);
    return _tryParseIpv4Bytes(host);
  }

  static Uint8List? _tryParseIpv4Bytes(String host) {
    if (!_canonicalIpv4Pattern.hasMatch(host)) return null;
    final parts = host.split('.');
    if (parts.length != 4) return null;
    final bytes = Uint8List(4);
    for (var i = 0; i < 4; i++) {
      final value = int.tryParse(parts[i]);
      if (value == null || value < 0 || value > 255) return null;
      bytes[i] = value;
    }
    return bytes;
  }

  static Uint8List? _tryParseIpv6Bytes(String host) {
    final doubleColon = host.indexOf('::');
    if (doubleColon != -1 && host.indexOf('::', doubleColon + 2) != -1) {
      return null;
    }

    final leftGroups = <int>[];
    final rightGroups = <int>[];

    bool parseSide(String side, List<int> out) {
      if (side.isEmpty) return true;
      final parts = side.split(':');
      for (var i = 0; i < parts.length; i++) {
        final part = parts[i];
        if (part.isEmpty) return false;
        if (part.contains('.')) {
          if (i != parts.length - 1) return false;
          final v4 = _tryParseIpv4Bytes(part);
          if (v4 == null) return false;
          out.add((v4[0] << 8) | v4[1]);
          out.add((v4[2] << 8) | v4[3]);
          continue;
        }
        if (part.length > 4) return false;
        final value = int.tryParse(part, radix: 16);
        if (value == null || value < 0 || value > 0xffff) return false;
        out.add(value);
      }
      return true;
    }

    if (doubleColon == -1) {
      if (!parseSide(host, leftGroups) || leftGroups.length != 8) return null;
    } else {
      final left = host.substring(0, doubleColon);
      final right = host.substring(doubleColon + 2);
      if (!parseSide(left, leftGroups) || !parseSide(right, rightGroups)) {
        return null;
      }
      final missing = 8 - leftGroups.length - rightGroups.length;
      if (missing < 1) return null;
      leftGroups.addAll(List<int>.filled(missing, 0));
      leftGroups.addAll(rightGroups);
    }

    if (leftGroups.length != 8) return null;
    final bytes = Uint8List(16);
    for (var i = 0; i < 8; i++) {
      bytes[i * 2] = (leftGroups[i] >> 8) & 0xff;
      bytes[i * 2 + 1] = leftGroups[i] & 0xff;
    }
    return bytes;
  }

  /// Validates an HTTP header name against RFC 7230 token rules.
  static void validateHeaderName(String name) {
    if (name.isEmpty ||
        _controlCharPattern.hasMatch(name) ||
        !_headerNamePattern.hasMatch(name)) {
      throw const WebhookValidationException(
        WebhookUrlError.controlCharacters,
        'Invalid HTTP header name.',
      );
    }
  }

  /// Validates an outgoing HTTP header value against CR/LF/NUL injection and
  /// non-ASCII characters that would fail `dart:io` `HttpHeaders`.
  static String validateHeaderValue(String value) {
    if (_controlCharPattern.hasMatch(value)) {
      throw const WebhookValidationException(
        WebhookUrlError.controlCharacters,
        'HTTP header value contains forbidden control characters.',
      );
    }
    if (!_printableAsciiPattern.hasMatch(value)) {
      throw const WebhookValidationException(
        WebhookUrlError.controlCharacters,
        'HTTP header value must contain only printable ASCII characters.',
      );
    }
    return value;
  }

  /// Validates a user-provided auth token (rejecting CR/LF/NUL/control chars).
  /// Returns `null` when empty after trimming.
  static String? validateToken(String? raw) {
    if (raw == null) return null;
    if (_controlCharPattern.hasMatch(raw)) {
      throw const WebhookValidationException(
        WebhookUrlError.controlCharacters,
        'Auth token must not contain control characters.',
      );
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (!_printableAsciiPattern.hasMatch(trimmed)) {
      throw const WebhookValidationException(
        WebhookUrlError.controlCharacters,
        'Auth token must contain only printable ASCII characters.',
      );
    }
    return trimmed;
  }

  /// Strips control characters and encodes non-ASCII titles as RFC 2047 UTF-8
  /// Base64 so `ntfy` `Title` headers are injection-safe and accepted by
  /// `dart:io` `HttpHeaders`. Truncated ASCII titles stay strictly
  /// `<= maxTitleLength` (80) characters.
  static String encodeNtfyTitle(String raw) {
    final cleaned = stripControlChars(raw)
        .replaceAll(_whitespacePattern, ' ')
        .trim();
    if (cleaned.isEmpty) return 'BaoCode';
    if (_printableAsciiPattern.hasMatch(cleaned)) {
      if (cleaned.length <= maxTitleLength) return cleaned;
      return '${cleaned.substring(0, maxTitleLength - 3).trimRight()}...';
    }
    var truncated = truncateSafe(cleaned, maxTitleLength);
    var encoded = _rfc2047Utf8(truncated);
    while (encoded.length > maxNtfyHeaderEncodedLength &&
        truncated.runes.length > 1) {
      truncated = truncateByRunes(truncated, truncated.runes.length - 1);
      encoded = _rfc2047Utf8(truncated);
    }
    return encoded;
  }

  static String _rfc2047Utf8(String text) =>
      '=?UTF-8?B?${base64.encode(utf8.encode(text))}?=';

  /// Removes ASCII control characters including `\r`, `\n`, and `\x00`.
  static String stripControlChars(String raw) =>
      raw.replaceAll(_controlCharPattern, ' ');

  /// Truncates [text] to at most [maxLength] UTF-16 code units without
  /// splitting surrogate pairs (e.g. emojis).
  static String truncateSafe(
    String text,
    int maxLength, {
    String ellipsis = '',
  }) {
    if (maxLength <= 0) return '';
    if (text.length <= maxLength) return text;
    final budget = maxLength - ellipsis.length;
    if (budget <= 0) return ellipsis.substring(0, maxLength);
    var end = budget;
    if (end > 0 && end < text.length) {
      final prev = text.codeUnitAt(end - 1);
      if (prev >= 0xD800 && prev <= 0xDBFF) {
        end--;
      }
    }
    return '${text.substring(0, end).trimRight()}$ellipsis';
  }

  /// Truncates [text] to at most [maxRunes] Unicode scalar values.
  static String truncateByRunes(String text, int maxRunes) {
    if (maxRunes <= 0) return '';
    final runes = text.runes;
    if (runes.length <= maxRunes) return text;
    return String.fromCharCodes(runes.take(maxRunes)).trimRight();
  }

  /// Normalizes a session/task title for optional inclusion in outbound
  /// webhook payloads: strips control chars, redacts embedded URLs and common
  /// API/auth secret patterns, and truncates safely to [maxLength] UTF-16
  /// code units without splitting surrogate pairs.
  static String sanitizeTitle(String raw, {int maxLength = maxTitleLength}) {
    final collapsed = stripControlChars(raw)
        .replaceAll(_whitespacePattern, ' ')
        .trim();
    if (collapsed.isEmpty) return '';
    final redacted = redactSecrets(collapsed);
    if (redacted.length <= maxLength) return redacted;
    return truncateSafe(redacted, maxLength, ellipsis: '…');
  }

  /// Redacts embedded URLs (leaving only `scheme://host[:port]`) and common
  /// credential/token patterns from [text].
  static String redactSecrets(String text) {
    var result = text.replaceAllMapped(_httpUrlPattern, (match) {
      final parsed = Uri.tryParse(match.group(0)!);
      if (parsed == null || parsed.host.isEmpty) return '[REDACTED_URL]';
      return safeOrigin(parsed);
    });
    for (final (pattern, replacement) in _secretRedactions) {
      result = result.replaceAll(pattern, replacement);
    }
    return result;
  }

  /// Scrubs secret URLs, tokens, URL paths/queries, and token patterns before
  /// writing logs or displaying errors.
  static String sanitizeLogMessage(
    String text, {
    String? secretUrl,
    String? secretToken,
  }) {
    var result = stripControlChars(text);
    final url = secretUrl?.trim();
    if (url != null && url.isNotEmpty) {
      final parsed = Uri.tryParse(url);
      final safe = parsed != null && parsed.hasScheme && parsed.host.isNotEmpty
          ? safeOrigin(parsed)
          : '[REDACTED_URL]';
      result = result.replaceAll(url, safe);
    }
    final token = secretToken?.trim();
    if (token != null && token.isNotEmpty) {
      result = result.replaceAll(token, '[REDACTED]');
    }
    return redactSecrets(result);
  }

  /// Extracts only the final path segment (basename) so full local filesystem
  /// paths are never sent to external webhooks.
  static String safeProjectName(String? projectPath) {
    if (projectPath == null) return '';
    final trimmed = projectPath.trim();
    if (trimmed.isEmpty) return '';
    final normalized = trimmed
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+$'), '');
    if (normalized.isEmpty) return '';
    final index = normalized.lastIndexOf('/');
    final base = index == -1 ? normalized : normalized.substring(index + 1);
    return sanitizeTitle(base, maxLength: 64);
  }

  static String _normalizeHost(String host) {
    var result = host.trim().toLowerCase();
    if (result.startsWith('[') && result.endsWith(']')) {
      result = result.substring(1, result.length - 1);
    }
    while (result.endsWith('.')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  static bool _isPermanentBlockedHostname(String host) {
    if (_permanentBlockedHosts.contains(host)) return true;
    return host.endsWith('.localhost');
  }

  static bool _isPrivateHostname(String host) =>
      host == 'local' ||
      host.endsWith('.local') ||
      host == 'internal' ||
      host.endsWith('.internal');

  static bool _hasAuthorityAt(String raw) {
    final schemeEnd = raw.indexOf('://');
    if (schemeEnd == -1) return false;
    final rest = raw.substring(schemeEnd + 3);
    final authorityEnd = rest.indexOf(RegExp(r'[/?#]'));
    final authority = authorityEnd == -1
        ? rest
        : rest.substring(0, authorityEnd);
    return authority.contains('@');
  }
}
