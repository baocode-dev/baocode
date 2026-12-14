import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, immutable, listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../vs/editor/common/core/range.dart';
import '../vs/editor/common/languages/language_configuration.dart'
    show CharacterPair, FoldingRules;
import '../vs/editor/contrib/folding/browser/folding_ranges.dart'
    show FoldRange;
import 'bracket_matching.dart';
import 'document_snapshot.dart';
import 'editor_code_lens.dart';
import 'editor_decorations.dart';
import 'editor_folding.dart';
import 'editor_inline_suggest.dart';
import 'editor_keybindings.dart';
import 'editor_minimap.dart';
import 'editor_scrollbar.dart';
import 'editor_surface_controller.dart';
import 'editor_view_painters.dart';
import 'editor_view_state.dart';
import 'editor_view_styles.dart';
import 'editor_view_theme.dart';
import 'text_input_window.dart';
import 'trackpad_fling.dart';
import 'viewport_layout.dart';
import 'wheel_glide.dart';

export 'editor_decorations.dart'
    show
        EditorChangeBar,
        EditorDecoration,
        EditorDecorationKind,
        EditorDecorationProvider,
        EditorDecorationSet,
        EditorGutterIcon,
        EditorInjectedText,
        EditorInjectedTextTarget,
        EditorLineAnnotation,
        EditorLineAnnotations,
        EditorUnderlineStyle;
export 'editor_view_state.dart';
export 'editor_view_styles.dart';
export 'editor_view_painters.dart' show EditorRenderWhitespace;
export 'editor_view_theme.dart' show EditorViewTheme;

/// Space between lines that belongs to no line (Monaco's `IViewZone`):
/// [heightInLines] lines tall after model line [afterLineNumber] (0: above
/// the first), showing [content] in the text area, scrolled with the text,
/// and [margin] in the gutter. A press in a zone moves no caret
/// (`suppressMouseDown`); an [interactive] zone's content gets the pointer
/// (a CodeLens's links), others ignore it.
@immutable
class EditorViewZone {
  const EditorViewZone({
    required this.afterLineNumber,
    required this.heightInLines,
    this.content,
    this.margin,
    this.interactive = false,
    this.firstLineNumber,
  });

  final int afterLineNumber;
  final double heightInLines;

  /// The number in the line numbers' column by the zone's first line, and
  /// on by one by each line after it (a unified diff's deleted lines show
  /// the original's), over [margin].
  final int? firstLineNumber;

  /// Whether [content] and [margin] receive pointer events.
  final bool interactive;

  /// Laid out as wide as the text can scroll, and the zone's height.
  final Widget? content;

  /// Laid out as wide as the gutter, and the zone's height.
  final Widget? margin;
}

/// Opt-in native-painted editor view, not a drop-in IdeEditor replacement.
///
/// Monaco-style view parts: glyph margin, line numbers, indent/marker
/// folding, virtualized text with fixed line height, current line, multiple
/// selections and blinking carets, bracket and selection-occurrence
/// highlights, indent guides, decorations, overlay scrollbars with an
/// overview ruler, and a minimap. Keys and native selectors are delegated to
/// [handleEditorKeyEvent]/[handleEditorSelector]; the surface implements
/// [EditorViewHost] for their view queries.
///
/// This is not complete accessibility or Monaco parity: there are no
/// word-navigation semantics, context menus/selection handles, column
/// selection, sticky scroll, glyph-margin widgets, or tab-stop rendering
/// (tabs use Flutter paragraph shaping).
class EditorSurface extends StatefulWidget {
  const EditorSurface({
    super.key,
    required this.controller,
    this.focusNode,
    this.style = const TextStyle(
      fontFamily: 'monospace',
      fontSize: 14,
      height: 1.35,
      color: Color(0xffdddddd),
    ),
    this.backgroundColor = const Color(0xff1e1e1e),
    this.selectionColor = const Color(0xff264f78),
    this.caretColor = const Color(0xffaeafad),
    this.wrap = false,
    this.styledLines,
    this.readOnly = false,
    this.theme = const EditorViewTheme(),
    this.decorations = const [],
    this.decorationProviders = const [],
    this.inlineSuggest,
    this.codeLens,
    this.codeLensColors = const EditorCodeLensColors(),
    this.codeLensIcon,
    this.gutterIconBuilder,
    this.viewZones = const [],
    this.scrollPosition,
    this.lineNumbers = true,
    this.lineNumbersMinChars = EditorViewGeometry.lineNumbersMinChars,
    this.lineDecorationsWidth = EditorViewGeometry.defaultLineDecorationsWidth,
    this.glyphMargin = true,
    this.glyphMarginWidth,
    this.folding = true,
    this.hiddenLines,
    this.foldingRules,
    this.brackets,
    this.matchBrackets = true,
    this.selectionHighlight = true,
    this.indentGuides = true,
    this.renderWhitespace = EditorRenderWhitespace.none,
    this.showMinimap = true,
    this.minimapWidth = 80,
    this.verticalScrollbar = true,
    this.horizontalScrollbar = true,
    this.scrollBeyondLastLine = true,
    this.alwaysConsumeMouseWheel = true,
    this.lineNumberOf,
    this.stopRenderingLineAfter = ViewportLayout.defaultStopRenderingLineAfter,
    this.onKeyEvent,
    this.keyResolver,
    this.onHover,
    this.onContentPointerDown,
    this.onContextMenu,
    this.onViewChanged,
    this.onChangeBarTap,
    this.onReadOnlyEdit,
    this.lineAnnotations,
    this.contentCursor,
  });

  final EditorSurfaceController controller;
  final FocusNode? focusNode;
  final TextStyle style;
  final Color backgroundColor;

  /// Selection fill while focused (`editor.selectionBackground`).
  final Color selectionColor;
  final Color caretColor;

  /// Whether long lines wrap at the text area's width; documents longer
  /// than [maxWrappedLines] do not (a wrapped layout shapes every line).
  final bool wrap;

  /// The most lines a document may have and still wrap.
  static const maxWrappedLines = 5000;

  /// Optional one-based token spans, supplied by the active theme/tokenizer.
  /// Read lazily for painted lines; spans whose text no longer matches a
  /// line are ignored until the caller supplies fresh ones.
  final Map<int, List<TextSpan>>? styledLines;

  /// Allows selection and copying, but no user-originated text mutations.
  /// Programmatic changes to [controller] are still reflected in the surface.
  final bool readOnly;

  /// Colors for gutter, highlights, scrollbars and minimap.
  final EditorViewTheme theme;

  /// View decorations (find matches, diagnostics) over the current text.
  /// Only those intersecting visible lines are painted; pass the same list
  /// instance while unchanged.
  final List<EditorDecoration> decorations;

  /// More decorations, each set searched per visible line: decoration
  /// types (`EditorDecorationsController`), inlay hints
  /// (`EditorInlayHintsController`), tracked ranges. The surface repaints
  /// when one notifies, and lays lines out anew when one
  /// [EditorDecorationProvider.affectsLayout].
  final List<EditorDecorationProvider> decorationProviders;

  /// Ghost text of an inline completion: painted after the caret (its
  /// other lines in a view zone); while it shows, Tab accepts it, Escape
  /// hides it and Cmd/Ctrl+Right accepts its next word.
  final EditorInlineSuggestController? inlineSuggest;

  /// CodeLenses, as view zones above their lines; told which lines are in
  /// view so it can resolve them.
  final EditorCodeLensController? codeLens;
  final EditorCodeLensColors codeLensColors;

  /// The codicon for `$(name)` in CodeLens titles.
  final IconData? Function(String name)? codeLensIcon;

  /// The image of a decoration's gutter icon (`gutterIconPath`), sized
  /// into the glyph margin cell (as `gutterIconSize` says) by the surface;
  /// without it gutter icons are not shown.
  final Widget Function(BuildContext context, EditorGutterIcon icon)?
  gutterIconBuilder;

  /// Space between lines (see [EditorViewZone]).
  final List<EditorViewZone> viewZones;

  /// The scroll position (left, top), for editors that scroll together, as
  /// a diff editor's two do: the surface follows it and sets it as it
  /// scrolls.
  final ValueNotifier<Offset>? scrollPosition;

  final bool lineNumbers;

  /// The fewest digits the line numbers' column has room for
  /// (`lineNumbersMinChars`).
  final int lineNumbersMinChars;

  /// The room between the line numbers and the text (`lineDecorationsWidth`),
  /// besides the folding chevrons'.
  final double lineDecorationsWidth;

  /// Reserves Monaco's glyph margin (one line height) left of line numbers.
  final bool glyphMargin;

  /// The glyph margin's width; a line height when null.
  final double? glyphMarginWidth;

  /// Indentation-based folding with chevrons in the gutter.
  final bool folding;

  /// Lines hidden besides collapsed folds' (a diff's unchanged ones), with
  /// no placeholder: the embedder shows what stands for them, in a zone.
  final HiddenLineRanges? hiddenLines;

  /// Folding markers/off-side rule; defaults to the controller's
  /// `languageConfiguration.folding`.
  final FoldingRules? foldingRules;

  /// Bracket pairs for matching; defaults to the controller's
  /// `languageConfiguration.brackets`, then `()[]{}`.
  final List<CharacterPair>? brackets;
  final bool matchBrackets;

  /// Highlights other visible occurrences of a single-line selection.
  final bool selectionHighlight;
  final bool indentGuides;
  final EditorRenderWhitespace renderWhitespace;

  /// Minimap on the right; hidden automatically in narrow editors.
  final bool showMinimap;

  /// The vertical scrollbar at the right, with its overview ruler; off
  /// where something else scrolls the editor (a diff editor's overview).
  final bool verticalScrollbar;

  /// The horizontal scrollbar at the bottom; off where something else
  /// shows one (an editor as tall as its lines, whose foot is out of view;
  /// see [EditorSurfaceView.maxScrollLeft]).
  final bool horizontalScrollbar;

  /// `editor.stopRenderingLineAfter`: longer lines are shaped and painted
  /// only this far, then end in a "Show more (…)" pill (-1 for never).
  final int stopRenderingLineAfter;
  final double minimapWidth;

  /// Allows scrolling until the last line is at the top of the viewport.
  final bool scrollBeyondLastLine;

  /// `scrollbar.alwaysConsumeMouseWheel`: a wheel's move is the editor's
  /// even where it cannot scroll that way; when false, it goes on to what
  /// is around the editor (a page it is in) there.
  final bool alwaysConsumeMouseWheel;

  /// The number shown by each line (from 1), where the text is part of a
  /// longer one (lines of a diff's hunks); the line's own when null.
  final int Function(int line)? lineNumberOf;

  /// Sees focused key events before the editor's own bindings; return
  /// [KeyEventResult.handled] to consume one (e.g. a suggest widget's arrows).
  final KeyEventResult Function(KeyEvent event)? onKeyEvent;

  /// The app's keybindings, which pick the command a key runs instead of
  /// the editor's defaults (see [handleEditorKeyEvent]).
  final EditorKeyResolver? keyResolver;

  /// The text offset under the mouse (null off the text), with the
  /// pointer's global position (null once it left the surface), for hovers
  /// and links.
  final void Function(int? offset, Offset? position)? onHover;

  /// A primary-button press on the text at [offset]; return true to consume
  /// it (e.g. Cmd/Ctrl+click to go to a definition).
  final bool Function(int offset, PointerDownEvent event)? onContentPointerDown;

  /// A secondary-button press on the text, at [globalPosition]: the caret
  /// has moved there unless it was in a selection (`ContextMenuController`).
  final ValueChanged<Offset>? onContextMenu;

  /// Called when the user attempts to edit via keyboard while [readOnly] is
  /// true, e.g. to show a read-only tooltip at the caret.
  final VoidCallback? onReadOnlyEdit;

  /// Called after the view scrolls or is laid out anew, so overlays anchored
  /// with [EditorSurfaceView] can follow.
  final VoidCallback? onViewChanged;

  /// A press on a change mark ([EditorChangeBar]) by [lineNumber], at
  /// [globalPosition]: VS Code's dirty diff peek, JetBrains' change popup.
  /// The mark shows a pointer while there is one.
  final void Function(int lineNumber, Offset globalPosition)? onChangeBarTap;

  /// A column of text by the line numbers, if any (JetBrains' Annotate).
  final EditorLineAnnotations? lineAnnotations;

  /// Overrides the text cursor over the content (e.g. a pointer on a link).
  final MouseCursor? contentCursor;

  /// Where the line numbers end (Monaco's `decorationsLeft`) in a surface
  /// of [lineCount] lines in [style]: an inline diff shows its original
  /// editor this wide.
  static double lineNumbersRight({
    required TextStyle style,
    required TextScaler textScaler,
    required int lineCount,
    required bool glyphMargin,
  }) {
    const none = Color(0x00000000);
    final glyphs = EditorGutterGlyphs(
      style: style,
      textScaler: textScaler,
      foreground: none,
      activeForeground: none,
      placeholderForeground: none,
    );
    try {
      return EditorViewGeometry.compute(
        size: const Size(1e4, 0),
        lineHeight: glyphs.lineHeight,
        digitWidth: glyphs.digitWidth,
        lineCount: lineCount,
        glyphMargin: glyphMargin,
        lineNumbers: true,
        folding: false,
        minimapWidth: 0,
      ).decorationsLeft;
    } finally {
      glyphs.dispose();
    }
  }

  @override
  State<EditorSurface> createState() => _EditorSurfaceState();
}

/// View geometry an [EditorSurface]'s state exposes (through its key) for
/// anchoring overlays such as hovers and the suggest widget. Rects are in
/// the surface's local coordinates; null before the first layout.
abstract interface class EditorSurfaceView {
  /// The caret box at [offset] (one line tall), clipped to nothing.
  Rect? caretRectAt(int offset);

