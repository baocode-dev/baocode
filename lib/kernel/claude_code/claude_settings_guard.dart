import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../settings/jsonc.dart';
import '../../settings/user_settings.dart' show GlobalStorage;
import 'claude_settings_guard_stub.dart'
    if (dart.library.io) 'claude_settings_guard_io.dart'
    as platform;

/// What kind of external takeover or override was found in Claude Code's
/// `~/.claude/settings.json`.
enum ClaudeSettingsOverrideKind {
  /// Points Claude Code at another gateway, key, or cloud backend.
  gateway,

  /// Pins or replaces Claude Code's model list or role models.
  model,

  /// Overrides context window, auto-compaction, effort, thinking, or fast mode.
  behavior,
}

/// Where an external takeover or override entry was found.
enum ClaudeSettingsOverrideSource {
  /// Written inside `~/.claude/settings.json` (removable by Restore Defaults).
  settingsFile,

  /// Inherited from the OS / shell environment (must be removed outside
  /// BaoCode).
  environment,
}

/// One external takeover or override entry found in `~/.claude/settings.json`
/// or the process environment.
class ClaudeSettingsOverride {
  const ClaudeSettingsOverride({
    required this.name,
    required this.inEnv,
    required this.kind,
    required this.preview,
    this.source = ClaudeSettingsOverrideSource.settingsFile,
  });

  /// The exact key name as written in the file or environment.
  final String name;

  /// Whether this entry lives under the `env` object in `settings.json`.
  final bool inEnv;

  final ClaudeSettingsOverrideKind kind;

  /// Redacted display preview of the configured value (never raw secrets).
  final String preview;

  /// Whether this entry comes from `settings.json` or the OS environment.
  final ClaudeSettingsOverrideSource source;

  /// Display key, prefixed with `env.` when inside `settings.json`'s `env`.
  String get displayKey =>
      source == ClaudeSettingsOverrideSource.settingsFile && inEnv
      ? 'env.$name'
      : name;
}

/// Result of auditing `~/.claude/settings.json` and the process environment
/// for external modifications.
class ClaudeSettingsAudit {
  const ClaudeSettingsAudit({
    required this.path,
    required this.overrides,
    required this.signature,
    this.suspectedSource,
    this.modelConfigFingerprint = '',
  });

  /// Full path to the audited `settings.json` file (empty when the file does
  /// not exist and only environment overrides were found).
  final String path;

  /// Detected external takeover / override entries, in stable display order.
  final List<ClaudeSettingsOverride> overrides;

  /// Stable opaque hash of the detected entries (never contains raw secrets).
  final String signature;

  /// Known external tool inferred from the entries (e.g. `magpie`), if any.
  final String? suspectedSource;

  /// Stable opaque hash of model-affecting settings across `settings.json` and
  /// the process environment (never contains raw secrets).
  final String modelConfigFingerprint;

  /// Overrides living in `~/.claude/settings.json` (removable by Restore
  /// Defaults).
  List<ClaudeSettingsOverride> get fileOverrides => [
    for (final item in overrides)
      if (item.source == ClaudeSettingsOverrideSource.settingsFile) item,
  ];

  /// Overrides inherited from the OS / shell environment.
  List<ClaudeSettingsOverride> get environmentOverrides => [
    for (final item in overrides)
      if (item.source == ClaudeSettingsOverrideSource.environment) item,
  ];

  bool get hasFileOverrides => overrides.any(
    (item) => item.source == ClaudeSettingsOverrideSource.settingsFile,
  );

  bool get hasEnvironmentOverrides => overrides.any(
    (item) => item.source == ClaudeSettingsOverrideSource.environment,
  );

  bool get hasOverrides => overrides.isNotEmpty;
}

