import 'dart:async';

import 'package:bao_editor/monaco/flutter/editor_document_model.dart';
import 'package:bao_editor/monaco/flutter/editor_surface_controller.dart';
import 'package:bao_editor/monaco/vs/platform/theme/common/theme.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart' hide ColorScheme;

import '../../chat/chat_keys.dart';
import '../../chat/chat_width.dart';
import '../../chat/edit_detail.dart';
import '../../chat/marked_message_hue.dart';
import '../../chat/message_times.dart';
import '../../chat/reply_scroll.dart';
import '../../chat/user_message_style.dart';
import '../../chat/verbose_steps.dart';
import '../../chat/widgets/chat_minimap.dart';
import '../../chat/widgets/pixel_loader.dart';
import '../../chat/widgets/reply_image.dart' show ReplyImageBranding;
import '../../ide/editor_minimap_setting.dart';
import '../../ide/editor_word_wrap.dart';
import '../../ide/ide_code_editor.dart';
import '../../ide/ide_color_theme_picker.dart';
import '../../ide/ide_quick_input.dart' show ideLocaleCompare;
import '../../ide/terminal/terminal_colors.dart' show terminalColorTheme;
import '../../ide/terminal/terminal_render_theme.dart'
    show terminalBaseFontSize, vscodeTerminalFontSize;
import '../../ide/ide_menu.dart';
import '../../sidebar/sidebar_times.dart';
import '../../l10n/l10n.dart';
import '../../platform/event_log.dart' show appEvent;
import '../../theme/app_theme.dart';
import '../../theme/code_font.dart';
import '../../theme/linux_code_fonts.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/window_blur.dart';
import '../../theme/workbench_theme.dart'
    show AutoColorThemePreferences, ThemeSettingDefaults;
import '../user_settings.dart';
import 'settings_dropdown.dart';
import 'settings_widgets.dart';

/// Settings → Appearance: the color theme (`workbench.colorTheme`, as
/// Preferences: Color Theme picks it), the chat's, the IDE's and the
/// terminal's alike, and how wide the conversation grows
/// (`chat.maxWidth`, see [ChatWidth]); how a file edit shows
/// ([EditDetail]); what an agent and a subagent show
/// running (see [PixelLoaderRole]); whether the sidebar's agents show
/// their times ([SidebarTimes]), whether the windows are blurred
/// underneath ([WindowBlur]); then the code's font, size and
/// ligatures, whether the editors wrap long lines ([EditorWordWrap]) and
/// show their minimap ([EditorMinimap]), the window's text size and the
/// terminal's (see [CodeFont]). A choice is applied and kept at once.
class AppearanceSettingsPage extends StatelessWidget {
  const AppearanceSettingsPage({
    super.key,
    required this.themes,
    this.changes,
    this.settings,
  });

  final IdeColorThemeController themes;

  /// Tells when [themes]' theme changes (the theme service itself).
  final Listenable? changes;

  /// settings.json; none under test, where the width is not kept.
  final UserSettings? settings;

  static String widthName(BuildContext context, double width) {
    final l10n = context.l10n;
    if (width.isInfinite) return l10n.appearanceSettingsChatWidthFull;
    if (width == ChatWidth.fallback) {
      return l10n.appearanceSettingsChatWidthDefault;
    }
    return '${width.round()}';
  }

  void _selectWidth(double width) {
    ChatWidth.current.value = width;
    final settings = this.settings;
    if (settings == null) return;
    unawaited(
      settings
          .update(ChatWidth.settingKey, ChatWidth.setting(width))
          .catchError((Object error) {
            // A settings file that does not parse is left as it is; its
            // error is shown.
            debugPrint('${ChatWidth.settingKey} not kept: $error');
          }),
    );
  }

  /// The themes in the menu: light, dark, then high contrast, as the
  /// picker lists them, each group the defaults first, then by label.
  List<List<IdeColorThemeEntry>> _groups() {
    final all = themes.colorThemes;
    bool pinned(IdeColorThemeEntry theme) =>
        theme.id == ThemeSettingDefaults.colorThemeDark ||
        theme.id == ThemeSettingDefaults.colorThemeLight;
    List<IdeColorThemeEntry> sorted(bool Function(ColorScheme) type) =>
        all.where((theme) => type(theme.type)).toList()..sort((a, b) {
          final pin = (pinned(a) ? 0 : 1) - (pinned(b) ? 0 : 1);
          return pin != 0 ? pin : ideLocaleCompare(a.label, b.label);
        });
    return [
      sorted((type) => type == ColorScheme.light),
      sorted((type) => type == ColorScheme.dark),
      sorted(isHighContrast),
    ];
  }

  void _select(String id) => unawaited(
    themes.setColorTheme(id).catchError((Object error) {
      debugPrint('$id not applied: $error');
    }),
  );

