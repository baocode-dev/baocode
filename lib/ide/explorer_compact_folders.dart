import 'dart:async';

import 'package:flutter/foundation.dart';

import '../settings/user_settings.dart';

/// Whether the explorer renders folders in a compact form, compressing single
/// child folders into one row (`java/com/example`): settings.json's
/// `explorer.compactFolders`, as VS Code keeps it (anything but `false` turns
/// it on), one choice for every explorer (the IDE's and the side panel's).
abstract final class ExplorerCompactFolders {
  static const settingKey = 'explorer.compactFolders';

  /// Whether compact folders are on now.
  static final ValueNotifier<bool> on = ValueNotifier(true);

  static UserSettings? _settings;

  /// [value] as settings.json has it.
  static bool parse(Object? value) => value != false;

  /// [compact] as settings.json keeps it; null (not written) for on.
  static bool? setting(bool compact) => compact ? null : false;

  /// Sets [on] from [settings] now and whenever it changes, and keeps what is
  /// chosen there.
  static void follow(UserSettings settings) {
    _settings = settings;
    void update() => on.value = parse(settings[settingKey]);
    update();
    settings.addListener(update);
  }

  /// Turns compact folders on or off, and keeps the choice.
  static void set(bool compact) {
    on.value = compact;
    final settings = _settings;
    if (settings == null) return;
    unawaited(
      settings.update(settingKey, setting(compact)).catchError((Object error) {
        // A settings file that does not parse is left as it is; its error
        // is shown, and the choice holds for the run.
        debugPrint('$settingKey not kept: $error');
      }),
    );
  }

  static void toggle() => set(!on.value);
}