/// Pure audit & cleanup rules for Claude Code's `~/.claude/settings.json`,
/// plus a [ChangeNotifier] controller that checks the file on demand without
/// ever modifying it unless the user explicitly chooses to restore defaults.
class ClaudeSettingsGuard extends ChangeNotifier {
  ClaudeSettingsGuard({
    Future<({String path, String text})?> Function()? readFile,
    Future<String> Function(String path, String cleanedText)? writeWithBackup,
    Map<String, String> Function()? readEnvironment,
    this.onModelConfigChanged,
    this.storage,
  }) : _readFile = readFile ?? platform.readClaudeSettingsFile,
       _writeWithBackup =
           writeWithBackup ?? platform.writeClaudeSettingsWithBackup,
       _readEnvironment =
           readEnvironment ??
           (readFile == null
               ? platform.readProcessEnvironment
               : _readNoEnvironment);

  /// A guard that never touches the disk (default under tests and web).
  ClaudeSettingsGuard.noop()
    : _readFile = _readNothing,
      _writeWithBackup = _writeNothing,
      _readEnvironment = _readNoEnvironment,
      onModelConfigChanged = null,
      storage = null;

  static Future<({String path, String text})?> _readNothing() async => null;

  static Map<String, String> _readNoEnvironment() => const {};

  static Future<String> _writeNothing(String path, String cleanedText) async =>
      '$path.bak';

  /// The app's guard; `main.dart` wires it to the real file and storage.
  static ClaudeSettingsGuard current = ClaudeSettingsGuard.noop();

  /// Storage key holding the last [ClaudeSettingsAudit.signature] the user
  /// chose to ignore.
  static const dismissedSignatureKey = 'claudeSettings.dismissedSignature';

  final Future<({String path, String text})?> Function() _readFile;
  final Future<String> Function(String path, String cleanedText)
  _writeWithBackup;
  final Map<String, String> Function() _readEnvironment;

  /// Called after [inspect] or [restoreDefaults] with the latest
  /// [ClaudeSettingsAudit.modelConfigFingerprint], so cached Claude Code models
  /// can be invalidated and refreshed when settings change.
  final Future<void> Function(String fingerprint, {required bool restored})?
  onModelConfigChanged;

  /// Persistent storage (wired by `main.dart`).
  GlobalStorage? storage;

  ClaudeSettingsAudit? _audit;

  /// Latest audit result, or null before the first [inspect] or when no
  /// `settings.json` exists.
  ClaudeSettingsAudit? get audit => _audit;

  bool _restoring = false;

  /// Whether a user-triggered restore is currently running.
  bool get restoring => _restoring;

  String? _dismissedInMemory;

  String? get dismissedSignature =>
      _dismissedInMemory ?? storage?.get<String>(dismissedSignatureKey);

  /// Whether the startup warning dialog should be presented for the current
  /// audit.
  bool get shouldPrompt {
    final current = _audit;
    if (current == null || !current.hasOverrides) return false;
    return dismissedSignature != current.signature;
  }

  /// Reads and audits `~/.claude/settings.json` and the process environment
  /// without writing anything.
  Future<ClaudeSettingsAudit?> inspect() async {
    final loaded = await _readFile();
    final env = _readEnvironment();
    final full = loaded == null
        ? auditMap('', const {}, environment: env)
        : auditText(loaded.path, loaded.text, environment: env);
    final next = loaded == null && !full.hasOverrides ? null : full;
    final changed =
        _audit?.path != next?.path || _audit?.signature != next?.signature;
    _audit = next;
    if (changed) notifyListeners();
    await onModelConfigChanged?.call(
      full.modelConfigFingerprint,
      restored: false,
    );
    return next;
  }

  /// Remembers the current dirty signature so the user is not prompted again
  /// unless the file changes to a different set of overrides.
  Future<void> dismiss() async {
    final signature = _audit?.signature;
    if (signature == null || signature.isEmpty) return;
    _dismissedInMemory = signature;
    final targetStorage = storage;
    if (targetStorage != null) {
      await targetStorage.set(dismissedSignatureKey, signature);
    }
    notifyListeners();
  }

