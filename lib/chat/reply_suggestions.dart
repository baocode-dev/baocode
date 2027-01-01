/// What the agent suggests the user send next, written by itself at the
/// end of its reply as pure bracketed items `[…] […]` on the final line (or
/// legacy `[$buttonTag:…]` / `<$tag>…</$tag>`): no request of its own. Shown
/// over the composer, apart from what it said (see [AssistantTextItem.text]),
/// while the user has them on (`chat.promptSuggestions`, [PromptSuggestions]).
abstract final class ReplySuggestions {
  /// Legacy XML tag, still parsed for earlier conversations and models.
  static const tag = 'reply_suggestion';

  /// Legacy button marker name: `[next-button:…]`, still parsed for earlier
  /// conversations and used as a fallback by [write] for single-item or
  /// non-plain payloads.
  static const buttonTag = 'next-button';

  /// The most shown.
  static const max = 4;

  /// The longest shown, in characters: a line to send, not a message.
  static const maxLength = 80;

  /// What the agent is told, with the user's message, when they turn them
  /// on (or with the first message, on).
  ///
  /// Uses plain `[…]` items on a clean final line rather than XML tags or
  /// `[next-button:…]`, which models sometimes turned into tool calls, varied
  /// markup, or empty marker tokens (#1276, #1580, #1768).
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
      'message, not as a tool call: two to four space-separated […] items '
      '(not Markdown links like [text](url), never empty []), with nothing '
      'else on the line and NO text, note, or line after the last closing '
      'bracket — finish all prose and tool calls first, then stop '
      'immediately after the last […].\n'
      '\n'
      'Right (only at the very end, nothing else on or after the line):\n'
      '[Run the tests first] [Why did the filter not apply?]\n'
      '\n'
      'Wrong:\n'
      '- [Run the tests first] [Commit it] '
      '(no list marker, number, or text before the first one)\n'
      'Next: [Run the tests first] [Commit it] '
      '(nothing else on the line)\n'
      '[Run the tests first] '
      '(write two to four, never a single bracketed item)\n'
      '[Run the tests first] [Commit it] followed by '
      'another sentence, status note, or paragraph '
      '(never put them in the middle or add any postscript after them)\n'
      '- a code block or tool call around them\n'
      '- [Want me to run the tests?] [Should I commit it?] '
      '(your voice: write what the user would say)</system-reminder>';

  /// With each message after, a word.
  static const stillOn =
      '<system-reminder>Reply suggestions still on: once all prose and tools '
      'are done, end your final message with two to four short ones in the '
      "user's voice as plain text on the very last line — nothing else on "
      'the line, never in the middle, no Markdown links, and NO text after '
      'them: […] […]. All on that one line, each in brackets, exactly like: '
      '[Run the tests] [Commit it]</system-reminder>';

  /// Once, when they turn them off.
  static const off =
      '<system-reminder>Reply suggestions are off: the user turned them off '
      'in BaoCode. Do not append bracketed reply-suggestion lines like '
      '[…] […] at the end of your replies.</system-reminder>';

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
  /// written while streaming) or on standalone suggestion lines in the middle
  /// outside fenced code blocks: what the agent said. Inline prose mentions,
  /// Markdown links/images/definitions/checkboxes, single `[…]` tokens, and
  /// code stay intact.
  static String strip(String text) => _parse(text).stripped;

  /// The suggestions in [text], each whole; at most [max], none too long.
  /// Accepts pure `[…] […]` lines (at least 2 valid items, outside code
  /// blocks, no list markers, no Markdown link/image/definition/checkbox
  /// forms), legacy `[next-button:…]`, and legacy
  /// `<reply_suggestion>…</reply_suggestion>` at the end (where each line of a
  /// tag is one, as some models put them all in one).
  static List<String> of(String text) => _parse(text).suggestions;

  /// [text] with [suggestions] at its end, as the agent writes them.
  /// Uses pure `[…] […]` when there are at least two items that round-trip
  /// safely; otherwise falls back to legacy `[$buttonTag:…]`.
  static String write(String text, List<String> suggestions) {
    if (suggestions.isEmpty) return text;
    if (suggestions.length >= 2 && suggestions.every(_canWritePlainBracket)) {
      return '$text\n${suggestions.map((said) => '[$said]').join(' ')}';
    }
    return '$text\n${suggestions.map((said) => '[$buttonTag:$said]').join(' ')}';
  }

