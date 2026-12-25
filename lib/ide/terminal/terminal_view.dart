/*---------------------------------------------------------------------------------------------
 *  Copyright (c) Microsoft Corporation. All rights reserved.
 *  Licensed under the MIT License. See License.txt in the project root for license information.
 *--------------------------------------------------------------------------------------------*/

// A terminal's screen in the panel, as VS Code attaches an instance's xterm
// to its view: the renderer, with the instance's keyboard, mouse and
// selection wired to it, a text input connection for input methods (as
// the editor's), the multi-line paste warning, the context menu, the
// find widget, links, and the shell integration's command marks.
//
// Adapted from VS Code 6a598d4a13031703d483d103c1d934a36ad27971:
// src/vs/workbench/contrib/terminal/browser/terminalInstance.ts (the custom
// key event handler and `terminal.integrated.commandsToSkipShell`),
// terminalMenus.ts (`MenuId.TerminalInstanceContext`),
// src/vs/workbench/contrib/terminalContrib/links/browser/terminalLink.ts
// (when a link is underlined and opens),
// src/vs/workbench/contrib/terminal/browser/xterm/decorationAddon.ts (the
// command marks in the gutter, their hover and actions),
// src/vs/workbench/contrib/terminalContrib/find/browser/
// terminal.find.contribution.ts (the find keybindings),
// src/vs/workbench/contrib/codeEditor/browser/find/simpleFindWidget.css
// (where the find widget sits) and
// src/vs/workbench/contrib/modernUI/browser/media/padding.css (the 8px
// above and below); xterm.js' CoreBrowserTerminal (focus reports) and
// CompositionHelper (composition, here in the text input connection).
//
// Deviations: with [TerminalView.shouldSkipShell] the IDE's keybindings run
// the terminal's commands (copy, paste, select all, find…) as VS Code's do;
// without it (a terminal on its own) the terminal's keyboard and this view
// run VS Code's default keys for them. Escape in the find widget hides it
// on key down (upstream SimpleFindWidget: on key up).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../chat/composer/composer_files.dart';
import '../../chat/composer/file_drop.dart';
import '../../keybindings/keybinding_service.dart';
import '../../l10n/l10n.dart';
import '../../theme/code_font.dart';
import '../ide_commands.dart';
import '../ide_dialog.dart';
import '../ide_find_widget.dart';
import '../ide_hover.dart';
import '../ide_menu.dart';
import 'links/terminal_links.dart';
import 'shell_integration/decoration_addon.dart';
import 'shell_integration/decoration_styles.dart';
import 'shell_integration/shell_integration.dart';
import 'terminal_clipboard.dart';
import 'terminal_colors.dart';
import 'terminal_file_drop.dart';
import 'terminal_find.dart';
import 'terminal_instance.dart';
import 'terminal_keyboard.dart';
import 'terminal_render_theme.dart';
import 'terminal_renderer.dart';
import 'terminal_widget.dart';

import 'package:bao_xterm/common/data/escape_sequences.dart';
import 'package:bao_xterm/common/lifecycle.dart';
import 'package:bao_xterm/typings/xterm.dart' show IBufferRange;

/// A terminal's screen, and the keyboard's way into it
/// ([TerminalInstance.focusNode]).
class TerminalView extends StatefulWidget {
  const TerminalView(
    this.instance, {
    super.key,
    this.skipShell = const [],
    this.shouldSkipShell,
    this.resolveKey,
    this.onRefresh,
    this.onKill,
    this.onOpenLink,
    this.mirror = false,
    this.onActivate,
    this.background,
  });

  final TerminalInstance instance;

  /// Its background here, over its colors' ([TerminalWidget.background]):
  /// the place's surface, where it is not the panel's.
  final Color? background;

  /// A second view of a terminal shown in another (as tmux shows a window
  /// in two clients): it draws the screen at the size the other gave it,
  /// scrolls and selects with it, but has neither its keyboard nor a say
  /// in its size. A press on it calls [onActivate], for the place to make
  /// it the terminal's view, focused, its size the process's.
  final bool mirror;
  final VoidCallback? onActivate;

  /// Keys the workbench keeps while the terminal has focus: the
  /// keybindings of VS Code's `terminal.integrated.commandsToSkipShell`.
  final List<ShortcutActivator> skipShell;

