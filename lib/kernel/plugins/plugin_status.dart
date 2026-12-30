import 'package:flutter/foundation.dart' show immutable, listEquals;

import '../kernel_types.dart';
import 'plugin_manifest.dart' show LocalizedText;

/// Visual emphasis of a plugin action button.
enum PluginActionStyle {
  standard('default'),
  primary('primary'),
  danger('danger');

  const PluginActionStyle(this.jsonName);

  final String jsonName;

  static PluginActionStyle parse(Object? raw) => switch (raw) {
    'primary' => PluginActionStyle.primary,
    'danger' => PluginActionStyle.danger,
    _ => PluginActionStyle.standard,
  };
}

/// Semantic tone for a [PluginStatusBadge].
enum PluginBadgeTone {
  neutral,
  success,
  warning,
  error,
  accent;

  static PluginBadgeTone parse(Object? raw) =>
      raw is String ? (values.asNameMap()[raw] ?? neutral) : neutral;
}

/// Semantic tone for a [PluginStatusBanner].
enum PluginBannerTone {
  info,
  success,
  warning,
  error;

  static PluginBannerTone parse(Object? raw) =>
      raw is String ? (values.asNameMap()[raw] ?? info) : info;
}

/// Setup lifecycle stage reported by [PluginStatusPanel] (and rendered by
/// `RemotePluginSetupCard` when a remote plugin needs installation or sign-in).
enum PluginSetupStage {
  idle,
  checking,
  needsInstall,
  installing,
  needsSignIn,
  signingIn,
  ready,
  error;

  static PluginSetupStage? parse(Object? raw) =>
      raw is String ? values.asNameMap()[raw] : null;
}

/// A clickable action declared in a plugin manifest or dynamic status panel.
@immutable
class PluginActionSpec {
  const PluginActionSpec({
    required this.id,
    required this.label,
    this.icon,
    this.style = PluginActionStyle.standard,
    this.confirm,
    this.disabled = false,
    this.busyLabel,
  });

  factory PluginActionSpec.fromJson(
    Map<Object?, Object?> json, {
    Map<String, Map<String, String>> locales = const {},
  }) {
    final id = _optionalNonEmpty(json['id']);
    if (id == null) {
      throw const FormatException('Plugin action "id" must be non-empty.');
    }
    final label = LocalizedText.parse(json['label'], locales: locales);
    if (label.isEmpty) {
      throw FormatException('Plugin action "$id" must declare a "label".');
    }
    return PluginActionSpec(
      id: id,
      label: label,
      icon: _optionalNonEmpty(json['icon']),
      style: PluginActionStyle.parse(json['style']),
      confirm: LocalizedText.parseOptional(json['confirm'], locales: locales),
      disabled: json['disabled'] == true,
      busyLabel: LocalizedText.parseOptional(
        json['busyLabel'],
        locales: locales,
      ),
    );
  }

  static PluginActionSpec? tryFromJson(
    Object? raw, {
    Map<String, Map<String, String>> locales = const {},
  }) {
    if (raw is! Map) return null;
    try {
      return PluginActionSpec.fromJson(raw, locales: locales);
    } on FormatException {
      return null;
    }
  }

  final String id;
  final LocalizedText label;
  final String? icon;
  final PluginActionStyle style;
  final LocalizedText? confirm;
  final bool disabled;
  final LocalizedText? busyLabel;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label.toJson(),
    'icon': ?icon,
    if (style != PluginActionStyle.standard) 'style': style.jsonName,
    if (confirm case final c?) 'confirm': c.toJson(),
    if (disabled) 'disabled': true,
    if (busyLabel case final b?) 'busyLabel': b.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is PluginActionSpec &&
      other.id == id &&
      other.label == label &&
      other.icon == icon &&
      other.style == style &&
      other.confirm == confirm &&
      other.disabled == disabled &&
      other.busyLabel == busyLabel;

  @override
  int get hashCode =>
      Object.hash(id, label, icon, style, confirm, disabled, busyLabel);
}

/// One quota window (e.g. `5h` or `weekly`) inside a [PluginQuotaGroup].
@immutable
class PluginQuotaBucket {
  const PluginQuotaBucket({
    required this.id,
    required this.window,
    required this.name,
    required this.remainingFraction,
    this.resetTime,
    this.description,
  });

  factory PluginQuotaBucket.fromJson(Map<Object?, Object?> json) {
    final id = _optionalNonEmpty(json['id']) ?? '';
    final window = _optionalNonEmpty(json['window']) ?? id;
    final name = LocalizedText.parse(json['name']);
    final remaining = switch (json['remainingFraction']) {
      final num n when !n.isNaN => n.toDouble().clamp(0.0, 1.0),
      _ => 0.0,
    };
    return PluginQuotaBucket(
      id: id,
      window: window,
      name: name.isEmpty ? LocalizedText.plain(window) : name,
      remainingFraction: remaining,
      resetTime: _optionalNonEmpty(json['resetTime']),
      description: LocalizedText.parseOptional(json['description']),
    );
  }

  final String id;
  final String window;
  final LocalizedText name;

  /// Remaining fraction in `[0.0, 1.0]`.
  final double remainingFraction;

  /// Optional ISO-8601 timestamp or human-readable reset time.
  final String? resetTime;
  final LocalizedText? description;

  /// Consumed fraction in `[0.0, 1.0]`.
  double get usedFraction => (1.0 - remainingFraction).clamp(0.0, 1.0);

  DateTime? get resetDateTime =>
      resetTime == null ? null : DateTime.tryParse(resetTime!);

  Map<String, Object?> toJson() => {
    'id': id,
    'window': window,
    'name': name.toJson(),
    'remainingFraction': remainingFraction,
    'resetTime': ?resetTime,
    if (description case final d?) 'description': d.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is PluginQuotaBucket &&
      other.id == id &&
      other.window == window &&
      other.name == name &&
      other.remainingFraction == remainingFraction &&
      other.resetTime == resetTime &&
      other.description == description;

  @override
  int get hashCode =>
      Object.hash(id, window, name, remainingFraction, resetTime, description);
}

/// Logical grouping of [PluginQuotaBucket]s (e.g. a model family or tier).
@immutable
class PluginQuotaGroup {
  const PluginQuotaGroup({
    required this.name,
    this.description,
    this.buckets = const [],
  });

  factory PluginQuotaGroup.fromJson(Map<Object?, Object?> json) =>
      PluginQuotaGroup(
        name: LocalizedText.parse(json['name']),
        description: LocalizedText.parseOptional(json['description']),
        buckets: [
          for (final item in (json['buckets'] as List?) ?? const [])
            if (item is Map) PluginQuotaBucket.fromJson(item),
        ],
      );

  final LocalizedText name;
  final LocalizedText? description;
  final List<PluginQuotaBucket> buckets;

  Map<String, Object?> toJson() => {
    'name': name.toJson(),
    if (description case final d?) 'description': d.toJson(),
    'buckets': [for (final bucket in buckets) bucket.toJson()],
  };

  @override
  bool operator ==(Object other) =>
      other is PluginQuotaGroup &&
      other.name == name &&
      other.description == description &&
      listEquals(other.buckets, buckets);

  @override
  int get hashCode => Object.hash(name, description, Object.hashAll(buckets));
}

/// Full quota snapshot returned by `plugin/quota` or `plugin/quotaUpdated`.
@immutable
class PluginQuotaSnapshot {
  const PluginQuotaSnapshot({
    this.account,
    this.updatedAt,
    this.groups = const [],
  });

