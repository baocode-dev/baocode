import 'package:flutter/foundation.dart' show immutable;

export 'plugin_comments_stub.dart'
    if (dart.library.io) 'plugin_comments_io.dart';

/// Maximum allowed length (in characters) of a submitted plugin comment.
const int maxPluginCommentLength = 4000;

/// One comment on a plugin's GitHub feedback issue.
@immutable
class PluginComment {
  const PluginComment({
    required this.id,
    required this.author,
    required this.body,
    required this.createdAt,
    this.avatarUrl,
    this.updatedAt,
    this.htmlUrl,
    this.isPluginAuthor = false,
    this.authorAssociation,
  });

  final int id;
  final String author;
  final String? avatarUrl;
  final String body;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final Uri? htmlUrl;
  final bool isPluginAuthor;
  final String? authorAssociation;

  factory PluginComment.fromJson(
    Map<Object?, Object?> json, {
    String? pluginAuthor,
  }) {
    final rawId = json['id'];
    if (rawId is! int) {
      throw const FormatException('Comment JSON must include integer "id".');
    }
    final user = json['user'];
    final author = switch (user) {
      {'login': final String login} when login.trim().isNotEmpty =>
        login.trim(),
      _ => '',
    };
    final rawAvatar = user is Map ? user['avatar_url'] : null;
    final avatarUrl = switch (rawAvatar) {
      final String s when s.trim().isNotEmpty => _httpsOnly(
        s.trim(),
      )?.toString(),
      _ => null,
    };
    final body = json['body'] is String ? json['body'] as String : '';
    final createdAt =
        _parseDate(json['created_at']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final updatedAt = _parseDate(json['updated_at']);
    final htmlUrl = switch (json['html_url']) {
      final String s when s.trim().isNotEmpty => _httpsOnly(s.trim()),
      _ => null,
    };
    final authorAssociation = switch (json['author_association']) {
      final String s when s.trim().isNotEmpty => s.trim(),
      _ => null,
    };
    final normalizedPluginAuthor = pluginAuthor?.trim().toLowerCase();
    final isPluginAuthor =
        normalizedPluginAuthor != null &&
        normalizedPluginAuthor.isNotEmpty &&
        author.toLowerCase() == normalizedPluginAuthor;
    return PluginComment(
      id: rawId,
      author: author,
      avatarUrl: avatarUrl,
      body: body,
      createdAt: createdAt,
      updatedAt: updatedAt,
      htmlUrl: htmlUrl,
      isPluginAuthor: isPluginAuthor,
      authorAssociation: authorAssociation,
    );
  }

  static DateTime? _parseDate(Object? value) =>
      value is String ? DateTime.tryParse(value)?.toLocal() : null;

  static Uri? _httpsOnly(String raw) {
    final uri = Uri.tryParse(raw);
    return uri != null && uri.isScheme('https') ? uri : null;
  }

  /// Generates a Markdown quote prefix mentioning [target]'s author with the
  /// first non-empty line truncated to 80 characters.
  static String formatReplyPrefix(PluginComment target) {
    final login = target.author.trim();
    String firstLine = '';
    for (final line in target.body.split('\n')) {
      final cleaned = line.replaceAll('\r', '').trim();
      if (cleaned.isNotEmpty) {
        firstLine = cleaned;
        break;
      }
    }
    final runes = firstLine.runes.toList();
    final snippet = runes.length > 80
        ? '${String.fromCharCodes(runes.take(80))}…'
        : firstLine;
    if (snippet.isEmpty) {
      return '> @$login\n\n@$login ';
    }
    return '> @$login: $snippet\n\n@$login ';
  }

  @override
  bool operator ==(Object other) =>
      other is PluginComment &&
      other.id == id &&
      other.author == author &&
      other.avatarUrl == avatarUrl &&
      other.body == body &&
      other.createdAt == createdAt &&
      other.updatedAt == updatedAt &&
      other.htmlUrl == htmlUrl &&
      other.isPluginAuthor == isPluginAuthor &&
      other.authorAssociation == authorAssociation;

  @override
  int get hashCode => Object.hash(
    id,
    author,
    avatarUrl,
    body,
    createdAt,
    updatedAt,
    htmlUrl,
    isPluginAuthor,
    authorAssociation,
  );
}

/// Typed exception surfaced by [PluginCommentsService].
class PluginCommentsException implements Exception {
  const PluginCommentsException(
    this.message, {
    this.statusCode,
    this.rateLimited = false,
    this.requiresAuth = false,
  });

  final String message;
  final int? statusCode;
  final bool rateLimited;
  final bool requiresAuth;

  @override
  String toString() => message;
}
