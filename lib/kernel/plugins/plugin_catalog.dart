import '../agent_kernel.dart';
import 'plugin_event_codec.dart';
import 'plugin_process.dart';

/// [SessionCatalog] implementation that forwards `catalog/*` RPCs to a plugin's
/// [PluginProcess].
class PluginSessionCatalog
    implements SessionCatalog, DeletesSessionIn, MovesSessions {
  const PluginSessionCatalog(this._process);

  final PluginProcess _process;

  @override
  Future<List<ProjectRecord>> projects() async {
    try {
      final result = await _process.request('catalog/projects');
      final list = switch (result) {
        final List items => items,
        {'projects': final List items} => items,
        _ => const <Object?>[],
      };
      return [
        for (final entry in list) ?PluginEventCodec.decodeProjectRecord(entry),
      ];
    } on Object {
      return const [];
    }
  }

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async {
    try {
      final result = await _process.request('catalog/sessionsIn', {'cwd': cwd});
      final list = switch (result) {
        final List items => items,
        {'sessions': final List items} => items,
        _ => const <Object?>[],
      };
      return [
        for (final entry in list) ?PluginEventCodec.decodeSessionRecord(entry),
      ];
    } on Object {
      return const [];
    }
  }

  @override
  Future<void> delete(String id) async {
    await _process.request('catalog/delete', {'id': id});
  }

  @override
  Future<void> deleteIn(String id, String cwd) async {
    await _process.request('catalog/delete', {'id': id, 'cwd': cwd});
  }

  @override
  Future<int> moveSessions(String from, String to) async {
    final result = await _process.request('catalog/moveSessions', {
      'from': from,
      'to': to,
    });
    return switch (result) {
      final num count => count.toInt(),
      {'moved': final num count} => count.toInt(),
      _ => 0,
    };
  }
}
