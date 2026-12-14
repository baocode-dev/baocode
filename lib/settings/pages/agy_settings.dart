import 'dart:async';

import 'package:flutter/material.dart';

import '../../chat/panels/limit_reset_panel.dart' show resetTime;
import '../../chat/widgets/hover_builder.dart';
import '../../ide/ide_button.dart';
import '../../ide/ide_hover.dart';
import '../../kernel/antigravity/agy_runtime.dart';
import '../../l10n/l10n.dart';
import '../../models/codex/codex_quota_format.dart';
import '../../models/upstream.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import 'settings_widgets.dart';

/// An Antigravity CLI upstream's own settings: the CLI installed and kept
/// up to date by the app, the Google account it is signed in with, and its
/// model quota (fetched on demand via `agy --print /usage --output-format json`).
/// Its models are listed once signed in ([onModels]).
class AgySettingsGroup extends StatefulWidget {
  const AgySettingsGroup({super.key, required this.onModels, this.runtime});

  /// The models the account has, listed after signing in, installing, or
  /// on opening.
  final void Function(List<RemoteModel> models) onModels;

  /// This machine's when null.
  final AgyRuntime? runtime;

  @override
  State<AgySettingsGroup> createState() => _AgySettingsGroupState();
}

class _AgySettingsGroupState extends State<AgySettingsGroup> {
  AgyRuntime get _runtime => widget.runtime ?? AgyRuntime.local;

  String? _version;
  String? _latest;
  bool _read = false;
  double? _installing;

  /// Whether signed in, as listing the models said; null when not known.
  bool? _signedIn;
  String? _account;
  int _models = 0;
  bool _busy = false;
  bool _refreshing = false;
  String? _error;

  AgyQuota? _quota;
  bool _refreshingQuota = false;
  String? _quotaError;
  StreamSubscription<AgyQuota?>? _quotaSub;

  /// Completed to give up signing in, while signing in.
  Completer<void>? _cancelSignIn;

  @override
  void initState() {
    super.initState();
    final cached = _runtime.cachedModels;
    if (cached != null && cached.isNotEmpty) {
      _signedIn = true;
      _account = _runtime.signedInAccount;
      _models = cached.length;
    }
    _quota = _runtime.cachedQuota;
    if (widget.runtime == null) {
      _quotaSub = agyLocalQuotaUpdates.listen((quota) {
        if (!mounted) return;
        setState(() {
          _quota = quota;
          if (quota != null) _quotaError = null;
        });
      });
    }
    unawaited(_load());
  }

  List<RemoteModel> _toRemoteModels(List<AgyModel> models) => [
    for (final model in models)
      RemoteModel(
        model.id,
        label: model.label,
        efforts: model.efforts.isEmpty ? null : model.efforts,
        images: true,
      ),
  ];

