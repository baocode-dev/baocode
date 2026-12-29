import 'package:flutter/foundation.dart';

/// A user-defined tag attached to agent conversations in the sidebar.
///
/// When [label] is empty, the tag renders as a compact color dot; otherwise it
/// renders as a compact text pill on a tinted background. [color] is a theme
/// color identifier from [palette] (matching [CodiconIcon.color]); null uses
/// the active theme's neutral muted ink.
@immutable
class ThreadTag {
  const ThreadTag({required this.id, this.label = '', this.color});

  /// Theme color identifiers aligned with [ProjectIconPicker.colors], with
  /// chromatic colors first and neutral (`null`) last.
  static const List<String?> palette = <String?>[
    'charts.red',
    'charts.orange',
    'charts.yellow',
    'charts.green',
    'terminal.ansiCyan',
    'charts.blue',
    'charts.purple',
    'terminal.ansiMagenta',
    null,
  ];

  /// Stable identifier persisted in `state.json`.
  final String id;

  /// Optional display text (trimmed); empty means a color-only dot tag.
  final String label;

  /// Theme color id (e.g. `'charts.red'`), or null for neutral ink.
  final String? color;

  bool get hasLabel => label.isNotEmpty;
  bool get isColorOnly => label.isEmpty;

  /// Null for invalid or unrecognized entries.
  static ThreadTag? fromJson(Object? json) => switch (json) {
    {'id': final String id} when id.isNotEmpty => ThreadTag(
      id: id,
      label: switch (json['label']) {
        final String text => text.trim(),
        _ => '',
      },
      color: switch (json['color']) {
        final String colorId when colorId.isNotEmpty => colorId,
        _ => null,
      },
    ),
    _ => null,
  };

  Map<String, Object?> toJson() => {
    'id': id,
    if (label.isNotEmpty) 'label': label,
    'color': ?color,
  };

  ThreadTag copyWith({String? label, Object? color = _keepColor}) => ThreadTag(
    id: id,
    label: label != null ? label.trim() : this.label,
    color: identical(color, _keepColor) ? this.color : color as String?,
  );

  static const Object _keepColor = Object();

  @override
  bool operator ==(Object other) =>
      other is ThreadTag &&
      other.id == id &&
      other.label == label &&
      other.color == color;

  @override
  int get hashCode => Object.hash(id, label, color);

  @override
  String toString() => 'ThreadTag($id, label: $label, color: $color)';
}