  factory PluginQuotaSnapshot.fromJson(Map<Object?, Object?> json) {
    final updatedAt = switch (json['updatedAt']) {
      final num n => n.toInt(),
      final String iso => DateTime.tryParse(iso)?.millisecondsSinceEpoch,
      _ => null,
    };
    return PluginQuotaSnapshot(
      account: _optionalNonEmpty(json['account']),
      updatedAt: updatedAt,
      groups: [
        for (final item in (json['groups'] as List?) ?? const [])
          if (item is Map) PluginQuotaGroup.fromJson(item),
      ],
    );
  }

  static PluginQuotaSnapshot? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    return PluginQuotaSnapshot.fromJson(raw);
  }

  final String? account;

  /// Epoch milliseconds when this snapshot was collected.
  final int? updatedAt;
  final List<PluginQuotaGroup> groups;

  DateTime? get updatedAtDateTime => updatedAt == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(updatedAt!);

  Map<String, Object?> toJson() => {
    'account': ?account,
    'updatedAt': ?updatedAt,
    'groups': [for (final group in groups) group.toJson()],
  };

  @override
  bool operator ==(Object other) =>
      other is PluginQuotaSnapshot &&
      other.account == account &&
      other.updatedAt == updatedAt &&
      listEquals(other.groups, groups);

  @override
  int get hashCode => Object.hash(account, updatedAt, Object.hashAll(groups));
}

/// Small pill badge shown on a status card or row.
@immutable
class PluginStatusBadge {
  const PluginStatusBadge({
    required this.label,
    this.tone = PluginBadgeTone.neutral,
  });

  factory PluginStatusBadge.fromJson(Map<Object?, Object?> json) =>
      PluginStatusBadge(
        label: LocalizedText.parse(json['label']),
        tone: PluginBadgeTone.parse(json['tone']),
      );

  final LocalizedText label;
  final PluginBadgeTone tone;

  Map<String, Object?> toJson() => {
    'label': label.toJson(),
    if (tone != PluginBadgeTone.neutral) 'tone': tone.name,
  };

  @override
  bool operator ==(Object other) =>
      other is PluginStatusBadge && other.label == label && other.tone == tone;

  @override
  int get hashCode => Object.hash(label, tone);
}

/// One label/value row inside a [PluginStatusCard].
@immutable
class PluginStatusRow {
  const PluginStatusRow({
    required this.label,
    required this.value,
    this.badge,
    this.monospace = false,
    this.copyValue,
    this.action,
  });

  factory PluginStatusRow.fromJson(Map<Object?, Object?> json) =>
      PluginStatusRow(
        label: LocalizedText.parse(json['label']),
        value: LocalizedText.parse(json['value']),
        badge: switch (json['badge']) {
          final Map m => PluginStatusBadge.fromJson(m),
          _ => null,
        },
        monospace: json['monospace'] == true,
        copyValue: json['copyValue'] is String
            ? json['copyValue']! as String
            : null,
        action: PluginActionSpec.tryFromJson(json['action']),
      );

  final LocalizedText label;
  final LocalizedText value;
  final PluginStatusBadge? badge;
  final bool monospace;
  final String? copyValue;
  final PluginActionSpec? action;

  Map<String, Object?> toJson() => {
    'label': label.toJson(),
    'value': value.toJson(),
    if (badge case final b?) 'badge': b.toJson(),
    if (monospace) 'monospace': true,
    'copyValue': ?copyValue,
    if (action case final a?) 'action': a.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is PluginStatusRow &&
      other.label == label &&
      other.value == value &&
      other.badge == badge &&
      other.monospace == monospace &&
      other.copyValue == copyValue &&
      other.action == action;

  @override
  int get hashCode =>
      Object.hash(label, value, badge, monospace, copyValue, action);
}

/// Notice banner inside a [PluginStatusCard].
@immutable
class PluginStatusBanner {
  const PluginStatusBanner({
    this.tone = PluginBannerTone.info,
    this.title,
    required this.message,
    this.actions = const [],
  });

  factory PluginStatusBanner.fromJson(Map<Object?, Object?> json) =>
      PluginStatusBanner(
        tone: PluginBannerTone.parse(json['tone']),
        title: LocalizedText.parseOptional(json['title']),
        message: LocalizedText.parse(json['message']),
        actions: [
          for (final item in (json['actions'] as List?) ?? const [])
            ?PluginActionSpec.tryFromJson(item),
        ],
      );

  final PluginBannerTone tone;
  final LocalizedText? title;
  final LocalizedText message;
  final List<PluginActionSpec> actions;

  Map<String, Object?> toJson() => {
    'tone': tone.name,
    if (title case final t?) 'title': t.toJson(),
    'message': message.toJson(),
    if (actions.isNotEmpty) 'actions': [for (final a in actions) a.toJson()],
  };

  @override
  bool operator ==(Object other) =>
      other is PluginStatusBanner &&
      other.tone == tone &&
      other.title == title &&
      other.message == message &&
      listEquals(other.actions, actions);

  @override
  int get hashCode =>
      Object.hash(tone, title, message, Object.hashAll(actions));
}

/// Progress indicator displayed inside a [PluginStatusCard].
@immutable
class PluginStatusProgress {
  const PluginStatusProgress({this.value, this.label});

  factory PluginStatusProgress.fromJson(Map<Object?, Object?> json) =>
      PluginStatusProgress(
        value: switch (json['value']) {
          final num n when !n.isNaN => n.toDouble().clamp(0.0, 1.0),
          _ => null,
        },
        label: LocalizedText.parseOptional(json['label']),
      );

  /// Fractional progress in `[0.0, 1.0]`, or null for indeterminate.
  final double? value;
  final LocalizedText? label;

  Map<String, Object?> toJson() => {
    'value': ?value,
    if (label case final l?) 'label': l.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is PluginStatusProgress &&
      other.value == value &&
      other.label == label;

  @override
  int get hashCode => Object.hash(value, label);
}

/// One structured card in a [PluginStatusPanel].
@immutable
class PluginStatusCard {
  const PluginStatusCard({
    required this.id,
    required this.title,
    this.subtitle,
    this.badge,
    this.rows = const [],
    this.quotaGroups = const [],
    this.progress,
    this.actions = const [],
    this.banner,
  });

  factory PluginStatusCard.fromJson(Map<Object?, Object?> json) =>
      PluginStatusCard(
        id: _optionalNonEmpty(json['id']) ?? '',
        title: LocalizedText.parse(json['title']),
        subtitle: LocalizedText.parseOptional(json['subtitle']),
        badge: switch (json['badge']) {
          final Map m => PluginStatusBadge.fromJson(m),
          _ => null,
        },
        rows: [
          for (final item in (json['rows'] as List?) ?? const [])
            if (item is Map) PluginStatusRow.fromJson(item),
        ],
        quotaGroups: [
          for (final item in (json['quotaGroups'] as List?) ?? const [])
            if (item is Map) PluginQuotaGroup.fromJson(item),
        ],
        progress: switch (json['progress']) {
          final Map m => PluginStatusProgress.fromJson(m),
          _ => null,
        },
        actions: [
          for (final item in (json['actions'] as List?) ?? const [])
            ?PluginActionSpec.tryFromJson(item),
        ],
        banner: switch (json['banner']) {
          final Map m => PluginStatusBanner.fromJson(m),
          _ => null,
        },
      );

