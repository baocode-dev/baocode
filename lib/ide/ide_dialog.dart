/*---------------------------------------------------------------------------------------------
 *  Copyright (c) Microsoft Corporation. All rights reserved.
 *  Licensed under the MIT License. See License.txt in the project root for license information.
 *--------------------------------------------------------------------------------------------*/

// Confirmations as VS Code draws its own (`window.dialogStyle: custom`):
// an icon, the message and its detail, and the buttons, the first the
// primary one.
//
// Adapted from VS Code 6a598d4a13031703d483d103c1d934a36ad27971:
// src/vs/base/browser/ui/dialog/dialog.ts and dialog.css, with the color
// theme's colors of dialogs (platform/theme/browser/defaultStyles.ts
// `defaultDialogStyles`).
//
// Deviations: no custom icons.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import 'ide_button.dart';
import 'ide_input.dart';
import 'ide_modal.dart';

/// The dialog's icon (`Severity`, or a question).
enum IdeDialogType { info, warning, error, question }

/// An input row of a dialog (`IInput`): [obscure] for a password.
class IdeDialogInput {
  const IdeDialogInput({
    this.placeholder,
    this.value = '',
    this.obscure = false,
  });

  final String? placeholder;
  final String value;
  final bool obscure;
}

/// What a dialog was answered with (`IInputResult`): the button chosen,
/// the inputs' values and whether the checkbox was checked.
typedef IdeDialogResult = ({int button, List<String> values, bool checked});

/// [showIdeDialog]'s default `cancel`: Cancel, in the display language.
const ideDialogCancel = '\u0000cancel';

/// Shows a modal dialog; completes with the index of the chosen button, or
/// null when it was dismissed (the [cancel] button, which VS Code adds to
/// every confirmation, Escape, the close button or a click outside).
/// [cancel] is Cancel in the display language unless given; null for none.
Future<int?> showIdeDialog(
  BuildContext context, {
  required String message,
  String? detail,
  required List<String> buttons,
  String? cancel = ideDialogCancel,
  IdeDialogType type = IdeDialogType.warning,
}) => showIdeInputDialog(
  context,
  message: message,
  detail: detail,
  buttons: buttons,
  cancel: cancel,
  type: type,
).then((result) => result?.button);

/// [showIdeDialog] with [inputs] under the message and a [checkbox] (its
/// label) under them, [checked] at first: the button chosen and what was
/// given, or null when dismissed. When [dismiss] completes while the dialog
/// is still open, the dialog closes itself with null.
Future<IdeDialogResult?> showIdeInputDialog(
  BuildContext context, {
  required String message,
  String? detail,
  required List<String> buttons,
  List<IdeDialogInput> inputs = const [],
  String? checkbox,
  bool checked = false,
  String? cancel = ideDialogCancel,
  IdeDialogType type = IdeDialogType.warning,
  Future<void>? dismiss,
}) => showIdeModal<IdeDialogResult>(
  context,
  alignment: const Alignment(0, -0.4),
  builder: (context) => _IdeDialog(
    message: message,
    detail: detail,
    buttons: [
      ...buttons,
      ?(cancel == ideDialogCancel ? context.l10n.commonCancel : cancel),
    ],
    cancels: cancel != null,
    type: type,
    inputs: inputs,
    checkbox: checkbox,
    checked: checked,
    dismiss: dismiss,
  ),
);

class _IdeDialog extends StatefulWidget {
  const _IdeDialog({
    required this.message,
    required this.detail,
    required this.buttons,
    required this.cancels,
    required this.type,
    this.inputs = const [],
    this.checkbox,
    this.checked = false,
    this.dismiss,
  });

  final String message;
  final String? detail;
  final List<String> buttons;

  /// Whether the last button is the Cancel one.
  final bool cancels;
  final IdeDialogType type;
  final List<IdeDialogInput> inputs;
  final String? checkbox;
  final bool checked;
  final Future<void>? dismiss;

  @override
  State<_IdeDialog> createState() => _IdeDialogState();
}

class _IdeDialogState extends State<_IdeDialog> {
  late final List<TextEditingController> _inputs = [
    for (final input in widget.inputs) TextEditingController(text: input.value),
  ];
  late bool _checked = widget.checked;

  @override
  void initState() {
    super.initState();
    final dismiss = widget.dismiss;
    if (dismiss != null) {
      unawaited(
        dismiss.whenComplete(() {
          if (mounted && !_closed) _dismissOwnRoute();
        }),
      );
    }
  }

  @override
  void dispose() {
    for (final input in _inputs) {
      input.dispose();
    }
    super.dispose();
  }

  var _closed = false;