  /// The one-based model [lineNumber]'s rows (at a hidden line, where it
  /// would be), across the text area: found without laying its text out,
  /// for what follows many lines as the view scrolls.
  Rect? lineRectAt(int lineNumber);

  /// The union of the boxes of `[start, end)` on the line of [start].
  Rect? rangeRectAt(int start, int end);

  /// The text area (right of the gutter, left of the minimap).
  Rect? get textArea;

  /// How far the text scrolls left at most ([scrollOffset]'s `dx`); 0
  /// before the first layout.
  double get maxScrollLeft;

  /// The line numbers' column, in the gutter; null before the first layout.
  Rect? get lineNumbersArea;

  /// The glyph margin cell of [lineNumber], when visible.
  Rect? glyphMarginRect(int lineNumber);

  /// The text offset at a surface-local [position], or null outside the
  /// text of a line.
  int? textOffsetAt(Offset position);

  /// Scrolls so that `[start, end)` is visible, centered when it is not,
  /// or always when [center]. Smoothly glides when [animate] is true, and
  /// plays a breathing border highlight over the target lines when [pulse]
  /// is true.
  void revealRange(
    int start,
    int end, {
    bool center = false,
    bool animate = false,
    bool pulse = false,
  });

  /// The one-based line range currently highlighted by a reveal pulse, if any.
  ({int first, int last})? get revealPulseLines;

  /// Whether the bottom of the last line is in view (within [tolerance]
  /// pixels); false before the first layout.
  bool isAtBottom({double tolerance = 4});

  /// Scrolls so the last line sits at the bottom of the viewport without
  /// scrolling past it into [EditorSurface.scrollBeyondLastLine].
  void scrollToBottom();

  double get lineHeight;

  /// How far the text is scrolled, left and down.
  Offset get scrollOffset;

  /// Where the view is (its scroll as a line, its folds), as given to its
  /// controller when the surface lets it go; null before the first layout.
  EditorViewState? get viewState;

  /// The first and last one-based model lines with a visible row; null
  /// before the first layout or when none is visible.
  ({int first, int last})? get visibleLineRange;

  /// Overrides indentation folding with provider ranges; null restores it.
  void setFoldingRanges(List<FoldRange>? ranges);

  /// The decorations (all sources) touching [offset], e.g. for their
  /// hover messages.
  List<EditorDecoration> decorationsAt(int offset);
}

enum _Part {
  none,
  content,
  gutter,
  minimap,
  verticalScrollbar,
  horizontalScrollbar,
}

enum _DragMode {
  none,
  text,
  word,
  line,
  column,
  verticalScrollbar,
  horizontalScrollbar,
  minimap,
}

