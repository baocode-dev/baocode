import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../chat_models.dart';
import '../step_folds.dart';
import 'agent_step.dart';
import 'content_image.dart';
import 'rolling_text.dart';
import 'step_header.dart';
import 'web_step_icons.dart';

export 'web_step_icons.dart'
    show
        FoldWebBrowserIcon,
        FoldWebIcon,
        FoldWebSearchIcon,
        FoldWebSiteIcon,
        StepWebIcons,
        foldWebIcons;

/// A run of quick steps, folded: "Read 3 files, ran 2 commands", the
/// counts standing out; then, fainter, how long it thought. Opens to the
/// steps.
class StepsFoldLine extends StatelessWidget {
  const StepsFoldLine({
    super.key,
    required this.tally,
    required this.expanded,
    required this.onToggle,
    this.compact = false,
    this.live = false,
    this.images = const [],
    this.imageFiles = const [],
    this.webIcons = const [],
  });

  final StepTally tally;
  final bool expanded;
  final VoidCallback onToggle;

  /// Quiet single-line monochrome style used in default compact mode; also
  /// folds search/list/command counts together under commands.
  final bool compact;

  /// Whether this fold belongs to the active live turn: rolls changing counts
  /// smoothly via [RollingText].
  final bool live;

  /// The steps' pictures (see [foldImages]), small after the line.
  final List<ChatImage> images;

  /// On-disk image paths for steps without inline image bytes.
  final List<String> imageFiles;

  /// The steps' web icons (see [foldWebIcons]), stacked before [images].
  final List<FoldWebIcon> webIcons;

  /// What the steps did, each phrase with its action and count in it.
  static List<(StepAction, String, int)> _actions(
    StepTally tally,
    AppLocalizations l10n, {
    bool capitalize = true,
    bool compact = false,
  }) {
    final Map<StepAction, int> counts;
    if (compact) {
      final merged = <StepAction, int>{};
      for (final entry in tally.counts.entries) {
        final bucket = switch (entry.key) {
          StepAction.search || StepAction.list => StepAction.run,
          final other => other,
        };
        merged[bucket] = (merged[bucket] ?? 0) + entry.value;
      }
      counts = merged;
    } else {
      counts = tally.counts;
    }
    final actions = [
      for (final action in StepAction.values)
        if (counts[action] case final count?)
          (
            action,
            switch (action) {
              StepAction.read => l10n.stepsRead(count),
              StepAction.search => l10n.stepsSearched(count),
              StepAction.list => l10n.stepsListed(count),
              StepAction.fetch => l10n.stepsFetched(count),
              StepAction.run => l10n.stepsRan(count),
              StepAction.agent => l10n.stepsAgents(count),
              StepAction.browse => l10n.stepsBrowsed(count),
              StepAction.use => l10n.stepsUsed(count),
              StepAction.message => l10n.stepsMessaged(count),
            },
            count,
          ),
    ];
    // The line starts as a sentence does.
    if (capitalize) {
      if (actions.firstOrNull case (final action, final first, final count)) {
        actions[0] = (
          action,
          first[0].toUpperCase() + first.substring(1),
          count,
        );
      }
    }
    return actions;
  }

  static String? _thought(StepTally tally, AppLocalizations l10n) =>
      tally.thought > 0
      ? l10n.stepsThought(
          AgentStep.formatDuration(
            Duration(seconds: tally.thought),
            l10n: l10n,
          ),
        )
      : null;