  /// Whether the workbench takes a key down rather than the shell (VS
  /// Code's custom key event handler: the key resolves to a command of
  /// `terminal.integrated.commandsToSkipShell`, or starts a chord). Given,
  /// the terminal's keyboard leaves its own keybindings (copy, paste,
  /// select all, the editing keys' sequences) to the workbench's commands.
  final bool Function(KeyEvent event)? shouldSkipShell;

  /// The workbench's command for a key in the find widget, in its context
  /// (`terminalFindInputFocused`…); see [IdeFindWidget.resolveKey]. Given,
  /// the widget runs [terminalFindCommandIds] for their keys and shows
  /// their keybindings.
  final String? Function(KeyEvent event)? resolveKey;

  /// Refresh the terminal's output, from the context menu.
  final VoidCallback? onRefresh;

  /// Kill Terminal, from the context menu.
  final VoidCallback? onKill;

  /// Opens a link ⌘-clicked (Ctrl-clicked off macOS).
  final ValueChanged<TerminalLink>? onOpenLink;

  /// `.xterm { padding-left: 20px }`, and Modern UI's 8px above and below;
  /// the scrollbar is at the right edge.
  static const padding = EdgeInsets.fromLTRB(20, 8, 0, 8);

  @override
  State<TerminalView> createState() => _TerminalViewState();
}

