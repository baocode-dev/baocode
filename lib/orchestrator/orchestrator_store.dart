import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'orchestrator_mode.dart';
import 'orchestrator_store_stub.dart'
    if (dart.library.io) 'orchestrator_store_io.dart'
    as platform;

/// Low-level persistence adapter for [OrchestratorStore].
abstract interface class OrchestratorModeStorage {
  Future<String?> read();
  Future<void> write(String contents);
}

/// In-memory storage for tests and web environments.
class MemoryOrchestratorModeStorage implements OrchestratorModeStorage {
  MemoryOrchestratorModeStorage([this._contents]);

  String? _contents;

  String? get rawContents => _contents;

  @override
  Future<String?> read() async => _contents;

  @override
  Future<void> write(String contents) async {
    _contents = contents;
  }
}

/// Persists reusable [OrchestratorMode] templates (pre-seeded with BaoCode's
/// built-in `自定义编排器` and `写测分离` defaults).
class OrchestratorStore extends ChangeNotifier {
  OrchestratorStore({OrchestratorModeStorage? storage})
    : _storage = storage ?? platform.createOrchestratorModeStorage(),
      _modes = defaultModes();

  /// Creates an IO-backed store pointing at a custom [filePath] (useful in tests).
  factory OrchestratorStore.atPath(String filePath) => OrchestratorStore(
    storage: platform.createOrchestratorModeStorage(filePath: filePath),
  );

  static OrchestratorStore? _instance;

  /// App-wide singleton store used by the mode picker, runtime, and MCP tools.
  static OrchestratorStore get instance => _instance ??= OrchestratorStore();

  static set instance(OrchestratorStore value) => _instance = value;

  @visibleForTesting
  static void resetInstance() {
    _instance?.dispose();
    _instance = null;
  }

  static const int schemaVersion = 1;
  static const String customDefaultId = 'custom-default';
  static const String codeAndTestId = 'code-and-test';

  final OrchestratorModeStorage _storage;
  List<OrchestratorMode> _modes;
  bool _loaded = false;
  Future<void>? _loadingFuture;
  Future<void> _persistChain = Future.value();

  /// All currently saved reusable orchestrator modes, in display order.
  List<OrchestratorMode> get modes => List.unmodifiable(_modes);

  /// Whether [load] has completed at least once.
  bool get loaded => _loaded;

  /// Looks up a mode by [id], or returns null.
  OrchestratorMode? byId(String id) {
    for (final mode in _modes) {
      if (mode.id == id) return mode;
    }
    return null;
  }

  /// Built-in default orchestrator modes matching the approved UX spec.
  static List<OrchestratorMode> defaultModes() => const [
    OrchestratorMode(
      id: customDefaultId,
      name: '自定义编排器',
      description: 'Codex 开发 · Gemini 审码',
      builtIn: true,
      leader: OrchestratorLeader(
        strategy: OrchestratorLeaderStrategy.inherit,
        agentId: 'claude-code',
        agentLabel: 'Claude Code',
        model: 'claude-opus-4-6',
        effort: 'high',
      ),
      roles: [
        OrchestratorRole(
          id: 'r1',
          stage: OrchestratorRoleStage.build,
          name: '开发',
          duty: '并行写代码并跑单测',
          agentId: 'codex',
          agentLabel: 'Codex',
          model: 'gpt-5.4-codex',
          effort: 'high',
          countPolicy: OrchestratorCountPolicy.upToThree,
          permission: OrchestratorRolePermission.write,
          fallback: OrchestratorFallback(
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            model: 'claude-sonnet-4-6',
          ),
        ),
        OrchestratorRole(
          id: 'r2',
          stage: OrchestratorRoleStage.verify,
          name: '审查',
          duty: '只读查 diff 与全量测试',
          agentId: 'antigravity',
          agentLabel: 'Antigravity',
          model: 'gemini-4-neon-high',
          effort: 'high',
          countPolicy: OrchestratorCountPolicy.fixedOne,
          permission: OrchestratorRolePermission.readOnly,
          fallback: OrchestratorFallback(
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            model: 'claude-opus-4-6',
          ),
        ),
      ],
      rules: OrchestratorRules(
        reviewGate: true,
        isolateBranch: true,
        autoFallback: true,
        maxRejects: 3,
      ),
    ),
    OrchestratorMode(
      id: codeAndTestId,
      name: '写测分离',
      description: 'Claude 写实现 · Codex 补单测',
      builtIn: true,
      leader: OrchestratorLeader(
        strategy: OrchestratorLeaderStrategy.inherit,
        agentId: 'claude-code',
        agentLabel: 'Claude Code',
        model: 'claude-opus-4-6',
        effort: 'high',
      ),
      roles: [
        OrchestratorRole(
          id: 'r1',
          stage: OrchestratorRoleStage.build,
          name: '功能实现',
          duty: '专注实现核心逻辑',
          agentId: 'claude-code',
          agentLabel: 'Claude Code',
          model: 'claude-sonnet-4-6',
          effort: 'high',
          countPolicy: OrchestratorCountPolicy.fixedOne,
          permission: OrchestratorRolePermission.write,
          fallback: OrchestratorFallback(
            agentId: 'codex',
            agentLabel: 'Codex',
            model: 'gpt-5.4-codex',
          ),
        ),
        OrchestratorRole(
          id: 'r2',
          stage: OrchestratorRoleStage.verify,
          name: '测试找茬',
          duty: '专攻边界与异常单测',
          agentId: 'codex',
          agentLabel: 'Codex',
          model: 'gpt-5.4-codex',
          effort: 'high',
          countPolicy: OrchestratorCountPolicy.fixedOne,
          permission: OrchestratorRolePermission.testOnly,
          fallback: OrchestratorFallback(
            agentId: 'antigravity',
            agentLabel: 'Antigravity',
            model: 'gemini-4-neon-high',
          ),
        ),
      ],
      rules: OrchestratorRules(
        reviewGate: true,
        isolateBranch: false,
        autoFallback: true,
        maxRejects: 2,
      ),
    ),
  ];