  final String id;
  final LocalizedText title;
  final LocalizedText? subtitle;
  final PluginStatusBadge? badge;
  final List<PluginStatusRow> rows;
  final List<PluginQuotaGroup> quotaGroups;
  final PluginStatusProgress? progress;
  final List<PluginActionSpec> actions;
  final PluginStatusBanner? banner;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title.toJson(),
    if (subtitle case final s?) 'subtitle': s.toJson(),
    if (badge case final b?) 'badge': b.toJson(),
    if (rows.isNotEmpty) 'rows': [for (final r in rows) r.toJson()],
    if (quotaGroups.isNotEmpty)
      'quotaGroups': [for (final g in quotaGroups) g.toJson()],
    if (progress case final p?) 'progress': p.toJson(),
    if (actions.isNotEmpty) 'actions': [for (final a in actions) a.toJson()],
    if (banner case final bn?) 'banner': bn.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is PluginStatusCard &&
      other.id == id &&
      other.title == title &&
      other.subtitle == subtitle &&
      other.badge == badge &&
      listEquals(other.rows, rows) &&
      listEquals(other.quotaGroups, quotaGroups) &&
      other.progress == progress &&
      listEquals(other.actions, actions) &&
      other.banner == banner;

  @override
  int get hashCode => Object.hash(
    id,
    title,
    subtitle,
    badge,
    Object.hashAll(rows),
    Object.hashAll(quotaGroups),
    progress,
    Object.hashAll(actions),
    banner,
  );
}

/// Dynamic status dashboard returned by `plugin/status` or `plugin/statusUpdated`.
@immutable
class PluginStatusPanel {
  const PluginStatusPanel({
    this.setupStage,
    this.setupMessage,
    this.cards = const [],
    this.account,
    this.version,
    this.latestVersion,
  });

  factory PluginStatusPanel.fromJson(Map<Object?, Object?> json) =>
      PluginStatusPanel(
        setupStage: PluginSetupStage.parse(json['setupStage']),
        setupMessage: LocalizedText.parseOptional(json['setupMessage']),
        cards: [
          for (final item in (json['cards'] as List?) ?? const [])
            if (item is Map) PluginStatusCard.fromJson(item),
        ],
        account: _optionalNonEmpty(json['account']),
        version: _optionalNonEmpty(json['version']),
        latestVersion: _optionalNonEmpty(json['latestVersion']),
      );

  static PluginStatusPanel? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    return PluginStatusPanel.fromJson(raw);
  }

  final PluginSetupStage? setupStage;
  final LocalizedText? setupMessage;
  final List<PluginStatusCard> cards;
  final String? account;
  final String? version;
  final String? latestVersion;

  bool get isEmpty =>
      cards.isEmpty && setupStage == null && setupMessage == null;

  Map<String, Object?> toJson() => {
    if (setupStage case final stage?) 'setupStage': stage.name,
    if (setupMessage case final msg?) 'setupMessage': msg.toJson(),
    'cards': [for (final card in cards) card.toJson()],
    'account': ?account,
    'version': ?version,
    'latestVersion': ?latestVersion,
  };

  @override
  bool operator ==(Object other) =>
      other is PluginStatusPanel &&
      other.setupStage == setupStage &&
      other.setupMessage == setupMessage &&
      listEquals(other.cards, cards) &&
      other.account == account &&
      other.version == version &&
      other.latestVersion == latestVersion;

  @override
  int get hashCode => Object.hash(
    setupStage,
    setupMessage,
    Object.hashAll(cards),
    account,
    version,
    latestVersion,
  );
}

/// Outcome returned by `plugin/action`.
@immutable
class PluginActionResult {
  const PluginActionResult({
    required this.ok,
    this.message,
    this.openUrl,
    this.refreshStatus = false,
    this.refreshModels = false,
    this.refreshQuota = false,
    this.data,
  });

  factory PluginActionResult.fromJson(Map<Object?, Object?> json) =>
      PluginActionResult(
        ok: json['ok'] == true,
        message: LocalizedText.parseOptional(json['message']),
        openUrl: _optionalNonEmpty(json['openUrl']),
        refreshStatus: json['refreshStatus'] == true,
        refreshModels: json['refreshModels'] == true,
        refreshQuota: json['refreshQuota'] == true,
        data: json['data'],
      );

  final bool ok;
  final LocalizedText? message;
  final String? openUrl;
  final bool refreshStatus;
  final bool refreshModels;
  final bool refreshQuota;
  final Object? data;

  Map<String, Object?> toJson() => {
    'ok': ok,
    if (message case final m?) 'message': m.toJson(),
    'openUrl': ?openUrl,
    if (refreshStatus) 'refreshStatus': true,
    if (refreshModels) 'refreshModels': true,
    if (refreshQuota) 'refreshQuota': true,
    if (data != null) 'data': data,
  };
}

/// One load-balancing strategy option declared by a multi-account plugin
/// (either built-in declarative or plugin-custom).
@immutable
class PluginAccountBalanceOption {
  const PluginAccountBalanceOption({
    required this.id,
    required this.label,
    this.description,
    this.custom = false,
  });

  factory PluginAccountBalanceOption.fromJson(
    Map<Object?, Object?> json, {
    Map<String, Map<String, String>> locales = const {},
  }) {
    final id = _optionalNonEmpty(json['id']);
    if (id == null) {
      throw const FormatException('Balance strategy "id" must be non-empty.');
    }
    final label = LocalizedText.parse(json['label'], locales: locales);
    return PluginAccountBalanceOption(
      id: id,
      label: label.isEmpty ? LocalizedText.plain(id) : label,
      description: LocalizedText.parseOptional(
        json['description'],
        locales: locales,
      ),
      custom: json['custom'] == true,
    );
  }

  static PluginAccountBalanceOption? tryFromJson(
    Object? raw, {
    Map<String, Map<String, String>> locales = const {},
  }) {
    if (raw is! Map) return null;
    try {
      return PluginAccountBalanceOption.fromJson(raw, locales: locales);
    } on FormatException {
      return null;
    }
  }

  final String id;
  final LocalizedText label;
  final LocalizedText? description;
  final bool custom;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label.toJson(),
    if (description case final d?) 'description': d.toJson(),
    if (custom) 'custom': true,
  };

  @override
  bool operator ==(Object other) =>
      other is PluginAccountBalanceOption &&
      other.id == id &&
      other.label == label &&
      other.description == description &&
      other.custom == custom;

  @override
  int get hashCode => Object.hash(id, label, description, custom);
}

