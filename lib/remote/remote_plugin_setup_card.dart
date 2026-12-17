import 'dart:async';

import 'package:flutter/material.dart';

import '../chat/panels/panel_card.dart' show DockRadius;
import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../kernel/kernel_types.dart';
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/workbench_theme.dart' show themeColors;
import 'remote_location.dart';
import 'remote_plugin_host.dart';

/// Inline in-conversation setup card for any agent plugin running on a remote
/// SSH/WSL host.
///
/// Shown above the composer when [RemotePluginSetupController] reports a
/// `setupStage` in `{needsInstall, installing, needsSignIn, signingIn, error}`,
/// rendering the plugin's localized label, icon, `setupMessage`, progress bar,
/// and action buttons (`Install`, `Sign in`, `Cancel`, `Retry`).
class RemotePluginSetupCard extends StatefulWidget {
  const RemotePluginSetupCard({
    super.key,
    required this.location,
    required this.model,
    this.onReady,
    this.controller,
    this.manager,
  });

  /// The conversation's working directory (`ssh://<host>/...` for remote).
  final String? location;

  /// The currently selected model ref (`@plugin:<pluginId>/<modelId>`).
  final String? model;

  /// Called when the plugin transitions to [PluginSetupStage.ready] after an
  /// install or sign-in flow so the conversation can retry/resume.
  final VoidCallback? onReady;

  /// Explicit controller override under test.
  final RemotePluginSetupController? controller;

  /// Explicit [KernelPluginManager] override under test.
  final KernelPluginManager? manager;

  /// Resolves the [RemotePluginSetupController] for a remote conversation at
  /// [location] using [model], or `null` for local conversations or non-plugin
  /// models.
  static RemotePluginSetupController? resolveController({
    required String? location,
    required String? model,
    RemotePluginSetupController? controller,
    KernelPluginManager? manager,
  }) {
    if (controller != null) return controller;
    final host = switch (location) {
      final path? => RemoteLocation.hostOf(path),
      null => null,
    };
    if (host == null) return null;
    final parsed = parsePluginModelRef(model);
    if (parsed == null) return null;
    final activeManager = manager ?? KernelPluginManager.current;
    final record =
        activeManager?.findByKernelId(parsed.pluginId) ??
        activeManager?.installedById(parsed.pluginId);
    if (record != null && !record.manifest.supportsRemote) {
      return null;
    }
    return RemotePluginSetups.instance.of(host, record?.id ?? parsed.pluginId);
  }

  static final _setupHealthPattern = RegExp(
    r'not\s+installed|auth(?:entication)?\s+required|login\s+required|'
    r'not\s+(?:authenticated|logged\s+in|signed\s+in)|'
    r'please\s+(?:sign|log)\s+in|sign\s+in\b|logged\s+out',
    caseSensitive: false,
  );

  /// Whether [health] is a remote plugin install/sign-in failure already
  /// surfaced inline by [RemotePluginSetupCard].
  static bool isSetupHealth(KernelHealth health) {
    if (health.status != KernelHealthStatus.failed) return false;
    if (health.missingFolder != null || health.noModel) return false;
    bool matches(String? text) =>
        text != null && text.isNotEmpty && _setupHealthPattern.hasMatch(text);
    return matches(health.message) || matches(health.detail);
  }

  /// Whether an active [RemotePluginSetupCard] takes over for [health] so the
  /// adjacent red `HealthBanner` should be suppressed.
  static bool suppressesHealthBanner(
    KernelHealth health,
    RemotePluginSetupController? controller,
  ) {
    if (controller == null || !controller.showsCard) return false;
    if (health.status != KernelHealthStatus.failed) return false;
    if (health.missingFolder != null || health.noModel) return false;
    if (controller.stage == PluginSetupStage.installing ||
        controller.stage == PluginSetupStage.signingIn) {
      return true;
    }
    return isSetupHealth(health);
  }

  @override
  State<RemotePluginSetupCard> createState() => _RemotePluginSetupCardState();
}

class _RemotePluginSetupCardState extends State<RemotePluginSetupCard> {
  RemotePluginSetupController? _controller;
  int _lastReadyEpoch = 0;

  @override
  void initState() {
    super.initState();
    _syncController();
  }

