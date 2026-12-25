import 'dart:async';

import 'package:flutter/foundation.dart';

import '../settings/user_settings.dart' show GlobalStorage;

/// The widths the user dragged full-page views' list panes to (Customize,
/// Plugins), kept in the app's global storage so they come back as they were
/// left. `null` (a double click on the sash) puts a pane back to its default.
/// Not kept where there is no [storage] (a test's).
abstract final class PaneWidths {
  /// The app's, set as it starts (main.dart).
  static GlobalStorage? storage;

  static const customizeList = 'customize.listWidth';
  static const pluginsList = 'plugins.listWidth';

  static final Map<String, Timer> _pending = {};

  /// The width kept as [key]; null where none is.
  static double? of(String key) => storage?.get<num>(key)?.toDouble();

  /// Keeps [width] as [key], a moment after the last change: a drag reports
  /// each of its moves.
  static void remember(String key, double? width) {
    final storage = PaneWidths.storage;
    if (storage == null) return;
    _pending.remove(key)?.cancel();
    if (width == null) {
      _write(storage, key, null);
      return;
    }
    _pending[key] = Timer(const Duration(milliseconds: 250), () {
      _pending.remove(key);
      _write(storage, key, width);
    });
  }

  static void _write(GlobalStorage storage, String key, double? width) =>
      unawaited(
        storage.set(key, width).catchError((Object error) {
          debugPrint('$error');
        }),
      );
}