/// Built-in declarative balance strategy metadata shared with the TS SDK.
const Map<String, PluginAccountBalanceOption>
builtinPluginAccountBalanceOptions = {
  'manual': PluginAccountBalanceOption(
    id: 'manual',
    label: LocalizedText({'en': 'Manual', 'zh': '手动指定', 'vi': 'Thủ công'}),
    description: LocalizedText({
      'en':
          'Always use the selected active account without automatic switching.',
      'zh': '始终使用当前手动选中的账号，不自动切换。',
      'vi': 'Luôn dùng tài khoản đang chọn mà không tự động chuyển.',
    }),
  ),
  'fill-first': PluginAccountBalanceOption(
    id: 'fill-first',
    label: LocalizedText({
      'en': 'Fill first',
      'zh': '优先用完第一个',
      'vi': 'Dùng hết tài khoản đầu',
    }),
    description: LocalizedText({
      'en': 'Use the first available account in order until it hits its limit, then move to the next.',
      'zh': '按顺序优先使用第一个可用账号，达到限额后再切换到下一个。',
      'vi': 'Dùng tài khoản khả dụng đầu tiên theo thứ tự cho tới khi hết hạn mức rồi chuyển sang tài khoản tiếp theo.',
    }),
  ),
  'round-robin': PluginAccountBalanceOption(
    id: 'round-robin',
    label: LocalizedText({
      'en': 'Round robin',
      'zh': '轮询分配',
      'vi': 'Xoay vòng',
    }),
    description: LocalizedText({
      'en': 'Assign each new conversation to the next enabled account and keep it sticky.',
      'zh': '为每个新对话轮流分配下一个可用账号，并在同一对话内保持粘性。',
      'vi': 'Gán mỗi cuộc trò chuyện mới cho tài khoản khả dụng tiếp theo và giữ cố định trong phiên.',
    }),
  ),
  'most-remaining': PluginAccountBalanceOption(
    id: 'most-remaining',
    label: LocalizedText({
      'en': 'Most remaining',
      'zh': '剩余额度最多',
      'vi': 'Còn nhiều hạn mức nhất',
    }),
    description: LocalizedText({
      'en': 'Pick the enabled account with the highest remaining quota for each new conversation.',
      'zh': '为每个新对话优先选择当前剩余额度最高的可用账号。',
      'vi': 'Chọn tài khoản khả dụng còn nhiều hạn mức nhất cho mỗi cuộc trò chuyện mới.',
    }),
  ),
};

/// Declarative multi-account configuration block in `package.json` under
/// `baocode.accounts`.
@immutable
class PluginAccountsManifest {
  const PluginAccountsManifest({
    this.strategies = const ['manual'],
    this.customStrategies = const [],
    this.defaultStrategy,
    this.canToggle = true,
    this.canActivate = true,
    this.canRename = false,
    this.canReorder = false,
    this.supportsConcurrent = false,
  });

  factory PluginAccountsManifest.fromJson(
    Map<Object?, Object?> json, {
    Map<String, Map<String, String>> locales = const {},
  }) {
    final strategies = <String>[];
    if (json['strategies'] is List) {
      for (final item in json['strategies']! as List) {
        if (item is String &&
            item.trim().isNotEmpty &&
            !strategies.contains(item.trim())) {
          strategies.add(item.trim());
        }
      }
    }
    final customStrategies = <PluginAccountBalanceOption>[];
    if (json['customStrategies'] is List) {
      for (final item in json['customStrategies']! as List) {
        if (item is Map) {
          final opt = PluginAccountBalanceOption.tryFromJson(
            item,
            locales: locales,
          );
          if (opt != null) {
            customStrategies.add(
              PluginAccountBalanceOption(
                id: opt.id,
                label: opt.label,
                description: opt.description,
                custom: true,
              ),
            );
          }
        }
      }
    }
    return PluginAccountsManifest(
      strategies: strategies.isEmpty
          ? const ['manual']
          : List.unmodifiable(strategies),
      customStrategies: customStrategies.isEmpty
          ? const []
          : List.unmodifiable(customStrategies),
      defaultStrategy: _optionalNonEmpty(json['defaultStrategy']),
      canToggle: json['canToggle'] != false,
      canActivate: json['canActivate'] != false,
      canRename: json['canRename'] == true,
      canReorder: json['canReorder'] == true,
      supportsConcurrent: json['supportsConcurrent'] == true,
    );
  }

  static PluginAccountsManifest? tryFromJson(
    Object? raw, {
    Map<String, Map<String, String>> locales = const {},
  }) {
    if (raw is! Map) return null;
    return PluginAccountsManifest.fromJson(raw, locales: locales);
  }

  final List<String> strategies;
  final List<PluginAccountBalanceOption> customStrategies;
  final String? defaultStrategy;
  final bool canToggle;
  final bool canActivate;
  final bool canRename;
  final bool canReorder;
  final bool supportsConcurrent;

  /// Resolved strategy options combining declared built-ins and custom options.
  List<PluginAccountBalanceOption> get resolvedBalanceOptions {
    final seen = <String>{};
    final out = <PluginAccountBalanceOption>[];
    for (final id in strategies) {
      if (!seen.add(id)) continue;
      out.add(
        builtinPluginAccountBalanceOptions[id] ??
            PluginAccountBalanceOption(id: id, label: LocalizedText.plain(id)),
      );
    }
    for (final custom in customStrategies) {
      if (!seen.add(custom.id)) continue;
      out.add(custom);
    }
    if (out.isEmpty) {
      out.add(builtinPluginAccountBalanceOptions['manual']!);
    }
    return out;
  }

  Map<String, Object?> toJson() => {
    if (strategies.isNotEmpty) 'strategies': strategies,
    if (customStrategies.isNotEmpty)
      'customStrategies': [for (final s in customStrategies) s.toJson()],
    'defaultStrategy': ?defaultStrategy,
    if (!canToggle) 'canToggle': false,
    if (!canActivate) 'canActivate': false,
    if (canRename) 'canRename': true,
    if (canReorder) 'canReorder': true,
    if (supportsConcurrent) 'supportsConcurrent': true,
  };

  @override
  bool operator ==(Object other) =>
      other is PluginAccountsManifest &&
      listEquals(other.strategies, strategies) &&
      listEquals(other.customStrategies, customStrategies) &&
      other.defaultStrategy == defaultStrategy &&
      other.canToggle == canToggle &&
      other.canActivate == canActivate &&
      other.canRename == canRename &&
      other.canReorder == canReorder &&
      other.supportsConcurrent == supportsConcurrent;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(strategies),
    Object.hashAll(customStrategies),
    defaultStrategy,
    canToggle,
    canActivate,
    canRename,
    canReorder,
    supportsConcurrent,
  );
}

/// Lifecycle/availability hint for one account in a [PluginAccountsSnapshot].
enum PluginAccountStatus {
  ready,
  limited,
  signedOut,
  error;

  static PluginAccountStatus? parse(Object? raw) =>
      raw is String ? values.asNameMap()[raw] : null;
}

/// One managed account reported by a multi-account kernel plugin.
@immutable
class PluginAccountInfo {
  const PluginAccountInfo({
    required this.id,
    required this.label,
    this.email,
    this.plan,
    this.enabled = true,
    this.active = false,
    this.quotaGroups = const [],
    this.quotaUpdatedAt,
    this.limitedUntil,
    this.error,
    this.status,
  });

  factory PluginAccountInfo.fromJson(Map<Object?, Object?> json) =>
      PluginAccountInfo(
        id: _optionalNonEmpty(json['id']) ?? '',
        label:
            _optionalNonEmpty(json['label']) ??
            _optionalNonEmpty(json['email']) ??
            _optionalNonEmpty(json['id']) ??
            '',
        email: _optionalNonEmpty(json['email']),
        plan: _optionalNonEmpty(json['plan']),
        enabled: json['enabled'] != false,
        active: json['active'] == true,
        quotaGroups: [
          for (final item in (json['quotaGroups'] as List?) ?? const [])
            if (item is Map) PluginQuotaGroup.fromJson(item),
        ],
        quotaUpdatedAt: json['quotaUpdatedAt'] is num
            ? (json['quotaUpdatedAt']! as num).toInt()
            : null,
        limitedUntil: json['limitedUntil'] is num
            ? (json['limitedUntil']! as num).toInt()
            : null,
        error: _optionalNonEmpty(json['error']),
        status: PluginAccountStatus.parse(json['status']),
      );

