import 'dart:async';

import 'package:flutter/material.dart' show Colors, SelectionArea;
import 'package:flutter/widgets.dart';

import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/markdown_view.dart';
import '../forge/forge_accounts.dart';
import '../forge/forge_ref.dart';
import '../ide/ide_button.dart';
import '../ide/ide_hover.dart' show IdeActionButton;
import '../ide/ide_input.dart';
import '../ide/ide_spinning.dart';
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../l10n/l10n.dart';
import '../settings/pages/accounts_page.dart'
    show showForgeDeviceDialog, showForgeTokenDialog;
import '../settings/pages/settings_widgets.dart'
    show SettingsCard, SettingsColors, SettingsText;
import '../sidebar/sidebar.dart' show relativeTime;
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/workbench_theme.dart' show themeColors;

bool _sameIssue(PluginFeedbackRef a, PluginFeedbackRef b) =>
    a.owner == b.owner && a.repo == b.repo && a.number == b.number;

/// Displays public GitHub feedback issue comments for a community plugin, with
/// inline commenting and replying via [ForgeAccounts].
class PluginCommentsSection extends StatefulWidget {
  const PluginCommentsSection({
    super.key,
    required this.feedbackIssue,
    required this.openUrl,
    this.pluginAuthor,
    this.accounts,
    this.service,
  });

  final PluginFeedbackRef feedbackIssue;
  final String? pluginAuthor;
  final Future<void> Function(String url) openUrl;

  /// Optional [ForgeAccounts] override; defaults to [ForgeAccounts.current].
  final ForgeAccounts? accounts;

  /// Optional [PluginCommentsService] override (primarily for tests).
  final PluginCommentsService? service;

  @override
  State<PluginCommentsSection> createState() => _PluginCommentsSectionState();
}

class _PluginCommentsSectionState extends State<PluginCommentsSection> {
  final TextEditingController _composer = TextEditingController();
  final FocusNode _composerFocus = FocusNode();

  late PluginCommentsService _service =
      widget.service ?? PluginCommentsService(accounts: widget.accounts);

  List<PluginComment> _comments = const [];
  bool _loading = true;
  bool _posting = false;
  PluginCommentsException? _loadError;
  PluginCommentsException? _postError;
  int _loadGeneration = 0;
  int _issueGeneration = 0;

  ForgeAccounts? get _effectiveAccounts =>
      widget.accounts ?? ForgeAccounts.current;

  @override
  void initState() {
    super.initState();
    _composer.addListener(_onComposerChanged);
    _loading = true;
    unawaited(_load(updateLoadingState: false));
  }

  @override
  void didUpdateWidget(PluginCommentsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final serviceChanged =
        !identical(oldWidget.service, widget.service) ||
        !identical(oldWidget.accounts, widget.accounts);
    if (serviceChanged) {
      _service =
          widget.service ?? PluginCommentsService(accounts: widget.accounts);
    }
    final issueChanged =
        !_sameIssue(oldWidget.feedbackIssue, widget.feedbackIssue) ||
        oldWidget.pluginAuthor != widget.pluginAuthor;
    if (serviceChanged || issueChanged) {
      _loadGeneration++;
      if (issueChanged) {
        _issueGeneration++;
        _comments = const [];
        _posting = false;
        _loadError = null;
      }
      _postError = null;
      _loading = true;
      unawaited(_load(updateLoadingState: false));
    }
  }

  @override
  void dispose() {
    _composer.removeListener(_onComposerChanged);
    _composer.dispose();
    _composerFocus.dispose();
    super.dispose();
  }

  void _onComposerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load({bool updateLoadingState = true}) async {
    final gen = ++_loadGeneration;
    final issue = widget.feedbackIssue;
    if (updateLoadingState && mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final items = await _service.fetchComments(
        issue,
        pluginAuthor: widget.pluginAuthor,
      );
      if (!mounted ||
          gen != _loadGeneration ||
          !_sameIssue(widget.feedbackIssue, issue)) {
        return;
      }
      setState(() {
        _comments = items;
        _loading = false;
        _loadError = null;
      });
    } on PluginCommentsException catch (error) {
      if (!mounted ||
          gen != _loadGeneration ||
          !_sameIssue(widget.feedbackIssue, issue)) {
        return;
      }
      setState(() {
        _loading = false;
        _loadError = error;
      });
    } on Object catch (error) {
      if (!mounted ||
          gen != _loadGeneration ||
          !_sameIssue(widget.feedbackIssue, issue)) {
        return;
      }
      setState(() {
        _loading = false;
        _loadError = PluginCommentsException('$error');
      });
    }
  }

