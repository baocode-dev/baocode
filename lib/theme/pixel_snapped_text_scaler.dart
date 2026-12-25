import 'package:flutter/painting.dart';

/// [base], with every size it gives rounded to a whole device pixel.
///
/// Windows rasterizes each glyph at the font's size in physical pixels; a
/// 13px font at 125% is drawn at 16.25 and its stems land between pixels,
/// which reads blurry next to native text. Rounding the size puts them back
/// on the pixel grid, at the cost of up to half a pixel of size.
class PixelSnappedTextScaler extends TextScaler {
  const PixelSnappedTextScaler(this.base, this.devicePixelRatio);

  final TextScaler base;
  final double devicePixelRatio;

  /// The effective device pixel ratio carried by [scaler] when pixel snapping
  /// is active (Windows), or null otherwise.
  static double? ratioFrom(TextScaler scaler) {
    if (scaler is! PixelSnappedTextScaler) return null;
    final dpr = scaler.devicePixelRatio;
    return dpr > 0 && dpr.isFinite ? dpr : null;
  }

  /// Rounds [value] to the nearest whole device pixel at [devicePixelRatio].
  static double snapPixel(double value, double devicePixelRatio) {
    if (devicePixelRatio <= 0 ||
        !devicePixelRatio.isFinite ||
        !value.isFinite) {
      return value;
    }
    return (value * devicePixelRatio).roundToDouble() / devicePixelRatio;
  }

  /// Floors [value] to a whole device pixel at [devicePixelRatio].
  static double floorPixel(double value, double devicePixelRatio) {
    if (devicePixelRatio <= 0 ||
        !devicePixelRatio.isFinite ||
        !value.isFinite) {
      return value;
    }
    return (value * devicePixelRatio).floorToDouble() / devicePixelRatio;
  }

  /// [style] with its explicit [TextStyle.height] adjusted so each line spans
  /// a whole number of device pixels under [scaler].
  ///
  /// Only changes styles that set both `fontSize` and `height` when [scaler]
  /// is a [PixelSnappedTextScaler] (Windows); leaves everything else alone.
  static TextStyle snapLineHeight(TextStyle style, TextScaler scaler) {
    final dpr = ratioFrom(scaler);
    final fontSize = style.fontSize;
    final height = style.height;
    if (dpr == null || fontSize == null || height == null) return style;
    final scaled = scaler.scale(fontSize);
    if (scaled <= 0 || !scaled.isFinite) return style;
    final physicalLine = (scaled * height * dpr).roundToDouble();
    if (physicalLine <= 0) return style;
    final snappedHeight = physicalLine / (scaled * dpr);
    if (snappedHeight == height) return style;
    return style.copyWith(height: snappedHeight);
  }

  @override
  double scale(double fontSize) {
    final scaled = base.scale(fontSize);
    if (devicePixelRatio <= 0 || !scaled.isFinite) return scaled;
    return (scaled * devicePixelRatio).roundToDouble() / devicePixelRatio;
  }

  @override
  @Deprecated('Use scale instead.')
  // ignore: deprecated_member_use
  double get textScaleFactor => base.textScaleFactor;

  @override
  bool operator ==(Object other) =>
      other is PixelSnappedTextScaler &&
      other.base == base &&
      other.devicePixelRatio == devicePixelRatio;

  @override
  int get hashCode => Object.hash(base, devicePixelRatio);

  @override
  String toString() => 'PixelSnappedTextScaler($base, dpr: $devicePixelRatio)';
}