  static const _open = '<$tag>';
  static const _close = '</$tag>';
  static const _buttonPrefix = '[$buttonTag';
  static const _buttonOpen = '[$buttonTag:';

  /// Opening or closing CommonMark fenced code block line.
  static final _codeFence = RegExp(r'^[ \t]{0,3}(`{3,}|~{3,})(.*)$');

  static const _cacheLimit = 256;

  /// Bounded identity-keyed LRU cache for parsed `(stripped, suggestions)`
  /// results. Avoids repeating scans across frequent rebuilds when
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

    var tail = _parseTail(text);
    if (tail != null &&
        _hasCodeFence(text) &&
        _isInsideCodeFence(text, _firstNonWhitespace(text, tail.at))) {
      tail = null;
    }
    final body = tail == null ? text : text.substring(0, tail.at);
    final tailSuggestions = tail == null ? const <String>[] : tail.suggestions;

    final String stripped;
    final List<String> suggestions;
    if (body.contains('[')) {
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

  static void _appendValid(
    List<String> out,
    String raw, {
    bool splitLines = false,
  }) {
    if (out.length >= max) return;
    if (!splitLines) {
      final said = raw.trim();
      if (said.isNotEmpty && said.length <= maxLength) {
        out.add(said);
      }
      return;
    }
    for (final line in raw.split('\n')) {
      final said = line.trim();
      if (said.isNotEmpty && said.length <= maxLength) {
        out.add(said);
        if (out.length == max) return;
      }
    }
  }

  static List<String> _extractFromLines(
    List<({String content, String eol, _LineKind kind, List<String>? buttons})>
    lines,
    int start,
    int end,
  ) {
    final extracted = <String>[];
    for (var i = start; i <= end; i++) {
      final buttons = lines[i].buttons;
      if (buttons == null) continue;
      for (final raw in buttons) {
        _appendValid(extracted, raw);
        if (extracted.length == max) {
          return List<String>.unmodifiable(extracted);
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
    final lines =
        <
          ({String content, String eol, _LineKind kind, List<String>? buttons})
        >[];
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
      List<String>? buttons;
      if (inFence) {
        kind = _LineKind.prose;
      } else if (content.trim().isEmpty) {
        kind = _LineKind.blank;
      } else if (content.contains(_buttonPrefix) &&
          (buttons = _parseStandaloneButtonLine(content)) != null) {
        kind = _LineKind.button;
        hasButtonLine = true;
      } else if (content.contains('[') &&
          (buttons = _parseStandalonePlainLine(
                content,
                allowStreaming: false,
              )) !=
              null) {
        kind = _LineKind.button;
        hasButtonLine = true;
      } else {
        kind = _LineKind.prose;
      }
      lines.add((content: content, eol: eol, kind: kind, buttons: buttons));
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

  /// Parses a single line consisting solely of one or more complete
  /// `[next-button:…]` tokens (with optional list markers and horizontal
  /// whitespace). Returns the raw button payloads, or null if the line
  /// contains anything else.
  static List<String>? _parseStandaloneButtonLine(String line) {
    final len = line.length;
    var i = 0;
    while (i < len && _isHorizontalSpace(line.codeUnitAt(i))) {
      i++;
    }
    final items = <String>[];
    while (i < len) {
      i = _skipListMarker(line, i);
      final token = _scanButton(line, i);
      if (token == null || !token.closed) return null;
      items.add(line.substring(token.contentStart, token.contentEnd));
      i = token.end;
      while (i < len && _isHorizontalSpace(line.codeUnitAt(i))) {
        i++;
      }
    }
    return items.isEmpty ? null : items;
  }

  /// Parses a single line consisting strictly of pure `[…]` tokens separated
  /// by horizontal whitespace (no list markers, no leading or trailing prose).
  ///
  /// Requires at least two valid items (unless [allowStreaming] is true and the
  /// line ends with an unclosed streaming `[…` prefix). Empty `[]` / `[   ]`,
  /// task-list checkboxes (`[x]`, `[X]`, `[-]`), and pure numeric tokens
  /// (`[1]`, `[2]`) are ignored rather than counted as valid suggestions; any
  /// non-empty item longer than [maxLength] rejects the line.
  static List<String>? _parseStandalonePlainLine(
    String line, {
    required bool allowStreaming,
  }) {
    final len = line.length;
    var i = 0;
    while (i < len && _isHorizontalSpace(line.codeUnitAt(i))) {
      i++;
    }
    if (i >= len) return null;

    final valid = <String>[];
    var sawStreaming = false;
    while (i < len) {
      if (line.codeUnitAt(i) != 0x5B /* [ */ ) return null;
      final token = _scanPlainBracket(line, i);
      if (token == null) return null;
      if (!token.closed) {
        if (!allowStreaming || !_isStreamingPlainPrefix(line, i)) return null;
        sawStreaming = true;
        break;
      }
      final raw = line.substring(token.contentStart, token.contentEnd);
      final trimmed = raw.trim();
      if (trimmed.length > maxLength) return null;
      if (_isValidPlainPayload(trimmed)) {
        valid.add(trimmed);
      }
      i = token.end;
      while (i < len && _isHorizontalSpace(line.codeUnitAt(i))) {
        i++;
      }
    }

    if (sawStreaming) {
      if (valid.length < 2) return const [];
      return List<String>.unmodifiable(valid.take(max));
    }
    if (valid.length < 2) return null;
    return List<String>.unmodifiable(valid.take(max));
  }

  /// Scans a pure `[…]` suggestion token starting at [start], rejecting
  /// inline-code and image prefixes (`\``, `!`), wiki-link/array double
  /// brackets (`[[`), and Markdown link/reference/definition suffixes (`](`,
  /// `][`, `]:`). Matches balanced nested `[…]` while skipping inline code
  /// spans (`` `…` ``) inside the payload.
  static ({int contentStart, int contentEnd, int end, bool closed})?
  _scanPlainBracket(String text, int start) {
    final len = text.length;
    if (start < 0 || start >= len || text.codeUnitAt(start) != 0x5B /* [ */ ) {
      return null;
    }
    if (start > 0) {
      final prev = text.codeUnitAt(start - 1);
      if (prev == 0x60 /* ` */ || prev == 0x21 /* ! */ ) return null;
    }
    if (start + 1 < len && text.codeUnitAt(start + 1) == 0x5B /* [ */ ) {
      return null;
    }

    final contentStart = start + 1;
    var i = contentStart;
    var depth = 1;
    while (i < len) {
      final cu = text.codeUnitAt(i);
      if (cu == 0x0A /* \n */ || cu == 0x0D /* \r */ ) return null;
      if (cu == 0x60 /* ` */ ) {
        final afterCode = _skipInlineCodeSpan(text, i);
        if (afterCode != null) {
          i = afterCode;
          continue;
        }
        while (i < len && text.codeUnitAt(i) == 0x60) {
          i++;
        }
        continue;
      }
      if (cu == 0x5B /* [ */ ) {
        depth++;
      } else if (cu == 0x5D /* ] */ ) {
        depth--;
        if (depth == 0) {
          final end = i + 1;
          if (end < len) {
            final next = text.codeUnitAt(end);
            if (next == 0x28 /* ( */ ||
                next == 0x5B /* [ */ ||
                next == 0x3A /* : */ ) {
              return null;
            }
          }
          return (
            contentStart: contentStart,
            contentEnd: i,
            end: end,
            closed: true,
          );
        }
      }
      i++;
    }
    return (
      contentStart: contentStart,
      contentEnd: len,
      end: len,
      closed: false,
    );
  }

  /// Whether an unclosed `[` at [start] (extending to the end of the line)
  /// should be hidden while streaming a pure bracket suggestion.
  static bool _isStreamingPlainPrefix(String line, int start) {
    final len = line.length;
    if (start + 1 >= len) return true; // bare `[`
    final first = line.codeUnitAt(start + 1);
    if (first == 0x5B /* [ */ ||
        first == 0x21 /* ! */ ||
        first == 0x20 /* space */ ||
        first == 0x09 /* \t */ ) {
      return false;
    }
    // Likely Markdown task-list checkbox still being streamed: `[x`, `[X`, `[-`.
    if (len - (start + 1) == 1 &&
        (first == 0x78 /* x */ ||
            first == 0x58 /* X */ ||
            first == 0x2D /* - */ )) {
      return false;
    }
    return true;
  }

  /// Whether trimmed content [said] is a valid pure-bracket suggestion payload.
  static bool _isValidPlainPayload(String said) {
    if (said.isEmpty || said.length > maxLength) return false;
    if (said.length == 1) {
      final cu = said.codeUnitAt(0);
      // Markdown task-list checkboxes: [x], [X], [-].
      if (cu == 0x78 /* x */ || cu == 0x58 /* X */ || cu == 0x2D /* - */ ) {
        return false;
      }
    }
    // Pure numeric tokens (e.g. footnote citations `[1] [2]`).
    var allDigits = true;
    for (var i = 0; i < said.length; i++) {
      if (!_isAsciiDigit(said.codeUnitAt(i))) {
        allDigits = false;
        break;
      }
    }
    return !allDigits;
  }

  /// Whether [said] can be written as a pure `[…]` item and parsed back intact.
  static bool _canWritePlainBracket(String said) {
    final trimmed = said.trim();
    if (trimmed != said || !_isValidPlainPayload(trimmed)) return false;
    if (said.contains('\n') || said.contains('\r')) return false;
    final token = _scanPlainBracket('[$said]', 0);
    return token != null && token.closed && token.end == said.length + 2;
  }

  /// Scans a `[next-button:…]` (or full-width `：`) token starting at [start],
  /// matching balanced nested `[…]` and ignoring brackets inside same-line
  /// inline code spans (`` `…` ``). Also accepts a bare empty `[next-button]`
  /// token (no colon, empty payload) so it does not break adjacent
  /// suggestions. Returns null when [start] is preceded by a backtick, does not
  /// begin a button token, or hits a newline before closing.
  static ({int contentStart, int contentEnd, int end, bool closed})?
  _scanButton(String text, int start) {
    if (start > 0 && text.codeUnitAt(start - 1) == 0x60 /* ` */ ) return null;
    if (!text.startsWith(_buttonPrefix, start)) return null;
    final colonAt = start + _buttonPrefix.length;
    if (colonAt >= text.length) return null;
    final colon = text.codeUnitAt(colonAt);
    if (colon == 0x5D /* ] */ ) {
      return (
        contentStart: colonAt,
        contentEnd: colonAt,
        end: colonAt + 1,
        closed: true,
      );
    }
    if (colon != 0x3A /* : */ && colon != 0xFF1A /* ： */ ) return null;

    final contentStart = colonAt + 1;
    var i = contentStart;
    var depth = 1;
    final len = text.length;
    while (i < len) {
      final cu = text.codeUnitAt(i);
      if (cu == 0x0A /* \n */ || cu == 0x0D /* \r */ ) {
        return null;
      }
      if (cu == 0x60 /* ` */ ) {
        final afterCode = _skipInlineCodeSpan(text, i);
        if (afterCode != null) {
          i = afterCode;
          continue;
        }
        // Unclosed backtick run: treat literally and advance past the run.
        while (i < len && text.codeUnitAt(i) == 0x60) {
          i++;
        }
        continue;
      }
      if (cu == 0x5B /* [ */ ) {
        depth++;
      } else if (cu == 0x5D /* ] */ ) {
        depth--;
        if (depth == 0) {
          return (
            contentStart: contentStart,
            contentEnd: i,
            end: i + 1,
            closed: true,
          );
        }
      }
      i++;
    }
    return (
      contentStart: contentStart,
      contentEnd: len,
      end: len,
      closed: false,
    );
  }

  /// If [start] opens an inline code span (one or more backticks) that closes
  /// on the same line, returns the index immediately after its closing
  /// backticks; otherwise null.
  static int? _skipInlineCodeSpan(String text, int start) {
    final len = text.length;
    var ticks = 0;
    while (start + ticks < len && text.codeUnitAt(start + ticks) == 0x60) {
      ticks++;
    }
    var i = start + ticks;
    while (i < len) {
      final cu = text.codeUnitAt(i);
      if (cu == 0x0A /* \n */ || cu == 0x0D /* \r */ ) return null;
      if (cu == 0x60 /* ` */ ) {
        var run = 0;
        while (i + run < len && text.codeUnitAt(i + run) == 0x60) {
          run++;
        }
        if (run == ticks) return i + run;
        i += run;
        continue;
      }
      i++;
    }
    return null;
  }

  /// Scans a legacy `<reply_suggestion>…</reply_suggestion>` tag (complete, or
  /// still streaming at the end of [text]) starting at [start].
  static ({int contentStart, int contentEnd, int end, bool closed})?
  _scanLegacyXml(String text, int start) {
    if (start > 0 && text.codeUnitAt(start - 1) == 0x60 /* ` */ ) return null;
    if (!text.startsWith(_open, start)) return null;
    final contentStart = start + _open.length;
    final nextLt = text.indexOf('<', contentStart);
    if (nextLt >= 0) {
      if (text.startsWith(_close, nextLt)) {
        return (
          contentStart: contentStart,
          contentEnd: nextLt,
          end: nextLt + _close.length,
          closed: true,
        );
      }
      if (nextLt > contentStart && text.codeUnitAt(contentStart) == 0x60) {
        return null;
      }
      if (_isClosingTagPrefix(text, nextLt)) {
        return (
          contentStart: contentStart,
          contentEnd: nextLt,
          end: text.length,
          closed: false,
        );
      }
      return null;
    }
    if (contentStart < text.length && text.codeUnitAt(contentStart) == 0x60) {
      return null;
    }
    return (
      contentStart: contentStart,
      contentEnd: text.length,
      end: text.length,
      closed: false,
    );
  }

  /// Matches `</?[a-z_]*$` at [start].
  static bool _isClosingTagPrefix(String text, int start) {
    final len = text.length;
    if (start >= len || text.codeUnitAt(start) != 0x3C /* < */ ) return false;
    var i = start + 1;
    if (i < len && text.codeUnitAt(i) == 0x2F /* / */ ) i++;
    while (i < len) {
      final cu = text.codeUnitAt(i);
      if (!_isLowerAlpha(cu) && cu != 0x5F /* _ */ ) return false;
      i++;
    }
    return true;
  }

  /// Matches `\[[a-z-]*$` at [start] that is a prefix of `[next-button:`.
  static bool _isButtonOpenPrefix(String text, int start) {
    final len = text.length;
    if (start < 0 || start >= len || text.codeUnitAt(start) != 0x5B /* [ */ ) {
      return false;
    }
    if (len - start > _buttonOpen.length) return false;
    for (var i = start + 1; i < len; i++) {
      final cu = text.codeUnitAt(i);
      if (!_isLowerAlpha(cu) && cu != 0x2D /* - */ ) return false;
    }
    return _buttonOpen.startsWith(text.substring(start));
  }

  /// Matches `<[a-z_]*$` at [start] that is a prefix of `<reply_suggestion>`.
  static bool _isXmlOpenPrefix(String text, int start) {
    final len = text.length;
    if (start < 0 || start >= len || text.codeUnitAt(start) != 0x3C /* < */ ) {
      return false;
    }
    if (len - start > _open.length) return false;
    for (var i = start + 1; i < len; i++) {
      final cu = text.codeUnitAt(i);
      if (!_isLowerAlpha(cu) && cu != 0x5F /* _ */ ) return false;
    }
    return _open.startsWith(text.substring(start));
  }

  /// Skips an optional list marker (`- `, `* `, `• `, `1. `, `2) `) at [start].
  static int _skipListMarker(String text, int start) {
    final len = text.length;
    if (start >= len) return start;
    var i = start;
    final first = text.codeUnitAt(i);
    if (first == 0x2D /* - */ ||
        first == 0x2A /* * */ ||
        first == 0x2022 /* • */ ) {
      i++;
    } else if (_isAsciiDigit(first)) {
      var j = i + 1;
      while (j < len && _isAsciiDigit(text.codeUnitAt(j))) {
        j++;
      }
      if (j < len &&
          (text.codeUnitAt(j) == 0x2E /* . */ ||
              text.codeUnitAt(j) == 0x29 /* ) */ )) {
        i = j + 1;
      } else {
        return start;
      }
    } else {
      return start;
    }
    while (i < len && _isInlineSpace(text.codeUnitAt(i))) {
      i++;
    }
    return i;
  }

  /// Steps left from [anchor] across any optional list marker and preceding
  /// whitespace to locate the start of a suggestion tail.
  static int _rewindTailStart(
    String text,
    int anchor, {
    bool allowMarker = true,
    bool requireSpaceBeforeMarker = false,
  }) {
    var i = anchor;
    if (allowMarker) {
      var m = anchor;
      while (m > 0 && _isInlineSpace(text.codeUnitAt(m - 1))) {
        m--;
      }
      var markerStart = m;
      if (m > 0) {
        final prev = text.codeUnitAt(m - 1);
        if (prev == 0x2D /* - */ ||
            prev == 0x2A /* * */ ||
            prev == 0x2022 /* • */ ) {
          markerStart = m - 1;
        } else if (prev == 0x2E /* . */ || prev == 0x29 /* ) */ ) {
          var j = m - 1;
          while (j > 0 && _isAsciiDigit(text.codeUnitAt(j - 1))) {
            j--;
          }
          if (j < m - 1) markerStart = j;
        }
      }
      if (markerStart < m &&
          (!requireSpaceBeforeMarker ||
              markerStart == 0 ||
              _isWhitespace(text.codeUnitAt(markerStart - 1)))) {
        i = markerStart;
      }
    }
    while (i > 0 && _isWhitespace(text.codeUnitAt(i - 1))) {
      i--;
    }
    return i;
  }

  /// Parses suggestions at the end of [text] (including any leading space
  /// before them and any token still being streamed). Returns null when there
  /// are none.
  static ({int at, List<String> suggestions})? _parseTail(String text) {
    final len = text.length;
    var searchFrom = 0;
    while (searchFrom < len) {
      final nextBtn = text.indexOf(_buttonPrefix, searchFrom);
      final nextXml = text.indexOf(_open, searchFrom);
      final int anchor;
      if (nextBtn >= 0 && (nextXml < 0 || nextBtn < nextXml)) {
        anchor = nextBtn;
      } else if (nextXml >= 0) {
        anchor = nextXml;
      } else {
        break;
      }

      final start = _rewindTailStart(text, anchor);
      final res = _matchTailFrom(text, start);
      if (res.matched) {
        return (at: start, suggestions: res.suggestions);
      }
      searchFrom = res.stopAt > anchor ? res.stopAt : anchor + 1;
    }

    // Check the last non-blank line for pure `[…] […]` suggestions (or a
    // standalone streaming `[…` opener).
    final plain = _parsePlainTail(text);
    if (plain != null) return plain;

    // No complete/opened marker matched to the end; check for a partial legacy
    // opener being streamed at the very end (`[`, `[next-`, `<`, `<reply_sugg`).
    final lb = text.lastIndexOf('[');
    if (lb >= 0 && _isButtonOpenPrefix(text, lb)) {
      final start = _rewindTailStart(text, lb, requireSpaceBeforeMarker: true);
      final afterWs = _firstNonWhitespace(text, start);
      final afterMarker = _skipListMarker(text, afterWs);
      final precededBySpaceOrStart =
          afterWs == 0 || _isWhitespace(text.codeUnitAt(afterWs - 1));
      if (afterMarker == lb && precededBySpaceOrStart) {
        return (at: start, suggestions: const []);
      }
      // Fall back without list marker (e.g. `arr- [`).
      if (lb == 0 || _isWhitespace(text.codeUnitAt(lb - 1))) {
        final noMarkerStart = _rewindTailStart(text, lb, allowMarker: false);
        return (at: noMarkerStart, suggestions: const []);
      }
    }

    final lt = text.lastIndexOf('<');
    if (lt >= 0 && _isXmlOpenPrefix(text, lt)) {
      final start = _rewindTailStart(text, lt, allowMarker: false);
      return (at: start, suggestions: const []);
    }

    return null;
  }

  /// Checks the last non-blank line of [text] for a pure `[…] […]` suggestion
  /// tail (or an unclosed streaming `[…` prefix when no trailing newline has
  /// been emitted yet).
  static ({int at, List<String> suggestions})? _parsePlainTail(String text) {
    var end = text.length;
    var sawNewline = false;
    while (end > 0) {
      var lineStart = end;
      while (lineStart > 0 &&
          text.codeUnitAt(lineStart - 1) != 0x0A /* \n */ &&
          text.codeUnitAt(lineStart - 1) != 0x0D /* \r */ ) {
        lineStart--;
      }
      if (!_isAllHorizontalSpace(text, lineStart, end)) {
        final line = text.substring(lineStart, end);
        final parsed = _parseStandalonePlainLine(
          line,
          allowStreaming: !sawNewline,
        );
        if (parsed == null) return null;
        final at = _rewindTailStart(text, lineStart, allowMarker: false);
        return (at: at, suggestions: parsed);
      }
      if (lineStart == 0) return null;
      sawNewline = true;
      end = lineStart - 1;
      if (end > 0 &&
          text.codeUnitAt(lineStart - 1) == 0x0A &&
          text.codeUnitAt(end - 1) == 0x0D) {
        end--;
      }
    }
    return null;
  }

  /// Attempts to consume a complete suggestion tail starting at [start] all
  /// the way to the end of [text].
  static ({bool matched, int stopAt, List<String> suggestions}) _matchTailFrom(
    String text,
    int start,
  ) {
    final len = text.length;
    var pos = start;
    var count = 0;
    final extracted = <String>[];

    while (pos < len) {
      while (pos < len && _isWhitespace(text.codeUnitAt(pos))) {
        pos++;
      }
      if (pos >= len) break;

      final afterWs = pos;
      final afterMarker = _skipListMarker(text, afterWs);

      final btn = _scanButton(text, afterMarker);
      if (btn != null) {
        count++;
        if (btn.closed) {
          _appendValid(
            extracted,
            text.substring(btn.contentStart, btn.contentEnd),
          );
          pos = btn.end;
          continue;
        }
        // Streaming button at the end of text.
        return (
          matched: true,
          stopAt: len,
          suggestions: extracted.isEmpty
              ? const []
              : List<String>.unmodifiable(extracted),
        );
      }

      final xml = _scanLegacyXml(text, afterMarker);
      if (xml != null) {
        count++;
        if (xml.closed) {
          _appendValid(
            extracted,
            text.substring(xml.contentStart, xml.contentEnd),
            splitLines: true,
          );
          pos = xml.end;
          continue;
        }
        return (
          matched: true,
          stopAt: len,
          suggestions: extracted.isEmpty
              ? const []
              : List<String>.unmodifiable(extracted),
        );
      }

      if ((afterWs == 0 || _isWhitespace(text.codeUnitAt(afterWs - 1))) &&
          _isButtonOpenPrefix(text, afterMarker)) {
        return (
          matched: true,
          stopAt: len,
          suggestions: extracted.isEmpty
              ? const []
              : List<String>.unmodifiable(extracted),
        );
      }

      if (_isXmlOpenPrefix(text, afterWs)) {
        return (
          matched: true,
          stopAt: len,
          suggestions: extracted.isEmpty
              ? const []
              : List<String>.unmodifiable(extracted),
        );
      }

      return (matched: false, stopAt: afterWs, suggestions: const []);
    }

    if (count == 0) {
      return (matched: false, stopAt: start, suggestions: const []);
    }
    return (
      matched: true,
      stopAt: len,
      suggestions: extracted.isEmpty
          ? const []
          : List<String>.unmodifiable(extracted),
    );
  }

  static bool _isInlineSpace(int cu) => cu == 0x20 || cu == 0x09;

  static bool _isHorizontalSpace(int cu) =>
      cu == 0x20 || cu == 0x09 || cu == 0xA0 || cu == 0x3000;

  static bool _isAllHorizontalSpace(String text, int start, int end) {
    for (var i = start; i < end; i++) {
      if (!_isHorizontalSpace(text.codeUnitAt(i))) return false;
    }
    return true;
  }

  static bool _isAsciiDigit(int cu) => cu >= 0x30 && cu <= 0x39;

  static bool _isLowerAlpha(int cu) => cu >= 0x61 && cu <= 0x7A;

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
}

enum _LineKind { prose, blank, button }
