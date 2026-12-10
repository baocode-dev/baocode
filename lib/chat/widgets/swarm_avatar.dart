import 'package:flutter/material.dart';

/// A small, locally drawn worker bee. The name, not a row's position, chooses
/// its color, so filtering the board never changes a member's identity.
class SwarmAvatar extends StatelessWidget {
  const SwarmAvatar({
    super.key,
    required this.name,
    this.coordinator = false,
    this.size = 32,
    this.inactive = false,
  });

  final String name;
  final bool coordinator;
  final double size;
  final bool inactive;

  static Color colorFor(String name, Brightness brightness) {
    // Three contrasting identity hues; labels carry identity beyond color.
    const light = [Color(0xff2a78d6), Color(0xffeb6834), Color(0xff1baf7a)];
    const dark = [Color(0xff3987e5), Color(0xffd95926), Color(0xff199e70)];
    var hash = 0;
    for (final code in name.codeUnits) {
      hash = (hash * 31 + code) & 0x7fffffff;
    }
    return (brightness == Brightness.dark ? dark : light)[hash % light.length];
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final tint = inactive
        ? Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.45)
        : coordinator
        ? const Color(0xffe6b94a)
        : colorFor(name, brightness);
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: SizedBox.square(
          dimension: size,
          child: CustomPaint(
            painter: _BeePainter(tint, coordinator: coordinator),
          ),
        ),
      ),
    );
  }
}

class _BeePainter extends CustomPainter {
  const _BeePainter(this.tint, {required this.coordinator});

  final Color tint;
  final bool coordinator;

  // Original pixel drawing: wings, striped body, eye and feet. Kept in code
  // so avatars need no network, image decode or per-member asset cache.
  static const _pixels = [
    '          ww    ',
    '         wWWw   ',
    '    d    wWw    ',
    '    dd   ww     ',
    '   dLLddddddd   ',
    '  dLLLLddLLddD  ',
    ' dLWeLLddLLddDD ',
    ' dLLeLLddLLddDDD',
    ' dLLLLLddLLddDD ',
    '  dMMMMddMMddD  ',
    '   dMMddMMMdd   ',
    '    dddddddd    ',
    '     d  d      ',
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final unit = size.shortestSide / 18;
    final origin = Offset((size.width - unit * 16) / 2, unit * 2.5);
    final paint = Paint()..isAntiAlias = false;
    final colors = <String, Color>{
      'L': Color.lerp(tint, Colors.white, 0.28)!,
      'M': tint,
      'D': Color.lerp(tint, Colors.black, 0.22)!,
      'd': Color.lerp(tint, const Color(0xff16191f), 0.78)!,
      'e': const Color(0xff0f1217),
      'W': const Color(0xffe7eff6),
      'w': const Color(0xff8fa9c1),
    };
    for (var y = 0; y < _pixels.length; y++) {
      final row = _pixels[y];
      for (var x = 0; x < row.length; x++) {
        final color = colors[row[x]];
        if (color == null) continue;
        paint.color = color;
        canvas.drawRect(
          Rect.fromLTWH(origin.dx + x * unit, origin.dy + y * unit, unit, unit),
          paint,
        );
      }
    }
    if (coordinator) {
      paint.color = const Color(0xfff8d97c);
      for (final cell in const [
        Offset(4, 1),
        Offset(6, 0),
        Offset(8, 1),
        Offset(4, 2),
        Offset(5, 2),
        Offset(6, 2),
        Offset(7, 2),
        Offset(8, 2),
      ]) {
        canvas.drawRect(
          Rect.fromLTWH(
            origin.dx + cell.dx * unit,
            (cell.dy + 1) * unit,
            unit,
            unit,
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_BeePainter old) =>
      old.tint != tint || old.coordinator != coordinator;
}
