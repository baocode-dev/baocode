// A markdown file's front matter, rendered as a clean document header preview
// (lead description + understated inline metadata) rather than a boxed form.

import 'package:flutter/widgets.dart';

import '../../theme/app_theme.dart';
import '../../theme/workbench_theme.dart' show themeColors;

/// One of front matter's keys: its text, or its list's items; [inline]
/// when its text is on its own line, quoted or not (to be edited there).
typedef FrontMatterProperty = ({
  String key,
  String? text,
  List<String> items,
  bool inline,
});

/// [yaml]'s keys at the top, in order, each with its value: a scalar's
/// text unquoted, a block's lines joined, a list's items (`- item`, or
/// `[a, b]`). Null where a line is not that (it shows as YAML instead).
List<FrontMatterProperty>? parseFrontMatterProperties(String yaml) {
  final properties = <FrontMatterProperty>[];
  String? key;
  String? text;
  var items = <String>[];
  final more = <String>[];
  var inline = false;

  void close() {
    final current = key;
    if (current == null) return;
    final rest = more.join(' ').trim();
    final joined = [?text, if (rest.isNotEmpty) rest].join(' ').trim();
    properties.add((
      key: current,
      text: items.isEmpty ? joined : null,
      items: items,
      inline: inline && items.isEmpty && more.isEmpty,
    ));
    key = null;
    text = null;
    items = [];
    more.clear();
    inline = false;
  }

  final top = RegExp(r'^([^\s#:][^:]*):(?:\s+(.*))?$');
  for (final line in yaml.split(RegExp('\r\n|\r|\n'))) {
    if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
    if (!line.startsWith(RegExp(r'\s')) && !line.startsWith('-')) {
      final match = top.firstMatch(line);
      if (match == null) return null;
      close();
      key = match[1]!.trim();
      final value = match[2]?.trim() ?? '';
      if (value.startsWith('[') && value.endsWith(']')) {
        items = [
          for (final item in value.substring(1, value.length - 1).split(','))
            if (_unquoted(item.trim()) case final item when item.isNotEmpty)
              item,
        ];
      } else if (!value.startsWith('|') && !value.startsWith('>')) {
        if (value.isNotEmpty) text = _unquoted(value);
        inline = true;
      }
      continue;
    }
    if (key == null) return null;
    final trimmed = line.trim();
    if (trimmed.startsWith('- ') || trimmed == '-') {
      items.add(_unquoted(trimmed.substring(1).trim()));
    } else {
      more.add(trimmed);
    }
  }
  close();
  return properties.isEmpty ? null : properties;
}

/// [source], front matter with its fences (`---`), with [key]'s value
/// (on its own line) [value]: quoted as it was, else only where YAML needs
/// it. As it was when [key] is not there.
String setFrontMatterValue(String source, String key, String value) {
  final lines = source.split('\n');
  final pattern = RegExp('^${RegExp.escape(key)}:(?:\\s+(.*))?\$');
  for (final (i, line) in lines.indexed) {
    final match = pattern.firstMatch(line.trimRight());
    if (match == null) continue;
    final old = match[1]?.trim() ?? '';
    lines[i] = '$key: ${_quoted(value, like: old)}';
    return lines.join('\n');
  }
  return source;
}

/// [value] as YAML writes it: quoted as [like] was, else bare where it can
/// be read back as the same text.
String _quoted(String value, {required String like}) {
  String double() =>
      '"${value.replaceAll('\\', r'\\').replaceAll('"', r'\"')}"';
  if (like.startsWith('"')) return double();
  if (like.startsWith("'")) return "'${value.replaceAll("'", "''")}'";
  final bare =
      value.isNotEmpty &&
      value.trim() == value &&
      !RegExp(r'''^[-?:,\[\]{}#&*!|>'"%@`]''').hasMatch(value) &&
      !value.contains(': ') &&
      !value.contains(' #') &&
      !value.endsWith(':') &&
      !RegExp(
        r'^(true|false|yes|no|on|off|null|~|[-+]?[\d.]+)$',
        caseSensitive: false,
      ).hasMatch(value);
  return bare ? value : double();
}