class _TerminalViewState extends State<TerminalView>
    with TextInputClient
    implements FileDropDelegate {
  final _render = TerminalRenderController();
  final _subscriptions = DisposableStore();
  final _findText = TextEditingController();
  final _findFocus = FocusNode(debugLabel: 'terminal find');
  TextInputConnection? _input;
  TextEditingValue _value = TextEditingValue.empty;

  // How much of the input's text has gone to the process, and the text
  // the input had when it was last emptied, until it reports it emptied.
  int _taken = 0;
  String? _emptied;
  MouseCursor _cursor = SystemMouseCursors.text;

  // The key being handled, for the skip-shell check.
  KeyEvent? _key;

  // Bumped when the command marks move or change.
  final _gutter = ValueNotifier(0);
  ShellIntegration? _integration;
  final _integrationSubscriptions = DisposableStore();
  double? _terminalFontSize;

  // The link under the pointer, where the pointer is on the grid, the
  // latest look-up, and the link a press began on.
  TerminalLink? _link;
  Offset? _hover;
  int _lookUp = 0;
  TerminalLink? _linkPressed;

  // Whether this view has the terminal's keyboard and focus (not a
  // mirror), and whether it is to focus it once it does (pressed).
  bool _owning = false;
  bool _focusOnOwning = false;
  bool _exited = false;
  bool _fileDragOver = false;

  IBufferRange? _linkRange() => _link?.range;

  TerminalInstance get _instance => widget.instance;

  @override
  void initState() {
    super.initState();
    _attach();
    _render.addListener(_renderChanged);
    _render.scrollPixelOffsetListenable.addListener(_scrollPixelOffsetChanged);
    HardwareKeyboard.instance.addHandler(_modifiersChanged);
    _findText.addListener(_findTextChanged);
    _findFocus.addListener(_findFocusChanged);
    CodeFont.terminalSize.addListener(_syncTerminalFontSize);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTerminalFontSize();
  }

  void _syncTerminalFontSize() {
    final size = vscodeTerminalFontSize(
      MediaQuery.textScalerOf(context),
      SystemTextScale.maybeOf(context),
    );
    if (size == _terminalFontSize) return;
    _terminalFontSize = size;
    _instance.xterm.options.fontSize = size;
  }

  @override
  void didUpdateWidget(TerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.instance != widget.instance) {
      _detach(oldWidget.instance);
      _terminalFontSize = null;
      _attach();
      _syncTerminalFontSize();
    } else if (oldWidget.mirror != widget.mirror) {
      _detach(_instance);
      _attach();
      if (!widget.mirror) _owned();
    } else if (_owning) {
      _instance.keyboard.runsKeybindings = widget.shouldSkipShell == null;
    }
  }

  /// Made the terminal's view from a mirror: the process hears of the size
  /// it has here (told only as it changes otherwise), and the keyboard
  /// comes here if it was pressed.
  void _owned() {
    final focus = _focusOnOwning;
    _focusOnOwning = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.mirror) return;
      if (_render.fit case final fit?) _instance.resize(fit.cols, fit.rows);
      if (focus) _instance.focus();
    });
  }

  void _attach() {
    final instance = _instance;
    final selection = instance.selection;
    _subscriptions.add(
      selection.onRequestRedraw(
        (e) => _render.setSelection(
          e.start,
          e.end,
          columnSelectMode: e.columnSelectMode,
        ),
      ),
    );
    _subscriptions.add(
      selection.onRequestScrollLines(
        (e) => instance.terminal.scrollLines(e.amount, e.suppressScrollEvent),
      ),
    );
    _subscriptions.add(
      instance.terminal.mouseStateService.onProtocolChange(
        (_) => _cursorChanged(),
      ),
    );
    _subscriptions.add(
      instance.terminal.onScroll((_) {
        _gutterChanged();
        unawaited(_lookUpLink(_hover));
      }),
    );
    _subscriptions.add(instance.terminal.onResize((_) => _gutterChanged()));
    _subscriptions.add(
      instance.terminal.buffers.onBufferActivate((_) => _gutterChanged()),
    );
    _exited = instance.exited;
    instance.addListener(_instanceChanged);
    _attachShellIntegration();
    _subscriptions.add(
      instance.find.onDidChange((_) {
        if (mounted) setState(() {});
      }),
    );
    _render.setSelection(
      selection.selectionStart,
      selection.selectionEnd,
      columnSelectMode: selection.isColumnSelectMode,
    );
    selection.scrollPixelOffset = _render.scrollPixelOffset;
    if (widget.mirror) return;
    _owning = true;
    selection.currentLinkRange = _linkRange;
    _subscriptions.add(instance.find.onDidReveal((_) => _focusFind()));
    _findText.text = instance.find.inputValue;
    instance.keyboard
      ..customKeyEventHandler = _allowKey
      ..runsKeybindings = widget.shouldSkipShell == null;
    instance.clipboard.confirmPaste = _confirmPaste;
    instance.focusNode.addListener(_focusChanged);
    if (instance.focusNode.hasFocus) _focusChanged();
  }

  void _detach(TerminalInstance instance) {
    _subscriptions.clear();
    instance.removeListener(_instanceChanged);
    _integrationSubscriptions.clear();
    _integration = null;
    _lookUp++;
    _link = null;
    _hover = null;
    _lastLinkCell = null;
    instance.selection.scrollPixelOffset = 0;
    _fileDragOver = false;
    if (!_owning) return;
    _owning = false;
    instance.focusNode.removeListener(_focusChanged);
    // What is the terminal's view's, unless another view of it has it now.
    if (instance.selection.currentLinkRange == _linkRange) {
      instance.selection.currentLinkRange = null;
    }
    if (instance.clipboard.confirmPaste == _confirmPaste) {
      instance.clipboard.confirmPaste = null;
    }
    if (instance.keyboard.customKeyEventHandler == _allowKey) {
      instance.find.focused = false;
      instance.keyboard
        ..customKeyEventHandler = null
        ..runsKeybindings = true;
      _closeInput(instance);
    } else {
      _input?.close();
      _input = null;
      _render.composition = null;
    }
  }

  @override
  void dispose() {
    CodeFont.terminalSize.removeListener(_syncTerminalFontSize);
    HardwareKeyboard.instance.removeHandler(_modifiersChanged);
    _detach(_instance);
    _subscriptions.dispose();
    _integrationSubscriptions.dispose();
    _gutter.dispose();
    _render.scrollPixelOffsetListenable.removeListener(
      _scrollPixelOffsetChanged,
    );
    _render.removeListener(_renderChanged);
    _render.dispose();
    _findText.dispose();
    _findFocus.dispose();
    super.dispose();
  }

  (int, int)? _lastLinkCell;

  void _scrollPixelOffsetChanged() {
    _instance.selection.scrollPixelOffset = _render.scrollPixelOffset;
    final hover = _hover;
    if (hover == null) return;
    final coords = _render.getMouseReportCoords(hover);
    final cell = coords == null
        ? null
        : (coords.col, coords.row + _instance.terminal.buffer.ydisp);
    if (cell != _lastLinkCell) {
      unawaited(_lookUpLink(hover));
    }
  }

  void _renderChanged() {
    if (_owning && _render.hasValidSize) {
      _instance.mouse.cellSize = _render.cellSize;
    }
    _updateInputGeometry();
    _gutterChanged();
  }

  // --- Keyboard ---------------------------------------------------------

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    _key = event;
    try {
      final result = _instance.keyboard.handleKeyEvent(event);
      if (result.scrollLines != 0) {
        _instance.terminal.scrollLines(result.scrollLines);
      }
      return result.keyEventResult;
    } finally {
      _key = null;
    }
  }

  /// VS Code's custom key event handler: the workbench's keys and find's
  /// skip the shell.
  bool _allowKey(TerminalKeyboardEvent event) {
    final key = _key;
    if (key == null || key is KeyUpEvent) return true;
    if (widget.shouldSkipShell?.call(key) ?? false) return false;
    final keyboard = HardwareKeyboard.instance;
    return ![
      ...widget.skipShell,
      ..._findKeys.keys,
    ].any((a) => a.accepts(key, keyboard));
  }

  bool _modifiersChanged(KeyEvent event) {
    _showLink();
    return false;
  }

  // --- Focus and input methods -----------------------------------------

  void _focusChanged() {
    final instance = _instance;
    final focused = instance.focusNode.hasFocus;
    // Focus reports (DECSET 1004), as xterm.js' focus and blur.
    if (instance.terminal.coreService.decPrivateModes.sendFocus &&
        !instance.exited) {
      instance.terminal.coreService.triggerDataEvent(
        '${C0.esc}[${focused ? 'I' : 'O'}',
      );
    }
    if (focused) {
      instance.showCursor();
      _openInput();
    } else {
      _closeInput(instance);
    }
  }

  void _openInput() {
    if (_input?.attached != true) {
      _input = TextInput.attach(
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
          enableIMEPersonalizedLearning: false,
        ),
      );
    }
    _value = TextEditingValue.empty;
    _taken = 0;
    _emptied = null;
    _input!.setEditingState(_value);
    _input!.show();
    _instance.keyboard.textInputAttached = true;
    _updateInputGeometry();
  }

  void _closeInput(TerminalInstance instance) {
    _input?.close();
    _input = null;
    instance.keyboard
      ..textInputAttached = false
      ..isComposing = false;
    _render.composition = null;
  }

  void _updateInputGeometry() {
    final input = _input;
    final box = _render.renderBox;
    final cursor = _render.cursorRect;
    if (input == null || !input.attached || box == null || !box.attached) {
      return;
    }
    input.setEditableSizeAndTransform(box.size, box.getTransformTo(null));
    if (cursor != null) {
      input.setCaretRect(cursor);
      input.setComposingRect(cursor);
    }
  }

  @override
  TextEditingValue get currentTextEditingValue => _value;

  @override
  AutofillScope? get currentAutofillScope => null;

  /// How long the input's text grows before the terminal empties it.
  static const _inputLimit = 4096;

  @override
  void updateEditingValue(TextEditingValue value) {
    if (_input?.attached != true) return;
    final keyboard = _instance.keyboard;
    final text = value.text;
    final composing = value.composing;
    final emptied = _emptied;
    if (emptied != null && !text.startsWith(emptied)) {
      _emptied = null;
      _taken = 0;
    }
    // What the input method committed goes to the process: the text before
    // what it composes (Korean commits a syllable and composes on), or all.
    final committed = composing.isValid
        ? composing.start.clamp(0, text.length)
        : text.length;
    if (committed > _taken) {
      keyboard.handleTextInput(text.substring(_taken, committed));
    }
    _taken = committed;
    _value = value;
    // Composing: shown over the cursor until the input method commits.
    // Windows reports a composition as it begins, its range still empty.
    final composition = composing.isValid && !composing.isCollapsed
        ? composing.textInside(text)
        : null;
    keyboard.isComposing = composition != null;
    _render.composition = composition;
    if (composition != null) {
      _updateInputGeometry();
    } else if (!composing.isValid &&
        _emptied == null &&
        text.length >= _inputLimit) {
      // Emptied only when long: setting the input ends the composition an
      // input method may have begun meanwhile (the Windows engine's does),
      // and what it reports before the emptying arrives still has the text.
      _emptied = text;
      _value = TextEditingValue.empty;
      _input!.setEditingState(_value);
    }
  }

  @override
  void performAction(TextInputAction action) {}

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void connectionClosed() {
    _input = null;
    _instance.keyboard
      ..textInputAttached = false
      ..isComposing = false;
    _render.composition = null;
  }

  // --- Find -------------------------------------------------------------

  /// Find's keybindings while the terminal or its find has focus: Focus
  /// Find, Find Next and Previous, and Hide Find while it shows; none with
  /// the workbench's keybindings ([TerminalView.shouldSkipShell]).
  Map<ShortcutActivator, VoidCallback> get _findKeys {
    if (widget.shouldSkipShell != null) return const {};
    final mac = ideUsesMacKeys;
    return {
      SingleActivator(LogicalKeyboardKey.keyF, meta: mac, control: !mac):
          _revealFind,
      const SingleActivator(LogicalKeyboardKey.f3): _findNext,
      const SingleActivator(LogicalKeyboardKey.f3, shift: true): _findPrevious,
      if (mac) ...{
        const SingleActivator(LogicalKeyboardKey.keyG, meta: true): _findNext,
        const SingleActivator(LogicalKeyboardKey.keyG, meta: true, shift: true):
            _findPrevious,
      },
      if (_instance.find.isVisible) ...{
        const SingleActivator(LogicalKeyboardKey.escape): _hideFind,
        const SingleActivator(LogicalKeyboardKey.escape, shift: true):
            _hideFind,
      },
    };
  }

  void _revealFind() => _instance.find.reveal();

  /// Revealed, find selects its input's text and focuses it.
  void _focusFind() {
    final find = _instance.find;
    _findText.value = TextEditingValue(
      text: find.inputValue,
      selection: TextSelection(
        baseOffset: 0,
        extentOffset: find.inputValue.length,
      ),
    );
    _findFocus.requestFocus();
  }

  void _hideFind() {
    _instance.find.hide();
    _instance.focus();
  }

  void _findNext() => (_instance.find..show()).findNext();

  void _findPrevious() => (_instance.find..show()).findPrevious();

  /// Searches as the query is typed; not while an input method composes it.
  void _findTextChanged() {
    final value = _findText.value;
    if (value.composing.isValid && !value.composing.isCollapsed) return;
    _instance.find.inputValue = value.text;
  }

  void _findFocusChanged() {
    _instance.find.focused = _findFocus.hasFocus;
    if (!_findFocus.hasFocus) _instance.find.clearActiveDecoration();
    if (mounted) setState(() {});
  }

  Widget _findWidget(BoxConstraints constraints) {
    final find = _instance.find;
    final resolveKey = widget.resolveKey;
    Widget child = IdeFindWidget(
      findController: _findText,
      findFocusNode: _findFocus,
      matchCase: find.caseSensitive,
      wholeWord: find.wholeWord,
      regex: find.regex,
      matchCount: find.resultCount,
      currentIndex: find.resultIndex,
      matchLimit: TerminalFind.searchHighlightLimit,
      enterFindsPrevious: true,
      commandIds: resolveKey == null ? null : terminalFindCommandIds,
      resolveKey: resolveKey,
      onToggleMatchCase: find.toggleCaseSensitive,
      onToggleWholeWord: find.toggleWholeWord,
      onToggleRegex: find.toggleRegex,
      onPrevious: find.findPrevious,
      onNext: find.findNext,
      onClose: _hideFind,
    );
    if (resolveKey != null) {
      // SimpleFindWidget's own Escape: Hide Find's rule reads
      // `terminalFocusInAny`, which the find input does not set.
      child = Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent ||
              event.logicalKey != LogicalKeyboardKey.escape) {
            return KeyEventResult.ignored;
          }
          _hideFind();
          return KeyEventResult.handled;
        },
        child: child,
      );
    }
    return Positioned(
      top: 0,
      right: 28,
      width: (constraints.maxWidth - 64).clamp(0, IdeFindWidget.width),
      child: child,
    );
  }

  // --- Command marks ----------------------------------------------------

  /// The shell integration comes with the launch.
  void _instanceChanged() {
    if (_instance.shellIntegration != _integration) _attachShellIntegration();
    if (_instance.exited != _exited) {
      _exited = _instance.exited;
      if (_exited) _fileDragOver = false;
      if (mounted) setState(() {});
    }
  }

  void _attachShellIntegration() {
    _integrationSubscriptions.clear();
    final integration = _integration = _instance.shellIntegration;
    if (integration == null) return;
    _integrationSubscriptions.add(
      integration.onDidChangeDecorations((_) => _gutterChanged()),
    );
    _gutterChanged();
  }

  void _gutterChanged() => _gutter.value++;

  /// The commands' marks, as VS Code's decoration addon places them: in the
  /// padding left of their command's first line, not on the alternate
  /// screen.
  Widget _commandMarks(TerminalInstance instance) => ListenableBuilder(
    listenable: Listenable.merge([_gutter, _render.scrollPixelOffsetListenable]),
    builder: (context, _) {
      final integration = instance.shellIntegration;
      if (integration == null ||
          !_render.hasValidSize ||
          instance.source.isAlternateBuffer) {
        return const SizedBox.shrink();
      }
      final terminal = instance.terminal;
      final options = terminal.optionsService.rawOptions;
      final layout = decorationLayout(
        fontSize: options.fontSize,
        defaultFontSize: CodeFont.uiSized(terminalBaseFontSize),
        lineHeight: options.lineHeight,
      );
      final top = terminal.buffer.ydisp;
      final origin = _render.gridOrigin;
      final cellHeight = _render.cellSize.height;
      final subOffset = _render.scrollPixelOffset;
      final maxRow = subOffset > 0 ? terminal.rows : terminal.rows - 1;
      final gridHeight = terminal.rows * cellHeight;
      return Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: origin.dy,
            height: gridHeight,
            child: ClipRect(
              child: Stack(
                children: [
                  for (final decoration in integration.decorations)
                    if (decoration.isVisible &&
                        decoration.marker.line - top >= 0 &&
                        decoration.marker.line - top <= maxRow)
                      Positioned(
                        left: origin.dx + layout.marginLeft,
                        top:
                            (decoration.marker.line - top) * cellHeight -
                            subOffset,
                        width: layout.width,
                        height: cellHeight,
                        child: _commandMark(decoration, layout.fontSize),
                      ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget _commandMark(TerminalCommandDecoration decoration, double size) {
    final hover = decoration.hoverMessage;
    final command = decoration.command;
    if (!decoration.isInteractive || hover == null || command == null) {
      return Center(
        child: Icon(decoration.icon, size: size, color: decoration.color),
      );
    }
    return Builder(
      builder: (context) => IdeActionButton(
        icon: decoration.icon,
        // The hover's markdown, its rule as a blank line.
        tooltip: hover.replaceAll('\n\n---\n\n', '\n\n'),
        size: size,
        iconSize: size,
        color: decoration.color,
        hoverPosition: IdeHoverPosition.right,
        onPressed: () {
          final box = context.findRenderObject()! as RenderBox;
          final rect = box.localToGlobal(Offset.zero) & box.size;
          unawaited(_commandMenu(rect, command.command, command.getOutput()));
        },
      ),
    );
  }

  /// A command mark's actions (VS Code's `_getCommandActions`): run it
  /// again, copy it or its output.
  Future<void> _commandMenu(Rect anchor, String command, String? output) {
    final instance = _instance;
    return showIdeMenu(
      context,
      anchor: anchor,
      entries: ideMenuGroups([
        [
          IdeMenuAction(
            context.l10n.termRerunCommand,
            onSelected: () {
              instance.writeText('$command\r');
              instance.focus();
            },
          ),
        ],
        [
          IdeMenuAction(
            context.l10n.termCopyCommand,
            onSelected: () =>
                unawaited(Clipboard.setData(ClipboardData(text: command))),
          ),
          if (output != null && output.isNotEmpty)
            IdeMenuAction(
              context.l10n.termCopyOutput,
              onSelected: () =>
                  unawaited(Clipboard.setData(ClipboardData(text: output))),
            ),
        ],
      ]),
    );
  }

  // --- Mouse ------------------------------------------------------------

  /// The hand over a link while the modifier is down, else the mouse's.
  void _cursorChanged() {
    final cursor = _link != null && _linkModifier
        ? SystemMouseCursors.click
        : _instance.mouse.mouseCursor;
    if (cursor != _cursor && mounted) setState(() => _cursor = cursor);
  }

  void _pointerDown(PointerDownEvent event, Offset position) {
    if (widget.mirror) {
      _focusOnOwning = true;
      widget.onActivate?.call();
    }
    _linkPressed = event.buttons == kPrimaryButton && _linkModifier
        ? _link
        : null;
    if (_instance.mouse.handlePointerDown(event, position)) {
      unawaited(_menu(event.position));
    }
    _cursorChanged();
  }

  void _pointerMove(PointerMoveEvent event, Offset position) {
    if (_instance.mouse.handlePointerMove(event, position)) {
      unawaited(_menu(event.position));
    }
    unawaited(_lookUpLink(position));
  }

  void _pointerHover(PointerHoverEvent event, Offset position) {
    _instance.mouse.handlePointerHover(event, position);
    unawaited(_lookUpLink(position));
    _cursorChanged();
  }

  /// A click on a link with the modifier down opens it, as xterm.js'
  /// linkifier activates a link pressed and released on.
  void _pointerUp(PointerUpEvent event, Offset position) {
    _instance.mouse.handlePointerUp(event, position);
    final pressed = _linkPressed;
    final link = _link;
    _linkPressed = null;
    if (pressed != null &&
        link != null &&
        pressed.range == link.range &&
        pressed.text == link.text) {
      widget.onOpenLink?.call(link);
    }
  }

  // --- Links ------------------------------------------------------------

  /// VS Code's link modifier with `editor.multiCursorModifier` at its
  /// default (alt): ⌘ on macOS, Ctrl elsewhere.
  bool get _linkModifier {
    final keyboard = HardwareKeyboard.instance;
    return defaultTargetPlatform == TargetPlatform.macOS
        ? keyboard.isMetaPressed
        : keyboard.isControlPressed;
  }

  /// Finds the link at [position] on the grid (none: null).
  Future<void> _lookUpLink(Offset? position) async {
    _hover = position;
    final lookUp = ++_lookUp;
    final coords = position == null
        ? null
        : _render.getMouseReportCoords(position);
    final instance = _instance;
    final bufferRow =
        coords == null ? null : coords.row + instance.terminal.buffer.ydisp;
    _lastLinkCell = coords == null ? null : (coords.col, bufferRow!);
    final link = coords == null
        ? null
        : await instance.links.linkAt(coords.col, bufferRow!);
    if (lookUp != _lookUp || !mounted) return;
    _link = link;
    _showLink();
  }

  /// Underlines the link under the pointer: a sure one (a URL, a path that
  /// is there) always, a word only with the modifier down, as VS Code's
  /// link decorations.
  void _showLink() {
    final link = _link;
    final terminal = _instance.terminal;
    if (link == null || !(link.isHighConfidence || _linkModifier)) {
      _render.linkUnderline = null;
    } else {
      final top = terminal.buffer.ydisp;
      _render.linkUnderline = TerminalLinkUnderline(
        x1: link.range.start.x - 1,
        y1: link.range.start.y - 1 - top,
        x2: link.range.end.x,
        y2: link.range.end.y - 1 - top,
        cols: terminal.cols,
      );
    }
    _cursorChanged();
  }

  /// Whether the wheel is the terminal's even with nothing to scroll: the
  /// app gets it, or (on the alternate screen) it becomes arrow keys.
  bool _capturesWheel() =>
      _instance.mouse.mouseEventsEnabled || _instance.source.isAlternateBuffer;

  /// `MenuId.TerminalInstanceContext`: edit, clear, kill.
  Future<void> _menu(Offset position) {
    final instance = _instance;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    // The workbench's keybindings for its commands, else the terminal's.
    final workbench = widget.shouldSkipShell != null;
    String? keys(String command, String? own) => workbench
        ? KeybindingService.instance.labelFor(
            'workbench.action.terminal.$command',
          )
        : own;
    return showIdeMenu(
      context,
      position: position,
      entries: ideMenuGroups([
        [
          IdeMenuAction(
            context.l10n.commonCopy,
            keybinding: keys(
              windows ? 'copyAndClearSelection' : 'copySelection',
              mac
                  ? '⌘C'
                  : windows
                  ? 'Ctrl+C'
                  : 'Ctrl+Shift+C',
            ),
            enabled: instance.selection.hasSelection,
            onSelected: () => unawaited(instance.clipboard.copySelection()),
          ),
          IdeMenuAction(
            context.l10n.commonPaste,
            keybinding: keys(
              'paste',
              mac
                  ? '⌘V'
                  : windows
                  ? 'Ctrl+V'
                  : 'Ctrl+Shift+V',
            ),
            onSelected: () => unawaited(instance.clipboard.paste()),
          ),
          IdeMenuAction(
            context.l10n.commonSelectAll,
            keybinding: keys('selectAll', mac ? '⌘A' : null),
            onSelected: instance.selection.selectAll,
          ),
          IdeMenuAction(
            context.l10n.termCopyOnSelection,
            checked: TerminalCopyOnSelection.on.value,
            onSelected: TerminalCopyOnSelection.toggle,
          ),
        ],
        [
          if (widget.onRefresh case final refresh?)
            IdeMenuAction(context.l10n.commonRefresh, onSelected: refresh),
          IdeMenuAction(
            context.l10n.termClear,
            keybinding: keys('clear', null),
            onSelected: instance.terminal.clear,
          ),
        ],
        [
          if (widget.onKill case final kill?)
            IdeMenuAction(context.l10n.termKillTerminal, onSelected: kill),
        ],
      ]),
    );
  }

  /// VS Code's multi-line paste warning (without its "Do not ask me again"
  /// checkbox).
  Future<({TerminalPasteChoice choice, bool doNotAskAgain})> _confirmPaste(
    TerminalPastePrompt prompt,
  ) async {
    final choice = mounted
        ? await showIdeDialog(
            context,
            message: context.l10n.termPasteConfirm(prompt.lineCount),
            detail: prompt.detail,
            buttons: [
              context.l10n.commonPaste,
              context.l10n.termPasteAsOneLine,
            ],
          )
        : null;
    _instance.focus();
    return (
      choice: switch (choice) {
        0 => TerminalPasteChoice.paste,
        1 => TerminalPasteChoice.pasteAsOneLine,
        _ => TerminalPasteChoice.cancel,
      },
      doNotAskAgain: false,
    );
  }

  void _dropFiles(List<ComposerFile> files) {
    if (widget.mirror || _instance.exited) return;
    final text = terminalFileDropText(
      files.map((file) => file.path),
      shell: _instance.launch?.executable ?? '',
    );
    if (text == null) return;
    _instance.sendText(text, bracketedPasteMode: true);
    _instance.focus();
  }

  void _setFileDragOver(bool value) {
    if (_fileDragOver == value) return;
    if (mounted) setState(() => _fileDragOver = value);
  }

  @override
  void fileDragOver(Offset position, List<ComposerFile> files) {
    if (widget.mirror || _instance.exited) return;
    _setFileDragOver(true);
  }

  @override
  void fileDragLeave() => _setFileDragOver(false);

  @override
  void fileDrop(Offset position, List<ComposerFile> files) {
    _setFileDragOver(false);
    _dropFiles(files);
  }

  @override
  Widget build(BuildContext context) {
    final instance = _instance;
    final mirror = widget.mirror;
    Widget buildContent({required bool dropHighlight}) => CallbackShortcuts(
      bindings: mirror ? const {} : _findKeys,
      child: LayoutBuilder(
        builder: (context, constraints) => Stack(
          children: [
            Positioned.fill(child: _terminal(instance)),
            Positioned.fill(child: _commandMarks(instance)),
            if (dropHighlight)
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(
                    color:
                        terminalColorTheme.value.dropBackground ??
                        TerminalColors.dropBackground,
                  ),
                ),
              ),
            if (!mirror && instance.find.isVisible) _findWidget(constraints),
          ],
        ),
      ),
    );
    if (mirror || instance.exited) return buildContent(dropHighlight: false);
    return FileDropRegion(
      delegate: this,
      child: DragTarget<FileDragData>(
        onWillAcceptWithDetails: (details) =>
            !instance.exited && details.data.files.isNotEmpty,
        onAcceptWithDetails: (details) => _dropFiles(details.data.files),
        builder: (context, candidates, rejected) =>
            buildContent(dropHighlight: _fileDragOver || candidates.isNotEmpty),
      ),
    );
  }

  Widget _terminal(TerminalInstance instance) {
    final mirror = widget.mirror;
    final screen = MouseRegion(
      onExit: (_) => unawaited(_lookUpLink(null)),
      child: TerminalWidget(
        source: instance.source,
        controller: _render,
        focusNode: mirror ? null : instance.focusNode,
        padding: TerminalView.padding,
        alignBottom: false,
        onResize: mirror ? null : instance.resize,
        onPointerDown: _pointerDown,
        onPointerMove: _pointerMove,
        onPointerHover: _pointerHover,
        onPointerUp: _pointerUp,
        onPointerCancel: instance.mouse.handlePointerCancel,
        onWheel: instance.mouse.handlePointerScroll,
        onPanZoomUpdate: instance.mouse.handlePointerPanZoomUpdate,
        capturesWheel: _capturesWheel,
        mouseCursor: _cursor,
        background: widget.background,
      ),
    );
    // A mirror without the terminal's node (it is in its view's), the same
    // tree either way: the screen stays as it turns into the view.
    return Focus(
      focusNode: mirror ? null : instance.focusNode,
      canRequestFocus: mirror ? false : null,
      skipTraversal: mirror ? true : null,
      onKeyEvent: mirror ? null : _handleKey,
      child: screen,
    );
  }
}
