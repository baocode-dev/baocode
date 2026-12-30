import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../bash_exe/bao_bash.dart';
import '../../bash_exe/bao_bash_view.dart';
import '../../ide/editor_preview.dart';
import '../../ide/explorer_compact_folders.dart';
import '../../ide/explorer_excludes.dart';
import '../../ide/file_encoding.dart';
import '../../ide/file_service.dart' show TextEncodings;
import '../../ide/git/commit_message.dart' show CommitMessagePromptSetting;
import '../../ide/git/git_repository.dart' show GitAutoFetchSetting;
import '../../ide/terminal/terminal_clipboard.dart'
    show TerminalCopyOnSelection;
import '../../ide/ide_button.dart';
import '../../ide/ide_input.dart';
import '../../ide/ide_menu.dart';
import '../../ide/ide_notifications.dart' show IdeSeverity;
import '../../kernel/claude_code/claude_core_setting.dart';
import '../../kernel/claude_code/claude_path_setting.dart';
import '../../kernel/commit_attribution.dart';
import '../../kernel/prompt_suggestions.dart';
import '../../chat/auto_keep_changes_setting.dart';
import '../../chat/side_panel/session_panel_isolation_setting.dart';
import '../../chat/composer/composer_polish.dart' show ComposerPolishSetting;
import '../../chat/rewind_files_setting.dart';
import '../../chat/widgets/turn_footer.dart' show LiveTurnStatsSetting;
import '../../kernel/queued_messages.dart';
import '../../keybindings/chat_keybindings.dart' show ComposerSendShortcut;
import '../../l10n/l10n.dart';
import '../../platform/app_platform.dart';
import '../../platform/context_menu.dart';
import '../../platform/shell_command.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../../tips/feature_tips_controller.dart';
import '../../tips/feature_tips_view.dart';
import '../../window/window_settings.dart';
import '../../workspace/main_window.dart';
import '../../workspace/session_tools.dart';
import '../shell_command_actions.dart';
import '../user_settings.dart';
import 'settings_dropdown.dart';
import 'settings_widgets.dart';

/// Settings → General: what the app shows at launch
/// (`workbench.mainWindow`), where the IDE opens and how its windows open,
/// come back and close (`window.*`), who the commits and pull requests
/// agents write credit (`chat.commitAttribution` in settings.json), when a
/// message sent while the agent works is taken up (`chat.queuedMessages`),
/// whether the next prompt is suggested after each turn
/// (`chat.promptSuggestions`), how the composer sends messages
/// (`chat.composer.sendShortcut`), whether the composer has its Polish button
/// (`chat.composer.polish`), whether the turn under way shows its time,
/// speed and tokens (`chat.liveTurnStats`), the Claude Code to run
/// (`claudeCode.path`), BaoCode Bash on Windows, the `code` shell command, and Open with BaoCode in Finder's or
/// Explorer's context menu. A choice is written at once; the default is not
/// written.
class GeneralSettingsPage extends StatelessWidget {
  const GeneralSettingsPage({
    super.key,
    this.settings,
    this.tips,
    this.claudeStatus,
    this.bash,
    this.installActions,
  });

  /// settings.json; none under test, where choices are not kept.
  final UserSettings? settings;

  /// The Claude Code that runs now ([localClaudeStatus]); none under
  /// test and on the web, where the path is not shown.
  final Future<LocalClaudeStatus?> Function()? claudeStatus;

  /// BaoCode Bash, where it is offered (Windows); none under test.
  final BaoBash? bash;

  /// The feature tips: those not on yet are listed first.
  final FeatureTipsController? tips;

  /// Persisted state for install/uninstall actions on this page (`code` shell
  /// command and system context menu) across settings section switches.
  final GeneralInstallActionsController? installActions;

  static String attributionName(BuildContext context, CommitAttribution value) {
    final l10n = context.l10n;
    return switch (value) {
      CommitAttribution.baocode => 'BaoCode',
      CommitAttribution.agent => l10n.generalSettingsAttributionAgent,
      CommitAttribution.none => l10n.generalSettingsAttributionNone,
    };
  }

  static String _attributionDetail(
    BuildContext context,
    CommitAttribution value,
  ) {
    final l10n = context.l10n;
    return switch (value) {
      CommitAttribution.baocode => CommitAttribution.baoCodeCommit,
      CommitAttribution.agent => l10n.generalSettingsAttributionAgentDetail,
      CommitAttribution.none => l10n.generalSettingsAttributionNoneDetail,
    };
  }

  static String mainWindowName(BuildContext context, MainWindow value) {
    final l10n = context.l10n;
    return switch (value) {
      MainWindow.chat => l10n.generalSettingsMainWindowChat,
      MainWindow.ide => l10n.generalSettingsMainWindowIde,
      MainWindow.last => l10n.generalSettingsMainWindowLast,
    };
  }

