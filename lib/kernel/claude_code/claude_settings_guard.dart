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

/// One external takeover or override entry found in `~/.claude/settings.json`.
class ClaudeSettingsOverride {
  const ClaudeSettingsOverride({
    required this.name,
    required this.inEnv,
    required this.kind,
    required this.preview,
  });

  /// The exact key name as written in the file (top-level or inside `env`).
  final String name;

  /// Whether this entry lives under the `env` object.
  final bool inEnv;

  final ClaudeSettingsOverrideKind kind;

  /// Redacted display preview of the configured value (never raw secrets).
  final String preview;

  /// Display key, prefixed with `env.` when inside `env`.
  String get displayKey => inEnv ? 'env.$name' : name;
}

/// Result of auditing `~/.claude/settings.json` for external modifications.
class ClaudeSettingsAudit {
  const ClaudeSettingsAudit({
    required this.path,
    required this.overrides,
    required this.signature,
    this.suspectedSource,
  });

  /// Full path to the audited `settings.json` file.
  final String path;

  /// Detected external takeover / override entries, in stable display order.
  final List<ClaudeSettingsOverride> overrides;

  /// Stable opaque hash of the detected entries (never contains raw secrets).
  final String signature;

  /// Known external tool inferred from the entries (e.g. `magpie`), if any.
  final String? suspectedSource;

  bool get hasOverrides => overrides.isNotEmpty;
}

/// Pure audit & cleanup rules for Claude Code's `~/.claude/settings.json`,
/// plus a [ChangeNotifier] controller that checks the file on demand without
/// ever modifying it unless the user explicitly chooses to restore defaults.
class ClaudeSettingsGuard extends ChangeNotifier {
  ClaudeSettingsGuard({
    Future<({String path, String text})?> Function()? readFile,
    Future<String> Function(String path, String cleanedText)? writeWithBackup,
    this.storage,
  }) : _readFile = readFile ?? platform.readClaudeSettingsFile,
       _writeWithBackup =
           writeWithBackup ?? platform.writeClaudeSettingsWithBackup;

  /// A guard that never touches the disk (default under tests and web).
  ClaudeSettingsGuard.noop()
    : _readFile = _readNothing,
      _writeWithBackup = _writeNothing,
      storage = null;

  static Future<({String path, String text})?> _readNothing() async => null;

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

  /// Reads and audits `~/.claude/settings.json` without writing anything.
  Future<ClaudeSettingsAudit?> inspect() async {
    final loaded = await _readFile();
    final next = loaded == null ? null : auditText(loaded.path, loaded.text);
    final changed =
        _audit?.path != next?.path || _audit?.signature != next?.signature;
    _audit = next;
    if (changed) notifyListeners();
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
  /// Returns the backup file path, or null if there was nothing to clean.
  Future<String?> restoreDefaults() async {
    if (_restoring) return null;
    _restoring = true;
    notifyListeners();
    try {
      final loaded = await _readFile();
      if (loaded == null) {
        _audit = null;
        return null;
      }
      final current = auditText(loaded.path, loaded.text);
      if (!current.hasOverrides) {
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
      _audit = auditText(loaded.path, cleaned);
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

  /// Audits raw `settings.json` text (supports JSONC comments/trailing commas).
  static ClaudeSettingsAudit auditText(String path, String text) {
    final decoded = parseJsonc(text);
    if (decoded is! Map) {
      return ClaudeSettingsAudit(
        path: path,
        overrides: const [],
        signature: '',
      );
    }
    return auditMap(path, decoded);
  }

  /// Audits a decoded `settings.json` object.
  static ClaudeSettingsAudit auditMap(String path, Map<Object?, Object?> map) {
    final overrides = <ClaudeSettingsOverride>[];
    final sigParts = <String>[];
    String? suspectedSource;

    // Top-level modelPicker takeover (e.g. magpie injecting routing groups).
    if (map['modelPicker'] case final Map picker when picker.isNotEmpty) {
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
        sigParts.add('modelPicker=${jsonEncode(picker)}');
      } else if (options == null) {
        overrides.add(
          const ClaudeSettingsOverride(
            name: 'modelPicker',
            inEnv: false,
            kind: ClaudeSettingsOverrideKind.model,
            preview: '{...}',
          ),
        );
        sigParts.add('modelPicker=${jsonEncode(picker)}');
      }
    }

    // Top-level availableModels takeover.
    if (map['availableModels'] case final List models when models.isNotEmpty) {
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
      sigParts.add('availableModels=${jsonEncode(models)}');
    }

    // `env` block takeover & override variables.
    if (map['env'] case final Map env) {
      for (final entry in env.entries) {
        final key = entry.key;
        if (key is! String) continue;
        final rule = _envRules[key.toUpperCase()];
        if (rule == null) continue;
        final raw = entry.value == null ? '' : '${entry.value}'.trim();
        if (raw.isEmpty) continue;
        if (rule.truthyOnly && !_isTruthy(raw)) continue;

        if (key.toUpperCase() == 'ANTHROPIC_BASE_URL') {
          final uri = Uri.tryParse(raw);
          if (uri != null &&
              const {
                '127.0.0.1',
                'localhost',
                '::1',
                '[::1]',
              }.contains(uri.host) &&
              uri.port == 3425) {
            suspectedSource ??= 'magpie';
          }
        }

        overrides.add(
          ClaudeSettingsOverride(
            name: key,
            inEnv: true,
            kind: rule.kind,
            preview: rule.secret ? '••••••••' : _truncate(raw),
          ),
        );
        sigParts.add('env.${key.toUpperCase()}=$raw');
      }
    }

    // Stable display order: gateway -> model -> behavior, then key name.
    overrides.sort((a, b) {
      final byKind = a.kind.index.compareTo(b.kind.index);
      if (byKind != 0) return byKind;
      return a.displayKey.compareTo(b.displayKey);
    });
    sigParts.sort();

    return ClaudeSettingsAudit(
      path: path,
      overrides: List.unmodifiable(overrides),
      signature: sigParts.isEmpty ? '' : _fnv1a64(sigParts.join('\n')),
      suspectedSource: suspectedSource,
    );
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