class _EditorSurfaceState extends State<EditorSurface>
    with TextInputClient, TickerProviderStateMixin
    implements EditorViewHost, EditorSurfaceView {
  final GlobalKey _paintKey = GlobalKey();
  late FocusNode _focusNode;
  late bool _ownsFocusNode;
  TextInputConnection? _connection;
  bool _updatingFromPlatform = false;
  bool _scrollToCaret = false;
  bool _centerCaret = false;
  bool _scrollToBottom = false;

  // Layout and its inputs.
  ViewportLayout? _layout;
  DocumentSnapshot? _layoutSnapshot;
  TextStyle? _layoutStyle;
  Size? _layoutSize;
  TextDirection? _layoutDirection;
  TextScaler? _layoutScaler;
  double? _layoutDevicePixelRatio;
  bool? _layoutWrap;
  Map<int, List<TextSpan>>? _layoutStyledLines;
  HiddenLineRanges? _layoutHidden;
  List<ViewportZone> _layoutZones = const [];
  int? _layoutTabSize;
  EditorViewGeometry? _geometry;
  EditorGutterGlyphs? _glyphs;
  double _scrollLeft = 0;
  double _scrollTop = 0;

  /// The view state to show at the next layout ([_showViewState]).
  EditorViewState? _pendingView;

  /// The controller [_layout] was last made for.
  EditorSurfaceController? _laidOut;

  /// Whether the view is as it was given back, the caret not moved since:
  /// focus then leaves it there rather than revealing the caret.
  bool _viewRestored = false;

  // Folding.
  final EditorFoldingModel _folding = EditorFoldingModel();
  int _foldingVersion = 0;
  List<FoldRange>? _providedFoldingRanges;
  DocumentSnapshot? _providedFoldingSnapshot;
  Timer? _foldTimer;
  DocumentSnapshot? _foldTimerSnapshot;
  Object? _foldingConfig;
  List<TextSelection> _revealedSelections = const [];
  static const int _syncFoldingLineLimit = 3000;

  // Decorations, brackets and caches.
  List<EditorDecoration>? _decorationSource;
  SortedDecorations _baseDecorations = SortedDecorations.empty;
  EditorDecorationSet _decorations = SortedDecorations.empty;
  EditorDecorationSet? _layoutDecorations;
  List<EditorViewZone> _zones = const [];

  // Injected text under the pointer.
  EditorInjectedTextTarget? _hoveredTarget;
  MouseCursor? _injectionCursor;
  ({int first, int last})? _reportedViewport;
  Object? _bracketKey;
  BracketMatch? _bracketMatch;
  final IndentGuideCache _guideCache = IndentGuideCache();
  final MinimapCache _minimapCache = MinimapCache();
  final OverviewRulerCache _overviewCache = OverviewRulerCache();

  // Caret blinking.
  final ValueNotifier<bool> _caretVisible = ValueNotifier(true);
  Timer? _blinkTimer;
  bool _tickersEnabled = true;
  static const Duration _blinkInterval = Duration(milliseconds: 530);

  // Scrollbars.
  late final AnimationController _scrollbarFade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );
  Timer? _scrollbarHideTimer;

  // Smooth reveal scroll and breathing border pulse.
  AnimationController? _revealScroll;
  double _revealScrollFrom = 0;
  double _revealScrollTo = 0;
  AnimationController? _revealPulse;
  int? _pulseFirstLine;
  int? _pulseLastLine;
  DocumentSnapshot? _pulseSnapshot;
  static const Duration _revealPulseDuration = Duration(milliseconds: 1800);
  ScrollbarPart _hoveredScrollbar = ScrollbarPart.none;
  bool _pointerInside = false;
  _Part _hover = _Part.none;

  /// Whether the pointer is on a change mark [EditorSurface.onChangeBarTap]
  /// takes presses on, or an annotation pressed likewise.
  bool _hoverChangeBar = false;

  /// The line whose annotation the pointer is on.
  int? _hoverAnnotation;

  /// Tells [EditorLineAnnotations.onHover] of the pointer coming onto
  /// [line]'s annotation, or off them (null).
  void _hoverAnnotationAt(int? line, Offset position) {
    if (line == _hoverAnnotation) return;
    _hoverAnnotation = line;
    final box = context.findRenderObject();
    final global = box is RenderBox && box.hasSize
        ? box.localToGlobal(position)
        : position;
    widget.lineAnnotations?.onHover?.call(line, global);
  }

  // Pointer interaction.
  _DragMode _dragMode = _DragMode.none;
  int? _dragPointer;
  int _dragAnchor = 0;
  TextRange _dragWordAnchor = TextRange.empty;
  Offset _dragPosition = Offset.zero;
  Offset _dragStart = Offset.zero;
  double _dragStartScroll = 0;
  Timer? _autoScrollTimer;
  Duration? _lastClickTime;
  Offset? _lastClickPosition;
  int _clickCount = 0;
  static const Duration _multiClickTimeout = Duration(milliseconds: 500);
  bool _focusFromPointer = false;

  bool get _isSelectionDrag =>
      _dragPointer != null &&
      (_dragMode == _DragMode.text ||
          _dragMode == _DragMode.word ||
          _dragMode == _DragMode.line);

  @override
  void initState() {
    super.initState();
    _ownsFocusNode = widget.focusNode == null;
    _focusNode = widget.focusNode ?? FocusNode();
    _focusNode.addListener(_onFocusChange);
    widget.controller.addListener(_onControllerChange);
    for (final listenable in _listened(widget)) {
      listenable.addListener(_onDecorationsChange);
    }
    if (widget.scrollPosition case final position?) {
      position.addListener(_followScrollPosition);
      _scrollLeft = position.value.dx;
      _scrollTop = position.value.dy;
    } else if (widget.controller.viewState case final view?) {
      _showViewState(view);
    }
  }

  /// Where the view of the controller is, for it to keep: none where a
  /// [EditorSurface.scrollPosition] keeps the scroll.
  void _keepViewState(EditorSurface widget) {
    if (widget.scrollPosition != null) return;
    widget.controller.viewState = _viewStateOf(widget);
  }

  /// Shows [view] of the controller: its folds now, its scroll at the next
  /// layout; the top for none.
  void _showViewState(EditorViewState? view) {
    _scrollToCaret = false;
    _centerCaret = false;
    _scrollToBottom = false;
    _viewRestored = view != null;
    _pendingView = view;
    if (view == null) {
      _scrollTop = 0;
      _scrollLeft = 0;
      return;
    }
    if (widget.folding &&
        view.folds.isNotEmpty &&
        _folding.restoreCollapsed(
          view.folds,
          widget.controller.document.snapshot,
        )) {
      _foldingVersion++;
    }
  }

  bool _followingScroll = false;

  /// What the surface repaints for besides its controller.
  static List<Listenable> _listened(EditorSurface widget) => [
    ...widget.decorationProviders,
    ?widget.inlineSuggest,
    ?widget.codeLens,
  ];

  void _onDecorationsChange() {
    if (mounted) setState(() {});
  }

  void _followScrollPosition() {
    final position = widget.scrollPosition!.value;
    if (position.dx == _scrollLeft && position.dy == _scrollTop) return;
    _followingScroll = true;
    try {
      _scrollToCaret = false;
      _centerCaret = false;
      if (_layout == null) {
        setState(() {
          _scrollLeft = position.dx;
          _scrollTop = position.dy;
        });
      } else {
        _setScroll(top: position.dy, left: position.dx);
      }
    } finally {
      _followingScroll = false;
    }
  }

  @override
  void didUpdateWidget(covariant EditorSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _keepViewState(oldWidget);
      _wheel?.stop();
      _fling?.stop();
      _stopRevealScroll();
      _clearRevealPulse();
      oldWidget.controller.removeListener(_onControllerChange);
      widget.controller.addListener(_onControllerChange);
      _foldTimer?.cancel();
      _foldTimer = null;
      _foldTimerSnapshot = null;
      _folding.clearRegions();
      _providedFoldingRanges = null;
      _providedFoldingSnapshot = null;
      _foldingConfig = null;
      _foldingVersion++;
      _inputWindow = null;
      _sendInputWindow();
      if (widget.scrollPosition == null) {
        _showViewState(widget.controller.viewState);
      }
    }
    if (oldWidget.focusNode != widget.focusNode) {
      _focusNode.removeListener(_onFocusChange);
      _detach();
      if (_ownsFocusNode) _focusNode.dispose();
      _ownsFocusNode = widget.focusNode == null;
      _focusNode = widget.focusNode ?? FocusNode();
      _focusNode.addListener(_onFocusChange);
      if (_focusNode.hasFocus) _onFocusChange();
    }
    if (oldWidget.readOnly != widget.readOnly) _onFocusChange();
    final oldListened = _listened(oldWidget);
    final listened = _listened(widget);
    if (!listEquals(oldListened, listened)) {
      for (final listenable in oldListened) {
        listenable.removeListener(_onDecorationsChange);
      }
      for (final listenable in listened) {
        listenable.addListener(_onDecorationsChange);
      }
    }
    if (oldWidget.scrollPosition != widget.scrollPosition) {
      oldWidget.scrollPosition?.removeListener(_followScrollPosition);
      widget.scrollPosition?.addListener(_followScrollPosition);
      // Scrolled as the new one says.
      if (widget.scrollPosition case final position?) {
        _pendingView = null;
        _scrollLeft = position.value.dx;
        _scrollTop = position.value.dy;
      }
    }
  }

  void _onFocusChange() {
    // Focus from a pointer press must not reveal the old caret (e.g. when
    // clicking the minimap or a scrollbar); the press sets its own selection.
    if (_focusNode.hasFocus &&
        !_focusFromPointer &&
        !_viewRestored &&
        !(_revealScroll?.isAnimating ?? false)) {
      _scrollToCaret = true;
    }
    _focusFromPointer = false;
    if (_focusNode.hasFocus && !widget.readOnly) {
      if (_connection?.attached != true) {
        _connection = TextInput.attach(
          this,
          TextInputConfiguration(
            viewId: View.of(context).viewId,
            inputType: TextInputType.multiline,
            inputAction: TextInputAction.newline,
            autocorrect: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            enableSuggestions: false,
            enableInteractiveSelection: false,
          ),
        );
      }
      _inputWindow = null;
      _sendInputWindow();
      _connection!.show();
      _scheduleGeometry();
    } else {
      _detach();
    }
    _restartBlink();
    if (mounted) setState(() {});
  }

  void _detach() {
    _connection?.close();
    _connection = null;
    _inputWindow = null;
  }

  /// What the platform's text input has of the document: the lines around
  /// the selection, not the whole text, which it would be sent at every
  /// change and send back at every key (see [TextInputWindow]).
  TextInputWindow? _inputWindow;

  /// Gives the platform's text input the window around the selection,
  /// unless it has that already.
  void _sendInputWindow() {
    if (_connection?.attached != true) return;
    final window = TextInputWindow.around(widget.controller.value);
    final previous = _inputWindow;
    _inputWindow = window;
    if (previous == null || previous.value != window.value) {
      _connection!.setEditingState(window.value);
    }
  }

  void _onControllerChange() {
    if (_pulseSnapshot != null &&
        (!widget.controller.suppressReveal ||
            !identical(_pulseSnapshot, widget.controller.document.snapshot))) {
      _clearRevealPulse();
    }
    // While drag-selecting or during a silent reload, keep scroll as is.
    if (!_isSelectionDrag && !widget.controller.suppressReveal) {
      _stopRevealScroll();
      _scrollToCaret = true;
      _centerCaret = widget.controller.revealCentered;
    }
    _viewRestored = false;
    if (!_updatingFromPlatform) _sendInputWindow();
    _restartBlink();
    if (mounted) setState(() {});
  }

  /// Carets stay solid while typing or moving, then blink (Monaco `blink`).
  void _restartBlink() {
    _blinkTimer?.cancel();
    _blinkTimer = null;
    _caretVisible.value = true;
    if (!mounted || !_focusNode.hasFocus || !_tickersEnabled) return;
    _blinkTimer = Timer.periodic(_blinkInterval, (_) {
      _caretVisible.value = !_caretVisible.value;
    });
  }

  @override
  TextEditingValue get currentTextEditingValue =>
      (_inputWindow ?? TextInputWindow.around(widget.controller.value)).value;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    if (!_canEdit || _connection?.attached != true) return;
    final window =
        _inputWindow ?? TextInputWindow.around(widget.controller.value);
    final edit = window.edit(value);
    _updatingFromPlatform = true;
    try {
      widget.controller.applyPlatformEdit(
        edit.start,
        edit.end,
        edit.text,
        selection: edit.selection,
        composing: edit.composing,
      );
    } finally {
      _updatingFromPlatform = false;
    }
    if (_connection?.attached != true) return;
    // The platform goes on with the window as it edited it while the model
    // is what it made: told nothing, nothing it sends next can be of a
    // window it has not had yet.
    final model = widget.controller.value;
    final kept = TextInputWindow.within(
      model,
      window.start,
      window.end + edit.text.length - (edit.end - edit.start),
    );
    if (kept != null && kept.value == value && !_atWindowEdge(kept, model)) {
      _inputWindow = kept;
      return;
    }
    // Auto-closing, surround and multi-cursor replication can make the model
    // differ from what the platform sent; the platform must see the result.
    final around = TextInputWindow.around(model);
    _inputWindow = around;
    if (around.value != value) _connection!.setEditingState(around.value);
  }

  /// Whether the selection of [window] reached an end of it that is not the
  /// document's, where a soft keyboard's next deletion (deleteSurroundingText
  /// on Android) would find nothing; not while composing, which a new window
  /// would interrupt.
  static bool _atWindowEdge(TextInputWindow window, TextEditingValue model) {
    final value = window.value;
    final composing = value.composing;
    if (composing.isValid && !composing.isCollapsed) return false;
    final selection = value.selection;
    if (!selection.isValid) return false;
    return (selection.start == 0 && window.start > 0) ||
        (selection.end == value.text.length && window.end < model.text.length);
  }

  @override
  void performAction(TextInputAction action) {
    if (!_focusNode.hasFocus) return;
    if (_canEdit && action == TextInputAction.newline) {
      widget.controller.newline();
    }
    if (action == TextInputAction.done) _focusNode.unfocus();
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  bool onFocusReceived() {
    _focusNode.requestFocus();
    return true;
  }

  @override
  void connectionClosed() {
    _connection = null;
    _inputWindow = null;
    _focusNode.unfocus();
  }

  bool get _canEdit => mounted && _focusNode.hasFocus && !widget.readOnly;

  bool get _canCopy {
    final value = widget.controller.value;
    return mounted &&
        _focusNode.hasFocus &&
        value.selection.isValid &&
        !value.selection.isCollapsed &&
        value.selection.end <= value.text.length;
  }

  bool get _canCopyOrLine {
    final selection = widget.controller.value.selection;
    return mounted && _focusNode.hasFocus && selection.isValid;
  }

  void _requestSemanticFocus() {
    if (!_focusNode.canRequestFocus) return;
    _focusNode.requestFocus();
    if (!widget.readOnly) _connection?.show();
  }

  /// What accessibility is given of the document: the same lines around the
  /// selection as the platform's text input, as Monaco gives a screen reader
  /// a page, not the whole text at every change.
  TextInputWindow get _semanticWindow =>
      _inputWindow ?? TextInputWindow.around(widget.controller.value);

  void _setSemanticText(String text) {
    if (!_canEdit) return;
    // A full accessibility replacement commits any active composition, just
    // like Flutter's editable text semantics. Never normalize the raw text.
    final edit = _semanticWindow.edit(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    );
    widget.controller.applyPlatformEdit(
      edit.start,
      edit.end,
      edit.text,
      selection: edit.selection,
    );
  }

  void _setSemanticSelection(TextSelection selection) {
    if (!mounted || !_focusNode.hasFocus || !selection.isValid) return;
    // Selection commands use the controller's composition-commit policy;
    // exposing semantics alone never changes the editing value or composition.
    final window = _semanticWindow;
    final length = window.value.text.length;
    final mapped = window
        .edit(
          window.value.copyWith(
            selection: TextSelection(
              baseOffset: selection.baseOffset.clamp(0, length),
              extentOffset: selection.extentOffset.clamp(0, length),
            ),
          ),
        )
        .selection;
    widget.controller.select(mapped.baseOffset, mapped.extentOffset);
  }

  void _moveSemanticCursor(int direction, bool extendSelection) {
    if (!mounted || !_focusNode.hasFocus) return;
    widget.controller.moveHorizontal(
      direction,
      extend: extendSelection,
      collapseSelection: false,
    );
  }

  void _invokeTextAction(Intent intent) {
    final actionContext = _paintKey.currentContext;
    if (mounted && _focusNode.hasFocus && actionContext != null) {
      Actions.maybeInvoke(actionContext, intent);
    }
  }

  Future<void> _copyOrCut(CopySelectionTextIntent intent) {
    final controller = widget.controller;
    if (intent.collapseSelection && widget.readOnly) {
      widget.onReadOnlyEdit?.call();
      return Future<void>.value();
    }
    return intent.collapseSelection
        ? controller.cut(
            canEdit: () => _canEdit && identical(widget.controller, controller),
          )
        : controller.copy();
  }

  Future<void> _paste(PasteTextIntent intent) {
    if (widget.readOnly) {
      widget.onReadOnlyEdit?.call();
      return Future<void>.value();
    }
    final controller = widget.controller;
    return controller.paste(
      canEdit: () => _canEdit && identical(widget.controller, controller),
    );
  }

  @override
  void performSelector(String selectorName) {
    // With the app's keybindings, keys run their commands and a key none
    // has does nothing: the text system's editing selectors, which such
    // keys still send, are not used.
    if (!_focusNode.hasFocus || widget.keyResolver != null) return;
    handleEditorSelector(
      widget.controller,
      this,
      selectorName,
      onReadOnlyEdit: widget.readOnly ? widget.onReadOnlyEdit : null,
    );
  }

  // EditorViewHost.

  @override
  bool get canEdit => _canEdit;

  @override
  void invokeTextAction(Intent intent) => _invokeTextAction(intent);

  @override
  void scrollByRows(int rows) {
    final lineHeight = _layout?.lineHeight ?? 0;
    if (rows == 0 || lineHeight <= 0) return;
    _scrollBy(0, rows * lineHeight);
  }

  @override
  EditorFoldingModel? get foldingModel => widget.folding ? _folding : null;

  @override
  void foldingChanged() {
    if (!mounted) return;
    setState(() => _foldingVersion++);
    _moveCaretsOutOfFolds();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final start = widget.controller.value.selection.start;
      if (start >= 0) revealRange(start, start);
    });
  }

  @override
  int get pageRowCount {
    final layout = _layout;
    if (layout == null || layout.lineHeight <= 0) return 1;
    return math.max(
      1,
      (layout.viewportSize.height / layout.lineHeight).floor(),
    );
  }

  /// Moves by view rows (collapsed folds count as one row). Moving above the
  /// first row goes to the document start and below the last row to its end,
  /// like Monaco's cursor up/down.
  @override
  ({int offset, double x}) verticalTarget(
    int offset,
    int rows, {
    double? preferredX,
  }) {
    final layout = _layout;
    if (layout == null) return (offset: offset, x: preferredX ?? 0);
    final length = layout.snapshot.text.length;
    final origin = layout.caretRect(offset.clamp(0, length));
    final x = preferredX ?? origin.left + layout.horizontalScrollOffset;
    var y =
        origin.center.dy +
        layout.verticalScrollOffset +
        rows * layout.lineHeight;
    if (layout.zones.isNotEmpty) {
      // By rows, over the zones between them.
      final index = layout.rowIndexAt(
        origin.center.dy + layout.verticalScrollOffset,
      );
      final target = index + rows;
      if (target < 0) return (offset: 0, x: x);
      if (target >= layout.rows.length) return (offset: length, x: x);
      y = layout.rowTop(target) + layout.rows[target].height / 2;
    }
    if (y < 0) return (offset: 0, x: x);
    if (y >= layout.contentHeight) return (offset: length, x: x);
    final target = layout.hitTest(
      Offset(
        x - layout.horizontalScrollOffset,
        y - layout.verticalScrollOffset,
      ),
    );
    return (offset: target, x: x);
  }

  // EditorSurfaceView.

  @override
  double get lineHeight => _layout?.lineHeight ?? 0;

  @override
  Offset get scrollOffset => Offset(_scrollLeft, _scrollTop);

  @override
  EditorViewState? get viewState => _viewStateOf(widget);

  /// The view of [widget]'s controller (this surface's, or the one it had).
  EditorViewState? _viewStateOf(EditorSurface widget) {
    final layout = _layout;
    // Not laid out since its controller came.
    if (layout == null || !identical(_laidOut, widget.controller)) {
      return widget.controller.viewState;
    }
    if (_pendingView case final pending?) return pending;
    final line = layout.lineNumberAt(_scrollTop);
    return EditorViewState(
      firstLine: line,
      firstLineOffset: _scrollTop - layout.lineTop(line),
      scrollLeft: _scrollLeft,
      folds: widget.folding
          ? _folding.collapsedState(layout.snapshot)
          : const [],
    );
  }

  @override
  ({int first, int last})? get visibleLineRange {
    final lines = _layout?.visibleLineNumbers;
    if (lines == null) return null;
    int? first;
    var last = 0;
    for (final line in lines) {
      if (first == null || line < first) first = line;
      if (line > last) last = line;
    }
    return first == null ? null : (first: first, last: last);
  }

  @override
  Rect? get textArea => _geometry?.contentRect;

  @override
  Rect? get lineNumbersArea => switch (_geometry) {
    final geometry? => Rect.fromLTWH(
      geometry.lineNumbersLeft,
      0,
      geometry.lineNumbersWidth,
      geometry.size.height,
    ),
    null => null,
  };

  @override
  double get maxScrollLeft => switch (_layout) {
    final layout? => _maxScrollLeft(layout),
    null => 0,
  };

  @override
  Rect? lineRectAt(int lineNumber) {
    final layout = _layout;
    final geometry = _geometry;
    if (layout == null || geometry == null) return null;
    final content = geometry.contentRect;
    return Rect.fromLTWH(
      content.left,
      content.top + layout.lineTop(lineNumber) - layout.verticalScrollOffset,
      content.width,
      layout.lineRowsHeight(lineNumber),
    );
  }

  @override
  Rect? caretRectAt(int offset) {
    final layout = _layout;
    final geometry = _geometry;
    if (layout == null || geometry == null) return null;
    final length = layout.snapshot.text.length;
    final caret = layout.caretRect(offset.clamp(0, length));
    return Rect.fromLTWH(
      caret.left,
      caret.top,
      caret.width,
      layout.lineHeight,
    ).shift(geometry.contentRect.topLeft);
  }

  @override
  Rect? rangeRectAt(int start, int end) {
    final layout = _layout;
    final geometry = _geometry;
    if (layout == null || geometry == null) return null;
    final a = caretRectAt(start);
    if (a == null) return null;
    final snapshot = layout.snapshot;
    final line = snapshot.positionAtOffset(start).lineNumber - 1;
    final clampedEnd = end.clamp(start, snapshot.contentEnds[line]);
    final b = layout
        .caretRect(clampedEnd, affinity: TextAffinity.upstream)
        .shift(geometry.contentRect.topLeft);
    return Rect.fromLTRB(
      a.left,
      a.top,
      math.max(a.left + 1, b.left),
      a.top + layout.lineHeight,
    );
  }

  @override
  List<EditorDecoration> decorationsAt(int offset) => [
    for (final decoration in _decorations.intersecting(offset, offset))
      if (decoration.start <= offset && offset <= decoration.end) decoration,
  ];

  @override
  Rect? glyphMarginRect(int lineNumber) {
    final layout = _layout;
    final geometry = _geometry;
    if (layout == null || geometry == null || !widget.glyphMargin) return null;
    final snapshot = layout.snapshot;
    if (lineNumber < 1 || lineNumber > snapshot.lineCount) return null;
    final caret = layout.caretRect(snapshot.lineStarts[lineNumber - 1]);
    final top = caret.top + geometry.contentRect.top;
    if (top + layout.lineHeight < 0 || top > geometry.size.height) return null;
    return Rect.fromLTWH(0, top, geometry.glyphMarginWidth, layout.lineHeight);
  }

  @override
  int? textOffsetAt(Offset position) {
    final layout = _layout;
    final geometry = _geometry;
    if (layout == null || geometry == null) return null;
    if (!geometry.contentRect.contains(position)) return null;
    final local = position - geometry.contentRect.topLeft;
    final offset = layout.hitTest(local);
    final snapshot = layout.snapshot;
    final line = snapshot.positionAtOffset(offset).lineNumber - 1;
    final top = layout.caretRect(offset).top;
    // Below the last line (hitTest clamps).
    if (local.dy >= top + layout.lineHeight) return null;
    final end = layout.caretRect(
      snapshot.contentEnds[line],
      affinity: TextAffinity.upstream,
    );
    if (local.dx > end.left + 1) return null;
    return offset;
  }

  @override
  ({int first, int last})? get revealPulseLines =>
      _pulseFirstLine != null && _pulseLastLine != null
      ? (first: _pulseFirstLine!, last: _pulseLastLine!)
      : null;

  @override
  void revealRange(
    int start,
    int end, {
    bool center = false,
    bool animate = false,
    bool pulse = false,
  }) {
    final layout = _layout;
    if (layout == null) return;
    final snapshot = layout.snapshot;
    final length = snapshot.text.length;
    final clampedStart = start.clamp(0, length);
    final clampedEnd = end.clamp(clampedStart, length);
    if (pulse) {
      _startRevealPulse(snapshot, clampedStart, clampedEnd);
    }
    final startLine = snapshot.positionAtOffset(clampedStart).lineNumber;
    final endLine = snapshot.positionAtOffset(clampedEnd).lineNumber;
    final rangeTop = layout.lineTop(startLine);
    final rangeBottom =
        layout.lineTop(endLine) + layout.lineRowsHeight(endLine);
    final h = layout.viewportSize.height;
    final visibleTop = rangeTop - _scrollTop;
    final visibleBottom = rangeBottom - _scrollTop;
    if (!center && visibleTop >= 0 && visibleBottom <= h) return;
    _scrollToCaret = false;
    _centerCaret = false;
    _scrollToBottom = false;
    final rangeHeight = rangeBottom - rangeTop;
    final desiredTop = rangeHeight <= h
        ? rangeTop - (h - rangeHeight) / 2
        : rangeTop - layout.lineHeight * 2;
    final targetTop = desiredTop.clamp(0.0, _maxScrollTop(layout));
    if (!animate ||
        !_tickersEnabled ||
        MediaQuery.disableAnimationsOf(context) ||
        (targetTop - _scrollTop).abs() < 1.0) {
      _setScroll(top: targetTop);
      return;
    }
    _animateScrollTo(targetTop, h);
  }

  void _animateScrollTo(double targetTop, double viewportHeight) {
    _wheel?.stop();
    _fling?.stop();
    final delta = targetTop - _scrollTop;
    final maxGlide = math.max(viewportHeight * 5, 1600.0);
    final startTop = delta.abs() > maxGlide
        ? targetTop - delta.sign * maxGlide
        : _scrollTop;
    final distance = (targetTop - startTop).abs();
    final ms = (240 + (distance / 2200 * 180).clamp(0, 180)).round();
    _revealScrollFrom = startTop;
    _revealScrollTo = targetTop;
    final controller = _revealScroll ??= AnimationController(vsync: this)
      ..addListener(_onRevealScrollTick);
    controller.duration = Duration(milliseconds: ms);
    if (startTop != _scrollTop) {
      _setScroll(top: startTop, revealScroll: true);
    }
    controller.forward(from: 0);
  }

  void _onRevealScrollTick() {
    final controller = _revealScroll;
    if (controller == null || !mounted) return;
    final t = Curves.easeOutCubic.transform(controller.value);
    final nextTop =
        _revealScrollFrom + (_revealScrollTo - _revealScrollFrom) * t;
    _setScroll(top: nextTop, revealScroll: true);
  }

  void _stopRevealScroll() {
    _revealScroll?.stop();
  }

  void _startRevealPulse(DocumentSnapshot snapshot, int start, int end) {
    final firstLine = snapshot.positionAtOffset(start).lineNumber;
    final lastLine = snapshot.positionAtOffset(end).lineNumber;
    _pulseFirstLine = firstLine;
    _pulseLastLine = lastLine;
    _pulseSnapshot = snapshot;
    final controller = _revealPulse ??= AnimationController(
      vsync: this,
      duration: _revealPulseDuration,
    );
    if (!_tickersEnabled || MediaQuery.disableAnimationsOf(context)) {
      controller.value = 1;
    } else {
      controller.forward(from: 0);
    }
    if (mounted) setState(() {});
  }

  void _clearRevealPulse() {
    _revealPulse?.stop();
    if (_pulseFirstLine == null && _pulseLastLine == null) return;
    _pulseFirstLine = null;
    _pulseLastLine = null;
    _pulseSnapshot = null;
    if (mounted) setState(() {});
  }

  double _bottomScrollTop(ViewportLayout layout) =>
      math.max(0.0, layout.contentHeight - layout.viewportSize.height);

  @override
  bool isAtBottom({double tolerance = 4}) {
    final layout = _layout;
    if (layout == null) return false;
    return _scrollTop >= _bottomScrollTop(layout) - tolerance;
  }

  @override
  void scrollToBottom() {
    _scrollToCaret = false;
    _centerCaret = false;
    _wheel?.stop();
    _fling?.stop();
    _stopRevealScroll();
    final layout = _layout;
    if (layout != null &&
        identical(_layoutSnapshot, widget.controller.document.snapshot)) {
      _scrollToBottom = false;
      _setScroll(top: _bottomScrollTop(layout));
      return;
    }
    _scrollToBottom = true;
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollToBottom) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  // Scrolling.

  double _scrollHeight(ViewportLayout layout) {
    final viewport = layout.viewportSize.height;
    final extra = widget.scrollBeyondLastLine
        ? math.max(0.0, viewport - layout.lineHeight)
        : 0.0;
    return math.max(layout.contentHeight + extra, viewport);
  }

  double _maxScrollTop(ViewportLayout layout) =>
      math.max(0.0, _scrollHeight(layout) - layout.viewportSize.height);

  double _scrollWidth(ViewportLayout layout) => layout.wrap
      ? layout.viewportSize.width
      : layout.contentWidth +
            EditorCaretPainter.caretWidth +
            4 * layout.averageCharWidth;

  double _maxScrollLeft(ViewportLayout layout) =>
      math.max(0.0, _scrollWidth(layout) - layout.viewportSize.width);

  double? _snapPixelRatio(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.windows) return null;
    return MediaQuery.maybeDevicePixelRatioOf(context);
  }

  double _paintScrollTop(double scrollTop) =>
      snapToDevicePixel(scrollTop, _layoutDevicePixelRatio);

  /// Scrolls the view, stopping a wheel's notches gliding it unless it is
  /// theirs ([wheel]), a trackpad's fling unless it is that ([fling]), and
  /// a smooth reveal scroll unless it is that ([revealScroll]).
  void _setScroll({
    double? top,
    double? left,
    bool wheel = false,
    bool fling = false,
    bool revealScroll = false,
  }) {
    if (!wheel) _wheel?.stop();
    if (!fling) _fling?.stop();
    if (!revealScroll) _stopRevealScroll();
    final layout = _layout;
    if (layout == null) return;
    final nextTop = (top ?? _scrollTop).clamp(0.0, _maxScrollTop(layout));
    final nextLeft = (left ?? _scrollLeft).clamp(0.0, _maxScrollLeft(layout));
    if (nextTop == _scrollTop && nextLeft == _scrollLeft) return;
    setState(() {
      _scrollTop = nextTop;
      _scrollLeft = nextLeft;
      layout.setScrollOffset(
        horizontal: nextLeft,
        vertical: _paintScrollTop(nextTop),
      );
    });
    if (!_followingScroll) {
      widget.scrollPosition?.value = Offset(nextLeft, nextTop);
    }
    _revealScrollbars();
    _scheduleGeometry();
    widget.onViewChanged?.call();
  }

  void _scrollBy(double dx, double dy) {
    _scrollToCaret = false;
    _centerCaret = false;
    _scrollToBottom = false;
    _clearRevealPulse();
    _setScroll(top: _scrollTop + dy, left: _scrollLeft + dx);
  }

  /// A mouse wheel's notches gliding the view.
  WheelGlider? _wheel;

  /// Scrolls by a mouse wheel's notch: over a few frames, as lists do
  /// ([WheelGlide]).
  void _glideBy(double dx, double dy) {
    final layout = _layout;
    if (layout == null) return;
    _scrollToCaret = false;
    _centerCaret = false;
    _scrollToBottom = false;
    _fling?.stop();
    _stopRevealScroll();
    _clearRevealPulse();
    (_wheel ??= WheelGlider(vsync: this, move: _glide)).add(
      Offset(dx, dy),
      at: Offset(_scrollLeft, _scrollTop),
      max: Offset(_maxScrollLeft(layout), _maxScrollTop(layout)),
      frame: WheelGlide.frameOf(context),
    );
  }

  ({bool x, bool y}) _glide(Offset by) {
    final left = _scrollLeft + by.dx;
    final top = _scrollTop + by.dy;
    _setScroll(top: top, left: left, wheel: true);
    return (x: _scrollLeft == left, y: _scrollTop == top);
  }

  /// A trackpad's scrolling going on as the fingers lift, as a list's.
  TrackpadFling? _fling;

  ({bool x, bool y}) _flingBy(Offset by) {
    _clearRevealPulse();
    final left = _scrollLeft + by.dx;
    final top = _scrollTop + by.dy;
    _setScroll(top: top, left: left, fling: true);
    return (x: _scrollLeft == left, y: _scrollTop == top);
  }

  void _revealScrollbars() {
    _scrollbarFade.value = 1;
    _scheduleScrollbarHide();
  }

  void _scheduleScrollbarHide() {
    _scrollbarHideTimer?.cancel();
    _scrollbarHideTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || _pointerInside || _dragMode != _DragMode.none) return;
      _scrollbarFade.animateTo(0);
    });
  }

  void _scheduleGeometry() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _layout == null || _geometry == null) return;
      final render = _paintKey.currentContext?.findRenderObject();
      if (render is! RenderBox || !render.hasSize) return;
      final layout = _layout!;
      final origin = _geometry!.contentRect.topLeft;
      final selection = widget.controller.value.selection;
      final offset = selection.isValid ? selection.extentOffset : 0;
      final length = layout.snapshot.text.length;
      final caretRect = layout.caretRect(
        offset.clamp(0, length),
        affinity: selection.affinity,
      );
      final caret = caretRect;
      if (_scrollToCaret) {
        _scrollToCaret = false;
        final center = _centerCaret;
        _centerCaret = false;
        final revealOffset = widget.controller.revealOffset.clamp(0, length);
        final caret = revealOffset == offset
            ? caretRect
            : layout.caretRect(revealOffset);
        final h = layout.viewportSize.height;
        final w = layout.viewportSize.width;
        final startRect = center && selection.isValid && !selection.isCollapsed
            ? layout.caretRect(selection.start.clamp(0, length))
            : caret;
        final rawV = center
            ? _scrollTop + startRect.top - (h - layout.lineHeight) / 2
            : caret.top < 0
            ? _scrollTop + caret.top
            : caret.bottom > h
            ? _scrollTop + caret.bottom - h
            : _scrollTop;
        final double rawH;
        if (center &&
            selection.isValid &&
            !selection.isCollapsed &&
            startRect.top == caret.top) {
          final left = math.min(startRect.left, caret.left);
          final right =
              math.max(startRect.left, caret.left) +
              EditorCaretPainter.caretWidth;
          rawH = left < 0
              ? _scrollLeft + left
              : right > w
              ? _scrollLeft + math.min(left, right - w)
              : _scrollLeft;
        } else {
          rawH = caret.left < 0
              ? _scrollLeft + caret.left
              : caret.left + EditorCaretPainter.caretWidth > w
              ? _scrollLeft + caret.left + EditorCaretPainter.caretWidth - w
              : _scrollLeft;
        }
        final nextV = rawV.clamp(0.0, _maxScrollTop(layout));
        final nextH = rawH.clamp(0.0, _maxScrollLeft(layout));
        if (nextV != _scrollTop || nextH != _scrollLeft) {
          _setScroll(top: nextV, left: nextH);
          return; // _setScroll schedules the IME geometry again.
        }
      }
      // Selection/reveal still scrolls a read-only or unfocused surface. Only
      // the platform IME geometry requires an attached input connection.
      if (_connection?.attached != true) return;
      _connection!.setEditableSizeAndTransform(
        render.size,
        render.getTransformTo(null),
      );
      _connection!.updateStyle(
        TextInputStyle(
          fontFamily: widget.style.fontFamily,
          fontSize: widget.style.fontSize,
          fontWeight: widget.style.fontWeight,
          textDirection: Directionality.of(context),
          textAlign: TextAlign.start,
        ),
      );
      _connection!.setCaretRect(caret.shift(origin));
      final composing = widget.controller.value.composing;
      var composingRect = caret;
      if (composing.isValid &&
          !composing.isCollapsed &&
          composing.start >= 0 &&
          composing.end <= length) {
        final boxes = layout.selectionRects(
          Range.fromPositions(
            layout.snapshot.positionAtOffset(composing.start),
            layout.snapshot.positionAtOffset(composing.end),
          ),
        );
        composingRect = boxes.isNotEmpty
            ? boxes.reduce((a, b) => a.expandToInclude(b))
            : layout.caretRect(composing.start);
      }
      _connection!.setComposingRect(composingRect.shift(origin));
    });
  }

  // Folding.

  FoldingRules? get _foldingRules =>
      widget.foldingRules ?? widget.controller.languageConfiguration?.folding;

  @override
  void setFoldingRanges(List<FoldRange>? ranges) {
    if (!mounted) return;
    final snapshot = widget.controller.document.snapshot;
    _folding.updateSnapshot(snapshot);
    if (ranges == null && _providedFoldingRanges != null) {
      _folding.clearRegions();
    }
    _providedFoldingRanges = ranges;
    _providedFoldingSnapshot = ranges == null ? null : snapshot;
    if (widget.folding) setState(_recomputeFolding);
  }

  void _syncFolding(DocumentSnapshot snapshot) {
    if (_providedFoldingSnapshot != null &&
        !identical(_providedFoldingSnapshot, snapshot)) {
      _providedFoldingSnapshot = null;
      _providedFoldingRanges = null;
    }
    if (!widget.folding) {
      if (_folding.hasCollapsed && _folding.unfoldAll()) _foldingVersion++;
      return;
    }
    if (_folding.updateSnapshot(
      snapshot,
      shiftRegions: snapshot.lineCount > _syncFoldingLineLimit,
    )) {
      _foldingVersion++;
    }
    final config = (_foldingRules, widget.controller.tabSize);
    final configChanged = config != _foldingConfig;
    if (!_folding.isStale && !configChanged) return;
    _foldingConfig = config;
    if (snapshot.lineCount <= _syncFoldingLineLimit) {
      _foldTimer?.cancel();
      _foldTimer = null;
      _recomputeFolding();
    } else if (configChanged ||
        _foldTimer == null ||
        !identical(_foldTimerSnapshot, snapshot)) {
      _foldTimer?.cancel();
      _foldTimerSnapshot = snapshot;
      // Debounced like Monaco's folding update; regions shift meanwhile.
      _foldTimer = Timer(const Duration(milliseconds: 250), () {
        _foldTimer = null;
        if (mounted) setState(_recomputeFolding);
      });
    }
  }

  void _recomputeFolding() {
    _folding.recompute(
      tabSize: widget.controller.tabSize,
      rules: _foldingRules,
      providedRanges: _providedFoldingRanges,
      selections: widget.controller.selections,
    );
    _foldingVersion++;
  }

  void _revealSelectionsInFolds(List<TextSelection> selections) {
    if (listEquals(selections, _revealedSelections)) return;
    _revealedSelections = selections;
    if (!_folding.hasCollapsed) return;
    final snapshot = widget.controller.document.snapshot;
    final lines = [
      for (final selection in selections)
        if (selection.isValid) ...[
          snapshot.positionAtOffset(selection.baseOffset).lineNumber,
          snapshot.positionAtOffset(selection.extentOffset).lineNumber,
        ],
    ];
    if (_folding.reveal(lines)) _foldingVersion++;
  }

  /// Toggles the fold headed by [lineNumber]. Collapsing moves cursors that
  /// would become hidden to the end of the header line.
  void _toggleFold(int lineNumber) {
    if (!_folding.toggle(lineNumber)) return;
    setState(() => _foldingVersion++);
    _moveCaretsOutOfFolds();
  }

  /// Moves cursors in hidden lines to the end of their fold's header line.
  void _moveCaretsOutOfFolds() {
    final hidden = _folding.hiddenLines;
    if (hidden.isEmpty) return;
    final controller = widget.controller;
    final snapshot = controller.document.snapshot;
    var moved = false;
    final next = <TextSelection>[];
    for (final selection in controller.selections) {
      if (!selection.isValid) {
        next.add(selection);
        continue;
      }
      final base = snapshot.positionAtOffset(selection.baseOffset).lineNumber;
      final extent = snapshot
          .positionAtOffset(selection.extentOffset)
          .lineNumber;
      if (hidden.isHidden(base) || hidden.isHidden(extent)) {
        moved = true;
        final header =
            hidden
                .rangeContaining(hidden.isHidden(extent) ? extent : base)!
                .$1 -
            1;
        final caret = TextSelection.collapsed(
          offset: snapshot.contentEnds[header - 1],
        );
        if (!next.contains(caret)) next.add(caret);
      } else if (!next.contains(selection)) {
        next.add(selection);
      }
    }
    if (moved) controller.setSelections(next);
  }

  // Pointer handling.

  _Part _hitPart(Offset position) {
    final geometry = _geometry;
    final layout = _layout;
    if (geometry == null || layout == null) return _Part.none;
    if (geometry.verticalScrollbarRect.contains(position)) {
      return _Part.verticalScrollbar;
    }
    if (_maxScrollLeft(layout) > 0 &&
        geometry.horizontalScrollbarRect.contains(position)) {
      return _Part.horizontalScrollbar;
    }
    if (geometry.minimapWidth > 0 && geometry.minimapRect.contains(position)) {
      return _Part.minimap;
    }
    if (position.dx < geometry.contentLeft) return _Part.gutter;
    return _Part.content;
  }

  int _registerClick(PointerDownEvent event) {
    final last = _lastClickTime;
    final lastPosition = _lastClickPosition;
    if (last != null &&
        lastPosition != null &&
        event.timeStamp - last <= _multiClickTimeout &&
        event.timeStamp >= last &&
        (event.localPosition - lastPosition).distance <= 6) {
      _clickCount = _clickCount % 3 + 1;
    } else {
      _clickCount = 1;
    }
    _lastClickTime = event.timeStamp;
    _lastClickPosition = event.localPosition;
    return _clickCount;
  }

  ScrollbarSlider _verticalSlider(
    ViewportLayout layout,
    EditorViewGeometry g,
  ) => ScrollbarSlider.compute(
    trackSize: g.verticalScrollbarRect.height,
    visibleSize: layout.viewportSize.height,
    scrollSize: _scrollHeight(layout),
    scrollPosition: _scrollTop,
  );

  ScrollbarSlider _horizontalSlider(
    ViewportLayout layout,
    EditorViewGeometry g,
  ) => ScrollbarSlider.compute(
    trackSize: g.horizontalScrollbarRect.width,
    visibleSize: layout.viewportSize.width,
    scrollSize: math.max(_scrollWidth(layout), layout.viewportSize.width),
    scrollPosition: _scrollLeft,
  );

  MinimapGeometry _minimapGeometry(
    ViewportLayout layout,
    EditorViewGeometry g,
  ) => MinimapGeometry.compute(
    height: g.minimapRect.height,
    lineHeight: layout.lineHeight,
    viewportHeight: layout.viewportSize.height,
    scrollTop: _scrollTop,
    scrollHeight: _scrollHeight(layout),
  );

  void _onPointerDown(PointerDownEvent event) {
    _fling?.stop();
    _stopRevealScroll();
    _clearRevealPulse();
    if (event.kind == PointerDeviceKind.mouse &&
        event.buttons == kSecondaryMouseButton) {
      _onContextMenuDown(event);
      return;
    }
    if (event.kind == PointerDeviceKind.mouse &&
        event.buttons != kPrimaryMouseButton) {
      return; // The middle button does not move the selection.
    }
    if (!_focusNode.hasFocus) {
      _focusFromPointer = true;
      _focusNode.requestFocus();
    }
    final layout = _layout;
    final geometry = _geometry;
    if (layout == null || geometry == null) return;
    final position = event.localPosition;
    _dragPointer = event.pointer;
    _dragPosition = position;
    _dragStart = position;
    _dragMode = _DragMode.none;
    switch (_hitPart(position)) {
      case _Part.verticalScrollbar:
        final slider = _verticalSlider(layout, geometry);
        if (!slider.needed) return;
        final y = position.dy - geometry.verticalScrollbarRect.top;
        if (y < slider.position || y >= slider.position + slider.size) {
          // Clicking the track pages toward the pointer.
          final page = layout.viewportSize.height;
          _scrollBy(0, y < slider.position ? -page : page);
          return;
        }
        _dragStartScroll = _scrollTop;
        setState(() => _dragMode = _DragMode.verticalScrollbar);
        _revealScrollbars();
      case _Part.horizontalScrollbar:
        final slider = _horizontalSlider(layout, geometry);
        if (!slider.needed) return;
        final x = position.dx - geometry.horizontalScrollbarRect.left;
        if (x < slider.position || x >= slider.position + slider.size) {
          final page = layout.viewportSize.width;
          _scrollBy(x < slider.position ? -page : page, 0);
          return;
        }
        _dragStartScroll = _scrollLeft;
        setState(() => _dragMode = _DragMode.horizontalScrollbar);
        _revealScrollbars();
      case _Part.minimap:
        final minimap = _minimapGeometry(layout, geometry);
        final y = position.dy - geometry.minimapRect.top;
        if (y < minimap.sliderTop ||
            y >= minimap.sliderTop + minimap.sliderHeight) {
          // Clicking outside the slider centers that line, then drags.
          _scrollToCaret = false;
          _centerCaret = false;
          _setScroll(
            top: minimap.scrollForClick(
              y,
              layout.lineHeight,
              layout.viewportSize.height,
            ),
          );
        }
        _dragStartScroll = _scrollTop;
        setState(() => _dragMode = _DragMode.minimap);
      case _Part.gutter:
        _onGutterDown(event, layout, geometry);
      case _Part.content:
        _onContentDown(event, layout, geometry);
      case _Part.none:
        break;
    }
  }

  /// `ContextMenuController._onContextMenu`: focuses the editor and, when
  /// the press is outside every selection, moves the caret there first.
  void _onContextMenuDown(PointerDownEvent event) {
    final onContextMenu = widget.onContextMenu;
    final layout = _layout;
    final geometry = _geometry;
    if (onContextMenu == null || layout == null || geometry == null) return;
    final part = _hitPart(event.localPosition);
    if (part != _Part.content && part != _Part.gutter) return;
    if (!_focusNode.hasFocus) {
      _focusFromPointer = true;
      _focusNode.requestFocus();
    }
    if (part == _Part.content) {
      final offset = layout.hitTest(
        event.localPosition - geometry.contentRect.topLeft,
      );
      final controller = widget.controller;
      final inSelection = controller.selections.any(
        (selection) =>
            !selection.isCollapsed &&
            offset >= selection.start &&
            offset <= selection.end,
      );
      if (!inSelection) controller.select(offset, offset);
    }
    onContextMenu(event.position);
  }

  /// The line whose annotation is under [position], if any.
  int? _annotationAt(Offset position) {
    final annotations = widget.lineAnnotations;
    final layout = _layout;
    final geometry = _geometry;
    if (annotations == null || layout == null || geometry == null) {
      return null;
    }
    if (position.dx < geometry.annotationsLeft ||
        position.dx >= geometry.decorationsLeft) {
      return null;
    }
    final line = _lineAtY(layout, position.dy)!;
    return annotations.of(line) == null ? null : line;
  }

  /// The line whose change mark is under [position], if any.
  int? _changeBarAt(Offset position) {
    final layout = _layout;
    final geometry = _geometry;
    if (layout == null || geometry == null) return null;
    final left = geometry.changeBarLeft;
    if (position.dx < left - 2 || position.dx >= left + 6) return null;
    if (position.dx >= geometry.contentLeft) return null;
    final line = _lineAtY(layout, position.dy)!;
    final snapshot = layout.snapshot;
    final start = snapshot.lineStarts[line - 1];
    final end = snapshot.contentEnds[line - 1];
    for (final decoration in _decorations.intersecting(start, end)) {
      if (decoration.changeBar != null &&
          decoration.start <= end &&
          decoration.end >= start) {
        return line;
      }
    }
    return null;
  }

  int? _lineAtY(ViewportLayout layout, double y) {
    final offset = layout.hitTest(Offset(-1e6, y));
    return layout.snapshot.positionAtOffset(offset).lineNumber;
  }

  void _onGutterDown(
    PointerDownEvent event,
    ViewportLayout layout,
    EditorViewGeometry geometry,
  ) {
    final position = event.localPosition;
    final line = _lineAtY(layout, position.dy)!;
    if (widget.lineAnnotations?.onTap case final onTap?
        when _annotationAt(position) != null) {
      _dragPointer = null;
      onTap(line, event.position);
      return;
    }
    if (widget.onChangeBarTap case final onTap?
        when _changeBarAt(position) != null) {
      _dragPointer = null;
      onTap(line, event.position);
      return;
    }
    if (widget.folding &&
        position.dx >= geometry.decorationsLeft &&
        _folding.regionAt(line) >= 0) {
      _toggleFold(line);
      return;
    }
    _registerClick(event);
    final controller = widget.controller;
    final offset = layout.snapshot.lineStarts[line - 1];
    final primary = controller.value.selection;
    if (HardwareKeyboard.instance.isShiftPressed && primary.isValid) {
      _dragAnchor = primary.baseOffset;
      controller.selectLineAt(offset, anchorOffset: _dragAnchor);
    } else {
      _dragAnchor = offset;
      controller.selectLineAt(offset);
    }
    _dragMode = _DragMode.line;
  }

  void _onContentDown(
    PointerDownEvent event,
    ViewportLayout layout,
    EditorViewGeometry geometry,
  ) {
    final local = event.localPosition - geometry.contentRect.topLeft;
    if (layout.zoneAt(local.dy + _scrollTop) != null) {
      _dragPointer = null;
      return;
    }
    if (_folding.hasCollapsed) {
      for (final line in layout.visibleLineNumbers) {
        if (_folding.isCollapsedAt(line) &&
            EditorTextPainter.placeholderRect(
              layout,
              _glyphs!,
              line,
            ).inflate(2).contains(local)) {
          if (_folding.setCollapsed(line, false)) {
            setState(() => _foldingVersion++);
          }
          return;
        }
      }
    }
    if (_injectionTargetAt(event.localPosition) case (final target, _)
        when target.pointerDown(event, modifier: _linkModifier)) {
      _dragPointer = null;
      return;
    }
    final controller = widget.controller;
    final offset = layout.hitTest(local);
    if (widget.onContentPointerDown?.call(offset, event) ?? false) {
      _dragPointer = null;
      return;
    }
    final clicks = _registerClick(event);
    final keyboard = HardwareKeyboard.instance;
    final primary = controller.value.selection;
    if (clicks == 2) {
      _dragWordAnchor = controller.wordRangeAt(offset);
      controller.selectWordAt(offset);
      _dragMode = _DragMode.word;
    } else if (clicks == 3) {
      _dragAnchor = offset;
      controller.selectLineAt(offset);
      _dragMode = _DragMode.line;
    } else if (keyboard.isShiftPressed && primary.isValid) {
      _dragAnchor = primary.baseOffset;
      controller.setSelections([
        TextSelection(baseOffset: _dragAnchor, extentOffset: offset),
      ]);
      _dragMode = _DragMode.text;
    } else if (keyboard.isAltPressed && keyboard.isShiftPressed) {
      _dragAnchor = primary.isValid ? primary.baseOffset : offset;
      controller.columnSelect(_dragAnchor, offset);
      _dragMode = _DragMode.column;
    } else if (keyboard.isAltPressed) {
      controller.addCursor(offset);
    } else {
      _dragAnchor = offset;
      controller.setSelections([TextSelection.collapsed(offset: offset)]);
      _dragMode = _DragMode.text;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_dragPointer != event.pointer) return;
    final layout = _layout;
    final geometry = _geometry;
    if (layout == null || geometry == null) return;
    _dragPosition = event.localPosition;
    switch (_dragMode) {
      case _DragMode.text ||
          _DragMode.word ||
          _DragMode.line ||
          _DragMode.column:
        _extendDragSelection();
        _updateAutoScroll();
      case _DragMode.verticalScrollbar:
        _setScroll(
          top: _verticalSlider(
            layout,
            geometry,
          ).scrollForDrag(_dragStartScroll, _dragPosition.dy - _dragStart.dy),
        );
      case _DragMode.horizontalScrollbar:
        _setScroll(
          left: _horizontalSlider(
            layout,
            geometry,
          ).scrollForDrag(_dragStartScroll, _dragPosition.dx - _dragStart.dx),
        );
      case _DragMode.minimap:
        final perPixel = _minimapGeometry(layout, geometry).pixelsPerScroll;
        if (perPixel > 0) {
          _scrollToCaret = false;
          _centerCaret = false;
          _setScroll(
            top:
                _dragStartScroll +
                (_dragPosition.dy - _dragStart.dy) / perPixel,
          );
        }
      case _DragMode.none:
        break;
    }
  }

  void _extendDragSelection() {
    final layout = _layout;
    final geometry = _geometry;
    if (layout == null || geometry == null) return;
    final controller = widget.controller;
    // Outside the viewport, target the nearest edge; auto-scroll reveals more.
    final content = geometry.contentRect;
    final local = _dragPosition - content.topLeft;
    final point = Offset(
      local.dx,
      local.dy.clamp(0.0, math.max(0.0, content.height - 1)),
    );
    switch (_dragMode) {
      case _DragMode.column:
        controller.columnSelect(_dragAnchor, layout.hitTest(point));
      case _DragMode.text:
        controller.setSelections([
          TextSelection(
            baseOffset: _dragAnchor,
            extentOffset: layout.hitTest(point),
          ),
        ]);
      case _DragMode.word:
        final offset = layout.hitTest(point);
        final word = controller.wordRangeAt(offset);
        controller.setSelections([
          offset < _dragWordAnchor.start
              ? TextSelection(
                  baseOffset: _dragWordAnchor.end,
                  extentOffset: math.min(word.start, offset),
                )
              : TextSelection(
                  baseOffset: _dragWordAnchor.start,
                  extentOffset: math.max(word.end, offset),
                ),
        ]);
      case _DragMode.line:
        controller.selectLineAt(
          layout.hitTest(Offset(-1e6, point.dy)),
          anchorOffset: _dragAnchor,
        );
      default:
        break;
    }
  }

  /// How far the drag pointer is beyond the content edges (0 when inside).
  Offset _dragOvershoot() {
    final geometry = _geometry!;
    final content = geometry.contentRect;
    final p = _dragPosition;
    final dy = p.dy < content.top
        ? p.dy - content.top
        : p.dy > content.bottom
        ? p.dy - content.bottom
        : 0.0;
    var dx = 0.0;
    if (_dragMode != _DragMode.line) {
      dx = p.dx < content.left
          ? p.dx - content.left
          : p.dx > content.right
          ? p.dx - content.right
          : 0.0;
    }
    return Offset(dx, dy);
  }

  /// Timer-driven scrolling while a selection drag is outside the content.
  void _updateAutoScroll() {
    if (_dragOvershoot() == Offset.zero) {
      _autoScrollTimer?.cancel();
      _autoScrollTimer = null;
      return;
    }
    _autoScrollTimer ??= Timer.periodic(const Duration(milliseconds: 30), (_) {
      if (!mounted || _dragMode == _DragMode.none || _layout == null) {
        _autoScrollTimer?.cancel();
        _autoScrollTimer = null;
        return;
      }
      final overshoot = _dragOvershoot();
      if (overshoot == Offset.zero) {
        _autoScrollTimer?.cancel();
        _autoScrollTimer = null;
        return;
      }
      final lineHeight = _layout!.lineHeight;
      double speed(double distance) {
        if (distance == 0) return 0;
        final magnitude = (distance.abs() / 2).clamp(2.0, lineHeight * 4);
        return distance.sign * magnitude;
      }

      _scrollBy(speed(overshoot.dx), speed(overshoot.dy));
      _extendDragSelection();
    });
  }

  void _onPointerUp(PointerEvent event) {
    _focusFromPointer = false;
    if (_dragPointer != event.pointer) return;
    _dragPointer = null;
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    final wasScrollbar =
        _dragMode == _DragMode.verticalScrollbar ||
        _dragMode == _DragMode.horizontalScrollbar ||
        _dragMode == _DragMode.minimap;
    _dragMode = _DragMode.none;
    if (wasScrollbar && mounted) {
      setState(() {});
      _scheduleScrollbarHide();
    }
  }

  /// A wheel's move as the editor takes it: with Shift held, a vertical one
  /// across.
  static Offset _wheelDelta(PointerScrollEvent event) {
    final delta = event.scrollDelta;
    return HardwareKeyboard.instance.isShiftPressed && delta.dx == 0
        ? Offset(delta.dy, 0)
        : delta;
  }

  void _onPointerSignal(PointerSignalEvent event) {
    final layout = _layout;
    if (event is! PointerScrollEvent || layout == null) return;
    if (!widget.alwaysConsumeMouseWheel) {
      // Which way it goes as taken: Shift and the wheel, across.
      final delta = _wheelDelta(event);
      bool moves(double by, double at, double max) =>
          by < 0 ? at > 0 : by > 0 && at < max;
      if (!moves(delta.dx, _scrollLeft, _maxScrollLeft(layout)) &&
          !moves(delta.dy, _scrollTop, _maxScrollTop(layout))) {
        return;
      }
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (resolved) {
      final scroll = resolved as PointerScrollEvent;
      var Offset(:dx, :dy) = _wheelDelta(scroll);
      final keyboard = HardwareKeyboard.instance;
      if (keyboard.isAltPressed) {
        // Monaco fastScrollSensitivity.
        dx *= 5;
        dy *= 5;
      }
      if (scroll.kind == PointerDeviceKind.mouse) {
        _glideBy(dx, dy);
      } else {
        _scrollBy(dx, dy);
      }
    });
  }

  void _onPanZoomStart(PointerPanZoomStartEvent event) {
    (_fling ??= TrackpadFling(
      vsync: this,
      move: _flingBy,
    )).start(context, event);
  }

  void _onPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    // Trackpad scrolling: content follows the fingers pixel for pixel.
    _scrollBy(-event.localPanDelta.dx, -event.localPanDelta.dy);
    _fling?.update(event);
  }

  void _onPanZoomEnd(PointerPanZoomEndEvent event) {
    final layout = _layout;
    if (layout == null) return;
    _fling?.end(
      context,
      at: Offset(_scrollLeft, _scrollTop),
      max: Offset(_maxScrollLeft(layout), _maxScrollTop(layout)),
      viewport: layout.viewportSize,
    );
  }

  void _onHover(PointerHoverEvent event) {
    _updateHover(event.localPosition);
    _hoverInjection(event.localPosition);
    _reportTextHover(event);
  }

  /// Every move, off the text too (a hover card heeds where the pointer
  /// heads); [event] null: the pointer left.
  void _reportTextHover(PointerHoverEvent? event) {
    final onHover = widget.onHover;
    if (onHover == null) return;
    final offset = event == null ? null : textOffsetAt(event.localPosition);
    onHover(offset, event?.position);
  }

  void _updateHover(Offset position) {
    final part = _hitPart(position);
    final layout = _layout;
    final geometry = _geometry;
    var scrollbar = ScrollbarPart.none;
    if (layout != null && geometry != null) {
      if (part == _Part.verticalScrollbar) {
        final slider = _verticalSlider(layout, geometry);
        final y = position.dy - geometry.verticalScrollbarRect.top;
        if (slider.needed &&
            y >= slider.position &&
            y < slider.position + slider.size) {
          scrollbar = ScrollbarPart.vertical;
        }
      } else if (part == _Part.horizontalScrollbar) {
        final slider = _horizontalSlider(layout, geometry);
        final x = position.dx - geometry.horizontalScrollbarRect.left;
        if (slider.needed &&
            x >= slider.position &&
            x < slider.position + slider.size) {
          scrollbar = ScrollbarPart.horizontal;
        }
      }
    }
    final changeBar =
        part == _Part.gutter &&
        widget.onChangeBarTap != null &&
        _changeBarAt(position) != null;
    final annotations = widget.lineAnnotations;
    final annotation = part == _Part.gutter ? _annotationAt(position) : null;
    _hoverAnnotationAt(annotation, position);
    final pressable =
        changeBar || (annotation != null && annotations?.onTap != null);
    if (part != _hover ||
        scrollbar != _hoveredScrollbar ||
        pressable != _hoverChangeBar) {
      setState(() {
        _hover = part;
        _hoveredScrollbar = scrollbar;
        _hoverChangeBar = pressable;
      });
    }
  }

  void _onEnter(PointerEnterEvent event) {
    _pointerInside = true;
    _revealScrollbars();
    _updateHover(event.localPosition);
  }

  void _onExit(PointerExitEvent event) {
    _pointerInside = false;
    _hoverAnnotationAt(null, event.localPosition);
    _hoverInjection(null);
    _reportTextHover(null);
    _scheduleScrollbarHide();
    if (_hover != _Part.none || _hoveredScrollbar != ScrollbarPart.none) {
      setState(() {
        _hover = _Part.none;
        _hoveredScrollbar = ScrollbarPart.none;
      });
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_focusNode.hasFocus) return KeyEventResult.ignored;
    final intercepted = widget.onKeyEvent?.call(event);
    if (intercepted != null && intercepted != KeyEventResult.ignored) {
      return intercepted;
    }
    final suggest = _inlineSuggestKey(event);
    if (suggest != KeyEventResult.ignored) return suggest;
    return handleEditorKeyEvent(
      widget.controller,
      this,
      event,
      resolve: widget.keyResolver,
      onReadOnlyEdit: widget.readOnly ? widget.onReadOnlyEdit : null,
    );
  }

  /// Whether Cmd (macOS) or Ctrl is down: links in injected text.
  static bool get _linkModifier {
    final keyboard = HardwareKeyboard.instance;
    return defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.iOS
        ? keyboard.isMetaPressed
        : keyboard.isControlPressed;
  }

  /// `inlineSuggest.commit` (Tab), `hide` (Escape) and `acceptNextWord`
  /// (Cmd/Ctrl+Right) while ghost text shows.
  KeyEventResult _inlineSuggestKey(KeyEvent event) {
    final suggest = widget.inlineSuggest;
    if (suggest == null || !suggest.isVisible || event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    final key = event.logicalKey;
    final plain =
        !keyboard.isShiftPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed;
    if (key == LogicalKeyboardKey.tab && plain && !widget.readOnly) {
      return suggest.accept() ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.escape && plain) {
      if (event is KeyDownEvent) suggest.dismiss();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight &&
        _linkModifier &&
        !keyboard.isShiftPressed &&
        !keyboard.isAltPressed &&
        !widget.readOnly) {
      return suggest.acceptNextWord()
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  /// Tells the CodeLens controller which lines are in view, after layout.
  void _scheduleViewportReport() {
    final range = visibleLineRange;
    if (range == null || range == _reportedViewport) return;
    _reportedViewport = range;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.codeLens?.viewportChanged(range.first, range.last);
    });
  }

  /// The injected text at surface-local [position] that the pointer can
  /// act on, with its box (surface-local).
  (EditorInjectedTextTarget, Rect)? _injectionTargetAt(Offset position) {
    final layout = _layout;
    final geometry = _geometry;
    if (layout == null ||
        geometry == null ||
        !geometry.contentRect.contains(position)) {
      return null;
    }
    final hit = layout.injectionAt(position - geometry.contentRect.topLeft);
    if (hit?.injection.text.data case final EditorInjectedTextTarget target) {
      return (target, hit!.rect.shift(geometry.contentRect.topLeft));
    }
    return null;
  }

  void _hoverInjection(Offset? position) {
    final hit = position == null ? null : _injectionTargetAt(position);
    final target = hit?.$1;
    final modifier = _linkModifier;
    if (!identical(target, _hoveredTarget)) {
      _hoveredTarget?.hover(null, modifier: modifier);
    }
    _hoveredTarget = target;
    target?.hover(hit!.$2, modifier: modifier);
    final cursor = target?.cursor(modifier: modifier);
    if (cursor != _injectionCursor) setState(() => _injectionCursor = cursor);
  }

  /// The gutter icons of the visible lines' decorations
  /// (`glyphMarginClassName` of a `gutterIconPath`), each line's last on
  /// top.
  List<Widget> _gutterIcons(
    BuildContext context,
    ViewportLayout layout,
    EditorViewGeometry geometry,
  ) {
    final builder = widget.gutterIconBuilder!;
    final snapshot = layout.snapshot;
    final size = Size(geometry.glyphMarginWidth, layout.lineHeight);
    final icons = <Widget>[];
    for (final line in layout.visibleLineNumbers) {
      final start = snapshot.lineStarts[line - 1];
      final end = snapshot.contentEnds[line - 1];
      for (final decoration in _decorations.intersecting(start, end)) {
        final icon = decoration.gutterIcon;
        if (icon == null) continue;
        // A range that ends at a line's start is not on that line.
        if (decoration.end == start && decoration.start < start) continue;
        final top = layout.caretRect(start).top + geometry.contentRect.top;
        icons.add(
          Positioned(
            key: ValueKey((line, icons.length)),
            left: 0,
            top: top,
            width: size.width,
            height: size.height,
            child: IgnorePointer(
              child: ClipRect(child: _sizedGutterIcon(context, icon, builder)),
            ),
          ),
        );
      }
    }
    if (icons.isEmpty) return const [];
    return [
      Positioned.fromRect(
        rect: geometry.gutterRect,
        child: ClipRect(child: Stack(children: icons)),
      ),
    ];
  }

  /// `gutterIconSize`: `auto` (the image's size), `contain`, `cover`, or
  /// a percentage of the cell; centered (`background-position: center`).
  static Widget _sizedGutterIcon(
    BuildContext context,
    EditorGutterIcon icon,
    Widget Function(BuildContext, EditorGutterIcon) builder,
  ) {
    final image = builder(context, icon);
    final size = icon.size?.trim() ?? 'auto';
    if (size.endsWith('%')) {
      final percent = double.tryParse(size.substring(0, size.length - 1));
      if (percent != null) {
        return Center(
          child: FractionallySizedBox(
            widthFactor: percent / 100,
            heightFactor: percent / 100,
            child: FittedBox(child: image),
          ),
        );
      }
    }
    return switch (size) {
      'contain' => FittedBox(child: image),
      'cover' => FittedBox(fit: BoxFit.cover, child: image),
      _ => OverflowBox(
        maxWidth: double.infinity,
        maxHeight: double.infinity,
        child: image,
      ),
    };
  }

  Widget _textSemantics(Widget child, TextDirection direction) {
    final value = widget.controller.value;
    final selection = value.selection;
    final validSelection =
        selection.isValid && selection.end <= value.text.length;
    final semantic = _semanticWindow.value;
    final semanticSelection = semantic.selection;
    final focused = _focusNode.hasFocus;
    return Semantics(
      container: true,
      textField: true,
      multiline: true,
      readOnly: widget.readOnly,
      focused: _focusNode.canRequestFocus ? focused : null,
      textDirection: direction,
      value: semantic.text,
      onFocus: _focusNode.canRequestFocus ? _requestSemanticFocus : null,
      onTap: _focusNode.canRequestFocus ? _requestSemanticFocus : null,
      onSetText: _canEdit ? _setSemanticText : null,
      onSetSelection: focused ? _setSemanticSelection : null,
      onMoveCursorBackwardByCharacter:
          focused && validSelection && selection.extentOffset > 0
          ? (extend) => _moveSemanticCursor(-1, extend)
          : null,
      onMoveCursorForwardByCharacter:
          focused &&
              validSelection &&
              selection.extentOffset < value.text.length
          ? (extend) => _moveSemanticCursor(1, extend)
          : null,
      onCopy: _canCopy
          ? () => _invokeTextAction(CopySelectionTextIntent.copy)
          : null,
      onCut: _canEdit && _canCopy
          ? () => _invokeTextAction(
              const CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
            )
          : null,
      onPaste: _canEdit
          ? () => _invokeTextAction(
              const PasteTextIntent(SelectionChangedCause.keyboard),
            )
          : null,
      // Flutter has no built-in select-all semantics action. Expose a localized
      // custom action, backed by the same public intent as keyboard commands.
      customSemanticsActions: focused && value.text.isNotEmpty
          ? {
              CustomSemanticsAction(
                label:
                    Localizations.of<MaterialLocalizations>(
                      context,
                      MaterialLocalizations,
                    )?.selectAllButtonLabel ??
                    'Select all',
              ): () => _invokeTextAction(
                const SelectAllTextIntent(SelectionChangedCause.keyboard),
              ),
            }
          : null,
      child: _TextSelectionSemantics(
        selection: validSelection && semanticSelection.isValid
            ? semanticSelection
            : null,
        // The editor is one document node, not one node per painted visible row.
        child: ExcludeSemantics(child: child),
      ),
    );
  }

  // Build.

  void _syncDecorations() {
    final source = widget.decorations;
    if (!identical(source, _decorationSource)) {
      final previous = _decorationSource;
      _decorationSource = source;
      if (previous == null || !listEquals(previous, source)) {
        _baseDecorations = source.isEmpty
            ? SortedDecorations.empty
            : SortedDecorations(source);
      }
    }
    final providers = [...widget.decorationProviders, ?widget.inlineSuggest];
    if (providers.isEmpty) {
      _decorations = _baseDecorations;
      return;
    }
    // A new set only when one of the sets changed, so that painters keyed
    // on it repaint only then.
    final sets = [
      if (!_baseDecorations.isEmpty) _baseDecorations,
      for (final provider in providers)
        if (!provider.decorations.isEmpty) provider.decorations,
    ];
    final current = _decorations;
    if (current is CompositeDecorations && listEquals(current.sets, sets)) {
      return;
    }
    _decorations = sets.isEmpty
        ? SortedDecorations.empty
        : (sets.length == 1 ? sets.single : CompositeDecorations(sets));
  }

  /// Whether some decoration changes how lines are laid out.
  bool get _decorationsAffectLayout =>
      _baseDecorations.affectsLayout ||
      (widget.inlineSuggest?.affectsLayout ?? false) ||
      widget.decorationProviders.any((provider) => provider.affectsLayout);

  /// The view zones: the widget's, the CodeLenses' and the ghost text's.
  List<EditorViewZone> _computeZones(double lineHeight) {
    final codeLens = widget.codeLens;
    final inlineSuggest = widget.inlineSuggest;
    if (codeLens == null && inlineSuggest == null) return widget.viewZones;
    return [
      ...widget.viewZones,
      ...?codeLens?.zones(
        style: widget.style,
        lineHeight: lineHeight,
        colors: widget.codeLensColors,
        icon: widget.codeLensIcon,
        tabSize: widget.controller.tabSize,
      ),
      ...?inlineSuggest?.zones(widget.style),
    ];
  }

  EditorGutterGlyphs _ensureGlyphs(
    TextScaler scaler,
    double? devicePixelRatio,
  ) {
    final theme = widget.theme;
    final key = (
      widget.style,
      scaler,
      devicePixelRatio,
      theme.lineNumberForeground,
      theme.activeLineNumberForeground,
      theme.foldPlaceholderForeground,
    );
    final current = _glyphs;
    if (current != null && current.key == key) return current;
    current?.dispose();
    return _glyphs = EditorGutterGlyphs(
      style: widget.style,
      textScaler: scaler,
      devicePixelRatio: devicePixelRatio,
      foreground: theme.lineNumberForeground,
      activeForeground: theme.activeLineNumberForeground,
      placeholderForeground: theme.foldPlaceholderForeground,
    );
  }

  ViewportLayout _ensureLayout(
    DocumentSnapshot snapshot,
    EditorViewGeometry geometry,
    TextDirection direction,
    TextScaler scaler,
    double? devicePixelRatio,
  ) {
    final size = Size(geometry.contentWidth, geometry.size.height);
    final hidden = switch ((_folding.hiddenLines, widget.hiddenLines)) {
      (final folds, null) => folds,
      (final folds, final other?) when other.isEmpty => folds,
      (final folds, final other?) when folds.isEmpty => other,
      (final folds, final other?) => HiddenLineRanges([
        ...folds.ranges,
        ...other.ranges,
      ]),
    };
    final lineHeight = _glyphs!.lineHeight;
    final zones = [
      for (final zone in _zones)
        ViewportZone(zone.afterLineNumber, zone.heightInLines * lineHeight),
    ];
    final wrap =
        widget.wrap &&
        size.width > 0 &&
        snapshot.lineCount <= EditorSurface.maxWrappedLines;
    // Lines are decorated only while some decoration changes their layout.
    final decorations = _decorationsAffectLayout ? _decorations : null;
    final current = _layout;
    if (current != null &&
        identical(_layoutSnapshot, snapshot) &&
        _layoutStyle == widget.style &&
        _layoutSize == size &&
        _layoutDirection == direction &&
        _layoutScaler == scaler &&
        _layoutDevicePixelRatio == devicePixelRatio &&
        _layoutWrap == wrap &&
        identical(_layoutStyledLines, widget.styledLines) &&
        _layoutHidden == hidden &&
        listEquals(_layoutZones, zones) &&
        _layoutTabSize == widget.controller.tabSize &&
        _layoutDecorations == decorations &&
        current.stopRenderingLineAfter == widget.stopRenderingLineAfter) {
      return current;
    }
    final layout = ViewportLayout(
      snapshot: snapshot,
      style: widget.style,
      viewportSize: size,
      wrap: wrap,
      textDirection: direction,
      textScaler: scaler,
      devicePixelRatio: devicePixelRatio,
      styledLines: widget.styledLines,
      tabSize: widget.controller.tabSize,
      stopRenderingLineAfter: widget.stopRenderingLineAfter,
      hiddenLines: hidden,
      zones: zones,
      lineDecorations: decorations == null
          ? null
          : (lineNumber) =>
                ViewportLineDecorations.of(decorations, snapshot, lineNumber),
      previousLayout: current,
      horizontalScrollOffset: _scrollLeft,
      verticalScrollOffset: snapToDevicePixel(_scrollTop, devicePixelRatio),
    );
    current?.dispose();
    _layout = layout;
    _layoutSnapshot = snapshot;
    _layoutStyle = widget.style;
    _layoutSize = size;
    _layoutDirection = direction;
    _layoutScaler = scaler;
    _layoutDevicePixelRatio = devicePixelRatio;
    _layoutWrap = wrap;
    _layoutStyledLines = widget.styledLines;
    _layoutHidden = hidden;
    _layoutZones = zones;
    _layoutTabSize = widget.controller.tabSize;
    _layoutDecorations = decorations;
    return layout;
  }

  /// The zones on screen: their contents over the text area, or their
  /// margins over the gutter.
  List<Widget> _zoneWidgets(
    ViewportLayout layout,
    EditorViewGeometry geometry, {
    required bool content,
    required double scrollTop,
    EditorGutterGlyphs? glyphs,
  }) {
    final area = content ? geometry.contentRect : geometry.gutterRect;
    if (area.isEmpty) return const [];
    final left = content ? -_scrollLeft : 0.0;
    final width = content
        ? math.max(_scrollWidth(layout), area.width)
        : area.width;
    final children = <Widget>[];
    for (final (index, zone) in _zones.indexed) {
      var child = content ? zone.content : zone.margin;
      if (!content && glyphs != null && geometry.lineNumbersWidth > 0) {
        if (zone.firstLineNumber case final first?) {
          child = CustomPaint(
            foregroundPainter: _ZoneLineNumbersPainter(
              first: first,
              glyphs: glyphs,
              right: geometry.annotationsLeft,
              lineHeight: layout.lineHeight,
            ),
            child: child ?? const SizedBox.expand(),
          );
        }
      }
      if (child == null || index >= layout.zones.length) continue;
      final top = snapToDevicePixel(
        layout.zoneTop(index) - scrollTop,
        layout.devicePixelRatio,
      );
      final height = layout.zones[index].height;
      if (height <= 0 || top >= area.height || top + height <= 0) continue;
      children.add(
        Positioned(
          left: left,
          top: top,
          width: width,
          height: height,
          child: zone.interactive ? child : IgnorePointer(child: child),
        ),
      );
    }
    if (children.isEmpty) return const [];
    return [
      Positioned.fromRect(
        rect: area,
        child: ClipRect(
          child: Stack(clipBehavior: Clip.none, children: children),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tickers = TickerMode.valuesOf(context).enabled;
    if (tickers != _tickersEnabled) {
      _tickersEnabled = tickers;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _restartBlink();
      });
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        assert(
          constraints.hasBoundedWidth && constraints.hasBoundedHeight,
          'EditorSurface needs bounded width and height',
        );
        final size = constraints.biggest;
        final direction = Directionality.of(context);
        final scaler = MediaQuery.textScalerOf(context);
        final pixelRatio = _snapPixelRatio(context);
        final controller = widget.controller;
        final snapshot = controller.document.snapshot;
        final selections = controller.selections;
        final value = controller.value;
        final theme = widget.theme;
        _syncDecorations();
        _syncFolding(snapshot);
        _revealSelectionsInFolds(selections);
        final glyphs = _ensureGlyphs(scaler, pixelRatio);
        final lineNumbers =
            controller.lineNumbersStyle ??
            (widget.lineNumbers
                ? EditorLineNumbersStyle.on
                : EditorLineNumbersStyle.off);
        final geometry = EditorViewGeometry.compute(
          size: size,
          lineHeight: glyphs.lineHeight,
          digitWidth: glyphs.digitWidth,
          lineCount: snapshot.lineCount,
          glyphMargin: widget.glyphMargin,
          lineNumbers: lineNumbers != EditorLineNumbersStyle.off,
          folding: widget.folding,
          minimapWidth: widget.showMinimap ? widget.minimapWidth : 0,
          annotationsWidth: widget.lineAnnotations?.width ?? 0,
          verticalScrollbar: widget.verticalScrollbar,
          horizontalScrollbar: widget.horizontalScrollbar,
          minLineNumberChars: widget.lineNumbersMinChars,
          glyphMarginWidth: widget.glyphMarginWidth,
          lineDecorationsWidth: widget.lineDecorationsWidth,
        );
        _geometry = geometry;
        _zones = _computeZones(glyphs.lineHeight);
        final layout = _ensureLayout(
          snapshot,
          geometry,
          direction,
          scaler,
          pixelRatio,
        );
        _laidOut = controller;
        if (widget.codeLens != null) _scheduleViewportReport();
        final maxTop = _maxScrollTop(layout);
        final maxLeft = _maxScrollLeft(layout);
        if (_pendingView case final view?) {
          _pendingView = null;
          _scrollTop = (layout.lineTop(view.firstLine) + view.firstLineOffset)
              .clamp(0.0, maxTop);
          _scrollLeft = view.scrollLeft.clamp(0.0, maxLeft);
        }
        if (_scrollToBottom) {
          _scrollToBottom = false;
          _scrollToCaret = false;
          _centerCaret = false;
          final nextTop = _bottomScrollTop(layout);
          if (nextTop != _scrollTop) {
            _scrollTop = nextTop;
            if (!_followingScroll) {
              widget.scrollPosition?.value = Offset(_scrollLeft, _scrollTop);
            }
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) widget.onViewChanged?.call();
            });
          }
        }
        if (_scrollTop > maxTop || _scrollLeft > maxLeft) {
          _scrollTop = math.min(_scrollTop, maxTop);
          _scrollLeft = math.min(_scrollLeft, maxLeft);
        }
        final paintScrollTop = _paintScrollTop(_scrollTop);
        layout.setScrollOffset(
          horizontal: _scrollLeft,
          vertical: paintScrollTop,
        );

        final primary = value.selection;
        final pairs =
            widget.brackets ??
            controller.languageConfiguration?.brackets ??
            defaultBracketPairs;
        final bracketKey = (
          snapshot,
          primary.isValid ? primary.extentOffset : -1,
          pairs,
          widget.matchBrackets,
        );
        if (bracketKey != _bracketKey) {
          _bracketKey = bracketKey;
          _bracketMatch = widget.matchBrackets && primary.isValid
              ? matchBracket(snapshot, primary.extentOffset, pairs: pairs)
              : null;
        }
        final activeLines = <int>{
          for (final selection in selections)
            if (selection.isValid)
              snapshot
                  .positionAtOffset(
                    selection.extentOffset.clamp(0, snapshot.text.length),
                  )
                  .lineNumber,
        };
        final focused = _focusNode.hasFocus;
        final contentRect = geometry.contentRect;
        final scrollHeight = _scrollHeight(layout);

        if (_scrollToCaret || _connection?.attached == true) {
          _scheduleGeometry();
        }

        final layers = Stack(
          children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: EditorOverlayPainter(
                    layout: layout,
                    contentRect: contentRect,
                    scrollTop: paintScrollTop,
                    scrollLeft: _scrollLeft,
                    theme: theme,
                    selections: selections,
                    focused: focused,
                    selectionColor: widget.selectionColor,
                    decorations: _decorations,
                    bracketMatch: _bracketMatch,
                    folding: _folding,
                    foldingVersion: _foldingVersion,
                    indentGuides: widget.indentGuides,
                    guideCache: _guideCache,
                    tabSize: controller.tabSize,
                    occurrences: widget.selectionHighlight,
                    suppressCurrentLine: _pulseFirstLine != null,
                  ),
                ),
              ),
            ),
            if (_pulseFirstLine != null &&
                _pulseLastLine != null &&
                _revealPulse != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: EditorRevealPulsePainter(
                        layout: layout,
                        contentRect: contentRect,
                        scrollTop: paintScrollTop,
                        firstLine: _pulseFirstLine!,
                        lastLine: _pulseLastLine!,
                        color: theme.rangeHighlightBackground,
                        progress: _revealPulse!,
                      ),
                    ),
                  ),
                ),
              ),
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: EditorTextPainter(
                    layout: layout,
                    contentRect: contentRect,
                    scrollTop: paintScrollTop,
                    scrollLeft: _scrollLeft,
                    theme: theme,
                    folding: _folding,
                    foldingVersion: _foldingVersion,
                    glyphs: glyphs,
                    renderWhitespace: widget.renderWhitespace,
                    decorations: _decorations,
                  ),
                ),
              ),
            ),
            if (_zones.isNotEmpty)
              ..._zoneWidgets(
                layout,
                geometry,
                content: true,
                scrollTop: paintScrollTop,
              ),
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: EditorCaretPainter(
                      layout: layout,
                      contentRect: contentRect,
                      scrollTop: paintScrollTop,
                      scrollLeft: _scrollLeft,
                      selections: selections,
                      affinity: primary.affinity,
                      composing: value.composing,
                      focused: focused,
                      caretColor: widget.caretColor,
                      visible: _caretVisible,
                      style: widget.controller.caretStyle,
                    ),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: EditorGutterPainter(
                    layout: layout,
                    geometry: geometry,
                    scrollTop: paintScrollTop,
                    background: widget.backgroundColor,
                    theme: theme,
                    glyphs: glyphs,
                    lineNumbers: lineNumbers,
                    lineNumberOf: widget.lineNumberOf,
                    activeLines: activeLines,
                    cursorLine: primary.isValid
                        ? snapshot
                              .positionAtOffset(
                                primary.extentOffset.clamp(
                                  0,
                                  snapshot.text.length,
                                ),
                              )
                              .lineNumber
                        : 0,
                    folding: _folding,
                    foldingVersion: _foldingVersion,
                    showFoldingControls: _hover == _Part.gutter,
                    foldingEnabled: widget.folding,
                    decorations: _decorations,
                    annotations: widget.lineAnnotations,
                  ),
                ),
              ),
            ),
            if (_zones.isNotEmpty)
              ..._zoneWidgets(
                layout,
                geometry,
                content: false,
                scrollTop: paintScrollTop,
                glyphs: glyphs,
              ),
            if (widget.gutterIconBuilder != null &&
                widget.glyphMargin &&
                !_decorations.isEmpty)
              ..._gutterIcons(context, layout, geometry),
            if (geometry.minimapWidth > 0)
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: EditorMinimapPainter(
                        cache: _minimapCache,
                        layout: layout,
                        rect: geometry.minimapRect,
                        geometry: _minimapGeometry(layout, geometry),
                        styledLines: widget.styledLines,
                        foreground:
                            widget.style.color ?? const Color(0xffcccccc),
                        background: widget.backgroundColor,
                        theme: theme,
                        tabSize: controller.tabSize,
                        selections: selections,
                        decorations: _decorations,
                        showSlider: _hover == _Part.minimap,
                        sliderActive: _dragMode == _DragMode.minimap,
                      ),
                    ),
                  ),
                ),
              ),
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: EditorScrollbarPainter(
                    layout: layout,
                    theme: theme,
                    contentRect: contentRect,
                    verticalTrack: geometry.verticalScrollbarRect,
                    horizontalTrack: geometry.horizontalScrollbarRect,
                    vertical: _verticalSlider(layout, geometry),
                    horizontal: _horizontalSlider(layout, geometry),
                    scrollTop: _scrollTop,
                    scrollLeft: _scrollLeft,
                    scrollHeight: scrollHeight,
                    decorations: _decorations,
                    overviewCache: _overviewCache,
                    cursorLines: activeLines.toList(),
                    hovered: _hoveredScrollbar,
                    dragging: switch (_dragMode) {
                      _DragMode.verticalScrollbar => ScrollbarPart.vertical,
                      _DragMode.horizontalScrollbar => ScrollbarPart.horizontal,
                      _ => ScrollbarPart.none,
                    },
                    fade: _scrollbarFade,
                  ),
                ),
              ),
            ),
          ],
        );
        final textCursor =
            _hover == _Part.content ||
            _dragMode == _DragMode.text ||
            _dragMode == _DragMode.word;
        final paintedSurface = MouseRegion(
          cursor: textCursor
              ? (_hover == _Part.content
                        ? _injectionCursor ?? widget.contentCursor
                        : null) ??
                    SystemMouseCursors.text
              : _hoverChangeBar && _dragMode == _DragMode.none
              ? SystemMouseCursors.click
              : MouseCursor.defer,
          onEnter: _onEnter,
          onExit: _onExit,
          onHover: _onHover,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _onPointerDown,
            onPointerMove: _onPointerMove,
            onPointerUp: _onPointerUp,
            onPointerCancel: _onPointerUp,
            onPointerSignal: _onPointerSignal,
            onPointerPanZoomStart: _onPanZoomStart,
            onPointerPanZoomUpdate: _onPanZoomUpdate,
            onPointerPanZoomEnd: _onPanZoomEnd,
            // What the editor paints as it is typed in (its gutter, the
            // current line) is painted again alone, not with the window
            // around it.
            child: RepaintBoundary(
              child: ColoredBox(
                key: _paintKey,
                color: widget.backgroundColor,
                child: SizedBox.fromSize(size: size, child: layers),
              ),
            ),
          ),
        );
        return Actions(
          actions: <Type, Action<Intent>>{
            CopySelectionTextIntent: _EditorTextAction<CopySelectionTextIntent>(
              // Monaco copies/cuts the whole line for an empty selection.
              enabled: (intent) =>
                  _canCopyOrLine && (!intent.collapseSelection || _canEdit),
              onInvoke: _copyOrCut,
            ),
            PasteTextIntent: _EditorTextAction<PasteTextIntent>(
              enabled: (_) => _canEdit,
              onInvoke: _paste,
            ),
            SelectAllTextIntent: _EditorTextAction<SelectAllTextIntent>(
              enabled: (_) =>
                  mounted &&
                  _focusNode.hasFocus &&
                  widget.controller.value.text.isNotEmpty,
              onInvoke: (_) {
                widget.controller.selectAll();
                return null;
              },
            ),
          },
          child: Focus(
            focusNode: _focusNode,
            includeSemantics: false,
            onKeyEvent: _onKey,
            child: _textSemantics(paintedSurface, direction),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _keepViewState(widget);
    widget.scrollPosition?.removeListener(_followScrollPosition);
    widget.controller.removeListener(_onControllerChange);
    for (final listenable in _listened(widget)) {
      listenable.removeListener(_onDecorationsChange);
    }
    _focusNode.removeListener(_onFocusChange);
    _detach();
    if (_ownsFocusNode) _focusNode.dispose();
    _blinkTimer?.cancel();
    _foldTimer?.cancel();
    _autoScrollTimer?.cancel();
    _scrollbarHideTimer?.cancel();
    _wheel?.dispose();
    _fling?.dispose();
    _revealScroll?.dispose();
    _revealPulse?.dispose();
    _scrollbarFade.dispose();
    _caretVisible.dispose();
    _minimapCache.dispose();
    _overviewCache.dispose();
    _glyphs?.dispose();
    _layout?.dispose();
    super.dispose();
  }
}