  void _select(CommitAttribution value) => _write(
    CommitAttribution.settingKey,
    value == CommitAttribution.fallback ? null : value.name,
  );

  void _selectMainWindow(MainWindow value) => _write(
    MainWindow.settingKey,
    value == MainWindow.fallback ? null : value.name,
  );

  /// The `window.*` settings' rows: each its label, description, and
  /// values (the first the default) as settings.json has them and named.
  List<Widget> _windowRows(BuildContext context) {
    final l10n = context.l10n;
    // VS Code's `default` is `off`'s, so not a choice of its own.
    final open = {
      OpenInNewWindow.off.setting: l10n.generalSettingsOpenOff,
      OpenInNewWindow.on.setting: l10n.generalSettingsOpenOn,
    };
    return [
      _choiceRow(
        context,
        key: WindowSettings.ideWindowsKey,
        label: l10n.generalSettingsIdeWindows,
        description: l10n.generalSettingsIdeWindowsDescription,
        values: {
          IdeWindows.mainWindow.name: l10n.generalSettingsIdeWindowsMain,
          IdeWindows.separate.name: l10n.generalSettingsIdeWindowsSeparate,
        },
      ),
      _choiceRow(
        context,
        key: WindowSettings.openFoldersKey,
        label: l10n.generalSettingsOpenFolders,
        description: l10n.generalSettingsOpenFoldersDescription,
        values: open,
      ),
      _choiceRow(
        context,
        key: WindowSettings.openFilesKey,
        label: l10n.generalSettingsOpenFiles,
        description: l10n.generalSettingsOpenFilesDescription,
        values: open,
      ),
      _choiceRow(
        context,
        key: WindowSettings.restoreWindowsKey,
        label: l10n.generalSettingsRestoreWindows,
        description: l10n.generalSettingsRestoreWindowsDescription,
        values: {
          RestoreWindows.one.name: l10n.generalSettingsRestoreOne,
          RestoreWindows.all.name: l10n.generalSettingsRestoreAll,
          RestoreWindows.folders.name: l10n.generalSettingsRestoreFolders,
          RestoreWindows.none.name: l10n.generalSettingsRestoreNone,
        },
      ),
      _choiceRow(
        context,
        key: WindowSettings.newWindowDimensionsKey,
        label: l10n.generalSettingsNewWindowDimensions,
        description: l10n.generalSettingsNewWindowDimensionsDescription,
        values: {
          NewWindowDimensions.defaultSize.setting:
              l10n.generalSettingsDimensionsDefault,
          NewWindowDimensions.inherit.setting:
              l10n.generalSettingsDimensionsInherit,
          NewWindowDimensions.maximized.setting:
              l10n.generalSettingsDimensionsMaximized,
          NewWindowDimensions.fullscreen.setting:
              l10n.generalSettingsDimensionsFullscreen,
        },
      ),
      _choiceRow(
        context,
        key: WindowSettings.confirmBeforeCloseKey,
        label: l10n.generalSettingsConfirmBeforeClose,
        description: l10n.generalSettingsConfirmBeforeCloseDescription,
        values: {
          ConfirmBeforeClose.never.name: l10n.generalSettingsConfirmNever,
          ConfirmBeforeClose.keyboardOnly.name:
              l10n.generalSettingsConfirmKeyboard,
          ConfirmBeforeClose.always.name: l10n.generalSettingsConfirmAlways,
        },
      ),
    ];
  }

  Widget _choiceRow(
    BuildContext context, {
    required String key,
    required String label,
    required String description,
    required Map<String, String> values,
    String? fallback,
  }) {
    // A fallback given may change (e.g. as an install is found): the
    // choice is then kept as made, whichever it is.
    final keep = fallback != null;
    fallback ??= values.keys.first;
    final setting = settings?[key];
    final current = values.containsKey(setting) ? setting as String : fallback;
    final shown = values[current]!;
    return SettingsRow(
      label: label,
      description: description,
      trailing: SettingsDropdown(
        current: shown,
        semanticLabel: context.l10n.generalSettingsWindowLabel(label, shown),
        entries: () => [
          for (final MapEntry(key: value, value: name) in values.entries)
            IdeMenuAction(
              name,
              checked: value == current,
              onSelected: () =>
                  _write(key, !keep && value == fallback ? null : value),
            ),
        ],
      ),
    );
  }

  static const _autoFetchChoices = [
    Duration.zero,
    Duration(minutes: 1),
    Duration(minutes: 3),
    Duration(minutes: 5),
    Duration(minutes: 10),
  ];

  static String _autoFetchLabel(BuildContext context, Duration interval) {
    final l10n = context.l10n;
    if (interval <= Duration.zero) return l10n.gitAutoFetchOff;
    if (interval.inSeconds % 60 == 0) {
      return l10n.gitAutoFetchMinutes(interval.inMinutes);
    }
    return l10n.gitAutoFetchSeconds(interval.inSeconds);
  }