  void _selectPreferred(
    AutoColorThemePreferences auto,
    String id, {
    required bool dark,
  }) => unawaited(
    (dark
            ? auto.setPreferredDarkColorTheme(id)
            : auto.setPreferredLightColorTheme(id))
        .catchError((Object error) {
          debugPrint('$id preferred theme not kept: $error');
        }),
  );

  /// The step of [steps] nearest [value]: the slider's position.
  static int _nearest<T extends num>(List<T> steps, num value) {
    var nearest = 0;
    for (var i = 1; i < steps.length; i++) {
      if ((steps[i] - value).abs() < (steps[nearest] - value).abs()) {
        nearest = i;
      }
    }
    return nearest;
  }

  static List<String> _presetOf(String name) => [
    name,
    ...CodeFont.defaultFamilies.where((family) => family != name),
  ];

  /// The dropdown's text for [families]: Default; a preset's name when the
  /// list is that preset; else the list itself.
  static String _familyName(BuildContext context, List<String> families) {
    if (listEquals(families, CodeFont.defaultFamilies)) {
      return context.l10n.appearanceSettingsCodeFontDefault;
    }
    final first = families.first;
    if (listEquals(families, _presetOf(first))) return first;
    return families.join(', ');
  }

  /// Writes [value] for [key] in settings.json (null removes it).
  void _keep(String key, Object? value) {
    final settings = this.settings;
    if (settings == null) return;
    unawaited(
      settings.update(key, value).catchError((Object error) {
        // A settings file that does not parse is left as it is; its error
        // is shown.
        debugPrint('$key not kept: $error');
      }),
    );
  }

  static String _styleName(BuildContext context, UserMessageStyle style) =>
      switch (style) {
        UserMessageStyle.sticky =>
          context.l10n.appearanceSettingsUserMessageStyleSticky,
        UserMessageStyle.bubble =>
          context.l10n.appearanceSettingsUserMessageStyleBubble,
      };

  void _selectStyle(UserMessageStyle style) {
    UserMessageStyle.current.value = style;
    _keep(UserMessageStyle.settingKey, style.setting);
  }

  static String _editDetailName(BuildContext context, EditDetail detail) =>
      switch (detail) {
        EditDetail.card => context.l10n.appearanceSettingsEditDetailCard,
        EditDetail.compact => context.l10n.appearanceSettingsEditDetailCompact,
      };

  void _selectEditDetail(EditDetail detail) {
    EditDetail.current.value = detail;
    _keep(EditDetail.settingKey, detail.setting);
  }

  void _selectVerboseSteps(bool on) {
    ChatVerboseSteps.enabled.value = on;
    _keep(ChatVerboseSteps.settingKey, ChatVerboseSteps.setting(on));
  }

  static String _replyScrollName(BuildContext context, ReplyScroll choice) =>
      switch (choice) {
        ReplyScroll.follow => context.l10n.appearanceSettingsReplyScrollFollow,
        ReplyScroll.start => context.l10n.appearanceSettingsReplyScrollStart,
      };

  void _selectReplyScroll(ReplyScroll choice) {
    ReplyScroll.current.value = choice;
    _keep(ReplyScroll.settingKey, choice.setting);
  }

  void _selectMinimap(bool on) {
    ChatMinimap.enabled.value = on;
    _keep(ChatMinimap.settingKey, ChatMinimap.setting(on));
  }

  void _selectMinimapSide(ChatMinimapSide side) {
    ChatMinimap.side.value = side;
    _keep(ChatMinimap.sideKey, ChatMinimap.sideSetting(side));
  }

  static String _minimapSideName(BuildContext context, ChatMinimapSide side) =>
      switch (side) {
        ChatMinimapSide.left => context.l10n.minimapSideLeft,
        ChatMinimapSide.right => context.l10n.minimapSideRight,
      };

  void _selectMarkedHue(MarkedMessageHue hue) {
    MarkedMessageHue.current.value = hue;
    _keep(MarkedMessageHue.settingKey, hue.setting);
  }

  static String _markedHueName(BuildContext context, MarkedMessageHue hue) =>
      switch (hue) {
        MarkedMessageHue.split => context.l10n.markedMessageHueSplit,
        MarkedMessageHue.complementary =>
          context.l10n.markedMessageHueComplementary,
        MarkedMessageHue.triadic => context.l10n.markedMessageHueTriadic,
        MarkedMessageHue.tetradic => context.l10n.markedMessageHueTetradic,
      };

  void _selectMinimapGlass(double opacity) {
    ChatMinimap.glass.value = opacity;
    _keep(ChatMinimap.glassKey, ChatMinimap.glassSetting(opacity));
  }

  void _selectMinimapElasticity(ChatMinimapElasticity level) {
    ChatMinimap.elasticity.value = level;
    _keep(ChatMinimap.elasticityKey, ChatMinimap.elasticitySetting(level));
  }

