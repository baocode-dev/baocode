/// What the agent suggests the user send next, written by itself at the
/// end of its reply, each as `[$buttonTag:…]` (or legacy `<$tag>…</$tag>`):
/// no request of its own. Shown over the composer, apart from what it said
/// (see [AssistantTextItem.text]), while the user has them on
/// (`chat.promptSuggestions`, [PromptSuggestions]).
abstract final class ReplySuggestions {
  /// Legacy XML tag, still parsed for earlier conversations and models.
  static const tag = 'reply_suggestion';

  /// Current button marker name: `[next-button:…]`.
  static const buttonTag = 'next-button';

  /// The most shown.
  static const max = 4;

  /// The longest shown, in characters: a line to send, not a message.
  static const maxLength = 80;

  /// What the agent is told, with the user's message, when they turn them
  /// on (or with the first message, on).
  ///
  /// Uses plain `[next-button:…]` tokens on a clean final line rather than
  /// XML tags, which many models turned into tool calls or varied markup
  /// (#1276).
  static const on =
      '<system-reminder>Reply suggestions are on: the user turned them on '
      'in BaoCode. When you finish your turn and hand back to them, end your '
      'last message with two to four things they might send you next: in '
      'their voice and their language, short (about 20 Chinese characters, '
      'or 10 words, at most), different ways on (go ahead, change course, '
      'ask); some may go well together. They pick what to send, edit it and '
      'send it. The app shows them apart from your message: do not speak of '
      'them. None while you are still working.\n'
      '\n'
      'Write them once, as plain text on the very last line of your final '
      'message, not as a tool call: space-separated as [$buttonTag:…], with '
      'nothing else on the line and NO text, note, or line after the last '
      'closing bracket — finish all prose and tool calls first, then stop '
      'immediately after the last [$buttonTag:…].\n'
      '\n'
      'Right (only at the very end, nothing else on or after the line):\n'
      '[$buttonTag:Run the tests first] '
      '[$buttonTag:Why did the filter not apply?]\n'
      '\n'
      'Wrong:\n'
      '- [$buttonTag:Run the tests first] [$buttonTag:Commit it] '
      '(no list marker, number, or text before the first one)\n'
      'Next: [$buttonTag:Run the tests first] '
      '(nothing else on the line)\n'
      '[$buttonTag:Run the tests first] [$buttonTag:Commit it] followed by '
      'another sentence, status note, or paragraph '
      '(never put them in the middle or add any postscript after them)\n'
      '- a code block or tool call around them\n'
      '- [$buttonTag:Want me to run the tests?] '
      '(your voice: write what the user would say)</system-reminder>';

  /// With each message after, a word.
  static const stillOn =
      '<system-reminder>Reply suggestions still on: once all prose and tools '
      'are done, end your final message with two to four short ones in the '
      "user's voice as plain text on the very last line — nothing else on "
      'the line, never in the middle, and NO text after them: '
      '[$buttonTag:…] [$buttonTag:…].</system-reminder>';

  /// Once, when they turn them off.
  static const off =
      '<system-reminder>Reply suggestions are off: the user turned them off '
      'in BaoCode. Write no more [$buttonTag:…].</system-reminder>';

  /// What to tell the agent with a message, suggestions [wanted] or not:
  /// [told], what it was last told this run (none yet); [suggested],
  /// whether its last reply has suggestions (told before this run).
  static List<String> notes({
    required bool wanted,
    required bool? told,
    required bool suggested,
  }) => switch ((wanted, told)) {
    (true, true) => const [stillOn],
    (true, _) => const [on],
    (false, true) => const [off],
    (false, null) when suggested => const [off],
    _ => const [],
  };

  /// [text] without the suggestions at its end (including one still being
  /// written while streaming) or on standalone `[next-button:…]` lines in the
  /// middle outside fenced code blocks: what the agent said. Inline prose
  /// mentions and code stay intact.
  static String strip(String text) => _parse(text).stripped;

  /// The suggestions in [text], each whole; at most [max], none too long.
  /// Accepts both `[next-button:…]` (at the end or on standalone lines outside
  /// fenced code blocks, taking the last block) and legacy
  /// `<reply_suggestion>…</reply_suggestion>` at the end (where each line of a
  /// tag is one, as some models put them all in one).
  static List<String> of(String text) => _parse(text).suggestions;

  /// [text] with [suggestions] at its end, as the agent writes them.
  static String write(String text, List<String> suggestions) =>
      suggestions.isEmpty
      ? text
      : '$text\n${suggestions.map((said) => '[$buttonTag:$said]').join(' ')}';