  final String id;
  final String label;
  final String? email;
  final String? plan;
  final bool enabled;
  final bool active;
  final List<PluginQuotaGroup> quotaGroups;
  final int? quotaUpdatedAt;
  final int? limitedUntil;
  final String? error;
  final PluginAccountStatus? status;

  DateTime? get limitedUntilDateTime => limitedUntil == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(limitedUntil!, isUtc: true);

  DateTime? get quotaUpdatedAtDateTime => quotaUpdatedAt == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(quotaUpdatedAt!, isUtc: true);

  PluginQuotaSnapshot? get quotaSnapshot => quotaGroups.isEmpty
      ? null
      : PluginQuotaSnapshot(
          account: email ?? label,
          updatedAt: quotaUpdatedAt,
          groups: quotaGroups,
        );

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'email': ?email,
    'plan': ?plan,
    'enabled': enabled,
    if (active) 'active': true,
    if (quotaGroups.isNotEmpty)
      'quotaGroups': [for (final g in quotaGroups) g.toJson()],
    'quotaUpdatedAt': ?quotaUpdatedAt,
    'limitedUntil': ?limitedUntil,
    'error': ?error,
    if (status case final s?) 'status': s.name,
  };

  @override
  bool operator ==(Object other) =>
      other is PluginAccountInfo &&
      other.id == id &&
      other.label == label &&
      other.email == email &&
      other.plan == plan &&
      other.enabled == enabled &&
      other.active == active &&
      listEquals(other.quotaGroups, quotaGroups) &&
      other.quotaUpdatedAt == quotaUpdatedAt &&
      other.limitedUntil == limitedUntil &&
      other.error == error &&
      other.status == status;

  @override
  int get hashCode => Object.hash(
    id,
    label,
    email,
    plan,
    enabled,
    active,
    Object.hashAll(quotaGroups),
    quotaUpdatedAt,
    limitedUntil,
    error,
    status,
  );
}

/// Full multi-account snapshot returned by `plugin/accounts` or
/// `plugin/accountsUpdated`.
@immutable
class PluginAccountsSnapshot {
  const PluginAccountsSnapshot({
    this.accounts = const [],
    this.activeAccountId,
    this.balanceStrategy = 'manual',
    this.balanceOptions = const [],
    this.canToggle,
    this.canActivate,
    this.canRename,
    this.canReorder,
    this.supportsConcurrent,
    this.updatedAt,
  });

  factory PluginAccountsSnapshot.fromJson(
    Map<Object?, Object?> json,
  ) => PluginAccountsSnapshot(
    accounts: [
      for (final item in (json['accounts'] as List?) ?? const [])
        if (item is Map) PluginAccountInfo.fromJson(item),
    ],
    activeAccountId: _optionalNonEmpty(json['activeAccountId']),
    balanceStrategy: _optionalNonEmpty(json['balanceStrategy']) ?? 'manual',
    balanceOptions: [
      for (final item in (json['balanceOptions'] as List?) ?? const [])
        ?PluginAccountBalanceOption.tryFromJson(item),
    ],
    canToggle: json['canToggle'] is bool ? json['canToggle']! as bool : null,
    canActivate: json['canActivate'] is bool
        ? json['canActivate']! as bool
        : null,
    canRename: json['canRename'] is bool ? json['canRename']! as bool : null,
    canReorder: json['canReorder'] is bool ? json['canReorder']! as bool : null,
    supportsConcurrent: json['supportsConcurrent'] is bool
        ? json['supportsConcurrent']! as bool
        : null,
    updatedAt: json['updatedAt'] is num
        ? (json['updatedAt']! as num).toInt()
        : null,
  );

  static PluginAccountsSnapshot? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    if (raw['accounts'] is! List) return null;
    return PluginAccountsSnapshot.fromJson(raw);
  }

  final List<PluginAccountInfo> accounts;
  final String? activeAccountId;
  final String balanceStrategy;
  final List<PluginAccountBalanceOption> balanceOptions;
  final bool? canToggle;
  final bool? canActivate;
  final bool? canRename;
  final bool? canReorder;
  final bool? supportsConcurrent;
  final int? updatedAt;

  PluginAccountInfo? get activeAccount {
    if (activeAccountId != null) {
      for (final a in accounts) {
        if (a.id == activeAccountId) return a;
      }
    }
    for (final a in accounts) {
      if (a.active) return a;
    }
    return accounts.isNotEmpty ? accounts.first : null;
  }

  /// Resolves available balance options, preferring dynamic snapshot options
  /// over manifest defaults.
  List<PluginAccountBalanceOption> effectiveBalanceOptions(
    PluginAccountsManifest? manifest,
  ) {
    if (balanceOptions.isNotEmpty) return balanceOptions;
    if (manifest != null) return manifest.resolvedBalanceOptions;
    return [
      builtinPluginAccountBalanceOptions[balanceStrategy] ??
          PluginAccountBalanceOption(
            id: balanceStrategy,
            label: LocalizedText.plain(balanceStrategy),
          ),
    ];
  }

  Map<String, Object?> toJson() => {
    'accounts': [for (final a in accounts) a.toJson()],
    'activeAccountId': ?activeAccountId,
    'balanceStrategy': balanceStrategy,
    if (balanceOptions.isNotEmpty)
      'balanceOptions': [for (final o in balanceOptions) o.toJson()],
    'canToggle': ?canToggle,
    'canActivate': ?canActivate,
    'canRename': ?canRename,
    'canReorder': ?canReorder,
    'supportsConcurrent': ?supportsConcurrent,
    'updatedAt': ?updatedAt,
  };

  @override
  bool operator ==(Object other) =>
      other is PluginAccountsSnapshot &&
      listEquals(other.accounts, accounts) &&
      other.activeAccountId == activeAccountId &&
      other.balanceStrategy == balanceStrategy &&
      listEquals(other.balanceOptions, balanceOptions) &&
      other.canToggle == canToggle &&
      other.canActivate == canActivate &&
      other.canRename == canRename &&
      other.canReorder == canReorder &&
      other.supportsConcurrent == supportsConcurrent &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(accounts),
    activeAccountId,
    balanceStrategy,
    Object.hashAll(balanceOptions),
    canToggle,
    canActivate,
    canRename,
    canReorder,
    supportsConcurrent,
    updatedAt,
  );
}

/// Outcome returned by `plugin/accountAction`.
@immutable
class PluginAccountActionResult extends PluginActionResult {
  const PluginAccountActionResult({
    required super.ok,
    super.message,
    super.openUrl,
    super.refreshStatus = false,
    super.refreshModels = false,
    super.refreshQuota = false,
    super.data,
    this.accounts,
  });

  factory PluginAccountActionResult.fromJson(Map<Object?, Object?> json) =>
      PluginAccountActionResult(
        ok: json['ok'] == true,
        message: LocalizedText.parseOptional(json['message']),
        openUrl: _optionalNonEmpty(json['openUrl']),
        refreshStatus: json['refreshStatus'] == true,
        refreshModels: json['refreshModels'] == true,
        refreshQuota: json['refreshQuota'] == true,
        data: json['data'],
        accounts: PluginAccountsSnapshot.tryFromJson(json['accounts']),
      );