/// [value] as YAML reads it quoted: `"…"` with its escapes, `'…'` with
/// `''` for a quote.
String _unquoted(String value) {
  if (value.length < 2) return value;
  final inner = value.substring(1, value.length - 1);
  if (value.startsWith('"') && value.endsWith('"')) {
    return inner.replaceAllMapped(
      RegExp(r'\\(.)'),
      (match) => switch (match[1]!) {
        'n' => '\n',
        't' => '\t',
        final other => other,
      },
    );
  }
  if (value.startsWith("'") && value.endsWith("'")) {
    return inner.replaceAll("''", "'");
  }
  return value;
}

/// Front matter rendered as a clean document header: a lead paragraph for
/// `description`/`summary`, understated inline metadata for remaining fields,
/// and a hairline divider below. Clicking reveals raw YAML when [onTap] is set.
class MarkdownFrontMatter extends StatelessWidget {
  const MarkdownFrontMatter({
    super.key,
    required this.properties,
    this.omitTitle,
    this.onTap,
  });

  final List<FrontMatterProperty> properties;

  /// Optional page header title already shown above the document: a matching
  /// `name` or `title` property is omitted to avoid repeating it.
  final String? omitTitle;

  /// Invoked when the user clicks the header to edit raw front matter YAML.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final normalizedOmit = omitTitle?.trim().toLowerCase();
    String? lead;
    final meta = <FrontMatterProperty>[];

    for (final prop in properties) {
      final keyLower = prop.key.trim().toLowerCase();
      final text = prop.text?.trim() ?? '';
      if ((keyLower == 'name' || keyLower == 'title') &&
          prop.items.isEmpty &&
          normalizedOmit != null &&
          normalizedOmit.isNotEmpty &&
          text.toLowerCase() == normalizedOmit) {
        continue;
      }
      if ((keyLower == 'description' || keyLower == 'summary') &&
          prop.items.isEmpty &&
          lead == null &&
          text.isNotEmpty) {
        lead = text;
        continue;
      }
      if (text.isEmpty && prop.items.isEmpty) continue;
      meta.add(prop);
    }

    if (lead == null && meta.isEmpty) return const SizedBox.shrink();

    final separator = themeColors['textSeparator.foreground'];
    final seen = <String, int>{};
    Widget content = Container(
      padding: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: separator.withValues(alpha: separator.a * 0.25),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (lead != null)
            Text(
              lead,
              style: TextStyle(
                color: AppColors.textMuted,
                fontSize: 13.5,
                height: 1.65,
              ),
            ),
          if (meta.isNotEmpty) ...[
            if (lead != null) const SizedBox(height: 10),
            Wrap(
              spacing: 14,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final prop in meta)
                  _MetaEntry(
                    key: ValueKey((
                      prop.key,
                      seen[prop.key] = (seen[prop.key] ?? 0) + 1,
                    )),
                    property: prop,
                  ),
              ],
            ),
          ],
        ],
      ),
    );

    if (onTap case final tap?) {
      content = MouseRegion(
        cursor: SystemMouseCursors.text,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: tap,
          child: content,
        ),
      );
    }
    return content;
  }
}

class _MetaEntry extends StatelessWidget {
  const _MetaEntry({super.key, required this.property});

  final FrontMatterProperty property;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      Text(
        property.key,
        style: TextStyle(color: AppColors.textFaint, fontSize: 12, height: 1.4),
      ),
      const SizedBox(width: 6),
      if (property.items.isNotEmpty)
        Wrap(
          spacing: 5,
          runSpacing: 4,
          children: [for (final item in property.items) _Tag(item)],
        )
      else
        Flexible(
          child: Text(
            property.text ?? '',
            style: TextStyle(
              color: AppColors.textMuted,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
        ),
    ],
  );
}

/// A list's item.
class _Tag extends StatelessWidget {
  const _Tag(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
    decoration: BoxDecoration(
      color: AppColors.inlineCodeBackground,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      text,
      style: AppFonts.uiCodeStyle(11.5)
          .copyWith(color: AppColors.textMuted, height: 1.5),
    ),
  );
}