  /// Backs up `~/.claude/settings.json` and strips only the detected external
  /// takeover/override fields, preserving all other user settings.
  /// Returns the backup file path, or null if there was nothing in
  /// `settings.json` to clean.
  Future<String?> restoreDefaults() async {
    if (_restoring) return null;
    _restoring = true;
    notifyListeners();
    try {
      final loaded = await _readFile();
      final env = _readEnvironment();
      if (loaded == null) {
        final full = auditMap('', const {}, environment: env);
        _audit = full.hasOverrides ? full : null;
        return null;
      }
      final current = auditText(loaded.path, loaded.text, environment: env);
      if (!current.hasFileOverrides) {
        _audit = current;
        return null;
      }
      final cleaned = cleanText(loaded.text);
      final backupPath = await _writeWithBackup(loaded.path, cleaned);
      _dismissedInMemory = null;
      final targetStorage = storage;
      if (targetStorage != null) {
        await targetStorage.set(dismissedSignatureKey, null);
      }
      final after = auditText(loaded.path, cleaned, environment: env);
      _audit = after;
      await onModelConfigChanged?.call(
        after.modelConfigFingerprint,
        restored: true,
      );
      return backupPath;
    } finally {
      _restoring = false;
      notifyListeners();
    }
  }

  // --- Detection & cleanup rules ---------------------------------------------

  /// Environment variables inside `settings.json`'s `env` block that hijack or
  /// override BaoCode's gateway, model, context window, or thinking choices.
  static const Map<String, _EnvRule> _envRules = {
    // Gateway / auth / backend takeover
    'ANTHROPIC_BASE_URL': _EnvRule(ClaudeSettingsOverrideKind.gateway),
    'ANTHROPIC_AUTH_TOKEN': _EnvRule(
      ClaudeSettingsOverrideKind.gateway,
      secret: true,
    ),
    'ANTHROPIC_API_KEY': _EnvRule(
      ClaudeSettingsOverrideKind.gateway,
      secret: true,
    ),
    'ANTHROPIC_CUSTOM_HEADERS': _EnvRule(
      ClaudeSettingsOverrideKind.gateway,
      secret: true,
    ),
    'CLAUDE_CODE_USE_BEDROCK': _EnvRule(
      ClaudeSettingsOverrideKind.gateway,
      truthyOnly: true,
    ),
    'CLAUDE_CODE_USE_VERTEX': _EnvRule(
      ClaudeSettingsOverrideKind.gateway,
      truthyOnly: true,
    ),
    'CLAUDE_CODE_USE_FOUNDRY': _EnvRule(
      ClaudeSettingsOverrideKind.gateway,
      truthyOnly: true,
    ),
    // Model / role takeover
    'ANTHROPIC_MODEL': _EnvRule(ClaudeSettingsOverrideKind.model),
    'ANTHROPIC_DEFAULT_OPUS_MODEL': _EnvRule(ClaudeSettingsOverrideKind.model),
    'ANTHROPIC_DEFAULT_FABLE_MODEL': _EnvRule(ClaudeSettingsOverrideKind.model),
    'ANTHROPIC_DEFAULT_SONNET_MODEL': _EnvRule(
      ClaudeSettingsOverrideKind.model,
    ),
    'ANTHROPIC_DEFAULT_HAIKU_MODEL': _EnvRule(ClaudeSettingsOverrideKind.model),
    'ANTHROPIC_SMALL_FAST_MODEL': _EnvRule(ClaudeSettingsOverrideKind.model),
    'CLAUDE_CODE_SUBAGENT_MODEL': _EnvRule(ClaudeSettingsOverrideKind.model),
    'CLAUDE_CODE_SUBAGENT_MODEL_FORCE': _EnvRule(
      ClaudeSettingsOverrideKind.model,
      truthyOnly: true,
    ),
    // Context / compaction / thinking / fast-mode overrides
    'CLAUDE_CODE_AUTO_COMPACT_WINDOW': _EnvRule(
      ClaudeSettingsOverrideKind.behavior,
    ),
    'CLAUDE_CODE_MAX_CONTEXT_TOKENS': _EnvRule(
      ClaudeSettingsOverrideKind.behavior,
    ),
    'CLAUDE_AUTOCOMPACT_PCT_OVERRIDE': _EnvRule(
      ClaudeSettingsOverrideKind.behavior,
    ),
    'CLAUDE_CODE_DISABLE_1M_CONTEXT': _EnvRule(
      ClaudeSettingsOverrideKind.behavior,
      truthyOnly: true,
    ),
    'CLAUDE_CODE_EFFORT_LEVEL': _EnvRule(ClaudeSettingsOverrideKind.behavior),
    'MAX_THINKING_TOKENS': _EnvRule(ClaudeSettingsOverrideKind.behavior),
    'CLAUDE_CODE_DISABLE_THINKING': _EnvRule(
      ClaudeSettingsOverrideKind.behavior,
      truthyOnly: true,
    ),
    'CLAUDE_CODE_DISABLE_ADAPTIVE_THINKING': _EnvRule(
      ClaudeSettingsOverrideKind.behavior,
      truthyOnly: true,
    ),
    'CLAUDE_CODE_DISABLE_FAST_MODE': _EnvRule(
      ClaudeSettingsOverrideKind.behavior,
      truthyOnly: true,
    ),
  };