/// [EditorViewZone.firstLineNumber] on: a number by each of a zone's
/// lines, as the gutter paints its lines'.
class _ZoneLineNumbersPainter extends CustomPainter {
  _ZoneLineNumbersPainter({
    required this.first,
    required this.glyphs,
    required this.right,
    required this.lineHeight,
  });

  final int first;
  final EditorGutterGlyphs glyphs;
  final double right;
  final double lineHeight;

  @override
  void paint(Canvas canvas, Size size) {
    if (lineHeight <= 0) return;
    final lines = (size.height / lineHeight).round();
    for (var i = 0; i < lines; i++) {
      glyphs.paintNumber(
        canvas,
        first + i,
        right,
        i * lineHeight + (lineHeight - glyphs.lineHeight) / 2,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ZoneLineNumbersPainter old) =>
      old.first != first ||
      old.glyphs != glyphs ||
      old.right != right ||
      old.lineHeight != lineHeight;
}

class _EditorTextAction<T extends Intent> extends Action<T> {
  _EditorTextAction({required this.enabled, required this.onInvoke});

  final bool Function(T) enabled;
  final Object? Function(T) onInvoke;

  @override
  bool isEnabled(T intent) => enabled(intent);

  @override
  Object? invoke(T intent) => isEnabled(intent) ? onInvoke(intent) : null;
}

/// [Semantics] exposes editing callbacks, but only the public rendering API
/// exposes selection base/extent. Merge this annotation into its document node.
class _TextSelectionSemantics extends SingleChildRenderObjectWidget {
  const _TextSelectionSemantics({
    required this.selection,
    required super.child,
  });

  final TextSelection? selection;

  @override
  _RenderTextSelectionSemantics createRenderObject(BuildContext context) =>
      _RenderTextSelectionSemantics(selection);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTextSelectionSemantics renderObject,
  ) {
    renderObject.selection = selection;
  }
}

class _RenderTextSelectionSemantics extends RenderProxyBox {
  _RenderTextSelectionSemantics(this._selection);

  TextSelection? _selection;

  set selection(TextSelection? value) {
    if (_selection == value) return;
    _selection = value;
    markNeedsSemanticsUpdate();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    if (_selection != null) config.textSelection = _selection;
  }
}