  Widget _gitAutoFetchRow(BuildContext context) {
    final l10n = context.l10n;
    final current = GitAutoFetchSetting.parse(
      settings?[GitAutoFetchSetting.settingKey],
    );
    final shown = _autoFetchLabel(context, current);
    return SettingsRow(
      label: l10n.gitAutoFetchSetting,
      description: l10n.gitAutoFetchSettingDescription,
      trailing: SettingsDropdown(
        current: shown,
        semanticLabel: l10n.generalSettingsWindowLabel(
          l10n.gitAutoFetchSetting,
          shown,
        ),
        entries: () => [
          for (final choice in _autoFetchChoices)
            IdeMenuAction(
              _autoFetchLabel(context, choice),
              checked: choice == current,
              onSelected: () => _write(
                GitAutoFetchSetting.settingKey,
                GitAutoFetchSetting.setting(choice),
              ),
            ),
        ],
      ),
    );
  }

  void _write(String key, Object? value) {
    final settings = this.settings;
    if (settings == null) return;
    unawaited(
      settings.update(key, value).catchError((Object error) {
        // A settings file that does not parse is left as it is; its
        // error is shown.
        debugPrint('$key not kept: $error');
      }),
    );
  }

  /// The explorer's exclusions as a list for
  /// [IdeExplorerExcludes.settingKey]: the comma-separated patterns typed
  /// in the field, trimmed; null (the setting removed) when there are none.
  @visibleForTesting
  static List<String>? excludePatterns(String value) {
    final patterns = [
      for (final part in splitPatterns(value))
        if (part.trim().isNotEmpty) part.trim(),
    ];
    return patterns.isEmpty ? null : patterns;
  }