  @override
  void didUpdateWidget(covariant RemotePluginSetupCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.location != widget.location ||
        oldWidget.model != widget.model ||
        oldWidget.controller != widget.controller ||
        oldWidget.manager != widget.manager) {
      _syncController();
    }
  }

  void _syncController() {
    final next = RemotePluginSetupCard.resolveController(
      location: widget.location,
      model: widget.model,
      controller: widget.controller,
      manager: widget.manager,
    );
    if (!identical(_controller, next)) {
      _controller?.removeListener(_onControllerChanged);
      _controller = next;
      _lastReadyEpoch = next?.readyEpoch ?? 0;
      _controller?.addListener(_onControllerChanged);
    }
    if (next != null) {
      scheduleMicrotask(() {
        if (mounted && identical(_controller, next)) {
          next.ensureChecked();
        }
      });
    }
  }

  void _onControllerChanged() {
    final controller = _controller;
    if (controller == null) return;
    if (controller.readyEpoch > _lastReadyEpoch) {
      _lastReadyEpoch = controller.readyEpoch;
      widget.onReady?.call();
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller?.removeListener(_onControllerChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null || !controller.showsCard) {
      return const SizedBox.shrink();
    }
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    final manager = widget.manager ?? KernelPluginManager.current;
    final record =
        manager?.findByKernelId(controller.pluginId) ??
        manager?.installedById(controller.pluginId);
    final endpoint = manager?.endpointOf(controller.pluginId);
    final pluginLabel =
        record?.manifest.labelFor(locale) ??
        endpoint?.label ??
        controller.pluginId;
    final iconBuilder = endpoint?.iconBuilder;
    final hostName = RemoteLocation.hostName(controller.host.host);
    final muted = TextStyle(color: AppColors.textMuted, fontSize: 12);
    final dotColor = switch (controller.stage) {
      PluginSetupStage.needsInstall ||
      PluginSetupStage.needsSignIn => AppColors.caution,
      PluginSetupStage.installing ||
      PluginSetupStage.signingIn => AppColors.accent,
      PluginSetupStage.error => AppColors.removed,
      _ => AppColors.accent,
    };
    final title = _stageTitle(controller.stage, pluginLabel, hostName, locale);

    return OpticalHoverRim.card(
      borderRadius: BorderRadius.circular(DockRadius.interactive),
      showInnerTopHighlight: true,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      fallbackDecoration: BoxDecoration(
        color: AppColors.bubbleFill,
        borderRadius: BorderRadius.circular(DockRadius.interactive),
        border: Border.all(color: AppColors.partBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              if (iconBuilder != null) ...[
                const SizedBox(width: 8),
                IdeHover(
                  message: pluginLabel,
                  child: iconBuilder(14, AppColors.text),
                ),
              ],
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ..._body(context, controller, pluginLabel, hostName, locale, muted),
        ],
      ),
    );
  }

  List<Widget> _body(
    BuildContext context,
    RemotePluginSetupController controller,
    String pluginLabel,
    String hostName,
    String locale,
    TextStyle muted,
  ) {
    final l10n = context.l10n;
    final error = controller.errorFor(locale);
    final setupMsg = controller.setupMessage?.resolve(locale);
    final hasSetupMsg = setupMsg != null && setupMsg.isNotEmpty;

    switch (controller.stage) {
      case PluginSetupStage.needsInstall:
        return [
          Text(
            hasSetupMsg
                ? setupMsg
                : _defaultInstallHint(pluginLabel, hostName, locale),
            style: muted,
          ),
          if (error != null) _errorText(error),
          const SizedBox(height: 10),
          Row(
            children: [
              const Spacer(),
              IdeButton(
                label: l10n.commonCancel,
                secondary: true,
                onPressed: controller.dismiss,
              ),
              const SizedBox(width: 8),
              IdeButton(
                label: l10n.pluginsInstall,
                icon: Codicons.cloudDownload,
                onPressed: () => unawaited(controller.install()),
              ),
            ],
          ),
        ];

      case PluginSetupStage.installing:
        final progress = controller.progress;
        final percent = progress == null ? null : (progress * 100).round();
        final progressMsg = controller.progressMessage?.resolve(locale);
        final statusText = (progressMsg != null && progressMsg.isNotEmpty)
            ? (percent == null ? progressMsg : '$progressMsg ($percent%)')
            : hasSetupMsg
            ? (percent == null ? setupMsg : '$setupMsg ($percent%)')
            : percent == null
            ? l10n.pluginsInstalling
            : '${l10n.pluginsInstalling} $percent%';
        return [
          Text(statusText, style: muted),
          const SizedBox(height: 8),
          _progressBar(progress),
          const SizedBox(height: 10),
          Row(
            children: [
              const Spacer(),
              IdeButton(
                label: l10n.commonCancel,
                secondary: true,
                onPressed: controller.cancel,
              ),
            ],
          ),
        ];

      case PluginSetupStage.needsSignIn:
        return [
          Text(
            hasSetupMsg
                ? setupMsg
                : _defaultSignInHint(pluginLabel, hostName, locale),
            style: muted,
          ),
          if (error != null) _errorText(error),
          const SizedBox(height: 10),
          Row(
            children: [
              const Spacer(),
              IdeButton(
                label: l10n.commonCancel,
                secondary: true,
                onPressed: controller.dismiss,
              ),
              const SizedBox(width: 8),
              IdeButton(
                label: l10n.pluginsSignIn,
                icon: Codicons.account,
                onPressed: () => unawaited(controller.signIn()),
              ),
            ],
          ),
        ];

      case PluginSetupStage.signingIn:
        final progress = controller.progress;
        final progressMsg = controller.progressMessage?.resolve(locale);
        final statusText = (progressMsg != null && progressMsg.isNotEmpty)
            ? progressMsg
            : hasSetupMsg
            ? setupMsg
            : _defaultSigningInHint(locale);
        return [
          Text(statusText, style: muted),
          const SizedBox(height: 8),
          _progressBar(progress),
          if (error != null) _errorText(error),
          const SizedBox(height: 10),
          Row(
            children: [
              const Spacer(),
              IdeButton(
                label: l10n.commonCancel,
                secondary: true,
                onPressed: controller.cancel,
              ),
            ],
          ),
        ];

      case PluginSetupStage.error:
        final message =
            error ?? (hasSetupMsg ? setupMsg : l10n.pluginsErrorGeneric);
        return [
          _errorText(message, topPadding: 0),
          const SizedBox(height: 10),
          Row(
            children: [
              const Spacer(),
              IdeButton(
                label: l10n.commonCancel,
                secondary: true,
                onPressed: controller.dismiss,
              ),
              const SizedBox(width: 8),
              IdeButton(
                label: l10n.remoteRetry,
                onPressed: () => unawaited(controller.check(force: true)),
              ),
            ],
          ),
        ];

      case PluginSetupStage.idle ||
          PluginSetupStage.checking ||
          PluginSetupStage.ready:
        return const [];
    }
  }

  Widget _progressBar(double? value) => SizedBox(
    height: 4,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: LinearProgressIndicator(
        value: value,
        color: themeColors['progressBar.background'],
        backgroundColor: AppColors.partBorder,
      ),
    ),
  );

  Widget _errorText(String message, {double topPadding = 6}) => Padding(
    padding: EdgeInsets.only(top: topPadding),
    child: SelectableText(
      message,
      style: TextStyle(color: themeColors['errorForeground'], fontSize: 12),
    ),
  );

  static String _lang(String locale) {
    final norm = LocalizedText.normalizeLocale(locale);
    final dash = norm.indexOf('-');
    return dash < 0 ? norm : norm.substring(0, dash);
  }

  static String _stageTitle(
    PluginSetupStage stage,
    String label,
    String host,
    String locale,
  ) {
    final lang = _lang(locale);
    return switch (stage) {
      PluginSetupStage.needsInstall => switch (lang) {
        'zh' => '在 $host 上安装 $label',
        'vi' => 'Cài đặt $label trên $host',
        _ => 'Install $label on $host',
      },
      PluginSetupStage.installing => switch (lang) {
        'zh' => '正在 $host 上安装 $label',
        'vi' => 'Đang cài đặt $label trên $host',
        _ => 'Installing $label on $host',
      },
      PluginSetupStage.needsSignIn ||
      PluginSetupStage.signingIn => switch (lang) {
        'zh' => '在 $host 上登录 $label',
        'vi' => 'Đăng nhập $label trên $host',
        _ => 'Sign in to $label on $host',
      },
      PluginSetupStage.error => switch (lang) {
        'zh' => '$host 上的 $label 不可用',
        'vi' => '$label trên $host không khả dụng',
        _ => '$label on $host is unavailable',
      },
      _ => '',
    };
  }

  static String _defaultInstallHint(
    String label,
    String host,
    String locale,
  ) => switch (_lang(locale)) {
    'zh' => '$host 上尚未安装 $label。将先尝试远程直连下载，若不可达则由本机下载并上传。',
    'vi' =>
      '$label chưa được cài đặt trên $host. Hệ thống sẽ thử tải trực tiếp trên máy chủ trước, sau đó tự động tải từ máy này và tải lên nếu không kết nối được.',
    _ =>
      '$label is not installed on $host. It tries a direct download on the host first, and falls back to downloading here and uploading if unreachable.',
  };

  static String _defaultSignInHint(String label, String host, String locale) =>
      switch (_lang(locale)) {
        'zh' => '$host 上的 $label 尚未登录。请先完成登录以继续。',
        'vi' => '$label trên $host chưa đăng nhập. Hãy đăng nhập để tiếp tục.',
        _ => '$label on $host is not signed in yet. Sign in to continue.',
      };

  static String _defaultSigningInHint(String locale) => switch (_lang(locale)) {
    'zh' => '正在等待完成登录…',
    'vi' => 'Đang chờ hoàn tất đăng nhập…',
    _ => 'Waiting for sign-in to complete…',
  };
}