  /// Matches role model overrides and their display metadata, e.g.
  /// `ANTHROPIC_DEFAULT_SONNET_MODEL`, `ANTHROPIC_DEFAULT_SONNET_MODEL_NAME`,
  /// `ANTHROPIC_DEFAULT_SONNET_MODEL_DESCRIPTION`,
  /// `ANTHROPIC_DEFAULT_FABLE_MODEL_DESCRIPTION`, etc.
  static final RegExp _defaultRoleModelEnvPattern = RegExp(
    r'^ANTHROPIC_DEFAULT_[A-Z0-9_]+_MODEL(?:_(?:NAME|DESCRIPTION))?$',
  );

  static _EnvRule? _envRuleFor(String key) {
    final upper = key.toUpperCase();
    if (_envRules[upper] case final exact?) return exact;
    if (_defaultRoleModelEnvPattern.hasMatch(upper)) {
      return const _EnvRule(ClaudeSettingsOverrideKind.model);
    }
    return null;
  }

  /// Whether an env variable key can affect the models or capabilities Claude
  /// Code reports during `initialize`.
  static bool _affectsModelConfig(String key) {
    final upper = key.toUpperCase();
    return upper.startsWith('ANTHROPIC_') ||
        upper.startsWith('CLAUDE_CODE_') ||
        upper == 'MAX_THINKING_TOKENS';
  }

  /// Audits raw `settings.json` text (supports JSONC comments/trailing commas)
  /// together with optional OS/shell [environment] variables.
  static ClaudeSettingsAudit auditText(
    String path,
    String text, {
    Map<String, String> environment = const {},
  }) {
    final decoded = parseJsonc(text);
    if (decoded is! Map) {
      return auditMap(path, const {}, environment: environment);
    }
    return auditMap(path, decoded, environment: environment);
  }