  /// [value] split at its commas, but not those in a glob's `{a,b}` or
  /// `[…]`: `*.{log,tmp}` is one pattern.
  @visibleForTesting
  static List<String> splitPatterns(String value) {
    final parts = <String>[];
    final part = StringBuffer();
    var braces = 0;
    var brackets = false;
    for (final char in value.split('')) {
      switch (char) {
        case '[' when !brackets:
          brackets = true;
        case ']' when brackets:
          brackets = false;
        case '{' when !brackets:
          braces++;
        case '}' when !brackets && braces > 0:
          braces--;
        case ',' when braces == 0 && !brackets:
          parts.add('$part');
          part.clear();
          continue;
      }
      part.write(char);
    }
    parts.add('$part');
    return parts;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final settings = this.settings;
    return ListenableBuilder(
      listenable: Listenable.merge([
        ?settings,
        TerminalCopyOnSelection.on,
        ExplorerCompactFolders.on,
        EditorPreview.on,
        FileEncodingSettings.defaultEncoding,
        FileEncodingSettings.autoGuess,
      ]),
      builder: (context, _) {
        final current = CommitAttribution.parse(
          settings?[CommitAttribution.settingKey],
        );
        final name = attributionName(context, current);
        final detail = _attributionDetail(context, current);
        final mainWindow = MainWindow.parse(settings?[MainWindow.settingKey]);
        final mainWindowShown = mainWindowName(context, mainWindow);
        return SettingsPage(
          title: l10n.generalSettingsTitle,
          children: [
            if (tips case final tips?)
              FeatureTipsSettingsList(
                controller: tips,
                builder: (context, rows) => SettingsGroup(
                  title: l10n.tipsSettingsTitle,
                  description: l10n.tipsSettingsDescription,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
                      child: Column(children: rows),
                    ),
                  ],
                ),
              ),
            SettingsCard(
              children: [
                SettingsRow(
                  label: l10n.generalSettingsMainWindow,
                  description: l10n.generalSettingsMainWindowDescription,
                  trailing: SettingsDropdown(
                    current: mainWindowShown,
                    semanticLabel: l10n.generalSettingsMainWindowLabel(
                      mainWindowShown,
                    ),
                    entries: () => [
                      for (final value in MainWindow.values)
                        IdeMenuAction(
                          mainWindowName(context, value),
                          checked: value == mainWindow,
                          onSelected: () => _selectMainWindow(value),
                        ),
                    ],
                  ),
                ),
                SettingsRow(
                  label: l10n.generalSettingsCommitAttribution,
                  description: l10n.generalSettingsCommitAttributionDescription,
                  below: [
                    SelectableText(
                      detail,
                      style: current == CommitAttribution.baocode
                          ? SettingsText.path
                          : SettingsText.description,
                    ),
                  ],
                  trailing: SettingsDropdown(
                    current: name,
                    semanticLabel: l10n.generalSettingsCommitAttributionLabel(
                      name,
                    ),
                    entries: () => [
                      for (final value in CommitAttribution.values)
                        IdeMenuAction(
                          attributionName(context, value),
                          checked: value == current,
                          onSelected: () => _select(value),
                        ),
                    ],
                  ),
                ),
                _choiceRow(
                  context,
                  key: QueuedMessages.settingKey,
                  label: l10n.generalSettingsQueuedMessages,
                  description: l10n.generalSettingsQueuedMessagesDescription,
                  values: {
                    QueuedMessages.afterTurn.name:
                        l10n.generalSettingsQueuedAfterTurn,
                    QueuedMessages.duringTurn.name:
                        l10n.generalSettingsQueuedDuringTurn,
                  },
                ),
                _choiceRow(
                  context,
                  key: RewindFilesSetting.settingKey,
                  label: l10n.generalSettingsRewindFiles,
                  description: l10n.generalSettingsRewindFilesDescription,
                  values: {
                    RewindFilesSetting.ask.name: l10n.generalSettingsRewindAsk,
                    RewindFilesSetting.revert.name:
                        l10n.generalSettingsRewindRevert,
                    RewindFilesSetting.keep.name:
                        l10n.generalSettingsRewindKeep,
                  },
                ),
                SettingsSwitchRow(
                  label: l10n.generalSettingsAutoKeepChanges,
                  description: l10n.generalSettingsAutoKeepChangesDescription,
                  value: AutoKeepChangesSetting.enabled(
                    settings?[AutoKeepChangesSetting.settingKey],
                  ),
                  onChanged: (on) => _write(
                    AutoKeepChangesSetting.settingKey,
                    on ? AutoKeepChangesSetting.on : null,
                  ),
                ),
                SettingsRow(
                  label: l10n.generalSettingsComposerSendShortcut,
                  description:
                      l10n.generalSettingsComposerSendShortcutDescription,
                  trailing: SettingsSegmented<ComposerSendShortcut>(
                    value: ComposerSendShortcut.fromSetting(
                      settings?[ComposerSendShortcut.settingKey],
                    ),
                    options: [
                      (
                        value: ComposerSendShortcut.enter,
                        label: l10n.generalSettingsComposerSendEnter,
                      ),
                      (
                        value: ComposerSendShortcut.ctrlEnter,
                        label: AppPlatform.isMacOS
                            ? l10n.generalSettingsComposerSendCmdEnter
                            : l10n.generalSettingsComposerSendCtrlEnter,
                      ),
                    ],
                    onChanged: (value) => _write(
                      ComposerSendShortcut.settingKey,
                      value == ComposerSendShortcut.enter ? null : value.name,
                    ),
                  ),
                ),
                SettingsSwitchRow(
                  label: l10n.generalSettingsPromptSuggestions,
                  description: l10n.generalSettingsPromptSuggestionsDescription,
                  value: PromptSuggestions.enabled(
                    settings?[PromptSuggestions.settingKey],
                  ),
                  onChanged: (on) => _write(
                    PromptSuggestions.settingKey,
                    on ? null : PromptSuggestions.off,
                  ),
                ),
                SettingsSwitchRow(
                  label: l10n.generalSettingsSessionTools,
                  description: l10n.generalSettingsSessionToolsDescription,
                  value: SessionToolsSetting.enabled(
                    settings?[SessionToolsSetting.settingKey],
                  ),
                  onChanged: (on) => _write(
                    SessionToolsSetting.settingKey,
                    on ? null : SessionToolsSetting.off,
                  ),
                ),
                SettingsSwitchRow(
                  label: l10n.generalSettingsComposerPolish,
                  description: l10n.generalSettingsComposerPolishDescription,
                  value: ComposerPolishSetting.enabled(
                    settings?[ComposerPolishSetting.settingKey],
                  ),
                  onChanged: (on) => _write(
                    ComposerPolishSetting.settingKey,
                    on ? null : ComposerPolishSetting.off,
                  ),
                ),
                SettingsSwitchRow(
                  label: l10n.generalSettingsLiveTurnStats,
                  description: l10n.generalSettingsLiveTurnStatsDescription,
                  value: LiveTurnStatsSetting.enabled(
                    settings?[LiveTurnStatsSetting.settingKey],
                  ),
                  onChanged: (on) => _write(
                    LiveTurnStatsSetting.settingKey,
                    on ? null : LiveTurnStatsSetting.off,
                  ),
                ),
                SettingsSwitchRow(
                  label: l10n.generalSettingsIsolatePanelVisibility,
                  description:
                      l10n.generalSettingsIsolatePanelVisibilityDescription,
                  value: SessionPanelIsolationSetting.enabled(
                    settings?[SessionPanelIsolationSetting.settingKey],
                  ),
                  onChanged: (on) => _write(
                    SessionPanelIsolationSetting.settingKey,
                    on ? SessionPanelIsolationSetting.on : null,
                  ),
                ),
              ],
            ),
            if (claudeStatus case final claudeStatus? when !kIsWeb)
              SettingsGroup(
                title: 'Claude Code',
                children: [
                  SettingsCard(
                    children: [
                      _choiceRow(
                        context,
                        key: ClaudeCore.settingKey,
                        label: l10n.generalSettingsClaudeCore,
                        description: l10n.generalSettingsClaudeCoreDescription,
                        values: {
                          ClaudeCore.cli.name:
                              l10n.generalSettingsClaudeCoreCli,
                          ClaudeCore.builtin.name:
                              l10n.generalSettingsClaudeCoreBuiltin,
                        },
                        fallback: ClaudeCore.fallback.name,
                      ),
                      _ClaudePathSetting(
                        path: ClaudePathSetting.parse(
                          settings?[ClaudePathSetting.settingKey],
                        ),
                        status: claudeStatus,
                        onChanged: (path) => _write(
                          ClaudePathSetting.settingKey,
                          path.isEmpty ? null : path,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            if (bash case final bash?)
              SettingsGroup(
                title: l10n.generalSettingsCommandLine,
                children: [CommandLineSettings(bash: bash)],
              ),
            SettingsGroup(
              title: l10n.generalSettingsWindows,
              children: _windowRows(context),
            ),
            SettingsGroup(
              title: l10n.generalSettingsIde,
              children: [
                SettingsCard(
                  children: [
                    SettingsRow(
                      label: l10n.explorerExcludeSetting,
                      description: l10n.explorerExcludeSettingDescription,
                      trailing: SettingsTextField(
                        value: IdeExplorerExcludes.parse(
                          settings?[IdeExplorerExcludes.settingKey],
                        ).patterns.join(', '),
                        width: 260,
                        hint: l10n.explorerExcludeSettingPlaceholder,
                        semanticLabel: l10n.explorerExcludeSetting,
                        onSubmitted: (value) => _write(
                          IdeExplorerExcludes.settingKey,
                          excludePatterns(value),
                        ),
                      ),
                    ),
                    SettingsSwitchRow(
                      label: l10n.explorerCompactFoldersSetting,
                      description:
                          l10n.explorerCompactFoldersSettingDescription,
                      value: ExplorerCompactFolders.on.value,
                      onChanged: (on) {
                        ExplorerCompactFolders.on.value = on;
                        if (settings != null) {
                          _write(
                            ExplorerCompactFolders.settingKey,
                            ExplorerCompactFolders.setting(on),
                          );
                        } else {
                          ExplorerCompactFolders.set(on);
                        }
                      },
                    ),
                    SettingsSwitchRow(
                      label: l10n.editorPreviewSetting,
                      description: l10n.editorPreviewSettingDescription,
                      value: EditorPreview.on.value,
                      onChanged: (on) {
                        EditorPreview.on.value = on;
                        if (settings != null) {
                          _write(
                            EditorPreview.settingKey,
                            EditorPreview.setting(on),
                          );
                        } else {
                          EditorPreview.set(on);
                        }
                      },
                    ),
                    _gitAutoFetchRow(context),
                    Builder(
                      builder: (context) {
                        final currentEncoding = settings != null
                            ? FileEncodingSettings.parseEncoding(
                                settings[FileEncodingSettings.encodingKey],
                              )
                            : FileEncodingSettings.defaultEncoding.value;
                        final encodingLabel = TextEncodings.labelLongOf(
                          currentEncoding,
                        );
                        return SettingsRow(
                          label: l10n.generalSettingsFileEncoding,
                          description:
                              l10n.generalSettingsFileEncodingDescription,
                          trailing: SettingsDropdown(
                            current: encodingLabel,
                            width: 240,
                            semanticLabel: l10n
                                .generalSettingsFileEncodingLabel(
                                  encodingLabel,
                                ),
                            entries: () => [
                              for (final info in TextEncodings.all)
                                IdeMenuAction(
                                  info.labelLong,
                                  checked: info.id == currentEncoding,
                                  onSelected: () {
                                    FileEncodingSettings.defaultEncoding.value =
                                        info.id;
                                    if (settings != null) {
                                      _write(
                                        FileEncodingSettings.encodingKey,
                                        info.id == TextEncodings.utf8Id
                                            ? null
                                            : info.id,
                                      );
                                    } else {
                                      FileEncodingSettings.setDefaultEncoding(
                                        info.id,
                                      );
                                    }
                                  },
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                    SettingsSwitchRow(
                      label: l10n.generalSettingsAutoGuessEncoding,
                      description:
                          l10n.generalSettingsAutoGuessEncodingDescription,
                      value: settings != null
                          ? FileEncodingSettings.parseAutoGuess(
                              settings[FileEncodingSettings.autoGuessKey],
                            )
                          : FileEncodingSettings.autoGuess.value,
                      onChanged: (on) {
                        FileEncodingSettings.autoGuess.value = on;
                        if (settings != null) {
                          _write(
                            FileEncodingSettings.autoGuessKey,
                            on ? null : false,
                          );
                        } else {
                          FileEncodingSettings.setAutoGuess(on);
                        }
                      },
                    ),
                    _GitCommitMessagePromptSetting(
                      value: CommitMessagePromptSetting.parse(
                        settings?[CommitMessagePromptSetting.settingKey],
                      ),
                      onSubmitted: (value) => _write(
                        CommitMessagePromptSetting.settingKey,
                        CommitMessagePromptSetting.setting(value),
                      ),
                    ),
                    SettingsSwitchRow(
                      label: l10n.terminalCopyOnSelectionSetting,
                      description:
                          l10n.terminalCopyOnSelectionSettingDescription,
                      value: TerminalCopyOnSelection.on.value,
                      onChanged: (on) {
                        TerminalCopyOnSelection.on.value = on;
                        if (settings != null) {
                          _write(
                            TerminalCopyOnSelection.settingKey,
                            TerminalCopyOnSelection.setting(on),
                          );
                        } else {
                          TerminalCopyOnSelection.set(on);
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
            if (ShellCommand.supported)
              SettingsCard(
                children: [_ShellCommandSetting(controller: installActions)],
              ),
            if (ContextMenu.supported)
              SettingsCard(
                children: [_ContextMenuSetting(controller: installActions)],
              ),
          ],
        );
      },
    );
  }
}

/// Persists in-flight status and last outcome for Settings → General system
/// integration install actions (`code` CLI command and Finder/Explorer context
/// menu) across Settings tab switches.
class GeneralInstallActionsController extends ChangeNotifier {
  ShellCommandStatus? shellStatus;
  bool shellInstalling = false;
  bool shellUninstalling = false;
  ShellCommandOutcome? shellOutcome;

  ContextMenuStatus? contextMenuStatus;
  bool contextMenuInstalling = false;
  bool contextMenuUninstalling = false;
  String? contextMenuError;

  bool _disposed = false;

  bool get shellBusy => shellInstalling || shellUninstalling;
  bool get contextMenuBusy => contextMenuInstalling || contextMenuUninstalling;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> refreshShellStatus() async {
    final status = await ShellCommand.status();
    shellStatus = status;
    _notify();
  }

  Future<void> runShellCommand(
    BuildContext context,
    Future<ShellCommandOutcome?> Function(BuildContext) action, {
    required bool installing,
  }) async {
    if (shellBusy) return;
    shellInstalling = installing;
    shellUninstalling = !installing;
    shellOutcome = null;
    _notify();
    try {
      shellOutcome = await action(context);
    } finally {
      shellInstalling = false;
      shellUninstalling = false;
      _notify();
    }
    await refreshShellStatus();
  }

  Future<void> refreshContextMenuStatus() async {
    ContextMenuStatus status;
    try {
      status = await ContextMenu.status();
    } on ContextMenuException catch (error) {
      status = ContextMenuStatus.off;
      contextMenuError = error.message;
    }
    contextMenuStatus = status;
    _notify();
  }

  Future<void> runContextMenu(
    Future<void> Function() action, {
    required bool installing,
  }) async {
    if (contextMenuBusy) return;
    contextMenuInstalling = installing;
    contextMenuUninstalling = !installing;
    contextMenuError = null;
    _notify();
    try {
      await action();
    } on ContextMenuException catch (failure) {
      contextMenuError = failure.message;
    } on Object catch (failure) {
      contextMenuError = '$failure';
    } finally {
      contextMenuInstalling = false;
      contextMenuUninstalling = false;
      _notify();
    }
    await refreshContextMenuStatus();
  }
}

/// Whether the `code` command is installed, and the buttons to install or
/// remove it; what that came to, under them.
class _ShellCommandSetting extends StatefulWidget {
  const _ShellCommandSetting({this.controller});

  final GeneralInstallActionsController? controller;

  @override
  State<_ShellCommandSetting> createState() => _ShellCommandSettingState();
}

class _ShellCommandSettingState extends State<_ShellCommandSetting> {
  late GeneralInstallActionsController _controller =
      widget.controller ?? GeneralInstallActionsController();
  late bool _ownsController = widget.controller == null;

  @override
  void initState() {
    super.initState();
    unawaited(_controller.refreshShellStatus());
  }

  @override
  void didUpdateWidget(_ShellCommandSetting oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      if (_ownsController) _controller.dispose();
      _controller = widget.controller ?? GeneralInstallActionsController();
      _ownsController = widget.controller == null;
      unawaited(_controller.refreshShellStatus());
    }
  }

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final l10n = context.l10n;
      final status = _controller.shellStatus;
      final outcome = _controller.shellOutcome;
      final busy = _controller.shellBusy;
      return SettingsRow(
        label: l10n.generalSettingsShellCommand,
        description: l10n.generalSettingsShellCommandDescription(
          ShellCommand.location,
        ),
        below: [
          if (status != null)
            Text(switch (status) {
              ShellCommandStatus.installed =>
                l10n.generalSettingsShellCommandInstalled,
              ShellCommandStatus.occupied =>
                l10n.generalSettingsShellCommandOccupied,
              _ => l10n.generalSettingsShellCommandNotInstalled,
            }, style: SettingsText.description),
          if (outcome != null)
            SelectableText(
              outcome.message,
              style: outcome.severity == IdeSeverity.error
                  ? SettingsText.description.copyWith(
                      color: themeColors['errorForeground'],
                    )
                  : SettingsText.description,
            ),
        ],
        trailing: SettingsButtons(
          children: [
            IdeButton(
              label: l10n.generalSettingsShellCommandInstall,
              spinning: _controller.shellInstalling,
              onPressed: busy || status == null
                  ? null
                  : () => unawaited(
                      _controller.runShellCommand(
                        context,
                        installShellCommand,
                        installing: true,
                      ),
                    ),
            ),
            IdeButton(
              label: l10n.generalSettingsShellCommandUninstall,
              secondary: true,
              spinning: _controller.shellUninstalling,
              onPressed: busy || status != ShellCommandStatus.installed
                  ? null
                  : () => unawaited(
                      _controller.runShellCommand(
                        context,
                        uninstallShellCommand,
                        installing: false,
                      ),
                    ),
            ),
          ],
        ),
      );
    },
  );
}

/// Whether Open with BaoCode and Open with Fast Ide are in the system's
/// context menu (see ContextMenu), and the buttons to turn them on or off
/// (and, on macOS, System Settings' extensions); what failed, under them.
class _ContextMenuSetting extends StatefulWidget {
  const _ContextMenuSetting({this.controller});

  final GeneralInstallActionsController? controller;

  @override
  State<_ContextMenuSetting> createState() => _ContextMenuSettingState();
}

class _ContextMenuSettingState extends State<_ContextMenuSetting> {
  late GeneralInstallActionsController _controller =
      widget.controller ?? GeneralInstallActionsController();
  late bool _ownsController = widget.controller == null;

  @override
  void initState() {
    super.initState();
    unawaited(_controller.refreshContextMenuStatus());
  }

  @override
  void didUpdateWidget(_ContextMenuSetting oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      if (_ownsController) _controller.dispose();
      _controller = widget.controller ?? GeneralInstallActionsController();
      _ownsController = widget.controller == null;
      unawaited(_controller.refreshContextMenuStatus());
    }
  }

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final l10n = context.l10n;
      final status = _controller.contextMenuStatus;
      final error = _controller.contextMenuError;
      final openSystemSettings = ContextMenu.openSystemSettings;
      final ready = !_controller.contextMenuBusy && status != null;
      return SettingsRow(
        label: AppPlatform.isMacOS
            ? l10n.generalSettingsContextMenuFinder
            : l10n.generalSettingsContextMenuExplorer,
        description: [
          l10n.generalSettingsContextMenuDescription,
          if (AppPlatform.isMacOS) l10n.generalSettingsContextMenuMacNote,
        ].join(' '),
        below: [
          if (status != null)
            Text(switch (status) {
              ContextMenuStatus.on => l10n.generalSettingsContextMenuOn,
              ContextMenuStatus.off => l10n.generalSettingsContextMenuOff,
              ContextMenuStatus.unsupported =>
                l10n.generalSettingsContextMenuUnsupported,
            }, style: SettingsText.description),
          if (error != null)
            SelectableText(
              l10n.generalSettingsContextMenuFailed(error),
              style: SettingsText.description.copyWith(
                color: themeColors['errorForeground'],
              ),
            ),
        ],
        trailing: SettingsButtons(
          children: [
            IdeButton(
              label: l10n.generalSettingsContextMenuTurnOn,
              spinning: _controller.contextMenuInstalling,
              onPressed: ready && status == ContextMenuStatus.off
                  ? () => unawaited(
                      _controller.runContextMenu(
                        () => ContextMenu.install((
                          agent: l10n.contextMenuOpenWith('BaoCode'),
                          ide: l10n.contextMenuOpenWith('Fast Ide'),
                        )),
                        installing: true,
                      ),
                    )
                  : null,
            ),
            IdeButton(
              label: l10n.generalSettingsContextMenuTurnOff,
              secondary: true,
              spinning: _controller.contextMenuUninstalling,
              onPressed: ready && status == ContextMenuStatus.on
                  ? () => unawaited(
                      _controller.runContextMenu(
                        ContextMenu.uninstall,
                        installing: false,
                      ),
                    )
                  : null,
            ),
            if (openSystemSettings != null)
              IdeButton(
                label: l10n.generalSettingsContextMenuSystemSettings,
                secondary: true,
                onPressed: () => unawaited(openSystemSettings()),
              ),
          ],
        ),
      );
    },
  );
}

/// The Claude Code to run: the path set (none for the newest found), and
/// under it the one that runs now, read again as the path changes.
class _ClaudePathSetting extends StatefulWidget {
  const _ClaudePathSetting({
    required this.path,
    required this.status,
    required this.onChanged,
  });

  final String? path;
  final Future<LocalClaudeStatus?> Function() status;
  final ValueChanged<String> onChanged;

  @override
  State<_ClaudePathSetting> createState() => _ClaudePathSettingState();
}

class _ClaudePathSettingState extends State<_ClaudePathSetting> {
  late Future<LocalClaudeStatus?> _status = widget.status();

  @override
  void didUpdateWidget(_ClaudePathSetting old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) _status = widget.status();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SettingsRow(
      label: l10n.claudePathSetting,
      description: l10n.claudePathSettingDescription,
      below: [
        FutureBuilder(
          future: _status,
          builder: (context, snapshot) {
            final (text, failed) = switch (snapshot.data) {
              _ when snapshot.connectionState != ConnectionState.done => (
                l10n.claudePathChecking,
                false,
              ),
              LocalClaudeFound(:final version?, downloaded: true) => (
                l10n.claudePathInUseDownloaded(version),
                false,
              ),
              LocalClaudeFound(:final path, :final version?) => (
                l10n.claudePathInUse(path, version),
                false,
              ),
              LocalClaudeFound(:final path) => (
                l10n.claudePathInUseUnknown(path),
                false,
              ),
              LocalClaudeMissing() => (l10n.claudePathMissing, false),
              LocalClaudeFailed(:final message) => (message, true),
              null => ('', false),
            };
            if (text.isEmpty) return const SizedBox.shrink();
            return SelectableText(
              text,
              style: failed
                  ? SettingsText.path.copyWith(
                      color: themeColors['errorForeground'],
                    )
                  : SettingsText.path,
            );
          },
        ),
      ],
      trailing: SettingsTextField(
        value: widget.path ?? '',
        hint: l10n.claudePathSettingHint,
        semanticLabel: 'Claude Code ${l10n.claudePathSetting}',
        width: 260,
        onSubmitted: widget.onChanged,
      ),
    );
  }
}

/// Custom rules for Generate Commit Message (`git.commitMessagePrompt`):
/// multiline input saved on blur or dispose, with a Reset button while set.
class _GitCommitMessagePromptSetting extends StatefulWidget {
  const _GitCommitMessagePromptSetting({
    required this.value,
    required this.onSubmitted,
  });

  final String value;
  final ValueChanged<String> onSubmitted;

  @override
  State<_GitCommitMessagePromptSetting> createState() =>
      _GitCommitMessagePromptSettingState();
}

class _GitCommitMessagePromptSettingState
    extends State<_GitCommitMessagePromptSetting> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.value,
  );
  final FocusNode _focus = FocusNode();
  late String _committed = widget.value;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_focusChanged);
  }

  @override
  void didUpdateWidget(_GitCommitMessagePromptSetting old) {
    super.didUpdateWidget(old);
    if (widget.value != old.value && !_focus.hasFocus) {
      _controller.text = widget.value;
      _committed = widget.value;
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_focusChanged);
    final text = _controller.text;
    if (text != _committed) {
      final submit = widget.onSubmitted;
      scheduleMicrotask(() => submit(text));
    }
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _focusChanged() {
    if (!_focus.hasFocus) _commit();
  }

  void _commit() {
    final text = _controller.text;
    if (text == _committed) return;
    _committed = text;
    widget.onSubmitted(text);
  }

  void _reset() {
    _controller.clear();
    _committed = '';
    widget.onSubmitted('');
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final hasText = _controller.text.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.gitCommitMessagePromptSetting,
                      style: SettingsText.label,
                    ),
                    const SizedBox(height: 1),
                    Text(
                      l10n.gitCommitMessagePromptSettingDescription,
                      style: SettingsText.description,
                    ),
                  ],
                ),
              ),
              if (hasText) ...[
                const SizedBox(width: 12),
                IdeButton(
                  label: l10n.gitCommitMessagePromptReset,
                  secondary: true,
                  onPressed: _reset,
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          IdeInputBox(
            controller: _controller,
            focusNode: _focus,
            placeholder: l10n.gitCommitMessagePromptPlaceholder,
            semanticsLabel: l10n.gitCommitMessagePromptSetting,
            minLines: 4,
            maxLines: 10,
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
    );
  }
}