  void _replyTo(PluginComment comment) {
    final prefix = PluginCommentsService.formatReplyPrefix(comment);
    final current = _composer.text;
    final next = current.trim().isEmpty ? prefix : '$current\n\n$prefix';
    _composer.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _composerFocus.requestFocus();
  }

  Future<void> _submit() async {
    final body = _composer.text.trim();
    if (_posting || body.isEmpty || body.length > maxPluginCommentLength) {
      return;
    }
    final issue = widget.feedbackIssue;
    final issueGen = _issueGeneration;
    setState(() {
      _posting = true;
      _postError = null;
    });
    try {
      final created = await _service.postComment(
        issue,
        body,
        pluginAuthor: widget.pluginAuthor,
      );
      if (!mounted ||
          issueGen != _issueGeneration ||
          !_sameIssue(widget.feedbackIssue, issue)) {
        return;
      }
      setState(() {
        final alreadyPresent = _comments.any((c) => c.id == created.id);
        _comments = alreadyPresent ? _comments : [..._comments, created];
        _composer.clear();
        _posting = false;
        _postError = null;
      });
    } on PluginCommentsException catch (error) {
      if (!mounted ||
          issueGen != _issueGeneration ||
          !_sameIssue(widget.feedbackIssue, issue)) {
        return;
      }
      setState(() {
        _posting = false;
        _postError = error;
      });
    } on Object catch (error) {
      if (!mounted ||
          issueGen != _issueGeneration ||
          !_sameIssue(widget.feedbackIssue, issue)) {
        return;
      }
      setState(() {
        _posting = false;
        _postError = PluginCommentsException('$error');
      });
    }
  }

  Future<void> _signInBrowser(ForgeAccounts accounts) async {
    final account = await showForgeDeviceDialog(
      context,
      accounts,
      ForgeKind.github,
    );
    if (account != null && mounted) {
      setState(() => _postError = null);
      if (_loadError != null || _comments.isEmpty) {
        unawaited(_load());
      }
    }
  }

  Future<void> _signInToken(ForgeAccounts accounts) async {
    final account = await showForgeTokenDialog(
      context,
      accounts,
      ForgeKind.github,
    );
    if (account != null && mounted) {
      setState(() => _postError = null);
      if (_loadError != null || _comments.isEmpty) {
        unawaited(_load());
      }
    }
  }

  String _formatLoadError(
    AppLocalizations l10n,
    PluginCommentsException error,
  ) {
    if (error.rateLimited) return l10n.pluginsCommentsRateLimited;
    if (error.requiresAuth) return l10n.pluginsCommentsReauthRequired;
    return l10n.pluginsCommentsLoadFailed(error.message);
  }

  String _formatPostError(
    AppLocalizations l10n,
    PluginCommentsException error,
  ) {
    if (error.requiresAuth) return l10n.pluginsCommentsReauthRequired;
    if (error.rateLimited) return l10n.pluginsCommentsRateLimited;
    return l10n.pluginsCommentsPostFailed(error.message);
  }

  @override
  Widget build(BuildContext context) {
    final accounts = _effectiveAccounts;
    if (accounts == null) {
      return _buildContent(context, null);
    }
    return ListenableBuilder(
      listenable: accounts,
      builder: (context, _) => _buildContent(context, accounts),
    );
  }