  void _selectWindowBlur(bool on) {
    WindowBlur.enabled.value = on;
    _keep(WindowBlur.settingKey, WindowBlur.setting(on));
  }

  void _selectSidebarTimes(bool on) {
    SidebarTimes.shown.value = on;
    _keep(SidebarTimes.settingKey, SidebarTimes.setting(on));
  }

  void _selectMessageTimes(bool on) {
    MessageTimes.shown.value = on;
    _keep(MessageTimes.settingKey, MessageTimes.setting(on));
  }

  void _selectReplyImageBranding(bool on) {
    ReplyImageBranding.shown.value = on;
    _keep(ReplyImageBranding.settingKey, ReplyImageBranding.setting(on));
  }

  static String elasticityName(
    BuildContext context,
    ChatMinimapElasticity level,
  ) => switch (level) {
    ChatMinimapElasticity.off => context.l10n.minimapElasticityOff,
    ChatMinimapElasticity.subtle => context.l10n.minimapElasticitySubtle,
    ChatMinimapElasticity.medium => context.l10n.minimapElasticityMedium,
    ChatMinimapElasticity.bouncy => context.l10n.minimapElasticityBouncy,
  };

  static String loaderStyleName(BuildContext context, PixelLoaderStyle style) {
    final l10n = context.l10n;
    return switch (style) {
      PixelLoaderStyle.snake => l10n.loaderStyleSnake,
      PixelLoaderStyle.stack => l10n.loaderStyleStack,
      PixelLoaderStyle.twinkle => l10n.loaderStyleTwinkle,
      PixelLoaderStyle.fill => l10n.loaderStyleFill,
      PixelLoaderStyle.pulse => l10n.loaderStylePulse,
      PixelLoaderStyle.ripple => l10n.loaderStyleRipple,
      PixelLoaderStyle.sweep => l10n.loaderStyleSweep,
      PixelLoaderStyle.rain => l10n.loaderStyleRain,
      PixelLoaderStyle.checker => l10n.loaderStyleChecker,
      PixelLoaderStyle.spinner => l10n.loaderStyleSpinner,
      PixelLoaderStyle.twinSpinner => l10n.loaderStyleTwinSpinner,
      PixelLoaderStyle.corners => l10n.loaderStyleCorners,
      PixelLoaderStyle.dots => l10n.loaderStyleDots,
      PixelLoaderStyle.equalizer => l10n.loaderStyleEqualizer,
      PixelLoaderStyle.bar => l10n.loaderStyleBar,
      PixelLoaderStyle.scan => l10n.loaderStyleScan,
      PixelLoaderStyle.hourglass => l10n.loaderStyleHourglass,
      PixelLoaderStyle.breathe => l10n.loaderStyleBreathe,
      PixelLoaderStyle.circle => l10n.loaderStyleCircle,
    };
  }

  void _selectLoader(PixelLoaderRole role, PixelLoaderStyle style) {
    role.style.value = style;
    _keep(role.styleKey, style.setting);
  }

  void _selectLoaderSpeed(PixelLoaderRole role, double speed) {
    role.speed.value = speed;
    _keep(role.speedKey, role.speedSetting(speed));
  }

  /// 1×, 1.5×: the pace as the slider says it.
  static String speedName(double speed) =>
      '${speed == speed.roundToDouble() ? speed.round() : speed}×';