  /// Audits a decoded `settings.json` object together with optional OS/shell
  /// [environment] variables.
  static ClaudeSettingsAudit auditMap(
    String path,
    Map<Object?, Object?> map, {
    Map<String, String> environment = const {},
  }) {
    final overrides = <ClaudeSettingsOverride>[];
    final sigParts = <String>[];
    final fingerprintParts = <String>[];
    String? suspectedSource;

    // Top-level modelPicker takeover (e.g. magpie injecting routing groups).
    if (map['modelPicker'] case final Map picker when picker.isNotEmpty) {
      final encoded = jsonEncode(picker);
      fingerprintParts.add('file.modelPicker=$encoded');
      final options = picker['options'];
      if (options is List && options.isNotEmpty) {
        final hasMagpie = options.any(
          (item) =>
              item is Map &&
              '${item['description'] ?? ''}'.toLowerCase().contains('magpie'),
        );
        if (hasMagpie) suspectedSource ??= 'magpie';
        overrides.add(
          ClaudeSettingsOverride(
            name: 'modelPicker',
            inEnv: false,
            kind: ClaudeSettingsOverrideKind.model,
            preview: hasMagpie
                ? '${options.length} options (via magpie)'
                : '${options.length} options',
          ),
        );
        sigParts.add('modelPicker=$encoded');
      } else if (options == null) {
        overrides.add(
          const ClaudeSettingsOverride(
            name: 'modelPicker',
            inEnv: false,
            kind: ClaudeSettingsOverrideKind.model,
            preview: '{...}',
          ),
        );
        sigParts.add('modelPicker=$encoded');
      }
    }

    // Top-level availableModels takeover.
    if (map['availableModels'] case final List models when models.isNotEmpty) {
      final encoded = jsonEncode(models);
      fingerprintParts.add('file.availableModels=$encoded');
      final names = [
        for (final item in models.take(3))
          if (item != null && '$item'.trim().isNotEmpty) '$item'.trim(),
      ];
      final suffix = models.length > 3 ? ', ... (${models.length})' : '';
      overrides.add(
        ClaudeSettingsOverride(
          name: 'availableModels',
          inEnv: false,
          kind: ClaudeSettingsOverrideKind.model,
          preview: names.isEmpty
              ? '${models.length} models'
              : '${names.join(', ')}$suffix',
        ),
      );
      sigParts.add('availableModels=$encoded');
    }

    if (map['model'] case final String model when model.trim().isNotEmpty) {
      fingerprintParts.add('file.model=${model.trim()}');
    }

    // `env` block takeover & override variables in `settings.json`.
    if (map['env'] case final Map env) {
      for (final entry in env.entries) {
        final key = entry.key;
        if (key is! String) continue;
        final raw = entry.value == null ? '' : '${entry.value}'.trim();
        if (raw.isEmpty) continue;
        final upper = key.toUpperCase();
        if (_affectsModelConfig(upper)) {
          fingerprintParts.add('file.env.$upper=$raw');
        }
        final rule = _envRuleFor(key);
        if (rule == null) continue;
        if (rule.truthyOnly && !_isTruthy(raw)) continue;

        if (upper == 'ANTHROPIC_BASE_URL') {
          if (_isMagpieUrl(raw)) suspectedSource ??= 'magpie';
        }

        overrides.add(
          ClaudeSettingsOverride(
            name: key,
            inEnv: true,
            kind: rule.kind,
            preview: rule.secret ? '••••••••' : _truncate(raw),
          ),
        );
        sigParts.add('env.$upper=$raw');
      }
    }

    // Inherited OS / shell environment takeover & override variables.
    for (final entry in environment.entries) {
      final key = entry.key;
      final raw = entry.value.trim();
      if (raw.isEmpty) continue;
      final upper = key.toUpperCase();
      if (_affectsModelConfig(upper)) {
        fingerprintParts.add('proc.env.$upper=$raw');
      }
      final rule = _envRuleFor(key);
      if (rule == null) continue;
      if (rule.truthyOnly && !_isTruthy(raw)) continue;

      if (upper == 'ANTHROPIC_BASE_URL') {
        if (_isMagpieUrl(raw)) suspectedSource ??= 'magpie';
      }

      overrides.add(
        ClaudeSettingsOverride(
          name: key,
          inEnv: false,
          kind: rule.kind,
          preview: rule.secret ? '••••••••' : _truncate(raw),
          source: ClaudeSettingsOverrideSource.environment,
        ),
      );
      sigParts.add('procenv.$upper=$raw');
    }

    // Stable display order: settings file first then environment, then
    // gateway -> model -> behavior, then key name.
    overrides.sort((a, b) {
      final bySource = a.source.index.compareTo(b.source.index);
      if (bySource != 0) return bySource;
      final byKind = a.kind.index.compareTo(b.kind.index);
      if (byKind != 0) return byKind;
      return a.displayKey.compareTo(b.displayKey);
    });
    sigParts.sort();
    fingerprintParts.sort();

    return ClaudeSettingsAudit(
      path: path,
      overrides: List.unmodifiable(overrides),
      signature: sigParts.isEmpty ? '' : _fnv1a64(sigParts.join('\n')),
      suspectedSource: suspectedSource,
      modelConfigFingerprint: _fnv1a64(
        fingerprintParts.isEmpty ? 'default' : fingerprintParts.join('\n'),
      ),
    );
  }

