/// A user-configured public endpoint address: an IPv4 address, an IPv6 address,
/// or a domain name, with an optional UDP port (`1..65535`).
///
/// Examples:
/// - `203.0.113.7` / `203.0.113.7:47100`
/// - `[2001:db8::7]` / `2001:db8::7` / `[2001:db8::7]:47100`
/// - `home.example.com` / `home.example.com:47100`
class PublicAddress {
  const PublicAddress({
    required this.host,
    this.port,
    required this.isIp,
    required this.isIpv6,
  });

  /// Parses [text] into a normalized [PublicAddress], or returns null if
  /// invalid.
  static PublicAddress? parse(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    if (RegExp(r'\s').hasMatch(trimmed)) return null;
    if (trimmed.contains('://') ||
        trimmed.contains('/') ||
        trimmed.contains('?') ||
        trimmed.contains('#')) {
      return null;
    }

    // Bracketed IPv6: `[addr]` or `[addr]:port`.
    if (trimmed.startsWith('[')) {
      final end = trimmed.indexOf(']');
      if (end <= 1) return null;
      final rawHost = trimmed.substring(1, end);
      final rest = trimmed.substring(end + 1);
      int? port;
      if (rest.isNotEmpty) {
        if (!rest.startsWith(':')) return null;
        port = _parsePort(rest.substring(1));
        if (port == null) return null;
      }
      if (!_isValidIpv6(rawHost)) return null;
      return PublicAddress(
        host: rawHost.toLowerCase(),
        port: port,
        isIp: true,
        isIpv6: true,
      );
    }

    // Bare IPv6 without brackets (no port).
    final firstColon = trimmed.indexOf(':');
    final lastColon = trimmed.lastIndexOf(':');
    if (firstColon != -1 && firstColon != lastColon) {
      if (!_isValidIpv6(trimmed)) return null;
      return PublicAddress(
        host: trimmed.toLowerCase(),
        isIp: true,
        isIpv6: true,
      );
    }

    // `host` or `host:port` (IPv4 or DNS domain).
    final String rawHost;
    int? port;
    if (firstColon != -1) {
      rawHost = trimmed.substring(0, firstColon);
      port = _parsePort(trimmed.substring(firstColon + 1));
      if (port == null) return null;
    } else {
      rawHost = trimmed;
    }
    if (rawHost.isEmpty) return null;

    // Pure digits and dots: must be a valid IPv4 literal (reject e.g. 1.2.3.999).
    if (RegExp(r'^[0-9.]+$').hasMatch(rawHost)) {
      if (!_isValidIpv4(rawHost)) return null;
      return PublicAddress(
        host: rawHost,
        port: port,
        isIp: true,
        isIpv6: false,
      );
    }

    // Domain name (optional trailing dot stripped).
    final domain = rawHost.endsWith('.')
        ? rawHost.substring(0, rawHost.length - 1).toLowerCase()
        : rawHost.toLowerCase();
    if (!_isValidDomain(domain)) return null;
    return PublicAddress(host: domain, port: port, isIp: false, isIpv6: false);
  }

  /// Parses [text] requiring an explicit port (`host:port` or `[ipv6]:port`).
  static PublicAddress? parseWithPort(String text) {
    final parsed = parse(text);
    if (parsed == null || parsed.port == null) return null;
    return parsed;
  }

  /// Normalized host (lowercase; IPv6 without brackets).
  final String host;

  /// Explicit UDP port (`1..65535`), or null when omitted.
  final int? port;

  /// Whether [host] is a literal IPv4 or IPv6 address (no DNS lookup needed).
  final bool isIp;

  /// Whether [host] is an IPv6 literal.
  final bool isIpv6;

  /// Formats as `host:port` or `[ipv6]:port` using [port] if set, otherwise
  /// [defaultPort].
  String withDefaultPort(int defaultPort) {
    final effective = port ?? defaultPort;
    return isIpv6 ? '[$host]:$effective' : '$host:$effective';
  }

  /// Canonical string preserving whether a port was specified.
  @override
  String toString() {
    if (port case final p?) {
      return isIpv6 ? '[$host]:$p' : '$host:$p';
    }
    return host;
  }

  @override
  bool operator ==(Object other) =>
      other is PublicAddress &&
      other.host == host &&
      other.port == port &&
      other.isIp == isIp &&
      other.isIpv6 == isIpv6;

  @override
  int get hashCode => Object.hash(host, port, isIp, isIpv6);

  static int? _parsePort(String text) {
    if (!RegExp(r'^\d{1,5}$').hasMatch(text)) return null;
    final value = int.tryParse(text);
    if (value == null || value < 1 || value > 65535) return null;
    return value;
  }

  static bool _isValidIpv4(String host) {
    try {
      Uri.parseIPv4Address(host);
      return true;
    } on FormatException {
      return false;
    }
  }

  static bool _isValidIpv6(String host) {
    if (host.contains('%')) return false;
    try {
      Uri.parseIPv6Address(host);
      return true;
    } on FormatException {
      return false;
    }
  }

  static bool _isValidDomain(String host) {
    if (host.isEmpty || host.length > 253) return false;
    final labels = host.split('.');
    if (labels.any(
      (label) =>
          label.isEmpty ||
          label.length > 63 ||
          !RegExp(r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$').hasMatch(label),
    )) {
      return false;
    }
    // Reject all-numeric last label (e.g. `home.123` or bare numbers).
    if (RegExp(r'^\d+$').hasMatch(labels.last)) return false;
    return true;
  }
}