  /// The line as text, e.g. for copying; in [l10n]'s language (English
  /// when null).
  static String text(
    StepTally tally, {
    AppLocalizations? l10n,
    bool capitalize = true,
    bool compact = false,
  }) {
    final strings = l10n ?? englishLocalizations;
    final actions = _actions(
      tally,
      strings,
      capitalize: capitalize,
      compact: compact,
    ).map((a) => a.$2).join(strings.stepsSeparator);
    return [
      if (actions.isNotEmpty) actions,
      ?_thought(tally, strings),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final verbStyle = TextStyle(
      color: compact ? AppColors.textMuted : AppColors.text,
    );
    final count = TextStyle(
      color: compact ? AppColors.textMuted : AppColors.text,
      fontWeight: compact ? FontWeight.w500 : FontWeight.w600,
    );
    final faint = TextStyle(color: AppColors.textFaint);
    final actions = _actions(tally, l10n, compact: compact);
    return _FoldSemantics(
      expanded: expanded,
      onToggle: onToggle,
      child: StepHeader(
        verb: text(tally, l10n: l10n, compact: compact),
        expanded: expanded,
        onToggle: onToggle,
        quiet: compact,
        trailingGap: 0,
        trailing: compact
            ? null
            : _foldTrailing(
                context,
                webIcons: webIcons,
                images: images,
                imageFiles: imageFiles,
                expanded: expanded,
              ),
        spans: [
          for (final (i, (action, phrase, n)) in actions.indexed) ...[
            if (i > 0) TextSpan(text: l10n.stepsSeparator),
            ..._withCount(
              phrase,
              n,
              count,
              leadingVerbStyle: i == 0 ? verbStyle : null,
              live: live,
              rollingKey: ValueKey(action),
            ),
          ],
          if (tally.thought > 0)
            ..._thoughtSpans(
              tally.thought,
              l10n,
              solo: actions.isEmpty,
              verbStyle: verbStyle,
              faint: faint,
              live: live,
            ),
        ],
      ),
    );
  }

  /// [phrase] with its [count] in [style], optionally highlighting the leading
  /// verb before [count] (matching `StepHeader`'s `AppColors.text` verb tone).
  /// When [live], the count rolls via [RollingText] as it increments.
  static List<InlineSpan> _withCount(
    String phrase,
    int count,
    TextStyle style, {
    TextStyle? leadingVerbStyle,
    bool live = false,
    Key? rollingKey,
  }) {
    final digits = '$count';
    final at = phrase.indexOf(digits);
    if (at < 0) {
      return [TextSpan(text: phrase, style: leadingVerbStyle)];
    }
    return [
      TextSpan(text: phrase.substring(0, at), style: leadingVerbStyle),
      if (live)
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: RollingText(
            digits,
            key: rollingKey,
            style: style.copyWith(
              fontSize: StepHeader.fontSize,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        )
      else
        TextSpan(text: digits, style: style),
      TextSpan(text: phrase.substring(at + digits.length)),
    ];
  }

  static List<InlineSpan> _thoughtSpans(
    int seconds,
    AppLocalizations l10n, {
    required bool solo,
    required TextStyle verbStyle,
    required TextStyle faint,
    required bool live,
  }) {
    final duration = AgentStep.formatDuration(
      Duration(seconds: seconds),
      l10n: l10n,
    );
    final thought = l10n.stepsThought(duration);
    if (!live) {
      return solo
          ? _withLeadingWord(thought, verbStyle)
          : [TextSpan(text: ' · $thought', style: faint)];
    }
    final at = thought.indexOf(duration);
    if (at < 0) {
      return [TextSpan(text: solo ? thought : ' · $thought', style: faint)];
    }
    final rollingStyle = faint.copyWith(
      fontSize: StepHeader.fontSize,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return [
      if (!solo) TextSpan(text: ' · ', style: faint),
      TextSpan(text: thought.substring(0, at), style: solo ? verbStyle : faint),
      WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: RollingText(
          duration,
          key: const ValueKey(#thought),
          style: rollingStyle,
        ),
      ),
      if (at + duration.length < thought.length)
        TextSpan(
          text: thought.substring(at + duration.length),
          style: solo ? null : faint,
        ),
    ];
  }

  static List<InlineSpan> _withLeadingWord(String text, TextStyle verbStyle) {
    final space = text.indexOf(' ');
    if (space <= 0) return [TextSpan(text: text, style: verbStyle)];
    return [
      TextSpan(text: text.substring(0, space), style: verbStyle),
      TextSpan(text: text.substring(space)),
    ];
  }
}

/// A finished turn's work, folded before its answer: "Worked for 4m 32s",
/// with the files it edited and (while closed) the tally of its steps.
/// Opens to the work.
class WorkFoldLine extends StatelessWidget {
  const WorkFoldLine({
    super.key,
    required this.worked,
    required this.edits,
    required this.expanded,
    required this.onToggle,
    this.compact = false,
    this.tally,
    this.images = const [],
    this.imageFiles = const [],
    this.webIcons = const [],
    this.stopped = false,
  });

  final Duration worked;

  /// The user stopped the turn: "Stopped after 4m 32s".
  final bool stopped;
  final TurnEdits edits;

  /// Minimal header ("Processed 12s · 2 files +15 -3 >") without step tally or
  /// thumbnail strips.
  final bool compact;

  /// The turn's quick-step tally (reads, commands, browser actions, thinking),
  /// shown while closed so the user sees what happened without opening it.
  final StepTally? tally;
  final bool expanded;
  final VoidCallback onToggle;

  /// The turn's pictures (see [foldImages]), small after the line.
  final List<ChatImage> images;

  /// On-disk image paths for steps without inline image bytes.
  final List<String> imageFiles;

  /// The turn's web and browser icons (see [foldWebIcons]), stacked before
  /// [images].
  final List<FoldWebIcon> webIcons;

  /// The line as text, e.g. for copying; in [l10n]'s language (English
  /// when null).
  static String text(
    Duration worked,
    TurnEdits edits, {
    StepTally? tally,
    AppLocalizations? l10n,
    bool stopped = false,
  }) {
    final strings = l10n ?? englishLocalizations;
    final steps = tally == null || tally.isEmpty
        ? ''
        : StepsFoldLine.text(tally, l10n: strings, capitalize: false);
    return [
      _worked(strings, worked, stopped: stopped),
      if (edits.files > 0)
        [
          strings.turnFiles(edits.files),
          if (edits.added > 0) '+${edits.added}',
          if (edits.removed > 0) '-${edits.removed}',
        ].join(' '),
      if (steps.isNotEmpty) steps,
    ].join(' · ');
  }

  static String _worked(
    AppLocalizations l10n,
    Duration worked, {
    required bool stopped,
  }) {
    final duration = AgentStep.formatDuration(worked, l10n: l10n);
    return stopped ? l10n.turnStopped(duration) : l10n.turnWorked(duration);
  }

  static List<InlineSpan> _workedSpans(
    AppLocalizations l10n,
    Duration worked, {
    required bool stopped,
    required TextStyle verbStyle,
  }) {
    final duration = AgentStep.formatDuration(worked, l10n: l10n);
    final full = stopped
        ? l10n.turnStopped(duration)
        : l10n.turnWorked(duration);
    final at = full.indexOf(duration);
    if (at <= 0) return [TextSpan(text: full, style: verbStyle)];
    return [
      TextSpan(text: full.substring(0, at), style: verbStyle),
      TextSpan(text: full.substring(at)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final verbStyle = TextStyle(
      color: compact ? AppColors.textMuted : AppColors.text,
    );
    final faint = TextStyle(color: AppColors.textFaint);
    final stepCount = TextStyle(
      color: AppColors.text,
      fontWeight: FontWeight.w600,
    );
    final count = TextStyle(
      fontFamily: AppFonts.mono,
      fontFamilyFallback: AppFonts.monoFallbacks,
      fontSize: 11.5,
    );
    final shownTally = !compact && !expanded && tally != null && !tally!.isEmpty
        ? tally
        : null;
    final actions = shownTally == null
        ? const <(StepAction, String, int)>[]
        : StepsFoldLine._actions(shownTally, l10n, capitalize: false);
    final thought = shownTally == null
        ? null
        : StepsFoldLine._thought(shownTally, l10n);
    final header = StepHeader(
      verb: text(
        worked,
        edits,
        tally: shownTally,
        l10n: l10n,
        stopped: stopped,
      ),
      expanded: expanded,
      onToggle: onToggle,
      quiet: compact,
      alwaysShowChevron: compact,
      trailingGap: 0,
      trailing: compact
          ? null
          : _foldTrailing(
              context,
              webIcons: webIcons,
              images: images,
              imageFiles: imageFiles,
              expanded: expanded,
            ),
      spans: [
        ..._workedSpans(l10n, worked, stopped: stopped, verbStyle: verbStyle),
        if (edits.files > 0) ...[
          TextSpan(text: ' · ${l10n.turnFiles(edits.files)}', style: faint),
          if (edits.added > 0)
            TextSpan(
              text: ' +${edits.added}',
              style: count.copyWith(
                color: themeColors['chat.linesAddedForeground'],
              ),
            ),
          if (edits.removed > 0)
            TextSpan(
              text: ' -${edits.removed}',
              style: count.copyWith(
                color: themeColors['chat.linesRemovedForeground'],
              ),
            ),
        ],
        if (actions.isNotEmpty) ...[
          TextSpan(text: ' · ', style: faint),
          for (final (i, (_, phrase, n)) in actions.indexed) ...[
            if (i > 0) TextSpan(text: l10n.stepsSeparator),
            ...StepsFoldLine._withCount(phrase, n, stepCount),
          ],
        ],
        if (thought != null) TextSpan(text: ' · $thought', style: faint),
      ],
    );
    return _FoldSemantics(
      expanded: expanded,
      onToggle: onToggle,
      child: header,
    );
  }
}

/// Everything a fold's header shows, collected in one pass over its items so
/// long conversations do not allocate sublists or scan the fold repeatedly.
class FoldSummary {
  const FoldSummary({
    required this.tally,
    required this.edits,
    required this.images,
    this.imageFiles = const [],
    required this.webIcons,
  });

  static final empty = FoldSummary(
    tally: StepTally(),
    edits: (files: 0, added: 0, removed: 0),
    images: const [],
    imageFiles: const [],
    webIcons: const [],
  );

  /// Summarizes items `[start, end)` from [itemAt] in a single pass.
  factory FoldSummary.of(
    int start,
    int end,
    ChatItem Function(int index) itemAt,
  ) {
    if (start >= end) return empty;
    final tally = StepTally();
    final files = <String>{};
    var added = 0;
    var removed = 0;
    final images = <ChatImage>[];
    final imageFiles = <String>[];
    final webCollector = FoldWebIconCollector();
    for (var i = start; i < end; i++) {
      final item = itemAt(i);
      tally.add(item);
      if (item is CodeDiffItem) {
        files.add('${item.directory}/${item.fileName}');
        added += item.added;
        removed += item.removed;
      } else if (item is ToolCallItem && !standsOutOfWork(item)) {
        if (item.images.isNotEmpty) {
          images.addAll(toolImages(item));
        } else if (item.status != ToolStatus.failed) {
          for (final file in imageFilesOf(
            item.kind,
            item.path,
            item.imageFiles,
          )) {
            if (isToolImagePath(file)) imageFiles.add(file);
          }
        }
        webCollector.add(item);
      }
    }
    return FoldSummary(
      tally: tally,
      edits: (files: files.length, added: added, removed: removed),
      images: images,
      imageFiles: imageFiles,
      webIcons: webCollector.icons,
    );
  }

  final StepTally tally;
  final TurnEdits edits;
  final List<ChatImage> images;
  final List<String> imageFiles;
  final List<FoldWebIcon> webIcons;
}

/// A fold's stacked web icons (before its pictures) and small [images] after
/// its line while it is closed; none without either.
Widget? _foldTrailing(
  BuildContext context, {
  required List<FoldWebIcon> webIcons,
  required List<ChatImage> images,
  List<String> imageFiles = const [],
  required bool expanded,
}) {
  final thumbs = _thumbnails(
    context,
    images,
    imageFiles: imageFiles,
    expanded: expanded,
  );
  if (webIcons.isEmpty) return thumbs;
  final badges = StepWebIcons(icons: webIcons, shown: !expanded);
  if (thumbs == null) return badges;
  return Row(mainAxisSize: MainAxisSize.min, children: [badges, thumbs]);
}

/// A fold's [images] small after its line while it is closed, a click on
/// one showing them all whole; none without any.
Widget? _thumbnails(
  BuildContext context,
  List<ChatImage> images, {
  List<String> imageFiles = const [],
  required bool expanded,
}) {
  if (images.isNotEmpty) {
    return StepThumbnails(
      images: images,
      shown: !expanded,
      max: 4,
      onOpen: (index) => showChatImages(context, images, index),
    );
  }
  if (imageFiles.isNotEmpty) {
    return StepFileThumbnails(
      files: imageFiles,
      shown: !expanded,
      max: 4,
      allowOpen: true,
    );
  }
  return null;
}

/// The pictures among [items] (a screenshot, an image file read), in
/// order: what their fold shows, small, so they are not hidden in it.
List<ChatImage> foldImages(Iterable<ChatItem> items) => [
  for (final item in items)
    // Pictures made show whole, out of the fold (see [standsOutOfWork]).
    if (item is ToolCallItem && !standsOutOfWork(item)) ...toolImages(item),
];

/// The files a turn edited, and the lines added and removed in them.
typedef TurnEdits = ({int files, int added, int removed});

/// The edits among [items].
TurnEdits turnEdits(Iterable<ChatItem> items) {
  final files = <String>{};
  var added = 0;
  var removed = 0;
  for (final item in items) {
    if (item is! CodeDiffItem) continue;
    files.add('${item.directory}/${item.fileName}');
    added += item.added;
    removed += item.removed;
  }
  return (files: files.length, added: added, removed: removed);
}

/// A fold's line, to assistive technology: a button that opens it.
class _FoldSemantics extends StatelessWidget {
  const _FoldSemantics({
    required this.expanded,
    required this.onToggle,
    required this.child,
  });

  final bool expanded;
  final VoidCallback onToggle;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    expanded: expanded,
    onTap: onToggle,
    child: child,
  );
}
