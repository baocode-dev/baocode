import '../../forge/forge_accounts.dart';
import 'plugin_comments.dart';
import 'plugin_manifest.dart';

/// Stub implementation for non-IO platforms.
class PluginCommentsService {
  PluginCommentsService({
    ForgeAccounts? accounts,
    Object? client,
    Uri? apiBaseUrl,
  });

  Future<List<PluginComment>> fetchComments(
    PluginFeedbackRef ref, {
    String? pluginAuthor,
    int limit = 100,
  }) => Future.error(
    UnsupportedError('Plugin comments are only available on desktop.'),
  );

  Future<PluginComment> postComment(
    PluginFeedbackRef ref,
    String body, {
    String? pluginAuthor,
  }) => Future.error(
    UnsupportedError('Plugin comments are only available on desktop.'),
  );

  static String formatReplyPrefix(PluginComment target) =>
      PluginComment.formatReplyPrefix(target);
}