  /// Loads persisted modes from disk (deduplicating concurrent calls).
  /// Falls back cleanly to [defaultModes] if the file is missing or malformed.
  Future<void> load({bool force = false}) {
    if (_loaded && !force) return Future.value();
    return _loadingFuture ??= _load().whenComplete(() {
      _loadingFuture = null;
    });
  }

  Future<void> _load() async {
    final raw = await _storage.read();
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        final list = switch (decoded) {
          {'modes': final List items} => items,
          final List items => items,
          _ => null,
        };
        if (list != null) {
          final parsed = <OrchestratorMode>[];
          final seen = <String>{};
          for (final item in list) {
            if (item is! Map) continue;
            final mode = OrchestratorMode.fromJson(item);
            if (seen.add(mode.id)) parsed.add(mode);
          }
          if (parsed.isNotEmpty) {
            _modes = parsed;
          }
        }
      } on Object catch (error) {
        debugPrint('Ignoring malformed orchestrator modes JSON: $error');
      }
    }
    _loaded = true;
    notifyListeners();
  }

  /// Creates or updates [mode] (matched by [OrchestratorMode.id]) and writes
  /// the store atomically.
  Future<OrchestratorMode> save(OrchestratorMode mode) async {
    final now = DateTime.now();
    final trimmedName = mode.name.trim().isEmpty ? '未命名编排模式' : mode.name.trim();
    final trimmedDesc = mode.description.trim();
    final normalized = mode.copyWith(
      id: mode.id.trim().isEmpty
          ? 'mode-${now.millisecondsSinceEpoch}'
          : mode.id.trim(),
      name: trimmedName,
      description: trimmedDesc.isEmpty ? mode.autoDescription : trimmedDesc,
      createdAt: mode.createdAt ?? now,
      updatedAt: now,
    );
    final updated = List<OrchestratorMode>.of(_modes);
    final index = updated.indexWhere((m) => m.id == normalized.id);
    if (index >= 0) {
      updated[index] = normalized;
    } else {
      updated.add(normalized);
    }
    _modes = updated;
    _loaded = true;
    await _persist();
    notifyListeners();
    return normalized;
  }

  /// Deletes the mode with [id]. Returns true if a mode was removed.
  Future<bool> delete(String id) async {
    final index = _modes.indexWhere((m) => m.id == id);
    if (index < 0) return false;
    final updated = List<OrchestratorMode>.of(_modes)..removeAt(index);
    _modes = updated;
    await _persist();
    notifyListeners();
    return true;
  }

  /// Restores the built-in default modes (keeping custom user modes intact
  /// unless [replaceAll] is true).
  Future<void> resetDefaults({bool replaceAll = false}) async {
    final defaults = defaultModes();
    if (replaceAll) {
      _modes = defaults;
    } else {
      final defaultIds = {for (final m in defaults) m.id};
      _modes = [
        ...defaults,
        for (final m in _modes)
          if (!defaultIds.contains(m.id)) m,
      ];
    }
    _loaded = true;
    await _persist();
    notifyListeners();
  }

  Future<void> _persist() {
    final snapshot = jsonEncode({
      'version': schemaVersion,
      'modes': [for (final mode in _modes) mode.toJson()],
    });
    final pretty = const JsonEncoder.withIndent('  ').convert(
      jsonDecode(snapshot),
    );
    final next = _persistChain.then((_) => _storage.write('$pretty\n'));
    _persistChain = next.catchError((Object _) {});
    return next;
  }
}
