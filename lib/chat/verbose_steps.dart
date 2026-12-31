import 'package:flutter/foundation.dart';

/// How detailed agent process steps appear in a conversation: settings.json's
/// `chat.verboseSteps`, as Settings → Appearance picks it. Unset: `false`
/// (compact, quiet single-line folding with a fixed live status slot).
///
/// When enabled (`true`), restores verbose process rendering: multi-step
/// thresholds, live running step rows under collapsed folds, detailed
/// `WorkFoldLine` step tallies/thumbnails, and whimsical activity status.
abstract final class ChatVerboseSteps {
  static const settingKey = 'chat.verboseSteps';

  /// [value] as settings.json has it.
  static bool parse(Object? value) => value == true;

  /// As settings.json keeps it; null (not written) for the default (`false`).
  static Object? setting(bool on) => on ? true : null;

  /// Whether verbose process mode is active; main() keeps it to settings.json
  /// ([follow]).
  static final ValueNotifier<bool> enabled = ValueNotifier(false);

  /// Sets [enabled] from [read] now and whenever [changes] notifies.
  static void follow(Listenable changes, Object? Function() read) {
    void update() => enabled.value = parse(read());
    update();
    changes.addListener(update);
  }
}
