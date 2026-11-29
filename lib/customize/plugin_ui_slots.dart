import 'dart:async';
import 'dart:convert';

import 'package:path/path.dart' as p;

import 'customization_store.dart';
import 'customizations.dart';
import 'plugin_slot_fs_stub.dart'
    if (dart.library.io) 'plugin_slot_fs_io.dart'
    as slot_fs;
import 'plugin_slot_http_stub.dart'
    if (dart.library.io) 'plugin_slot_http_io.dart'
    as slot_http;

enum PluginSlotKind { toggle, button }

String? _str(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;

class PluginSlotAction {
  const PluginSlotAction.writeFile(this.file, this.content)
    : url = null,
      method = 'POST',
      headers = const {},
      body = null;
  const PluginSlotAction.http(
    this.url, [
    this.method = 'POST',
    this.headers = const {},
    this.body,
  ]) : file = null,
       content = null;
  final String? file, content, body;
  final Uri? url;
  final String method;
  final Map<String, String> headers;
  static const allowedMethods = {'GET', 'POST', 'PUT', 'PATCH', 'DELETE'};
  static bool _safeHeader(String key, String value) {
    final name = key.trim();
    return name.isNotEmpty &&
        name.toLowerCase() != 'host' &&
        !name.contains('\r') &&
        !name.contains('\n') &&
        !value.contains('\r') &&
        !value.contains('\n');
  }

  static PluginSlotAction? parse(Object? raw) {
    if (raw is! Map<String, Object?>) return null;
    if (raw['type'] == 'writeFile') {
      final (f, c) = (_str(raw['file']), raw['content']);
      return f != null && c is String ? PluginSlotAction.writeFile(f, c) : null;
    }
    if (raw['type'] != 'http') return null;
    final u = Uri.tryParse(_str(raw['url']) ?? '');
    final m = (_str(raw['method']) ?? 'POST').toUpperCase();
    if (u == null || !isLoopbackHttpUri(u) || !allowedMethods.contains(m)) {
      return null;
    }
    final h = <String, String>{
      if (raw['headers'] case final Map<String, Object?> map)
        for (final e in map.entries)
          if (e.value case final String v when _safeHeader(e.key, v))
            e.key.trim(): v,
    };
    final b = raw['body'];
    return PluginSlotAction.http(u, m, h, b is String ? b : null);
  }
}

class PluginUiSlot {
  const PluginUiSlot(
    this.pluginName,
    this.kind,
    this.onLabel,
    this.offLabel, {
    this.stateFile,
    this.stateKey,
    this.stateDefault = false,
    this.onAction,
    this.offAction,
    this.action,
  });
  final String pluginName, onLabel, offLabel;
  final PluginSlotKind kind;
  final String? stateFile, stateKey;
  final bool stateDefault;
  final PluginSlotAction? onAction, offAction, action;
  String labelFor({required bool on}) => on ? onLabel : offLabel;
  static List<PluginUiSlot> parseAbovePrompt(
    String plugin,
    Map<String, Object?> manifest,
  ) {
    final ui = manifest['ui'];
    final raw = ui is Map<String, Object?> ? ui['slots'] : null;
    if (raw is! List<Object?>) return const [];
    final out = <PluginUiSlot>[];
    for (final e in raw.whereType<Map<String, Object?>>()) {
      if (e['slot'] != 'abovePrompt') continue;
      if (e['type'] == 'toggle') {
        final lbl = e['label'];
        final (onL, offL) = lbl is Map<String, Object?>
            ? (_str(lbl['on']), _str(lbl['off']))
            : (_str(lbl), _str(lbl));
        final onA = PluginSlotAction.parse(e['on']);
        final offA = PluginSlotAction.parse(e['off']);
        if (onL == null || offL == null || (onA ?? offA) == null) continue;
        final st = e['state'];
        final m = st is Map<String, Object?> ? st : null;
        final (f, k) = (_str(m?['file']), _str(m?['key']));
        final ok = f != null && k != null;
        out.add(
          PluginUiSlot(
            plugin,
            PluginSlotKind.toggle,
            onL,
            offL,
            stateFile: ok ? f : null,
            stateKey: ok ? k : null,
            stateDefault: m?['default'] == true,
            onAction: onA,
            offAction: offA,
          ),
        );
      } else if (e['type'] == 'button') {
        final l = _str(e['label']);
        final act = PluginSlotAction.parse(e['action']);
        if (l == null || act == null) continue;
        out.add(PluginUiSlot(plugin, PluginSlotKind.button, l, l, action: act));
      }
    }
    return out;
  }
}

bool isLoopbackHttpUri(Uri uri) =>
    (uri.scheme == 'http' || uri.scheme == 'https') &&
    const {'localhost', '127.0.0.1', '::1'}.contains(uri.host.toLowerCase());

const _protected = {
  'settings.json',
  'settings.local.json',
  'claude.md',
  '.claude.json',
  '.credentials.json',
  'credentials.json',
  'keybindings.json',
  'hooks',
  'plugins',
  'commands',
  'agents',
  'skills',
  'rules',
  'projects',
};

bool _isProtectedSegment(String segment, p.Context paths) {
  final trimmed = segment.trim();
  if (trimmed.isEmpty) return true;
  final normalized = paths.style == p.Style.windows
      ? trimmed.replaceAll(RegExp(r'[. ]+$'), '').toLowerCase()
      : trimmed.toLowerCase();
  return _protected.contains(normalized);
}

/// Resolves [raw] strictly within [configDir], blocking core Claude config.
String? resolvePluginConfigPath(
  String raw, {
  required String configDir,
  required String? homeDir,
  required p.Context paths,
}) {
  final t = raw.trim();
  if (t.isEmpty || t.contains('\x00')) return null;
  final home = t == '~' || t.startsWith('~/') || t.startsWith(r'~\');
  if (home && (homeDir == null || homeDir.isEmpty)) return null;
  final exp = home
      ? (t.length <= 2 ? homeDir! : paths.join(homeDir!, t.substring(2)))
      : (paths.isAbsolute(t) ? t : paths.join(configDir, t));
  final root = paths.normalize(paths.absolute(configDir));
  final target = paths.normalize(paths.absolute(exp));
  if (!paths.isWithin(root, target)) return null;
  final segs = paths.split(paths.relative(target, from: root));
  if (segs.isEmpty) return null;
  if (paths.style == p.Style.windows && segs.any((s) => s.contains(':'))) {
    return null;
  }
  return _isProtectedSegment(segs.first, paths) ? null : target;
}

typedef PluginHttpSender = Future<void> Function(
  Uri url, {
  String method,
  Map<String, String> headers,
  String? body,
});

/// Whether default host-backed plugin slots should auto-load when no explicit
/// [PluginUiSlotRunner] is injected.
bool get defaultPluginSlotsEnabled => slot_fs.defaultPluginSlotsEnabled;

class PluginUiSlotRunner {
  PluginUiSlotRunner({CustomizationStore? store, PluginHttpSender? sendHttp})
    : _store = store ?? CustomizationStore(),
      _sendHttp = sendHttp ?? slot_http.sendPluginSlotHttp;

  static final StreamController<void> _changes =
      StreamController<void>.broadcast();

  /// Fires when a plugin slot action mutates local toggle state, so sibling
  /// composer bars can refresh.
  static Stream<void> get onStateChanged => _changes.stream;

  static void notifyStateChanged() {
    if (!_changes.isClosed) _changes.add(null);
  }

  final CustomizationStore _store;
  final PluginHttpSender _sendHttp;
  Future<List<PluginUiSlot>> loadAbovePrompt({String? project}) async {
    if (!_store.supported) return const [];
    final out = <PluginUiSlot>[];
    final list = await _store.list(CustomizationKind.plugins, project: project);
    for (final it in list) {
      final isManifest = _store.paths.basename(it.path) == 'plugin.json';
      if (it.enabled != true || !isManifest) continue;
      try {
        final j = jsonDecode(await _store.read(it.path));
        if (j is Map<String, Object?>) {
          out.addAll(PluginUiSlot.parseAbovePrompt(it.name, j));
        }
      } on Object {
        /* ignore */
      }
    }
    return out;
  }

  Future<bool> readToggleState(PluginUiSlot s) async {
    final (f, k) = (s.stateFile, s.stateKey);
    if (f == null || k == null || !_store.supported) return s.stateDefault;
    final path = await _resolve(f);
    if (path == null) return s.stateDefault;
    try {
      final j = jsonDecode(await _store.read(path));
      if (j is Map<String, Object?> && j[k] is bool) return j[k]! as bool;
    } on Object {
      /* ignore */
    }
    return s.stateDefault;
  }

  Future<void> runAction(PluginSlotAction act) async {
    if (act.file case final f?) {
      if (!_store.supported) return;
      final path = await _resolve(f);
      if (path == null) throw ArgumentError.value(f, 'file');
      await _store.write(path, act.content ?? '');
      notifyStateChanged();
    } else if (act.url case final u?) {
      final method = act.method.toUpperCase();
      if (!isLoopbackHttpUri(u)) throw ArgumentError.value(u, 'url');
      if (!PluginSlotAction.allowedMethods.contains(method)) {
        throw ArgumentError.value(act.method, 'method');
      }
      await _sendHttp(u, method: method, headers: act.headers, body: act.body);
    }
  }

  Future<String?> _resolve(String raw) async {
    final configDir = await _store.config();
    final target = resolvePluginConfigPath(
      raw,
      configDir: configDir,
      homeDir: await _store.home(),
      paths: _store.paths,
    );
    if (target == null) return null;
    if (!_store.isLocal) return target;
    return slot_fs.verifyLocalPluginConfigPath(
      target,
      configDir: configDir,
      isProtected: (seg) => _isProtectedSegment(seg, _store.paths),
      paths: _store.paths,
    );
  }
}