  Widget _buildContent(BuildContext context, ForgeAccounts? accounts) {
    final l10n = context.l10n;
    final issueUrl = widget.feedbackIssue.htmlUrl.toString();
    final heading = _loading && _comments.isEmpty
        ? l10n.pluginsCommentsHeadingLoading
        : l10n.pluginsCommentsHeading(_comments.length);
    final signedIn = accounts?.accountFor('github.com');
    final canBrowserSignIn =
        accounts != null &&
        accounts.canSignInFromBrowser(ForgeKind.github, 'github.com');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          child: Row(
            children: [
              Icon(
                Codicons.commentDiscussion,
                size: 14,
                color: SettingsColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  heading,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SettingsText.heading,
                ),
              ),
              IdeActionButton(
                icon: Codicons.refresh,
                tooltip: l10n.commonRefresh,
                iconSize: 14,
                spinning: _loading,
                onPressed: _loading ? null : () => unawaited(_load()),
              ),
              const SizedBox(width: 6),
              _InlineLinkButton(
                label: l10n.pluginsCommentsOpenOnGitHub,
                icon: Codicons.linkExternal,
                onTap: () => unawaited(widget.openUrl(issueUrl)),
              ),
            ],
          ),
        ),
        SettingsCard(
          children: [
            if (_loading && _comments.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    IdeSpinning(
                      Icon(
                        Codicons.loading,
                        size: 13,
                        color: SettingsColors.textTertiary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.pluginsCommentsLoading,
                      style: SettingsText.description,
                    ),
                  ],
                ),
              )
            else if (_loadError != null && _comments.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: _buildLoadErrorBanner(
                  l10n,
                  error: _loadError!,
                  accounts: accounts,
                  canBrowserSignIn: canBrowserSignIn,
                ),
              )
            else if (_comments.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  l10n.pluginsCommentsEmpty,
                  style: SettingsText.description.copyWith(
                    color: SettingsColors.textTertiary,
                  ),
                ),
              )
            else ...[
              if (_loadError case final err?) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 12, 10),
                  child: _buildLoadErrorBanner(
                    l10n,
                    error: err,
                    accounts: accounts,
                    canBrowserSignIn: canBrowserSignIn,
                  ),
                ),
                Container(height: 1, color: SettingsColors.divider),
              ],
              for (final (i, comment) in _comments.indexed) ...[
                if (i > 0) Container(height: 1, color: SettingsColors.divider),
                _CommentRow(
                  comment: comment,
                  onReply: signedIn != null ? () => _replyTo(comment) : null,
                ),
              ],
            ],
            Container(height: 1, color: SettingsColors.divider),
            Padding(
              padding: const EdgeInsets.all(14),
              child: signedIn != null
                  ? _buildComposer(
                      context,
                      l10n,
                      accounts: accounts,
                      account: signedIn,
                      canBrowserSignIn: canBrowserSignIn,
                    )
                  : _buildSignedOutPrompt(
                      l10n,
                      accounts: accounts,
                      issueUrl: issueUrl,
                      canBrowserSignIn: canBrowserSignIn,
                    ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildLoadErrorBanner(
    AppLocalizations l10n, {
    required PluginCommentsException error,
    required ForgeAccounts? accounts,
    required bool canBrowserSignIn,
  }) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 1.5),
        child: Icon(Codicons.warning, size: 14, color: AppColors.caution),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              _formatLoadError(l10n, error),
              style: SettingsText.description,
            ),
            _InlineLinkButton(
              label: l10n.commonRefresh,
              icon: Codicons.refresh,
              onTap: () => unawaited(_load()),
            ),
            if (error.requiresAuth && accounts != null) ...[
              if (canBrowserSignIn)
                IdeButton(
                  label: l10n.pluginsCommentsSignInBrowser,
                  secondary: true,
                  onPressed: () => unawaited(_signInBrowser(accounts)),
                ),
              IdeButton(
                label: l10n.pluginsCommentsSignInToken,
                secondary: true,
                onPressed: () => unawaited(_signInToken(accounts)),
              ),
            ],
          ],
        ),
      ),
    ],
  );

  Widget _buildComposer(
    BuildContext context,
    AppLocalizations l10n, {
    required ForgeAccounts? accounts,
    required ForgeAccount account,
    required bool canBrowserSignIn,
  }) {
    final trimmedLen = _composer.text.trim().length;
    final tooLong = trimmedLen > maxPluginCommentLength;
    final canSubmit = !_posting && trimmedLen > 0 && !tooLong;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              Codicons.github,
              size: 13,
              color: SettingsColors.textSecondary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                l10n.pluginsCommentsPostingAs(account.login),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SettingsText.description.copyWith(
                  color: SettingsColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        IdeInputBox(
          controller: _composer,
          focusNode: _composerFocus,
          placeholder: l10n.pluginsCommentsPlaceholder,
          minLines: 2,
          maxLines: 6,
          radius: 8,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        ),
        if (tooLong) ...[
          const SizedBox(height: 6),
          Text(
            l10n.pluginsCommentsTooLong(maxPluginCommentLength),
            style: SettingsText.description.copyWith(
              color: themeColors['errorForeground'],
            ),
          ),
        ],
        if (_postError case final err?) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                _formatPostError(l10n, err),
                style: SettingsText.description.copyWith(
                  color: themeColors['errorForeground'],
                ),
              ),
              if (err.requiresAuth && accounts != null) ...[
                if (canBrowserSignIn)
                  IdeButton(
                    label: l10n.pluginsCommentsSignInBrowser,
                    secondary: true,
                    onPressed: () => unawaited(_signInBrowser(accounts)),
                  ),
                IdeButton(
                  label: l10n.pluginsCommentsSignInToken,
                  secondary: true,
                  onPressed: () => unawaited(_signInToken(accounts)),
                ),
              ],
            ],
          ),
        ],
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            IdeButton(
              label: _posting
                  ? l10n.pluginsCommentsPosting
                  : l10n.pluginsCommentsPost,
              spinning: _posting,
              onPressed: canSubmit ? () => unawaited(_submit()) : null,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSignedOutPrompt(
    AppLocalizations l10n, {
    required ForgeAccounts? accounts,
    required String issueUrl,
    required bool canBrowserSignIn,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.pluginsCommentsSignInPrompt, style: SettingsText.description),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (canBrowserSignIn && accounts != null) ...[
              IdeButton(
                label: l10n.pluginsCommentsSignInBrowser,
                icon: Codicons.github,
                onPressed: () => unawaited(_signInBrowser(accounts)),
              ),
              IdeButton(
                label: l10n.pluginsCommentsSignInToken,
                secondary: true,
                onPressed: () => unawaited(_signInToken(accounts)),
              ),
              IdeButton(
                label: l10n.pluginsCommentsCommentOnGitHub,
                icon: Codicons.linkExternal,
                secondary: true,
                onPressed: () => unawaited(widget.openUrl(issueUrl)),
              ),
            ] else ...[
              IdeButton(
                label: l10n.pluginsCommentsCommentOnGitHub,
                icon: Codicons.linkExternal,
                onPressed: () => unawaited(widget.openUrl(issueUrl)),
              ),
              if (accounts != null)
                IdeButton(
                  label: l10n.pluginsCommentsSignInTokenToComment,
                  secondary: true,
                  onPressed: () => unawaited(_signInToken(accounts)),
                ),
            ],
          ],
        ),
      ],
    );
  }
}