  final PluginAccountsSnapshot? accounts;
}

/// Result returned by `plugin/selectAccount`.
@immutable
class PluginAccountSelectResult {
  const PluginAccountSelectResult({this.accountId, this.strategy, this.reason});

  factory PluginAccountSelectResult.fromJson(Map<Object?, Object?> json) =>
      PluginAccountSelectResult(
        accountId: _optionalNonEmpty(json['accountId']),
        strategy: _optionalNonEmpty(json['strategy']),
        reason: _optionalNonEmpty(json['reason']),
      );

  static PluginAccountSelectResult? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    return PluginAccountSelectResult.fromJson(raw);
  }

  final String? accountId;
  final String? strategy;
  final String? reason;
}

/// Live progress update reported via `host/actionProgress`.
@immutable
class PluginActionProgress {
  const PluginActionProgress({
    required this.actionId,
    this.progress,
    this.message,
  });

  factory PluginActionProgress.fromJson(Map<Object?, Object?> json) =>
      PluginActionProgress(
        actionId: _optionalNonEmpty(json['actionId']) ?? '',
        progress: switch (json['progress']) {
          final num n when !n.isNaN => n.toDouble().clamp(0.0, 1.0),
          _ => null,
        },
        message: LocalizedText.parseOptional(json['message']),
      );

  final String actionId;
  final double? progress;
  final LocalizedText? message;

  Map<String, Object?> toJson() => {
    'actionId': actionId,
    'progress': ?progress,
    if (message case final m?) 'message': m.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is PluginActionProgress &&
      other.actionId == actionId &&
      other.progress == progress &&
      other.message == message;

  @override
  int get hashCode => Object.hash(actionId, progress, message);
}

/// Input modal request received via `host/promptInput`.
@immutable
class PluginPromptRequest {
  const PluginPromptRequest({
    required this.title,
    this.message,
    this.placeholder,
    this.defaultValue,
    this.secret = false,
    this.confirmLabel,
    this.cancelLabel,
  });

  factory PluginPromptRequest.fromJson(Map<Object?, Object?> json) {
    final title = LocalizedText.parse(json['title']);
    if (title.isEmpty) {
      throw const FormatException('host/promptInput requires a title.');
    }
    return PluginPromptRequest(
      title: title,
      message: LocalizedText.parseOptional(json['message']),
      placeholder: LocalizedText.parseOptional(json['placeholder']),
      defaultValue: json['defaultValue'] is String
          ? json['defaultValue']! as String
          : null,
      secret: json['secret'] == true,
      confirmLabel: LocalizedText.parseOptional(json['confirmLabel']),
      cancelLabel: LocalizedText.parseOptional(json['cancelLabel']),
    );
  }

  final LocalizedText title;
  final LocalizedText? message;
  final LocalizedText? placeholder;
  final String? defaultValue;
  final bool secret;
  final LocalizedText? confirmLabel;
  final LocalizedText? cancelLabel;

  Map<String, Object?> toJson() => {
    'title': title.toJson(),
    if (message case final m?) 'message': m.toJson(),
    if (placeholder case final p?) 'placeholder': p.toJson(),
    'defaultValue': ?defaultValue,
    if (secret) 'secret': true,
    if (confirmLabel case final c?) 'confirmLabel': c.toJson(),
    if (cancelLabel case final c?) 'cancelLabel': c.toJson(),
  };
}

/// Field value types supported by `host/promptForm`.
enum PluginPromptFormFieldType {
  string('string'),
  number('number'),
  boolean('boolean'),
  enumeration('enum');

  const PluginPromptFormFieldType(this.jsonName);

  final String jsonName;

  static PluginPromptFormFieldType? parse(Object? raw) => switch (raw) {
    'string' => PluginPromptFormFieldType.string,
    'number' => PluginPromptFormFieldType.number,
    'boolean' => PluginPromptFormFieldType.boolean,
    'enum' => PluginPromptFormFieldType.enumeration,
    _ => null,
  };
}

/// One selectable option in a `host/promptForm` enum field.
@immutable
class PluginPromptFormOption {
  const PluginPromptFormOption({required this.value, required this.label});

  factory PluginPromptFormOption.fromJson(Map<Object?, Object?> json) {
    final value = json['value'];
    if (value is! String || value.isEmpty) {
      throw const FormatException(
        'host/promptForm enum option requires a non-empty string "value".',
      );
    }
    final label = LocalizedText.parse(json['label']);
    if (label.isEmpty) {
      throw FormatException(
        'host/promptForm enum option "$value" requires a non-empty "label".',
      );
    }
    return PluginPromptFormOption(value: value, label: label);
  }

  final String value;
  final LocalizedText label;

  Map<String, Object?> toJson() => {'value': value, 'label': label.toJson()};

  @override
  bool operator ==(Object other) =>
      other is PluginPromptFormOption &&
      other.value == value &&
      other.label == label;

  @override
  int get hashCode => Object.hash(value, label);
}

/// One field definition inside a [PluginPromptFormRequest].
@immutable
class PluginPromptFormField {
  const PluginPromptFormField({
    required this.key,
    required this.type,
    required this.label,
    this.description,
    this.placeholder,
    this.defaultValue,
    this.required = false,
    this.secret = false,
    this.multiline = false,
    this.min,
    this.max,
    this.integer = false,
    this.options = const [],
  });

  static const Set<String> _forbiddenKeys = {
    '__proto__',
    'constructor',
    'prototype',
  };
  static final RegExp _controlChars = RegExp(r'[\x00-\x1f\x7f]');