  static const _open = '<$tag>';
  static const _buttonPrefix = '[$buttonTag';
  static const _buttonOpen = '[$buttonTag:';

  /// What one says: a `[next-button:…]` token (also tolerating a full-width
  /// colon), or a legacy `<reply_suggestion>…</reply_suggestion>` tag.
  static final _whole = RegExp(
    '\\[$buttonTag[:：]([^\\]\\r\\n]*)\\]|<$tag>([^<]*)</$tag>',
  );

  /// Before each, a list's marker some models put there.
  static const _marker = r'(?:(?:[-*•]|\d+[.)])[ \t]*)?';

  static const _completeButton = '(?<!`)\\[$buttonTag[:：][^\\]\\r\\n]*\\]';
  static const _completeXml = '<$tag>[^<]*</$tag>';
  static const _complete = '(?:$_completeButton|$_completeXml)';

  /// A standalone line consisting only of one or more `[next-button:…]` tokens
  /// (with optional list markers and horizontal whitespace).
  static final _standaloneButtonLine = RegExp(
    '^[ \\t]*$_marker$_completeButton'
    '(?:[ \\t\\u00A0\\u3000]*$_marker$_completeButton)*'
    '[ \\t\\u00A0\\u3000]*\$',
  );

  /// Opening or closing CommonMark fenced code block line.
  static final _codeFence = RegExp(r'^[ \t]{0,3}(`{3,}|~{3,})(.*)$');

  /// Whole ones (button or legacy XML); then perhaps one under way, its end
  /// not yet whole (not one in code, e.g. `` `[next-button:…]` `` or
  /// `` `<tag>` ``); or the start of its marker/tag.
  static final _tail = RegExp(
    '(?:\\s*$_marker$_complete)*'
    '(?:'
    '\\s*$_marker(?<!`)\\[$buttonTag[:：][^\\]\\r\\n]*'
    '|\\s*(?<=^|\\s)$_marker(\\[[a-z-]*)'
    '|\\s*$_marker<$tag>(?:[^<`][^<]*)?(?:</?[a-z_]*)?'
    '|\\s*(<[a-z_]*)'
    '|\\s*'
    ')\$',
  );

  static const _cacheLimit = 256;

  /// Bounded identity-keyed LRU cache for parsed `(stripped, suggestions)`
  /// results. Avoids repeating regex scans across frequent rebuilds when
  /// [AssistantTextItem.text] and [AssistantTextItem.suggestions] read the
  /// same `raw` string instance.
  static final Map<String, ({String stripped, List<String> suggestions})>
  _cache = Map.identity();

  static ({String stripped, List<String> suggestions}) _parse(String text) {
    final cached = _cache.remove(text);
    if (cached != null) {
      _cache[text] = cached;
      return cached;
    }

    var tailAt = _tailAt(text);
    if (tailAt != null &&
        _hasCodeFence(text) &&
        _isInsideCodeFence(text, _firstNonWhitespace(text, tailAt))) {
      tailAt = null;
    }
    final body = tailAt == null ? text : text.substring(0, tailAt);
    final tailSuggestions = tailAt == null
        ? const <String>[]
        : _extractValid(text, tailAt);

    final String stripped;
    final List<String> suggestions;
    if (body.contains(_buttonPrefix)) {
      final mid = _stripMidButtons(body);
      stripped = mid.stripped;
      suggestions = tailSuggestions.isNotEmpty
          ? tailSuggestions
          : mid.suggestions;
    } else {
      stripped = body;
      suggestions = tailSuggestions;
    }
    final result = (stripped: stripped, suggestions: suggestions);
    if (_cache.length >= _cacheLimit) {
      _cache.remove(_cache.keys.first);
    }
    _cache[text] = result;
    return result;
  }

  static List<String> _extractValid(String text, [int start = 0]) {
    final extracted = [
      for (final match in _whole.allMatches(text, start))
        for (final line in (match[1] ?? match[2]!).split('\n'))
          if (line.trim() case final said
              when said.isNotEmpty && said.length <= maxLength)
            said,
    ];
    if (extracted.isEmpty) return const [];
    return List<String>.unmodifiable(
      extracted.length > max ? extracted.sublist(0, max) : extracted,
    );
  }

  static List<String> _extractFromLines(
    List<({String content, String eol, _LineKind kind})> lines,
    int start,
    int end,
  ) {
    final extracted = <String>[];
    for (var i = start; i <= end; i++) {
      if (lines[i].kind != _LineKind.button) continue;
      for (final match in _whole.allMatches(lines[i].content)) {
        final said = (match[1] ?? match[2]!).trim();
        if (said.isNotEmpty && said.length <= maxLength) {
          extracted.add(said);
          if (extracted.length == max) {
            return List<String>.unmodifiable(extracted);
          }
        }
      }
    }
    return extracted.isEmpty ? const [] : List<String>.unmodifiable(extracted);
  }

