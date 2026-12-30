import 'package:flutter/foundation.dart' show Listenable;

/// Whether single-pane side panel and bottom terminal visibility are kept
/// independently per conversation: the `chat.isolatePanelVisibilityPerSession`
/// setting, off unless set to true.
abstract final class SessionPanelIsolationSetting {
  static const settingKey = 'chat.isolatePanelVisibilityPerSession';

  /// Written when on; off, the setting is left out.
  static const on = true;

  /// Off unless set to true.
  static bool enabled(Object? setting) => setting == true;

  /// The setting as it is now, what tells it changed, and what sets it;
  /// main() points them at settings.json.
  static bool Function() current = () => false;
  static Listenable? changes;
  static void Function(bool value)? write;
}