  factory PluginPromptFormField.fromJson(Map<Object?, Object?> json) {
    final rawKey = json['key'];
    if (rawKey is! String ||
        rawKey.trim().isEmpty ||
        _controlChars.hasMatch(rawKey)) {
      throw const FormatException(
        'host/promptForm field requires a valid non-empty "key".',
      );
    }
    if (_forbiddenKeys.contains(rawKey)) {
      throw FormatException(
        'host/promptForm field key "$rawKey" is not allowed.',
      );
    }
    final type = PluginPromptFormFieldType.parse(json['type']);
    if (type == null) {
      throw FormatException(
        'host/promptForm field "$rawKey" has unsupported type "${json['type']}".',
      );
    }
    final label = LocalizedText.parse(json['label']);
    if (label.isEmpty) {
      throw FormatException(
        'host/promptForm field "$rawKey" requires a non-empty "label".',
      );
    }
    final description = LocalizedText.parseOptional(json['description']);
    final placeholder = LocalizedText.parseOptional(json['placeholder']);
    final required = json['required'] == true;

    switch (type) {
      case PluginPromptFormFieldType.string:
        final rawDefault = json['defaultValue'];
        if (rawDefault != null && rawDefault is! String) {
          throw FormatException(
            'host/promptForm string field "$rawKey" defaultValue must be a string.',
          );
        }
        final secret = json['secret'] == true;
        final multiline = !secret && json['multiline'] == true;
        return PluginPromptFormField(
          key: rawKey,
          type: type,
          label: label,
          description: description,
          placeholder: placeholder,
          defaultValue: rawDefault as String?,
          required: required,
          secret: secret,
          multiline: multiline,
        );

      case PluginPromptFormFieldType.number:
        num? parseFinite(Object? value, String name) {
          if (value == null) return null;
          if (value is! num || !value.isFinite) {
            throw FormatException(
              'host/promptForm number field "$rawKey" $name must be a finite number.',
            );
          }
          return value;
        }

        final defaultValue = parseFinite(json['defaultValue'], 'defaultValue');
        final min = parseFinite(json['min'], 'min');
        final max = parseFinite(json['max'], 'max');
        if (min != null && max != null && min > max) {
          throw FormatException(
            'host/promptForm number field "$rawKey" min cannot exceed max.',
          );
        }
        return PluginPromptFormField(
          key: rawKey,
          type: type,
          label: label,
          description: description,
          placeholder: placeholder,
          defaultValue: defaultValue,
          required: required,
          min: min,
          max: max,
          integer: json['integer'] == true,
        );

      case PluginPromptFormFieldType.boolean:
        final rawDefault = json['defaultValue'];
        if (rawDefault != null && rawDefault is! bool) {
          throw FormatException(
            'host/promptForm boolean field "$rawKey" defaultValue must be a boolean.',
          );
        }
        return PluginPromptFormField(
          key: rawKey,
          type: type,
          label: label,
          description: description,
          defaultValue: rawDefault as bool?,
        );

      case PluginPromptFormFieldType.enumeration:
        final rawOptions = json['options'];
        if (rawOptions is! List || rawOptions.isEmpty) {
          throw FormatException(
            'host/promptForm enum field "$rawKey" requires non-empty "options".',
          );
        }
        final seen = <String>{};
        final options = <PluginPromptFormOption>[];
        for (final item in rawOptions) {
          if (item is! Map) {
            throw FormatException(
              'host/promptForm enum field "$rawKey" options must be objects.',
            );
          }
          final opt = PluginPromptFormOption.fromJson(item);
          if (!seen.add(opt.value)) {
            throw FormatException(
              'host/promptForm enum field "$rawKey" has duplicate option "${opt.value}".',
            );
          }
          options.add(opt);
        }
        final rawDefault = json['defaultValue'];
        if (rawDefault != null && rawDefault is! String) {
          throw FormatException(
            'host/promptForm enum field "$rawKey" defaultValue must be a string.',
          );
        }
        return PluginPromptFormField(
          key: rawKey,
          type: type,
          label: label,
          description: description,
          defaultValue: rawDefault as String?,
          required: required,
          options: List.unmodifiable(options),
        );
    }
  }

  final String key;
  final PluginPromptFormFieldType type;
  final LocalizedText label;
  final LocalizedText? description;
  final LocalizedText? placeholder;
  final Object? defaultValue;
  final bool required;
  final bool secret;
  final bool multiline;
  final num? min;
  final num? max;
  final bool integer;
  final List<PluginPromptFormOption> options;

  Map<String, Object?> toJson() => {
    'key': key,
    'type': type.jsonName,
    'label': label.toJson(),
    if (description case final d?) 'description': d.toJson(),
    if (placeholder case final p?) 'placeholder': p.toJson(),
    if (defaultValue != null) 'defaultValue': defaultValue,
    if (required) 'required': true,
    if (secret) 'secret': true,
    if (multiline) 'multiline': true,
    if (min != null) 'min': min,
    if (max != null) 'max': max,
    if (integer) 'integer': true,
    if (options.isNotEmpty) 'options': [for (final o in options) o.toJson()],
  };

  @override
  bool operator ==(Object other) =>
      other is PluginPromptFormField &&
      other.key == key &&
      other.type == type &&
      other.label == label &&
      other.description == description &&
      other.placeholder == placeholder &&
      other.defaultValue == defaultValue &&
      other.required == required &&
      other.secret == secret &&
      other.multiline == multiline &&
      other.min == min &&
      other.max == max &&
      other.integer == integer &&
      listEquals(other.options, options);

  @override
  int get hashCode => Object.hash(
    key,
    type,
    label,
    description,
    placeholder,
    defaultValue,
    required,
    secret,
    multiline,
    min,
    max,
    integer,
    Object.hashAll(options),
  );
}

/// Multi-field modal form request received via `host/promptForm`.
@immutable
class PluginPromptFormRequest {
  const PluginPromptFormRequest({
    required this.title,
    this.message,
    required this.fields,
    this.confirmLabel,
    this.cancelLabel,
  });

  static const int maxFields = 50;

  factory PluginPromptFormRequest.fromJson(Map<Object?, Object?> json) {
    final title = LocalizedText.parse(json['title']);
    if (title.isEmpty) {
      throw const FormatException('host/promptForm requires a title.');
    }
    final rawFields = json['fields'];
    if (rawFields is! List || rawFields.isEmpty) {
      throw const FormatException(
        'host/promptForm requires a non-empty "fields" array.',
      );
    }
    if (rawFields.length > maxFields) {
      throw const FormatException(
        'host/promptForm supports at most $maxFields fields.',
      );
    }
    final seenKeys = <String>{};
    final fields = <PluginPromptFormField>[];
    for (final item in rawFields) {
      if (item is! Map) {
        throw const FormatException(
          'host/promptForm fields entries must be objects.',
        );
      }
      final field = PluginPromptFormField.fromJson(item);
      if (!seenKeys.add(field.key)) {
        throw FormatException(
          'Duplicate host/promptForm field key "${field.key}".',
        );
      }
      fields.add(field);
    }
    return PluginPromptFormRequest(
      title: title,
      message: LocalizedText.parseOptional(json['message']),
      fields: List.unmodifiable(fields),
      confirmLabel: LocalizedText.parseOptional(json['confirmLabel']),
      cancelLabel: LocalizedText.parseOptional(json['cancelLabel']),
    );
  }

  final LocalizedText title;
  final LocalizedText? message;
  final List<PluginPromptFormField> fields;
  final LocalizedText? confirmLabel;
  final LocalizedText? cancelLabel;

  Map<String, Object?> toJson() => {
    'title': title.toJson(),
    if (message case final m?) 'message': m.toJson(),
    'fields': [for (final f in fields) f.toJson()],
    if (confirmLabel case final c?) 'confirmLabel': c.toJson(),
    if (cancelLabel case final c?) 'cancelLabel': c.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is PluginPromptFormRequest &&
      other.title == title &&
      other.message == message &&
      listEquals(other.fields, fields) &&
      other.confirmLabel == confirmLabel &&
      other.cancelLabel == cancelLabel;

  @override
  int get hashCode => Object.hash(
    title,
    message,
    Object.hashAll(fields),
    confirmLabel,
    cancelLabel,
  );
}

/// Asset download-and-upload request received via `host/downloadAsset`.
@immutable
class PluginDownloadAssetRequest {
  const PluginDownloadAssetRequest({
    required this.url,
    required this.destPath,
    this.sha256,
    this.sha512,
    this.allowedPrefixes = const [],
  });

  factory PluginDownloadAssetRequest.fromJson(Map<Object?, Object?> json) {
    final url = _optionalNonEmpty(json['url']);
    final destPath = _optionalNonEmpty(json['destPath']);
    if (url == null || destPath == null) {
      throw const FormatException(
        'host/downloadAsset requires non-empty "url" and "destPath".',
      );
    }
    if (destPath.contains('\x00')) {
      throw const FormatException('destPath must not contain null bytes.');
    }
    final uri = Uri.tryParse(url);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      throw FormatException('Invalid download URL: "$url".');
    }
    return PluginDownloadAssetRequest(
      url: url,
      destPath: destPath,
      sha256: _optionalNonEmpty(json['sha256']),
      sha512: _optionalNonEmpty(json['sha512']),
      allowedPrefixes: [
        for (final item in (json['allowedPrefixes'] as List?) ?? const [])
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ],
    );
  }