  Future<void> _load() async {
    try {
      final version = await _runtime.version();
      if (!mounted) return;
      if (version != null && _runtime is AgyCredentialSync) {
        try {
          await (_runtime as AgyCredentialSync).syncCredentials();
        } on Object {
          // Best-effort sync before reading cached account/models.
        }
        if (!mounted) return;
      }
      final cached = _runtime.cachedModels;
      final hasCache = cached != null && cached.isNotEmpty;
      final cachedQuota = _runtime.cachedQuota;
      setState(() {
        _version = version;
        _read = true;
        if (version != null && hasCache) {
          _signedIn = true;
          _account = _runtime.signedInAccount;
          _models = cached.length;
        } else if (version != null) {
          _account = _runtime.signedInAccount;
        }
        if (version != null && cachedQuota != null) {
          _quota = cachedQuota;
        } else if (version != null) {
          _quota = null;
        }
      });
      unawaited(_checkLatest());
      if (version != null) {
        if (hasCache) {
          widget.onModels(_toRemoteModels(cached));
        } else {
          await _list();
        }
      }
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _read = true;
        _error = '$error';
      });
    }
  }

  Future<void> _checkLatest() async {
    try {
      final latest = await _runtime.latestVersion();
      if (mounted) setState(() => _latest = latest);
    } on AgyUnavailable {
      // Offline: the version installed is all that is said.
    }
  }

  Future<void> _list({bool refresh = false}) async {
    if (mounted) {
      setState(() {
        _refreshing = true;
        if (refresh) _error = null;
      });
    }
    try {
      final models = await _runtime.models(refresh: refresh);
      if (!mounted) return;
      setState(() {
        _signedIn = true;
        _account = _runtime.signedInAccount;
        _models = models.length;
        _quota = _runtime.cachedQuota ?? _quota;
        _error = null;
      });
      widget.onModels(_toRemoteModels(models));
    } on AgyUnavailable catch (error) {
      if (!mounted) return;
      setState(() {
        _signedIn = error.signIn ? false : _signedIn;
        if (error.signIn) {
          _account = null;
          _models = 0;
          _quota = null;
          _quotaError = null;
        }
        _error = error.signIn ? null : '$error';
      });
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _refreshQuota() async {
    if (mounted) {
      setState(() {
        _refreshingQuota = true;
        _quotaError = null;
      });
    }
    try {
      final quota = await _runtime.quota(refresh: true);
      if (!mounted) return;
      setState(() {
        _quota = quota;
        _account = _runtime.signedInAccount ?? _account;
        _quotaError = null;
      });
    } on AgyUnavailable catch (error) {
      if (!mounted) return;
      setState(() {
        if (error.signIn) {
          _signedIn = false;
          _account = null;
          _models = 0;
          _quota = null;
          _quotaError = null;
        } else {
          _quotaError = '$error';
        }
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _quotaError = '$error');
    } finally {
      if (mounted) setState(() => _refreshingQuota = false);
    }
  }

  Future<void> _install() async {
    setState(() {
      _installing = 0;
      _error = null;
    });
    try {
      await _runtime.install(
        onProgress: (progress) {
          if (mounted) setState(() => _installing = progress);
        },
      );
      final version = await _runtime.version();
      if (!mounted) return;
      setState(() => _version = version);
      await _list(refresh: true);
    } on Object catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _installing = null);
    }
  }

  Future<void> _sign(bool inside) async {
    final cancel = inside ? Completer<void>() : null;
    setState(() {
      _busy = true;
      _error = null;
      _cancelSignIn = cancel;
    });
    try {
      if (cancel != null) {
        await _runtime.signIn(cancel: cancel.future);
        await _list(refresh: true);
      } else {
        await _runtime.signOut();
        if (mounted) {
          setState(() {
            _signedIn = false;
            _account = null;
            _models = 0;
            _quota = null;
            _quotaError = null;
          });
        }
      }
    } on Object catch (error) {
      // Given up: nothing went wrong.
      if (mounted && !(cancel?.isCompleted ?? false)) {
        setState(() => _error = '$error');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _cancelSignIn = null;
        });
      }
    }
  }

  @override
  void dispose() {
    unawaited(_quotaSub?.cancel());
    if (_cancelSignIn case final cancel? when !cancel.isCompleted) {
      cancel.complete();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final version = _version;
    final latest = _latest;
    final installing = _installing;
    final outdated = version != null && latest != null && latest != version;
    final error = _error;
    return SettingsGroup(
      title: l10n.agyCli,
      description: l10n.agyCliDescription,
      children: [
        SettingsRow(
          label: l10n.agyCli,
          below: [
            Text(
              [
                if (installing != null)
                  l10n.agyInstalling((installing * 100).round())
                else if (version != null)
                  l10n.agyVersion(version)
                else if (_read)
                  l10n.agyNotInstalled,
                if (outdated && installing == null)
                  l10n.agyUpdateAvailable(latest),
              ].join(' · '),
              style: SettingsText.description,
            ),
          ],
          trailing: version == null || outdated
              ? IdeButton(
                  label: version == null ? l10n.agyInstall : l10n.agyUpdate,
                  icon: Codicons.cloudDownload,
                  secondary: version != null,
                  spinning: installing != null,
                  onPressed: installing != null || !_read
                      ? null
                      : () => unawaited(_install()),
                )
              : const SizedBox.shrink(),
        ),
        if (version != null) ...[
          SettingsRow(
            label: l10n.agyAccount,
            description: l10n.agyAccountDescription,
            below: [
              if (_busy && _signedIn != true)
                Text(l10n.agySigningIn, style: SettingsText.description)
              else if (_signedIn case final signedIn?)
                Text(
                  signedIn
                      ? (_account != null && _account!.isNotEmpty
                            ? l10n.agySignedInAs(_account!, _models)
                            : l10n.agySignedIn(_models))
                      : l10n.agyNotSignedIn,
                  style: SettingsText.description.copyWith(
                    color: signedIn ? AppColors.added : null,
                  ),
                )
              else if (_refreshing)
                Text(l10n.agyCheckingAccount, style: SettingsText.description),
              if (error != null)
                SelectableText(
                  error,
                  style: SettingsText.description.copyWith(
                    color: themeColors['errorForeground'],
                  ),
                ),
            ],
            trailing: switch (_cancelSignIn) {
              // Signing in, in the browser: given up here.
              final cancel? => IdeButton(
                label: l10n.commonCancel,
                icon: Codicons.close,
                secondary: true,
                onPressed: cancel.isCompleted
                    ? null
                    : () => setState(cancel.complete),
              ),
              null => SettingsButtons(
                children: [
                  IdeButton(
                    label: l10n.commonRefresh,
                    icon: Codicons.refresh,
                    secondary: true,
                    spinning: _refreshing,
                    onPressed: _busy || _refreshing
                        ? null
                        : () => unawaited(_list(refresh: true)),
                  ),
                  IdeButton(
                    label: _signedIn == true ? l10n.agySignOut : l10n.agySignIn,
                    icon: _signedIn == true
                        ? Codicons.signOut
                        : Codicons.account,
                    secondary: _signedIn == true,
                    spinning: _busy,
                    onPressed: _busy || _refreshing
                        ? null
                        : () => unawaited(_sign(_signedIn != true)),
                  ),
                ],
              ),
            },
          ),
          if (_signedIn == true)
            _AgyQuotaRow(
              quota: _quota,
              refreshing: _refreshingQuota,
              error: _quotaError,
              onRefresh: _busy || _refreshingQuota
                  ? null
                  : () => unawaited(_refreshQuota()),
            ),
        ] else if (error != null)
          SettingsRow(
            label: '',
            below: [
              SelectableText(
                error,
                style: SettingsText.description.copyWith(
                  color: themeColors['errorForeground'],
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// Model quota row inside [AgySettingsGroup]: shows cached/refreshed model
/// group quotas alongside a hoverable explanation of how BaoCode queries them.
class _AgyQuotaRow extends StatelessWidget {
  const _AgyQuotaRow({
    required this.quota,
    required this.refreshing,
    required this.error,
    required this.onRefresh,
  });

  final AgyQuota? quota;
  final bool refreshing;
  final String? error;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final quota = this.quota;
    final now = DateTime.now();

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(l10n.agyQuotaTitle, style: SettingsText.label),
            const _HowWeCheckUsageHint(),
          ],
        ),
        const SizedBox(height: 6),
        if (quota != null && quota.isNotEmpty) ...[
          for (final (i, group) in quota.groups.indexed) ...[
            if (i > 0) const SizedBox(height: 8),
            _AgyQuotaGroupBlock(group: group, now: now),
          ],
          const SizedBox(height: 6),
          Text(
            l10n.modelsQuotaLastUpdated(
              resetTime(quota.fetchedAt.toLocal(), l10n, now: now),
            ),
            style: SettingsText.description.copyWith(
              fontSize: 11.5,
              color: SettingsColors.textTertiary,
            ),
          ),
        ] else if (refreshing)
          Text(l10n.agyQuotaChecking, style: SettingsText.description)
        else if (error == null)
          Text(l10n.agyQuotaNotChecked, style: SettingsText.description),
        if (error case final err?) ...[
          if (quota != null && quota.isNotEmpty) const SizedBox(height: 4),
          SelectableText(
            err,
            maxLines: 3,
            style: SettingsText.description.copyWith(
              color: themeColors['errorForeground'],
            ),
          ),
        ],
      ],
    );

    final trailing = IdeButton(
      label: l10n.commonRefresh,
      icon: Codicons.refresh,
      secondary: true,
      spinning: refreshing,
      onPressed: onRefresh,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: LayoutBuilder(
        builder: (context, constraints) =>
            constraints.maxWidth < SettingsRow.stackBelow
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  body,
                  const SizedBox(height: 12),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: trailing,
                  ),
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: body),
                  const SizedBox(width: 20),
                  trailing,
                ],
              ),
      ),
    );
  }
}

