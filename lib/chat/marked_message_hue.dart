import 'package:flutter/foundation.dart';

/// How far a marked message's colour is turned from the theme's accent hue:
/// settings.json's `chat.markedMessageHue`, as Settings → Appearance picks
/// it. Unset: [split].
enum MarkedMessageHue {
  /// 150°: split complementary, the default.
  split(150),

  /// 180°: complementary.
  complementary(180),

  /// 120°: triadic.
  triadic(120),

  /// 90°: tetradic.
  tetradic(90);

  const MarkedMessageHue(this.degrees);

  /// How many degrees the hue is turned from the accent's.
  final int degrees;

  static const settingKey = 'chat.markedMessageHue';

  /// [value] as settings.json has it.
  static MarkedMessageHue parse(Object? value) => switch (value) {
    'complementary' => complementary,
    'triadic' => triadic,
    'tetradic' => tetradic,
    _ => split,
  };

  /// As settings.json keeps it; null (not written) for [split].
  Object? get setting => this == split ? null : name;

  /// The choice the chats follow now; main() keeps it to settings.json
  /// ([follow]).
  static final ValueNotifier<MarkedMessageHue> current = ValueNotifier(split);

  /// Sets [current] from [read] now and whenever [changes] notifies.
  static void follow(Listenable changes, Object? Function() read) {
    void update() => current.value = parse(read());
    update();
    changes.addListener(update);
  }
}