  /// [role]'s rows: its style playing, then the menu of them (those made
  /// for work going on, the plainer ones, the ring there was before); under
  /// it, its pace, but for the ring, which keeps its own.
  List<Widget> _loaderRows(
    BuildContext context,
    PixelLoaderRole role, {
    required String label,
    required String description,
  }) {
    final current = role.style.value;
    final shown = loaderStyleName(context, current);
    final speed = role.speed.value;
    final speedShown = speedName(speed);
    return [
      SettingsRow(
        label: label,
        description: description,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PixelLoader.preview(current, role: role, size: 16),
            const SizedBox(width: 12),
            SettingsDropdown(
              current: shown,
              width: 180,
              semanticLabel: context.l10n.appearanceSettingsLoaderLabel(
                label,
                shown,
              ),
              entries: () => ideMenuGroups([
                for (final group in [
                  PixelLoaderStyle.forSubagents,
                  [
                    for (final style in PixelLoaderStyle.values)
                      if (!PixelLoaderStyle.forSubagents.contains(style) &&
                          style != PixelLoaderStyle.circle)
                        style,
                  ],
                  [PixelLoaderStyle.circle],
                ])
                  [
                    for (final style in group)
                      IdeMenuAction(
                        loaderStyleName(context, style),
                        checked: style == current,
                        onSelected: () => _selectLoader(role, style),
                      ),
                  ],
              ]),
            ),
          ],
        ),
      ),
      if (current != PixelLoaderStyle.circle)
        SettingsRow(
          label: context.l10n.appearanceSettingsLoaderSpeed,
          trailing: SettingsSlider(
            step: PixelLoaderRole.speeds.indexOf(speed),
            count: PixelLoaderRole.speeds.length,
            label: speedShown,
            semanticLabel: context.l10n.appearanceSettingsLoaderSpeedLabel(
              label,
              speedShown,
            ),
            onChanged: (step) =>
                _selectLoaderSpeed(role, PixelLoaderRole.speeds[step]),
          ),
        ),
    ];
  }

  void _selectFamilies(List<String> families) {
    CodeFont.families.value = families;
    _keep(CodeFont.familySettingKey, CodeFont.familiesSetting(families));
  }

  void _selectSize(double size) {
    CodeFont.size.value = size;
    _keep(CodeFont.sizeSettingKey, CodeFont.sizeSetting(size));
  }

  void _selectLigatures(bool on) {
    CodeFont.ligatures.value = on;
    _keep(CodeFont.ligaturesSettingKey, CodeFont.ligaturesSetting(on));
  }

  void _selectTerminalSize(double? size) {
    CodeFont.terminalSize.value = size;
    _keep(CodeFont.terminalSizeSettingKey, CodeFont.terminalSizeSetting(size));
  }

  /// The step nearest the size the terminal follows the window's text at,
  /// where a custom size starts.
  static double _followedTerminalSize() {
    final size =
        CodeFont.uiSized(terminalBaseFontSize) * CodeFont.uiScale.value / 100;
    return CodeFont.sizeSteps[_nearest(CodeFont.sizeSteps, size)];
  }

  void _selectUiScale(int percent) {
    appEvent('zoom', 'Interface Size set');
    CodeFont.uiScale.value = percent;
    _keep(CodeFont.uiScaleSettingKey, CodeFont.uiScaleSetting(percent));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([
        changes,
        ChatWidth.current,
        UserMessageStyle.current,
        MessageTimes.shown,
        ReplyImageBranding.shown,
        EditDetail.current,
        ChatVerboseSteps.enabled,
        ReplyScroll.current,
        ChatMinimap.enabled,
        ChatMinimap.glass,
        ChatMinimap.elasticity,
        ChatMinimap.side,
        MarkedMessageHue.current,
        SidebarTimes.shown,
        WindowBlur.enabled,
        for (final role in PixelLoaderRole.values) ...[role.style, role.speed],
        CodeFont.families,
        LinuxCodeFonts.resolved,
        CodeFont.size,
        CodeFont.ligatures,
        CodeFont.uiScale,
        CodeFont.terminalSize,
        EditorWordWrap.on,
        EditorMinimap.on,
      ]),
      builder: (context, _) {
        final widthStep = ChatWidth.stepOf(ChatWidth.current.value);
        final widthShown = widthName(context, ChatWidth.steps[widthStep]);
        final styleShown = _styleName(context, UserMessageStyle.current.value);
        final editDetailShown = _editDetailName(
          context,
          EditDetail.current.value,
        );
        final replyScrollShown = _replyScrollName(
          context,
          ReplyScroll.current.value,
        );
        final minimapSideShown = _minimapSideName(
          context,
          ChatMinimap.side.value,
        );
        final markedHueShown = _markedHueName(
          context,
          MarkedMessageHue.current.value,
        );
        final glass = ChatMinimap.glass.value;
        final glassShown = '${(glass * 100).round()}%';
        final elasticityShown = elasticityName(
          context,
          ChatMinimap.elasticity.value,
        );
        final families = CodeFont.families.value;
        final sizeStep = _nearest(CodeFont.sizeSteps, CodeFont.size.value);
        final sizeShown = '${CodeFont.size.value.round()}';
        final uiScaleStep = CodeFont.uiScale.value - CodeFont.minUiScale;
        final uiScaleShown = '${CodeFont.uiScale.value}';
        final terminalSize = CodeFont.terminalSize.value;
        final terminalSizeShown = terminalSize == null
            ? l10n.appearanceSettingsTerminalSizeFollow
            : l10n.appearanceSettingsTerminalSizeCustom;
        final groups = _groups();
        final allThemes = [for (final group in groups) ...group];
        String labelOf(String id) {
          final entry = allThemes.where((theme) => theme.id == id).firstOrNull;
          return entry == null ? id : localizedColorThemeLabel(entry, l10n);
        }

        final currentId = themes.colorThemeId;
        final isAuto = currentId == IdeColorThemeController.autoId;
        final shown = isAuto ? l10n.themeAuto : labelOf(currentId);
        final auto = themes is AutoColorThemePreferences
            ? themes as AutoColorThemePreferences
            : null;
        Widget preferredRow(bool dark) {
          final prefs = auto!;
          final selected = dark
              ? prefs.preferredDarkColorTheme
              : prefs.preferredLightColorTheme;
          final currentLabel = labelOf(selected);
          final hcType = dark
              ? ColorScheme.highContrastDark
              : ColorScheme.highContrastLight;
          final choices = [
            groups[dark ? 1 : 0],
            [
              for (final t in groups[2])
                if (t.type == hcType) t,
            ],
          ].where((g) => g.isNotEmpty);
          return SettingsRow(
            label: dark
                ? l10n.appearanceSettingsPreferredDarkTheme
                : l10n.appearanceSettingsPreferredLightTheme,
            description: dark
                ? l10n.appearanceSettingsPreferredDarkThemeDescription
                : l10n.appearanceSettingsPreferredLightThemeDescription,
            trailing: SettingsDropdown(
              current: currentLabel,
              width: 220,
              semanticLabel: dark
                  ? l10n.appearanceSettingsPreferredDarkThemeLabel(currentLabel)
                  : l10n.appearanceSettingsPreferredLightThemeLabel(
                      currentLabel,
                    ),
              entries: () => ideMenuGroups([
                for (final group in choices)
                  [
                    for (final theme in group)
                      IdeMenuAction(
                        localizedColorThemeLabel(theme, l10n),
                        checked: theme.id == selected,
                        onSelected: () =>
                            _selectPreferred(prefs, theme.id, dark: dark),
                      ),
                  ],
              ]),
            ),
          );
        }

        final key = ChatKeys.keyLabel(ideSelectColorThemeCommandId);
        return SettingsPage(
          title: l10n.appearanceSettingsTitle,
          children: [
            SettingsCard(
              children: [
                SettingsRow(
                  label: l10n.appearanceSettingsColorTheme,
                  description: key == null
                      ? l10n.appearanceSettingsColorThemeDescription
                      : l10n.appearanceSettingsColorThemeDescriptionWithKey(
                          key,
                        ),
                  trailing: SettingsDropdown(
                    current: shown,
                    width: 220,
                    semanticLabel: l10n.appearanceSettingsColorThemeLabel(
                      shown,
                    ),
                    entries: () => ideMenuGroups([
                      [
                        IdeMenuAction(
                          l10n.themeAuto,
                          keybinding: l10n.themeFollowSystem,
                          checked: isAuto,
                          onSelected: () =>
                              _select(IdeColorThemeController.autoId),
                        ),
                      ],
                      for (final group in groups)
                        [
                          for (final theme in group)
                            IdeMenuAction(
                              localizedColorThemeLabel(theme, l10n),
                              checked: theme.id == currentId,
                              onSelected: () => _select(theme.id),
                            ),
                        ],
                    ]),
                  ),
                ),
                if (isAuto && auto != null) ...[
                  preferredRow(false),
                  preferredRow(true),
                ],
                SettingsRow(
                  label: l10n.appearanceSettingsChatWidth,
                  description: l10n.appearanceSettingsChatWidthDescription,
                  trailing: SettingsSlider(
                    step: widthStep,
                    count: ChatWidth.steps.length,
                    label: widthShown,
                    semanticLabel: l10n.appearanceSettingsChatWidthLabel(
                      widthShown,
                    ),
                    onChanged: (step) => _selectWidth(ChatWidth.steps[step]),
                    tapOnly: true,
                  ),
                ),
                SettingsRow(
                  label: l10n.appearanceSettingsUserMessageStyle,
                  description:
                      l10n.appearanceSettingsUserMessageStyleDescription,
                  trailing: SettingsDropdown(
                    current: styleShown,
                    width: 220,
                    semanticLabel: l10n.appearanceSettingsUserMessageStyleLabel(
                      styleShown,
                    ),
                    entries: () => ideMenuGroups([
                      [
                        for (final style in UserMessageStyle.values)
                          IdeMenuAction(
                            _styleName(context, style),
                            checked: style == UserMessageStyle.current.value,
                            onSelected: () => _selectStyle(style),
                          ),
                      ],
                    ]),
                  ),
                ),
                SettingsSwitchRow(
                  label: l10n.appearanceSettingsMessageTimes,
                  description: l10n.appearanceSettingsMessageTimesDescription,
                  value: MessageTimes.shown.value,
                  onChanged: _selectMessageTimes,
                ),
                SettingsSwitchRow(
                  label: l10n.appearanceSettingsReplyImageBranding,
                  description:
                      l10n.appearanceSettingsReplyImageBrandingDescription,
                  value: ReplyImageBranding.shown.value,
                  onChanged: _selectReplyImageBranding,
                ),
                SettingsRow(
                  label: l10n.appearanceSettingsEditDetail,
                  description: l10n.appearanceSettingsEditDetailDescription,
                  trailing: SettingsDropdown(
                    current: editDetailShown,
                    width: 220,
                    semanticLabel: l10n.appearanceSettingsEditDetailLabel(
                      editDetailShown,
                    ),
                    entries: () => ideMenuGroups([
                      [
                        for (final detail in EditDetail.values)
                          IdeMenuAction(
                            _editDetailName(context, detail),
                            checked: detail == EditDetail.current.value,
                            onSelected: () => _selectEditDetail(detail),
                          ),
                      ],
                    ]),
                  ),
                ),
                SettingsSwitchRow(
                  label: l10n.appearanceSettingsVerboseSteps,
                  description: l10n.appearanceSettingsVerboseStepsDescription,
                  value: ChatVerboseSteps.enabled.value,
                  onChanged: _selectVerboseSteps,
                ),
                SettingsRow(
                  label: l10n.appearanceSettingsReplyScroll,
                  description: l10n.appearanceSettingsReplyScrollDescription,
                  trailing: SettingsDropdown(
                    current: replyScrollShown,
                    width: 220,
                    semanticLabel: l10n.appearanceSettingsReplyScrollLabel(
                      replyScrollShown,
                    ),
                    entries: () => ideMenuGroups([
                      [
                        for (final choice in ReplyScroll.values)
                          IdeMenuAction(
                            _replyScrollName(context, choice),
                            checked: choice == ReplyScroll.current.value,
                            onSelected: () => _selectReplyScroll(choice),
                          ),
                      ],
                    ]),
                  ),
                ),
                SettingsSwitchRow(
                  label: l10n.appearanceSettingsMinimap,
                  description: l10n.appearanceSettingsMinimapDescription,
                  value: ChatMinimap.enabled.value,
                  onChanged: _selectMinimap,
                ),
                if (ChatMinimap.enabled.value)
                  SettingsRow(
                    label: l10n.appearanceSettingsMinimapSide,
                    description: l10n.appearanceSettingsMinimapSideDescription,
                    trailing: SettingsDropdown(
                      current: minimapSideShown,
                      width: 220,
                      semanticLabel: l10n.appearanceSettingsMinimapSideLabel(
                        minimapSideShown,
                      ),
                      entries: () => ideMenuGroups([
                        [
                          for (final side in ChatMinimapSide.values)
                            IdeMenuAction(
                              _minimapSideName(context, side),
                              checked: side == ChatMinimap.side.value,
                              onSelected: () => _selectMinimapSide(side),
                            ),
                        ],
                      ]),
                    ),
                  ),
                if (ChatMinimap.enabled.value)
                  SettingsRow(
                    label: l10n.appearanceSettingsMinimapGlass,
                    description: l10n.appearanceSettingsMinimapGlassDescription,
                    trailing: SettingsSlider(
                      step: ChatMinimap.glassSteps.indexOf(glass),
                      count: ChatMinimap.glassSteps.length,
                      label: glassShown,
                      semanticLabel: l10n.appearanceSettingsMinimapGlassLabel(
                        glassShown,
                      ),
                      onChanged: (step) =>
                          _selectMinimapGlass(ChatMinimap.glassSteps[step]),
                    ),
                  ),
                if (ChatMinimap.enabled.value)
                  SettingsRow(
                    label: l10n.appearanceSettingsMinimapElasticity,
                    description:
                        l10n.appearanceSettingsMinimapElasticityDescription,
                    trailing: SettingsSlider(
                      step: ChatMinimap.elasticity.value.index,
                      count: ChatMinimapElasticity.values.length,
                      label: elasticityShown,
                      semanticLabel: l10n
                          .appearanceSettingsMinimapElasticityLabel(
                            elasticityShown,
                          ),
                      onChanged: (step) => _selectMinimapElasticity(
                        ChatMinimapElasticity.values[step],
                      ),
                    ),
                  ),
                if (ChatMinimap.enabled.value)
                  SettingsRow(
                    label: l10n.appearanceSettingsMarkedMessageHue,
                    description:
                        l10n.appearanceSettingsMarkedMessageHueDescription,
                    trailing: SettingsDropdown(
                      current: markedHueShown,
                      width: 220,
                      semanticLabel: l10n
                          .appearanceSettingsMarkedMessageHueLabel(
                            markedHueShown,
                          ),
                      entries: () => ideMenuGroups([
                        [
                          for (final hue in MarkedMessageHue.values)
                            IdeMenuAction(
                              _markedHueName(context, hue),
                              checked: hue == MarkedMessageHue.current.value,
                              onSelected: () => _selectMarkedHue(hue),
                            ),
                        ],
                      ]),
                    ),
                  ),
              ],
            ),
            SettingsCard(
              children: [
                ..._loaderRows(
                  context,
                  PixelLoaderRole.agent,
                  label: l10n.appearanceSettingsAgentLoader,
                  description: l10n.appearanceSettingsAgentLoaderDescription,
                ),
                ..._loaderRows(
                  context,
                  PixelLoaderRole.subagent,
                  label: l10n.appearanceSettingsSubagentLoader,
                  description: l10n.appearanceSettingsSubagentLoaderDescription,
                ),
              ],
            ),
            SettingsCard(
              children: [
                if (WindowBlur.available)
                  SettingsSwitchRow(
                    label: l10n.appearanceSettingsWindowBlur,
                    description: l10n.appearanceSettingsWindowBlurDescription,
                    value: WindowBlur.enabled.value,
                    onChanged: _selectWindowBlur,
                  ),
                SettingsSwitchRow(
                  label: l10n.appearanceSettingsSidebarTimes,
                  description: l10n.appearanceSettingsSidebarTimesDescription,
                  value: SidebarTimes.shown.value,
                  onChanged: _selectSidebarTimes,
                ),
              ],
            ),
            SettingsCard(
              children: [
                SettingsRow(
                  label: l10n.appearanceSettingsCodeFont,
                  description: l10n.appearanceSettingsCodeFontDescription,
                  below: [
                    SettingsTextField(
                      value: listEquals(families, CodeFont.defaultFamilies)
                          ? ''
                          : families.join(', '),
                      hint: CodeFont.defaultFamilies.join(', '),
                      semanticLabel: l10n.appearanceSettingsCodeFontField,
                      width: 360,
                      onSubmitted: (text) =>
                          _selectFamilies(CodeFont.parseFamilies(text)),
                    ),
                  ],
                  trailing: SettingsDropdown(
                    current: _familyName(context, families),
                    width: 220,
                    semanticLabel: l10n.appearanceSettingsCodeFontLabel(
                      _familyName(context, families),
                    ),
                    entries: () {
                      // On Linux, what it offers loaded ahead of a pick.
                      unawaited(LinuxCodeFonts.preloadPresets());
                      return ideMenuGroups([
                        [
                          IdeMenuAction(
                            l10n.appearanceSettingsCodeFontDefault,
                            checked: listEquals(
                              families,
                              CodeFont.defaultFamilies,
                            ),
                            onSelected: () =>
                                _selectFamilies(CodeFont.defaultFamilies),
                          ),
                          for (final name in CodeFont.familyPresets)
                            IdeMenuAction(
                              name,
                              checked: listEquals(families, _presetOf(name)),
                              onSelected: () =>
                                  _selectFamilies(_presetOf(name)),
                            ),
                        ],
                      ]);
                    },
                  ),
                ),
                // Not const: it must redraw as the font, size or ligatures
                // change.
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: _CodeFontPreview(),
                ),
                SettingsRow(
                  label: l10n.appearanceSettingsCodeSize,
                  description: l10n.appearanceSettingsCodeSizeDescription,
                  trailing: SettingsSlider(
                    step: sizeStep,
                    count: CodeFont.sizeSteps.length,
                    label: sizeShown,
                    semanticLabel: l10n.appearanceSettingsCodeSizeLabel(
                      sizeShown,
                    ),
                    onChanged: (step) => _selectSize(CodeFont.sizeSteps[step]),
                  ),
                ),
                SettingsSwitchRow(
                  label: l10n.appearanceSettingsLigatures,
                  description: l10n.appearanceSettingsLigaturesDescription,
                  value: CodeFont.ligatures.value,
                  onChanged: _selectLigatures,
                ),
                SettingsSwitchRow(
                  label: l10n.appearanceSettingsWordWrap,
                  description: l10n.appearanceSettingsWordWrapDescription,
                  value: EditorWordWrap.on.value,
                  onChanged: EditorWordWrap.set,
                ),
                SettingsSwitchRow(
                  label: l10n.appearanceSettingsCodeMinimap,
                  description: l10n.appearanceSettingsCodeMinimapDescription,
                  value: EditorMinimap.on.value,
                  onChanged: EditorMinimap.set,
                ),
                SettingsRow(
                  label: l10n.appearanceSettingsUiScale,
                  description: l10n.appearanceSettingsUiScaleDescription,
                  trailing: SettingsSlider(
                    step: uiScaleStep,
                    count: CodeFont.maxUiScale - CodeFont.minUiScale + 1,
                    label: '$uiScaleShown%',
                    semanticLabel: l10n.appearanceSettingsUiScaleLabel(
                      uiScaleShown,
                    ),
                    onChanged: (step) =>
                        _selectUiScale(CodeFont.minUiScale + step),
                  ),
                ),
                SettingsRow(
                  label: l10n.appearanceSettingsTerminalSize,
                  description: l10n.appearanceSettingsTerminalSizeDescription,
                  trailing: SettingsDropdown(
                    current: terminalSizeShown,
                    width: 220,
                    semanticLabel: l10n.appearanceSettingsTerminalSizeLabel(
                      terminalSizeShown,
                    ),
                    entries: () => ideMenuGroups([
                      [
                        IdeMenuAction(
                          l10n.appearanceSettingsTerminalSizeFollow,
                          checked: terminalSize == null,
                          onSelected: () => _selectTerminalSize(null),
                        ),
                        IdeMenuAction(
                          l10n.appearanceSettingsTerminalSizeCustom,
                          checked: terminalSize != null,
                          onSelected: () {
                            if (terminalSize != null) return;
                            _selectTerminalSize(_followedTerminalSize());
                          },
                        ),
                      ],
                    ]),
                  ),
                ),
                if (terminalSize != null)
                  SettingsRow(
                    label: l10n.appearanceSettingsTerminalSizeValue,
                    trailing: SettingsSlider(
                      step: _nearest(CodeFont.sizeSteps, terminalSize),
                      count: CodeFont.sizeSteps.length,
                      label: '${terminalSize.round()}',
                      semanticLabel: l10n.appearanceSettingsTerminalSizeLabel(
                        '${terminalSize.round()}',
                      ),
                      onChanged: (step) =>
                          _selectTerminalSize(CodeFont.sizeSteps[step]),
                    ),
                  ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: _TerminalFontPreview(),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// A shell session in the terminal's colors, drawn as the terminal draws
/// text (its font, without ligatures, at its size), so the size can be seen
/// before a terminal is opened.
class _TerminalFontPreview extends StatelessWidget {
  const _TerminalFontPreview();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        terminalColorTheme,
        CodeFont.families,
        LinuxCodeFonts.resolved,
        CodeFont.terminalSize,
      ]),
      builder: (context, _) {
        final colors = terminalColorTheme.value;
        final ansi = colors.ansi;
        // Scaled here as the terminal scales it, so not again by the text.
        final size = vscodeTerminalFontSize(
          MediaQuery.textScalerOf(context),
          SystemTextScale.maybeOf(context),
        );
        TextSpan span(String text, [Color? color]) => TextSpan(
          text: text,
          style: TextStyle(color: color),
        );
        List<TextSpan> prompt(String command) => [
          span('~/app ', ansi[4]),
          span('main ', ansi[5]),
          span('❯ ', ansi[2]),
          span('$command\n'),
        ];
        return DecoratedBox(
          decoration: BoxDecoration(
            color: colors.background,
            borderRadius: BorderRadius.circular(8),
            border: ThemeSurfaceStyle.subtleOutlineBorder(
              context,
              fallback: AppColors.partBorder,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text.rich(
              TextSpan(
                children: [
                  ...prompt('ls'),
                  span('README.md  '),
                  span('lib', ansi[12]),
                  span('  pubspec.yaml  '),
                  span('test', ansi[12]),
                  span('\n'),
                  ...prompt('git status -s'),
                  span(' M', ansi[1]),
                  span(' lib/main.dart\n'),
                  span('??', ansi[1]),
                  span(' lib/terminal.dart'),
                ],
              ),
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                color: colors.foreground,
                fontFamily: AppFonts.mono,
                fontFamilyFallback: AppFonts.monoFallbacks,
                fontSize: size,
                height: 1.2,
                // The terminal draws a cell at a time: no ligatures.
                fontFeatures: const [
                  FontFeature.disable('liga'),
                  FontFeature.disable('calt'),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A sample of TypeScript in the IDE's editor, highlighted, read-only: it is
/// drawn in the code font as it is set (family, size, ligatures), so the
/// choice can be seen before it is used.
class _CodeFontPreview extends StatefulWidget {
  const _CodeFontPreview();

  @override
  State<_CodeFontPreview> createState() => _CodeFontPreviewState();
}

class _CodeFontPreviewState extends State<_CodeFontPreview> {
  static const _sample = '''
type Point = { x: number; y: number };
const add = (a: Point, b: Point): Point =>
  ({ x: a.x + b.x, y: a.y + b.y });
if (add(p, q).x >= 0 && p !== q) {
  return items ?? [];
}''';

  // The document is handed in, so it is disposed here, not by the controller.
  final _document = EditorDocumentModel(_sample);
  late final _text = EditorSurfaceController(document: _document);

  @override
  void dispose() {
    _text.dispose();
    _document.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // As tall as the sample at the code's size, so there is nothing to scroll.
    final lines = '\n'.allMatches(_sample).length + 1;
    return SizedBox(
      height: lines * CodeFont.sized(13) * 1.45 + 16,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: ThemeSurfaceStyle.subtleOutlineBorder(
            context,
            fallback: AppColors.partBorder,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: IdeCodeEditor(
            controller: _text,
            path: 'preview.ts',
            readOnly: true,
            bare: true,
          ),
        ),
      ),
    );
  }
}