/// Hoverable trigger ("我们怎么查询的用量？" / "How do we check usage?") using
/// [IdeHover] to explain the official CLI `/usage` mechanism.
class _HowWeCheckUsageHint extends StatelessWidget {
  const _HowWeCheckUsageHint();

  static const _command = 'agy --print /usage --output-format json';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return IdeHover(
      compact: false,
      message: l10n.agyQuotaHowWeCheckDetail,
      content: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.agyQuotaHowWeCheck,
                style: TextStyle(
                  color: IdeHoverColors.foreground,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.agyQuotaHowWeCheckDetail,
                style: TextStyle(
                  color: IdeHoverColors.foreground.withValues(alpha: 0.85),
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: IdeHoverColors.codeBlock,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  _command,
                  style: TextStyle(
                    color: IdeHoverColors.foreground,
                    fontFamily: AppFonts.mono,
                    fontFamilyFallback: AppFonts.monoFallbacks,
                    fontSize: 11,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      child: HoverBuilder(
        cursor: SystemMouseCursors.help,
        builder: (context, hovered) {
          final color = hovered
              ? SettingsColors.textPrimary
              : SettingsColors.textTertiary;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: hovered ? SettingsColors.hover : Colors.transparent,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Codicons.question, size: 12.5, color: color),
                const SizedBox(width: 4),
                Text(
                  l10n.agyQuotaHowWeCheck,
                  style: TextStyle(color: color, fontSize: 11.5),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _AgyQuotaGroupBlock extends StatelessWidget {
  const _AgyQuotaGroupBlock({required this.group, required this.now});

  final AgyQuotaGroup group;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    Widget heading = Text(
      group.name,
      style: SettingsText.description.copyWith(
        color: SettingsColors.textPrimary,
        fontWeight: FontWeight.w500,
      ),
    );
    if (group.description case final detail?) {
      heading = IdeHover(message: detail, child: heading);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        heading,
        const SizedBox(height: 2),
        for (final bucket in group.buckets)
          _AgyQuotaBucketLine(bucket: bucket, now: now),
      ],
    );
  }
}

class _AgyQuotaBucketLine extends StatelessWidget {
  const _AgyQuotaBucketLine({required this.bucket, required this.now});

  final AgyQuotaBucket bucket;
  final DateTime now;

  static String _windowLabel(AppLocalizations l10n, AgyQuotaBucket bucket) =>
      switch (bucket.window.toLowerCase().trim()) {
        '5h' || 'five_hour' => l10n.modelsQuotaHours(5),
        'weekly' || '7d' => l10n.modelsQuotaWeek,
        'daily' || '24h' || '1d' => l10n.modelsQuotaDays(1),
        final other when other.isNotEmpty => other,
        _ => bucket.name,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final reset = bucket.resetTime;
    final over = reset != null && !reset.isAfter(now);
    final used = over ? 0.0 : (bucket.usedFraction * 100).clamp(0.0, 100.0);
    final color = used >= 90
        ? themeColors['errorForeground']
        : used >= 70
        ? AppColors.caution
        : AppColors.added;
    final detail = [
      l10n.modelsQuotaUsed(used.round()),
      if (reset != null && !over) quotaResets(l10n, reset, now),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        children: [
          SizedBox(
            width: 56,
            child: Text(
              _windowLabel(l10n, bucket),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SettingsText.description,
            ),
          ),
          Container(
            width: 108,
            height: 4,
            alignment: AlignmentDirectional.centerStart,
            decoration: BoxDecoration(
              color: AppColors.textFaint.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(2),
            ),
            child: FractionallySizedBox(
              widthFactor: used / 100,
              child: Container(
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SettingsText.description,
            ),
          ),
        ],
      ),
    );
  }
}
