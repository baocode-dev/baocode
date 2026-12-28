import 'dart:async';

import 'package:flutter/foundation.dart';

import '../settings/user_settings.dart';

/// Whether a file opened from the explorer is a preview tab, replaced by
/// the next one until it is pinned: settings.json's
/// `workbench.editor.enablePreview`, as VS Code keeps it (anything but
/// `false` turns it on).
abstract final class EditorPreview {
  static const settingKey = 'workbench.editor.enablePreview';

  /// Whether preview tabs are on now.
  static final ValueNotifier<bool> on = ValueNotifier(true);

  static UserSettings? _settings;

  /// [value] as settings.json has it.
  static bool parse(Object? value) => value != false;

  /// [preview] as settings.json keeps it; null (not written) for on.
  static bool? setting(bool preview) => preview ? null : false;

  /// Sets [on] from [settings] now and whenever it changes, and keeps what
  /// is chosen there.
  static void follow(UserSettings settings) {
    _settings = settings;
    void update() => on.value = parse(settings[settingKey]);
    update();
    settings.addListener(update);
  }

  /// Turns preview tabs on or off, and keeps the choice.
  static void set(bool preview) {
    on.value = preview;
    final settings = _settings;
    if (settings == null) return;
    unawaited(
      settings.update(settingKey, setting(preview)).catchError((Object error) {
        // A settings file that does not parse is left as it is; its error
        // is shown, and the choice holds for the run.
        debugPrint('$settingKey not kept: $error');
      }),
    );
  }
}