  void _dismissOwnRoute() {
    if (_closed) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    _closed = true;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop<IdeDialogResult?>(null);
    } else {
      navigator.removeRoute(route);
    }
  }

  /// Closes with [button] chosen; the Cancel one dismisses. Once: Enter
  /// in an input is both a shortcut here and the input's submission.
  void _close(int? button) {
    if (_closed) return;
    _closed = true;
    Navigator.pop(
      context,
      button == null || (widget.cancels && button == widget.buttons.length - 1)
          ? null
          : (
              button: button,
              values: [for (final input in _inputs) input.text],
              checked: _checked,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final (message, detail, buttons, type) = (
      widget.message,
      widget.detail,
      widget.buttons,
      widget.type,
    );
    final colors = themeColors;
    final (icon, color) = switch (type) {
      IdeDialogType.info => (
        Codicons.info,
        colors['problemsInfoIcon.foreground'],
      ),
      IdeDialogType.warning => (
        Codicons.warning,
        colors['problemsWarningIcon.foreground'],
      ),
      IdeDialogType.error => (
        Codicons.error,
        colors['problemsErrorIcon.foreground'],
      ),
      IdeDialogType.question => (
        Codicons.question,
        colors['problemsInfoIcon.foreground'],
      ),
    };
    final width = math.min(
      440.0,
      math.max(300.0, MediaQuery.sizeOf(context).width * .9),
    );
    // Secondary / Cancel buttons on the left, primary action (index 0) on the right.
    final buttonOrder = [for (var i = buttons.length - 1; i >= 0; i--) i];
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () => _close(null),
        const SingleActivator(LogicalKeyboardKey.enter): () => _close(0),
      },
      child: Focus(
        autofocus: true,
        child: IdeModal(
          width: width,
          alignment: const Alignment(0, -0.4),
          handleEscape: false,
          autofocusScope: false,
          bodyPadding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(icon, size: 16, color: color),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: SelectableText(
                        message,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.35,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IdeModalCloseButton(onTap: () => _close(null)),
                ],
              ),
              if (detail != null ||
                  widget.inputs.isNotEmpty ||
                  widget.checkbox != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 6, 4, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (detail case final detail?)
                        SelectableText(
                          detail,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.5,
                            color: AppColors.textMuted,
                          ),
                        ),
                      // `.dialog-message-input`
                      for (final (i, input) in widget.inputs.indexed)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: IdeInputBox(
                            controller: _inputs[i],
                            placeholder: input.placeholder,
                            obscureText: input.obscure,
                            autofocus: i == 0,
                            radius: IdeModal.buttonRadius,
                            semanticsLabel: input.placeholder,
                            onSubmitted: (_) => _close(0),
                          ),
                        ),
                      // `.dialog-checkbox-row`
                      if (widget.checkbox case final label?)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: IdeCheckbox(
                            label: label,
                            checked: _checked,
                            onChanged: () =>
                                setState(() => _checked = !_checked),
                          ),
                        ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 14, 4, 0),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final index in buttonOrder)
                      IdeButton(
                        label: buttons[index],
                        secondary: index > 0,
                        radius: IdeModal.buttonRadius,
                        padding: IdeModal.buttonPadding,
                        onPressed: () => _close(index),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A checkbox and its label (`.monaco-checkbox`, 18px): the dialog's, and
/// others' in its style.
class IdeCheckbox extends StatefulWidget {
  const IdeCheckbox({
    super.key,
    required this.label,
    required this.checked,
    required this.onChanged,
  });

  final String label;
  final bool checked;
  final VoidCallback onChanged;

  @override
  State<IdeCheckbox> createState() => IdeCheckboxState();
}

class IdeCheckboxState extends State<IdeCheckbox> {
  var _focused = false;
  var _hovered = false;

  @override
  void deactivate() {
    _hovered = false;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    return Semantics(
      checked: widget.checked,
      label: widget.label,
      onTap: widget.onChanged,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (focused) => setState(() => _focused = focused),
        onShowHoverHighlight: (hovered) => setState(() => _hovered = hovered),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => widget.onChanged(),
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onChanged,
          child: ExcludeSemantics(
            child: Row(
              children: [
                OpticalControlSurface(
                  tier: widget.checked
                      ? OpticalControlTier.primary
                      : OpticalControlTier.glass,
                  scale: SpecularScale.micro,
                  hovered: _hovered,
                  selected: widget.checked || _focused,
                  width: 18,
                  height: 18,
                  margin: const EdgeInsets.only(right: 6),
                  alignment: Alignment.center,
                  borderRadius: BorderRadius.circular(5),
                  fallbackDecoration: BoxDecoration(
                    color: colors['checkbox.background'],
                    border: Border.all(
                      color: _focused
                          ? colors['focusBorder']
                          : colors['checkbox.border'],
                    ),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: widget.checked
                      ? Icon(
                          Codicons.check,
                          size: 16,
                          color: ThemeSurfaceStyle.current != null
                              ? const Color(0xFFF4F6FA)
                              : colors['checkbox.foreground'],
                        )
                      : const SizedBox.shrink(),
                ),
                Flexible(
                  child: Text(
                    widget.label,
                    style: TextStyle(
                      fontSize: 13,
                      color: colors['editorWidget.foreground'],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