  final String url;
  final String destPath;
  final String? sha256;
  final String? sha512;
  final List<String> allowedPrefixes;

  Map<String, Object?> toJson() => {
    'url': url,
    'destPath': destPath,
    'sha256': ?sha256,
    'sha512': ?sha512,
    if (allowedPrefixes.isNotEmpty) 'allowedPrefixes': allowedPrefixes,
  };
}

/// Host machine description delivered to plugins in `initialize` and
/// `session/create`.
@immutable
class PluginHostInfo {
  const PluginHostInfo({
    required this.isRemote,
    this.hostName,
    required this.platform,
    required this.arch,
  });

  factory PluginHostInfo.fromJson(Map<Object?, Object?> json) => PluginHostInfo(
    isRemote: json['isRemote'] == true,
    hostName: _optionalNonEmpty(json['hostName']),
    platform: _optionalNonEmpty(json['platform']) ?? 'unknown',
    arch: _optionalNonEmpty(json['arch']) ?? 'unknown',
  );

  final bool isRemote;
  final String? hostName;

  /// `'macos'`, `'windows'`, or `'linux'`.
  final String platform;
  final String arch;

  Map<String, Object?> toJson() => {
    'isRemote': isRemote,
    'hostName': ?hostName,
    'platform': platform,
    'arch': arch,
  };

  @override
  bool operator ==(Object other) =>
      other is PluginHostInfo &&
      other.isRemote == isRemote &&
      other.hostName == hostName &&
      other.platform == platform &&
      other.arch == arch;

  @override
  int get hashCode => Object.hash(isRemote, hostName, platform, arch);
}

/// Result returned by `plugin/syncCredentials`.
@immutable
class PluginCredentialSyncResult {
  const PluginCredentialSyncResult({
    required this.changed,
    this.switched = false,
    this.account,
    this.fingerprint,
  });

  factory PluginCredentialSyncResult.fromJson(Map<Object?, Object?> json) =>
      PluginCredentialSyncResult(
        changed: json['changed'] == true,
        switched: json['switched'] == true,
        account: _optionalNonEmpty(json['account']),
        fingerprint: _optionalNonEmpty(json['fingerprint']),
      );

  static PluginCredentialSyncResult? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    return PluginCredentialSyncResult.fromJson(raw);
  }

  final bool changed;
  final bool switched;
  final String? account;
  final String? fingerprint;

  Map<String, Object?> toJson() => {
    'changed': changed,
    if (switched) 'switched': true,
    'account': ?account,
    'fingerprint': ?fingerprint,
  };

  @override
  bool operator ==(Object other) =>
      other is PluginCredentialSyncResult &&
      other.changed == changed &&
      other.switched == switched &&
      other.account == account &&
      other.fingerprint == fingerprint;

  @override
  int get hashCode => Object.hash(changed, switched, account, fingerprint);
}

/// Model, reasoning-effort, context-size, and fast-mode options returned by
/// `plugin/models` or `plugin/modelsUpdated`.
@immutable
class PluginModelListResult {
  const PluginModelListResult({
    this.models = const [],
    this.effortsByModel = const {},
    this.defaultEfforts = const [],
    this.contextsByModel = const {},
    this.defaultContexts = const [],
    this.fastByModel = const {},
    this.defaultFast = const [],
    this.account,
  });

  final List<KernelOption> models;
  final Map<String, List<KernelOption>> effortsByModel;
  final List<KernelOption> defaultEfforts;
  final Map<String, List<KernelOption>> contextsByModel;
  final List<KernelOption> defaultContexts;
  final Map<String, List<KernelOption>> fastByModel;
  final List<KernelOption> defaultFast;
  final String? account;

  /// Combined map matching `KernelPluginManager.recordPluginModels` (`'*'` holds
  /// [defaultEfforts] when non-empty).
  Map<String, List<KernelOption>> get allEffortsByModel => {
    if (defaultEfforts.isNotEmpty) '*': List.unmodifiable(defaultEfforts),
    for (final MapEntry(:key, :value) in effortsByModel.entries)
      if (value.isNotEmpty) key: List.unmodifiable(value),
  };

  /// Combined context-size map matching `KernelPluginManager.recordPluginModels`
  /// (`'*'` holds [defaultContexts] when non-empty).
  Map<String, List<KernelOption>> get allContextsByModel => {
    if (defaultContexts.isNotEmpty) '*': List.unmodifiable(defaultContexts),
    for (final MapEntry(:key, :value) in contextsByModel.entries)
      if (value.isNotEmpty) key: List.unmodifiable(value),
  };

  /// Combined fast-mode map matching `KernelPluginManager.recordPluginModels`
  /// (`'*'` holds [defaultFast] when non-empty; explicit empty lists in
  /// [fastByModel] are preserved to opt individual models out of [defaultFast]).
  Map<String, List<KernelOption>> get allFastByModel => {
    if (defaultFast.isNotEmpty) '*': List.unmodifiable(defaultFast),
    for (final MapEntry(:key, :value) in fastByModel.entries)
      key: List.unmodifiable(value),
  };

  @override
  bool operator ==(Object other) {
    if (other is! PluginModelListResult ||
        !listEquals(other.models, models) ||
        !listEquals(other.defaultEfforts, defaultEfforts) ||
        !listEquals(other.defaultContexts, defaultContexts) ||
        !listEquals(other.defaultFast, defaultFast) ||
        other.account != account ||
        other.effortsByModel.length != effortsByModel.length ||
        other.contextsByModel.length != contextsByModel.length ||
        other.fastByModel.length != fastByModel.length) {
      return false;
    }
    for (final MapEntry(:key, :value) in effortsByModel.entries) {
      if (!listEquals(other.effortsByModel[key], value)) return false;
    }
    for (final MapEntry(:key, :value) in contextsByModel.entries) {
      if (!listEquals(other.contextsByModel[key], value)) return false;
    }
    for (final MapEntry(:key, :value) in fastByModel.entries) {
      if (!other.fastByModel.containsKey(key) ||
          !listEquals(other.fastByModel[key], value)) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode {
    final effortKeys = effortsByModel.keys.toList()..sort();
    final contextKeys = contextsByModel.keys.toList()..sort();
    final fastKeys = fastByModel.keys.toList()..sort();
    return Object.hash(
      Object.hashAll(models),
      Object.hashAll([
        for (final key in effortKeys)
          Object.hash(key, Object.hashAll(effortsByModel[key]!)),
      ]),
      Object.hashAll(defaultEfforts),
      Object.hashAll([
        for (final key in contextKeys)
          Object.hash(key, Object.hashAll(contextsByModel[key]!)),
      ]),
      Object.hashAll(defaultContexts),
      Object.hashAll([
        for (final key in fastKeys)
          Object.hash(key, Object.hashAll(fastByModel[key]!)),
      ]),
      Object.hashAll(defaultFast),
      account,
    );
  }
}

String? _optionalNonEmpty(Object? raw) => switch (raw) {
  final String value when value.trim().isNotEmpty => value.trim(),
  _ => null,
};