  static bool _hasCodeFence(String text) =>
      text.contains('```') || text.contains('~~~');

  static int _firstNonWhitespace(String text, int start) {
    var i = start;
    while (i < text.length && _isWhitespace(text.codeUnitAt(i))) {
      i++;
    }
    return i;
  }

  /// Updates fenced code block state across one line (without its line ending).
  static ({int? char, int len}) _stepFence(
    String line,
    int? fenceChar,
    int fenceLen,
  ) {
    final match = _codeFence.firstMatch(line);
    if (match == null) return (char: fenceChar, len: fenceLen);
    final marker = match[1]!;
    final rest = match[2]!;
    final ch = marker.codeUnitAt(0);
    if (fenceChar == null) {
      if (ch == 0x60 /* ` */ && rest.contains('`')) {
        return (char: null, len: 0);
      }
      return (char: ch, len: marker.length);
    }
    if (ch == fenceChar && marker.length >= fenceLen && rest.trim().isEmpty) {
      return (char: null, len: 0);
    }
    return (char: fenceChar, len: fenceLen);
  }

  /// Whether character [offset] in [text] lies inside an open fenced code
  /// block.
  static bool _isInsideCodeFence(String text, int offset) {
    var pos = 0;
    int? fenceChar;
    var fenceLen = 0;
    while (pos < offset) {
      final nl = text.indexOf('\n', pos);
      if (nl < 0 || nl >= offset) break;
      final lineEnd = nl > pos && text.codeUnitAt(nl - 1) == 0x0D ? nl - 1 : nl;
      final next = _stepFence(
        text.substring(pos, lineEnd),
        fenceChar,
        fenceLen,
      );
      fenceChar = next.char;
      fenceLen = next.len;
      pos = nl + 1;
    }
    return fenceChar != null;
  }

  /// Strips standalone `[next-button:…]` lines (outside fenced code blocks)
  /// from [body], collapsing redundant blank lines left at the seam, and
  /// returns the last non-empty suggestion block found.
  static ({String stripped, List<String> suggestions}) _stripMidButtons(
    String body,
  ) {
    final lines = <({String content, String eol, _LineKind kind})>[];
    var pos = 0;
    int? fenceChar;
    var fenceLen = 0;
    var hasButtonLine = false;
    while (pos < body.length) {
      final start = pos;
      final nl = body.indexOf('\n', pos);
      final int lineEnd;
      final String eol;
      if (nl < 0) {
        lineEnd = body.length;
        eol = '';
        pos = body.length;
      } else if (nl > start && body.codeUnitAt(nl - 1) == 0x0D) {
        lineEnd = nl - 1;
        eol = '\r\n';
        pos = nl + 1;
      } else {
        lineEnd = nl;
        eol = '\n';
        pos = nl + 1;
      }
      final content = body.substring(start, lineEnd);
      final next = _stepFence(content, fenceChar, fenceLen);
      final inFence = fenceChar != null || next.char != null;
      fenceChar = next.char;
      fenceLen = next.len;

      final _LineKind kind;
      if (inFence) {
        kind = _LineKind.prose;
      } else if (content.trim().isEmpty) {
        kind = _LineKind.blank;
      } else if (content.contains(_buttonPrefix) &&
          _standaloneButtonLine.hasMatch(content)) {
        kind = _LineKind.button;
        hasButtonLine = true;
      } else {
        kind = _LineKind.prose;
      }
      lines.add((content: content, eol: eol, kind: kind));
    }
    if (!hasButtonLine) {
      return (stripped: body, suggestions: const []);
    }

    final n = lines.length;
    final dropped = List<bool>.filled(n, false);
    var lastSuggestions = const <String>[];

    var i = 0;
    while (i < n) {
      if (lines[i].kind != _LineKind.button) {
        i++;
        continue;
      }
      final runStart = i;
      var runEnd = i;
      var scan = i + 1;
      while (scan < n && lines[scan].kind != _LineKind.prose) {
        if (lines[scan].kind == _LineKind.button) runEnd = scan;
        scan++;
      }

      final extracted = _extractFromLines(lines, runStart, runEnd);
      if (extracted.isNotEmpty) lastSuggestions = extracted;

      for (var k = runStart; k <= runEnd; k++) {
        dropped[k] = true;
      }

      var bStart = runStart;
      while (bStart > 0 &&
          !dropped[bStart - 1] &&
          lines[bStart - 1].kind == _LineKind.blank) {
        bStart--;
      }
      var aEnd = runEnd;
      while (aEnd + 1 < n && lines[aEnd + 1].kind == _LineKind.blank) {
        aEnd++;
      }

      final hasProseBefore = bStart > 0 && !dropped[bStart - 1];
      final hasProseAfter = aEnd + 1 < n;
      if (!hasProseBefore || !hasProseAfter) {
        for (var k = bStart; k < runStart; k++) {
          dropped[k] = true;
        }
        for (var k = runEnd + 1; k <= aEnd; k++) {
          dropped[k] = true;
        }
      } else if (bStart < runStart && aEnd > runEnd) {
        for (var k = runEnd + 1; k <= aEnd; k++) {
          dropped[k] = true;
        }
      }

      i = runEnd + 1;
    }

    var lastKept = -1;
    for (var k = n - 1; k >= 0; k--) {
      if (!dropped[k]) {
        lastKept = k;
        break;
      }
    }
    if (lastKept < 0) {
      return (stripped: '', suggestions: lastSuggestions);
    }

    final dropTrailingEol = lastKept < n - 1;
    final out = StringBuffer();
    for (var k = 0; k <= lastKept; k++) {
      if (dropped[k]) continue;
      out.write(lines[k].content);
      if (k < lastKept || !dropTrailingEol) {
        out.write(lines[k].eol);
      }
    }
    return (stripped: out.toString(), suggestions: lastSuggestions);
  }

