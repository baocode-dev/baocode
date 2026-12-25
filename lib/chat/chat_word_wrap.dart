import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderBox;

import '../settings/user_settings.dart';

/// Whether overflowing code blocks and tables in chat messages wrap to the
/// message width instead of scrolling sideways: settings.json's
/// `chat.wordWrap` (`true` when on; omitted when off). One persistent choice
/// shared across all chat message content, independent of the code editor's
/// `editor.wordWrap`.
abstract final class ChatWordWrap {
  static const settingKey = 'chat.wordWrap';

  /// Whether chat message content wraps now.
  static final ValueNotifier<bool> on = ValueNotifier(false);

  static UserSettings? _settings;
  static VoidCallback? _unfollow;

  /// The block whose context menu triggered the current [on] change, visible
  /// synchronously to listeners while [on] notifies so the enclosing history
  /// can keep that block (or the line under the pointer) still on screen.
  static RenderBox? _toggleAnchor;
  static RenderBox? get toggleAnchor => _toggleAnchor;

  /// [value] as settings.json has it.
  static bool parse(Object? value) => value == true;

  /// [wrap] as settings.json keeps it; null (not written) for off.
  static bool? setting(bool wrap) => wrap ? true : null;

  /// Sets [on] from [settings] now and whenever it changes, and keeps what is
  /// chosen there.
  static void follow(UserSettings settings) {
    _unfollow?.call();
    _settings = settings;
    void update() => on.value = parse(settings[settingKey]);
    update();
    settings.addListener(update);
    _unfollow = () {
      settings.removeListener(update);
      if (identical(_settings, settings)) _settings = null;
    };
  }

  /// Detaches any followed [UserSettings] and resets [on] (for tests).
  @visibleForTesting
  static void reset() {
    _unfollow?.call();
    _unfollow = null;
    _settings = null;
    _toggleAnchor = null;
    on.value = false;
  }

  /// Wraps chat message content, or not, and keeps the choice.
  static void set(bool wrap, {RenderBox? anchor}) {
    _toggleAnchor = anchor;
    try {
      on.value = wrap;
    } finally {
      _toggleAnchor = null;
    }
    final settings = _settings;
    if (settings == null) return;
    unawaited(
      settings.update(settingKey, setting(wrap)).catchError((Object error) {
        // A settings file that does not parse is left as it is; its error
        // is shown, and the choice holds for the run.
        debugPrint('$settingKey not kept: $error');
      }),
    );
  }

  static void toggle({RenderBox? anchor}) => set(!on.value, anchor: anchor);
}