class _CommentRow extends StatelessWidget {
  const _CommentRow({required this.comment, this.onReply});

  final PluginComment comment;
  final VoidCallback? onReply;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final when = relativeTime(comment.createdAt, DateTime.now(), l10n);
    final author = comment.author.isEmpty ? 'unknown' : comment.author;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _CommentAvatar(url: comment.avatarUrl),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          '@$author',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SettingsText.label.copyWith(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (comment.isPluginAuthor) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.accent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            l10n.pluginsCommentsAuthorBadge,
                            style: TextStyle(
                              color: AppColors.accent,
                              fontSize: 10.5,
                              height: 1.2,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 8),
                      Text(
                        when,
                        style: SettingsText.description.copyWith(
                          color: SettingsColors.textTertiary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (onReply case final reply?) ...[
                const SizedBox(width: 8),
                _InlineLinkButton(
                  label: l10n.pluginsCommentsReply,
                  icon: Codicons.reply,
                  onTap: reply,
                ),
              ],
            ],
          ),
          if (comment.body.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: 28),
              child: SelectionArea(
                child: MarkdownView(
                  comment.body,
                  style: MarkdownView.baseStyle.copyWith(
                    fontSize: 12.5,
                    height: 1.5,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CommentAvatar extends StatelessWidget {
  const _CommentAvatar({this.url});

  final String? url;

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      width: 20,
      height: 20,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: SettingsColors.hover,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Icon(
        Codicons.account,
        size: 12,
        color: SettingsColors.textSecondary,
      ),
    );
    final raw = url?.trim();
    if (raw == null || raw.isEmpty || !raw.startsWith('https://')) {
      return fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: Image.network(
        raw,
        width: 20,
        height: 20,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

class _InlineLinkButton extends StatelessWidget {
  const _InlineLinkButton({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    child: HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            color: hovered ? SettingsColors.hover : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 12,
                color: hovered
                    ? SettingsColors.textPrimary
                    : SettingsColors.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: SettingsText.description.copyWith(
                  color: hovered
                      ? SettingsColors.textPrimary
                      : SettingsColors.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