  /// Earliest character index in [text] where a valid suggestion tail could
  /// begin (or null when no suggestion opener or partial opener exists).
  static int? _scanStart(String text) {
    final len = text.length;
    var anchor = len;

    final lb = text.lastIndexOf('[');
    if (lb >= 0) {
      final firstButton = text.indexOf(_buttonPrefix);
      if (firstButton >= 0) {
        if (firstButton < anchor) anchor = firstButton;
      } else if (_buttonOpen.startsWith(text.substring(lb))) {
        if (lb < anchor) anchor = lb;
      }
    }

    final lt = text.lastIndexOf('<');
    if (lt >= 0) {
      final firstXml = text.indexOf(_open);
      if (firstXml >= 0) {
        if (firstXml < anchor) anchor = firstXml;
      } else if (_open.startsWith(text.substring(lt))) {
        if (lt < anchor) anchor = lt;
      }
    }

    if (anchor == len) return null;

    // Step left across any optional list marker (`- `, `* `, `• `, `1. `, `2) `)
    // and leading whitespace so `_tail.firstMatch(text, start)` matches the
    // exact same start index as scanning from 0 without walking the full body.
    var i = anchor;
    while (i > 0 && _isInlineSpace(text.codeUnitAt(i - 1))) {
      i--;
    }
    if (i > 0) {
      final prev = text.codeUnitAt(i - 1);
      if (prev == 0x2D /* - */ ||
          prev == 0x2A /* * */ ||
          prev == 0x2022 /* • */ ) {
        i--;
      } else if (prev == 0x2E /* . */ || prev == 0x29 /* ) */ ) {
        var j = i - 1;
        while (j > 0 && _isAsciiDigit(text.codeUnitAt(j - 1))) {
          j--;
        }
        if (j < i - 1) i = j;
      }
    }
    while (i > 0 && _isWhitespace(text.codeUnitAt(i - 1))) {
      i--;
    }
    return i;
  }

  static bool _isInlineSpace(int cu) => cu == 0x20 || cu == 0x09;

  static bool _isAsciiDigit(int cu) => cu >= 0x30 && cu <= 0x39;

  static bool _isWhitespace(int cu) =>
      cu == 0x20 ||
      cu == 0x09 ||
      cu == 0x0A ||
      cu == 0x0D ||
      cu == 0x0B ||
      cu == 0x0C ||
      cu == 0xA0 ||
      cu == 0xFEFF ||
      cu == 0x3000;

  /// Where the suggestions at the end of [text] start (the space before
  /// them too); null when there are none.
  static int? _tailAt(String text) {
    // Cheap first: neither format's opener, nor the start of one at the end.
    final start = _scanStart(text);
    if (start == null) return null;
    final match = _tail.allMatches(text, start).firstOrNull;
    if (match == null || match.start == match.end) return null;
    // A bracket/tag start at the end that is not theirs: none.
    if (match[1] case final open? when !_buttonOpen.startsWith(open)) {
      return null;
    }
    if (match[2] case final open? when !_open.startsWith(open)) {
      return null;
    }
    final at = match.start;
    // Only space before: nothing said.
    if (text.substring(at).trim().isEmpty) return null;
    return at;
  }
}

enum _LineKind { prose, blank, button }