  static bool _isMagpieUrl(String raw) {
    final uri = Uri.tryParse(raw);
    return uri != null &&
        const {'127.0.0.1', 'localhost', '::1', '[::1]'}.contains(uri.host) &&
        uri.port == 3425;
  }

  /// Removes only the detected takeover/override keys from [text], preserving
  /// all other user settings, comments, and formatting where possible.
  static String cleanText(String text) {
    final decoded = parseJsonc(text);
    if (decoded is! Map) return text;
    final audit = auditMap('', decoded);
    if (!audit.hasOverrides) return text;

    try {
      var updated = text;
      for (final item in audit.overrides) {
        final path = item.inEnv
            ? <Object>['env', item.name]
            : <Object>[item.name];
        final edits = modifyJsonc(updated, path, null, remove: true);
        if (edits.isNotEmpty) {
          updated = applyJsoncEdits(updated, edits);
        }
      }
      // Remove an now-empty `env` block to keep settings.json clean.
      final after = parseJsonc(updated);
      if (after is Map &&
          after['env'] is Map &&
          (after['env'] as Map).isEmpty) {
        final edits = modifyJsonc(updated, const ['env'], null, remove: true);
        if (edits.isNotEmpty) {
          updated = applyJsoncEdits(updated, edits);
        }
      }
      if (!updated.endsWith('\n')) updated = '$updated\n';
      return updated;
    } on Object {
      // Fallback for malformed formatting: re-encode cleaned map cleanly.
      final cleaned = cleanMap(decoded);
      return '${const JsonEncoder.withIndent('  ').convert(cleaned)}\n';
    }
  }

  /// Pure Map version of [cleanText], returning a new map with takeover keys
  /// stripped and all other keys preserved.
  static Map<String, Object?> cleanMap(Map<Object?, Object?> source) {
    final audit = auditMap('', source);
    final topRemovals = {
      for (final item in audit.overrides)
        if (!item.inEnv) item.name,
    };
    final envRemovals = {
      for (final item in audit.overrides)
        if (item.inEnv) item.name,
    };
    final result = <String, Object?>{};
    for (final entry in source.entries) {
      final key = entry.key;
      if (key is! String) continue;
      if (topRemovals.contains(key)) continue;
      if (key == 'env' && entry.value is Map) {
        final nextEnv = <String, Object?>{};
        for (final envEntry in (entry.value as Map).entries) {
          final envKey = envEntry.key;
          if (envKey is! String) continue;
          if (envRemovals.contains(envKey)) continue;
          nextEnv[envKey] = envEntry.value;
        }
        if (nextEnv.isNotEmpty) result['env'] = nextEnv;
      } else {
        result[key] = entry.value;
      }
    }
    return result;
  }

  static bool _isTruthy(String value) {
    final normalized = value.trim().toLowerCase();
    return normalized == '1' ||
        normalized == 'true' ||
        normalized == 'yes' ||
        normalized == 'on';
  }

  static String _truncate(String value, {int max = 48}) =>
      value.length <= max ? value : '${value.substring(0, max - 1)}…';

  static String _fnv1a64(String input) {
    final mask = (BigInt.one << 64) - BigInt.one;
    final prime = BigInt.parse('100000001b3', radix: 16);
    var hash = BigInt.parse('cbf29ce484222325', radix: 16);
    for (final byte in utf8.encode(input)) {
      hash = ((hash ^ BigInt.from(byte)) * prime) & mask;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }
}

class _EnvRule {
  const _EnvRule(this.kind, {this.secret = false, this.truthyOnly = false});

  final ClaudeSettingsOverrideKind kind;
  final bool secret;
  final bool truthyOnly;
}
