// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get commonCancel => '取消';

  @override
  String get commonClose => '关闭';

  @override
  String get commonOk => '确定';

  @override
  String get commonDelete => '删除';

  @override
  String get commonRename => '重命名';

  @override
  String get commonCopy => '复制';

  @override
  String get commonCut => '剪切';

  @override
  String get commonPaste => '粘贴';

  @override
  String get commonUndo => '撤销';

  @override
  String get commonRedo => '重做';

  @override
  String get commonSelectAll => '全选';

  @override
  String get languageSettingsTitle => '区域和语言';

  @override
  String get languageSettingsDisplayLanguage => '显示语言';

  @override
  String get languageSettingsDescription => 'BaoCode 的菜单、视图和消息所用的语言。更改立即生效。';

  @override
  String languageSettingsFollowSystemCurrent(String language) {
    return '跟随系统（$language）';
  }

  @override
  String languageSettingsDisplayLanguageLabel(String name) {
    return '显示语言: $name';
  }

  @override
  String get cmdCategoryFile => '文件';

  @override
  String get cmdCategoryView => '视图';

  @override
  String get cmdCategoryTerminal => '终端';

  @override
  String get cmdCategoryGo => '转到';

  @override
  String get cmdCategoryPreferences => '首选项';

  @override
  String get cmdCategoryDeveloper => '开发人员';

  @override
  String get cmdCategoryEditor => '编辑器';

  @override
  String get cmdCategoryHelp => '帮助';

  @override
  String get cmdCategoryList => '列表';

  @override
  String get composerSetMode => '设置模式';

  @override
  String get composerPickModel => '选择模型';

  @override
  String get interactionHintChoose => '1-9 选择';

  @override
  String interactionHintContinue(String keybinding) {
    return '$keybinding 继续';
  }

  @override
  String interactionHintBack(String keybinding) {
    return '$keybinding 上一步';
  }

  @override
  String interactionHintSkip(String keybinding) {
    return '$keybinding 跳过';
  }

  @override
  String get cmdCategoryChat => '聊天';

  @override
  String get cmdCategoryTasks => '任务';

  @override
  String get cmdChatNewAgent => '新对话';

  @override
  String get cmdChatClosePane => '关闭窗格';

  @override
  String get cmdChatCloseTab => '关闭对话';

  @override
  String get cmdChatNextAgent => '打开下一个智能体';

  @override
  String get cmdChatPreviousAgent => '打开上一个智能体';

  @override
  String cmdChatOpenAgentAtIndex(int index) {
    return '打开第 $index 个智能体';
  }

  @override
  String cmdChatFocusPane(int index) {
    return '聚焦第 $index 个窗格';
  }

  @override
  String get cmdChatFocusNextPane => '聚焦下一个窗格';

  @override
  String get cmdChatFocusPreviousPane => '聚焦上一个窗格';

  @override
  String get cmdChatFocusPaneLeft => '聚焦左侧窗格';

  @override
  String get cmdChatFocusPaneRight => '聚焦右侧窗格';

  @override
  String get cmdChatFocusPaneUp => '聚焦上方窗格';

  @override
  String get cmdChatFocusPaneDown => '聚焦下方窗格';

  @override
  String get cmdChatNextPaneTab => '窗格中的下一个标签页';

  @override
  String get cmdChatPreviousPaneTab => '窗格中的上一个标签页';

  @override
  String get cmdChatTogglePaneTabs => '切换窗格标签页';

  @override
  String get workspacePaneTabs => '以标签页显示';

  @override
  String get cmdChatSearch => '搜索';

  @override
  String get cmdChatSearchAgents => '搜索智能体';

  @override
  String get cmdChatOpenIde => '在 Fast Ide 中打开';

  @override
  String get cmdChatFocusInput => '聚焦聊天输入';

  @override
  String get cmdChatFocusList => '聚焦聊天列表';

  @override
  String get cmdChatFind => '在对话中查找';

  @override
  String get cmdChatCancel => '取消';

  @override
  String get cmdChatAcceptTool => '接受';

  @override
  String get cmdChatSkipTool => '跳过';

  @override
  String get cmdChatToggleContextPanel => '切换上下文面板';

  @override
  String get cmdChatRenameAgent => '重命名智能体';

  @override
  String get cmdChatCloseSubagent => '从子智能体返回';

  @override
  String get cmdChatSubmit => '发送';

  @override
  String get cmdChatCancelEdit => '取消编辑';

  @override
  String get cmdChatShowPreviousPrompt => '显示上一条提示';

  @override
  String get cmdChatShowNextPrompt => '显示下一条提示';

  @override
  String get cmdChatAcceptPromptSuggestion => '接受建议的提示';

  @override
  String get cmdChatOpenModePicker => '打开模式选择器';

  @override
  String get cmdChatNextMode => '切换到下一个模式';

  @override
  String get cmdChatOpenModelPicker => '打开模型选择器';

  @override
  String get cmdChatAttachContext => '添加上下文…';

  @override
  String get cmdChatAttachSelection => '将所选内容添加到对话';

  @override
  String get cmdChatPasteRaw => '粘贴为纯文本';

  @override
  String get cmdChatSelectNextSuggestion => '选择下一个建议';

  @override
  String get cmdChatSelectPrevSuggestion => '选择上一个建议';

  @override
  String get cmdChatAcceptSelectedSuggestion => '接受所选建议';

  @override
  String get cmdChatHideSuggestWidget => '隐藏建议';

  @override
  String get cmdChatInteractionFocusNext => '聚焦下一个选项';

  @override
  String get cmdChatInteractionFocusPrevious => '聚焦上一个选项';

  @override
  String get cmdChatInteractionBack => '返回上一题';

  @override
  String get cmdChatInteractionToggle => '切换选项';

  @override
  String get cmdChatInteractionAccept => '继续';

  @override
  String get cmdChatInteractionDismiss => '忽略';

  @override
  String get cmdOpenFilePreserveFocus => '打开文件并保留焦点';

  @override
  String ideSearchProject(String name) {
    return '搜索 $name';
  }

  @override
  String get idePanelProblems => '问题';

  @override
  String get idePanelReferences => '引用';

  @override
  String get idePanelTerminal => '终端';

  @override
  String get cmdScmFocus => '聚焦到“更改”视图';

  @override
  String get cmdScmAcceptInput => '接受输入';

  @override
  String get cmdScmClearValidation => '清除验证';

  @override
  String get cmdGitCheckout => '签出到...';

  @override
  String get cmdScmClearInput => '清除输入';

  @override
  String get cmdCategoryGit => 'Git';

  @override
  String get cmdProblemsFocus => '聚焦问题 (错误、警告、信息)';

  @override
  String get cmdProblemsOpen => '打开';

  @override
  String get cmdProblemsCopyMessage => '复制消息';

  @override
  String get cmdReferencesNext => '转到下一个引用';

  @override
  String get cmdReferencesPrevious => '转到上一个引用';

  @override
  String get cmdCategoryReferences => '引用';

  @override
  String get cmdTerminalFocusFind => '聚焦查找';

  @override
  String get cmdTerminalHideFind => '隐藏查找';

  @override
  String get cmdTerminalToggleFindRegex => '切换使用正则表达式查找';

  @override
  String get cmdTerminalToggleFindWholeWord => '切换使用全字匹配查找';

  @override
  String get cmdTerminalToggleFindCaseSensitive => '切换使用区分大小写查找';

  @override
  String get cmdTerminalSearchWorkspace => '搜索工作区';

  @override
  String get cmdTerminalCopySelection => '复制所选内容';

  @override
  String get cmdTerminalCopyAndClearSelection => '复制并清除所选内容';

  @override
  String get cmdTerminalPaste => '粘贴到活动终端中';

  @override
  String get cmdTerminalPasteSelection => '将所选内容粘贴到活动终端中';

  @override
  String get cmdTerminalClearSelection => '清除选定内容';

  @override
  String get cmdTerminalScrollDown => '向下滚动(行)';

  @override
  String get cmdTerminalScrollDownPage => '向下滚动(页)';

  @override
  String get cmdTerminalScrollToBottom => '滚动到底部';

  @override
  String get cmdTerminalScrollUp => '向上滚动(行)';

  @override
  String get cmdTerminalScrollUpPage => '向上滚动(页)';

  @override
  String get cmdTerminalScrollToTop => '滚动到顶部';

  @override
  String get cmdTerminalSendSequence => '发送序列';

  @override
  String get cmdTerminalKillAll => '终止所有终端';

  @override
  String get cmdFindInFiles => '在文件中查找';

  @override
  String get cmdReplaceInFiles => '在文件中替换';

  @override
  String get cmdFocusNextSearchResult => '聚焦下一搜索结果';

  @override
  String get cmdFocusPreviousSearchResult => '聚焦上一搜索结果';

  @override
  String get cmdToggleSearchCaseSensitive => '切换区分大小写';

  @override
  String get cmdToggleSearchWholeWord => '切换全字匹配';

  @override
  String get cmdToggleSearchRegex => '切换正则表达式';

  @override
  String get cmdToggleSearchPreserveCase => '切换保留大小写';

  @override
  String get cmdSearchFocusNextInput => '聚焦下一个输入';

  @override
  String get cmdSearchFocusPreviousInput => '聚焦上一个输入';

  @override
  String get cmdFocusSearchFromResults => '从结果中聚焦搜索';

  @override
  String get cmdSearchFocusList => '聚焦列表';

  @override
  String get cmdSearchOpenMatch => '打开匹配项';

  @override
  String get cmdCloseReplaceWidget => '关闭替换小组件';

  @override
  String get cmdCancelSearch => '取消搜索';

  @override
  String get cmdToggleQueryDetails => '切换查询详细信息';

  @override
  String get cmdCategoryQuickInput => '快速输入';

  @override
  String get wbQuickEditors => '键入要打开的编辑器名称。';

  @override
  String get quickOpenNoMatchingEditors => '没有匹配的编辑器';

  @override
  String get cmdQuickInputFocusNext => '聚焦下一项';

  @override
  String get cmdQuickInputFocusPrevious => '聚焦上一项';

  @override
  String get cmdQuickInputFocusNextPage => '聚焦下一页';

  @override
  String get cmdQuickInputFocusPreviousPage => '聚焦上一页';

  @override
  String get cmdQuickInputAccept => '接受';

  @override
  String get cmdQuickInputAcceptInBackground => '在后台接受';

  @override
  String get cmdQuickInputHide => '隐藏';

  @override
  String get cmdCloseQuickOpen => '关闭快速打开';

  @override
  String get cmdAcceptSelectedQuickOpenItem => '接受所选的快速打开项';

  @override
  String get cmdFocusQuickOpen => '聚焦到快速打开';

  @override
  String get cmdQuickOpenSelectNext => '在快速打开中选择下一个';

  @override
  String get cmdQuickOpenSelectPrevious => '在快速打开中选择上一个';

  @override
  String get cmdQuickOpenNavigateNext => '在快速打开中导航到下一个';

  @override
  String get cmdQuickOpenNavigatePrevious => '在快速打开中导航到上一个';

  @override
  String get cmdQuickOpenNavigateNextInFilePicker => '在文件选取器中导航到下一个';

  @override
  String get cmdQuickOpenNavigatePreviousInFilePicker => '在文件选取器中导航到上一个';

  @override
  String get cmdQuickOpenNavigateNextInEditorPicker => '在编辑器选取器中导航到下一个';

  @override
  String get cmdQuickOpenNavigatePreviousInEditorPicker => '在编辑器选取器中导航到上一个';

  @override
  String get cmdQuickOpenPreviousEditor => '快速打开上一个编辑器';

  @override
  String get cmdShowAllEditors => '按外观显示所有编辑器';

  @override
  String get cmdShowEditorsInActiveGroup => '按最近使用显示活动组中的编辑器';

  @override
  String get cmdShowAllEditorsByMostRecentlyUsed => '按最近使用显示所有编辑器';

  @override
  String get cmdQuickOpenPreviousRecentlyUsedEditor => '快速打开上一个最近使用过的编辑器';

  @override
  String get cmdQuickOpenLeastRecentlyUsedEditor => '快速打开最近最少使用的编辑器';

  @override
  String get cmdQuickOpenPreviousRecentlyUsedEditorInGroup =>
      '快速打开组中上一个最近使用过的编辑器';

  @override
  String get cmdQuickOpenLeastRecentlyUsedEditorInGroup => '快速打开组中最近最少使用的编辑器';

  @override
  String get cmdOpenPreviousEditorFromHistory => '从历史记录中快速打开上一个编辑器';

  @override
  String get cmdOpenNextRecentlyUsedEditor => '打开下一个最近使用的编辑器';

  @override
  String get cmdOpenPreviousRecentlyUsedEditor => '打开上一个最近使用的编辑器';

  @override
  String get cmdOpenNextRecentlyUsedEditorInGroup => '打开组中下一个最近使用的编辑器';

  @override
  String get cmdOpenPreviousRecentlyUsedEditorInGroup => '打开组中上一个最近使用的编辑器';

  @override
  String get cmdNextEditorInGroup => '打开组中的下一个编辑器';

  @override
  String get cmdPreviousEditorInGroup => '打开组中上一个编辑器';

  @override
  String get cmdFirstEditorInGroup => '打开组中的第一个编辑器';

  @override
  String get cmdCloseEditorsInGroup => '关闭组中的所有编辑器';

  @override
  String get cmdCloseEditorsToTheLeft => '关闭组中左侧的编辑器';

  @override
  String get cmdNavigateToLastEditLocation => '转到上一编辑位置';

  @override
  String get cmdNavigateLast => '转到上一个';

  @override
  String get cmdOpenUserSettings => '打开用户设置';

  @override
  String get cmdToggleMaximizedPanel => '切换最大化面板';

  @override
  String get cmdFocusPanel => '聚焦到面板中';

  @override
  String get cmdClosePanel => '隐藏面板';

  @override
  String get cmdFocusSideBar => '聚焦到主侧边栏';

  @override
  String get cmdCloseSidebar => '隐藏主侧边栏';

  @override
  String get cmdCloseChat => '隐藏聊天';

  @override
  String get cmdFocusActiveEditorGroup => '聚焦到活动编辑器组';

  @override
  String get cmdFocusFirstEditorGroup => '聚焦于第一个编辑器组';

  @override
  String get cmdFocusLastEditorGroup => '聚焦到最后一个编辑器组';

  @override
  String get cmdListFocusDown => '焦点下移';

  @override
  String get cmdListFocusUp => '焦点上移';

  @override
  String get cmdListFocusPageDown => '焦点下移一页';

  @override
  String get cmdListFocusPageUp => '焦点上移一页';

  @override
  String get cmdListFocusFirst => '聚焦第一项';

  @override
  String get cmdListFocusLast => '聚焦最后一项';

  @override
  String get cmdListExpand => '展开';

  @override
  String get cmdListCollapse => '折叠';

  @override
  String get cmdListSelect => '选择';

  @override
  String get cmdListToggleExpand => '切换展开';

  @override
  String get cmdListExpandSelectionDown => '向下扩展选择';

  @override
  String get cmdListExpandSelectionUp => '向上扩展选择';

  @override
  String get cmdListSelectAll => '全选';

  @override
  String get cmdListClear => '清除选择';

  @override
  String get cmdEditorCursorLeft => '光标左移';

  @override
  String get cmdEditorCursorLeftSelect => '光标左移并选择';

  @override
  String get cmdEditorCursorRight => '光标右移';

  @override
  String get cmdEditorCursorRightSelect => '光标右移并选择';

  @override
  String get cmdEditorCursorUp => '光标上移';

  @override
  String get cmdEditorCursorUpSelect => '光标上移并选择';

  @override
  String get cmdEditorCursorDown => '光标下移';

  @override
  String get cmdEditorCursorDownSelect => '光标下移并选择';

  @override
  String get cmdEditorCursorPageUp => '光标上移一页';

  @override
  String get cmdEditorCursorPageUpSelect => '光标上移一页并选择';

  @override
  String get cmdEditorCursorPageDown => '光标下移一页';

  @override
  String get cmdEditorCursorPageDownSelect => '光标下移一页并选择';

  @override
  String get cmdEditorCursorHome => '光标移到行首';

  @override
  String get cmdEditorCursorHomeSelect => '光标移到行首并选择';

  @override
  String get cmdEditorCursorEnd => '光标移到行尾';

  @override
  String get cmdEditorCursorEndSelect => '光标移到行尾并选择';

  @override
  String get cmdEditorCursorLineStart => '光标移到行的起点';

  @override
  String get cmdEditorCursorLineStartSelect => '光标移到行的起点并选择';

  @override
  String get cmdEditorCursorLineEnd => '光标移到行的终点';

  @override
  String get cmdEditorCursorLineEndSelect => '光标移到行的终点并选择';

  @override
  String get cmdEditorCursorTop => '光标移到文件开头';

  @override
  String get cmdEditorCursorTopSelect => '光标移到文件开头并选择';

  @override
  String get cmdEditorCursorBottom => '光标移到文件末尾';

  @override
  String get cmdEditorCursorBottomSelect => '光标移到文件末尾并选择';

  @override
  String get cmdEditorCursorColumnSelectLeft => '列选择左移';

  @override
  String get cmdEditorCursorColumnSelectRight => '列选择右移';

  @override
  String get cmdEditorCursorColumnSelectUp => '列选择上移';

  @override
  String get cmdEditorCursorColumnSelectDown => '列选择下移';

  @override
  String get cmdEditorCursorColumnSelectPageUp => '列选择上移一页';

  @override
  String get cmdEditorCursorColumnSelectPageDown => '列选择下移一页';

  @override
  String get cmdEditorScrollLineUp => '向上滚动一行';

  @override
  String get cmdEditorScrollLineDown => '向下滚动一行';

  @override
  String get cmdEditorScrollPageUp => '向上滚动一页';

  @override
  String get cmdEditorScrollPageDown => '向下滚动一页';

  @override
  String get cmdEditorCancelSelection => '取消选择';

  @override
  String get cmdEditorLineBreakInsert => '插入换行符';

  @override
  String get cmdEditorTab => 'Tab 键';

  @override
  String get cmdEditorOutdent => '减少缩进';

  @override
  String get cmdEditorDeleteLeft => '向左删除';

  @override
  String get cmdEditorDeleteRight => '向右删除';

  @override
  String get cmdEditorCursorWordLeft => '光标左移一个单词';

  @override
  String get cmdEditorCursorWordLeftSelect => '光标左移一个单词并选择';

  @override
  String get cmdEditorCursorWordStartLeft => '光标左移到单词开头';

  @override
  String get cmdEditorCursorWordStartLeftSelect => '光标左移到单词开头并选择';

  @override
  String get cmdEditorCursorWordEndLeft => '光标左移到单词末尾';

  @override
  String get cmdEditorCursorWordEndLeftSelect => '光标左移到单词末尾并选择';

  @override
  String get cmdEditorCursorWordRight => '光标右移一个单词';

  @override
  String get cmdEditorCursorWordRightSelect => '光标右移一个单词并选择';

  @override
  String get cmdEditorCursorWordStartRight => '光标右移到单词开头';

  @override
  String get cmdEditorCursorWordStartRightSelect => '光标右移到单词开头并选择';

  @override
  String get cmdEditorCursorWordEndRight => '光标右移到单词末尾';

  @override
  String get cmdEditorCursorWordEndRightSelect => '光标右移到单词末尾并选择';

  @override
  String get cmdEditorCursorWordPartLeft => '光标左移一个单词部分';

  @override
  String get cmdEditorCursorWordPartLeftSelect => '光标左移一个单词部分并选择';

  @override
  String get cmdEditorCursorWordPartStartLeft => '光标左移到单词部分开头';

  @override
  String get cmdEditorCursorWordPartStartLeftSelect => '光标左移到单词部分开头并选择';

  @override
  String get cmdEditorCursorWordPartRight => '光标右移一个单词部分';

  @override
  String get cmdEditorCursorWordPartRightSelect => '光标右移一个单词部分并选择';

  @override
  String get cmdEditorDeleteWordLeft => '向左删除单词';

  @override
  String get cmdEditorDeleteWordRight => '向右删除单词';

  @override
  String get cmdEditorDeleteWordStartLeft => '向左删除到单词开头';

  @override
  String get cmdEditorDeleteWordEndLeft => '向左删除到单词末尾';

  @override
  String get cmdEditorDeleteWordStartRight => '向右删除到单词开头';

  @override
  String get cmdEditorDeleteWordEndRight => '向右删除到单词末尾';

  @override
  String get cmdEditorDeleteWordPartLeft => '向左删除单词部分';

  @override
  String get cmdEditorDeleteWordPartRight => '向右删除单词部分';

  @override
  String get cmdEditorSmartSelectGrow => '展开选择';

  @override
  String get cmdEditorFormat => '格式化选定内容或文档';

  @override
  String get cmdEditorJumpToNextSnippetPlaceholder => '转到下一个代码片段占位符';

  @override
  String get cmdEditorJumpToPrevSnippetPlaceholder => '转到上一个代码片段占位符';

  @override
  String get cmdEditorLeaveSnippet => '退出代码片段';

  @override
  String get cmdEditorLeaveEditorMessage => '关闭消息';

  @override
  String get cmdEditorNextMatchFindAction => '查找下一个';

  @override
  String get cmdEditorPreviousMatchFindAction => '查找上一个';

  @override
  String get cmdEditorNextSelectionMatchFindAction => '查找下一个选择';

  @override
  String get cmdEditorPreviousSelectionMatchFindAction => '查找上一个选择';

  @override
  String get cmdEditorFindWithSelection => '查找选定内容';

  @override
  String get cmdEditorCloseFindWidget => '关闭查找小组件';

  @override
  String get cmdEditorToggleFindCaseSensitive => '切换区分大小写';

  @override
  String get cmdEditorToggleFindWholeWord => '切换全字匹配';

  @override
  String get cmdEditorToggleFindRegex => '切换使用正则表达式';

  @override
  String get cmdEditorReplaceOne => '替换一处';

  @override
  String get cmdEditorReplaceAll => '全部替换';

  @override
  String get cmdEditorSelectAllMatches => '选择所有匹配项';

  @override
  String get cmdEditorMarkerNext => '转到下一个问题 (错误、警告、信息)';

  @override
  String get cmdEditorMarkerPrev => '转到上一个问题 (错误、警告、信息)';

  @override
  String get cmdEditorShowContextMenu => '显示编辑器上下文菜单';

  @override
  String get cmdEditorAcceptSelectedSuggestion => '接受所选建议';

  @override
  String get cmdEditorAcceptAlternativeSelectedSuggestion => '接受所选建议 (替代)';

  @override
  String get cmdEditorHideSuggestWidget => '隐藏建议小组件';

  @override
  String get cmdEditorSelectNextSuggestion => '选择下一个建议';

  @override
  String get cmdEditorSelectPrevSuggestion => '选择上一个建议';

  @override
  String get cmdEditorSelectNextPageSuggestion => '选择下一页建议';

  @override
  String get cmdEditorSelectPrevPageSuggestion => '选择上一页建议';

  @override
  String get cmdEditorToggleSuggestionDetails => '切换建议详细信息';

  @override
  String get cmdEditorCloseParameterHints => '关闭参数提示';

  @override
  String get cmdEditorShowPrevParameterHint => '显示上一个参数提示';

  @override
  String get cmdEditorShowNextParameterHint => '显示下一个参数提示';

  @override
  String get cmdEditorAcceptRenameInput => '接受重命名';

  @override
  String get cmdEditorCancelRenameInput => '取消重命名';

  @override
  String get cmdEditorJoinLines => '合并行';

  @override
  String get cmdEditorDuplicateSelection => '重复选择';

  @override
  String get cmdEditorInsertCursorAtEndOfEachLineSelected => '在行尾添加光标';

  @override
  String get cmdEditorSmartSelectExpand => '展开选择';

  @override
  String get cmdEditorSmartSelectShrink => '收起选择';

  @override
  String get cmdEditorWordHighlightNext => '转到下一个突出显示的符号';

  @override
  String get cmdEditorWordHighlightPrev => '转到上一个突出显示的符号';

  @override
  String get cmdEditorFold => '折叠';

  @override
  String get cmdEditorUnfold => '展开';

  @override
  String get cmdEditorToggleFold => '切换折叠';

  @override
  String get cmdEditorFoldRecursively => '以递归方式折叠';

  @override
  String get cmdEditorUnfoldRecursively => '以递归方式展开';

  @override
  String get cmdEditorToggleFoldRecursively => '以递归方式切换折叠';

  @override
  String get cmdEditorFoldAll => '全部折叠';

  @override
  String get cmdEditorUnfoldAll => '全部展开';

  @override
  String get cmdEditorFoldAllBlockComments => '折叠所有块注释';

  @override
  String get cmdEditorFoldAllMarkerRegions => '折叠所有区域';

  @override
  String get cmdEditorUnfoldAllMarkerRegions => '展开所有区域';

  @override
  String get cmdEditorFoldAllExcept => '折叠除所选区域之外的所有区域';

  @override
  String get cmdEditorUnfoldAllExcept => '展开除所选区域之外的所有区域';

  @override
  String get cmdEditorGoToDeclaration => '转到声明';

  @override
  String get cmdEditorReferenceSearchTrigger => '速览引用';

  @override
  String cmdEditorFoldLevel(int level) {
    return '折叠级别 $level';
  }

  @override
  String get cmdShowAllCommands => '显示所有命令';

  @override
  String get cmdQuickOpen => '转到文件…';

  @override
  String get cmdGotoLine => '转到行/列…';

  @override
  String get cmdChangeEol => '更改行尾序列';

  @override
  String get cmdFind => '查找';

  @override
  String get cmdReplace => '替换';

  @override
  String get cmdSave => '保存';

  @override
  String get cmdSaveAll => '全部保存';

  @override
  String get cmdToggleAutoSave => '切换自动保存';

  @override
  String get cmdCloseEditor => '关闭编辑器';

  @override
  String get cmdCloseOtherEditors => '关闭其他编辑器';

  @override
  String get cmdCloseEditorsToTheRight => '关闭右侧编辑器';

  @override
  String get cmdCloseSavedEditors => '关闭已保存的编辑器';

  @override
  String get cmdCloseAllEditors => '关闭所有编辑器';

  @override
  String get cmdReopenClosedEditor => '重新打开已关闭的编辑器';

  @override
  String get cmdNextEditor => '打开下一个编辑器';

  @override
  String get cmdPreviousEditor => '打开上一个编辑器';

  @override
  String cmdOpenEditorAtIndex(int index) {
    return '打开第 $index 个编辑器';
  }

  @override
  String get cmdToggleSidebar => '切换主侧边栏可见性';

  @override
  String get cmdToggleChat => '切换聊天';

  @override
  String get cmdToggleFullScreen => '切换全屏';

  @override
  String get cmdZoomIn => '放大';

  @override
  String get cmdZoomOut => '缩小';

  @override
  String get cmdZoomReset => '重置缩放';

  @override
  String get cmdToggleWordWrap => '切换自动换行';

  @override
  String get menuWordWrap => '自动换行';

  @override
  String get cmdToggleMinimap => '切换缩略图';

  @override
  String get menuMinimap => '缩略图';

  @override
  String get cmdTogglePanel => '切换面板可见性';

  @override
  String get cmdToggleTerminal => '切换终端';

  @override
  String get cmdNewTerminal => '新建终端';

  @override
  String get cmdKillTerminal => '终止活动终端实例';

  @override
  String get cmdRenameTerminal => '重命名...';

  @override
  String get cmdFocusNextTerminal => '聚焦下一个终端组';

  @override
  String get cmdFocusPreviousTerminal => '聚焦上一个终端组';

  @override
  String get cmdFocusTerminal => '聚焦到终端';

  @override
  String get cmdRunTask => '运行任务';

  @override
  String get cmdRunBuildTask => '运行生成任务';

  @override
  String get cmdRunTestTask => '运行测试任务';

  @override
  String get cmdRerunTask => '重新运行上一个任务';

  @override
  String get cmdRestartTask => '重启正在运行的任务';

  @override
  String get cmdTerminateTask => '终止任务';

  @override
  String get cmdShowTaskLog => '显示任务日志';

  @override
  String get cmdConfigureTask => '配置任务';

  @override
  String get cmdShowExplorer => '显示资源管理器';

  @override
  String get cmdShowSearch => '显示搜索';

  @override
  String get cmdShowSourceControl => '显示源代码管理';

  @override
  String get cmdShowExtensions => '显示扩展';

  @override
  String get cmdRevealActiveFileInExplorer => '在资源管理器视图中显示活动文件';

  @override
  String get cmdRefreshExplorer => '刷新资源管理器';

  @override
  String get cmdCollapseExplorerFolders => '在资源管理器中折叠文件夹';

  @override
  String get cmdCopyPathOfActiveFile => '复制活动文件的路径';

  @override
  String get cmdCopyRelativePathOfActiveFile => '复制活动文件的相对路径';

  @override
  String get cmdGotoSymbol => '转到编辑器中的符号...';

  @override
  String get cmdToggleProblems => '切换问题';

  @override
  String get cmdShowOutline => '显示大纲';

  @override
  String get cmdNextProblemInFiles => '转到文件中的下一个问题 (错误、警告、信息)';

  @override
  String get cmdPreviousProblemInFiles => '转到文件中的上一个问题 (错误、警告、信息)';

  @override
  String get cmdGoBack => '返回';

  @override
  String get cmdGoForward => '前进';

  @override
  String get cmdColorTheme => '颜色主题';

  @override
  String get cmdTurnOnFormatOnSave => '开启保存时格式化';

  @override
  String get cmdTurnOffFormatOnSave => '关闭保存时格式化';

  @override
  String get cmdRetryLanguageServices => '重试语言服务';

  @override
  String get cmdBackToChat => '返回聊天';

  @override
  String get cmdOpenSettings => '打开设置';

  @override
  String get cmdOpenKeyboardShortcuts => '打开键盘快捷方式';

  @override
  String get cmdOpenLspSettings => '打开语言服务器设置 (JSON)';

  @override
  String get cmdJumpToBracket => '转到括号';

  @override
  String get cmdUndo => '撤销';

  @override
  String get cmdRedo => '重做';

  @override
  String get cmdCut => '剪切';

  @override
  String get cmdCopy => '复制';

  @override
  String get cmdPaste => '粘贴';

  @override
  String get cmdSelectAll => '全选';

  @override
  String get cmdToggleLineComment => '切换行注释';

  @override
  String get cmdToggleBlockComment => '切换块注释';

  @override
  String get cmdMoveLineUp => '向上移动行';

  @override
  String get cmdMoveLineDown => '向下移动行';

  @override
  String get cmdCopyLineUp => '向上复制行';

  @override
  String get cmdCopyLineDown => '向下复制行';

  @override
  String get cmdDeleteLine => '删除行';

  @override
  String get cmdInsertLineBelow => '在下面插入行';

  @override
  String get cmdInsertLineAbove => '在上面插入行';

  @override
  String get cmdIndentLine => '行缩进';

  @override
  String get cmdOutdentLine => '行减少缩进';

  @override
  String get cmdExpandLineSelection => '展开行选择';

  @override
  String get cmdDeleteAllLeft => '删除左侧所有内容';

  @override
  String get cmdDeleteAllRight => '删除右侧所有内容';

  @override
  String get cmdAddSelectionToNextFindMatch => '将选择添加到下一个查找匹配项';

  @override
  String get cmdMoveSelectionToNextFindMatch => '将上次选择移动到下一个查找匹配项';

  @override
  String get cmdSelectHighlights => '选择所有找到的查找匹配项';

  @override
  String get cmdChangeAll => '更改所有匹配项';

  @override
  String get cmdInsertCursorAbove => '在上面添加光标';

  @override
  String get cmdInsertCursorBelow => '在下面添加光标';

  @override
  String get cmdRemoveSecondaryCursors => '删除辅助光标';

  @override
  String get cmdCursorUndo => '光标撤销';

  @override
  String get cmdTransformToUppercase => '转换为大写';

  @override
  String get cmdTransformToLowercase => '转换为小写';

  @override
  String get cmdDetectIndentation => '从内容中检测缩进方式';

  @override
  String get cmdGoToDefinition => '转到定义';

  @override
  String get cmdGoToTypeDefinition => '转到类型定义';

  @override
  String get cmdGoToImplementations => '转到实现';

  @override
  String get cmdGoToReferences => '转到引用';

  @override
  String get cmdRenameSymbol => '重命名符号';

  @override
  String get cmdFormatDocument => '格式化文档';

  @override
  String get cmdFormatSelection => '格式化选定内容';

  @override
  String get cmdQuickFix => '快速修复...';

  @override
  String get cmdRefactor => '重构...';

  @override
  String get cmdSourceAction => '源代码操作...';

  @override
  String get cmdTriggerSuggest => '触发建议';

  @override
  String get cmdTriggerParameterHints => '触发参数提示';

  @override
  String get cmdShowHover => '显示或聚焦悬停';

  @override
  String get quickOpenRecentlyOpened => '最近打开';

  @override
  String get quickOpenFiles => '文件';

  @override
  String get quickOpenLoadingFiles => '正在加载文件…';

  @override
  String get quickOpenSearchingFiles => '正在搜索文件…';

  @override
  String get quickOpenNoFiles => '此项目中没有文件';

  @override
  String get quickOpenNoMatchingResults => '没有匹配的结果';

  @override
  String quickOpenTooManyFiles(int count) {
    return '只搜索了前 $count 个文件，项目里的文件更多';
  }

  @override
  String get quickOpenRecentlyUsed => '最近使用';

  @override
  String get quickOpenOtherCommands => '其他命令';

  @override
  String get quickOpenNoMatchingCommands => '没有匹配的命令';

  @override
  String get gotoLineNoEditor => '请先打开文本编辑器，然后再转到行。';

  @override
  String gotoLineCurrent(int line, int character, int lineCount) {
    return '当前行: $line，字符: $character。键入要导航到的行号 (介于 1 和 $lineCount 之间)。';
  }

  @override
  String gotoLineLine(int line) {
    return '转到第 $line 行。';
  }

  @override
  String gotoLineLineAndCharacter(int line, int character) {
    return '转到第 $line 行第 $character 个字符。';
  }

  @override
  String get menuFile => '文件';

  @override
  String get menuEdit => '编辑';

  @override
  String get menuView => '查看';

  @override
  String get menuHelp => '帮助';

  @override
  String get menuApplication => '应用程序菜单';

  @override
  String get menuOpenFolder => '打开文件夹…';

  @override
  String get menuCloseWindow => '关闭窗口';

  @override
  String get menuAutoSave => '自动保存';

  @override
  String get menuBackToChat => '返回聊天';

  @override
  String get menuShowSidebar => '显示侧边栏';

  @override
  String get menuHideSidebar => '隐藏侧边栏';

  @override
  String get menuKeepOnTop => '窗口置顶';

  @override
  String get menuContextPanel => '上下文面板';

  @override
  String get menuAboutBaoCode => '关于 BaoCode';

  @override
  String get windowShowSidebar => '显示侧边栏';

  @override
  String get windowHideSidebar => '隐藏侧边栏';

  @override
  String get chatTerminalHide => '隐藏终端';

  @override
  String get cmdToggleSidePanel => '切换侧栏';

  @override
  String get cmdToggleSidePanelPosition => '切换侧栏位置';

  @override
  String get cmdSidePanelChanges => '显示智能体变更';

  @override
  String get cmdSidePanelFiles => '显示智能体文件';

  @override
  String get cmdSidePanelUsage => '显示对话用量';

  @override
  String get cmdSidePanelTerminal => '显示智能体终端';

  @override
  String get cmdSidePanelCloseTab => '关闭侧边面板标签页';

  @override
  String get sidePanelFiles => '文件';

  @override
  String get sidePanelTerminal => '终端';

  @override
  String get browserOtherApp => '另一个 BaoCode 已连接浏览器。';

  @override
  String get browserWatchTitle => '正在看你在浏览器里操作';

  @override
  String get browserWatchHint =>
      '请在浏览器的 BaoCode 标签页里操作。完成后点这里的“完成”，或点浏览器工具栏上的 BaoCode 按钮。';

  @override
  String browserWatchSteps(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已记录 $count 步',
      zero: '还没有记录',
    );
    return '$_temp0';
  }

  @override
  String get browserWatchCancel => '取消';

  @override
  String get browserWatchDone => '完成';

  @override
  String browserWatchedStep(String kind) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'click': '点击',
      'input': '填写',
      'key': '按下',
      'submit': '提交',
      'navigate': '前往',
      'closed': '关闭了标签页',
      'other': '操作',
    });
    return '$_temp0';
  }

  @override
  String browserTraceReveal(String app) {
    return '在$app中显示 trace 文件（拖进 DevTools 的性能面板可以细看）';
  }

  @override
  String browserStepDone(String action) {
    String _temp0 = intl.Intl.selectLogic(action, {
      'tabs': '已列出标签页',
      'open': '已打开',
      'navigate': '已前往',
      'back': '已后退',
      'forward': '已前进',
      'reload': '已重新加载',
      'snapshot': '已读取页面',
      'screenshot': '已截图',
      'click': '已点击',
      'type': '已输入',
      'press': '已按下',
      'scroll': '已滚动',
      'evaluate': '已运行',
      'close': '已关闭标签页',
      'console': '已查看控制台',
      'network': '已查看请求',
      'request': '已查看请求',
      'performance': '已分析性能',
      'recordStart': '已开始录制性能',
      'recordStop': '已分析性能',
      'emulate': '已模拟',
      'watch': '已看完你的操作',
      'act': '已执行',
      'inspect': '已检查元素',
      'sources': '已查看源码',
      'breakpoints': '已设置断点',
      'debugger': '已调试',
      'intercept': '已拦截请求',
      'storage': '已查看站点数据',
      'dialog': '已应答弹窗',
      'coverage': '已统计覆盖率',
      'memory': '已分析内存',
      'history': '已查看调试记录',
      'other': '已使用浏览器',
    });
    return '$_temp0';
  }

  @override
  String browserStepRunning(String action) {
    String _temp0 = intl.Intl.selectLogic(action, {
      'tabs': '正在列出标签页',
      'open': '正在打开',
      'navigate': '正在前往',
      'back': '正在后退',
      'forward': '正在前进',
      'reload': '正在重新加载',
      'snapshot': '正在读取页面',
      'screenshot': '正在截图',
      'click': '正在点击',
      'type': '正在输入',
      'press': '正在按下',
      'scroll': '正在滚动',
      'evaluate': '正在运行',
      'close': '正在关闭标签页',
      'console': '正在查看控制台',
      'network': '正在查看请求',
      'request': '正在查看请求',
      'performance': '正在分析性能',
      'recordStart': '正在开始录制性能',
      'recordStop': '正在分析性能',
      'emulate': '正在模拟',
      'watch': '正在看你操作',
      'act': '正在执行',
      'inspect': '正在检查元素',
      'sources': '正在查看源码',
      'breakpoints': '正在设置断点',
      'debugger': '正在调试',
      'intercept': '正在拦截请求',
      'storage': '正在查看站点数据',
      'dialog': '正在应答弹窗',
      'coverage': '正在统计覆盖率',
      'memory': '正在分析内存',
      'history': '正在查看调试记录',
      'other': '正在使用浏览器',
    });
    return '$_temp0';
  }

  @override
  String sessionStepDone(String action) {
    String _temp0 = intl.Intl.selectLogic(action, {
      'new': '开了对话',
      'send': '派活给',
      'wait': '等了',
      'read': '看了',
      'stop': '停下了',
      'changes': '查看了改动',
      'list': '列出了对话',
      'models': '看了可用模型',
      'merge': '合并了',
      'other': '统筹了',
    });
    return '$_temp0';
  }

  @override
  String sessionStepRunning(String action) {
    String _temp0 = intl.Intl.selectLogic(action, {
      'new': '正在开对话',
      'send': '正在派活给',
      'wait': '正在等',
      'read': '正在看',
      'stop': '正在停下',
      'changes': '正在查看改动',
      'list': '正在列出对话',
      'models': '正在看可用模型',
      'merge': '正在合并',
      'other': '正在统筹',
    });
    return '$_temp0';
  }

  @override
  String get sessionOpen => '打开对话';

  @override
  String sessionStatus(String status) {
    String _temp0 = intl.Intl.selectLogic(status, {
      'running': '进行中',
      'waiting': '等你回答',
      'done': '已完成',
      'failed': '出错了',
      'other': '',
    });
    return '$_temp0';
  }

  @override
  String get sessionAnswer => '去回答';

  @override
  String get sessionShowMore => '展开';

  @override
  String get sessionShowLess => '收起';

  @override
  String get sidePanelPlan => '计划';

  @override
  String get sidePanelOpenInFiles => '在文件中打开';

  @override
  String get sidePanelNoTerminals => '没有后台命令';

  @override
  String get sidePanelTaskCompleted => '已完成';

  @override
  String get sidePanelTaskFailed => '失败';

  @override
  String get sidePanelWaitingOutput => '等待输出';

  @override
  String get sidePanelOutputUnavailable => '无法读取输出';

  @override
  String get sidePanelShow => '显示侧栏';

  @override
  String get sidePanelHide => '隐藏侧栏';

  @override
  String get chatLayout => '布局';

  @override
  String get chatLayoutSidebarChatPanel => '侧栏 · 对话 · 面板';

  @override
  String get chatLayoutSidebarPanelChat => '侧栏 · 面板 · 对话';

  @override
  String get chatLayoutPanelChatSidebar => '面板 · 对话 · 侧栏';

  @override
  String get chatLayoutChatPanelSidebar => '对话 · 面板 · 侧栏';

  @override
  String get sidePanelChanges => '变更';

  @override
  String get sidePanelOpenFile => '在侧栏中打开';

  @override
  String get sidePanelOpenDiff => '在侧栏中查看改动';

  @override
  String get sidePanelOpenInIde => '在 Fast Ide 中打开';

  @override
  String get sidePanelCloseTab => '关闭';

  @override
  String get sidePanelPreview => '预览';

  @override
  String get sidePanelSource => '源码';

  @override
  String get commandOpenDetails => '查看详情';

  @override
  String get sidePanelNoOriginal => '不知道智能体修改前的文件内容，显示当前内容。';

  @override
  String get sidePanelUnchanged => '没有差异';

  @override
  String get sidePanelDeleted => '智能体删除了这个文件。';

  @override
  String get sidePanelTerminals => '终端';

  @override
  String get sidePanelRevealInFiles => '在文件中显示';

  @override
  String get sidePanelAddToChat => '添加到对话';

  @override
  String get termClearTask => '清除';

  @override
  String get termClearEndedTasks => '清除所有已结束的任务';

  @override
  String get sidePanelBackgroundTasks => '后台任务';

  @override
  String get sidePanelSelectFile => '选择一个文件以预览';

  @override
  String get sidePanelSelectTerminal => '选择一个后台任务以查看输出';

  @override
  String get sidePanelNoFolder => '这个对话没有项目文件夹';

  @override
  String get sidePanelSearchFiles => '搜索项目文本';

  @override
  String get sidePanelCloseSearch => '关闭搜索';

  @override
  String get sidePanelShowList => '显示列表';

  @override
  String get sidePanelHideList => '隐藏列表';

  @override
  String get windowMinimize => '最小化';

  @override
  String get windowMaximize => '最大化';

  @override
  String get windowRestore => '还原';

  @override
  String get windowClose => '关闭';

  @override
  String get aboutDescription =>
      '智能体以本地进程运行 Claude Code；它们所做的一切——消息、工具、差异和面板——都显示在这里。';

  @override
  String get agentUntitled => '新对话';

  @override
  String agentImageTitle(String name) {
    return '图片：$name';
  }

  @override
  String get agentImageUntitled => '图片';

  @override
  String get welcomeDemoTitle => '演示：对比并重写一个限流中间件';

  @override
  String get welcomeDemoNoModel => '这是演示。要开始真正的对话，请先配置你自己的模型。';

  @override
  String get chatTitleSummarize => '总结新标题';

  @override
  String get chatTitleSummarizing => '正在总结…';

  @override
  String get chatTitleSummarizeFailed => '未能生成标题，再试一次';

  @override
  String get sidebarNewAgent => '新对话';

  @override
  String get sidebarGroupingProject => '项目';

  @override
  String get sidebarFolderTree => '文件夹层级';

  @override
  String get sidebarGroupingDate => '日期';

  @override
  String get sidebarGroupingStatus => '状态';

  @override
  String get sidebarByProject => '按项目';

  @override
  String get sidebarByDate => '按日期';

  @override
  String get sidebarByStatus => '按状态';

  @override
  String get sidebarProjectSortRecent => '最近活动';

  @override
  String get sidebarProjectSortManual => '手动';

  @override
  String get sidebarTimeNow => '刚刚';

  @override
  String sidebarTimeMinutes(int count) {
    return '$count分钟';
  }

  @override
  String sidebarTimeHours(int count) {
    return '$count小时';
  }

  @override
  String sidebarTimeDays(int count) {
    return '$count天';
  }

  @override
  String sidebarTimeWeeks(int count) {
    return '$count周';
  }

  @override
  String sidebarMonthDay(String month, int day) {
    return '$month月$day日';
  }

  @override
  String get sidebarPinned => '已置顶';

  @override
  String get sidebarToday => '今天';

  @override
  String get sidebarYesterday => '昨天';

  @override
  String get sidebarPrevious7Days => '过去 7 天';

  @override
  String get sidebarOlder => '更早';

  @override
  String get sidebarNeedsInput => '等待输入';

  @override
  String get sidebarRunning => '运行中';

  @override
  String get sidebarBackgroundCommand => '后台命令运行中';

  @override
  String get sidebarUnread => '未读';

  @override
  String sidebarHoverModel(String model) {
    return '模型：$model';
  }

  @override
  String get sidebarDone => '已完成';

  @override
  String get sidebarArchived => '已归档';

  @override
  String sidebarArchivedIn(String folder) {
    return '$folder · 已归档';
  }

  @override
  String get sidebarOpenFolder => '打开文件夹…';

  @override
  String get sidebarAgents => '智能体';

  @override
  String get sidebarCollapseAll => '全部折叠';

  @override
  String get sidebarExpandAll => '全部展开';

  @override
  String get sidebarAttentionTitle => '优先关注';

  @override
  String get sidebarAttentionNeedsYou => '需要关注';

  @override
  String get sidebarAttentionRecentCompleted => '最近完成';

  @override
  String get sidebarAttentionMarkAllRead => '全部标为已读';

  @override
  String get sidebarAttentionEmpty => '暂无需要关注的对话';

  @override
  String get sidebarAttentionApproval => '待审批';

  @override
  String get sidebarAttentionQuestion => '待回答';

  @override
  String get sidebarAttentionPlan => '计划待确认';

  @override
  String get sidebarAttentionNewReply => '新回复';

  @override
  String get sidebarAttentionSearchPlaceholder => '搜索对话…';

  @override
  String get sidebarAttentionFilterAll => '全部';

  @override
  String get sidebarAttentionNoMatch => '暂无匹配的对话';

  @override
  String get sidebarNoMatchingAgents => '没有匹配的智能体';

  @override
  String get sidebarNoAgentsYet => '还没有智能体';

  @override
  String get sidebarHideArchived => '隐藏已归档';

  @override
  String sidebarArchivedCount(int count) {
    return '已归档 · $count';
  }

  @override
  String get sidebarSearchAgents => '搜索智能体…';

  @override
  String get ideChatHistory => '历史智能体';

  @override
  String get ideChatShowArchived => '显示已归档的智能体';

  @override
  String get ideChatNoAgents => '此项目中没有智能体';

  @override
  String sidebarNewAgentIn(String project) {
    return '在 $project 中新对话';
  }

  @override
  String get newChatRemoteGroup => '远程';

  @override
  String get newChatOpenRemoteDetail => '通过 SSH 打开主机上的文件夹';

  @override
  String get newChatWorkingFolder => '在哪个文件夹中工作';

  @override
  String get newChatNoFolder => '不使用文件夹';

  @override
  String get newChatNoFolderDetail => '在桌面中工作';

  @override
  String newChatOpenFrom(String app) {
    return '从$app打开';
  }

  @override
  String get sidebarPin => '置顶';

  @override
  String get sidebarUnpin => '取消置顶';

  @override
  String get sidebarArchive => '归档';

  @override
  String get sidebarUnarchive => '取消归档';

  @override
  String sidebarPinCount(int count) {
    return '置顶 $count 个智能体';
  }

  @override
  String sidebarUnpinCount(int count) {
    return '取消置顶 $count 个智能体';
  }

  @override
  String sidebarArchiveCount(int count) {
    return '归档 $count 个智能体';
  }

  @override
  String sidebarUnarchiveCount(int count) {
    return '取消归档 $count 个智能体';
  }

  @override
  String sidebarDeleteCount(int count) {
    return '删除 $count 个智能体';
  }

  @override
  String get sidebarCopySessionId => '复制会话 ID';

  @override
  String sidebarOpenStash(int id) {
    return '打开 Stash #$id';
  }

  @override
  String get sidebarFork => 'Fork 对话';

  @override
  String get sidebarDetachAside => '从主对话分离';

  @override
  String get btwCommandDetail => '在旁边另开一个对话提问';

  @override
  String get forkCommandDetail => 'Fork 当前对话并打开新对话';

  @override
  String get forkUnavailable => '此对话暂不能 Fork：要先发过消息，且所用的智能体支持 Fork。';

  @override
  String get sidebarFoldAsides => '收起子对话';

  @override
  String sidebarUnfoldAsides(int count) {
    return '展开 $count 个子对话';
  }

  @override
  String sidebarShowMore(int count) {
    return '显示更多（$count）';
  }

  @override
  String get sidebarShowLess => '收起';

  @override
  String get sidebarNewAgentHere => '在此新建对话';

  @override
  String sidebarRevealIn(String app) {
    return '在$app中显示';
  }

  @override
  String get sidebarSortByTime => '按时间排序';

  @override
  String get sidebarArchiveAll => '全部归档';

  @override
  String get sidebarUnarchiveAll => '全部取消归档';

  @override
  String get sidebarDeleteArchived => '删除全部已归档';

  @override
  String get sidebarRemoveFromList => '从列表移除';

  @override
  String sidebarAgentDeleted(String title) {
    return '已删除「$title」';
  }

  @override
  String sidebarAgentsDeleted(int count) {
    return '已删除 $count 个智能体';
  }

  @override
  String sidebarProjectRemoved(String name) {
    return '已从列表移除「$name」';
  }

  @override
  String sidebarWorkspaceDeleted(String name) {
    return '已删除工作区「$name」';
  }

  @override
  String get sidebarDropToPin => '拖到这里置顶';

  @override
  String get sidebarMoreActions => '更多操作…';

  @override
  String get sidebarChangeIcon => '更改图标…';

  @override
  String sidebarProjectIcon(String project) {
    return '更改 $project 的图标';
  }

  @override
  String get iconPickerEmoji => 'Emoji';

  @override
  String get iconPickerIcons => '图标';

  @override
  String get iconPickerCustom => '自定义';

  @override
  String get iconPickerRemove => '移除';

  @override
  String get iconPickerSearch => '搜索…';

  @override
  String get iconPickerRandom => '随机';

  @override
  String get iconPickerRecent => '最近使用';

  @override
  String get iconPickerNoResults => '没有找到';

  @override
  String get iconPickerDefaultColor => '默认颜色';

  @override
  String get iconPickerUpload => '上传图片';

  @override
  String get iconPickerUploadHint => '上传、拖入或粘贴图片：PNG、JPG、WebP、GIF、SVG，5 MB 以内';

  @override
  String get iconPickerDropHere => '将图片拖到这里';

  @override
  String get iconPickerUploaded => '已上传';

  @override
  String get iconPickerFoundInProject => '项目里找到的';

  @override
  String get iconPickerDeleteFromLibrary => '从图库删除';

  @override
  String get iconPickerBrands => '品牌';

  @override
  String get iconPickerSiteIcon => '使用网站图标';

  @override
  String iconPickerSiteIconNone(String host) {
    return '没有在 $host 找到图标';
  }

  @override
  String get iconUploadTooLarge => '文件超过 5 MB';

  @override
  String get iconUploadUnsupported => '不是 PNG、JPG、WebP、GIF 或 SVG 图片';

  @override
  String get iconUploadUnreadable => '无法读取文件';

  @override
  String get emojiGroupSmileys => '笑脸和情感';

  @override
  String get emojiGroupPeople => '人物和身体';

  @override
  String get emojiGroupAnimals => '动物和自然';

  @override
  String get emojiGroupFood => '食物和饮料';

  @override
  String get emojiGroupTravel => '旅行和地点';

  @override
  String get emojiGroupActivities => '活动';

  @override
  String get emojiGroupObjects => '物品';

  @override
  String get emojiGroupSymbols => '符号';

  @override
  String get emojiGroupFlags => '旗帜';

  @override
  String get workspaceBackToChat => '返回聊天';

  @override
  String get workspaceNotEnoughRoom => '此屏幕空间不足';

  @override
  String get workspaceWindowGrows => '窗口将扩大以容纳';

  @override
  String get workspaceCopyPath => '复制路径';

  @override
  String workspaceOpenIn(String app) {
    return '在 $app 中打开';
  }

  @override
  String get workspaceChooseEditor => '选择编辑器';

  @override
  String get workspaceFinder => '访达';

  @override
  String get workspaceFileExplorer => '文件资源管理器';

  @override
  String get workspaceFileManager => '文件管理器';

  @override
  String get workspaceTerminalApp => '终端';

  @override
  String get workspaceWindowsTerminal => 'Windows 终端';

  @override
  String get workspaceKeepOnTopUnavailable => '窗口置顶仅在桌面应用中可用';

  @override
  String get workspaceUnpinWindow => '取消窗口置顶';

  @override
  String get workspacePinWindow => '将窗口置顶';

  @override
  String get chatConversation => '对话';

  @override
  String get chatBackEsc => '返回 (Esc)';

  @override
  String get chatBack => '返回';

  @override
  String get statusRunningInBackground => '在后台运行';

  @override
  String chatToolCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个工具',
    );
    return '$_temp0';
  }

  @override
  String chatTokens(String tokens) {
    return '$tokens token';
  }

  @override
  String durationSeconds(int seconds) {
    return '$seconds秒';
  }

  @override
  String durationMinutesSeconds(int minutes, int seconds) {
    return '$minutes分$seconds秒';
  }

  @override
  String durationHoursMinutes(int hours, int minutes) {
    return '$hours小时$minutes分';
  }

  @override
  String get agentStateRunningInBackground => '在后台运行';

  @override
  String get agentElapsedHint => '已运行时长：续跑的各次累计在内';

  @override
  String get agentStateRunning => '运行中';

  @override
  String get agentStateDone => '已完成';

  @override
  String get agentStateFailed => '失败';

  @override
  String chatSubagentSemantics(String description, String status) {
    return '子智能体 $description，$status';
  }

  @override
  String get chatAgentMessageSent => '发来消息';

  @override
  String chatAgentMessageSemantics(String agent) {
    return '来自子智能体 $agent 的消息';
  }

  @override
  String get chatOpensItsConversation => '打开其对话';

  @override
  String get chatLoadEarlier => '加载更早的消息';

  @override
  String get chatReload => '重新加载（在别处有新消息）';

  @override
  String get chatStop => '停止';

  @override
  String get chatKeepRunningHint => '让它继续运行，智能体接着往下进行';

  @override
  String get chatBackground => '转到后台';

  @override
  String get stepThinking => '正在思考';

  @override
  String get stepThought => '已思考';

  @override
  String get stepBriefly => '片刻';

  @override
  String get toolReading => '正在读取';

  @override
  String get toolRead => '已读取';

  @override
  String get toolGrepping => '正在搜索';

  @override
  String get toolGrepped => '已搜索';

  @override
  String get toolListing => '正在列出';

  @override
  String get toolListed => '已列出';

  @override
  String get toolSearching => '正在搜索';

  @override
  String get toolSearched => '已搜索';

  @override
  String get toolEditing => '正在编辑';

  @override
  String get toolEdited => '已编辑';

  @override
  String get toolEditFailed => '编辑失败';

  @override
  String get toolEditDenied => '编辑被拒';

  @override
  String get toolWriting => '正在写入';

  @override
  String get toolWrote => '已写入';

  @override
  String get toolWriteFailed => '写入失败';

  @override
  String get toolWriteDenied => '写入被拒';

  @override
  String get toolRunning => '正在运行';

  @override
  String get toolRan => '已运行';

  @override
  String get toolFetching => '正在获取';

  @override
  String get toolFetched => '已获取';

  @override
  String get toolAgent => '智能体';

  @override
  String get toolUpdatingTodos => '正在更新待办';

  @override
  String get toolUpdatedTodos => '已更新待办';

  @override
  String todoCount(int done, int total) {
    return '待办 $done/$total';
  }

  @override
  String get todoAllDone => '全部完成';

  @override
  String get todoBoardExpand => '展开计划';

  @override
  String get todoBoardCollapse => '收起计划';

  @override
  String get todoNone => '列表为空';

  @override
  String get todoAdded => '添加待办';

  @override
  String get todoStarted => '开始待办';

  @override
  String get todoCompleted => '完成待办';

  @override
  String get todoRemoved => '删除待办';

  @override
  String get todoUpdated => '更新待办';

  @override
  String get todoChecked => '查看待办';

  @override
  String get toolSending => '正在说';

  @override
  String get toolSent => '说';

  @override
  String get toolAsking => '正在提问';

  @override
  String get toolAsked => '提问';

  @override
  String get toolQuestionSkipped => '已跳过提问';

  @override
  String get toolUsing => '正在使用';

  @override
  String get toolUsed => '已使用';

  @override
  String get toolGeneratingImage => '正在生成图片';

  @override
  String get toolGeneratedImage => '已生成图片';

  @override
  String get toolImageFailed => '图片未生成';

  @override
  String get toolImageWaiting => '生成图片';

  @override
  String get imagePickTitle => '选择用来生成的模型';

  @override
  String get imagePickGenerate => '生成';

  @override
  String get imagePickDecline => '不生成';

  @override
  String get imageSetDefault => '设为默认';

  @override
  String get imageDefaultSet => '已设为默认图片模型';

  @override
  String get imageCopyPrompt => '复制提示词';

  @override
  String get toolProposingGoal => '正在提议目标';

  @override
  String get toolProposedGoal => '提议目标';

  @override
  String get toolReadingOutput => '正在读取输出';

  @override
  String get toolReadOutput => '已读取输出';

  @override
  String get toolStopping => '正在停止';

  @override
  String get toolStopped => '已停止';

  @override
  String get toolListingTasks => '正在列出后台任务';

  @override
  String get toolListedTasks => '已列出后台任务';

  @override
  String get toolSendingTaskInput => '正在向任务发送输入';

  @override
  String get toolSentTaskInput => '已向任务发送输入';

  @override
  String get toolManagingTask => '正在管理任务';

  @override
  String get toolManagedTask => '已管理任务';

  @override
  String get toolSchedulingCron => '正在创建定时任务';

  @override
  String get toolScheduledCron => '已创建定时任务';

  @override
  String get toolSettingTimer => '正在设置计时器';

  @override
  String get toolSetTimer => '已设置计时器';

  @override
  String get toolScheduling => '正在调度';

  @override
  String get toolScheduled => '已调度';

  @override
  String get toolScheduleDaemon => '常驻';

  @override
  String get toolListingSubagents => '正在列出子代理';

  @override
  String get toolListedSubagents => '已列出子代理';

  @override
  String get toolStoppingSubagent => '正在停止子代理';

  @override
  String get toolStoppedSubagent => '已停止子代理';

  @override
  String get toolStoppingAllSubagents => '正在停止全部子代理';

  @override
  String get toolStoppedAllSubagents => '已停止全部子代理';

  @override
  String get toolManagingSubagents => '正在管理子代理';

  @override
  String get toolManagedSubagents => '已管理子代理';

  @override
  String toolSubagentCount(int count) {
    return '$count 个子代理';
  }

  @override
  String get toolDefiningSubagent => '正在定义子代理';

  @override
  String get toolDefinedSubagent => '已定义子代理';

  @override
  String get toolReadingMcpResource => '正在读取 MCP 资源';

  @override
  String get toolReadMcpResource => '已读取 MCP 资源';

  @override
  String get toolListingMcpResources => '正在列出 MCP 资源';

  @override
  String get toolListedMcpResources => '已列出 MCP 资源';

  @override
  String get toolAccessingMcpResource => '正在访问 MCP 资源';

  @override
  String get toolAccessedMcpResource => '已访问 MCP 资源';

  @override
  String get toolCheckingSwarmStatus => '正在查看蜂群状态';

  @override
  String get toolCheckedSwarmStatus => '已查看蜂群状态';

  @override
  String get toolAddingSwarmWorker => '正在添加蜂群成员';

  @override
  String get toolAddedSwarmWorker => '已添加蜂群成员';

  @override
  String get toolRemovingSwarmWorker => '正在移除蜂群成员';

  @override
  String get toolRemovedSwarmWorker => '已移除蜂群成员';

  @override
  String get toolSwitchingWorkerModel => '正在切换成员模型';

  @override
  String get toolSwitchedWorkerModel => '已切换成员模型';

  @override
  String get toolListingSwarmModels => '正在列出蜂群模型';

  @override
  String get toolListedSwarmModels => '已列出蜂群模型';

  @override
  String get toolNamingSwarm => '正在命名蜂群';

  @override
  String get toolNamedSwarm => '已命名蜂群';

  @override
  String get toolUpdatingSwarmChannel => '正在更新蜂群频道';

  @override
  String get toolUpdatedSwarmChannel => '已更新蜂群频道';

  @override
  String get toolRunningSwarm => '正在执行蜂群操作';

  @override
  String get toolSwarm => '蜂群';

  @override
  String get toolReadingSwarmBoard => '正在读取蜂群消息板';

  @override
  String get toolReadSwarmBoard => '已读取蜂群消息板';

  @override
  String get toolWaitingSwarmBoard => '正在等待蜂群消息';

  @override
  String get toolWaitedSwarmBoard => '已等待蜂群消息';

  @override
  String get toolReadingBoard => '正在读取消息板';

  @override
  String get toolReadBoard => '已读取消息板';

  @override
  String get toolCheckingTeamStatus => '正在查看团队状态';

  @override
  String get toolCheckedTeamStatus => '已查看团队状态';

  @override
  String get toolNamingBoard => '正在命名协作板';

  @override
  String get toolNamedBoard => '已命名协作板';

  @override
  String get toolPausingMember => '正在暂停';

  @override
  String get toolPausedMember => '已暂停';

  @override
  String get toolResumingMember => '正在恢复';

  @override
  String get toolResumedMember => '已恢复';

  @override
  String get toolStoppingWorker => '正在停止成员';

  @override
  String get toolStoppedWorker => '已停止成员';

  @override
  String get toolManagingTeam => '正在管理协作';

  @override
  String get toolManagedTeam => '已管理协作';

  @override
  String get goalAdopt => '设为目标';

  @override
  String get goalAdopted => '已设为目标';

  @override
  String get goalLabel => '目标';

  @override
  String get goalWorking => '进行中';

  @override
  String get goalWaiting => '等待中';

  @override
  String get goalNeedsYou => '等你回复';

  @override
  String get goalMet => '已达成';

  @override
  String get goalFailed => '无法达成';

  @override
  String goalChecks(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已检查 $count 次',
    );
    return '$_temp0';
  }

  @override
  String get goalLastCheck => '上次检查';

  @override
  String get goalEdit => '修改目标';

  @override
  String get goalClear => '清除目标';

  @override
  String get goalClearConfirm => '清除这个目标？';

  @override
  String get goalSet => '设定目标';

  @override
  String get goalDismiss => '关闭';

  @override
  String get goalStopsTurn => '将中断当前这一轮，立即生效';

  @override
  String imageChip(int number) {
    return '图片 $number';
  }

  @override
  String imageReferenceRemoved(int number) {
    return '[图片 $number]';
  }

  @override
  String pastedTextChip(int number) {
    return '粘贴的文本 #$number';
  }

  @override
  String quoteChip(int number) {
    return '引用 #$number';
  }

  @override
  String get chatQuote => '引用';

  @override
  String get chatQuoteAside => '顺带一提';

  @override
  String get chatOpenLink => '打开';

  @override
  String get chatCopyAsImageFailed => '无法将所选内容复制为图片。';

  @override
  String pastedTextGone(String path) {
    return '这段粘贴的内容已不在 $path。';
  }

  @override
  String pastedTextLines(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '+$count 行',
    );
    return '$_temp0';
  }

  @override
  String get imageCopy => '复制图片';

  @override
  String stepsRead(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '读取 $count 个文件',
    );
    return '$_temp0';
  }

  @override
  String stepsSearched(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '搜索 $count 次',
    );
    return '$_temp0';
  }

  @override
  String stepsListed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '列出 $count 个目录',
    );
    return '$_temp0';
  }

  @override
  String stepsFetched(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '获取 $count 个网页',
    );
    return '$_temp0';
  }

  @override
  String stepsRan(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '运行 $count 条命令',
    );
    return '$_temp0';
  }

  @override
  String stepsBrowsed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '操作浏览器 $count 次',
    );
    return '$_temp0';
  }

  @override
  String stepsUsed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '使用 $count 个工具',
    );
    return '$_temp0';
  }

  @override
  String stepsMessaged(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '收发 $count 条信息',
    );
    return '$_temp0';
  }

  @override
  String get stepsSeparator => '，';

  @override
  String stepsThought(String duration) {
    return '思考 $duration';
  }

  @override
  String get turnCopy => '复制回复';

  @override
  String get turnCopyAsImage => '复制为图片';

  @override
  String get turnFork => '从这里 Fork';

  @override
  String get turnRetry => '重试本轮';

  @override
  String get turnCopied => '已复制';

  @override
  String turnSpeed(String speed) {
    return '$speed tok/s';
  }

  @override
  String turnTokens(String tokens) {
    return '$tokens tokens';
  }

  @override
  String turnTokensHint(String input, String output) {
    return '本轮：输入 $input（含缓存），输出 $output';
  }

  @override
  String get turnSpeedHint => '平均输出速度';

  @override
  String get turnOutputTokensHint => '本轮已输出';

  @override
  String get turnSpeedLiveHint => '输出速度（最近 2 秒采样）';

  @override
  String get turnSpeedEstimatedHint => '预估输出速度';

  @override
  String get turnDurationHint => '本轮耗时';

  @override
  String get turnCostHint => '本轮花费';

  @override
  String turnWorked(String duration) {
    return '已处理 $duration';
  }

  @override
  String turnStopped(String duration) {
    return '处理 $duration 后停止';
  }

  @override
  String get planCardLabel => '计划';

  @override
  String planCardRound(int round) {
    return 'v$round';
  }

  @override
  String get planDrafting => '起草中';

  @override
  String get planAwaiting => '待开始';

  @override
  String get planApproved => '已批准';

  @override
  String get planSentBack => '已退回';

  @override
  String get planStart => '开始执行';

  @override
  String get planStartHint => '退出计划模式，按此计划开始执行';

  @override
  String get planStartMessage => '按计划开始执行';

  @override
  String turnFiles(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个文件',
    );
    return '$_temp0';
  }

  @override
  String toolLines(String range) {
    return '第 $range 行';
  }

  @override
  String get commandStarted => '已启动';

  @override
  String get commandInBackground => '在后台';

  @override
  String get commandCopyCommand => '复制命令';

  @override
  String get commandCopyOutput => '复制输出';

  @override
  String get commandMoveToBackground => '转到后台';

  @override
  String get commandMore => '更多';

  @override
  String get chatSubagent => '子智能体';

  @override
  String get chatLoadingHistory => '正在加载对话…';

  @override
  String get activityCompacting => '正在压缩对话';

  @override
  String get noticeCompacted => '对话已压缩';

  @override
  String get noticeCompactedAuto => '对话已自动压缩';

  @override
  String get noticeCompactedTooLong => '对话已提前压缩：服务商以超出模型上下文为由拒绝了请求';

  @override
  String noticeCompactedTooLongWindow(String window) {
    return '对话已提前压缩：服务商以超出模型上下文为由拒绝了请求，模型实际能用的比设定的 $window 小';
  }

  @override
  String noticeCompactedTokens(String tokens) {
    return '$tokens token';
  }

  @override
  String noticeCompactedFromTo(String before, String after) {
    return '$before → $after token';
  }

  @override
  String noticeKernelSwitch(String from, String to) {
    return '上下文已从 $from 无损转到 $to';
  }

  @override
  String noticeAccountSwitch(String target, String account) {
    return '$target 账号已切换为 $account';
  }

  @override
  String noticeAccountSwitchUnknown(String target) {
    return '$target 账号已切换';
  }

  @override
  String get activityPlanning => '正在规划下一步';

  @override
  String get activityRetrying => '正在重试请求';

  @override
  String get activityRunningTool => '正在执行工具';

  @override
  String get activityWaitingSubagent => '正在等待子智能体';

  @override
  String get activityMusings =>
      '冥思苦想\n琢磨一下\n慢慢酝酿\n深思熟虑\n文火慢炖\n修修补补\n融会贯通\n反复掂量\n连点成线\n追一个直觉\n酝酿计划\n孵化方案\n权衡利弊\n理清头绪\n赶着一群 token\n召唤上下文\n请教小黄鸭\n在餐巾纸上打草稿\n眯眼看 diff\n数括号\n和编译器交朋友\n与类型系统谈判\n驯服边界情况\n追踪调用栈\n翻阅文档\n探索代码库\n摇一摇魔法 8 号球\n绑定 Monad\n求问神谕\n打磨计划\n打个腹稿\n掐指一算\n抽丝剥茧\n顺藤摸瓜\n在脑子里跑一遍\n把思路捋直\n拆解问题';

  @override
  String activityMusingsCommand(String name) {
    return '对着 $name 的输出点点头\n品一品 $name 的输出\n给 $name 的输出划重点\n看 $name 跑出了什么名堂\n把 $name 的结果过一遍';
  }

  @override
  String activityMusingsCommandFailed(String name) {
    return '和 $name 的报错大眼瞪小眼\n盯着 $name 的报错挠头\n给 $name 的报错号号脉\n琢磨 $name 为什么不高兴\n顺着 $name 的报错往回找';
  }

  @override
  String activityMusingsRead(String name) {
    return '把 $name 翻来覆去地看\n在 $name 里找线头\n跟 $name 混个脸熟\n在 $name 的字里行间找答案\n把 $name 记在心里';
  }

  @override
  String activityMusingsEdit(String name) {
    return '欣赏刚改好的 $name\n替 $name 捏把汗\n回头再瞄一眼 $name\n想想 $name 还缺点啥\n给 $name 收个尾';
  }

  @override
  String activityMusingsSearch(String name) {
    return '在 $name 处结果里淘金\n从 $name 处结果里挑出真身\n顺着 $name 条线索摸过去';
  }

  @override
  String activityMusingsFolder(String name) {
    return '在 $name 里东张西望\n给 $name 点个名\n摸清 $name 的家底';
  }

  @override
  String activityMusingsWeb(String name) {
    return '从 $name 抄点笔记\n消化 $name 上看来的东西';
  }

  @override
  String activityMusingsAgent(String name) {
    return '听 $name 汇报\n批改 $name 交上来的作业\n消化 $name 带回来的情报';
  }

  @override
  String activityMusingsMcp(String name) {
    return '拆 $name 寄回来的包裹\n看 $name 回了些什么';
  }

  @override
  String get activityMusingsBrowser => '端详页面截图\n看看浏览器里发生了什么';

  @override
  String get activityMusingsImage => '端详刚画好的图\n给新图挑挑刺';

  @override
  String get activityMusingsDenied => '收到，换条路走\n另想办法';

  @override
  String get composerCommands => '命令';

  @override
  String get composerMentions => '文件和对话';

  @override
  String get composerPlaceholder => '规划、搜索、构建任何内容  ·  拖入或粘贴文件  / 命令';

  @override
  String composerApprovalTitle(String agent) {
    return '$agent 应如何获得批准？';
  }

  @override
  String get composerApprovalDefault => '逐项批准';

  @override
  String get composerApprovalDefaultDetail => '编辑和命令前都先询问';

  @override
  String get composerApprovalAcceptEdits => '自动接受编辑';

  @override
  String get composerApprovalAcceptEditsDetail => '直接编辑文件，运行命令前询问';

  @override
  String get composerApprovalAuto => '替我批准';

  @override
  String get composerApprovalAutoDetail => '安全的自动通过，有风险的拦下';

  @override
  String get composerApprovalDontAsk => '仅限已允许';

  @override
  String get composerApprovalDontAskDetail => '未预先允许的一律拒绝';

  @override
  String get composerApprovalFullAccess => '完全访问';

  @override
  String get composerApprovalFullAccessDetail => '不做任何检查，编辑和命令直接执行';

  @override
  String get composerModeAgentDetail => '规划、编辑并运行代码';

  @override
  String get composerModeAskDetail => '讨论思路并给出修改建议';

  @override
  String get composerModePlanDetail => '先调研规划，再动手实现';

  @override
  String get composerModeSwarmDetail => '多智能体并行协作完成任务';

  @override
  String get composerContextUsage => '上下文用量';

  @override
  String get composerSend => '发送  ↵';

  @override
  String get composerStop => '停止';

  @override
  String get composerSettingContext => '上下文';

  @override
  String get composerSettingEffort => '推理强度';

  @override
  String get composerNoResults => '无结果';

  @override
  String stripOpen(String name) {
    return '打开 $name';
  }

  @override
  String stripRunningElapsed(String elapsed) {
    return '运行中 · $elapsed';
  }

  @override
  String stripFilesChanged(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已更改 $count 个文件',
    );
    return '$_temp0';
  }

  @override
  String stripAgentsRunning(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个子代理运行中',
    );
    return '$_temp0';
  }

  @override
  String stripTasksRunning(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个后台任务运行中',
    );
    return '$_temp0';
  }

  @override
  String stripHandedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个子对话',
    );
    return '$_temp0';
  }

  @override
  String stripHandedWaiting(int count) {
    return '$count 等你回答';
  }

  @override
  String stripHandedRunning(int count) {
    return '$count 进行中';
  }

  @override
  String get stripArchiveFinished => '归档已结束项';

  @override
  String get stripUndoAll => '全部撤销';

  @override
  String get stripKeepAll => '全部保留';

  @override
  String get stripAlwaysAccept => '永久接受';

  @override
  String get stripKeep => '保留';

  @override
  String get stripUndo => '撤销';

  @override
  String get agentKeepFile => '保留当前';

  @override
  String get agentUndoFile => '撤销当前';

  @override
  String get agentPreviousChange => '上一处更改';

  @override
  String get agentNextChange => '下一处更改';

  @override
  String get agentMoreActions => '更多操作';

  @override
  String get stripChangeAdded => '新增';

  @override
  String get stripChangeModified => '已修改';

  @override
  String get stripChangeDeleted => '已删除';

  @override
  String get stripChangeConflict => '智能体改完后这个文件又被改过，无法自动撤销智能体的改动。请手动处理后再保留。';

  @override
  String get stripChangeUntracked => '不知道改动前的内容（文件过大存不下，或智能体没有提供）：只能保留，无法撤销。';

  @override
  String get stripChangesDiff => '智能体改动';

  @override
  String get usageUsed => '已用';

  @override
  String get usageContextWindow => '上下文窗口';

  @override
  String usageTokensSummary(String used, String total, String percent) {
    return '$used / $total token · $percent%';
  }

  @override
  String get usageReservedForCompaction => '为压缩预留';

  @override
  String get usageCompactContext => '压缩上下文';

  @override
  String get usagePromptCache => '提示缓存';

  @override
  String usageCacheLast(String read, String written, String uncached) {
    return '最近一次请求：读取 $read · 写入 $written · 未缓存 $uncached';
  }

  @override
  String usageCacheOverall(String percent) {
    return '主对话 $percent%';
  }

  @override
  String usageCacheConversation(String read, String written, String percent) {
    return '主对话：读取 $read · 写入 $written · 命中 $percent%';
  }

  @override
  String get usageCacheExcludes => '不含子智能体、压缩及 CLI 的附带请求';

  @override
  String get usagePlanUsage => '套餐用量';

  @override
  String get usageThisSession => '本次会话';

  @override
  String get usageCheckingLimits => '正在获取额度…';

  @override
  String get usageLimitsUnavailable => '暂时获取不到额度，稍后重新打开再试。';

  @override
  String get usageLimitsAfterMessage => '额度随对话自动更新，对话后即可看到。';

  @override
  String usageResets(String when) {
    return '$when重置';
  }

  @override
  String usageInMinutes(int minutes) {
    return '$minutes分钟后';
  }

  @override
  String usageInHours(int hours) {
    return '$hours小时后';
  }

  @override
  String usageInHoursMinutes(int hours, int minutes) {
    return '$hours小时$minutes分钟后';
  }

  @override
  String usageInDays(int days) {
    return '$days天后';
  }

  @override
  String usageInDaysHours(int days, int hours) {
    return '$days天$hours小时后';
  }

  @override
  String healthStopped(String name) {
    return '$name 已停止';
  }

  @override
  String healthFolderGone(String folder) {
    return '项目文件夹不存在：$folder';
  }

  @override
  String get healthHideDetails => '隐藏详细信息';

  @override
  String get markdownDetails => '详细信息';

  @override
  String get healthDetails => '详细信息';

  @override
  String get healthRetry => '重试';

  @override
  String get interactionOther => '其他';

  @override
  String get interactionTypeYourAnswer => '输入你的回答';

  @override
  String get interactionAllowOnce => '允许一次';

  @override
  String get interactionDeny => '拒绝';

  @override
  String get interactionDenyHint => '告诉智能体改做什么';

  @override
  String interactionStepOf(int step, int total) {
    return '$step / $total';
  }

  @override
  String get interactionSkip => '跳过';

  @override
  String get interactionSubmit => '提交';

  @override
  String get interactionNext => '下一步';

  @override
  String get interactionBack => '上一步';

  @override
  String get interactionCollapse => '收起';

  @override
  String get interactionExpand => '展开';

  @override
  String interactionMoreLines(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '… 还有 $count 行',
    );
    return '$_temp0';
  }

  @override
  String get mcpServers => 'MCP 服务器';

  @override
  String mcpConnectedOf(int connected, int total) {
    return '已连接 $connected/$total';
  }

  @override
  String get mcpRefresh => '刷新';

  @override
  String get mcpNoServers => '此项目未配置 MCP 服务器。';

  @override
  String get mcpConnected => '已连接';

  @override
  String get mcpConnecting => '正在连接…';

  @override
  String get mcpFailed => '失败';

  @override
  String get mcpNeedsSignIn => '需要登录';

  @override
  String get mcpDisabled => '已禁用';

  @override
  String get mcpReconnect => '重新连接';

  @override
  String get mcpSignIn => '登录';

  @override
  String get mcpEnable => '启用';

  @override
  String get mcpDisable => '禁用';

  @override
  String get mcpTest => '测试连接';

  @override
  String get mcpTestAll => '全部重新检测';

  @override
  String get mcpViewLog => '查看日志';

  @override
  String mcpExitCode(int code) {
    return '进程已退出，退出码 $code';
  }

  @override
  String mcpTimedOut(int seconds) {
    return '$seconds 秒内没有响应';
  }

  @override
  String get mcpLog => '输出（stderr）';

  @override
  String get mcpNoLog => '没有任何输出。';

  @override
  String get mcpSignInHint => '在对话的 MCP 服务器面板或用 /mcp 登录。';

  @override
  String get mcpProbeNote =>
      '启动后用 MCP 的 initialize 握手检测，与 `claude mcp list` 的检测方式相同。';

  @override
  String queuedMessages(int count) {
    return '$count 条排队中 · 当前任务结束后依次发送';
  }

  @override
  String queuedAllHeld(int count) {
    return '$count 条待定 · 不会自动发送';
  }

  @override
  String queuedMixed(int active, int held) {
    return '$active 条排队中 · $held 条待定';
  }

  @override
  String get queuedHeldBadge => '待定';

  @override
  String get queuedHold => '设为待定（任务结束后不自动发送）';

  @override
  String get queuedUnhold => '恢复自动发送';

  @override
  String get queuedSend => '立即发送';

  @override
  String queuedImages(int count) {
    return '$count 张图片';
  }

  @override
  String get queuedEdit => '撤回并编辑';

  @override
  String get queuedSendNow => '中断当前任务，立即发送';

  @override
  String get queuedRemove => '移出队列';

  @override
  String replySuggestionHint(String key) {
    return '单击放进输入框，双击直接发送，按住 $key 单击可多选';
  }

  @override
  String get stopConfirmMessage => '要停止 Agent 吗？';

  @override
  String stopConfirmDetail(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '后台运行中的 $count 个任务也会一并停止。',
    );
    return '$_temp0';
  }

  @override
  String get stopConfirmStop => '停止';

  @override
  String get stopConfirmOrchestratorMessage => '要停止全部编排器吗？';

  @override
  String stopConfirmOrchestratorDetail(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '当前有 $count 个编排成员仍在运行，停止后可随时继续。',
    );
    return '$_temp0';
  }

  @override
  String stopConfirmOrchestratorAndBackgroundDetail(
    int orchestratorCount,
    int backgroundCount,
  ) {
    return '当前运行中的 $orchestratorCount 个编排成员和 $backgroundCount 个后台任务都会一并停止。';
  }

  @override
  String get stopConfirmOrchestratorStop => '全部停止';

  @override
  String get composerStopOrchestrator => '停止全部编排器';

  @override
  String get tabClose => '关闭';

  @override
  String get tabCloseOthers => '关闭其他';

  @override
  String get tabCloseToTheRight => '关闭右侧';

  @override
  String get tabCloseSaved => '关闭已保存';

  @override
  String get tabCloseAll => '全部关闭';

  @override
  String get fileLinkOpen => '打开';

  @override
  String get fileLinkOpenInPanel => '在侧边栏中打开';

  @override
  String get fileLinkPreview => '预览';

  @override
  String get fileLinkOpenInBrowser => '在浏览器中打开';

  @override
  String get tabCopyPath => '复制路径';

  @override
  String get tabCopyRelativePath => '复制相对路径';

  @override
  String get tabRevealInExplorerView => '在资源管理器视图中显示';

  @override
  String get tabMoreActions => '更多操作…';

  @override
  String get markdownShowPreview => '预览';

  @override
  String get markdownShowSource => 'Markdown';

  @override
  String get markdownFindInSource => '预览中不能查找，已切换到 Markdown 源码。';

  @override
  String markdownPasteFolder(String name) {
    return '不能把文件夹粘贴到文档里：$name';
  }

  @override
  String get markdownPasteLargeTitle => '复制大文件？';

  @override
  String markdownPasteLargeMessage(String name, String size) {
    return '$name 有 $size，确定复制到文档旁边吗？';
  }

  @override
  String get markdownPasteLargeConfirm => '复制';

  @override
  String markdownPasteFailed(String name, String error) {
    return '无法粘贴 $name：$error';
  }

  @override
  String get markdownPasteMoved => '粘贴期间文档被修改，链接已插入到文末。';

  @override
  String tabCloseNamed(String name) {
    return '关闭 $name';
  }

  @override
  String tabDeleted(String name) {
    return '$name (已删除)';
  }

  @override
  String get commonDismiss => '关闭';

  @override
  String layoutTogglePrimarySideBar(String keybinding) {
    return '切换主侧边栏 ($keybinding)';
  }

  @override
  String layoutTogglePanel(String keybinding) {
    return '切换面板 ($keybinding)';
  }

  @override
  String layoutToggleChat(String keybinding) {
    return '切换聊天 ($keybinding)';
  }

  @override
  String get dialogCloseDialog => '关闭对话框';

  @override
  String get menuDismissMenu => '关闭菜单';

  @override
  String get notificationsHide => '隐藏通知';

  @override
  String get notificationsNone => '没有通知';

  @override
  String get notificationsNoNew => '没有新通知';

  @override
  String notificationsNew(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 条新通知',
    );
    return '$_temp0';
  }

  @override
  String get notificationsCenterNoNew => '没有新通知';

  @override
  String get notificationsCenterTitle => '通知';

  @override
  String get notificationsClearAll => '清除所有通知';

  @override
  String get notificationsCollapse => '折叠通知';

  @override
  String get notificationsExpand => '展开通知';

  @override
  String get notificationsMoreActions => '更多操作...';

  @override
  String get notificationsClear => '清除通知';

  @override
  String notificationsSource(String source) {
    return '来源: $source';
  }

  @override
  String explorerCannotReadFolder(String error) {
    return '无法读取文件夹: $error';
  }

  @override
  String get explorerSymbolicLink => '符号链接';

  @override
  String explorerSymbolicLinkTarget(String target) {
    return '符号链接 → $target';
  }

  @override
  String get explorerBrokenSymbolicLink => '失效的符号链接';

  @override
  String explorerBrokenSymbolicLinkTarget(String target) {
    return '失效的符号链接 → $target';
  }

  @override
  String get explorerNameRequired => '必须提供文件或文件夹名称。';

  @override
  String get explorerNameStartsWithSlash => '文件或文件夹名称不能以斜杠开头。';

  @override
  String explorerNameExists(String name) {
    return '此位置已存在文件或文件夹 $name。请选择其他名称。';
  }

  @override
  String explorerNameInvalid(String name) {
    return '名称 $name 不是有效的文件或文件夹名称。请选择其他名称。';
  }

  @override
  String get explorerNameWhitespace => '在文件或文件夹名称中检测到前导或尾随空格。';

  @override
  String get explorerMoveToTrash => '移到废纸篓';

  @override
  String explorerDeleteFolderUnsaved(int count, String name) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '你正在删除文件夹 $name，其中 $count 个文件有未保存的更改。是否继续?',
    );
    return '$_temp0';
  }

  @override
  String explorerDeleteFileUnsaved(String name) {
    return '你正在删除有未保存更改的 $name。是否继续?';
  }

  @override
  String get explorerChangesLost => '如果不保存，你的更改将丢失。';

  @override
  String explorerConfirmDeleteFolder(String name) {
    return '确定要删除“$name”及其内容吗?';
  }

  @override
  String explorerConfirmDeleteFile(String name) {
    return '确定要删除“$name”吗?';
  }

  @override
  String get explorerRestoreFromTrash => '可以从废纸篓还原此文件。';

  @override
  String explorerConfirmPermanentDeleteFolder(String name) {
    return '确定要永久删除“$name”及其内容吗?';
  }

  @override
  String explorerConfirmPermanentDeleteFile(String name) {
    return '确定要永久删除“$name”吗?';
  }

  @override
  String get explorerIrreversible => '此操作不可逆!';

  @override
  String get explorerRestoreWithUndo => '可以使用“撤销”命令还原此文件。';

  @override
  String get explorerDeleteFilesUnsaved => '你正在删除有未保存更改的文件。是否继续?';

  @override
  String explorerConfirmDeleteMultiple(int count) {
    return '确定要删除以下 $count 个文件/目录及其内容吗?';
  }

  @override
  String explorerConfirmPermanentDeleteMultiple(int count) {
    return '确定要永久删除以下 $count 个文件/目录及其内容吗?';
  }

  @override
  String get explorerRestoreFilesFromTrash => '可以从废纸篓还原这些文件。';

  @override
  String get explorerRestoreFilesWithUndo => '可以使用“撤销”命令还原这些文件。';

  @override
  String explorerMoreFilesNotShown(int count) {
    return '...另有 $count 个文件未显示';
  }

  @override
  String get explorerTrashFailed => '无法通过废纸篓删除。是否改为永久删除?';

  @override
  String get explorerDeletePermanently => '永久删除';

  @override
  String get explorerPasteIntoAncestor => '要粘贴的文件是目标文件夹的上级';

  @override
  String explorerUploading(int done, int total) {
    return '正在上传文件… $done/$total';
  }

  @override
  String explorerDownloading(int done, int total) {
    return '正在下载文件… $done/$total';
  }

  @override
  String get explorerDownload => '下载...';

  @override
  String explorerDownloadExists(String folder) {
    return '$folder 里已有同名的文件或文件夹，要替换吗？';
  }

  @override
  String get explorerDownloadReplace => '替换';

  @override
  String get explorerPreparingTransfer => '正在准备文件…';

  @override
  String composerCopyToHostFailed(String error) {
    return '无法把文件复制到远程主机：$error';
  }

  @override
  String get explorerNewFile => '新建文件...';

  @override
  String get explorerNewFolder => '新建文件夹...';

  @override
  String get explorerRevealInFinder => '在访达中显示';

  @override
  String get explorerFindInFolder => '在文件夹中查找...';

  @override
  String get explorerOpenInTerminal => '在终端中打开';

  @override
  String get explorerRename => '重命名...';

  @override
  String get findNoResults => '无结果';

  @override
  String findMatchOf(String current, String total) {
    return '第 $current 项，共 $total 项';
  }

  @override
  String get findFind => '查找';

  @override
  String get findMatchCase => '区分大小写';

  @override
  String get findWholeWord => '全字匹配';

  @override
  String get findRegularExpression => '使用正则表达式';

  @override
  String get findPreviousMatch => '上一个匹配项';

  @override
  String get findNextMatch => '下一个匹配项';

  @override
  String get findClose => '关闭查找';

  @override
  String get findReplace => '替换';

  @override
  String get findReplaceMatch => '替换';

  @override
  String get findReplaceAll => '全部替换';

  @override
  String get findToggleReplace => '切换替换';

  @override
  String get settingsTitle => '设置';

  @override
  String get settingsSectionLanguage => '区域和语言';

  @override
  String get settingsSectionKeyboard => '键盘快捷方式';

  @override
  String get settingsSectionDataDirectory => '数据目录';

  @override
  String get settingsSectionGeneral => '通用';

  @override
  String get settingsGroupPreferences => '偏好设置';

  @override
  String get settingsGroupAdvanced => '高级';

  @override
  String get generalSettingsTitle => '通用';

  @override
  String get generalSettingsCommitAttribution => '提交署名';

  @override
  String get generalSettingsCommitAttributionDescription =>
      'Agent 在它写的提交和 Pull Request 中添加的署名。更改对之后启动的 Agent 生效；目前仅支持 Claude Code。';

  @override
  String get generalSettingsClaudeCore => '内核';

  @override
  String get generalSettingsClaudeCoreDescription =>
      'Claude Code CLI：Anthropic 官方程序，沿用本机的登录和配置，用 Claude 订阅请选它。内置：BaoCode 自带，只用 设置 → 模型 里添加的模型。默认：本机装有 Claude Code 时用 CLI，没有时用内置内核；选 CLI 而本机没有时会自动下载。改动对新开的会话生效。';

  @override
  String get generalSettingsClaudeCoreBuiltin => '内置';

  @override
  String get generalSettingsClaudeCoreCli => 'Claude Code CLI';

  @override
  String get generalSettingsQueuedMessages => '工作中发送的消息';

  @override
  String get generalSettingsQueuedMessagesDescription =>
      'Agent 还在工作时发出的消息何时被处理。更改对之后发送的消息生效；目前仅支持 Claude Code。';

  @override
  String get generalSettingsQueuedAfterTurn => '当前任务完成后依次执行';

  @override
  String get generalSettingsQueuedDuringTurn => '插入当前任务';

  @override
  String get generalSettingsPromptSuggestions => '推荐回复';

  @override
  String get generalSettingsPromptSuggestionsDescription =>
      '每轮结束后，在输入框上方给出两到四句你可能想发的话：单击放进输入框润色，双击直接发送；按住 ⌘ 或 Ctrl 单击可多选，每句一行；输入框空着时按 Tab 采用第一句。由 Agent 在回复末尾顺手写出，不额外请求模型。从下一条消息起生效。';

  @override
  String generalSettingsCommitAttributionLabel(String name) {
    return '提交署名: $name';
  }

  @override
  String get generalSettingsAttributionAgent => '跟随 Agent';

  @override
  String get generalSettingsAttributionAgentDetail =>
      'Agent 自带的署名（如 Claude Code 的），或你在 ~/.claude/settings.json 中设置的 attribution。';

  @override
  String get generalSettingsAttributionNone => '不署名';

  @override
  String get generalSettingsAttributionNoneDetail =>
      '不在提交和 Pull Request 中添加任何署名。';

  @override
  String get settingsSectionNotifications => '通知';

  @override
  String get notificationsSettingsTitle => '通知';

  @override
  String get notificationsEnabled => 'Agent 需要我时通知我';

  @override
  String get notificationsEnabledDescription =>
      'Agent 向你提问或跑完一轮时，发出系统通知并播放提示音。无论是否开启，应用图标都会显示等待你回复或未读的 Agent 数量。';

  @override
  String get notificationsEvents => '在 Agent 这些时候通知';

  @override
  String get notificationsEventNeedsInput => '需要你回复';

  @override
  String get notificationsEventNeedsInputDetail => '它在提问、请求权限，或等你确认计划。';

  @override
  String get notificationsEventFinished => '跑完一轮';

  @override
  String get notificationsEventFinishedDetail => '它做完了，等你发下一条消息。';

  @override
  String get notificationsWhen => '何时通知';

  @override
  String get notificationsWhenDescription => '窗口在前台、你正在看的那个 Agent，是否也要通知。';

  @override
  String get notificationsWhenUnfocused => '我没在看它时';

  @override
  String get notificationsWhenAlways => '总是';

  @override
  String notificationsWhenLabel(String name) {
    return '何时通知：$name';
  }

  @override
  String get notificationsSound => '提示音';

  @override
  String get notificationsSoundMicrowave => '微波炉“叮”';

  @override
  String get notificationsSoundManOhYeah => 'man-oh-yeah';

  @override
  String get notificationsSoundGulpGulpGulpGulp => 'Gulp Gulp Gulp Gulp';

  @override
  String get notificationsSoundNone => '无';

  @override
  String get notificationsSoundChoose => '选择文件…';

  @override
  String notificationsSoundLabel(String name) {
    return '提示音：$name';
  }

  @override
  String get notificationsSoundPlay => '试听';

  @override
  String get traySettings => '托盘';

  @override
  String get trayEnabledMacOS => '在菜单栏显示图标';

  @override
  String get trayEnabledWindows => '在系统托盘显示图标';

  @override
  String get trayEnabledDescription =>
      '关闭窗口时隐藏到这里，Agent 继续在后台运行；它的菜单列出等待你回复的 Agent，也从这里退出应用。';

  @override
  String get trayShow => '显示 BaoCode';

  @override
  String get trayWaiting => '等待你回复';

  @override
  String trayWaitingCount(int count) {
    return '$count 个等待中';
  }

  @override
  String trayRunning(int count) {
    return '$count 个运行中';
  }

  @override
  String get trayQuit => '退出 BaoCode';

  @override
  String get attentionNeedsInput => '需要你回复';

  @override
  String get attentionFinished => '已完成';

  @override
  String get attentionPlanReady => '计划待确认';

  @override
  String get placeholderBinary => '此文件是二进制文件或使用了不支持的文本编码，所以无法在文本编辑器中显示。';

  @override
  String placeholderTooLarge(String size) {
    return '文件未在文本编辑器中显示，因为它非常大($size)。';
  }

  @override
  String get placeholderNotFound => '无法打开编辑器，因为找不到该文件。';

  @override
  String get placeholderUnexpected => '由于意外错误，无法打开编辑器。';

  @override
  String get placeholderOpenAnyway => '仍然打开';

  @override
  String get changeOpenWith => '打开方式';

  @override
  String get openInDefaultApp => '使用默认应用打开';

  @override
  String openInDefaultAppFailed(String name) {
    return '无法使用默认应用打开“$name”。';
  }

  @override
  String revealInFileManagerFailed(String name, String manager) {
    return '无法在$manager中显示“$name”。';
  }

  @override
  String get placeholderTryAgain => '重试';

  @override
  String fileErrorConflict(String path) {
    return '文件已在磁盘上更改。请在保存前重新打开: $path';
  }

  @override
  String fileErrorNotFound(String path) {
    return '找不到文件: $path';
  }

  @override
  String fileErrorBinary(String path) {
    return '无法编辑二进制文件: $path';
  }

  @override
  String fileErrorTooLarge(String path) {
    return '无法编辑超过 5 MB 的文件: $path';
  }

  @override
  String fileErrorExists(String name) {
    return '此位置已存在文件或文件夹 $name。';
  }

  @override
  String get themeDefaultLight => '默认浅色';

  @override
  String get themeDefaultDark => '默认深色';

  @override
  String get themeLightThemes => '浅色主题';

  @override
  String get themeDarkThemes => '深色主题';

  @override
  String get themeHighContrastThemes => '高对比度主题';

  @override
  String get themeAuto => '自动';

  @override
  String get themeFollowSystem => '跟随系统';

  @override
  String get themeSelectPlaceholder => '选择颜色主题';

  @override
  String get themeObsidianIndigo => '曜石靛光 (Beta)';

  @override
  String get dateNow => '现在';

  @override
  String dateAgo(String time) {
    return '$time前';
  }

  @override
  String dateIn(String time) {
    return '$time后';
  }

  @override
  String dateSeconds(String full, int count) {
    String _temp0 = intl.Intl.selectLogic(full, {'other': '$count 秒'});
    return '$_temp0';
  }

  @override
  String dateMinutes(String full, int count) {
    String _temp0 = intl.Intl.selectLogic(full, {'other': '$count 分钟'});
    return '$_temp0';
  }

  @override
  String dateHours(String full, int count) {
    String _temp0 = intl.Intl.selectLogic(full, {'other': '$count 小时'});
    return '$_temp0';
  }

  @override
  String dateDays(String full, int count) {
    String _temp0 = intl.Intl.selectLogic(full, {'other': '$count 天'});
    return '$_temp0';
  }

  @override
  String dateWeeks(String full, int count) {
    String _temp0 = intl.Intl.selectLogic(full, {'other': '$count 周'});
    return '$_temp0';
  }

  @override
  String dateMonths(String full, int count) {
    String _temp0 = intl.Intl.selectLogic(full, {'other': '$count 个月'});
    return '$_temp0';
  }

  @override
  String dateYears(String full, int count) {
    String _temp0 = intl.Intl.selectLogic(full, {'other': '$count 年'});
    return '$_temp0';
  }

  @override
  String get commonRefresh => '刷新';

  @override
  String get scmRefreshCurrentRepository => '刷新当前仓库状态';

  @override
  String get scmRescanProjectRepositories => '重新扫描项目仓库';

  @override
  String get scmRescanningProjectRepositories => '正在扫描项目仓库…';

  @override
  String get scmRescanProjectRepositoriesTooltip =>
      '重新查找当前项目目录中的 Git 仓库，更新仓库列表。';

  @override
  String scmRescanRepositoriesFound(int count) {
    return '发现 $count 个新仓库。';
  }

  @override
  String get scmRescanRepositoriesUpToDate => '仓库列表已是最新。';

  @override
  String get scmRescanRepositoriesUpdated => '仓库列表已更新。';

  @override
  String get scmRescanRepositoriesNone => '未发现 Git 仓库。';

  @override
  String scmRescanRepositoriesFailed(String error) {
    return '无法重新扫描项目仓库：$error';
  }

  @override
  String get commonMoreActions => '更多操作...';

  @override
  String get commonCollapseAll => '全部折叠';

  @override
  String get commonYes => '是';

  @override
  String get gitStatusIndexModified => '索引已修改';

  @override
  String get gitStatusModified => '已修改';

  @override
  String get gitStatusIndexAdded => '索引已添加';

  @override
  String get gitStatusIndexDeleted => '索引已删除';

  @override
  String get gitStatusDeleted => '已删除';

  @override
  String get gitStatusIndexRenamed => '索引已重命名';

  @override
  String get gitStatusIndexCopied => '索引已复制';

  @override
  String get gitStatusUntracked => '未跟踪';

  @override
  String get gitStatusIgnored => '已忽略';

  @override
  String get gitStatusIntentToAdd => '打算添加';

  @override
  String get gitStatusIntentToRename => '打算重命名';

  @override
  String get gitStatusTypeChanged => '类型已更改';

  @override
  String get gitStatusBothDeleted => '冲突: 两个都已删除';

  @override
  String get gitStatusAddedByUs => '冲突: 已由我们添加';

  @override
  String get gitStatusDeletedByThem => '冲突: 已被他们删除';

  @override
  String get gitStatusAddedByThem => '冲突: 已由他们添加';

  @override
  String get gitStatusDeletedByUs => '冲突: 已被我们删除';

  @override
  String get gitStatusBothAdded => '冲突: 两个都已添加';

  @override
  String get gitStatusBothModified => '冲突: 两个都已修改';

  @override
  String get gitIgnoredInGit => '已在 Git 中忽略';

  @override
  String get gitBlameNotCommittedYet => '尚未提交';

  @override
  String get gitContainsEmphasizedItems => '包含强调项';

  @override
  String get gitChangeIndex => '索引';

  @override
  String get gitChangeWorkingTree => '工作树';

  @override
  String get gitChangeDeleted => '已删除';

  @override
  String get gitChangeTheirs => '他们的';

  @override
  String get gitChangeOurs => '我们的';

  @override
  String get gitChangeUntracked => '未跟踪';

  @override
  String get gitChangeIntentToAdd => '打算添加';

  @override
  String get gitChangeTypeChanged => '类型已更改';

  @override
  String get scmTitle => '源代码管理';

  @override
  String get scmNoProviders => '未注册源代码管理提供程序。';

  @override
  String get scmInstallGit => '安装 Git (一种流行的源代码管理系统)，以跟踪代码更改并与他人协作。';

  @override
  String get scmNoRepository =>
      '当前打开的文件夹中没有 Git 仓库。可初始化一个仓库，它将实现 Git 提供支持的源代码管理功能。';

  @override
  String get scmInitializeRepository => '初始化仓库';

  @override
  String get scmRefusedOwnership =>
      '当前打开的文件夹里有 Git 仓库，但 Git 拒绝读取：它的 .git 文件夹属于其他用户。重装系统、更换账户或从备份还原后会出现这种情况。出于安全考虑，Git 拒绝读取这类仓库（CVE-2022-24765）。';

  @override
  String get scmMarkSafe => '标记为安全并打开';

  @override
  String get scmMarkSafeConfirmTitle => '将这个仓库标记为安全？';

  @override
  String get scmMarkSafeConfirmAction => '确认标记为安全';

  @override
  String scmMarkSafeConfirmDetail(String path) {
    return 'Git 会把这个文件夹原样加入 safe.directory：\n\n$path\n\n之后 Git 会信任该仓库的配置和钩子。只标记你信任的文件夹。';
  }

  @override
  String get scmGitUnavailable => '源代码管理需要 Git，但 Git 无法运行。';

  @override
  String get scmChanges => '更改';

  @override
  String scmTooManyChanges(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return '此仓库的更改过多：仅显示前 $countString 项，文件变化时也不再自动刷新。需要时请手动刷新。';
  }

  @override
  String get scmGroupMerge => '合并更改';

  @override
  String get scmGroupStaged => '暂存的更改';

  @override
  String get scmGraph => '图形';

  @override
  String get scmCommit => '提交';

  @override
  String get scmCommitChanges => '提交更改';

  @override
  String get scmCommitAmend => '提交(修改)';

  @override
  String get scmCommitStaged => '提交已暂存文件';

  @override
  String get scmCommitAll => '全部提交';

  @override
  String get scmCommitStagedAmend => '提交已暂存文件(修改)';

  @override
  String get scmCommitAllAmend => '全部提交(修改)';

  @override
  String get scmUndoLastCommit => '撤消上次提交';

  @override
  String get scmGraphBranches => '显示的分支';

  @override
  String get scmGraphCurrentBranch => '当前分支';

  @override
  String get scmGraphAllBranches => '所有分支';

  @override
  String get scmGoToCurrent => '转到当前历史记录项';

  @override
  String get scmViewAndSort => '视图和排序';

  @override
  String get scmViewAsList => '以列表形式查看';

  @override
  String get scmViewAsTree => '以树形式查看';

  @override
  String get scmSortByName => '按名称对更改进行排序';

  @override
  String get scmSortByPath => '按路径对更改进行排序';

  @override
  String get scmSortByStatus => '按状态对更改进行排序';

  @override
  String get scmStageChanges => '暂存更改';

  @override
  String get scmUnstageChanges => '取消暂存更改';

  @override
  String get scmDiscardChanges => '放弃更改';

  @override
  String get scmStageAllMerge => '暂存所有合并更改';

  @override
  String get scmStageAll => '暂存所有更改';

  @override
  String get scmUnstageAll => '取消暂存所有更改';

  @override
  String get scmDiscardAll => '放弃所有更改';

  @override
  String get scmOpenFile => '打开文件';

  @override
  String get scmOpenChanges => '打开更改';

  @override
  String get scmOpenFileHead => '打开文件(HEAD)';

  @override
  String get scmAddToGitignore => '添加到 .gitignore';

  @override
  String get scmInput => '源代码管理输入';

  @override
  String scmMessagePlaceholder(String keybinding) {
    return '消息(按 $keybinding 提交)';
  }

  @override
  String scmMessagePlaceholderBranch(String keybinding, String branch) {
    return '消息(按 $keybinding 在“$branch”上提交)';
  }

  @override
  String get scmGenerateCommitMessage => '生成提交消息';

  @override
  String get scmCancelGenerateCommitMessage => '取消生成提交消息';

  @override
  String get scmNoChangesToGenerate => '没有可用于生成提交消息的更改。';

  @override
  String get scmPublishBranch => '发布 Branch';

  @override
  String scmPublishBranchNamed(String branch) {
    return '发布 Branch“$branch”';
  }

  @override
  String scmPublishingBranchNamed(String branch) {
    return '正在发布 Branch“$branch”...';
  }

  @override
  String get scmSyncChanges => '同步更改';

  @override
  String get scmSynchronizeChanges => '同步更改';

  @override
  String get scmSynchronizingChanges => '正在同步更改...';

  @override
  String get scmFetch => '获取';

  @override
  String get scmFetchFromAllRemotes => '从所有远程获取';

  @override
  String get scmPull => '拉取';

  @override
  String get scmPush => '推送';

  @override
  String scmPullCommits(int count, String upstream) {
    return '从 $upstream 拉取 $count 个提交';
  }

  @override
  String scmPushCommits(int count, String upstream) {
    return '将 $count 个提交推送到 $upstream';
  }

  @override
  String scmPullPushCommits(int behind, int ahead, String upstream) {
    return '在 $upstream 之间拉取 $behind 个提交并推送 $ahead 个提交';
  }

  @override
  String scmConfirmSync(String upstream) {
    return '此操作将从“$upstream”拉取提交并向其推送提交。';
  }

  @override
  String get scmDontShowAgain => '确定，且不再显示';

  @override
  String get scmNoRemotes => '仓库未配置任何要发布到的远程仓库。';

  @override
  String get scmProvideMessage => '请提供提交消息';

  @override
  String get scmNoStagedChanges => '没有可提交的暂存更改。\n\n是否要暂存所有更改并直接提交?';

  @override
  String get scmAlways => '始终';

  @override
  String get scmNever => '从不';

  @override
  String get scmNoChangesToCommit => '没有要提交的更改。';

  @override
  String get scmCreateEmptyCommit => '创建空提交';

  @override
  String get scmCantUndo => '无法撤消，因为 HEAD 不指向任何提交。';

  @override
  String get scmConfirmUndoMerge => '上次提交是合并提交。确定要撤消它吗?';

  @override
  String get scmUndoMergeCommit => '撤消合并提交';

  @override
  String get scmIrreversibleFile => '此操作不可撤消!\n如果继续操作，此文件将永久丢失。';

  @override
  String get scmIrreversibleFiles => '此操作不可撤消!\n如果继续操作，这些文件将永久丢失。';

  @override
  String get scmIrreversibleWorkingSet => '此操作不可撤消!\n如果继续操作，你当前的工作集将永久丢失。';

  @override
  String scmConfirmDeleteUntracked(String name) {
    return '确定要删除以下未跟踪的文件吗: \'$name\'?';
  }

  @override
  String scmConfirmDeleteUntrackedCount(int count) {
    return '确定要删除这 $count 个未跟踪的文件吗?';
  }

  @override
  String get scmRestoreFilesFromTrash => '可以从回收站中还原这些文件。';

  @override
  String get scmDeleteFile => '删除文件';

  @override
  String scmDeleteAllFiles(int count) {
    return '删除全部 $count 个文件';
  }

  @override
  String scmConfirmRestore(String name) {
    return '确定要还原 \'$name\' 吗?';
  }

  @override
  String scmConfirmRestoreAll(int count) {
    return '确定要还原全部 $count 个文件吗?';
  }

  @override
  String scmConfirmDiscard(String name) {
    return '确定要放弃 \'$name\' 中的更改吗?';
  }

  @override
  String scmConfirmDiscardAll(int count) {
    return '确定要放弃 $count 个文件中的全部更改吗?';
  }

  @override
  String get scmRestoreFile => '还原文件';

  @override
  String scmRestoreAllFiles(int count) {
    return '还原全部 $count 个文件';
  }

  @override
  String get scmDiscardFile => '放弃文件';

  @override
  String scmDiscardAllFiles(int count) {
    return '放弃全部 $count 个文件';
  }

  @override
  String scmDiscardTrackedFiles(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '放弃全部 $count 个已跟踪的文件',
      one: '放弃 1 个已跟踪的文件',
    );
    return '$_temp0';
  }

  @override
  String get scmCopyCommitHash => '复制提交哈希';

  @override
  String get scmCopyCommitMessage => '复制提交消息';

  @override
  String get scmIncomingChanges => '传入的更改';

  @override
  String get scmOutgoingChanges => '传出的更改';

  @override
  String scmCommitDate(
    String month,
    String day,
    String year,
    String hour,
    String minute,
    String period,
  ) {
    String _temp0 = intl.Intl.selectLogic(period, {'am': '上午', 'other': '下午'});
    return '$year年$month月$day日 $_temp0$hour:$minute';
  }

  @override
  String get gitCheckoutBranchTag => '签出分支/标记...';

  @override
  String get gitSelectBranchOrTag => '选择要签出的分支或标记';

  @override
  String get gitSelectBranchDetached => '选择要在分离模式下签出的分支';

  @override
  String get gitCreateBranch => '创建新分支...';

  @override
  String get gitCreateBranchFrom => '创建新分支依据...';

  @override
  String get gitCheckoutDetached => '签出已分离...';

  @override
  String get gitBranches => '分支';

  @override
  String get gitRemoteBranches => '远程分支';

  @override
  String get gitTags => '标记';

  @override
  String gitRemoteBranchAt(String commit) {
    return '$commit 处的远程分支';
  }

  @override
  String gitTagAt(String commit) {
    return '$commit 处的标记';
  }

  @override
  String get gitSelectRefToBranchFrom => '选择一个 ref 以从中创建分支';

  @override
  String get gitBranchName => '分支名称';

  @override
  String get gitProvideBranchName => '请提供新的分支名称';

  @override
  String gitBranchExists(String name) {
    return '分支“$name”已存在';
  }

  @override
  String gitNewBranchWillBe(String name) {
    return '新分支将为“$name”';
  }

  @override
  String get timelineCopyCommitId => '复制提交 ID';

  @override
  String get timelineNoEditor => '活动编辑器无法提供时间线信息。';

  @override
  String get timelineNotConfigured => '未提供时间线信息。尚未配置源代码管理。';

  @override
  String timelineLoading(String name) {
    return '正在加载 $name 的时间线...';
  }

  @override
  String get timelineNone => '未提供时间线信息。';

  @override
  String get timelineLoadMore => '加载更多';

  @override
  String timelineYou(String time) {
    return '你，$time';
  }

  @override
  String get commonExpandAll => '全部展开';

  @override
  String get searchTitle => '搜索';

  @override
  String get searchClearResults => '清除搜索结果';

  @override
  String searchMatchCase(String keybinding) {
    return '区分大小写($keybinding)';
  }

  @override
  String searchMatchWholeWord(String keybinding) {
    return '全字匹配($keybinding)';
  }

  @override
  String searchUseRegExp(String keybinding) {
    return '使用正则表达式($keybinding)';
  }

  @override
  String searchPreserveCase(String keybinding) {
    return '保留大小写($keybinding)';
  }

  @override
  String get searchReplace => '替换';

  @override
  String get searchReplaceAll => '全部替换';

  @override
  String searchReplaceKeys(String keybinding) {
    return '替换($keybinding)';
  }

  @override
  String searchReplaceAllKeys(String keybinding) {
    return '全部替换($keybinding)';
  }

  @override
  String get searchDismiss => '消除';

  @override
  String searchDismissKeys(String keybinding) {
    return '消除($keybinding)';
  }

  @override
  String get searchCopyAll => '全部复制';

  @override
  String get searchToggleReplace => '切换替换';

  @override
  String get searchToggleDetails => '切换搜索详细信息';

  @override
  String get searchFilesToInclude => '包含的文件';

  @override
  String get searchFilesToExclude => '排除的文件';

  @override
  String get searchIncludeExample => '例如 *.ts, src/**/include';

  @override
  String get searchExcludeExample => '例如 *.ts, src/**/exclude';

  @override
  String get searchUseExcludeSettings => '使用“排除设置”与“忽略文件”';

  @override
  String get searchLimitHit => '结果集仅包含所有匹配项的子集。请使搜索更加具体，以缩小结果范围。';

  @override
  String searchResultCount(int matches, int files) {
    return '$files 个文件中有 $matches 个结果';
  }

  @override
  String searchNoResultsIncludeExclude(String include, String exclude) {
    return '在“$include”中找不到结果(“$exclude”除外)';
  }

  @override
  String searchNoResultsInclude(String include) {
    return '在“$include”中找不到结果';
  }

  @override
  String searchNoResultsExclude(String exclude) {
    return '除“$exclude”外，找不到任何结果';
  }

  @override
  String get searchNoResults => '未找到结果。请查看设置中配置的排除项，并检查 gitignore 文件';

  @override
  String searchOccurrences(int occurrences, int files) {
    return '$files 个文件中的 $occurrences 个匹配项';
  }

  @override
  String searchConfirmReplace(String counts) {
    return '是否替换 $counts?';
  }

  @override
  String searchConfirmReplaceWith(String counts, String value) {
    return '是否将 $counts 替换为“$value”?';
  }

  @override
  String searchReplaced(String counts) {
    return '已替换 $counts。';
  }

  @override
  String searchReplacedWith(String counts, String value) {
    return '已将 $counts 替换为“$value”。';
  }

  @override
  String get extTitle => '扩展';

  @override
  String get extTitleInstalled => '扩展: 已安装';

  @override
  String get extTitleRecommended => '扩展: 推荐';

  @override
  String get extTitleMarketplace => '扩展: 商店';

  @override
  String get extFilter => '筛选扩展...';

  @override
  String get extInstalled => '已安装';

  @override
  String get extRecommended => '推荐';

  @override
  String get extClearSearch => '清除扩展搜索结果';

  @override
  String get extSearchPlaceholder => '在商店中搜索扩展';

  @override
  String get extNoneFound => '找不到扩展。';

  @override
  String get extInstall => '安装';

  @override
  String get extUninstall => '卸载';

  @override
  String get extInstalling => '正在安装';

  @override
  String get extUninstalling => '正在卸载';

  @override
  String get extManage => '管理';

  @override
  String get extCopyId => '复制扩展 ID';

  @override
  String extInstallError(String id, String error) {
    return '安装“$id”扩展时出错。$error';
  }

  @override
  String extUninstallError(String id, String error) {
    return '卸载“$id”扩展时出错。$error';
  }

  @override
  String get extLanguageServer => '语言服务器';

  @override
  String extLanguageServerFor(String languages) {
    return '适用于 $languages 的语言服务器';
  }

  @override
  String extMissingRuntime(String id, String runtime) {
    return '安装“$id”需要 $runtime，但未找到。请先安装 $runtime，然后重试。';
  }

  @override
  String extUnavailable(String id) {
    return '在 PATH 中找不到“$id”，且无法自动安装。';
  }

  @override
  String langStarting(String id) {
    return '$id: 正在启动…';
  }

  @override
  String langStartingTooltip(String id) {
    return '正在启动 $id';
  }

  @override
  String langRunning(String id) {
    return '$id 正在运行';
  }

  @override
  String langError(String id) {
    return '$id 发生错误';
  }

  @override
  String langWarning(String id) {
    return '$id 发出警告';
  }

  @override
  String get langClickForDetails => '单击查看日志和设置';

  @override
  String get langViewLog => '查看日志';

  @override
  String get langOpenLspSettings => '打开 LSP 设置';

  @override
  String get langServerLogLabel => 'LSP 日志';

  @override
  String langNoLogOutput(String id) {
    return '$id 暂无日志输出。';
  }

  @override
  String langServerInitializing(String id) {
    return '$id 正在初始化（点击状态栏查看详情）';
  }

  @override
  String langServerImportError(String id) {
    return '$id 项目加载失败（点击状态栏查看详情）';
  }

  @override
  String langRestarting(String id) {
    return '$id: 正在重启…';
  }

  @override
  String get langClickToRestart => '单击以立即重启';

  @override
  String langFailed(String id) {
    return '$id 失败';
  }

  @override
  String get langClickToRetry => '单击以重试';

  @override
  String langInstallingItem(String id) {
    return '正在安装 $id…';
  }

  @override
  String langInstallingTooltip(String id) {
    return '正在安装 $id';
  }

  @override
  String langNoneFound(String kind) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'definition': '未找到定义',
      'typeDefinition': '未找到类型定义',
      'implementation': '未找到实现',
      'other': '未找到引用',
    });
    return '$_temp0';
  }

  @override
  String langNoneFoundFor(String kind, String word) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'definition': '未找到“$word”的定义',
      'typeDefinition': '未找到“$word”的类型定义',
      'implementation': '未找到“$word”的实现',
      'other': '未找到“$word”的引用',
    });
    return '$_temp0';
  }

  @override
  String langSourceReadFailed(String name) {
    return '无法获取“$name”的库源码。';
  }

  @override
  String get langSourceUnavailable => '语言服务器未提供源码或反编译内容。';

  @override
  String get langNavigationUnavailable => '此文件没有可用于代码跳转的语言服务器。';

  @override
  String langNavigationInstall(String id) {
    return '安装“$id”语言服务器后，即可在此文件中跳转到定义和引用。';
  }

  @override
  String get langReferences => '引用';

  @override
  String langReferencesTo(String word) {
    return '“$word”的引用';
  }

  @override
  String get langDefinitions => '定义';

  @override
  String get langTypeDefinitions => '类型定义';

  @override
  String get langImplementations => '实现';

  @override
  String get langCantRename => '无法重命名此元素。';

  @override
  String langRenameFailed(String error) {
    return '重命名失败: $error';
  }

  @override
  String get langNoResult => '无结果。';

  @override
  String get langRenameCancelled => '文档已更改，重命名已取消。';

  @override
  String get langRenameNotApplied => '无法应用重命名。';

  @override
  String get langNoSelectionFormatter => '此文件没有可用于所选内容的格式化程序。';

  @override
  String get langNoFormatter => '此文件没有格式化程序。';

  @override
  String langNoFormatterInstall(String id, String language) {
    return '此文件没有格式化程序。安装“$id”语言服务器后即可格式化 $language 文件。';
  }

  @override
  String get langNoRefactorings => '没有可用的重构操作';

  @override
  String get langNoSourceActions => '没有可用的源代码操作';

  @override
  String get langNoCodeActions => '没有可用的代码操作';

  @override
  String get langCodeActionNotApplied => '无法应用此代码操作。';

  @override
  String get langShowCodeActions => '显示代码操作';

  @override
  String get langLoading => '正在加载...';

  @override
  String get langNoSuggestions => '无建议。';

  @override
  String get langPreferred => '首选';

  @override
  String get langRenameHint => '按 Enter 重命名，按 Esc 取消';

  @override
  String get symbolsNoEditor => '要转到符号，请先打开包含符号信息的文本编辑器。';

  @override
  String get symbolsLoading => '正在加载符号…';

  @override
  String get symbolsNone => '没有编辑器符号';

  @override
  String get symbolsNoMatching => '没有匹配的编辑器符号';

  @override
  String get outlineTitle => '大纲';

  @override
  String get outlineNoEditor => '活动编辑器无法提供大纲信息。';

  @override
  String get outlineNoSymbols => '在文档中找不到符号。';

  @override
  String get outlineLoading => '正在加载文档符号…';

  @override
  String get panelProblems => '问题';

  @override
  String get panelReferences => '引用';

  @override
  String get panelTerminal => '终端';

  @override
  String get panelClose => '关闭面板';

  @override
  String get panelTerminalUnavailable => '终端不可用。';

  @override
  String get problemsNone => '未在工作区检测到问题。';

  @override
  String problemsPosition(int line, int column) {
    return '[行 $line，列 $column]';
  }

  @override
  String referencesPosition(int line, int column) {
    return '行 $line，列 $column';
  }

  @override
  String get referencesNone => '尚无引用: 请使用“转到引用”(⇧F12)。';

  @override
  String referencesSummary(String title, int count, int files) {
    return '$title — $files 个文件中有 $count 个结果';
  }

  @override
  String get termRename => '重命名...';

  @override
  String get termKillTerminal => '终止终端';

  @override
  String get termKillOtherTerminals => '终止其他终端';

  @override
  String get termKillAllTerminals => '终止所有终端';

  @override
  String get termStopAllTasks => '停止所有运行中的任务';

  @override
  String get termStopTaskUnsupported => '无法直接停止，请让 Agent 停止';

  @override
  String get termRunInNewTerminal => '在新终端中运行';

  @override
  String get termNoTerminals => '没有终端';

  @override
  String get termNewTerminal => '新建终端';

  @override
  String termNewTerminalKeys(String keybinding) {
    return '新建终端($keybinding)';
  }

  @override
  String get termLaunchProfile => '启动配置文件...';

  @override
  String termProfileDefault(String name) {
    return '$name (默认)';
  }

  @override
  String get termSelectDefaultProfile => '选择默认配置文件';

  @override
  String get termSelectProfileToCreate => '选择要创建的终端配置文件';

  @override
  String get termChooseDefaultProfile => '选择默认终端配置文件';

  @override
  String get termProfilesGroup => '配置文件';

  @override
  String get termProfilesDetected => '已检测到';

  @override
  String get cmdTerminalNewWithProfile => '创建新终端(使用配置文件)';

  @override
  String get termKill => '终止';

  @override
  String termKillKeys(String keybinding) {
    return '终止($keybinding)';
  }

  @override
  String get termRenameEmpty => '不提供名称会将其重置为默认值';

  @override
  String get termRenameLabel => '键入终端名称。按 Enter 确认或按 Esc 取消。';

  @override
  String get termRerunCommand => '重新运行命令';

  @override
  String get termCopyCommand => '复制命令';

  @override
  String get termCopyOutput => '复制输出';

  @override
  String get termClear => '清除';

  @override
  String get termPasteAsOneLine => '粘贴为一行';

  @override
  String termPasteConfirm(int count) {
    return '确定要将 $count 行文本粘贴到终端吗?';
  }

  @override
  String get commonSave => '保存';

  @override
  String get commonDontSave => '不保存';

  @override
  String wbConfirmSave(String name) {
    return '是否要保存对 $name 的更改?';
  }

  @override
  String wbHeadNotAvailable(String name) {
    return '“$name”的 HEAD 版本不可用。';
  }

  @override
  String wbRecommendServer(String id, String language) {
    return '是否要为 $language 语言安装推荐的“$id”语言服务器?';
  }

  @override
  String get wbDontShowAgainServer => '不再针对此语言服务器显示';

  @override
  String get wbQuickCommands => '键入要运行的命令的名称。';

  @override
  String get wbQuickSymbols => '键入要转到的符号的名称。';

  @override
  String get wbQuickFiles => '按名称搜索文件(追加 : 转到行，追加 > 运行命令)';

  @override
  String get quickInputEntry => '按 \"Enter\" 以确认或按 \"Esc\" 以取消';

  @override
  String quickInputEntryWithPrompt(String prompt) {
    return '$prompt (按 \"Enter\" 以确认或按 \"Esc\" 以取消)';
  }

  @override
  String wbChordWaiting(String chord) {
    return '已按下($chord)。正在等待按下第二个键...';
  }

  @override
  String wbChordNotCommand(String chord, String keypress) {
    return '组合键($chord，$keypress)不是命令。';
  }

  @override
  String get wbExplorer => '资源管理器';

  @override
  String get wbSearchFiles => '搜索文件';

  @override
  String wbPendingChanges(int count) {
    return '$count 个挂起的更改';
  }

  @override
  String get wbOutline => '大纲';

  @override
  String get wbTimeline => '时间线';

  @override
  String get wbPinTimeline => '固定当前时间线';

  @override
  String get wbUnpinTimeline => '取消固定当前时间线';

  @override
  String get wbNoProblems => '没有问题';

  @override
  String wbProblemCounts(int errors, int warnings) {
    return '错误: $errors，警告: $warnings';
  }

  @override
  String wbProblemCountsInfos(int errors, int warnings, int infos) {
    return '错误: $errors，警告: $warnings，信息: $infos';
  }

  @override
  String wbSelectedCount(int count) {
    return '(已选择 $count)';
  }

  @override
  String wbSelectedLines(int lines, int count) {
    return '(已选择 $lines 行，$count 个字符)';
  }

  @override
  String get wbGoToLineColumn => '转到行/列';

  @override
  String wbSpaces(int size) {
    return '空格: $size';
  }

  @override
  String wbTabSize(int size) {
    return '制表符长度: $size';
  }

  @override
  String get wbIndentation => '缩进';

  @override
  String get wbEncoding => '编码';

  @override
  String get wbEolMixed => '混合';

  @override
  String get wbSelectEol => '选择行尾序列';

  @override
  String get wbEditorReadOnly => '活动代码编辑器为只读模式。';

  @override
  String get wbLanguageMode => '语言模式';

  @override
  String get shownImage => '图片';

  @override
  String get shownReadOnly => '只读';

  @override
  String get languageModeAuto => '自动检测';

  @override
  String get languageModePlaceholder => '选择语言模式';

  @override
  String get languageModeChange => '更改语言模式';

  @override
  String get editorCommandPalette => '命令面板...';

  @override
  String get editorStartTyping => '开始键入…';

  @override
  String editorEditLanguage(String language) {
    return '编辑 $language…';
  }

  @override
  String get workspaceClosePane => '关闭窗格';

  @override
  String workspaceCloseBackTo(String title) {
    return '关闭窗格，回到「$title」';
  }

  @override
  String workspaceCovers(String title) {
    return '覆盖在「$title」之上，关闭后恢复';
  }

  @override
  String workspacePaneConversations(int count) {
    return '此窗格共 $count 个会话';
  }

  @override
  String get workspaceLoadingProjects => '正在加载项目…';

  @override
  String get workspaceDesktopOnly => '智能体在桌面应用中运行';

  @override
  String get workspaceDesktopOnlyDetail => 'Claude Code 以本地进程运行，浏览器无法启动它。';

  @override
  String get workspaceOpenProjectFolder => '打开项目文件夹';

  @override
  String get workspaceOpenProjectFolderDetail =>
      '其中的 Claude Code 会话显示在侧边栏中；新智能体也在其中运行。';

  @override
  String settingsFileError(String file, String error) {
    return '无法应用 $file: $error。在修复之前，上次从中读取的内容仍然有效。';
  }

  @override
  String get cmdLastEditorInGroup => '打开组中最后一个编辑器';

  @override
  String get cmdToggleFormatOnSave => '切换保存时格式化';

  @override
  String get cmdToggleGitBlameEditorDecoration => '切换 Git 追溯编辑器修饰';

  @override
  String get kbSourceDefault => '默认';

  @override
  String get kbSourceUser => '用户';

  @override
  String get kbKeymap => '键盘映射方案';

  @override
  String kbKeymapLabel(String name) {
    return '键盘映射方案: $name';
  }

  @override
  String get kbNone => '无';

  @override
  String get kbImport => '从 VS Code/Cursor 导入…';

  @override
  String kbWhenNotParse(String error) {
    return 'when 子句无法解析($error): 此快捷键永远不会生效。';
  }

  @override
  String kbUnknownContextKeys(int count, String keys) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'BaoCode 无法识别上下文键 $keys: 此快捷键永远不会生效。',
    );
    return '$_temp0';
  }

  @override
  String kbChangeFailed(String error) {
    return '无法更改快捷键($error)。请打开 keybindings.json 并检查其中的错误。';
  }

  @override
  String get kbCopyCommandId => '复制命令 ID';

  @override
  String get kbCopyCommandTitle => '复制命令标题';

  @override
  String get kbChangeKeybindingEllipsis => '修改快捷键…';

  @override
  String get kbAddKeybindingEllipsis => '添加快捷键…';

  @override
  String get kbChangeKeybinding => '修改快捷键';

  @override
  String get kbAddKeybinding => '添加快捷键';

  @override
  String get kbRemoveKeybinding => '移除快捷键';

  @override
  String get kbResetKeybinding => '重置快捷键';

  @override
  String get kbChangeWhen => '修改 When 表达式';

  @override
  String get kbShowSame => '查看相同快捷键';

  @override
  String get kbRecordingPlaceholder => '正在录制按键。按 Esc 退出';

  @override
  String get kbSearchPlaceholder => '键入以在快捷键中搜索';

  @override
  String get kbSearchLabel => '搜索快捷键';

  @override
  String kbRecordKeys(String keybinding) {
    return '录制按键($keybinding)';
  }

  @override
  String get kbRecordingKeys => '正在录制按键';

  @override
  String get kbColumnCommand => '命令';

  @override
  String get kbColumnKeybinding => '快捷键';

  @override
  String get kbColumnWhen => 'When';

  @override
  String get kbColumnSource => '来源';

  @override
  String get kbWhenLabel => 'When 表达式';

  @override
  String get kbNoneFound => '未找到快捷键';

  @override
  String kbCannotReadKey(String key) {
    return 'BaoCode 无法识别按键“$key”: 此快捷键永远不会生效。';
  }

  @override
  String get kbNotSupported => '不支持';

  @override
  String get kbNotSupportedHover => 'BaoCode 没有此命令: 快捷键会保留，但不起作用。';

  @override
  String get kbPressKeys => '先按所需的组合键，再按 Enter 键。';

  @override
  String get kbChordTo => '再按';

  @override
  String kbExistingCommands(int count) {
    return '已有 $count 个命令使用此快捷键';
  }

  @override
  String get dataDirFullPath => '请选择完整路径。';

  @override
  String get dataDirInUse => '这是正在使用的文件夹。';

  @override
  String get dataDirInsideCurrent => '新文件夹不能位于正在使用的文件夹内。';

  @override
  String get dataDirContainsCurrent => '新文件夹不能包含正在使用的文件夹。';

  @override
  String dataDirCannotMake(String error) {
    return '无法创建文件夹: $error';
  }

  @override
  String dataDirNotThere(String path) {
    return '文件夹 $path 不存在。';
  }

  @override
  String dataDirNotFolder(String path) {
    return '$path 不是文件夹。';
  }

  @override
  String dataDirNotWritable(String path) {
    return '无法在 $path 中写入文件。';
  }

  @override
  String get dataDirRevealInFileExplorer => '在文件资源管理器中显示';

  @override
  String get dataDirRevealInFileManager => '在文件管理器中显示';

  @override
  String get dataDirChecking => '正在检查文件夹…';

  @override
  String get dataDirAlreadyHolds => '该文件夹中已有 BaoCode 数据';

  @override
  String get dataDirMoveBack => '将 BaoCode 的数据移回默认文件夹?';

  @override
  String get dataDirMoveHere => '将 BaoCode 的数据移到此文件夹?';

  @override
  String get dataDirUseAsIsDetail =>
      '重启后 BaoCode 将直接使用那里的数据；不会复制任何内容，当前文件夹中的数据保持不变。';

  @override
  String get dataDirCopyDetail =>
      'BaoCode 会将其设置、快捷键、语言服务器和状态复制到那里，并在重启后使用该文件夹。';

  @override
  String get dataDirOtherFiles => '该文件夹中还有其他文件: 它们会保留，与 BaoCode 自己的文件并存。';

  @override
  String get dataDirUseItsData => '使用其中的数据';

  @override
  String get dataDirCopyAndSwitch => '复制并切换';

  @override
  String get dataDirCopying => '正在复制…';

  @override
  String dataDirCopyingProgress(int done, int total) {
    return '正在复制… $done/$total 个文件';
  }

  @override
  String dataDirMoveFailed(String error) {
    return '无法移动数据: $error';
  }

  @override
  String dataDirMoveInUse(String path) {
    return '$path 正被其他程序占用。请关闭该程序后重试。';
  }

  @override
  String get dataDirRestartTitle => '重启 BaoCode 以使用新的数据文件夹';

  @override
  String dataDirRestartDetail(String current, String next) {
    return 'BaoCode 在重启前会继续使用 $current。下次启动时将使用 $next，并询问是否移除旧文件夹中剩余的内容。';
  }

  @override
  String get dataDirTheNewFolder => '新文件夹';

  @override
  String get quitConfirmMessage => '要退出 BaoCode 吗？';

  @override
  String get quitConfirmDetail => '正在运行的 Agent 和终端会一并停止。';

  @override
  String get quitConfirmQuit => '退出';

  @override
  String get dataDirQuitNow => '立即退出';

  @override
  String get dataDirLater => '稍后';

  @override
  String dataDirSetByEnv(String variable) {
    return '由环境变量 $variable 设置。';
  }

  @override
  String dataDirSetIn(String file) {
    return '在 $file 中设置。';
  }

  @override
  String get dataDirDefaultLocation => '默认位置。';

  @override
  String dataDirTemporaryDefault(String file) {
    return '默认位置(仅本次): $file 中设置的文件夹不可用。';
  }

  @override
  String get dataDirTitle => '数据文件夹';

  @override
  String get dataDirDescription =>
      'BaoCode 存放你的设置、快捷键、语言服务器及其自身状态的位置。其他程序也会在此存放文件(如网页视图的缓存)；BaoCode 从不移动或删除这些文件。';

  @override
  String get dataDirCurrentFolder => '当前文件夹';

  @override
  String get dataDirNewFolder => '新文件夹';

  @override
  String dataDirAfterRestart(String path) {
    return '重启后: $path';
  }

  @override
  String get dataDirChange => '更改…';

  @override
  String get dataDirResetDefault => '恢复默认';

  @override
  String dataDirEnvDecides(String variable) {
    return '文件夹由 $variable 决定；取消设置该变量后才能在此选择。';
  }

  @override
  String dataDirCannotWritePointer(String file, String error) {
    return '无法写入 $file: $error';
  }

  @override
  String get dataDirSettingUnreadable => '无法读取 BaoCode 的数据文件夹设置';

  @override
  String get dataDirCannotWrite => 'BaoCode 无法写入其数据文件夹';

  @override
  String get dataDirUnavailable => 'BaoCode 的数据文件夹不可用';

  @override
  String dataDirWhereEnv(String variable) {
    return '它由环境变量 $variable 设置。';
  }

  @override
  String dataDirWhereFixPointer(String file) {
    return '请修复或删除 $file 后重试；只有在你选择其他文件夹时 BaoCode 才会更改它。';
  }

  @override
  String dataDirWherePointer(String file) {
    return '它在 $file 中设置。如果它位于未连接的驱动器上，请连接后重试。';
  }

  @override
  String dataDirDefaultIs(String path) {
    return '默认文件夹为 $path。';
  }

  @override
  String get dataDirRetry => '重试';

  @override
  String get dataDirUseDefaultOnce => '本次使用默认文件夹';

  @override
  String get dataDirChooseAnother => '选择其他文件夹…';

  @override
  String get dataDirRemoveOldTitle => '是否移除 BaoCode 留在之前文件夹中的数据?';

  @override
  String dataDirRemoveOldDetail(String current, String items) {
    return 'BaoCode 现在将数据存放在 $current。只会从之前的文件夹中移除它自己的项目($items)；该文件夹及其中的其他内容都会保留。';
  }

  @override
  String get dataDirRemove => '移除';

  @override
  String get dataDirKeep => '保留';

  @override
  String get dataDirRemoveOldInUse => '部分旧数据未能移除';

  @override
  String dataDirRemoveOldInUseDetail(String items) {
    return '$items 中有文件正在使用(可能被其他程序占用)。其余内容均已移除；BaoCode 下次启动时会再次询问是否移除剩下的部分。';
  }

  @override
  String get impTitle => '导入快捷键';

  @override
  String get impImport => '导入';

  @override
  String get impNothingFound =>
      '未找到 Visual Studio Code、Cursor、Windsurf 或 VSCodium 的快捷键或键盘映射方案。';

  @override
  String get impKeybindingsFrom => '快捷键来源';

  @override
  String impKeybindingCount(int count) {
    return '$count 条快捷键';
  }

  @override
  String get impImportAs => '导入方式';

  @override
  String get impMerge => '与我的快捷键合并';

  @override
  String get impMergeDetail => '将你没有的快捷键添加到你的快捷键之后。';

  @override
  String get impReplace => '替换我的快捷键';

  @override
  String get impReplaceDetail => '按原样复制文件(包括注释)。你的文件将保留为 keybindings.json.bak。';

  @override
  String impAlsoUse(String name) {
    return '同时导入并使用 $name';
  }

  @override
  String impInstalledIn(String products) {
    return '安装于 $products';
  }

  @override
  String impImportedFrom(String source) {
    return '已从 $source 导入';
  }

  @override
  String impApplied(int supported) {
    return '生效 $supported 条';
  }

  @override
  String impAppliedUnsupported(int supported, int unsupported) {
    return '生效 $supported 条，$unsupported 条命令暂不支持';
  }

  @override
  String impDuplicates(int count) {
    return '已跳过 $count 条你已有的快捷键。';
  }

  @override
  String impBackup(String path) {
    return '你之前的快捷键: $path';
  }

  @override
  String get impNotSupportedYet => '暂不支持';

  @override
  String get impNotSupportedDetail =>
      '这些快捷键会保留在 keybindings.json 中，待应用支持相应命令后即可生效。';

  @override
  String impKeymapBuiltIn(String name) {
    return '键盘映射方案: $name 为内置方案，现已启用。';
  }

  @override
  String impKeymapImported(String name) {
    return '键盘映射方案: $name 已导入，现已启用。';
  }

  @override
  String impKeybindingsError(String error) {
    return '无法导入快捷键: $error';
  }

  @override
  String impKeymapError(String name, String error) {
    return '无法导入 $name: $error';
  }

  @override
  String get explorerNoFolderTitle => '无打开的文件夹';

  @override
  String get explorerNoFolder => '尚未打开文件夹。';

  @override
  String get explorerOpenFolder => '打开文件夹';

  @override
  String get ideSearchOpenFiles => '搜索已打开的文件';

  @override
  String get ideWelcomeRecent => '最近';

  @override
  String get ideStartRecent => '最近的项目';

  @override
  String ideStartViewAll(int count) {
    return '查看全部（$count）';
  }

  @override
  String get ideOpenRecentPlaceholder => '选择要打开的文件夹或文件';

  @override
  String get ideRecentFolders => '文件夹';

  @override
  String get ideRecentFiles => '文件';

  @override
  String get ideNoRecent => '没有最近打开的文件夹或文件';

  @override
  String get ideClearRecentConfirm => '是否要清除所有最近打开的文件和文件夹?';

  @override
  String get ideClearRecentDetail => '此操作不可逆!';

  @override
  String get ideClearRecent => '清除';

  @override
  String get ideChatNoFolder => '打开文件或文件夹后，即可与智能体对话。';

  @override
  String ideCannotOpen(String path, String error) {
    return '无法打开 $path：$error';
  }

  @override
  String get cmdNewUntitledFile => '新建文本文件';

  @override
  String get cmdOpenFile => '打开文件...';

  @override
  String get cmdOpenFolder => '打开文件夹...';

  @override
  String get cmdOpenRecent => '打开最近的文件...';

  @override
  String get cmdSaveAs => '另存为...';

  @override
  String get cmdMarkdownShowPreview => '打开预览';

  @override
  String get cmdMarkdownShowSource => '显示源码';

  @override
  String get cmdCloseFolder => '关闭文件夹';

  @override
  String get cmdClearRecentlyOpened => '清除最近打开...';

  @override
  String cmdInstallShellCommand(String name) {
    return '在 PATH 中安装“$name”命令';
  }

  @override
  String cmdUninstallShellCommand(String name) {
    return '从 PATH 中卸载“$name”命令';
  }

  @override
  String get cmdCategoryWorkspaces => '工作区';

  @override
  String get cmdCategoryShellCommand => 'Shell 命令';

  @override
  String shellCommandInstalled(String name) {
    return '已成功在 PATH 中安装了 Shell 命令“$name”。';
  }

  @override
  String shellCommandUninstalled(String name) {
    return '已成功从 PATH 卸载了 Shell 命令“$name”。';
  }

  @override
  String shellCommandOccupied(String path, String name) {
    return '$path 已是其他应用的“$name”命令。要替换为 BaoCode 的吗?';
  }

  @override
  String get shellCommandReplace => '替换';

  @override
  String shellCommandFailed(String name, String error) {
    return '无法安装 Shell 命令“$name”：$error';
  }

  @override
  String shellCommandUninstallFailed(String name, String error) {
    return '无法卸载 Shell 命令“$name”：$error';
  }

  @override
  String get generalSettingsMainWindow => '启动时打开';

  @override
  String get generalSettingsMainWindowDescription =>
      'BaoCode 启动时打开 Agent 还是 IDE 窗口（IDE 窗口按“恢复窗口”恢复），二者不会同时出现。默认是上次退出时所在的那个。';

  @override
  String generalSettingsMainWindowLabel(String name) {
    return '启动时打开：$name';
  }

  @override
  String get generalSettingsMainWindowChat => '固定 Agent';

  @override
  String get generalSettingsMainWindowIde => '固定 IDE';

  @override
  String get generalSettingsMainWindowLast => '最后离开';

  @override
  String get generalSettingsWindows => '窗口';

  @override
  String get generalSettingsIde => 'Fast IDE';

  @override
  String get explorerExcludeSetting => '隐藏的文件和文件夹';

  @override
  String get explorerExcludeSettingDescription =>
      '资源管理器中不显示的文件和文件夹，用逗号分隔：文件名（`node_modules`、`*.log`）匹配任意位置，路径（`build/**`、`src/generated`）匹配所在文件夹内的位置。';

  @override
  String get explorerExcludeSettingPlaceholder =>
      '例如 .git, node_modules, *.log';

  @override
  String get explorerCompactFoldersSetting => '折叠单子文件夹';

  @override
  String get explorerCompactFoldersSettingDescription =>
      '以紧凑形式显示文件夹，将仅包含单个子文件夹的层级合并为一行（例如 java/com/example）。（explorer.compactFolders）';

  @override
  String get editorPreviewSetting => '预览标签';

  @override
  String get editorPreviewSettingDescription =>
      '在资源管理器中单击文件时以预览标签打开，再次打开其他文件会替换它；双击标签或编辑后固定。（workbench.editor.enablePreview）';

  @override
  String get gitAutoFetchSetting => 'Git 自动获取';

  @override
  String get gitAutoFetchSettingDescription =>
      '定期在后台获取当前分支的远端更新，无需手动获取即可看到落后提交数。（git.autofetchInterval）';

  @override
  String get gitAutoFetchOff => '关闭';

  @override
  String gitAutoFetchMinutes(int minutes) {
    return '每 $minutes 分钟';
  }

  @override
  String gitAutoFetchSeconds(int seconds) {
    return '每 $seconds 秒';
  }

  @override
  String get gitCommitMessagePromptSetting => 'Git 提交信息生成规则';

  @override
  String get gitCommitMessagePromptSettingDescription =>
      '自动生成提交信息时遵循的自定义规则。留空则使用内置规则。（git.commitMessagePrompt）';

  @override
  String get gitCommitMessagePromptPlaceholder =>
      '例如：使用中文、Conventional Commits 格式，以图标开头（✨ feat:、🐛 fix:），不超过 100 字。';

  @override
  String get gitCommitMessagePromptReset => '重置';

  @override
  String get settingsGeneralKeywords =>
      'git 提交信息 提示词 规则 署名 窗口 排除 折叠 文件夹 目录 ide claude commit message prompt compact folders';

  @override
  String get claudePathSetting => '路径';

  @override
  String get claudePathSettingDescription =>
      '留空则自动用本机最新版本的 Claude Code，没有时自动下载。填入路径则固定用那一份，比如你自己编译的版本。（claudeCode.path）';

  @override
  String get claudePathSettingHint => '自动';

  @override
  String get claudePathChecking => '正在检查…';

  @override
  String claudePathInUse(String path, String version) {
    return '当前使用：$path（$version）';
  }

  @override
  String claudePathInUseUnknown(String path) {
    return '当前使用：$path';
  }

  @override
  String claudePathInUseDownloaded(String version) {
    return '当前使用：BaoCode 下载的 Claude Code $version';
  }

  @override
  String get claudePathMissing => '尚未找到：选用 Claude Code CLI 后，开始第一个对话时会自动下载。';

  @override
  String get generalSettingsIdeWindows => 'Fast Ide 窗口';

  @override
  String get generalSettingsIdeWindowsDescription =>
      'Fast Ide 在哪里打开：在主窗口中替换对话，一次一个文件夹；或独立窗口，每个文件夹一个（新建窗口 ⇧⌘N / Ctrl+Shift+N 打开一个空窗口）。立即生效。（window.ideWindows）';

  @override
  String get generalSettingsIdeWindowsSeparate => '独立窗口';

  @override
  String get generalSettingsIdeWindowsMain => '在主窗口中';

  @override
  String generalSettingsWindowLabel(String setting, String name) {
    return '$setting：$name';
  }

  @override
  String get generalSettingsOpenFolders => '在新窗口中打开文件夹';

  @override
  String get generalSettingsOpenFoldersDescription =>
      '从窗口里打开文件夹（打开文件夹…、打开最近的文件）时是否使用新窗口。默认替换当前窗口，按住 ⌘/Ctrl 时用新窗口。（window.openFoldersInNewWindow）';

  @override
  String get generalSettingsOpenFiles => '在新窗口中打开文件';

  @override
  String get generalSettingsOpenFilesDescription =>
      '从窗口里打开文件时是否使用新窗口。默认在当前窗口中打开。（window.openFilesInNewWindow）';

  @override
  String get generalSettingsOpenOn => '在新窗口中';

  @override
  String get generalSettingsOpenOff => '在当前窗口中';

  @override
  String get generalSettingsRestoreWindows => '恢复窗口';

  @override
  String get generalSettingsRestoreWindowsDescription =>
      '启动时重新打开哪些 IDE 窗口，各自回到原来的位置。（window.restoreWindows）';

  @override
  String get generalSettingsRestoreAll => '全部窗口';

  @override
  String get generalSettingsRestoreOne => '最近活动的窗口';

  @override
  String get generalSettingsRestoreFolders => '有文件夹的窗口';

  @override
  String get generalSettingsRestoreNone => '不恢复';

  @override
  String get generalSettingsNewWindowDimensions => '新窗口大小';

  @override
  String get generalSettingsNewWindowDimensionsDescription =>
      '新打开的窗口的大小。（window.newWindowDimensions）';

  @override
  String get generalSettingsDimensionsDefault => '默认';

  @override
  String get generalSettingsDimensionsInherit => '与最近活动的窗口相同';

  @override
  String get generalSettingsDimensionsMaximized => '最大化';

  @override
  String get generalSettingsDimensionsFullscreen => '全屏';

  @override
  String get generalSettingsConfirmBeforeClose => '关闭前确认';

  @override
  String get generalSettingsConfirmBeforeCloseDescription =>
      '关闭窗口前是否先询问，即使没有未保存的内容。（window.confirmBeforeClose）';

  @override
  String get generalSettingsConfirmNever => '从不';

  @override
  String get generalSettingsConfirmKeyboard => '用快捷键关闭时';

  @override
  String get generalSettingsConfirmAlways => '总是';

  @override
  String get cmdNewWindow => '新建窗口';

  @override
  String get cmdCloseWindow => '关闭窗口';

  @override
  String get cmdSwitchWindow => '切换窗口...';

  @override
  String get cmdShowChatWindow => '显示对话窗口';

  @override
  String get windowChatTitle => '对话';

  @override
  String get windowWelcomeTitle => '欢迎';

  @override
  String get windowConfirmClose => '确定要关闭窗口吗？';

  @override
  String get windowTerminateTerminals => '是否终止窗口中终端里正在运行的进程？';

  @override
  String get windowTerminate => '终止';

  @override
  String windowSaveChanges(int count) {
    return '是否保存对以下 $count 个文件的更改？';
  }

  @override
  String get windowSaveAll => '全部保存';

  @override
  String get windowCurrent => '当前';

  @override
  String get windowSwitchPlaceholder => '选择要切换到的窗口';

  @override
  String get windowCycle => '循环切换窗口';

  @override
  String get windowMenuWindows => '窗口';

  @override
  String get windowOpened => '已打开';

  @override
  String get generalSettingsShellCommand => 'Shell 命令';

  @override
  String generalSettingsShellCommandDescription(String location) {
    return '在终端中用“code <路径>”在 BaoCode 中打开文件和文件夹。安装位置：$location。';
  }

  @override
  String get generalSettingsShellCommandInstalled => '已安装';

  @override
  String get generalSettingsShellCommandNotInstalled => '未安装';

  @override
  String get generalSettingsShellCommandOccupied => '已安装其他应用的命令';

  @override
  String get generalSettingsShellCommandInstall => '安装';

  @override
  String get generalSettingsShellCommandUninstall => '卸载';

  @override
  String get menuMore => '更多…';

  @override
  String get sidebarPlugins => '插件';

  @override
  String get sidebarSearch => '搜索';

  @override
  String get sidebarCustomize => '技能';

  @override
  String get sidebarOpenProject => '打开项目';

  @override
  String get palettePlaceholder => '搜索智能体、对话内容、文件、操作…';

  @override
  String get paletteFilterAll => '全部';

  @override
  String get paletteFilterAgents => '智能体';

  @override
  String get paletteFilterFiles => '文件';

  @override
  String get paletteFilterActions => '操作';

  @override
  String get paletteFilterSettings => '设置';

  @override
  String get paletteRecentAgents => '最近的智能体';

  @override
  String get paletteRecentActions => '最近的操作';

  @override
  String get paletteMessages => '对话内容';

  @override
  String paletteFilesIn(String project) {
    return '$project 中的文件';
  }

  @override
  String get paletteSearching => '正在搜索…';

  @override
  String get paletteNoResults => '无结果';

  @override
  String get paletteNoProject => '打开项目后可搜索其文件';

  @override
  String get paletteTypeToSearch => '输入以搜索';

  @override
  String get paletteHintSelect => '选择';

  @override
  String get paletteHintOpen => '打开';

  @override
  String get paletteHintChangeFilter => '切换筛选';

  @override
  String get customizeTitle => '自定义';

  @override
  String get customizeSearchPlaceholder => '搜索插件、技能、MCP…';

  @override
  String get customizeKindPlugins => '插件';

  @override
  String get customizeKindMcps => 'MCP';

  @override
  String get customizeKindSkills => '技能';

  @override
  String get customizeKindSubagents => '子智能体';

  @override
  String get customizeKindRules => '规则';

  @override
  String get customizeKindMemory => '记忆';

  @override
  String get customizeKindCommands => '命令';

  @override
  String get customizeKindHooks => '钩子';

  @override
  String get customizeScopeUser => '用户';

  @override
  String get customizeScopeProject => '项目';

  @override
  String get customizeScopeLocal => '本地';

  @override
  String get customizeScopePlugin => '已安装';

  @override
  String get customizeUserOnly => '仅用户';

  @override
  String get customizeNew => '新建';

  @override
  String get customizeEmpty => '暂无内容';

  @override
  String get customizeNoMatches => '无匹配项';

  @override
  String get customizeUnsupported => '自定义 Claude Code 需要桌面版应用。';

  @override
  String get customizeSave => '保存';

  @override
  String get customizeRevert => '还原';

  @override
  String get customizeSaved => '已保存';

  @override
  String get customizeUnsaved => '有未保存的更改';

  @override
  String get customizeEdit => '编辑';

  @override
  String get customizeReadOnly => '只读：此文件由 Claude Code 自行维护。';

  @override
  String get customizeEnabled => '已启用';

  @override
  String get customizeDisabled => '已停用';

  @override
  String get customizeLinkUnreachable =>
      '未加载：这是个系统无法打开的链接。请把技能装成真实文件夹，或重新创建链接。';

  @override
  String get customizeBack => '返回';

  @override
  String get customizeClose => '关闭自定义';

  @override
  String customizeDeleteTitle(String name) {
    return '删除 $name？';
  }

  @override
  String customizeDeleteMessage(String path) {
    return '将删除 $path，且无法撤销。';
  }

  @override
  String customizeNewTitle(String kind) {
    return '新建$kind';
  }

  @override
  String get customizeNameHint => '名称';

  @override
  String get customizeNameInvalid =>
      '须以文字或数字开头，不能含空格和 / \\ : * ? \" < > |（最多 64 个）';

  @override
  String get customizeNameUnofficial => '官方规范只用小写字母、数字和 -，上传 claude.ai 可能被拒';

  @override
  String get customizeNameTaken => '已存在同名项';

  @override
  String get customizeCreate => '创建';

  @override
  String customizeLoadFailed(String error) {
    return '无法读取：$error';
  }

  @override
  String customizeSaveFailed(String error) {
    return '无法保存：$error';
  }

  @override
  String get settingsBack => '返回';

  @override
  String get settingsSearch => '搜索设置';

  @override
  String get customizeScopeSynced => '从 claude.ai 同步';

  @override
  String get customizeSyncedReadOnly => '只读：此技能从 claude.ai 同步，本地修改会在下次同步时被覆盖。';

  @override
  String customizeEditFile(String file) {
    return '编辑 $file';
  }

  @override
  String get customizeEmptyPlugins => '还没有安装插件。在 Claude Code 里用 /plugin 安装。';

  @override
  String get customizeEmptyMemory =>
      '还没有记忆。Claude Code 工作时会把了解到的你和这个项目的信息存在这里（自动记忆），之后的对话会读回来。';

  @override
  String get customizeEmptyMcpsUser =>
      '暂无。用这条命令添加：claude mcp add --scope user <名称> -- <命令>';

  @override
  String get customizeEmptyMcpsLocal => '暂无。在项目目录里运行 claude mcp add 添加。';

  @override
  String get customizeEmptyMcpsProject => '暂无。和项目共享的服务器写在项目的 .mcp.json 里。';

  @override
  String customizeEmptyHooks(String file) {
    return '暂无。钩子写在 $file 的 \"hooks\" 里。';
  }

  @override
  String get customizeConnectorReadOnly =>
      '只读：这是 claude.ai 连接器，请在 claude.ai 设置的「连接器」里管理。';

  @override
  String get settingsSectionModels => '模型';

  @override
  String get modelsTitle => '模型';

  @override
  String get modelsDefault => '新会话默认模型';

  @override
  String get modelsDefaultDescription => '未设置时，新会话沿用上次选择的模型。';

  @override
  String get modelsDefaultLast => '上次所选';

  @override
  String modelsChoiceLabel(String label, String value) {
    return '$label：$value';
  }

  @override
  String get modelsBuiltinName => 'Claude Code（跟随本机配置）';

  @override
  String get modelsBuiltinDefault => 'Claude Code 默认';

  @override
  String get modelsBuiltinBadge => '内置';

  @override
  String get modelsBuiltinDescription => '使用本机的登录和配置，不做任何改动';

  @override
  String get modelsProviders => '上游';

  @override
  String modelsEnableProvider(String name) {
    return '在模型选择中显示 $name';
  }

  @override
  String get modelsDragToReorder => '拖动排序';

  @override
  String get modelsFeaturedWhy => '为什么我看到这个？';

  @override
  String get modelsFeaturedNote => '这些站点目前已经被官方收录';

  @override
  String get modelsFeaturedNoteHow => '接入一键导入，即可免费参与收录';

  @override
  String get modelsFeaturedNoteLink => '我也要接入';

  @override
  String modelsImportTitle(String host) {
    return '从 $host 导入上游';
  }

  @override
  String get modelsImportProtocol => '协议';

  @override
  String get modelsImportUrl => '地址';

  @override
  String get modelsImportKeyLabel => '密钥';

  @override
  String get modelsImportListedBadge => '官方收录';

  @override
  String get modelsImportNoKey => '无，导入后再填';

  @override
  String modelsImportExisting(String name) {
    return '你已经添加过这个上游：$name。';
  }

  @override
  String get modelsImportNamePlaceholder => '名称';

  @override
  String get modelsImportAdd => '导入模型';

  @override
  String get modelsImportFinish => '导入';

  @override
  String get modelsImportWithoutModels => '不选模型，直接导入';

  @override
  String get modelsImportPreparing => '正在为您准备模型中…';

  @override
  String modelsImportUpdateKey(String name) {
    return '更新「$name」的密钥';
  }

  @override
  String modelsImportOpenExisting(String name) {
    return '打开「$name」';
  }

  @override
  String get modelsImportAsNew => '另存为新上游';

  @override
  String get modelsImportInvalid => '这个导入链接无法使用';

  @override
  String get modelsImportInvalidDetail =>
      '链接里需要有 Base URL（http 或 https）和 BaoCode 支持的协议。请让站点重新生成链接，或在 设置 → 模型 中手动添加上游。';

  @override
  String get modelsAddProvider => '添加上游';

  @override
  String get modelsMagpieJoin => '接入 magpie';

  @override
  String get modelsMagpieBadge => '跟随 magpie';

  @override
  String get modelsMagpieGateway => 'magpie 网关';

  @override
  String get modelsMagpieGatewayDescription =>
      '模型、账号和路由都在 magpie 里管理，这里的列表跟着它自动更新。新出现的路由组、图片模型，以及 magpie 给 Claude Code 选的模型会自动启用，其他的在下面勾选。';

  @override
  String get modelsMagpieRunning => '运行中';

  @override
  String get modelsMagpieNotRunning => 'magpie 未运行';

  @override
  String get modelsMagpieNotRunningDetail =>
      '打开 magpie，或运行 magpie serve。它没运行时，用它的模型的会话会失败。';

  @override
  String get modelsMagpieSync => '同步模型';

  @override
  String get modelsNewProviderName => '新上游';

  @override
  String get modelsProviderNoUrl => '未设置 Base URL';

  @override
  String modelsModelCount(int count) {
    return '$count 个模型';
  }

  @override
  String get modelsAccounts => '账号';

  @override
  String get modelsAccountsDescription =>
      '用 ChatGPT 账号登录，按套餐额度使用 Codex 模型。添加多个账号时，请求按下方的负载模式分配，额度用尽的账号会自动让给下一个。';

  @override
  String get modelsAccountsDescriptionAntigravity =>
      '用 Google 账号登录，按套餐额度使用 Antigravity 的模型（Gemini、Claude），始终在 BaoCode 内置内核上运行。每组模型各有额度：某组用尽的账号只在这组模型上让给下一个。Google 发现账号在 Antigravity 之外使用时可能封号，请用可以承受损失的账号。';

  @override
  String get modelsAccountsNone => '还没有账号';

  @override
  String modelsAccountCount(int count) {
    return '$count 个账号';
  }

  @override
  String get modelsAddAccount => '添加账号';

  @override
  String get modelsAddAccountDescription => '在浏览器中打开 ChatGPT 登录页。';

  @override
  String get modelsAccountsImport => '导入';

  @override
  String get modelsAccountsImportTitle => '导入账号';

  @override
  String get modelsAccountsImportFile => '选择文件…';

  @override
  String get modelsAccountsImportDescription => '输入或选择 JSON 格式的账号凭据。';

  @override
  String get modelsAccountsPaste => '输入 JSON…';

  @override
  String get modelsAccountsPastePlaceholder => '在此输入或粘贴 JSON 凭据。';

  @override
  String get modelsAccountsImportConfirm => '导入这些 ChatGPT 凭据？';

  @override
  String get modelsAccountsImportConfirmDetail =>
      'BaoCode 会安全保存凭据，不修改原文件，导入时也不会主动刷新令牌。但后续续期可能轮换刷新令牌，导致原工具需要重新登录。请只导入你有权使用的凭据。';

  @override
  String get modelsAccountsImportFailed => '无法读取或导入凭据。';

  @override
  String modelsAccountsImportSummary(int count) {
    return '已导入账号：$count';
  }

  @override
  String modelsAccountsImportKept(int count) {
    return '已存在，保留现有登录：$count';
  }

  @override
  String modelsAccountsImportItemFailed(int index, String error) {
    return '第 $index 项：$error';
  }

  @override
  String get modelsAccountSigningIn => '等待登录…';

  @override
  String get modelsAccountSigningInDetail => '请在浏览器中完成登录；如果浏览器没有打开，可复制链接手动打开。';

  @override
  String get modelsAccountCopyLink => '复制链接';

  @override
  String modelsAccountSignInFailed(String error) {
    return '登录失败：$error';
  }

  @override
  String get modelsRefreshQuota => '刷新全部额度';

  @override
  String modelsAccountRefreshQuota(String name) {
    return '刷新 $name 的额度';
  }

  @override
  String get modelsAccountRemove => '移除账号';

  @override
  String modelsAccountRemoveConfirm(String name) {
    return '移除“$name”？';
  }

  @override
  String get modelsAccountRemoveDetail => '将从本机删除它的登录凭据。';

  @override
  String modelsAccountEnable(String name) {
    return '使用 $name';
  }

  @override
  String get modelsAccountDisabled => '已禁用';

  @override
  String get modelsAccountLimited => '额度已用尽';

  @override
  String get modelsAccountQuotaUnknown => '额度尚未获取';

  @override
  String get modelsQuotaShortWindow => '短周期';

  @override
  String get modelsQuotaLongWindow => '长周期';

  @override
  String modelsQuotaLastUpdated(String time) {
    return '上次更新 $time';
  }

  @override
  String get modelsQuotaWeek => '每周';

  @override
  String modelsQuotaHours(int count) {
    return '$count 小时';
  }

  @override
  String modelsQuotaDays(int count) {
    return '$count 天';
  }

  @override
  String modelsQuotaUsed(int percent) {
    return '已用 $percent%';
  }

  @override
  String modelsQuotaRemaining(int percent) {
    return '剩余 $percent%';
  }

  @override
  String quotaBarWindowLeft(String window, int percent) {
    return '$window剩 $percent%';
  }

  @override
  String quotaBarAvailable(int count, int total) {
    return '$count/$total 可用';
  }

  @override
  String quotaBarAllOut(String time) {
    return '账号额度全部用尽 · $time 恢复';
  }

  @override
  String quotaBarBackAt(String time) {
    return '额度已用尽 · $time 恢复';
  }

  @override
  String get quotaBarNone => '没有可用的账号';

  @override
  String get quotaBarThisChat => '当前对话';

  @override
  String get quotaBarRefresh => '刷新额度数据';

  @override
  String modelsQuotaResetsIn(String time) {
    return '$time后重置';
  }

  @override
  String modelsQuotaResetsAt(String time) {
    return '$time 重置';
  }

  @override
  String modelsQuotaCredits(String credits) {
    return '额外点数：$credits';
  }

  @override
  String modelsDurationMinutes(int count) {
    return '$count 分钟';
  }

  @override
  String modelsDurationHours(int hours, int minutes) {
    return '$hours 小时 $minutes 分钟';
  }

  @override
  String get modelsBalance => '负载模式';

  @override
  String get modelsBalanceRoundRobin => '轮询';

  @override
  String get modelsBalanceRoundRobinDescription =>
      '每个新会话轮流分给下一个账号，之后一直留在该账号上（保留缓存）。';

  @override
  String get modelsBalanceFillFirst => '用完再换';

  @override
  String get modelsBalanceFillFirstDescription => '优先使用排在前面的账号，额度用尽后再换下一个。';

  @override
  String get modelsBalanceMostRemaining => '剩余优先';

  @override
  String get modelsBalanceMostRemainingDescription => '每个新会话分给剩余额度最多的账号。';

  @override
  String get modelsAccountPortBusy =>
      '登录回调用的 1455 端口被其他程序占用了（例如 Docker 里的代理，或正在登录的 Codex CLI）。照常在浏览器里登录即可：登录后的页面会打不开或显示别的内容，把地址栏里的完整地址复制粘贴到下面。';

  @override
  String get modelsAccountPortBusyAntigravity =>
      '登录回调用的 51121 端口被其他程序占用了（例如 Antigravity 本身，或正在登录的代理）。照常在浏览器里登录即可：登录后的页面会打不开或显示别的内容，把地址栏里的完整地址复制粘贴到下面。';

  @override
  String get modelsAccountCallback => '登录后的地址';

  @override
  String get modelsAccountCallbackDetail => '如果浏览器没有自动跳回，把登录后地址栏里的地址粘贴到这里。';

  @override
  String get modelsProtocolAnthropic => 'Anthropic 兼容';

  @override
  String get modelsProtocolGemini => 'Gemini 兼容';

  @override
  String get modelsConnection => '连接';

  @override
  String get modelsName => '名称';

  @override
  String get modelsIcon => '图标';

  @override
  String get modelsIconDescription =>
      '显示在模型选择器中它的分组标题前：厂商标识、网站图标或自定义图片。未设置时按 Base URL 识别厂商。';

  @override
  String get modelsIconChange => '更换图标';

  @override
  String get modelsProtocol => '协议';

  @override
  String get modelsProtocolDescription =>
      'OpenAI 与 Gemini 接口经本地代理转换 Claude Code 的请求和响应。';

  @override
  String get modelsBaseUrl => 'Base URL';

  @override
  String get modelsBaseUrlAnthropicHint =>
      '不带 /v1，同 ANTHROPIC_BASE_URL：Claude Code 会自己加 /v1/messages。';

  @override
  String get modelsBaseUrlOpenAIHint => '按上游文档填写；路径里没有版本号（…/v1）时自动加 /v1。';

  @override
  String get modelsBaseUrlGeminiHint =>
      '按上游文档填写（通常以 /v1beta 结尾）；只填域名时自动补 /v1beta。';

  @override
  String get modelsCustomUrls => '自定义地址';

  @override
  String get modelsCustomUrlsDescription =>
      '拉模型列表和对话请求的地址默认由 Base URL 拼出；上游不按惯例时，在这里填完整地址。';

  @override
  String get modelsModelsUrl => '模型列表地址';

  @override
  String get modelsModelsUrlDescription =>
      '测试连接和获取模型时 GET 这个地址。留空用灰字所示、由 Base URL 拼出的地址。';

  @override
  String get modelsEndpointUrl => '端点地址';

  @override
  String get modelsEndpointUrlDescription =>
      '每次对话 POST 到这个完整地址。留空用灰字所示、由 Base URL 拼出的地址。单独设了其他端点类型的模型仍按 Base URL。';

  @override
  String get modelsEndpointUrlAnthropicDescription =>
      '每次对话 POST 到这个完整地址，Claude Code 改经本地代理转发。留空用灰字所示、由 Base URL 拼出的地址。单独设了其他端点类型的模型仍按 Base URL。';

  @override
  String get modelsApiKey => 'API Key';

  @override
  String get modelsApiKeyDescription => '保存在系统钥匙串中，不写入 settings.json。';

  @override
  String get modelsApiKeyShow => '显示 Key';

  @override
  String get modelsApiKeyHide => '隐藏 Key';

  @override
  String modelsApiKeyError(String error) {
    return 'Key 保存失败：$error';
  }

  @override
  String get modelsTest => '测试连接';

  @override
  String get modelsTesting => '正在连接…';

  @override
  String modelsTestOk(int count) {
    return '连接成功：上游列出了 $count 个模型。';
  }

  @override
  String modelsTestFailed(String error) {
    return '连接失败：$error';
  }

  @override
  String get modelsModelsGroup => '模型列表';

  @override
  String get modelsModelsDescription => '勾选的模型会出现在模型选择中。';

  @override
  String get modelsFetch => '从上游获取…';

  @override
  String get modelsAddModel => '手动添加…';

  @override
  String get modelsSearch => '搜索模型';

  @override
  String get modelsNone => '还没有模型：从上游获取，或手动添加。';

  @override
  String get modelsNoMatch => '没有匹配的模型。';

  @override
  String get modelsMissing => '上游已下架';

  @override
  String get modelsMissingTooltip => '上游已不再列出此模型；会一直保留，直到你手动移除。';

  @override
  String modelsRemoveMissing(int count) {
    return '移除已下架（$count）';
  }

  @override
  String modelsRemoveMissingConfirm(int count) {
    return '移除 $count 个上游已下架的模型？';
  }

  @override
  String get modelsCustom => '手动';

  @override
  String modelsShowAll(int count) {
    return '显示全部（$count）';
  }

  @override
  String get modelsShowChecked => '仅显示已勾选';

  @override
  String get modelsNoneChecked => '还没有勾选模型：点「显示全部」来勾选。';

  @override
  String get modelsEdit => '编辑…';

  @override
  String get modelsDuplicate => '复制…';

  @override
  String get modelsRemove => '移除';

  @override
  String get modelsMore => '更多操作';

  @override
  String get modelsTestModel => '测试';

  @override
  String get modelsTestModels => '批量测试';

  @override
  String get modelsTestModelFailed => '失败';

  @override
  String get modelsCopyTestError => '复制错误信息';

  @override
  String modelsTestFirstText(String seconds) {
    return '首字 ${seconds}s';
  }

  @override
  String modelsTestTotal(String seconds) {
    return '总耗时 ${seconds}s';
  }

  @override
  String modelsEnableModel(String name) {
    return '启用 $name';
  }

  @override
  String get modelsRoles => '角色映射';

  @override
  String get modelsRolesDescription =>
      'Claude Code 在各类工作中使用的模型；未设置时使用当前所选模型。除主模型外，都可以选其他上游的模型，请求会经 BaoCode 的本地代理发过去。';

  @override
  String get modelsRoleUnset => '未设置';

  @override
  String get modelsRoleMain => '主模型';

  @override
  String get modelsRoleMainDescription => '会话所选的模型被移除后，改用此模型。';

  @override
  String get modelsRoleOpus => 'Opus 档位';

  @override
  String get modelsRoleOpusDescription =>
      'ANTHROPIC_DEFAULT_OPUS_MODEL：「opus」对应的模型，例如计划模式。';

  @override
  String get modelsRoleSonnet => 'Sonnet 档位';

  @override
  String get modelsRoleSonnetDescription =>
      'ANTHROPIC_DEFAULT_SONNET_MODEL：「sonnet」对应的模型。';

  @override
  String get modelsRoleHaiku => 'Haiku 档位';

  @override
  String get modelsRoleHaikuDescription =>
      'ANTHROPIC_DEFAULT_HAIKU_MODEL：Claude Code 的后台任务，以及会话标题生成。';

  @override
  String get modelsRoleHaikuWarning => '未设置时，后台任务会使用所选模型，可能更慢、更贵。建议选一个小而快的模型。';

  @override
  String get modelsRoleSubagent => '子 Agent';

  @override
  String get modelsRoleSubagentDescription =>
      'CLAUDE_CODE_SUBAGENT_MODEL：所有子 Agent 使用的模型，包括内置的 Explore、Plan 和定义为 inherit 的，优先于子 Agent 定义或调用时指定的模型。';

  @override
  String get modelsRoleMissing => '这个模型已不在它的上游里，用到它的请求会失败。';

  @override
  String get modelsAdvanced => '高级';

  @override
  String get modelsAuth => '认证方式';

  @override
  String get modelsAuthDescription =>
      'Key 的发送方式。自动：api.anthropic.com 用 x-api-key，其他用 Bearer。';

  @override
  String get modelsAuthAuto => '自动';

  @override
  String get modelsNonessential => '禁用非必要流量';

  @override
  String get modelsNonessentialDescription =>
      'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC：不发送遥测、错误报告和更新检查（Anthropic 以外的上游不会响应这些请求）。';

  @override
  String get modelsPreserveThinking => '回传推理内容';

  @override
  String get modelsPreserveThinkingDescription =>
      '在后续请求中回传模型的推理内容（reasoning_content），DeepSeek 等上游需要。';

  @override
  String get modelsPromptCacheKey => '提示缓存键';

  @override
  String get modelsPromptCacheKeyDescription =>
      '为每个对话发送独立的 prompt_cache_key，让上游（或背后有多个后端的中转站）把同一对话的请求路由到已缓存的位置。上游不接受该字段时请关闭。';

  @override
  String get modelsEnv => '额外环境变量';

  @override
  String get modelsEnvDescription => '每行一个 KEY=VALUE，在以上设置之后传给 Claude Code。';

  @override
  String get modelsHeaders => '自定义请求头';

  @override
  String get modelsHeadersDescription =>
      '每行一个 Name: Value，对此上游的每次请求都会带上。值里可用双花括号变量 CLAUDE_SESSION_ID（本次对话的会话）与 ANTHROPIC_MODEL（所请求的模型）；走直连 Anthropic 协议时这两个变量原样发出，可用的只有固定值。鉴权头（Authorization、x-api-key）在此忽略：Key 在下方设置。';

  @override
  String get modelsDuplicateProvider => '复制上游';

  @override
  String get modelsDuplicateProviderDescription => '复制一份此上游，连同模型、设置和 Key。';

  @override
  String modelsDuplicateName(String name) {
    return '$name 副本';
  }

  @override
  String get modelsDelete => '删除上游';

  @override
  String get modelsDeleteDescription => '删除此上游，以及钥匙串中的 Key。';

  @override
  String modelsDeleteConfirm(String name) {
    return '删除「$name」？';
  }

  @override
  String get modelsDeleteDetail => '使用其模型的会话下次启动时改用 Claude Code 自带的模型。';

  @override
  String modelsFetchTitle(String name) {
    return '$name 的模型';
  }

  @override
  String get modelsFetchLoading => '正在向上游获取…';

  @override
  String modelsFetchFailed(String error) {
    return '获取模型失败：$error';
  }

  @override
  String get modelsFetchEmpty => '上游没有列出任何模型。';

  @override
  String get modelsFetchSelectAll => '全选';

  @override
  String get modelsFetchSelectNone => '全不选';

  @override
  String modelsFetchSelected(int count, int total) {
    return '已选 $count / $total';
  }

  @override
  String get modelsFetchNew => '新';

  @override
  String get modelsFetchApply => '应用';

  @override
  String get modelsRetry => '重试';

  @override
  String get modelsAddTitle => '添加模型';

  @override
  String get modelsEditTitle => '编辑模型';

  @override
  String get modelsModelId => '模型 ID';

  @override
  String get modelsModelIdHint => '上游的模型名，如 gpt-5';

  @override
  String get modelsModelIdTaken => '该上游已有此模型。';

  @override
  String get modelsModelLabel => '显示名';

  @override
  String get modelsModelLabelHint => '可选';

  @override
  String get modelsContextWindow => '默认上下文';

  @override
  String get modelsContextWindowHint => 'token 数，如 128K；留空为 200K';

  @override
  String get modelsContextInvalid => '请输入 token 数，如 200K。';

  @override
  String get modelsMaxOutputTokens => '最大输出 Token';

  @override
  String get modelsMaxOutputTokensHint => 'token 数，如 64K；留空使用默认';

  @override
  String get modelsMaxOutputInvalid => '请输入 token 数，如 64K。';

  @override
  String modelsMaxOutputBadge(String tokens) {
    return '输出 $tokens';
  }

  @override
  String get modelsEffortOptions => '推理强度档位';

  @override
  String get modelsEffortOptionsDescription => '在模型选择中提供；未选择时默认 Medium。';

  @override
  String get modelsEffortAddHint => '如 minimal';

  @override
  String get modelsEffortInvalid => '只能包含字母、数字和连字符。';

  @override
  String get modelsContextOptions => '上下文档位';

  @override
  String get modelsContextOptionsDescription => '在模型选择中提供；默认上下文总在其中。';

  @override
  String get modelsContextAddHint => '如 128K';

  @override
  String get modelsOptionAdd => '添加';

  @override
  String modelsOptionRemove(String name) {
    return '移除 $name';
  }

  @override
  String get modelsOptionsReset => '恢复默认';

  @override
  String get modelsOptionsNone => '无：不提供选择。';

  @override
  String get modelsNoImages => '不支持图片';

  @override
  String get modelsKind => '用途';

  @override
  String get modelsKindChat => '对话';

  @override
  String get modelsKindImage => '图片生成（Images API）';

  @override
  String get modelsKindImageChat => '图片生成（对话接口）';

  @override
  String get modelsKindDescription =>
      '图片模型不出现在模型选择器里：agent 通过 generate_image 工具用它们生成图片。';

  @override
  String get modelsEndpoint => '端点类型';

  @override
  String modelsEndpointUpstream(String protocol) {
    return '跟随上游（$protocol）';
  }

  @override
  String get modelsEndpointDescription =>
      '这个模型的请求发往哪种接口，Base URL 和 Key 与上游相同。中转站同时提供多种接口时，可以让 Claude 模型走 Anthropic 接口、GPT 模型走 Responses、Gemini 模型走 Gemini 兼容。';

  @override
  String get modelsModelEndpointUrlDescription =>
      '这个模型的请求发到这个完整地址。与端点类型互不影响：类型决定请求格式，地址只决定发到哪里。留空用灰字所示的地址。';

  @override
  String get modelsImageBadge => '图片';

  @override
  String get modelsImage => '图片生成模型';

  @override
  String get modelsImageDescription =>
      'agent 生成图片（generate_image 工具）时用的模型，除非你让它换一个；选「每次询问」时在对话里选。图片模型在上游的模型列表里启用。';

  @override
  String get modelsImageFirst => '每次询问';

  @override
  String get modelsImageNone => '未启用图片模型';

  @override
  String get modelsSave => '保存';

  @override
  String get modelsManage => '管理模型…';

  @override
  String modelsFallbackHint(String picked, String fallback) {
    return '$picked 的安全检查拦下了一条消息，Claude Code 已改用 $fallback 回答。可在菜单里切回。';
  }

  @override
  String modelsFallbackSwitchBack(String name) {
    return '切回 $name';
  }

  @override
  String get modelsAuxiliary => '辅助模型';

  @override
  String get modelsAuxiliaryDescription =>
      '用于一些辅助性的工作，比如生成对话标题、提交信息等。自动：使用会话的模型（提交信息使用新会话默认模型），属于上游时取该上游的 Haiku 档位。';

  @override
  String get modelsAuxiliaryAuto => '自动';

  @override
  String get modelsAuxiliaryBuiltin => 'Claude Code Haiku（本机配置）';

  @override
  String get settingsSectionUpdates => '更新';

  @override
  String get updatesSettingsTitle => '更新';

  @override
  String get updatesSettingsDescription => 'BaoCode 会在 baocode.dev 上检查新版本。';

  @override
  String get updateCurrentVersion => '当前版本';

  @override
  String updateLastChecked(String time) {
    return '上次检查：$time';
  }

  @override
  String get updateNeverChecked => '尚未检查';

  @override
  String get updateCheckNow => '检查更新';

  @override
  String get updateChecking => '正在检查更新…';

  @override
  String get updateUpToDate => 'BaoCode 已是最新版本。';

  @override
  String updateAvailable(String version) {
    return 'BaoCode $version 已发布。';
  }

  @override
  String updateReady(String version) {
    return 'BaoCode $version 已下载，重启即可完成更新。';
  }

  @override
  String updateDownloading(String version) {
    return '正在下载 BaoCode $version…';
  }

  @override
  String updateDownloadingProgress(String version, int percent) {
    return '正在下载 BaoCode $version… $percent%';
  }

  @override
  String updateMandatory(String version) {
    return '当前版本的 BaoCode 已停止支持，请更新到 $version。';
  }

  @override
  String get updateRestartNow => '立即重启更新';

  @override
  String get updateLater => '稍后';

  @override
  String get updateSkip => '跳过此版本';

  @override
  String get updateSkippedNote => '已跳过此版本：不会再提醒，但仍可在此安装。';

  @override
  String updateFailed(String error) {
    return 'BaoCode 更新失败：$error';
  }

  @override
  String updateCheckFailed(String error) {
    return '检查更新失败：$error';
  }

  @override
  String get updateDisabled => '更新已关闭（update.mode 为 \"none\"）。';

  @override
  String get updateUnsupported => '此版本的 BaoCode 不支持自动更新。';

  @override
  String updateManual(String reason) {
    return 'BaoCode 无法在当前位置自动更新（$reason），请从 baocode.dev 下载新版本。';
  }

  @override
  String get updateOpenDownloadPage => '打开下载页';

  @override
  String updateUnfinished(String version, String current) {
    return 'BaoCode $version 没有装上，当前仍是 $current。可以在“设置 → 更新”里重试，或者从 baocode.dev 下载安装。';
  }

  @override
  String get updateShowLog => '查看安装日志';

  @override
  String get updateReleaseNotes => '更新日志';

  @override
  String updateReleaseNotesFor(String version) {
    return '$version 更新内容';
  }

  @override
  String get updateMode => '更新方式';

  @override
  String get updateModeDescription => 'BaoCode 是否自动检查新版本（设置项 update.mode）。';

  @override
  String updateModeLabel(String name) {
    return '更新方式：$name';
  }

  @override
  String get updateModeDefault => '自动检查并下载';

  @override
  String get updateModeManual => '仅手动检查';

  @override
  String get updateModeNone => '关闭';

  @override
  String get diagnosticsTitle => '诊断日志';

  @override
  String get diagnosticsDescription =>
      '把 BaoCode 的错误日志和系统记录的崩溃和卡死报告发给开发者，帮助排查问题。只有点击上传时才会发送。';

  @override
  String get diagnosticsUpload => '上传…';

  @override
  String get diagnosticsDialogTitle => '上传诊断日志';

  @override
  String get diagnosticsNotePlaceholder => '备注（选填）：遇到了什么问题，怎样复现';

  @override
  String diagnosticsFiles(int count, String size) {
    return '将上传 $count 个日志文件（$size）。';
  }

  @override
  String get diagnosticsNoFiles => '暂时没有日志，只会上传备注和版本信息。';

  @override
  String diagnosticsDumps(int count, String size) {
    return '包含卡死时的内存转储（$count 个，$size）';
  }

  @override
  String get diagnosticsDumpsDetail => '内存转储可能含有已打开文件的内容和路径。超过 10 MB 时只附带最新的。';

  @override
  String get diagnosticsPrivacy =>
      '日志里的用户目录会替换成 ~。同时发送版本、系统和语言，但不包含使用统计的安装 ID。服务器上保存 90 天。';

  @override
  String get diagnosticsSend => '上传';

  @override
  String get diagnosticsUploading => '正在上传…';

  @override
  String get diagnosticsUploaded => '已上传。报告编号：';

  @override
  String get diagnosticsUploadedDetail => '把这个编号告诉 BaoCode 开发者，就能找到这份日志。';

  @override
  String diagnosticsOmittedDumps(int count) {
    return '已省略 $count 个较早的内存转储（超过 10 MB）。';
  }

  @override
  String get diagnosticsCopyId => '复制编号';

  @override
  String get diagnosticsCopied => '已复制';

  @override
  String get diagnosticsRetry => '重试';

  @override
  String get diagnosticsTooLarge => '日志超过 10 MB，无法上传。';

  @override
  String get diagnosticsRateLimited => '上传太频繁，请稍后再试。';

  @override
  String diagnosticsRefused(int status) {
    return '服务器没有接受这份日志（HTTP $status）。';
  }

  @override
  String diagnosticsServerError(String status) {
    return '服务器暂时无法接收日志（$status），请稍后再试。';
  }

  @override
  String diagnosticsFailed(String error) {
    return '上传失败：$error';
  }

  @override
  String get cmdCheckForUpdates => '检查更新...';

  @override
  String get settingsSectionAppearance => '外观';

  @override
  String get settingsAppearanceKeywords => '主题 颜色 配色 深色 浅色 theme color';

  @override
  String get appearanceSettingsTitle => '外观';

  @override
  String get appearanceSettingsColorTheme => '颜色主题';

  @override
  String get appearanceSettingsColorThemeDescription => '对话、IDE 和终端使用的配色。';

  @override
  String appearanceSettingsColorThemeDescriptionWithKey(String key) {
    return '对话、IDE 和终端使用的配色。“首选项：颜色主题”（$key）可在列表中边移动边预览。';
  }

  @override
  String appearanceSettingsColorThemeLabel(String theme) {
    return '颜色主题：$theme';
  }

  @override
  String get appearanceSettingsPreferredLightTheme => '日间首选主题';

  @override
  String get appearanceSettingsPreferredLightThemeDescription =>
      '处于自动模式且系统为浅色外观时使用的主题。';

  @override
  String appearanceSettingsPreferredLightThemeLabel(String theme) {
    return '日间首选主题：$theme';
  }

  @override
  String get appearanceSettingsPreferredDarkTheme => '夜间首选主题';

  @override
  String get appearanceSettingsPreferredDarkThemeDescription =>
      '处于自动模式且系统为深色外观时使用的主题。';

  @override
  String appearanceSettingsPreferredDarkThemeLabel(String theme) {
    return '夜间首选主题：$theme';
  }

  @override
  String get appearanceSettingsChatWidth => '对话宽度';

  @override
  String get appearanceSettingsChatWidthDescription =>
      '窗口很宽时，对话、输入框和设置页最多能有多宽。';

  @override
  String get appearanceSettingsChatWidthDefault => '默认';

  @override
  String get appearanceSettingsChatWidthFull => '全宽';

  @override
  String appearanceSettingsChatWidthLabel(String width) {
    return '对话宽度：$width';
  }

  @override
  String get appearanceSettingsAgentLoader => '智能体加载中';

  @override
  String get appearanceSettingsAgentLoaderDescription =>
      '侧栏、标签页和搜索里，智能体工作时，或它启动的任务仍在后台运行时，显示在它旁边的动画。';

  @override
  String get appearanceSettingsSubagentLoader => '子代理运行中';

  @override
  String get appearanceSettingsSubagentLoaderDescription =>
      '子代理运行时，显示在对话里它的卡片和输入框上方它那一行的动画。';

  @override
  String appearanceSettingsLoaderLabel(String what, String style) {
    return '$what：$style';
  }

  @override
  String get appearanceSettingsLoaderSpeed => '速度';

  @override
  String appearanceSettingsLoaderSpeedLabel(String what, String speed) {
    return '$what速度：$speed';
  }

  @override
  String get loaderStyleSnake => '贪吃蛇';

  @override
  String get loaderStyleStack => '堆积消行';

  @override
  String get loaderStyleTwinkle => '随机闪烁';

  @override
  String get loaderStyleFill => '堆满再清空';

  @override
  String get loaderStylePulse => '方形脉冲';

  @override
  String get loaderStyleRipple => '十字涟漪';

  @override
  String get loaderStyleSweep => '斜向扫描';

  @override
  String get loaderStyleRain => '像素雨';

  @override
  String get loaderStyleChecker => '棋盘交替';

  @override
  String get loaderStyleSpinner => '经典转圈';

  @override
  String get loaderStyleTwinSpinner => '双头转圈';

  @override
  String get loaderStyleCorners => '四角轮闪';

  @override
  String get loaderStyleDots => '三点跳动';

  @override
  String get loaderStyleEqualizer => '均衡器';

  @override
  String get loaderStyleBar => '不定进度条';

  @override
  String get loaderStyleScan => '扫描线';

  @override
  String get loaderStyleHourglass => '沙漏';

  @override
  String get loaderStyleBreathe => '整体呼吸';

  @override
  String get loaderStyleCircle => '圆环（原版）';

  @override
  String get appearanceSettingsUserMessageStyle => '用户消息样式';

  @override
  String get appearanceSettingsUserMessageStyleDescription =>
      '你发出的消息在对话中的样子：整宽显示，滚动时当前这轮的消息停在顶部；或者像聊天一样靠右显示为气泡，随内容滚走。';

  @override
  String get appearanceSettingsUserMessageStyleSticky => '整宽滚动吸顶';

  @override
  String get appearanceSettingsUserMessageStyleBubble => '用户对话风格';

  @override
  String appearanceSettingsUserMessageStyleLabel(String style) {
    return '用户消息样式：$style';
  }

  @override
  String get appearanceSettingsEditDetail => '文件编辑';

  @override
  String get appearanceSettingsEditDetailDescription =>
      'Agent 编辑文件时在对话中的样子：直接显示为改动卡片；或者省略为一行，点开才看到改动。';

  @override
  String get appearanceSettingsEditDetailCard => '显示改动';

  @override
  String get appearanceSettingsEditDetailCompact => '省略';

  @override
  String appearanceSettingsEditDetailLabel(String detail) {
    return '文件编辑：$detail';
  }

  @override
  String get appearanceSettingsReplyScroll => '回复时滚动';

  @override
  String get appearanceSettingsReplyScrollDescription =>
      'Agent 回复时对话停在哪里：自动跟随最新输出；或者锚定开头，你的消息到顶部后就不再自动滚动，从回复开头往下读。手动滚到底部后恢复跟随。';

  @override
  String get appearanceSettingsReplyScrollFollow => '自动';

  @override
  String get appearanceSettingsReplyScrollStart => '锚定开头';

  @override
  String appearanceSettingsReplyScrollLabel(String choice) {
    return '回复时滚动：$choice';
  }

  @override
  String get appearanceSettingsMinimap => '对话缩略图';

  @override
  String get appearanceSettingsMinimapDescription =>
      '在对话旁显示整段对话的缩略图，滚动时显示当前所在位置，点击或拖动即可跳转。开启时代替右侧滚动条；窗口太窄时不显示。关闭后恢复右侧滚动条。';

  @override
  String get appearanceSettingsWindowBlur => '原生高斯模糊';

  @override
  String get appearanceSettingsWindowBlurDescription =>
      '窗口底部使用系统的模糊效果（macOS 的侧边栏材质、Windows 11 的亚克力），侧边栏和对话区会透出窗口后面的内容。关闭后窗口不透明。';

  @override
  String get appearanceSettingsSidebarTimes => '侧边栏显示时间';

  @override
  String get appearanceSettingsSidebarTimesDescription =>
      '在侧边栏每个智能体的右侧显示它最后一次活动的时间。关闭后只在鼠标悬停时显示。';

  @override
  String get appearanceSettingsMessageTimes => '显示消息时间';

  @override
  String get appearanceSettingsMessageTimesDescription =>
      '在对话中的用户消息和助手回复旁显示发送时间，并在跨天对话中插入日期分隔线。悬停或点击时间可查看完整日期时间。';

  @override
  String get appearanceSettingsReplyImageBranding => '复制图片品牌标识';

  @override
  String get appearanceSettingsReplyImageBrandingDescription =>
      '将回复复制为图片时，在右下角显示 BaoCode 品牌标识。';

  @override
  String chatDateYearMonthDay(int year, String month, int day) {
    return '$year年$month月$day日';
  }

  @override
  String get appearanceSettingsMinimapGlass => '液态玻璃不透明度';

  @override
  String get appearanceSettingsMinimapGlassDescription =>
      '缩略图上标出当前位置的液态玻璃有多明显，包括它的底色、阴影和高光。调到 0% 时只保留当前位置的内容提亮。';

  @override
  String appearanceSettingsMinimapGlassLabel(String opacity) {
    return '缩略图玻璃不透明度：$opacity';
  }

  @override
  String get appearanceSettingsMinimapElasticity => '液态玻璃弹性';

  @override
  String get appearanceSettingsMinimapElasticityDescription =>
      '滚动时液态玻璃跟随的弹性：越弹，玻璃移动时上下拉伸得越明显，停下时再收回。';

  @override
  String appearanceSettingsMinimapElasticityLabel(String level) {
    return '缩略图玻璃弹性：$level';
  }

  @override
  String get minimapElasticityOff => '关闭';

  @override
  String get minimapElasticitySubtle => '轻微';

  @override
  String get minimapElasticityMedium => '适中';

  @override
  String get minimapElasticityBouncy => 'Q 弹';

  @override
  String get appearanceSettingsMinimapSide => '缩略图位置';

  @override
  String get appearanceSettingsMinimapSideDescription =>
      '缩略图放在对话的左侧还是右侧。放在右侧时占用滚动条的位置，在侧边面板按钮的下方。';

  @override
  String appearanceSettingsMinimapSideLabel(String side) {
    return '缩略图位置：$side';
  }

  @override
  String get minimapSideLeft => '左侧';

  @override
  String get minimapSideRight => '右侧';

  @override
  String get minimapMarkMessage => '标记待审查';

  @override
  String get minimapUnmarkMessage => '取消标记';

  @override
  String get appearanceSettingsMarkedMessageHue => '标记消息颜色';

  @override
  String get appearanceSettingsMarkedMessageHueDescription =>
      '缩略图上被标记为待审查的消息所用的颜色，由主题强调色的色相旋转得到：默认分裂互补（150°），也可选互补（180°）、三元色（120°）、四分色（90°）。';

  @override
  String appearanceSettingsMarkedMessageHueLabel(String hue) {
    return '标记消息颜色：$hue';
  }

  @override
  String get markedMessageHueSplit => '分裂互补（150°）';

  @override
  String get markedMessageHueComplementary => '互补（180°）';

  @override
  String get markedMessageHueTriadic => '三元色（120°）';

  @override
  String get markedMessageHueTetradic => '四分色（90°）';

  @override
  String get appearanceSettingsCodeFont => '代码字体';

  @override
  String get appearanceSettingsCodeFontDescription =>
      '代码使用的字体：编辑器、终端、对话和预览中的代码。按顺序输入字体名，用逗号分隔，或从预设中选择。';

  @override
  String get appearanceSettingsCodeFontDefault => '默认';

  @override
  String get appearanceSettingsCodeFontField => '字体名';

  @override
  String appearanceSettingsCodeFontLabel(String font) {
    return '代码字体：$font';
  }

  @override
  String get appearanceSettingsCodeSize => '代码字号';

  @override
  String get appearanceSettingsCodeSizeDescription =>
      'Fast IDE 编辑器及侧边栏文件、变更视图中源码的字号，按 100% 界面大小算，界面缩放时随之等比放大缩小。对话中的代码跟随界面大小，终端使用终端字号。';

  @override
  String appearanceSettingsCodeSizeLabel(String size) {
    return '代码字号：$size';
  }

  @override
  String get appearanceSettingsLigatures => '字体连字';

  @override
  String get appearanceSettingsLigaturesDescription =>
      '字体有对应字形时，把 => 、!= 等组合画成一个字形。终端不使用连字。';

  @override
  String get appearanceSettingsWordWrap => '自动换行';

  @override
  String get appearanceSettingsWordWrapDescription =>
      '长行在编辑器宽度处折行，所有编辑器共用。编辑器右键菜单和命令面板（切换自动换行）也能切换。';

  @override
  String get appearanceSettingsCodeMinimap => '代码缩略图';

  @override
  String get appearanceSettingsCodeMinimapDescription =>
      '代码编辑器右侧显示整个文件的缩略图，所有编辑器共用；编辑器太窄时不显示。编辑器标签页右键菜单和命令面板（切换缩略图）也能切换。';

  @override
  String get appearanceSettingsUiScale => '界面大小';

  @override
  String get appearanceSettingsUiScaleDescription =>
      '缩放整个界面（文字、图标与间距）和其中的代码，以及终端字号为“跟随界面大小”时的终端文字。编辑器中的源码按代码字号等比缩放。';

  @override
  String appearanceSettingsUiScaleLabel(String percent) {
    return '界面大小：$percent%';
  }

  @override
  String get appearanceSettingsTerminalSize => '终端字号';

  @override
  String get appearanceSettingsTerminalSizeDescription =>
      '终端文字的字号。默认跟随界面大小，也可单独设定。';

  @override
  String get appearanceSettingsTerminalSizeFollow => '跟随界面大小';

  @override
  String get appearanceSettingsTerminalSizeCustom => '自定义';

  @override
  String get appearanceSettingsTerminalSizeValue => '自定义字号';

  @override
  String appearanceSettingsTerminalSizeLabel(String size) {
    return '终端字号：$size';
  }

  @override
  String get generalSettingsContextMenuFinder => '访达右键菜单';

  @override
  String get generalSettingsContextMenuExplorer => '文件资源管理器右键菜单';

  @override
  String get generalSettingsContextMenuDescription =>
      '在文件、文件夹及文件夹空白处的右键菜单中加入“用 BaoCode 打开”（新对话）和“用 Fast Ide 打开”（新 IDE 窗口）。';

  @override
  String get generalSettingsContextMenuMacNote =>
      '访达的扩展开关在系统设置的“扩展”中，也可以在那里开启或关闭 BaoCode 扩展。';

  @override
  String get generalSettingsContextMenuOn => '已开启';

  @override
  String get generalSettingsContextMenuOff => '未开启';

  @override
  String get generalSettingsContextMenuUnsupported => '此版本的应用未包含访达扩展。';

  @override
  String get generalSettingsContextMenuTurnOn => '开启';

  @override
  String get generalSettingsContextMenuTurnOff => '关闭';

  @override
  String get generalSettingsContextMenuSystemSettings => '系统设置…';

  @override
  String generalSettingsContextMenuFailed(String error) {
    return '无法更改右键菜单：$error';
  }

  @override
  String contextMenuOpenWith(String name) {
    return '用 $name 打开';
  }

  @override
  String get cmdOpenRemoteFolder => '打开远程项目...';

  @override
  String get cmdOpenRemoteFile => '打开远程文件...';

  @override
  String get remoteHostPlaceholder => '选择主机、新增一个，或直接输入 user@host[:port]';

  @override
  String remoteConnectTo(String host) {
    return '连接到 $host';
  }

  @override
  String get remoteNoHosts => '还没有主机：新增一个，或直接输入 user@host';

  @override
  String get remoteInvalidHost => '不是有效的主机：不能含空格，也不能以 \'-\' 开头';

  @override
  String remoteConnecting(String host) {
    return '正在连接 $host...';
  }

  @override
  String remoteConnectFailed(String host) {
    return '无法连接到 $host';
  }

  @override
  String remoteConnectionLost(String host) {
    return '与 $host 的连接已断开，正在自动重试。发出的消息会等连上后再处理';
  }

  @override
  String get remoteRetry => '重试';

  @override
  String remoteSignInTitle(String host) {
    return '登录 $host';
  }

  @override
  String get remoteSignInRefused => '不正确，请重试。';

  @override
  String get remoteSignInRemember => '在本机记住（保存在系统钥匙串中）';

  @override
  String get remoteSignInConnect => '连接';

  @override
  String get remoteParentFolder => '上级文件夹';

  @override
  String remoteListFailed(String path) {
    return '无法列出 $path';
  }

  @override
  String remoteReadingFolder(String path) {
    return '正在读取 $path…';
  }

  @override
  String get remoteFileHostPlaceholder => '选择主机，浏览它的文件';

  @override
  String get remoteRecentFiles => '最近的远程文件';

  @override
  String remoteOpenFileOn(String host) {
    return '在 $host 上打开文件...';
  }

  @override
  String remoteStatusActions(String host) {
    return '点击查看主机和 $host 的操作';
  }

  @override
  String remoteStatus(String kind, String host) {
    return '$kind: $host';
  }

  @override
  String remoteStatusConnecting(String kind, String host) {
    return '$kind: $host（正在连接...）';
  }

  @override
  String remoteStatusReconnecting(String kind, String host) {
    return '$kind: $host（正在重连...）';
  }

  @override
  String remoteStatusFailed(String kind, String host) {
    return '$kind: $host（已断开）';
  }

  @override
  String remoteStatusDown(String kind, String host) {
    return '$kind: $host（已断开，正在重试...）';
  }

  @override
  String remoteStatusInstalling(String kind, String host, int percent) {
    return '$kind: $host（正在安装 Claude Code $percent%）';
  }

  @override
  String remoteStatusInstallingUnsized(String kind, String host) {
    return '$kind: $host（正在安装 Claude Code...）';
  }

  @override
  String remoteInstallingClaude(String host) {
    return '正在 $host 上安装 Claude Code…';
  }

  @override
  String remoteInstallingClaudeProgress(String host, int percent) {
    return '正在 $host 上安装 Claude Code… $percent%';
  }

  @override
  String localDownloadingClaude(int percent) {
    return '正在下载 Claude Code… $percent%';
  }

  @override
  String remoteUploadingClaude(String host, int percent) {
    return '正在把 Claude Code 传到 $host… $percent%';
  }

  @override
  String remoteStatusTooltip(String kind, String host) {
    return '已通过 $kind 连接到 $host';
  }

  @override
  String remoteStatusSystem(String platform) {
    return '系统：$platform';
  }

  @override
  String remoteStatusTooltipLost(String host) {
    return '与 $host 的连接已断开：点击立即重连';
  }

  @override
  String remoteStatusTooltipResuming(String host) {
    return '与 $host 的连接已断开，正在重连；远端的终端和 Claude Code 仍在运行。点击立即重连';
  }

  @override
  String get remoteReconnect => '重新连接';

  @override
  String remoteProjectTooltip(String kind, String host) {
    return '位于 $host（通过 $kind）';
  }

  @override
  String quitConfirmRemote(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '远程主机上的 $count 个会话和终端也会结束。',
    );
    return '$_temp0';
  }

  @override
  String get updateButton => '更新';

  @override
  String get tipsSetupTitle => '设置 BaoCode';

  @override
  String tipsSetupCount(int done, int total) {
    return '$done/$total';
  }

  @override
  String tipsSetupEntry(int done, int total) {
    return '设置 $done/$total';
  }

  @override
  String get tipsHide => '收起';

  @override
  String get tipsTurnOn => '开启';

  @override
  String get tipsDismiss => '关闭';

  @override
  String get tipsDone => '已完成';

  @override
  String get tipsDontShowAgain => '不再提示';

  @override
  String tipsFailed(String title, String error) {
    return '无法开启$title：$error';
  }

  @override
  String tipsUpdated(String version, String features) {
    return 'BaoCode 已更新到 $version。新功能：$features。';
  }

  @override
  String get tipsListSeparator => '、';

  @override
  String get tipsSettingsTitle => '推荐功能';

  @override
  String get tipsSettingsDescription =>
      '尚未开启的功能。「显示设置向导」可重新打开设置清单；在 settings.json 中设置 \"workbench.tips.enabled\": false 可关闭所有推荐。';

  @override
  String get tipContextMenuBody => '在右键菜单中直接用 BaoCode 打开文件和文件夹。';

  @override
  String tipShellCommandTitle(String name) {
    return '$name 命令';
  }

  @override
  String tipShellCommandBody(String name) {
    return '在终端里用 $name <路径> 在 BaoCode 中打开文件夹。';
  }

  @override
  String get tipImportKeybindingsTitle => '导入快捷键';

  @override
  String get tipImportKeybindingsBody => '从 VS Code 或 Cursor 导入你的快捷键。';

  @override
  String get tipColorThemeBody => '选择对话、IDE 和终端使用的配色。';

  @override
  String get cmdShowSetupGuide => '显示设置向导';

  @override
  String get cmdStarOnGitHub => '在 GitHub 上为 BaoCode 点 Star';

  @override
  String get starPromptMessage => 'BaoCode 用得还顺手吗？';

  @override
  String get starPromptDetail =>
      'BaoCode 免费开源。如果它对你有帮助，欢迎在 GitHub 上点个 Star，让更多人发现它。';

  @override
  String get starPromptStar => '去 GitHub 点 Star';

  @override
  String get starPromptLater => '以后再说';

  @override
  String get cmdResetFeatureTips => '重置功能推荐';

  @override
  String get newChatWorkspaceGroup => '工作区';

  @override
  String newChatWorkspaceDetail(int count, String names) {
    return '$count 个文件夹 · $names';
  }

  @override
  String newChatHostProjects(int count) {
    return '$count 个项目';
  }

  @override
  String get newChatPickRemoteFolder => '选择目录…';

  @override
  String get newChatPickRemoteFolderDetail => '打开这台主机上的文件夹';

  @override
  String get newChatCreateWorkspace => '创建工作区…';

  @override
  String get newChatCreateWorkspaceDetail => '在多个文件夹中工作';

  @override
  String newChatAddFolderTo(String name) {
    return '将文件夹添加到 $name…';
  }

  @override
  String get newChatAddFolderToDetail => '智能体也能在那里工作';

  @override
  String newChatProjectAddedFolders(String path, int count) {
    return '$path · 另有 $count 个文件夹';
  }

  @override
  String get workspaceCreateTitle => '创建工作区';

  @override
  String get workspaceEditTitle => '编辑工作区';

  @override
  String get workspaceName => '名称';

  @override
  String get workspaceNameHint => '我的工作区';

  @override
  String get workspaceFolders => '文件夹';

  @override
  String get workspaceFoldersDescription => '在此工作区中对话时，智能体可以读写这些文件夹中的文件。';

  @override
  String workspaceFoldersEmpty(String app) {
    return '还没有文件夹。从已有项目或$app添加。';
  }

  @override
  String get workspaceNoFolders => '请至少添加一个文件夹。';

  @override
  String get workspaceAddProject => '从已有项目添加';

  @override
  String workspaceAddFolder(String app) {
    return '从$app添加…';
  }

  @override
  String get workspaceNoProjects => '没有可添加的项目';

  @override
  String workspaceRemoveFolder(String name) {
    return '移除 $name';
  }

  @override
  String get workspaceCreate => '创建';

  @override
  String workspaceHover(String folders) {
    return '工作区：$folders';
  }

  @override
  String get sidebarEditWorkspace => '编辑工作区…';

  @override
  String get sidebarDeleteWorkspace => '删除工作区';

  @override
  String get sidebarEditProject => '编辑项目…';

  @override
  String get sidebarAddFolder => '添加文件夹…';

  @override
  String get projectEditTitle => '编辑项目';

  @override
  String get projectLocation => '项目地址';

  @override
  String get projectLocationDescription =>
      '文件夹搬走或改名后，把地址改成新位置，这个项目的对话会一起迁移过去。不会移动文件夹本身。';

  @override
  String get projectFoldersDescription =>
      '智能体在这个项目中工作时，也可以读写添加进来的文件夹。已开始的对话在下次启动时生效。';

  @override
  String projectChooseFolder(String app) {
    return '在$app中选择…';
  }

  @override
  String get projectFolderNotFound => '这个地址没有文件夹。';

  @override
  String get projectRelocateBusy => '这个项目还有对话在运行，或在单独的窗口中打开，结束后再改地址。';

  @override
  String get projectRelocateFailed => '没能迁移这个项目的对话。';

  @override
  String get projectRelocating => '正在迁移对话…';

  @override
  String ideWorkspaceTitle(String name) {
    return '$name（工作区）';
  }

  @override
  String get ideAddFolderToWorkspace => '将文件夹添加到工作区…';

  @override
  String get ideRemoveFolderFromWorkspace => '从工作区中移除文件夹';

  @override
  String get ideEmptyWorkspace => '此工作区中还没有文件夹。';

  @override
  String get scmRepositories => '存储库';

  @override
  String get cmdCreateWorkspace => '创建工作区...';

  @override
  String get settingsSectionNetwork => '网络';

  @override
  String get settingsNetworkKeywords => '代理 网络 proxy clash vpn 梯子';

  @override
  String get networkSettingsTitle => '网络';

  @override
  String get networkSettingsDescription => 'BaoCode 及其启动的 Claude Code 如何访问网络。';

  @override
  String get networkProxy => '代理';

  @override
  String get networkProxyDescription =>
      'BaoCode 和 Claude Code 使用的代理（http.proxyMode）。跟随系统代理：使用系统设置里的代理，例如 Clash 开启的系统代理。更改对新会话生效，正在运行的会话需重新开始。';

  @override
  String networkProxyLabel(String name) {
    return '代理：$name';
  }

  @override
  String get networkProxySystem => '跟随系统代理';

  @override
  String get networkProxyManual => '手动设置';

  @override
  String get networkProxyOff => '不使用代理';

  @override
  String get networkProxyUrl => '代理地址';

  @override
  String get networkProxyUrlDescription =>
      'HTTP 代理，例如 Clash 的端口：http://127.0.0.1:7890（http.proxy）。不支持 SOCKS。';

  @override
  String networkProxyUrlInvalid(String url) {
    return '不是 HTTP 代理地址：$url。请填写类似 http://127.0.0.1:7890 的地址。';
  }

  @override
  String get networkProxyStatus => '当前使用';

  @override
  String get networkProxyStatusChecking => '正在检测…';

  @override
  String networkProxyStatusSystem(String server) {
    return '系统代理 $server';
  }

  @override
  String networkProxyStatusEnvironment(String server) {
    return '$server，来自环境变量（HTTPS_PROXY）：系统没有设置代理';
  }

  @override
  String networkProxyStatusManual(String server) {
    return '$server';
  }

  @override
  String get networkProxyStatusManualMissing => '请填写代理地址。';

  @override
  String get networkProxyStatusNone => '直连：系统没有设置代理。';

  @override
  String get networkProxyStatusOff => '直连。';

  @override
  String get networkProxyStatusAutoConfig =>
      '直连：系统使用自动代理配置（PAC），BaoCode 暂不支持。请在 Clash 中开启系统代理，或手动填写代理地址。';

  @override
  String get networkProxyRefresh => '重新检测';

  @override
  String get networkTest => '连通性测试';

  @override
  String get networkTestDescription =>
      '通过当前使用的代理访问这些网站，看能否连上、速度如何（新建连接到开始收到响应的用时）。';

  @override
  String get networkTesting => '测试中…';

  @override
  String get networkTestRun => '开始测试';

  @override
  String get networkTestRunAgain => '重新测试';

  @override
  String get networkTestIdle => '未测试';

  @override
  String networkTestMs(int ms) {
    return '$ms ms';
  }

  @override
  String get networkTestUnreachable => '无法访问';

  @override
  String networkTestSummary(int reached, int total) {
    return '$total 个网站中 $reached 个可以访问。';
  }

  @override
  String get networkFailureTimeout => '超时';

  @override
  String get networkFailureRefused => '连接被拒绝';

  @override
  String get networkFailureReset => '连接被重置';

  @override
  String get networkFailureDns => '域名解析失败';

  @override
  String get networkFailureTls => 'TLS 握手失败';

  @override
  String get networkFailureProxyAuth => '代理需要认证';

  @override
  String get networkFailureOther => '连接失败';

  @override
  String get networkTestHintRefused => '代理地址上没有程序响应：请确认 Clash（或其他代理）正在运行。';

  @override
  String get networkTestHintOffline => '所有网站都无法访问：请检查本机网络和代理。';

  @override
  String get networkTestHintBlocked =>
      '只有百度能访问：其他网站没有经过代理。请检查上面的代理设置，或 Clash 的模式和规则。';

  @override
  String get extsCapabilityFull => '完全支持';

  @override
  String get extsCapabilityFullDetail => '它的颜色主题或文件图标主题都能使用。';

  @override
  String get extsCapabilityPartial => '部分支持';

  @override
  String get extsCapabilityPartialDetail => '主题可以使用；其余部分在 BaoCode 中不起作用。';

  @override
  String extsEngineIncompatible(String current, String requested) {
    return '需要 VS Code $requested，当前为 $current。';
  }

  @override
  String get extsEngineMissing => '它没有说明需要哪个版本的 VS Code。';

  @override
  String extsEngineInvalid(String requested) {
    return '无效的引擎“$requested”。';
  }

  @override
  String extsEngineCompatible(String engine) {
    return '需要 VS Code $engine。';
  }

  @override
  String get extsTitleUpdates => '更新';

  @override
  String get extsTitleOpenVsx => 'Open VSX';

  @override
  String get extsUpdates => '更新';

  @override
  String get extsCheckForUpdates => '检查更新';

  @override
  String get extsMoreActions => '更多操作...';

  @override
  String get extsInstallFromVsix => '从 VSIX 安装...';

  @override
  String get extsSearchPlaceholder => '搜索 Open VSX 扩展';

  @override
  String extsSearchFailed(String error) {
    return '无法搜索 Open VSX：$error';
  }

  @override
  String get extsLoadMore => '加载更多';

  @override
  String extsUpdateTo(String version) {
    return '更新到 $version';
  }

  @override
  String get extsUpdating => '正在更新...';

  @override
  String get extsEnable => '启用';

  @override
  String get extsDisable => '禁用';

  @override
  String get extsDisabled => '已禁用';

  @override
  String get extsSwitchToPreRelease => '切换到预发布版本';

  @override
  String get extsSwitchToRelease => '切换到正式版本';

  @override
  String get extsInstallPreRelease => '安装预发布版本';

  @override
  String extsInstallVersion(String version) {
    return '安装 $version';
  }

  @override
  String get extsPreRelease => '预发布';

  @override
  String get extsVerifiedPublisher => '已验证的发布者';

  @override
  String extsDownloads(String count) {
    return '$count 次下载';
  }

  @override
  String extsLoadFailed(String error) {
    return '无法加载：$error';
  }

  @override
  String get extsVersion => '版本';

  @override
  String get extsPreReleaseToggle => '预发布';

  @override
  String get extsLatestVersion => '最新';

  @override
  String get extsTabDetails => '详情';

  @override
  String get extsTabFeatures => '功能';

  @override
  String get extsTabChangelog => '更新日志';

  @override
  String get extsNoReadme => '此扩展没有 README。';

  @override
  String get extsNoChangelog => '此扩展没有更新日志。';

  @override
  String get extsContributions => '贡献点';

  @override
  String get extsNoContributions => '此扩展没有任何贡献点。';

  @override
  String get extsActivationEvents => '激活事件';

  @override
  String get extsApiProposals => 'API 提案';

  @override
  String get extsCompatibility => '兼容性';

  @override
  String get extsInformation => '信息';

  @override
  String get extsInfoIdentifier => '标识符';

  @override
  String get extsInfoVersion => '版本';

  @override
  String get extsInfoLatest => '最新';

  @override
  String get extsInfoLastUpdated => '最后更新';

  @override
  String get extsInfoEngine => 'VS Code';

  @override
  String get extsInfoPlatform => '平台';

  @override
  String get extsInfoLicense => '许可证';

  @override
  String get extsInfoRepository => '仓库';

  @override
  String get extsInfoCategories => '分类';

  @override
  String get extsInfoLocation => '位置';

  @override
  String get extsVsixTitle => '安装扩展 VSIX';

  @override
  String extsVsixInvalid(String name, String error) {
    return '$name 不是有效的 VSIX：$error';
  }

  @override
  String extsVsixPlatformMismatch(String platform, String current) {
    return '它是为 $platform 构建的，不适用于 $current。';
  }

  @override
  String extsVsixReplaces(String version) {
    return '它将替换版本 $version。';
  }

  @override
  String extsPlatformCompatible(String platform) {
    return '平台：$platform';
  }

  @override
  String get extsPlatformUniversal => '通用';

  @override
  String extsPageTitle(String name) {
    return '扩展: $name';
  }

  @override
  String get themeSelectIconThemePlaceholder => '选择文件图标主题（按上下箭头键预览）';

  @override
  String get themeIconThemeBuiltIn => '内置';

  @override
  String get extsCapabilityUnsupported => '不支持';

  @override
  String get extsCapabilityUnsupportedDetail =>
      '它没有颜色主题或文件图标主题：BaoCode 只使用扩展中的主题。';

  @override
  String get extsFindingCode => '它的代码不会运行。';

  @override
  String extsFindingContribution(String name) {
    return '未使用：$name';
  }

  @override
  String get extsPopularThemes => '热门主题';

  @override
  String get extsTabThemes => '主题';

  @override
  String get extsTabLanguageServers => '语言服务器';

  @override
  String get sidebarAllHosts => '全部';

  @override
  String get sidebarThisMachine => '本机';

  @override
  String get sidebarSwitchHost => '在本机和 SSH 主机之间切换';

  @override
  String get sidebarAddSshHost => '添加 SSH 主机...';

  @override
  String sidebarOpenFolderOn(String host) {
    return '在 $host 上打开文件夹...';
  }

  @override
  String sidebarNoProjectsOn(String host) {
    return '$host 上还没有项目。';
  }

  @override
  String get sidebarHostConnected => '已连接';

  @override
  String get sidebarHostConnecting => '正在连接...';

  @override
  String get sidebarHostDisconnected => '已断开';

  @override
  String get sidebarHostDown => '已断开，正在重试...';

  @override
  String get sidebarHostIdle => '未连接';

  @override
  String get sidebarDisconnectHost => '断开连接';

  @override
  String get sidebarRemoveHost => '移除主机';

  @override
  String sidebarRemoveHostTitle(String host) {
    return '移除 $host？';
  }

  @override
  String get sidebarRemoveHostMessage => '它的项目会从侧栏移走。对话不会删除，重新添加这台主机后会回来。';

  @override
  String get sidebarRemove => '移除';

  @override
  String sidebarElsewhereNeedsYou(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '其他环境有 $count 个对话需要处理',
    );
    return '$_temp0';
  }

  @override
  String get sidebarRenameHost => '重命名主机';

  @override
  String get sidebarEditHost => '编辑连接…';

  @override
  String get explorerNoPermission => '没有权限读取此文件夹';

  @override
  String fileErrorAccessDenied(String path) {
    return '没有权限访问: $path';
  }

  @override
  String get remoteAddedHosts => '已添加';

  @override
  String explorerUndoCreateChanged(String name) {
    return '$name 创建后已被修改，仍要撤销（删除它）吗？';
  }

  @override
  String get settingsSectionMobile => '手机';

  @override
  String get settingsMobileKeywords => '手机 移动端 配对 扫码 二维码 远程 局域网 iphone android';

  @override
  String get mobileSettingsDescription =>
      '在手机上的 BaoCode 里查看并操作这台电脑的智能体：同一网络里直接连；跨网时自动打洞直连；都不行时经 BaoCode 中继。两端之间的内容端到端加密，中继也看不到。';

  @override
  String get mobileAllow => '允许手机连接';

  @override
  String get mobileAllowDescription => '与这台电脑配对过的手机，无论在哪里都可以连接它。';

  @override
  String get mobileStatus => '状态';

  @override
  String get mobileStatusOff => '已关闭';

  @override
  String get mobileStatusStarting => '正在启动…';

  @override
  String mobileStatusFailed(String error) {
    return '无法启动：$error';
  }

  @override
  String get mobileRelay => '中继';

  @override
  String get mobileRelayDescription =>
      '手机无法直连这台电脑时经中继连接，中继只转发两端加密后的内容。手机上不用设置：配对时、以及之后每次连接时，它会从这里得知。';

  @override
  String get mobilePair => '配对手机';

  @override
  String get mobilePairDescription =>
      '在手机 BaoCode 上扫码（我的 → 已配对的电脑 → 配对新电脑），或在那里的「附近的电脑」中选择这台电脑。';

  @override
  String get mobilePairShow => '显示二维码';

  @override
  String get mobilePairCancel => '取消';

  @override
  String get mobilePairNewCode => '换一个';

  @override
  String get mobilePairCopyLink => '复制链接';

  @override
  String get mobilePairQrHint => '点按复制链接，在手机上粘贴';

  @override
  String get mobileGetApp => '下载手机版';

  @override
  String get mobileGetAppDescription => '用手机相机扫码下载，和官网下载页上的一样。';

  @override
  String get mobileGetAndroidDetail => '安装包，之后在应用内自动更新';

  @override
  String get mobileGetIos => 'iPhone 和 iPad';

  @override
  String get mobileGetIosDetail => 'TestFlight 测试版';

  @override
  String mobileGetOpen(String url) {
    return '点击在浏览器中打开 $url';
  }

  @override
  String get mobilePairCopied => '已复制';

  @override
  String mobilePairExpires(int minutes) {
    return '$minutes 分钟内有效，仅可使用一次。无法扫码的手机也可以粘贴链接。';
  }

  @override
  String get mobilePairExpired => '二维码已过期。';

  @override
  String mobilePairVerifyTitle(String name) {
    return '与 $name 核对';
  }

  @override
  String get mobilePairVerifyBody => '确认手机上显示的安全码与此相同，然后在手机上确认。';

  @override
  String get mobilePairMismatch => '安全码不一致';

  @override
  String mobilePaired(String name) {
    return '已与 $name 配对。';
  }

  @override
  String get mobilePhones => '已配对的手机';

  @override
  String get mobilePhonesNone => '还没有配对的手机。';

  @override
  String get mobilePhoneConnected => '已连接';

  @override
  String mobilePhoneLastSeen(String time) {
    return '上次连接于 $time';
  }

  @override
  String get mobilePhoneRemove => '移除';

  @override
  String get mobileThisComputerKey => '这台电脑的密钥';

  @override
  String get mobileThisComputerKeyDescription => '手机上也会显示它：两边一致，就说明中间没有人截取。';

  @override
  String get mobileDiscoverable => '局域网发现';

  @override
  String get mobileDiscoverableDescription =>
      '已配对的手机在局域网里自动找到这台电脑，地址变了也能连上；配对时，新手机还能在「附近的电脑」里看到它。';

  @override
  String get mobilePairNearbyHint => '同一网络里的手机也可以在「附近的电脑」中选择这台电脑。';

  @override
  String mobilePairRequestTitle(String name) {
    return '$name 请求配对';
  }

  @override
  String get mobilePairRequestBody => '它是在「附近的电脑」里找到这台电脑的。手机上显示的安全码一致才允许。';

  @override
  String get mobilePairAllow => '允许';

  @override
  String mobileStatusOnline(String relay) {
    return '已开启，可经 $relay 连接';
  }

  @override
  String get mobileStatusNoRelay => '已开启；还没连上中继，暂时只有同一网络里的手机能连';

  @override
  String mobileStatusDenied(String reason) {
    return '已开启，但中继拒绝了这台电脑：$reason';
  }

  @override
  String get mobileRelayInvalid => '不是中继地址，应形如 https://relay.example.com';

  @override
  String get mobileRelayCustom => '自定义';

  @override
  String get mobileRelayCustomAddress => '自定义地址';

  @override
  String get mobileRelayCustomDescription => '你自己部署的中继（baocode-relay）的地址。';

  @override
  String get mobileRelayInUse => '正在使用';

  @override
  String get mobileRelayMoveUp => '上移';

  @override
  String get mobileRelayMoveDown => '下移';

  @override
  String get mobileRelayRemove => '移除';

  @override
  String get mobileRelayAdd => '添加中继';

  @override
  String get mobileRelayAddPick => '选择…';

  @override
  String get mobileRelayMode => '方式';

  @override
  String get mobileRelayModeAuto => '自动';

  @override
  String get mobileRelayModeAutoDescription => '使用 BaoCode 的中继，自动选最近的一台。';

  @override
  String get mobileRelayModePinned => '按顺序';

  @override
  String get mobileRelayModePinnedDescription =>
      '用你列出的中继，从上往下：一台连不上时换下一台，前面的恢复后再换回去。可以是 BaoCode 的，也可以是自定义地址。';

  @override
  String get mobileRelayModeDirect => '仅直连';

  @override
  String get mobileRelayModeDirectDescription =>
      '不经过任何中继：手机直接连到这台电脑。电脑要有公网 IP，或者让下面的端口能从外面访问。';

  @override
  String get mobileDirectPort => '直连端口';

  @override
  String get mobileDirectPortDescription =>
      '手机连接的 UDP 端口。路由器后面的话，把这个 UDP 端口转发给这台电脑，并在防火墙和云安全组里放行。';

  @override
  String get mobileDirectPortInvalid => '端口要在 1024–65535 之间。';

  @override
  String get mobileDirectAddress => '直连地址';

  @override
  String get mobileDirectAddressDescription => '配对二维码和之后的每次连接都会带上它。';

  @override
  String get mobileDirectAddressNone => '还没有公网地址：电脑上线后再看；在路由器后面的话，需要把端口转发过来。';

  @override
  String get mobilePortmap => '自动端口映射';

  @override
  String get mobilePortmapDescription =>
      '通过 UPnP、NAT-PMP 或 PCP 向路由器自动申请端口映射。已在路由器上手动配置静态端口转发时可以关闭。';

  @override
  String get mobilePublicAddress => '公网地址 / DDNS';

  @override
  String get mobilePublicAddressDescription =>
      '可选，填写公网 IP 或动态域名（如 home.example.com 或 203.0.113.7:47100）。省略端口时默认使用直连端口。';

  @override
  String get mobilePublicAddressInvalid =>
      '请填写合法的 IPv4、[IPv6] 或域名，端口可选（1–65535）。';

  @override
  String get mobileStatusDirect => '已开启 · 仅直连';

  @override
  String get mobilePathLan => '局域网直连';

  @override
  String get mobilePathDirect => '直连';

  @override
  String get mobilePathRelay => '经中继';

  @override
  String mobilePathRtt(int ms) {
    return '$ms 毫秒';
  }

  @override
  String get mobileLegacyPhone => '需要重新配对：连接方式升级前配对的';

  @override
  String get mobileLegacyRepair => '重新配对';

  @override
  String get settingsSectionStash => 'Stash';

  @override
  String get settingsSectionBuiltinCore => '内置内核';

  @override
  String get settingsBuiltinCoreKeywords => '内置内核 系统提示词 提示词 指令 prompt';

  @override
  String get builtinCoreSettingsTitle => '内置内核';

  @override
  String get builtinCoreSettingsDescription =>
      '自定义 BaoCode 内置内核使用的系统提示词。修改仅对新对话生效，Bot 对话仍使用各自的提示词。';

  @override
  String get builtinCoreSystemPromptGroup => '系统提示词';

  @override
  String get builtinCoreSystemPromptMode => '模式';

  @override
  String builtinCoreSystemPromptModeLabel(String mode) {
    return '系统提示词：$mode';
  }

  @override
  String get builtinCoreModeDefault => '默认';

  @override
  String get builtinCoreModeAppend => '追加到默认';

  @override
  String get builtinCoreModeReplace => '替换默认';

  @override
  String get builtinCoreModeDefaultDetail => '使用 BaoCode 默认的核心指令。';

  @override
  String get builtinCoreModeAppendDetail => '保留默认核心指令，在末尾追加自定义内容。';

  @override
  String get builtinCoreModeReplaceDetail =>
      '替换默认核心指令，仍保留自动记忆、输出风格、CLAUDE.md 和格式约定。';

  @override
  String get builtinCoreAppendLabel => '追加指令';

  @override
  String get builtinCoreAppendPlaceholder => '填写要追加到默认系统提示词末尾的指令…';

  @override
  String get builtinCoreReplaceLabel => '自定义核心指令';

  @override
  String get builtinCoreReplacePlaceholder => '填写用于替换默认核心指令的系统提示词…';

  @override
  String get builtinCoreLoadDefault => '载入默认原文';

  @override
  String get builtinCoreResetDefault => '恢复默认';

  @override
  String get builtinCoreDefaultPromptTitle => '默认系统提示词';

  @override
  String get builtinCoreDefaultPromptDescription => '未替换时内置内核使用的默认核心指令，可供参考。';

  @override
  String get builtinCoreCopyDefault => '复制';

  @override
  String get builtinCoreCopiedDefault => '已复制';

  @override
  String get settingsSectionCustomize => '自定义';

  @override
  String get settingsCustomizeKeywords => '技能 子智能体 规则 命令 记忆 钩子 插件 mcp';

  @override
  String get stashTitle => 'Stash';

  @override
  String get stashHeading => 'Stash';

  @override
  String get stashNew => '新便签';

  @override
  String get stashLinkOpen => '打开链接';

  @override
  String get stashLinkEdit => '编辑链接';

  @override
  String get stashLinkCopy => '复制链接地址';

  @override
  String get stashLinkRemove => '移除链接';

  @override
  String get stashFormatMenu => '格式';

  @override
  String get stashDraft => '草稿';

  @override
  String get stashCodeChip => '代码';

  @override
  String get stashTableChip => '表格';

  @override
  String stashLines(int count) {
    return '$count 行';
  }

  @override
  String get stashNewButton => '新建';

  @override
  String get stashNewTooltip => '新建便签';

  @override
  String get stashPlaceholder => '随手记下…';

  @override
  String get stashHintNew => '新建';

  @override
  String get stashProjectTooltip => '关联的项目';

  @override
  String get stashNoProject => '无项目';

  @override
  String get stashFormatBold => '粗体';

  @override
  String get stashFormatItalic => '斜体';

  @override
  String get stashFormatStrike => '删除线';

  @override
  String get stashFormatUnderline => '下划线';

  @override
  String get stashFormatCode => '代码';

  @override
  String get stashFormatLink => '链接';

  @override
  String get stashFormatColor => '文字颜色与背景色';

  @override
  String get stashFormatHeading1 => '一级标题';

  @override
  String get stashFormatHeading2 => '二级标题';

  @override
  String get stashFormatHeading3 => '三级标题';

  @override
  String get stashFormatBullets => '无序列表';

  @override
  String get stashFormatNumbers => '有序列表';

  @override
  String get stashFormatTasks => '任务列表';

  @override
  String get stashFormatQuote => '引用';

  @override
  String get stashFormatCodeBlock => '代码块';

  @override
  String get markdownTableInsertRowAbove => '在上方插入行';

  @override
  String get markdownTableInsertRowBelow => '在下方插入行';

  @override
  String get markdownTableDeleteRow => '删除行';

  @override
  String get markdownTableInsertColumnLeft => '在左侧插入列';

  @override
  String get markdownTableInsertColumnRight => '在右侧插入列';

  @override
  String get markdownTableDeleteColumn => '删除列';

  @override
  String get markdownTableAlignLeft => '左对齐';

  @override
  String get markdownTableAlignCenter => '居中对齐';

  @override
  String get markdownTableAlignRight => '右对齐';

  @override
  String get markdownTableDuplicateRow => '复制行';

  @override
  String get markdownTableMoveRowUp => '上移行';

  @override
  String get markdownTableMoveRowDown => '下移行';

  @override
  String get markdownTableClearRow => '清空行';

  @override
  String get markdownTableDuplicateColumn => '复制列';

  @override
  String get markdownTableMoveColumnLeft => '左移列';

  @override
  String get markdownTableMoveColumnRight => '右移列';

  @override
  String get markdownTableClearColumn => '清空列';

  @override
  String get markdownTableDeleteTable => '删除表格';

  @override
  String get stashFormatClear => '清除格式';

  @override
  String get stashPolish => '润色';

  @override
  String get stashPolishing => '润色中…';

  @override
  String get stashCancelPolish => '停止润色';

  @override
  String get stashPolishHint => '让 AI 把选中的文字理顺，保持你的原意，不加结构';

  @override
  String get composerPolish => '提示词增强';

  @override
  String get composerPolishing => '增强中…';

  @override
  String get composerCancelPolish => '停止增强';

  @override
  String get composerPolishHint =>
      '提示词增强：用辅助模型把消息改写成更清楚、更具体的提示词，没说清的地方由它补全；图片、文件、代码和链接原样不动，可撤销';

  @override
  String composerPolishFailed(String error) {
    return '提示词增强失败：$error';
  }

  @override
  String get generalSettingsComposerSendShortcut => '发送消息';

  @override
  String get generalSettingsComposerSendShortcutDescription =>
      '选择在聊天输入框中用于发送消息的按键。';

  @override
  String get generalSettingsComposerSendEnter => 'Enter';

  @override
  String get generalSettingsComposerSendCtrlEnter => 'Ctrl+Enter';

  @override
  String get generalSettingsComposerSendCmdEnter => '⌘Enter';

  @override
  String get generalSettingsComposerPolish => '提示词增强按钮';

  @override
  String get generalSettingsComposerPolishDescription =>
      '在输入框里显示提示词增强按钮，发送前用辅助模型把写的内容改写成更清楚、更具体的提示词';

  @override
  String get generalSettingsLiveTurnStats => '运行时实时显示详细速率和时间';

  @override
  String get generalSettingsLiveTurnStatsDescription =>
      '运行中在回复下方实时显示本轮耗时、输出速度和已输出的 token。一轮结束后的统计始终显示';

  @override
  String usageLimitScheduled(String time) {
    return '已达到用量上限，将在 $time 重置后自动继续';
  }

  @override
  String usageLimitTomorrow(String time) {
    return '明天 $time';
  }

  @override
  String get resumeAfterResetPrompt => '用量已重置，请从中断的地方继续。';

  @override
  String get resumeAfterLimitToggle => '限额重置后自动继续';

  @override
  String stashPolishFailed(String error) {
    return '没能润色：$error';
  }

  @override
  String get stashLinkTitle => '链接';

  @override
  String get stashRemove => '移除';

  @override
  String get stashEdit => '编辑';

  @override
  String get stashFormulaTitle => '公式（TeX）';

  @override
  String get stashTableTitle => '表格（Markdown）';

  @override
  String get stashCodeTitle => '代码块';

  @override
  String stashBigFileTitle(String name) {
    return '“$name”超过 200 MB';
  }

  @override
  String get stashBigFileDetail => '只链接到它所在的位置，还是仍然复制进便签？';

  @override
  String get stashBigFileLink => '只链接';

  @override
  String get stashBigFileCopy => '复制';

  @override
  String get stashSearchPlaceholder => '搜索便签（包括图片里的文字）';

  @override
  String get stashAiSearch => 'AI 搜索';

  @override
  String get stashAiSearchHint => '按意思而不只是字面去找。会调用模型，这个要花钱。';

  @override
  String stashAiResults(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'AI 找到 $count 条',
      zero: 'AI 没找到',
    );
    return '$_temp0';
  }

  @override
  String get stashAiClear => '清除';

  @override
  String stashAiSearchFailed(String error) {
    return 'AI 搜索失败：$error';
  }

  @override
  String get stashAiNoAnswer => '模型没有给出可用的回答。';

  @override
  String get aiModelAuxiliary => '跟随辅助模型';

  @override
  String get aiModelFirst => '先选一个模型，之后的 AI 操作都用它';

  @override
  String get aiModelNone => '尚未选择';

  @override
  String aiModelTooltip(String model) {
    return 'AI 操作使用的模型：$model';
  }

  @override
  String get stashFilterAnyTime => '任何时间';

  @override
  String get stashFilterAnyProject => '所有项目';

  @override
  String get stashFilterAnyStatus => '所有状态';

  @override
  String get stashFilterOpen => '未完成';

  @override
  String get stashGroupPinned => '置顶';

  @override
  String get stashGroupToday => '今天';

  @override
  String get stashGroupYesterday => '昨天';

  @override
  String get stashGroupWeek => '过去 7 天';

  @override
  String get stashGroupMonth => '过去 30 天';

  @override
  String get stashGroupEarlier => '更早';

  @override
  String get stashGroupDone => '已完成';

  @override
  String get stashStatus => '状态';

  @override
  String get stashStatusCollected => '收集';

  @override
  String get stashStatusRequirement => '已成需求';

  @override
  String get stashStatusImplementing => '实施中';

  @override
  String get stashStatusDone => '已完成';

  @override
  String stashEmpty(String hotkey) {
    return '还没有便签。\n在任何应用里按 $hotkey 随手记一条。';
  }

  @override
  String get stashEmptyNoHotkey => '还没有便签。\n点 + 新建一条；在设置里设个快捷键，就能在任何应用里随手记。';

  @override
  String get stashNoMatch => '没有匹配的便签。';

  @override
  String get stashPin => '置顶';

  @override
  String get stashUnpin => '取消置顶';

  @override
  String get stashOpenInPanel => '在浮动面板中打开';

  @override
  String get stashLinkProject => '关联项目';

  @override
  String get stashMerge => '合并';

  @override
  String stashMergeTitle(String stashes) {
    return '合并 $stashes？';
  }

  @override
  String stashMergeDetail(String target) {
    return '它们的内容会依次并入 $target，其余几条删除，编号会指向它。';
  }

  @override
  String stashMergeSuggestion(String stashes) {
    return '$stashes 看起来是同一件事。';
  }

  @override
  String get stashDismiss => '忽略';

  @override
  String get stashDelete => '删除';

  @override
  String stashDeleteOne(String stash) {
    return '删除 $stash？';
  }

  @override
  String stashDeleteMany(int count) {
    return '删除 $count 条便签？';
  }

  @override
  String get stashDeleteDetail => '它们的图片和文件也会一并删除，无法撤销。';

  @override
  String stashPicked(int count) {
    return '已选 $count 条';
  }

  @override
  String get stashMarkDone => '标为已完成';

  @override
  String get stashReopen => '恢复未完成';

  @override
  String get stashClearPicked => '取消选择';

  @override
  String get stashClose => '关闭 Stash';

  @override
  String get stashCloseDetail => '关闭';

  @override
  String get stashMore => '更多';

  @override
  String get stashExpand => '说清楚';

  @override
  String get stashExpandHint => 'AI 把原话说清楚：结合图片和附件补全意思，不加结构；直接替换原文，可以撤销';

  @override
  String get stashClarifying => '正在说清楚…';

  @override
  String get stashCancelClarify => '停止说清楚';

  @override
  String get stashClarifyFailedShort => '没说清楚';

  @override
  String get stashClarifyChanged => '说清楚期间便签被改动了，没有替换，可以再试一次。';

  @override
  String get stashRetry => '重试';

  @override
  String stashExpandFailed(String error) {
    return '没能说清楚：$error';
  }

  @override
  String get stashImplement => '在 BaoCode 中实施';

  @override
  String get stashImplementHow => '让 agent 怎样开发？';

  @override
  String get stashImplementHowDetail =>
      '在新的 git worktree 里（独立分支，不动你当前的工作区），还是直接在项目当前分支上。';

  @override
  String get stashImplementWorktree => '新建 worktree';

  @override
  String get stashImplementDirect => '直接开发';

  @override
  String stashImplementStarter(String stash) {
    return '请实现 $stash 中的需求。';
  }

  @override
  String get stashImplementInWorktree =>
      '先为这项工作新建一个 git worktree（新分支），在其中开发，完成后告诉我分支名。';

  @override
  String get stashImplementInPlace => '直接在当前项目、当前分支上开发。';

  @override
  String get stashImplementComplete => '全部完成后，在 Stash 里把它标为已完成。';

  @override
  String get stashThreads => '对话';

  @override
  String get stashThreadSource => '在这个对话里记下';

  @override
  String get stashThreadNoReply => '还没有回复';

  @override
  String get stashThreadGone => '已不在对话列表中';

  @override
  String get stashOpenThread => '打开';

  @override
  String stashProjectSuggestion(String project) {
    return 'AI 觉得这条和 $project 有关。';
  }

  @override
  String get stashLinkIt => '关联';

  @override
  String get stashSettingsDescription =>
      '在任何应用里随手记下的便签，浮动面板呼出，之后可以变成需求交给 agent。';

  @override
  String get stashSettingsHotkey => '快捷键';

  @override
  String stashSettingsHotkeyCurrent(String hotkey) {
    return '在任何应用里按 $hotkey 呼出面板。';
  }

  @override
  String get stashSettingsHotkeyNone => '没有快捷键：只能从 Stash 页打开面板。';

  @override
  String get stashSettingsHotkeyTaken => '这个快捷键被其他应用占用了，请换一个。';

  @override
  String get stashSettingsHotkeyHelp => '点击后按下新的组合键；Esc 取消，Delete 清除。';

  @override
  String get stashHotkeyPress => '按下组合键…';

  @override
  String get stashHotkeyRefused => '要带修饰键，配字母、数字或常用键';

  @override
  String get stashHotkeyNone => '未设置';

  @override
  String get stashHotkeyClear => '清除';

  @override
  String stashHotkeySuggested(String hotkey) {
    return '使用 $hotkey';
  }

  @override
  String get stashHotkeyGlobal => '呼出 Stash 快捷窗口';

  @override
  String get stashHotkeyGlobalHint => '全局快捷键，在任何应用里都能用。';

  @override
  String get stashHotkeyTooltip => '呼出快捷窗口的快捷键，点击更改';

  @override
  String get stashSettingsDirectory => '存放位置';

  @override
  String get stashSettingsDirectoryChange => '更改…';

  @override
  String get stashSettingsDirectoryReset => '恢复默认';

  @override
  String get stashSettingsDirectoryRestart => '重启 BaoCode 后生效。';

  @override
  String get stashAll => '所有';

  @override
  String get stashAllTooltip => '显示所有便签';

  @override
  String get stashHintSave => '保存';

  @override
  String get stashHintClose => '关闭';

  @override
  String get stashSaved => '已保存';

  @override
  String get stashFilter => '过滤';

  @override
  String get stashSort => '排序';

  @override
  String get stashSortManual => '自定义（拖动排序）';

  @override
  String get stashGroupingDefault => '默认';

  @override
  String get stashSortUpdated => '最近编辑';

  @override
  String get stashSortCreated => '最近创建';

  @override
  String get stashSortNumber => '编号';

  @override
  String get stashOpen => '打开';

  @override
  String stashCount(int count) {
    return '$count 条便签';
  }

  @override
  String get stashFormatMore => '更多';

  @override
  String get branchBarSwitch => '切换分支';

  @override
  String get branchBarSearch => '搜索分支';

  @override
  String get branchBarCreate => '新建分支…';

  @override
  String branchBarCreateFrom(String branch) {
    return '从“$branch”新建分支';
  }

  @override
  String branchBarCreateIn(String folder) {
    return '在“$folder”中新建分支';
  }

  @override
  String get branchBarCreateButton => '创建';

  @override
  String get branchBarDetached => '分离的 HEAD';

  @override
  String branchBarFailed(String branch) {
    return '无法切换到“$branch”';
  }

  @override
  String get branchBarNotRepository => '不是 Git 仓库';

  @override
  String get branchBarWorkspace => '各文件夹的分支';

  @override
  String get settingsSectionAccounts => 'Git 账号';

  @override
  String get settingsAccountsKeywords =>
      'GitHub GitLab 登录 令牌 token issue PR 合并请求';

  @override
  String get accountsDescription =>
      '登录 GitHub、GitLab 或 Gitee 后，Stash 中链接的 issue 和 PR 会显示最新状态，可以把 issue 导入为 Stash，并在你确认后回帖。';

  @override
  String get accountsSignedIn => '已登录';

  @override
  String get accountsAdd => '添加账号';

  @override
  String get accountsKeptLocally =>
      '令牌只保存在本机钥匙串里，只会发给对应的 GitHub、GitLab 或 Gitee。未经你确认，不会发布任何内容。';

  @override
  String get accountsGitHubHosts => 'github.com，或公司的 GitHub Enterprise';

  @override
  String get accountsGitLabHosts =>
      'gitlab.com，或自建的 GitLab（http:// 或 https://，可带端口）';

  @override
  String get accountsGiteeHosts => 'gitee.com，使用私人令牌登录';

  @override
  String get accountsGitCodeHosts => 'gitcode.com，使用个人访问令牌登录';

  @override
  String get accountsSignInBrowser => '在浏览器中登录';

  @override
  String get accountsSignInToken => '使用令牌…';

  @override
  String get accountsViaBrowser => '浏览器登录';

  @override
  String get accountsViaToken => '令牌登录';

  @override
  String get accountsSignOut => '退出登录';

  @override
  String accountsSignOutTitle(String login, String forge) {
    return '退出 $forge 账号 $login？';
  }

  @override
  String accountsSignOutDetail(String forge) {
    return '会删除本机保存的令牌。要彻底撤销 BaoCode 的访问权限，还需要到 $forge 的设置里撤销。';
  }

  @override
  String accountsRevoke(String forge) {
    return '退出并打开 $forge 设置';
  }

  @override
  String accountsTokenTitle(String forge) {
    return '用令牌登录 $forge';
  }

  @override
  String get accountsSignIn => '登录';

  @override
  String get accountsHost => '地址';

  @override
  String get accountsToken => '令牌';

  @override
  String get accountsTokenGitHubScopes =>
      '需要勾选 repo 和 read:user 的经典令牌，或对 Issues、Pull requests 有读写权限的细粒度令牌。';

  @override
  String get accountsTokenGitLabScopes => '需要勾选 api 范围的个人访问令牌。';

  @override
  String get accountsTokenGiteeScopes =>
      '需要勾选 user_info、projects、pull_requests、issues、notes 权限的私人令牌。';

  @override
  String get accountsTokenGitCodeScopes => '需要能读取用户信息、读写仓库、Issue 和合并请求的个人访问令牌。';

  @override
  String accountsTokenCreate(String host) {
    return '在 $host 上创建令牌';
  }

  @override
  String get accountsTokenRefused => '令牌无效，请检查是否完整、是否已过期。';

  @override
  String get accountsCertificateTitle => '证书不受信任';

  @override
  String accountsCertificateDetail(
    String host,
    String issuer,
    String fingerprint,
  ) {
    return '$host 的证书无法验证（签发者：$issuer）。\n\nSHA-256 指纹：\n$fingerprint\n\n信任后 BaoCode 会连接这台服务器，并且只接受这个指纹的证书；证书更换后会再次询问。';
  }

  @override
  String get accountsCertificateTrust => '信任并继续';

  @override
  String accountsBrowserTitle(String forge) {
    return '登录 $forge';
  }

  @override
  String accountsBrowserDetail(String host) {
    return '在 $host 上输入下面的代码，授权 BaoCode 访问你的账号：';
  }

  @override
  String get accountsCopyAndOpen => '复制代码并打开浏览器';

  @override
  String get accountsOpenAgain => '已复制 · 再次打开';

  @override
  String get accountsBrowserStarting => '正在获取代码…';

  @override
  String get accountsBrowserWaiting => '等待你在浏览器中授权…';

  @override
  String get accountsRetry => '重试';

  @override
  String get forgeStateOpen => '打开';

  @override
  String get forgeStateDraft => '草稿';

  @override
  String get forgeStateClosed => '已关闭';

  @override
  String get forgeStateMerged => '已合并';

  @override
  String get forgeChecksPassed => '检查已通过';

  @override
  String get forgeChecksFailed => '检查未通过';

  @override
  String get forgeChecksRunning => '检查进行中';

  @override
  String get stashIssues => 'Issue 与 PR';

  @override
  String stashIssueClosedBanner(String tag) {
    return '$tag 已关闭，这条 Stash 也完成了吗？';
  }

  @override
  String stashIssueOpenBanner(String tag) {
    return '这条 Stash 已完成，但 $tag 还开着。';
  }

  @override
  String get stashIssueReplyClose => '回帖并关闭…';

  @override
  String stashIssueNotSignedIn(String forge) {
    return '登录 $forge 后显示最新状态';
  }

  @override
  String get stashIssueSignIn => '登录…';

  @override
  String get stashIssueFailed => '获取状态失败';

  @override
  String get stashIssueOpen => '在浏览器中打开';

  @override
  String get stashIssueCopy => '复制链接';

  @override
  String get stashIssueComment => '回帖…';

  @override
  String get stashIssueClose => '关闭 issue…';

  @override
  String get stashIssueUnlink => '取消关联';

  @override
  String stashWriteFixedIn(String pulls) {
    return '已在 $pulls 中修复。';
  }

  @override
  String stashWriteTitle(String tag) {
    return '回帖到 $tag';
  }

  @override
  String stashWriteCloseTitle(String tag) {
    return '关闭 $tag';
  }

  @override
  String get stashWriteSend => '发送';

  @override
  String get stashWriteSendClose => '发送并关闭';

  @override
  String get stashWriteCloseOnly => '关闭 issue';

  @override
  String get stashWriteSendAnyway => '仍然发送';

  @override
  String get stashWritePlaceholder => '写下回帖内容（支持 Markdown）';

  @override
  String get stashWriteAlsoClose => '同时关闭 issue';

  @override
  String get stashWriteSensitive => '内容里像是有本机路径或密钥，发出后能看到这个 issue 的人都能看到：';

  @override
  String stashWriteAs(String login, String host) {
    return '将以 $login 的身份发到 $host。';
  }

  @override
  String stashWriteFailed(String error) {
    return '发送失败：$error';
  }

  @override
  String get stashImport => '从 issue 导入…';

  @override
  String get stashImportTitle => '导入 issue';

  @override
  String get stashImportAction => '导入';

  @override
  String stashImportCount(int count) {
    return '导入 $count 条';
  }

  @override
  String get stashImportPaste => '粘贴 issue 或 PR 链接';

  @override
  String get stashImportAdd => '添加';

  @override
  String get stashImportNotALink => '不是 GitHub、GitLab 或 Gitee 的 issue / PR 链接。';

  @override
  String stashImportSignIn(String forge) {
    return '在 设置 → 账号 中登录 $forge 后才能列出 issue。';
  }

  @override
  String get stashImportRepo => '仓库';

  @override
  String get stashImportAssigned => '指派给我';

  @override
  String get stashImportCreated => '我创建的';

  @override
  String get stashImportAll => '全部打开的';

  @override
  String get stashImportSearch => '搜索';

  @override
  String get stashImportLoading => '正在加载…';

  @override
  String get stashImportNoRepos =>
      '没有项目的 Git 远程在 GitHub、GitLab 或 Gitee 上，可以在上面粘贴 issue 链接。';

  @override
  String get stashImportNone => '这里没有打开的 issue。';

  @override
  String stashImportKnown(int id) {
    return '已在 Stash #$id';
  }

  @override
  String sidebarOpenPull(String tag) {
    return '打开 $tag';
  }

  @override
  String get stashGroupOthers => '其他';

  @override
  String stashFilterProjects(int count) {
    return '$count 个项目';
  }

  @override
  String get stashFilterJoiner => '、';

  @override
  String get stashWelcomeTitle => '认识 Stash';

  @override
  String get stashWelcomeLead => '想到就记下，准备好了交给 agent 去做，每一条进展如何一眼看清。';

  @override
  String get stashWelcomeNoteTitle => '随手记下';

  @override
  String get stashWelcomeAgentTitle => '交给 agent';

  @override
  String get stashWelcomeAgent => '点「在 BaoCode 中实施」，或在对话里 @ 它；对话和便签会自动关联。';

  @override
  String get stashWelcomeTrackTitle => '看清进展';

  @override
  String get stashWelcomeTrack =>
      '卡片上实时显示对话状态，链接的 GitHub、GitLab、Gitee issue 和 PR 也会同步状态。';

  @override
  String get stashWelcomeStart => '开始使用';

  @override
  String get stashWelcomeNoteBody => '文字、截图、链接都能放进来，每一条都有自己的编号，像 issue 一样。';

  @override
  String get stashWelcomeHotkeyTitle => '设置呼出快捷键';

  @override
  String get stashWelcomeHotkeySetTitle => '快捷键已设置';

  @override
  String get stashWelcomeHotkey =>
      '在任何 App 里按下它，就能立刻弹出 Stash 面板记一条。点下面的框，按下想用的组合键。';

  @override
  String stashWelcomeHotkeySet(String hotkey) {
    return '在任何 App 里按 $hotkey 就能记一条，随时可以在这里或 设置 → Stash 中修改。';
  }

  @override
  String get stashWelcomeHotkeyLater => '也可以之后在 设置 → Stash 中设置。';

  @override
  String get settingsSectionBrowser => '浏览器';

  @override
  String get settingsBrowserKeywords =>
      '浏览器 chrome 扩展 插件 网页 标签页 edge brave arc';

  @override
  String get browserSettingsDescription =>
      '让 agent 用你自己的浏览器，沿用你的登录状态：在你共享给它的标签页里打开网页、读取内容、点击和输入。它的每一步操作都能在侧边栏里看到。';

  @override
  String get browserSettingsUnsupported => '浏览器功能只支持 macOS、Windows 和 Linux。';

  @override
  String get browserSettingsEnabled => '允许 agent 使用浏览器';

  @override
  String get browserSettingsEnabledDescription =>
      '关闭后 agent 不再有浏览器工具，扩展也会断开连接。';

  @override
  String get browserSettingsStatus => '状态';

  @override
  String get browserSettingsStatusDescription =>
      'agent 使用标着「使用中」的浏览器；选另一个即可切换。';

  @override
  String get browserSettingsNotInstalled => '还没有浏览器连接过';

  @override
  String get browserSettingsNotInstalledDescription =>
      '用下方任一方式安装扩展，之后打开浏览器就会自动连接。';

  @override
  String get browserSettingsNotRunning => '浏览器未连接';

  @override
  String get browserSettingsNotRunningDescription =>
      '打开装有 BaoCode 扩展的浏览器，会自动连接。';

  @override
  String get browserSettingsSandboxed => 'Snap 和 Flatpak 装的浏览器连不上';

  @override
  String get browserSettingsSandboxedDescription =>
      '它们的沙箱不让 BaoCode 的辅助程序运行。请改用浏览器官方的 .deb 或 .rpm 安装包，例如从 google.com/chrome 下载 Google Chrome。';

  @override
  String browserSettingsConnected(String browser) {
    return '$browser 已连接';
  }

  @override
  String browserSettingsIncompatible(String browser) {
    return '$browser 的扩展版本不匹配';
  }

  @override
  String browserSettingsExtensionVersion(String version) {
    return '扩展版本 $version';
  }

  @override
  String get browserSettingsUse => '使用这个浏览器';

  @override
  String get browserSettingsUsing => '使用中';

  @override
  String get browserSettingsChosenMissing => '所选的浏览器没有连接';

  @override
  String browserSettingsChosenMissingDescription(String path, String browser) {
    return '$path：它重新连上之前，agent 先用 $browser。';
  }

  @override
  String get browserSettingsExtensionOld =>
      '扩展版本太旧，需要更新。商店版会自动更新，也可以在 chrome://extensions 里点「更新」；手动安装的请重新下载 zip，覆盖原来的文件夹后点刷新。';

  @override
  String get browserSettingsAppOld => '扩展比当前的 BaoCode 新，请更新 BaoCode。';

  @override
  String get browserSettingsNoFileAccess => '没有开文件访问权限';

  @override
  String get browserSettingsNoFileAccessDescription =>
      '打不开本地 HTML，也传不了文件。在 chrome://extensions 里点 BaoCode 的「详细信息」，打开「允许访问文件网址」。';

  @override
  String get browserSettingsInstall => '安装扩展';

  @override
  String get browserSettingsStore => 'Chrome 应用商店';

  @override
  String get browserSettingsStoreDescription =>
      '推荐。会自动更新，Chrome、Edge、Brave、Arc 等 Chromium 内核的浏览器都能装。';

  @override
  String get browserSettingsStoreOpen => '打开商店';

  @override
  String get browserSettingsUnpacked => '手动安装（开发者模式）';

  @override
  String get browserSettingsUnpackedDescription =>
      '下载后解压到一个固定的文件夹（之后不要删）。在 chrome://extensions 打开右上角的「开发者模式」，点「加载已解压的扩展程序」，选中这个文件夹。不会自动更新。';

  @override
  String get browserSettingsUnpackedDownload => '下载 zip';

  @override
  String get browserSettingsOpen => '浏览器设置';

  @override
  String get browserHistoryTitle => '调试记录';

  @override
  String get browserHistoryDescription =>
      '共享给 BaoCode 的标签页里打开过的页面、发出的请求、控制台的错误和警告会一直记下来，不用专门录制。你说“刚才保存时报错了”这类话时，agent 会自己翻看。记录只存在这台电脑上，不保存 Cookie 和令牌。';

  @override
  String get browserHistoryDetailed => '详细记录';

  @override
  String get browserHistoryDetailedDescription =>
      '另外记下请求体和响应体、你的操作（点击和输入，不含密码）以及全部控制台日志，占用空间更多。';

  @override
  String browserHistorySize(String size) {
    return '已占用 $size';
  }

  @override
  String get browserHistoryClear => '清理';

  @override
  String get browserHistoryClearConfirm => '清理全部调试记录？';

  @override
  String get browserHistoryClearDetail => '已记下的页面、请求和控制台日志都会被删除，无法恢复。';

  @override
  String browserHistoryTooLarge(String size) {
    return '浏览器调试记录已占用 $size';
  }

  @override
  String get browserHistoryTooLargeDetail => '可以直接清理，也可以去 设置 → 浏览器 查看。';

  @override
  String get browserHistoryOpenSettings => '浏览器设置';

  @override
  String get browserWelcomeTitle => 'agent 现在能用你的浏览器了';

  @override
  String get browserWelcomeLead =>
      '装上 BaoCode 扩展，agent 就能在你自己的 Chrome 里打开网页、阅读、点击和输入，带着你的登录状态。';

  @override
  String get browserWelcomeSharedTitle => '只用你共享的标签页';

  @override
  String get browserWelcomeShared => '它只在黄色的「BaoCode」标签页分组里工作，其他标签页仍然只属于你。';

  @override
  String get browserWelcomeWatchTitle => '看着它操作';

  @override
  String get browserWelcomeWatch => '侧边栏实时显示它正在用的网页，你随时可以接手。';

  @override
  String get browserWelcomeShowTitle => '演示一遍就会';

  @override
  String get browserWelcomeShow => '让 agent 看着，你在浏览器里自己操作一遍，它就能看到你的每一步。';

  @override
  String get browserWelcomeInstallTitle => '安装扩展';

  @override
  String get browserWelcomeInstall =>
      'Chrome、Edge、Brave、Arc 都能用。装好后会自动连接，这里会变成绿色。';

  @override
  String get browserWelcomeTurnedOff => '浏览器功能已在 设置 → 浏览器 中关闭。';

  @override
  String browserWelcomeConnected(String browser) {
    return '$browser 已连接';
  }

  @override
  String get browserWelcomeTry => '试试对 agent 说：「打开 baocode.dev 看看下载页」。';

  @override
  String get browserWelcomeUnpacked => '开发者模式 zip';

  @override
  String get browserWelcomeDone => '知道了';

  @override
  String get cmdBrowserWelcome => '连接浏览器...';

  @override
  String get cmdStashWelcome => '认识 Stash...';

  @override
  String get cmdModelWelcome => '设置模型...';

  @override
  String get cmdWelcomeDemo => '查看演示对话';

  @override
  String get modelWelcomeTitle => '选一个模型开始';

  @override
  String get modelWelcomeLead =>
      'BaoCode 用你选的模型来运行 agent。添加一个上游（提供 API Key 的服务），它的模型就能直接用了。';

  @override
  String get modelWelcomeAnyTitle => '任意上游';

  @override
  String get modelWelcomeAny =>
      '支持 Anthropic API、OpenAI Chat Completions 和 Responses，以及兼容它们的服务，比如 OpenRouter、DeepSeek。';

  @override
  String get modelWelcomeKeysTitle => 'Key 只在你手里';

  @override
  String get modelWelcomeKeys => 'Key 存在系统钥匙串里，请求从这台电脑直接发往上游。';

  @override
  String get modelWelcomeSwitchTitle => '随时切换';

  @override
  String get modelWelcomeSwitch => '之后随时可以再添加上游，每个对话都能在输入框下方选模型。';

  @override
  String get modelWelcomeStepTitle => '添加第一个上游';

  @override
  String get modelWelcomeStep => '填上地址和 Key，再勾选要用的模型。部分服务也能在 设置 → 模型 里一键导入。';

  @override
  String get modelWelcomeReadyTitle => '准备好了';

  @override
  String modelWelcomeReady(String model) {
    return '新对话会使用 $model，随时可以在输入框下方换成别的。';
  }

  @override
  String get modelWelcomeLater => '也可以之后在 设置 → 模型 中添加。';

  @override
  String get modelWelcomeSkip => '稍后';

  @override
  String get modelWelcomeStart => '开始对话';

  @override
  String get healthNoModel => '选一个模型就能开始：添加一个上游，它的模型就能直接用了。';

  @override
  String get modelSetUp => '设置模型';

  @override
  String get remoteAddServer => '新增 SSH 服务器…';

  @override
  String get remoteEditServer => '编辑';

  @override
  String get settingsSectionSsh => 'SSH 服务器';

  @override
  String get settingsSshKeywords =>
      'ssh 远程 服务器 主机 跳板机 私钥 密码 内核 技能 模型 claude skills model models remote server host';

  @override
  String get sshSettingsDescription => '远程项目连接的服务器：地址、登录方式、跳板机，以及每台用的内核。';

  @override
  String get sshSettingsServers => '服务器';

  @override
  String get sshSettingsServersDescription => '在应用里添加的，以及侧栏里用过的主机。';

  @override
  String get sshSettingsNone => '还没有服务器';

  @override
  String get sshSettingsAdd => '添加服务器…';

  @override
  String get sshSettingsEdit => '编辑…';

  @override
  String get sshSettingsConnect => '连接';

  @override
  String get sshSettingsDisconnect => '断开';

  @override
  String sshSettingsDisconnectTitle(String host) {
    return '断开 $host？';
  }

  @override
  String get sshSettingsDisconnectDetail => '这台主机上正在运行的对话和终端会结束。';

  @override
  String get sshCliAutoChannel => '自动更新渠道';

  @override
  String get sshCliUpdates => 'CLI 更新';

  @override
  String get sshCliOnlyStable => '仅跟随稳定版';

  @override
  String get sshCliAlwaysLatest => '始终跟随最新版';

  @override
  String get sshCliCurrent => '已是最新版本';

  @override
  String sshSettingsCore(String core) {
    return '内核：$core';
  }

  @override
  String sshSettingsVia(String host) {
    return '经 $host';
  }

  @override
  String get sshSettingsTyped => '按输入的地址';

  @override
  String get sshSettingsConfigHosts => '~/.ssh/config 里的主机';

  @override
  String get sshSettingsConfigHostsDescription => '连接配置在文件中修改，内核可在此单独指定。';

  @override
  String get sshSettingsOpenConfig => '打开文件';

  @override
  String get sshServerAddTitle => '新增 SSH 服务器';

  @override
  String get sshServerAddSubtitle => '保存后会出现在远程列表里，点一下就能连接。';

  @override
  String sshServerEditTitle(String name) {
    return '编辑 $name';
  }

  @override
  String get sshServerHost => '主机';

  @override
  String get sshServerHostPlaceholder => '域名或 IP，粘贴 user@host:port 会自动拆开';

  @override
  String get sshServerPort => '端口';

  @override
  String get sshServerUser => '用户名';

  @override
  String get sshServerName => '名称（可选）';

  @override
  String get sshServerNamePlaceholder => '如“生产环境”';

  @override
  String get sshServerAuth => '登录方式';

  @override
  String get sshServerAuthPassword => '密码';

  @override
  String get sshServerAuthKey => '私钥';

  @override
  String get sshServerAuthAuto => '自动';

  @override
  String get sshServerAuthAutoHint =>
      '和终端里的 ssh 一样：用 ssh-agent、~/.ssh 里的密钥和 ~/.ssh/config 的设置；服务器要密码时会再问。';

  @override
  String get sshServerPasswordHint => '保存在系统钥匙串中。留空则连接时再问。';

  @override
  String get sshServerPasswordKept => '已保存，不修改请留空';

  @override
  String get sshServerKeyPlaceholder => '私钥文件路径，如 ~/.ssh/id_ed25519';

  @override
  String get sshServerKeyBrowse => '浏览…';

  @override
  String get sshServerKeysFound => '~/.ssh 中的密钥';

  @override
  String get sshServerKeyHint => '如果私钥有口令，连接时会问。';

  @override
  String get sshServerCore => '内核';

  @override
  String get sshServerCoreAuto => '自动';

  @override
  String get sshServerCoreAutoHint => '服务器上装了 Claude Code CLI 就用它，没装就用内置内核。';

  @override
  String get sshServerCoreBuiltinHint => 'BaoCode 自带的内核，使用“设置 → 模型”里的上游。';

  @override
  String get sshServerCoreCliHint => '服务器上的 Claude Code CLI，没装会自动装上。';

  @override
  String get sshServerJump => '跳板机（可选）';

  @override
  String get sshServerNoJump => '不使用，直接连接';

  @override
  String get sshServerSaveConnect => '保存并连接';

  @override
  String get sshServerSave => '保存';

  @override
  String get sshServerHostRequired => '请填写服务器的域名或 IP';

  @override
  String get sshServerHostInvalid => '不能含空格，也不能以 - 开头';

  @override
  String get sshServerPortInvalid => '端口应为 1 到 65535';

  @override
  String get sshServerKeyRequired => '请选择私钥文件';

  @override
  String get sshServerKeyMissing => '找不到这个文件';

  @override
  String get remoteForgetHostKey => '移除旧指纹并重新连接';

  @override
  String remoteForgetHostKeyTitle(String host) {
    return '移除 $host 的旧指纹？';
  }

  @override
  String get remoteForgetHostKeyDetail =>
      '只有在确认服务器重装过或更换过密钥时才这样做，否则可能有人在中间截获连接。移除后，下次连接会接受服务器现在的指纹。';

  @override
  String get remoteForgetHostKeyButton => '移除并连接';

  @override
  String get remoteFailNoSsh => '本机没有 ssh：请安装 OpenSSH 客户端。';

  @override
  String get remoteFailAuth => '服务器拒绝登录：请检查用户名、密码或密钥。';

  @override
  String get remoteFailCancelled => '已取消登录。';

  @override
  String get remoteFailSignInRequired => '需要重新验证（如动态验证码或密码）才能继续连接，请点击重试。';

  @override
  String get remoteFailHostKey =>
      '服务器的指纹未知，而你的 ssh 配置要求不自动接受新指纹（StrictHostKeyChecking）。';

  @override
  String get remoteFailHostKeyChanged =>
      '服务器的指纹和上次连接时不同：可能是服务器重装过，也可能有人在中间截获连接。';

  @override
  String get remoteFailUnreachable => '连不上服务器：请检查地址、端口和网络。';

  @override
  String get remoteFailWsl => 'WSL 无法启动这个发行版：请确认已安装 WSL，并且 wsl --list 里有这个发行版。';

  @override
  String get channelSetupTitle => '欢迎使用 BaoCode';

  @override
  String get channelSetupLead => '打开官网完成首次设置，大约 10 秒。';

  @override
  String get channelSetupStepTitle => '在浏览器中完成设置';

  @override
  String get channelSetupStep =>
      'BaoCode 会在浏览器里打开 baocode.dev，网页显示完成后，这里会自动继续。';

  @override
  String get channelSetupWaitingTitle => '正在等待浏览器完成…';

  @override
  String get channelSetupWaiting => '网页显示完成后，这里会自动继续。不小心关掉了网页，可以重新打开。';

  @override
  String get channelSetupOpenFailedTitle => '浏览器没有打开';

  @override
  String get channelSetupOpenFailed => '复制下面的网址，粘贴到浏览器里打开。网页显示完成后，这里会自动继续。';

  @override
  String get channelSetupAddressCopied => '已复制';

  @override
  String get channelSetupOffline => '连不上 baocode.dev，需要联网才能完成设置。';

  @override
  String get channelSetupRetry => '重试';

  @override
  String get channelSetupDoneTitle => '设置完成';

  @override
  String get channelSetupOpen => '在浏览器中完成设置';

  @override
  String get channelSetupOpenAgain => '重新打开网页';

  @override
  String get channelSetupNoResponse => '浏览器没反应？';

  @override
  String get channelSetupPasteLead => '网页上如果有一段链接，复制后粘贴到这里：';

  @override
  String get channelSetupPasteConfirm => '确定';

  @override
  String get channelSetupLinkInvalid => '这不是网页上的链接，请复制网页上显示的完整链接。';

  @override
  String get channelSetupLinkOther => '这个链接属于另一个 BaoCode（别的电脑或重装前的），请用这里打开的网页。';

  @override
  String get channelSetupTrouble => '遇到问题？';

  @override
  String get channelSetupOnceTitle => '只需一次';

  @override
  String get channelSetupOnce => '完成后不会再出现，更新后也不会。';

  @override
  String get channelSetupPrivateTitle => '不涉及个人信息';

  @override
  String get channelSetupPrivate => '网页只告诉 BaoCode 你是从哪里知道它的，比如某个视频或网站。';

  @override
  String get channelSetupFindingTitle => '正在读取渠道信息…';

  @override
  String get channelSetupFinding => '马上就好。';

  @override
  String get channelSetupSiteOfflineTitle => '连不上 baocode.dev';

  @override
  String get channelSetupSiteOffline => '需要联网读取渠道信息，请检查网络后重试。';

  @override
  String get channelSetupUnavailableTitle => '这个渠道暂时用不了';

  @override
  String get channelSetupUnavailable =>
      '这份安装包对应的渠道还没有开通账号服务。如果你是从别的渠道下载的，去浏览器确认一下来源；否则请联系提供安装包的一方，或到 baocode.dev 下载普通版。';

  @override
  String get channelSetupConfirmAgain => '去浏览器确认';

  @override
  String channelWelcomeTitle(String channel) {
    return '欢迎使用 $channel';
  }

  @override
  String channelWelcomeText(String channel) {
    return '登录你的 $channel 账号，就可以开始使用了。';
  }

  @override
  String get channelWelcomeSignIn => '登录';

  @override
  String get channelWelcomeSigningIn => '请在弹出的窗口中登录…';

  @override
  String get channelWelcomePreparing => '正在准备…';

  @override
  String channelWelcomeFailed(String error) {
    return '没能完成登录：$error';
  }

  @override
  String get channelAccountTitle => '账号管理';

  @override
  String get channelAccountBalance => '余额';

  @override
  String get channelAccountRefresh => '刷新账户';

  @override
  String get channelAccountSignOut => '退出登录';

  @override
  String get channelAccountSignOutTitle => '退出登录？';

  @override
  String channelAccountSignOutDetail(String channel) {
    return '退出后，需要重新登录 $channel 才能继续使用 BaoCode。';
  }

  @override
  String get channelAccountOpenSite => '打开网站';

  @override
  String get channelAccountDefaultModel => '新对话默认模型';

  @override
  String get channelAccountNoModels => '正在使用的 Key 没有可用的模型。';

  @override
  String get channelAccountKeys => '我的 API Key';

  @override
  String get channelAccountCreateKey => '创建 Key';

  @override
  String get channelAccountKeyName => '名称';

  @override
  String get channelAccountKeyGroup => '分组';

  @override
  String get channelAccountUseKey => '使用此 Key';

  @override
  String get channelAccountInUse => '使用中';

  @override
  String get channelAccountNoKeys => '还没有 API Key。';

  @override
  String get channelAccountSignedOut => '还没有登录。';

  @override
  String get channelAccountUnavailable => '这个渠道暂时用不了，请联系提供安装包的一方。';

  @override
  String channelAccountFailed(String error) {
    return '出错了：$error';
  }

  @override
  String channelAccountBlocked(String site, String request) {
    return '$site 拒绝了这台电脑的连接（$request），可能是当前网络或代理的 IP 被它的防火墙拦截了。换个网络，或让 $site 不走代理后再试。';
  }

  @override
  String get settingsSectionAbout => '关于';

  @override
  String get aboutTagline => '好看又好用的 Claude Code 桌面应用，内置毫秒级响应的 IDE。';

  @override
  String aboutVersion(String version, int build) {
    return '版本 $version（$build）';
  }

  @override
  String aboutRepository(String repository) {
    return '$repository · 免费开源，GPL-3.0 许可证';
  }

  @override
  String get aboutWebsite => '官网';

  @override
  String get aboutChangelog => '更新日志';

  @override
  String get aboutChangelogDetail => '每个版本改了什么';

  @override
  String get aboutFeedback => '反馈问题';

  @override
  String get aboutFeedbackDetail => '在 GitHub 上提 issue，或者看看别人提过的';

  @override
  String get aboutOpen => '打开';

  @override
  String get aboutDeviceId => '设备 ID';

  @override
  String get aboutCopy => '复制';

  @override
  String get stashSettingsIssueSync => 'Issue 同步为 Stash';

  @override
  String get stashSettingsIssueSyncDescription =>
      '项目是 GitHub / GitLab / Gitee 上的 Git 仓库（并已在「账号」中登录）时，它的未关闭 issue 会成为 Stash，一个 issue 只对应一条，双向保持一致。删除或取消关联的不会再被拉回来。';

  @override
  String get stashIssueSyncMine => '只同步指派给我或我创建的';

  @override
  String get stashIssueSyncOff => '关闭：只保留手动导入或发布的';

  @override
  String get stashIssueLocal => '仅本地';

  @override
  String get stashIssueAllow => '允许发布为 issue';

  @override
  String get stashIssueNotPublished => '尚未发布为 issue';

  @override
  String stashIssuePublishTo(String repo) {
    return '发布为 $repo 的 issue…';
  }

  @override
  String get stashIssueKeepLocal => '仅本地保存';

  @override
  String get stashIssuePush => '把本地改动推送到 issue…';

  @override
  String get stashIssuePushShort => '推送';

  @override
  String get stashIssueTakeRemote => '放弃本地改动，用 issue 上的版本';

  @override
  String get stashIssueUnlinkOwn => '取消关联，仅本地保存';

  @override
  String stashIssueConflict(String tag) {
    return '$tag 在远端也被改过了，保留哪一边？';
  }

  @override
  String get stashIssueKeepMine => '保留本地（推送）';

  @override
  String get stashIssueKeepTheirs => '用 issue 的';

  @override
  String stashIssueChangedHere(String tag) {
    return '本地改动还没同步到 $tag。';
  }

  @override
  String get stashIssueDiscard => '放弃改动';

  @override
  String stashIssuePublishTitle(String repo) {
    return '发布为 $repo 的 issue';
  }

  @override
  String stashIssuePushTitle(String tag) {
    return '把改动推送到 $tag';
  }

  @override
  String get stashIssuePublish => '发布';

  @override
  String get stashIssueNoText => '（没有描述）';

  @override
  String stashIssuePicturesGitHub(int count, String branch) {
    return '$count 张图片会上传到仓库的 $branch 分支，供 issue 显示。';
  }

  @override
  String stashIssuePicturesGitLab(int count) {
    return '$count 张图片会上传到项目，供 issue 显示。';
  }

  @override
  String get stashImplementShort => '实施';

  @override
  String stashImplementIssue(String issue) {
    return '它对应 issue $issue，提 PR 时写明修复了它。';
  }

  @override
  String get stashIssueSyncAll => '全部打开的 issue';

  @override
  String get stashIssueChecking => '正在查找仓库…';

  @override
  String get stashIssueRefresh => '立即刷新';

  @override
  String get stashIssuePublishButton => '发布为 issue';

  @override
  String get stashIssuePushButton => '推送到 issue';

  @override
  String get stashIssueLoading => '正在获取…';

  @override
  String get stashSyncing => '正在同步 issue…';

  @override
  String stashSyncingRepo(String repo, int index, int total) {
    return '正在同步 $repo 的 issue（$index/$total）…';
  }

  @override
  String get stashSyncTooltip => '立即同步 issue';

  @override
  String stashSyncTooltipLast(String time) {
    return '立即同步 issue · 上次 $time';
  }

  @override
  String stashSyncFailed(String repo, String error) {
    return '同步 $repo 的 issue 失败：$error';
  }

  @override
  String stashSyncSignIn(String forge, String repo, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '登录 $forge 后，$repo 等 $count 个仓库的 issue 会同步为 Stash。',
      one: '登录 $forge 后，$repo 的 issue 会同步为 Stash。',
    );
    return '$_temp0';
  }

  @override
  String get stashSyncingEmpty => '正在同步项目的 issue…';

  @override
  String get stashFilterAnyIssue => '所有来源';

  @override
  String get stashFilterIssue => '来自 issue';

  @override
  String get stashFilterNotIssue => '仅本地';

  @override
  String get stashImplementEmpty => '先写点内容，再在 BaoCode 中实施';

  @override
  String stashIssueDuplicateBanner(String issue, String stash) {
    return '$issue 来自合并进这条的 Stash $stash，还开着。作为重复关闭？';
  }

  @override
  String get stashIssueCloseDuplicate => '作为重复关闭…';

  @override
  String get stashIssueDuplicateNoIssue => '已合并到另一条记录，作为重复关闭。';

  @override
  String get stashNewsOpened => '新 issue';

  @override
  String get stashNewsChanged => '远端有改动';

  @override
  String get stashNewsCommented => '有新评论';

  @override
  String get stashNewsClosed => '已在远端关闭';

  @override
  String get stashNewsReopened => '已在远端重新打开';

  @override
  String stashNewsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 条新动态',
    );
    return '$_temp0';
  }

  @override
  String get stashNewsCountTooltip => '只看与你有关的新动态：你的 issue 和 PR、指派给你的、@ 你的';

  @override
  String get stashNewsCountTooltipOn => '正在只看与你有关的新动态，点一下看全部';

  @override
  String get stashFilterNews => '与你有关的动态';

  @override
  String get stashMarkAllSeen => '全部标为已读';

  @override
  String stashIssueComments(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 条评论',
    );
    return '$_temp0';
  }

  @override
  String get stashIssueDiscussion => '讨论';

  @override
  String stashIssueDiscussionAll(int count, String forge) {
    return '在 $forge 上查看全部 $count 条';
  }

  @override
  String get stashIssueDiscussionFailed => '评论加载失败。';

  @override
  String get stashIssueDiscussionLoading => '正在加载评论…';

  @override
  String stashDeleteAndClose(String issue) {
    return '删除并关闭 $issue…';
  }

  @override
  String stashDeleteOpenIssue(String issue) {
    return '它的 issue $issue 在远端还开着，除非一并关闭。';
  }

  @override
  String stashIssueInSync(String issue) {
    return '与 $issue 一致';
  }

  @override
  String stashIssueSyncedAt(String time) {
    return '$time 同步';
  }

  @override
  String get stashIssueNotPushed => '本地有改动，尚未推送';

  @override
  String get stashIssueRemoteNewer => '远端有改动';

  @override
  String get stashIssueBothChanged => '本地和远端都改了';

  @override
  String get stashIssueDiscussionEmpty => '还没有评论';

  @override
  String get stashNewsMerged => 'PR 已合并';

  @override
  String get stashNewsChangesRequested => 'PR 被要求修改';

  @override
  String get stashNewsChecksFailed => 'PR 检查没通过';

  @override
  String get stashNewsMarked => '标为未读';

  @override
  String stashNewsSidebar(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 条与你有关的新动态',
    );
    return '$_temp0';
  }

  @override
  String get stashMarkSeen => '标为已读';

  @override
  String get stashMarkUnseen => '标为未读';

  @override
  String stashPullChecksFailedBanner(String pull) {
    return '$pull 的检查没通过。';
  }

  @override
  String stashPullChangesBanner(String pull) {
    return '$pull 被要求修改。';
  }

  @override
  String stashPullMergedBanner(String pull) {
    return '$pull 已合并。这条也完成了吗？';
  }

  @override
  String get stashPullFix => '回到对话修复';

  @override
  String get stashPullView => '查看';

  @override
  String stashPullFixChecks(String pull) {
    return '$pull 的检查没通过，看看哪里失败了并修复。';
  }

  @override
  String stashPullFixChanges(String pull) {
    return '$pull 被要求修改，看一下评审意见并照着改。';
  }

  @override
  String stashWriteManyTitle(int count) {
    return '回复 $count 个 issue';
  }

  @override
  String stashWriteCloseManyTitle(int count) {
    return '关闭 $count 个 issue';
  }

  @override
  String stashDeleteOpenIssues(int count, String issues) {
    return '它们的 issue $issues 在远端还开着，除非一并关闭。';
  }

  @override
  String stashDeleteAndCloseMany(int count) {
    return '删除并关闭 $count 个 issue…';
  }

  @override
  String get gitLogRepository => '仓库';

  @override
  String get gitLogSearch => '搜索提交信息，多个用 | 分隔';

  @override
  String get gitLogClearSearch => '清除搜索';

  @override
  String get gitLogUser => '用户';

  @override
  String get gitLogAllUsers => '所有用户';

  @override
  String get gitLogMe => '我';

  @override
  String get gitLogDate => '日期';

  @override
  String get gitLogAnyDate => '不限';

  @override
  String get gitLogLastDay => '最近 24 小时';

  @override
  String get gitLogLastWeek => '最近 7 天';

  @override
  String get gitLogLastMonth => '最近 30 天';

  @override
  String get gitLogLastYear => '最近一年';

  @override
  String get gitLogHighlight => '高亮提交';

  @override
  String get gitLogHighlightNone => '不高亮';

  @override
  String get gitLogHighlightMine => '我的提交';

  @override
  String get gitLogClearFilters => '清除筛选';

  @override
  String get gitLogCheckout => '签出到...';

  @override
  String get gitLogSortTopo => '按拓扑顺序';

  @override
  String get gitLogSortDate => '按日期顺序';

  @override
  String get gitLogLocalBranches => '本地分支';

  @override
  String get gitLogRemoteBranches => '远程分支';

  @override
  String get gitLogTags => '标签';

  @override
  String get gitLogBackToLog => '返回日志';

  @override
  String get gitLogNoCommits => '没有符合条件的提交。';

  @override
  String get gitLogLocalChanges => '本地更改';

  @override
  String gitLogLocalChangesCount(int count) {
    return '本地更改（$count）';
  }

  @override
  String get gitLogSelectCommit => '选择一个提交以查看详情。';

  @override
  String get gitLogParents => '父提交：';

  @override
  String gitLogFileCount(int count) {
    return '$count 个文件';
  }

  @override
  String get gitLogInNoBranch => '没有分支包含此提交。';

  @override
  String gitLogInBranches(int count) {
    return '所在分支（$count）';
  }

  @override
  String get gitLogList => '列表';

  @override
  String get gitLogTree => '树形';

  @override
  String get gitLogFilterFiles => '筛选文件，支持 * 和 ? 通配符';

  @override
  String get gitLogCopyPath => '复制路径';

  @override
  String get gitLogCopyRelativePath => '复制相对路径';

  @override
  String get gitLogBinary => '二进制';

  @override
  String get gitLogPreviousFile => '上一个文件';

  @override
  String get gitLogNextFile => '下一个文件';

  @override
  String get gitLogOpenInEditor => '在编辑器中打开';

  @override
  String get checkpointsTitle => '检查点';

  @override
  String get checkpointsDescription =>
      '智能体工作的项目快照，用来撤销它们的改动。对话 30 天没有新改动后会自动清理。';

  @override
  String checkpointsSize(String size) {
    return '已占用 $size';
  }

  @override
  String get checkpointsMeasuring => '正在计算…';

  @override
  String get checkpointsClear => '清理';

  @override
  String get checkpointsClearing => '正在清理…';

  @override
  String get checkpointsClearConfirm => '清理检查点？';

  @override
  String get checkpointsClearDetail => '没有打开的对话里，智能体的改动将无法再撤销。项目里的文件本身不受影响。';

  @override
  String gitLogToday(String time) {
    return '今天 $time';
  }

  @override
  String gitLogYesterday(String time) {
    return '昨天 $time';
  }

  @override
  String get gitLogCheckoutRevision => '签出此修订';

  @override
  String get gitLogNewBranch => '新建分支…';

  @override
  String gitLogNewBranchAt(String commit) {
    return '在 $commit 新建分支';
  }

  @override
  String gitLogCheckoutBranch(String branch) {
    return '签出“$branch”';
  }

  @override
  String get gitLogCopyHash => '复制完整哈希';

  @override
  String get gitLogCopyRefNames => '复制分支或标签名';

  @override
  String gitLogCopyName(String name) {
    return '复制“$name”';
  }

  @override
  String get gitLogLoading => '正在读取历史…';

  @override
  String get gitLogWorktree => '工作树';

  @override
  String gitLogWorktreeOf(String path) {
    return '工作树：$path';
  }

  @override
  String get gitLogFollowAgent => '跟随 AI 所在位置';

  @override
  String get gitLogAgentHere => 'AI 正在这里工作';

  @override
  String gitLogWorktreeAt(String name, String path) {
    return '已在工作树 $name 中签出\n$path';
  }

  @override
  String get gitLogMainWorktree => '主工作树';

  @override
  String get gitLogWorktreeMissing => '已不存在';

  @override
  String branchBarWorktree(String name, String path) {
    return '在工作树 $name 中\n$path';
  }

  @override
  String get gitCommitChanges => '更改';

  @override
  String get gitCommitUnversioned => '未纳入版本控制的文件';

  @override
  String get gitCommitConflicts => '合并冲突';

  @override
  String get gitCommitAmend => '修改上一次提交';

  @override
  String get gitCommitMessage => '提交信息';

  @override
  String get gitCommitButton => '提交';

  @override
  String get gitCommitAndPush => '提交并推送';

  @override
  String get gitCommitRollback => '回滚…';

  @override
  String gitCommitRollbackConfirm(int count) {
    return '回滚 $count 个文件的更改？';
  }

  @override
  String get gitCommitRollbackDetail => '这些文件将恢复到上次提交时的样子；尚未提交过的新文件会被删除。';

  @override
  String get gitCommitRollbackButton => '回滚';

  @override
  String get gitCommitShowDiff => '显示差异';

  @override
  String get gitCommitJumpToSource => '跳转到源';

  @override
  String get gitCommitAddToVcs => '添加到 VCS';

  @override
  String get gitCommitMarkResolved => '标记为已解决';

  @override
  String get gitCommitExpandAll => '全部展开';

  @override
  String get gitCommitCollapseAll => '全部折叠';

  @override
  String get gitCommitEmptyMessage => '请填写提交信息。';

  @override
  String get gitCommitNothingSelected => '请勾选要提交的文件。';

  @override
  String get gitCommitNoChanges => '没有本地更改';

  @override
  String gitCommitSelected(int checked, int total) {
    return '已勾选 $checked/$total 个文件';
  }

  @override
  String get gitLogUndoCommit => '撤销提交';

  @override
  String get branchBarNewWorktree => '新建工作树…';

  @override
  String branchBarNewWorktreeFrom(String branch, String folder) {
    return '从“$branch”新建分支，放进“$folder”旁边的独立工作树：AI 在那里工作，你当前的签出不受影响';
  }

  @override
  String branchBarInWorktree(String name) {
    return '在工作树 $name';
  }

  @override
  String branchBarWorkIn(String path, String branch) {
    return '接下来请在 $path（分支 $branch）里工作：读写文件、运行命令都在这个目录进行。';
  }

  @override
  String get diffRevertChange => '撤销这处改动（改回左边的样子）';

  @override
  String get diffRemoveChange => '撤销这处改动（删掉新加的这几行）';

  @override
  String get diffPreviousDifference => '上一处差异';

  @override
  String get diffNextDifference => '下一处差异';

  @override
  String diffDifferenceOf(int current, int count) {
    return '第 $current/$count 处';
  }

  @override
  String diffDifferences(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 处差异',
      zero: '没有差异',
    );
    return '$_temp0';
  }

  @override
  String get diffSettings => '查看设置';

  @override
  String get diffLayoutAuto => '够宽时并排';

  @override
  String get diffSideBySide => '并排查看';

  @override
  String get diffUnified => '单栏查看';

  @override
  String get gitDetailsLayout => '详情位置';

  @override
  String get gitDetailsLayoutAuto => '够宽时在右侧';

  @override
  String get gitDetailsLayoutBeside => '右侧';

  @override
  String get gitDetailsLayoutBelow => '下方';

  @override
  String get diffIgnoreWhitespace => '忽略行首尾空白';

  @override
  String get diffWhitespaceNone => '不忽略空白';

  @override
  String get diffIgnoreAllWhitespace => '忽略所有空白';

  @override
  String get diffCollapseUnchanged => '折叠未改动的部分';

  @override
  String diffUnchangedLines(int count) {
    return '$count 行未改动';
  }

  @override
  String get diffGoToFile => '转到改动的文件';

  @override
  String get lineChangePrevious => '上一处改动';

  @override
  String get lineChangeNext => '下一处改动';

  @override
  String get lineChangeRollback => '回滚';

  @override
  String get lineChangeShowDiff => '显示差异';

  @override
  String get lineChangeCopy => '复制原来的内容';

  @override
  String get cmdNextChange => '转到下一处改动';

  @override
  String get cmdPreviousChange => '转到上一处改动';

  @override
  String get cmdShowNextChange => '显示下一处改动';

  @override
  String get cmdShowPreviousChange => '显示上一处改动';

  @override
  String get gitAnnotate => '用 Git Blame 注释';

  @override
  String get gitCloseAnnotations => '关闭注释';

  @override
  String get gitLogCopyPatch => '复制为补丁';

  @override
  String get gitLogCherryPick => '拣选到当前分支（Cherry-Pick）';

  @override
  String get gitLogCompareWithLocal => '与本地比较';

  @override
  String get gitLogResetToHere => '将当前分支重置到这里';

  @override
  String get gitLogResetSoft => 'Soft：改动留在暂存区';

  @override
  String get gitLogResetMixed => 'Mixed：改动留在工作区，不暂存';

  @override
  String get gitLogResetHard => 'Hard：丢弃改动';

  @override
  String get gitLogResetKeep => 'Keep：保留本地未提交的改动';

  @override
  String gitLogResetHardConfirm(String branch, String commit) {
    return '把“$branch”重置到 $commit，并丢弃之后的所有改动（不论是否已提交）？';
  }

  @override
  String get gitLogResetButton => '重置';

  @override
  String get gitLogRevertCommit => '还原提交（Revert）';

  @override
  String get gitLogEditMessage => '修改提交信息…';

  @override
  String get gitLogDropCommit => '删除提交';

  @override
  String gitLogDropConfirm(String commit, String subject) {
    return '从分支中拿掉 $commit“$subject”？';
  }

  @override
  String get gitLogDropButton => '删除';

  @override
  String get gitLogPushUpToHere => '推送到这里为止';

  @override
  String get gitLogNewTag => '新建标签…';

  @override
  String gitLogNewTagAt(String commit) {
    return '在 $commit 新建标签';
  }

  @override
  String get gitTagName => '标签名';

  @override
  String get gitTagMessage => '说明（可选，填了就是附注标签）';

  @override
  String get gitLogCreateTag => '创建标签';

  @override
  String get gitLogGoToParent => '转到父提交';

  @override
  String get gitLogGoToChild => '转到子提交';

  @override
  String gitLogComparedWithLocal(String commit) {
    return '$commit ↔ 本地';
  }

  @override
  String get gitLogNoDifferences => '与工作区没有差异';

  @override
  String get gitLogCopyHashes => '复制提交哈希';

  @override
  String gitLogCherryPickCount(int count) {
    return '拣选这 $count 个提交';
  }

  @override
  String get gitLogCompareCommits => '比较这两个提交';

  @override
  String gitLogRevertCommits(int count) {
    return '还原这 $count 个提交';
  }

  @override
  String gitLogSquashCommits(int count) {
    return '把这 $count 个提交合成一个（Squash）';
  }

  @override
  String gitLogCommitsSelected(int count) {
    return '已选 $count 个提交';
  }

  @override
  String get gitLogPaths => '路径';

  @override
  String get gitLogAllPaths => '所有路径';

  @override
  String gitLogCurrentFile(String path) {
    return '当前文件：$path';
  }

  @override
  String gitLogCurrentFolder(String path) {
    return '所在文件夹：$path';
  }

  @override
  String gitLogPathCount(int count) {
    return '$count 个路径';
  }

  @override
  String gitLogBranchCount(int count) {
    return '$count 个分支';
  }

  @override
  String gitLogLinesOf(String file, int start, int end) {
    return '$file：第 $start–$end 行';
  }

  @override
  String get gitShowHistory => '显示历史';

  @override
  String get gitShowHistoryForSelection => '显示所选内容的历史';

  @override
  String get gitShowBranches => '显示分支';

  @override
  String get gitHideBranches => '隐藏分支';

  @override
  String get gitBranchesFilter => '筛选分支';

  @override
  String get gitBranchesHead => 'HEAD（当前分支）';

  @override
  String get gitBranchCheckout => '检出';

  @override
  String gitBranchNewFrom(String name) {
    return '从“$name”新建分支…';
  }

  @override
  String gitBranchCheckoutRebase(String current) {
    return '检出并变基到“$current”上';
  }

  @override
  String gitBranchCompare(String current) {
    return '与“$current”比较';
  }

  @override
  String get gitBranchDiffWorkingTree => '与工作区比较';

  @override
  String gitBranchRebaseOnto(String current, String name) {
    return '把“$current”变基到“$name”上';
  }

  @override
  String gitBranchMerge(String name, String current) {
    return '把“$name”合并到“$current”';
  }

  @override
  String gitBranchPullRebase(String current) {
    return '拉取到“$current”（变基）';
  }

  @override
  String gitBranchPullMerge(String current) {
    return '拉取到“$current”（合并）';
  }

  @override
  String get gitBranchUpdate => '更新';

  @override
  String get gitBranchPush => '推送';

  @override
  String gitBranchPushTo(String upstream) {
    return '推送到 $upstream';
  }

  @override
  String get gitBranchUpstream => '上游分支';

  @override
  String get gitBranchUnsetUpstream => '取消上游';

  @override
  String get gitBranchRename => '重命名…';

  @override
  String gitBranchRenameTitle(String name) {
    return '重命名分支“$name”';
  }

  @override
  String get gitBranchRenameButton => '重命名';

  @override
  String get gitBranchFavorite => '加入收藏';

  @override
  String get gitBranchUnfavorite => '取消收藏';

  @override
  String get gitBranchShowOnly => '日志里只看它';

  @override
  String get gitBranchAddToLog => '加入日志筛选';

  @override
  String get gitBranchRemoveFromLog => '从日志筛选中移除';

  @override
  String get gitBranchDelete => '删除';

  @override
  String get gitTagDelete => '删除标签';

  @override
  String get gitBranchDeleteButton => '删除';

  @override
  String gitBranchDeleteRemoteConfirm(String name) {
    return '删除远程上的分支“$name”？';
  }

  @override
  String gitBranchNotMergedConfirm(String name) {
    return '“$name”有还没合并到其他分支的提交。仍然删除？';
  }

  @override
  String gitBranchDeleted(String name) {
    return '已删除分支“$name”。';
  }

  @override
  String gitTagDeleted(String name) {
    return '已删除标签“$name”。';
  }

  @override
  String get gitBranchRestore => '恢复';

  @override
  String gitBranchCompared(String name, String current, int ahead, int behind) {
    return '“$name”有 $ahead 个“$current”没有的提交；“$current”有 $behind 个它没有的提交。';
  }

  @override
  String get gitBranchCompareFiles => '查看改动的文件';

  @override
  String scmGraphRangeIn(String to, String from) {
    return '“$to”有而“$from”没有的提交';
  }

  @override
  String get gitBranchesRecent => '最近';

  @override
  String get gitBranchesSearch => '搜索分支和操作';

  @override
  String get gitUpdateProject => '更新项目';

  @override
  String get gitCommitEllipsis => '提交…';

  @override
  String get gitPushEllipsis => '推送…';

  @override
  String get gitNewBranchEllipsis => '新建分支…';

  @override
  String get gitCheckoutRevision => '检出标签或修订…';

  @override
  String get gitBranchesTitle => 'Git 分支';

  @override
  String get gitRevisionPlaceholder => '标签、分支或提交哈希';

  @override
  String get gitUpdateProjectDetail =>
      '把每个仓库的当前分支更新到它的上游：合并上游的新提交，或者把本分支自己的提交变基到上面。期间本地改动会先暂存（stash）。';

  @override
  String get gitUpdateMerge => '合并';

  @override
  String get gitUpdateRebase => '变基';

  @override
  String get gitDontAskAgain => '不再询问';

  @override
  String get gitPushTitle => '推送提交';

  @override
  String get gitPushTags => '推送标签';

  @override
  String get gitPushForce => '强制推送';

  @override
  String gitPushForceConfirm(String targets) {
    return '强制推送到 $targets？';
  }

  @override
  String get gitPushForceDetail =>
      '远程上的内容会被你推送的替换（with lease：只在远程还是上次获取时的样子才会覆盖，别人更新的提交不会丢）。';

  @override
  String get gitPushNothing => '没有要推送的提交';

  @override
  String get gitPushRemote => '远程';

  @override
  String get gitPushNew => '新分支';

  @override
  String get gitPushSelectCommit => '选一个提交，查看它的文件';

  @override
  String get gitPushEllipsisCommand => '推送…';

  @override
  String get gitOperationRebasing => '正在变基';

  @override
  String get gitOperationMerging => '正在合并';

  @override
  String get gitOperationCherryPicking => '正在 Cherry-pick';

  @override
  String get gitOperationReverting => '正在还原';

  @override
  String gitOperationConflicts(int count) {
    return '还剩 $count 个冲突';
  }

  @override
  String get gitOperationResolved => '冲突已解决';

  @override
  String get gitOperationContinue => '继续';

  @override
  String get gitOperationSkip => '跳过';

  @override
  String get gitOperationAbort => '中止';

  @override
  String gitOperationAbortConfirm(String what) {
    return '中止？$what会停下，已经做的会撤销。';
  }

  @override
  String get gitConflictAcceptCurrent => '采用当前的（Ours）';

  @override
  String get gitConflictAcceptIncoming => '采用传入的（Theirs）';

  @override
  String get gitConflictMerge => '合并…';

  @override
  String gitMergeTitle(String path) {
    return '合并 $path 的修订';
  }

  @override
  String get gitMergeOurs => '当前的（Ours）';

  @override
  String get gitMergeResult => '结果';

  @override
  String get gitMergeTheirs => '传入的（Theirs）';

  @override
  String gitMergeConflictsLeft(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '还剩 $count 个冲突',
      zero: '冲突已全部解决',
    );
    return '$_temp0';
  }

  @override
  String gitMergeChangesApplied(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已应用 $count 处无冲突的更改',
      zero: '',
    );
    return '$_temp0';
  }

  @override
  String get gitMergePrevious => '上一个冲突';

  @override
  String get gitMergeNext => '下一个冲突';

  @override
  String get gitMergeApply => '应用';

  @override
  String get gitMergeAppend => '追加';

  @override
  String get gitMergeIgnore => '忽略';

  @override
  String get gitMergeAi => 'AI 合并';

  @override
  String get gitMergeAiAll => '用 AI 合并全部冲突';

  @override
  String gitMergeAiFailed(String error) {
    return 'AI 没能合并这个冲突：$error';
  }

  @override
  String get gitMergeAiNoAnswer => '回复里没有合并后的代码';

  @override
  String get gitMergeAcceptOurs => '采用当前的';

  @override
  String get gitMergeAcceptTheirs => '采用传入的';

  @override
  String gitMergeUnresolved(int count) {
    return '还有 $count 个冲突没解决。';
  }

  @override
  String get gitMergeUnresolvedDetail => '按现在的结果保存，并把文件标记为已解决？';

  @override
  String get gitMergeSaveAnyway => '保存并标记为已解决';

  @override
  String get gitMergeDiscard => '放弃这次合并的结果？';

  @override
  String get gitMergeDiscardButton => '放弃';

  @override
  String get gitDiffExcludeChange => '这处改动不提交';

  @override
  String get gitDiffIncludeChange => '提交这处改动';

  @override
  String get gitDiffExcludeLine => '这一行不提交';

  @override
  String get gitDiffIncludeLine => '提交这一行';

  @override
  String get gitChangelistActive => '当前';

  @override
  String get gitChangelistMoveTo => '移到其他变更列表';

  @override
  String get gitChangelistNew => '新建变更列表…';

  @override
  String get gitChangelistCreate => '新建';

  @override
  String get gitChangelistName => '变更列表名称';

  @override
  String get gitChangelistCommitOnly => '只提交这个变更列表';

  @override
  String get gitChangelistSetActive => '设为当前变更列表';

  @override
  String get gitChangelistRename => '重命名变更列表…';

  @override
  String get gitChangelistRenameButton => '重命名';

  @override
  String get gitChangelistDelete => '删除变更列表';

  @override
  String get gitStashChangesTitle => '暂存改动（Stash）';

  @override
  String gitStashFilesTitle(int count) {
    return '暂存 $count 个文件（Stash）';
  }

  @override
  String get gitStashButton => '暂存';

  @override
  String get gitStashMessage => '说明（可不填）';

  @override
  String get gitStashUntracked => '包含未跟踪的文件';

  @override
  String get gitStashBase => '基准';

  @override
  String get gitStashApply => '应用';

  @override
  String get gitStashPop => '应用并删除（Pop）';

  @override
  String get gitStashAsBranch => '取出为新分支…';

  @override
  String get gitStashCopyMessage => '复制说明';

  @override
  String get gitStashDrop => '删除…';

  @override
  String gitStashDropConfirm(String ref) {
    return '删除 $ref？';
  }

  @override
  String get gitStashDropButton => '删除';

  @override
  String get gitStashClear => '清空 Stash…';

  @override
  String get gitStashClearConfirm => '删除全部 Stash？';

  @override
  String get gitStashClearButton => '清空';

  @override
  String get gitStashNone => '没有 Stash';

  @override
  String get gitStashTab => 'Stash';

  @override
  String get gitCommitTab => '提交';

  @override
  String get gitCommitPanelFold => '折叠';

  @override
  String get gitCommitPanelUnfold => '展开';

  @override
  String get gitStashSelected => '暂存选中的文件…';

  @override
  String get gitCommitIgnored => '已忽略的文件';

  @override
  String get gitCommitShowIgnored => '显示已忽略的文件';

  @override
  String gitCommitLongSubject(int limit) {
    return '标题超过 $limit 个字符';
  }

  @override
  String get gitCommitNoBlankLine => '标题和正文之间要空一行';

  @override
  String get gitCommitMessageHistory => '提交信息历史 (Ctrl+M)';

  @override
  String get gitCommitNoMessageHistory => '还没有提交信息';

  @override
  String get gitCommitOptions => '提交选项';

  @override
  String get gitCommitAuthor => '作者…';

  @override
  String gitCommitAuthorIs(String author) {
    return '作者：$author';
  }

  @override
  String get gitCommitAuthorReset => '使用配置的作者';

  @override
  String get gitCommitAuthorPlaceholder => '姓名 <邮箱>';

  @override
  String get gitCommitSignOff => '签名提交 (Sign-off)';

  @override
  String get gitCommitRunHooks => '运行 Git 钩子';

  @override
  String get gitCommitSignedOff => '已签名';

  @override
  String get gitCommitNoHooks => '跳过钩子';

  @override
  String get gitLogInteractiveRebase => '从这里开始交互式变基…';

  @override
  String gitRebaseTitle(int count, String base) {
    return '变基 $count 个提交（从 $base 开始）';
  }

  @override
  String get gitRebasePick => '保留';

  @override
  String get gitRebaseReword => '改信息';

  @override
  String get gitRebaseEdit => '编辑';

  @override
  String get gitRebaseSquash => '压缩';

  @override
  String get gitRebaseFixup => '修正';

  @override
  String get gitRebaseDrop => '丢弃';

  @override
  String get gitRebaseMoveUp => '上移 (Alt+↑)';

  @override
  String get gitRebaseMoveDown => '下移 (Alt+↓)';

  @override
  String get gitRebaseMessage => '提交信息';

  @override
  String get gitRebaseStart => '开始变基';

  @override
  String get gitRebaseNothingBelow => '保留下来的最早一个提交不能压缩或修正：它下面没有提交可以并入。';

  @override
  String get gitRebaseStopped => '变基已暂停：修改这个提交或解决冲突后，点「继续」。';

  @override
  String get gitRebaseCleanUpWithAi => '让 AI 整理';

  @override
  String get gitRebaseCleanUpWithAiDetail => '由模型建议哪些提交该修正、压缩、改信息；开始变基前你可以逐条检查';

  @override
  String get gitRebaseAiPlanning => '整理中…（点击停止）';

  @override
  String get gitRebaseAiNoPlan => '模型的回答不是这些提交的变基列表。';

  @override
  String gitRebaseAiFailed(String error) {
    return 'AI 整理失败：$error';
  }

  @override
  String gitTagPushTo(String remote) {
    return '推送标签到 $remote';
  }

  @override
  String gitTagDeleteOn(String remote) {
    return '删除 $remote 上的标签';
  }

  @override
  String gitTagDeleteOnConfirm(String name, String remote) {
    return '删除 $remote 上的标签 $name？';
  }

  @override
  String get gitRemotesManage => '管理远程仓库…';

  @override
  String get gitRemotesTitle => 'Git 远程仓库';

  @override
  String get gitRemotesNone => '没有远程仓库';

  @override
  String get gitRemoteAdd => '添加远程仓库';

  @override
  String get gitRemoteEdit => '编辑远程仓库';

  @override
  String get gitRemoteRemove => '移除';

  @override
  String get gitRemoteName => '名称';

  @override
  String get gitRemoteUrl => 'URL';

  @override
  String gitRemoteRemoveConfirm(String name) {
    return '移除远程仓库 $name？';
  }

  @override
  String get gitRemoteRemoveDetail => '它的远程分支会一起移除；服务器上的内容不受影响。';

  @override
  String get gitCloneTitle => '从版本控制获取';

  @override
  String get gitCloneUrl => 'URL';

  @override
  String get gitCloneDirectory => '目录';

  @override
  String get gitCloneBrowse => '浏览…';

  @override
  String get gitCloneButton => '克隆';

  @override
  String get gitCloning => '正在克隆…';

  @override
  String get gitCloneCommand => '克隆仓库…';

  @override
  String get gitAskAiCommit => '问 AI 这个提交';

  @override
  String gitAskAiCommitPrompt(String id, String subject) {
    return '解释提交 $id（“$subject”）：改了什么、为什么改，以及有没有看起来有风险的地方。可以用 `git show $id` 查看。';
  }

  @override
  String gitAskAiCommits(int count) {
    return '问 AI 这 $count 个提交';
  }

  @override
  String gitAskAiCommitsPrompt(String ids) {
    return '解释提交 $ids：它们合起来改了什么，以及有没有看起来有风险的地方。可以用 `git show` 查看。';
  }

  @override
  String get gitAskAiHunk => '问 AI 这处改动';

  @override
  String gitAskAiHunkPrompt(String path, int line, String change) {
    return '关于 $path 第 $line 行的这处改动：解释它做了什么，有没有问题。\n\n```diff\n$change\n```';
  }

  @override
  String get gitAskAiChanges => '问 AI 这些改动';

  @override
  String gitAskAiChangesPrompt(String paths) {
    return '审查我在 $paths 中还没提交的改动（`git diff HEAD -- $paths`）：说明它们做了什么，指出有问题的地方。';
  }

  @override
  String get gitAskAiConflicts => '让 AI 解决冲突';

  @override
  String gitAskAiConflictsPrompt(String paths) {
    return '解决 $paths 中的合并冲突：保留双方各自的意图，然后告诉我你是怎么取舍的。不要暂存或提交。';
  }

  @override
  String get gitLogFixup => '用勾选的改动修正 (Fixup)';

  @override
  String get compareWith => '比较';

  @override
  String get compareWithClipboard => '剪贴板';

  @override
  String compareWithClipboardLabel(String name) {
    return '$name（剪贴板 ↔ 文件）';
  }

  @override
  String get gitCompareWithBranch => '分支或标签…';

  @override
  String get gitCompareWithRevision => '某个版本…';

  @override
  String get gitCompareWithBranchPlaceholder => '选择要与文件比较的分支或标签';

  @override
  String get gitCompareWithRevisionPlaceholder => '选择要比较的文件版本';

  @override
  String gitCompareLabel(String name, String other) {
    return '$name（$other ↔ 工作区）';
  }

  @override
  String get explorerSelectForCompare => '选择以进行比较';

  @override
  String explorerCompareWithSelected(String name) {
    return '与“$name”比较';
  }

  @override
  String compareFoldersSame(String original, String modified) {
    return '“$original”和“$modified”的文件完全相同。';
  }

  @override
  String compareFoldersPick(String original, String modified) {
    return '“$original”和“$modified”不同的文件';
  }

  @override
  String compareFoldersOnlyIn(String name) {
    return '只在“$name”里';
  }

  @override
  String get compareFoldersModified => '有改动';

  @override
  String get compareWithLocalHistory => '本地历史…';

  @override
  String get localHistoryShow => '查看本地历史';

  @override
  String localHistoryNone(String name) {
    return '“$name”还没有本地历史：保存文件时才会记录。';
  }

  @override
  String localHistoryPick(String name) {
    return '选择“$name”的一个版本来比较';
  }

  @override
  String localHistoryLabel(String name, String time) {
    return '$name（本地历史，$time）';
  }

  @override
  String get explorerCompareSelected => '比较所选文件';

  @override
  String compareFilesLabel(String original, String modified) {
    return '$original ↔ $modified';
  }

  @override
  String get settingsSectionUsage => '调用统计';

  @override
  String get sidePanelUsage => '用量';

  @override
  String get ustatKeywords => '用量 统计 调用 token 缓存 看板 上游 模型 原始内容';

  @override
  String get ustatAll => '全部';

  @override
  String get ustatAgent => '代理';

  @override
  String get ustatKind => '类型';

  @override
  String get ustatModel => '模型';

  @override
  String get ustatUpstream => '上游';

  @override
  String get ustatConversation => '对话';

  @override
  String get ustatFailedOnly => '仅失败';

  @override
  String get ustatResetFilters => '重置筛选';

  @override
  String get ustatRefresh => '刷新';

  @override
  String get ustatUnpin => '回到完整时间范围';

  @override
  String get ustatRangeHour => '最近 1 小时';

  @override
  String get ustatRangeToday => '今天';

  @override
  String get ustatRangeDay => '最近 24 小时';

  @override
  String get ustatRangeWeek => '最近 7 天';

  @override
  String get ustatRangeMonth => '最近 30 天';

  @override
  String get ustatRangeQuarter => '最近 90 天';

  @override
  String get ustatRangeAll => '全部时间';

  @override
  String get ustatClassMain => '主代理';

  @override
  String get ustatClassSubagent => '子代理';

  @override
  String get ustatClassWorkflow => '工作流';

  @override
  String get ustatClassCompaction => '压缩';

  @override
  String get ustatClassAuxiliary => '辅助';

  @override
  String get ustatClassSideReply => '旁路回复';

  @override
  String get ustatMainAgent => '主代理';

  @override
  String get ustatPartSystem => '系统提示词';

  @override
  String get ustatPartTools => '工具定义';

  @override
  String get ustatPartUser => '用户消息';

  @override
  String get ustatPartAssistant => '模型回复';

  @override
  String get ustatPartThinking => '思考';

  @override
  String get ustatPartToolUse => '工具调用参数';

  @override
  String get ustatPartToolResult => '工具结果';

  @override
  String get ustatPartMedia => '图片与文件';

  @override
  String get ustatTokenInput => '输入';

  @override
  String get ustatTokenOutput => '输出';

  @override
  String get ustatTokenCacheRead => '缓存读取';

  @override
  String get ustatTokenCacheWrite => '缓存写入';

  @override
  String get ustatTokenReasoning => '推理';

  @override
  String get ustatTotalTokens => '总 token';

  @override
  String ustatTokensDetail(String input, String output) {
    return '输入 $input · 输出 $output';
  }

  @override
  String get ustatCalls => '调用次数';

  @override
  String ustatCallsDetail(String count) {
    return '发起工具调用 $count 次';
  }

  @override
  String get ustatCallsOk => '成功';

  @override
  String ustatCallsShort(int count) {
    return '$count 次';
  }

  @override
  String get ustatCacheHit => '缓存命中率';

  @override
  String ustatCacheDetail(String read, String written) {
    return '读 $read · 写 $written';
  }

  @override
  String get ustatCacheUnreported => '未回报';

  @override
  String get ustatFirstToken => '首字耗时';

  @override
  String ustatDurationDetail(String duration) {
    return '平均每次 $duration';
  }

  @override
  String get ustatSpeed => '输出速度';

  @override
  String ustatOutputDetail(String tokens) {
    return '共输出 $tokens';
  }

  @override
  String ustatReasoningDetail(String tokens) {
    return '其中推理 $tokens';
  }

  @override
  String get ustatErrors => '失败';

  @override
  String ustatErrorRate(String rate) {
    return '占 $rate';
  }

  @override
  String get ustatOverTime => '趋势';

  @override
  String get ustatMetricTokens => 'token';

  @override
  String get ustatMetricCalls => '调用';

  @override
  String get ustatMetricLatency => '延迟';

  @override
  String get ustatMetricSpeed => '速度';

  @override
  String get ustatByUpstream => '按上游';

  @override
  String get ustatByModel => '按模型';

  @override
  String get ustatByConversation => '按对话';

  @override
  String get ustatByTurn => '按轮次';

  @override
  String get ustatByTurnDetail => '你的每条消息及回答它的全部请求';

  @override
  String ustatTurnDetail(String duration, String peak) {
    return '$duration · 上下文最高 $peak';
  }

  @override
  String get ustatNoConversations => '没有可识别会话的请求';

  @override
  String get ustatTools => '工具占用';

  @override
  String get ustatToolsDetail => '工具结果带入上下文的 token（估算）、调用次数与运行时长';

  @override
  String get ustatToolSortTokens => '上下文';

  @override
  String get ustatToolSortCalls => '次数';

  @override
  String get ustatToolSortTime => '时长';

  @override
  String get ustatNoTools => '没有使用工具';

  @override
  String get ustatToolCalled => '调用';

  @override
  String get ustatToolResult => '结果';

  @override
  String ustatShowAll(int count) {
    return '显示全部 $count 项';
  }

  @override
  String get ustatShowLess => '收起';

  @override
  String get ustatContextGrowth => '上下文增长';

  @override
  String ustatContextNow(String tokens) {
    return '当前 $tokens';
  }

  @override
  String ustatContextPeak(String tokens) {
    return '峰值 $tokens';
  }

  @override
  String ustatCompactions(int count) {
    return '压缩 $count 次';
  }

  @override
  String ustatCompactedFrom(String tokens) {
    return '在 $tokens 时压缩';
  }

  @override
  String get ustatContextMakeup => '上下文组成';

  @override
  String get ustatRecentCalls => '最近调用';

  @override
  String get ustatCallsTitle => '调用记录';

  @override
  String ustatRecentCallsDetail(int count) {
    return '共 $count 次，最新在前';
  }

  @override
  String ustatShowMoreCalls(int count) {
    return '显示更多（还有 $count 条）';
  }

  @override
  String get ustatNoCalls => '没有调用';

  @override
  String get ustatCopyJson => '复制该调用的 JSON';

  @override
  String get ustatFieldTime => '时间';

  @override
  String get ustatFieldStatus => '状态';

  @override
  String get ustatFieldUpstream => '上游';

  @override
  String get ustatFieldModel => '模型';

  @override
  String get ustatFieldEffort => '推理强度';

  @override
  String get ustatFieldClass => '类型';

  @override
  String get ustatFieldSession => '会话';

  @override
  String get ustatFieldAgent => '代理';

  @override
  String get ustatFieldTask => '任务';

  @override
  String get ustatFieldAccount => '账号';

  @override
  String get ustatFieldUpstreamLatency => '上游响应';

  @override
  String get ustatCallAsking => '请求中';

  @override
  String get ustatCallAnswering => '输出中';

  @override
  String get ustatCallCancelled => '已取消';

  @override
  String get ustatFieldFirstToken => '首字';

  @override
  String get ustatFieldDuration => '总耗时';

  @override
  String get ustatFieldSpeed => '速度';

  @override
  String get ustatFieldMessages => '消息数';

  @override
  String get ustatFieldTools => '工具';

  @override
  String get ustatFieldBytes => '体积';

  @override
  String get ustatFieldCompacted => '压缩后首个请求';

  @override
  String get ustatFieldError => '错误';

  @override
  String get ustatEmptyTitle => '还没有调用记录';

  @override
  String get ustatEmptyDetail => '开始对话后，调用会显示在这里。';

  @override
  String get ustatEmptyFiltered => '没有符合筛选条件的调用';

  @override
  String get ustatConversationNew => '开始对话后显示用量';

  @override
  String get ustatConversationEmpty => '这个对话还没有调用记录';

  @override
  String get ustatConversationEmptyDetail =>
      '只统计使用自定义上游的对话：官方 Claude 不经过 BaoCode 的代理。';

  @override
  String get ustatRecordOff => '未开启调用统计';

  @override
  String get ustatTurnOn => '开启';

  @override
  String get ustatDataTitle => '数据';

  @override
  String get ustatDataDescription => '详细记录会占用空间：可以按需设置保留时长，随时清理不再需要的数据。';

  @override
  String get ustatRecord => '记录调用统计';

  @override
  String get ustatRecordDescription =>
      'Claude Code 自带模型的调用从它的输出读取；使用自定义上游的会话经过 BaoCode 的本地代理记录。对之后启动的会话生效。';

  @override
  String get ustatRecordOffDescription =>
      '开启后会记录每一次模型调用：token、缓存、耗时，按对话、子代理、工具细分。';

  @override
  String get ustatDetailed => '详细记录';

  @override
  String get ustatDetailedDescription => '同时记录每次请求的上下文组成和工具占用，占用更多空间。';

  @override
  String get ustatRetention => '保留时长';

  @override
  String get ustatRetentionDescription => '超过时长的数据会自动删除。';

  @override
  String ustatKeepDays(int days) {
    return '$days 天';
  }

  @override
  String get ustatKeepForever => '永久';

  @override
  String ustatSpace(String size) {
    return '已占用 $size';
  }

  @override
  String ustatSpaceDetail(int days, String oldest) {
    return '保存了 $days 天，最早 $oldest';
  }

  @override
  String get ustatSpaceEmpty => '暂无数据';

  @override
  String get ustatLoading => '正在读取调用记录…';

  @override
  String get ustatClearEllipsis => '清理…';

  @override
  String get ustatClear => '清理';

  @override
  String ustatClearOlderThan(int days) {
    return '只保留最近 $days 天';
  }

  @override
  String get ustatClearShown => '清理当前时间范围';

  @override
  String get ustatClearShownFiltered => '清理当前筛选出的数据';

  @override
  String get ustatClearAll => '全部清理';

  @override
  String ustatClearConfirm(String what) {
    return '$what？';
  }

  @override
  String get ustatClearDetail => '这些调用记录会从本机删除，无法恢复。';

  @override
  String get autoResetCreditsToggle => '自动使用重置卡';

  @override
  String get modelsUseCreditsAfterFiveHours => '五小时额度用尽后使用额外点数';

  @override
  String get modelsUseCreditsAfterFiveHoursDescription =>
      '五小时窗口已满但账号仍有额外点数且服务端允许请求时，本地继续选用该账号；仍遵守服务端拒绝和 429 冷却。';

  @override
  String modelsResetCredits(int count) {
    return '可重置 $count 次';
  }

  @override
  String modelsResetCreditsTitle(int count) {
    return '$count 张重置卡';
  }

  @override
  String get modelsResetCreditsDetail => '用掉一张，这个账号的额度窗口立即重新开始。';

  @override
  String modelsResetCreditExpires(String time) {
    return '$time 过期';
  }

  @override
  String get modelsResetCreditUse => '立即重置';

  @override
  String modelsResetCreditConfirm(String account) {
    return '用掉 $account 的一张重置卡？';
  }

  @override
  String get modelsResetCreditConfirmDetail =>
      '额度会立即重置，卡用掉后不能退回；现在还没用完的额度也就作废了。';

  @override
  String claudeResets(int count) {
    return '重置卡 $count 张';
  }

  @override
  String get claudeResetsTitle => 'Claude 重置卡';

  @override
  String get claudeResetsDetail =>
      'Anthropic 赠送。用掉一张，它列出的额度立即清零。有多张时要按 Anthropic 排好的顺序一张一张用。';

  @override
  String claudeResetClears(String windows) {
    return '清零：$windows';
  }

  @override
  String claudeResetWindowUsed(String window, int percent) {
    return '$window（已用 $percent%）';
  }

  @override
  String claudeResetWeeklyOf(String model) {
    return '$model 每周';
  }

  @override
  String get claudeResetNext => '现在可用';

  @override
  String get claudeResetQueued => '排在后面，用掉上面那张后才能用';

  @override
  String get claudeResetUse => '使用这张…';

  @override
  String get claudeResetConfirm => '用掉一张 Claude 重置卡？';

  @override
  String claudeResetConfirmDetail(String label, String windows) {
    return '「$label」会把 $windows 立即清零。卡用掉后不能退回，这些额度现在还没用完的部分也就作废了。';
  }

  @override
  String get claudeResetPaused => '已暂停';

  @override
  String claudeResetCooldown(String time) {
    return '$time 后可再用';
  }

  @override
  String claudeResetUnavailable(String reason) {
    return '现在不能使用（$reason）';
  }

  @override
  String get claudeResetSignedOut => 'Claude.ai 登录已过期，Claude Code 下次运行时会自动续上。';

  @override
  String claudeResetDone(String windows) {
    return '已重置：$windows';
  }

  @override
  String claudeResetNotDone(String reason) {
    return '没有重置：$reason';
  }

  @override
  String get claudeResetNotNext => '现在能用的换成了另一张，这次什么都没扣。刷新看看再用。';

  @override
  String get claudeResetNotLimited => '这张卡要等额度用满了才能用，这次什么都没扣。';

  @override
  String get claudeResetAlreadyUsed => '这张卡已经用过了，这次什么都没扣。';

  @override
  String get claudeResetCoolingDown => '刚用过一张，要稍等一会儿才能再用，这次什么都没扣。';

  @override
  String get claudeResetsRefresh => '刷新';

  @override
  String resetCreditsHint(int count) {
    return '有 $count 张重置卡将在一周内过期。建议按这个计划用 Codex 模型，额度用满后再重置，别让它们白白过期：';
  }

  @override
  String resetCreditsHintDay(String day, int count) {
    return '$day：重置 $count 次';
  }

  @override
  String resetCreditsHintBy(String time) {
    return '$time 前';
  }

  @override
  String get resetCreditsHintToday => '今天';

  @override
  String get resetCreditsHintTomorrow => '明天';

  @override
  String get resetCreditsHintAuto => '用尽时自动重置';

  @override
  String get resetCreditsHintLater => '知道了';

  @override
  String get ustatPartMemory => 'CLAUDE.md 与规则';

  @override
  String get ustatPartSkills => '技能';

  @override
  String get ustatPartMcp => 'MCP';

  @override
  String get ustatPartMessages => '对话消息';

  @override
  String ustatCacheHitShort(String rate) {
    return '缓存命中 $rate';
  }

  @override
  String get ustatCompactedAfter => '压缩后的第一次请求';

  @override
  String get ustatContextPickHint => '点击查看这次的上下文构成';

  @override
  String ustatRequests(int count) {
    return '$count 次请求';
  }

  @override
  String ustatRequestOf(int index, int count) {
    return '第 $index/$count 次';
  }

  @override
  String get ustatPreviousRequest => '上一次请求';

  @override
  String get ustatNextRequest => '下一次请求';

  @override
  String get ustatNoMakeup => '这次请求没有记录上下文构成（需要开启“详细记录”）。';

  @override
  String get ustatMakeupNoDetail => '这次请求记录于按工具、MCP、技能细分之前，之后的新请求才有细分。';

  @override
  String get ustatMakeupShapeMissing => '没有找到这次请求的工具与技能细分记录。';

  @override
  String ustatMcpTools(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个工具',
      zero: '仅说明',
    );
    return '$_temp0';
  }

  @override
  String get ustatMcpInstructions => '服务器说明';

  @override
  String get ustatSkillPlugin => '插件';

  @override
  String ustatToolInputs(String tokens) {
    return '参数 $tokens';
  }

  @override
  String get ustatSwitchedHint => '已同步到“设置 → 自定义”，之后的请求不再带上关闭的项。';

  @override
  String get ustatShowAuxiliary => '显示辅助请求';

  @override
  String get ustatShowAuxiliaryDescription =>
      '把 Claude Code 在对话之外发的请求（建议下一条提示、起标题、总结网页等）也算进图表和合计。不显示时照样记录。';

  @override
  String get ustatTrace => '原始内容';

  @override
  String get ustatTraceDescription =>
      '保存每次请求的原始内容：发往自定义上游时包含请求原文、发给上游的内容、上游返回与最终返回；Claude Code 自带模型仅保存它的返回。密钥会打码，占用空间较大，可在下方清理或按需关闭。';

  @override
  String get ustatTraceTitle => '原始内容';

  @override
  String get ustatTraceLoading => '读取中…';

  @override
  String get ustatTraceGone => '原始内容已被清理。';

  @override
  String get ustatTraceNone => '这一段没有内容（请求在此之前已结束）。';

  @override
  String get ustatTraceRequestBody => '请求体';

  @override
  String get ustatTraceRawResponse => '原始响应';

  @override
  String get ustatTraceToUpstream => '发往上游';

  @override
  String ustatTraceResponseHeaders(int count) {
    return '响应头 · $count';
  }

  @override
  String get ustatTraceAnswerOnly => 'Claude Code 输出的原样内容；发给官方的请求看不到';

  @override
  String ustatTraceTry(int n) {
    return '第 $n 次';
  }

  @override
  String get ustatTraceCopyAll => '复制全部';

  @override
  String get ustatTraceCopyBody => '复制';

  @override
  String ustatTraceHeaders(int count) {
    return '请求头 · $count';
  }

  @override
  String get ustatTraceRaw => '原文';

  @override
  String get ustatTraceFormatted => '格式化';

  @override
  String get ustatTraceEmpty => '空';

  @override
  String ustatTraceMore(String size) {
    return '显示更多（还有 $size）';
  }

  @override
  String get ustatTraceTruncated => '超过 2400 万字符的部分未保存';

  @override
  String ustatSpaceTraces(String size, int count) {
    return '；其中原始内容 $size（$count 条）';
  }

  @override
  String get ustatClearTraces => '仅清理原始内容';

  @override
  String get ustatClearTracesDetail => '调用记录保留，只删除本机保存的原始内容。';

  @override
  String get ustatColumnTotal => '合计';

  @override
  String get ustatColumnMix => '构成';

  @override
  String ustatDeferred(String size) {
    return '未加载，$size';
  }

  @override
  String get ustatSwitchedOff => '已关闭';

  @override
  String usageUntilCompaction(String tokens) {
    return '距自动压缩 $tokens';
  }

  @override
  String get usageAgentDefinition => '子代理';

  @override
  String get usageAttachments => '提醒与附件';

  @override
  String get ustatCost => '费用';

  @override
  String get ustatCostEstimated => '按当前价格估算';

  @override
  String ustatCostUnpriced(int count) {
    return '$count 次调用未定价';
  }

  @override
  String get ustatCostNoPrices => '未设置价格';

  @override
  String get ustatPrices => '模型价格';

  @override
  String get ustatPricesDetail =>
      '每百万 token 的价格。费用按当前价格计算，改价后之前的调用也按新价格算；设了生效日期的价格只算那天之后的调用。';

  @override
  String get ustatPricesAgentHint =>
      '可以让 BaoCode 帮你维护：在对话里说「查一下这些模型的最新价格并更新」，它会去上游官网的价格页核对后写到这里。';

  @override
  String get ustatPriceCurrency => '币种';

  @override
  String get ustatPriceAnyUpstream => '所有上游';

  @override
  String get ustatPriceSource => '价格来源';

  @override
  String ustatPriceUpdated(String when) {
    return '$when 更新';
  }

  @override
  String get ustatPriceClear => '清除价格';

  @override
  String get ustatPriceIncomplete => '输入和输出价格都要填';

  @override
  String get ustatPriceSpent => '这段时间';

  @override
  String get modelsAutoResetCreditsOff => '关闭';

  @override
  String get modelsAutoResetCreditsLong => '周 / 月额度用尽时';

  @override
  String get modelsAutoResetCreditsAny => '任一额度用尽时';

  @override
  String get modelsAutoResetCreditsOffDescription => '账号额度用尽后，等它自己重置。';

  @override
  String get modelsAutoResetCreditsLongDescription =>
      '周（或月）额度用尽时自动用一张重置卡接着用；5 小时额度用尽不用卡，几小时内会自己恢复。';

  @override
  String get modelsAutoResetCreditsAnyDescription =>
      '包括 5 小时额度在内，任一额度用尽就立即用卡接着用，卡会用得更快。';

  @override
  String get ustatQuota => 'Claude 订阅额度';

  @override
  String get ustatQuotaDetail => 'Claude Code 自带模型这段时间用掉了多少订阅额度，按每次调用后记下的额度计算。';

  @override
  String ustatNextResetAt(String value) {
    return '下次重置：$value';
  }

  @override
  String get ustatQuotaFiveHour => '5 小时额度';

  @override
  String get ustatQuotaWeek => '每周额度';

  @override
  String ustatQuotaWeekOf(String model) {
    return '每周 $model 额度';
  }

  @override
  String ustatQuotaUsed(String percent) {
    return '这段时间用掉 $percent';
  }

  @override
  String ustatQuotaPeak(String percent, int count) {
    return '这段时间最高 $percent · 重置 $count 次';
  }

  @override
  String ustatQuotaPerPercent(String tokens) {
    return '每 1% 周额度 ≈ $tokens token';
  }

  @override
  String ustatQuotaPerPercentCost(String cost) {
    return '按 API 价约 $cost';
  }

  @override
  String ustatCacheSaved(String amount) {
    return '省 $amount';
  }

  @override
  String ustatCostIn(String currency) {
    return '只计 $currency，其他币种见总计';
  }

  @override
  String get ustatPriceClaudeDefault =>
      'Claude Code 自带模型没填价格时按 Anthropic API 价折算，即输入框里的灰色数字。';

  @override
  String ustatPriceRuleTiers(int count) {
    return '按上下文长度分 $count 档';
  }

  @override
  String get ustatPriceRuleSchedule => '峰谷时段';

  @override
  String ustatPriceRuleFast(String factor) {
    return '快速模式 ×$factor';
  }

  @override
  String get ustatPriceRuleServiceTiers => '按服务档位';

  @override
  String get ustatPriceRuleGeo => '按区域';

  @override
  String ustatPriceRulePerCall(String amount) {
    return '每次 $amount';
  }

  @override
  String get ustatPriceRuleTools => '工具按次计费';

  @override
  String ustatPriceRuleVersions(int count) {
    return '$count 个按日期生效的价格';
  }

  @override
  String ustatPriceRuleRate(String factor) {
    return '上游倍率 ×$factor';
  }

  @override
  String ustatPriceRuleTime(String factor) {
    return '时段 ×$factor';
  }

  @override
  String ustatPriceRuleFees(String amount) {
    return '费用 $amount';
  }

  @override
  String get ustatFees => '按次费用';

  @override
  String get ustatPricedBy => '计价依据';

  @override
  String get ustatUpstreamRates => '上游倍率';

  @override
  String get ustatUpstreamRatesDetail => '这些上游里没有单独设价的模型，按别处同名模型的价格乘以倍率计算。';

  @override
  String get ustatUpstreamRateClear => '清除倍率';

  @override
  String get ustatContextUnpickHint => '再次点击取消选中，回到当前上下文';

  @override
  String get localRunTitle => '在本机执行';

  @override
  String localRunReason(String host, String system) {
    return '$host 上的 agent 要在你的电脑（$system）上执行这条命令，不是在 $host 上执行。';
  }

  @override
  String localRunAlways(String host) {
    return '这台主机一直允许';
  }

  @override
  String get remoteLocalAccess => '允许远程 agent 操作本机';

  @override
  String get remoteLocalAccessDetail =>
      '这些主机上的 agent 可以在本机执行命令（每次都会问你）、在两边之间传文件、转发端口。';

  @override
  String get remoteLocalAccessNoAsking => '命令直接执行，不再询问';

  @override
  String get remoteLocalAccessAskAgain => '改回每次询问';

  @override
  String get remoteShareUserSkillsGroup => '技能';

  @override
  String get remoteShareUserSkills => '共享本机用户级 Skills';

  @override
  String get remoteShareUserSkillsDetail =>
      '将本机的用户级 skills（~/.claude/skills）映射到远端临时目录供 SSH 内核使用，不改动远端原有配置。若远端已有同名 skill，优先保留远端版本。';

  @override
  String get remoteBuiltinModels => '显示远端 Claude Code 模型';

  @override
  String get remoteBuiltinModelsDetail =>
      '服务器使用 Claude Code CLI 内核时，在模型选择器中显示服务器自带的 Claude Code 模型分组。关闭后仅保留“设置 → 模型”中的上游与插件模型，但仍继续通过服务器上的 Claude Code CLI 运行。';

  @override
  String get remoteBuiltinModelsBuiltinCoreHint => '当前使用内置内核，本就不展示服务端模型。';

  @override
  String get sidePanelPorts => '端口';

  @override
  String portsEmpty(String host) {
    return '还没有转发的端口。$host 上的服务打印出 http://localhost 地址时，会自动转发到本机。';
  }

  @override
  String get portsAdd => '转发端口';

  @override
  String get portsCopy => '复制地址';

  @override
  String get portsOpen => '在浏览器打开';

  @override
  String get portsStop => '停止转发';

  @override
  String portsHostToHere(String host) {
    return '$host → 本机';
  }

  @override
  String portsHereToHost(String host) {
    return '本机 → $host';
  }

  @override
  String get portsAuto => '自动';

  @override
  String get portsPort => '端口';

  @override
  String get portsListen => '监听端口（可选）';

  @override
  String get portsForward => '转发';

  @override
  String portsCopied(String address) {
    return '已复制 $address';
  }

  @override
  String branchBarFolder(String path) {
    return '$path\n点击复制路径';
  }

  @override
  String get branchBarPathCopied => '已复制路径';

  @override
  String get rewindFilesTitle => '撤回这条消息之后的文件改动？';

  @override
  String rewindFilesChanged(int count) {
    return '这条消息之后，Agent 改了 $count 个文件：';
  }

  @override
  String rewindFilesMore(int count) {
    return '……还有 $count 个';
  }

  @override
  String rewindFilesMerged(int count) {
    return '其中 $count 个后来在别处也改过，那些改动会保留。';
  }

  @override
  String rewindFilesConflicts(int count) {
    return '$count 个文件无法自动撤回，会保持不变：';
  }

  @override
  String get rewindFilesCommands => '命令（Bash）做的改动没有记录，不会撤回。';

  @override
  String get rewindFilesRevert => '撤回并发送';

  @override
  String get rewindFilesKeep => '保留改动并发送';

  @override
  String get rewindFilesRemember => '记住我的选择';

  @override
  String get chatRewindToMessage => '回退到此处';

  @override
  String get rewindHereConfirmTitle => '回退到此处？';

  @override
  String get rewindHereConfirmDetail => '这条消息及之后的对话会被丢弃，消息会回到输入框，不会自动发送。';

  @override
  String get rewindHereRevertFiles => '这条消息之后的文件改动会一并撤回。';

  @override
  String get rewindHereKeepFiles => '这条消息之后的文件改动会保留。';

  @override
  String get rewindHereFailed => '无法回退到这条消息。';

  @override
  String get generalSettingsRewindFiles => '修改历史消息';

  @override
  String get generalSettingsRewindFilesDescription =>
      '修改之前的消息并重新发送时，Agent 在那之后改过的文件怎么处理。命令（Bash）做的改动没有记录。仅支持 Claude Code 和 BaoCode Agent。';

  @override
  String get generalSettingsRewindAsk => '每次询问';

  @override
  String get generalSettingsRewindRevert => '撤回改动';

  @override
  String get generalSettingsRewindKeep => '保留改动';

  @override
  String get generalSettingsAutoKeepChanges => '永久接受文件更改';

  @override
  String get generalSettingsAutoKeepChangesDescription =>
      '自动保留智能体的文件更改，不再显示更改列表和保留/撤销确认。修改历史消息时仍可撤回文件。';

  @override
  String get settingsTransferTitle => '迁移到另一台电脑';

  @override
  String get settingsTransferDescription => '把设置、快捷键和上游（含模型）导出成一个文件，到另一台电脑上导入。';

  @override
  String get settingsTransferLabel => '设置文件';

  @override
  String get settingsTransferExport => '导出…';

  @override
  String get settingsTransferImport => '导入…';

  @override
  String get settingsTransferExportQuestion => '导出设置？';

  @override
  String get settingsTransferExportDetail =>
      '设置、快捷键和上游都会写进文件。上游的 API Key 只有勾选下面一项才会带上，而且是明文，所以文件别给别人，导入后就删掉。';

  @override
  String get settingsTransferWithKeys => '包含上游的 API Key';

  @override
  String settingsTransferExported(String path) {
    return '已导出到 $path';
  }

  @override
  String settingsTransferImportQuestion(String file) {
    return '导入 $file 里的设置？';
  }

  @override
  String get settingsTransferImportDetail =>
      '文件里的设置、快捷键和上游会替换现有的；文件里没有的设置保持不变。';

  @override
  String get settingsTransferImported => '已导入。部分设置要重启 BaoCode 后生效。';

  @override
  String get settingsTransferNotAFile => '这不是 BaoCode 导出的设置文件。';

  @override
  String settingsTransferFailed(String error) {
    return '没能完成：$error';
  }

  @override
  String get generalSettingsSessionTools => 'Agent 可以统筹其他对话';

  @override
  String get generalSettingsSessionToolsDescription =>
      'Agent 能列出你的其他对话、在不唤醒的情况下查看进展、开新对话或给已有对话派活（需要时放进单独的 worktree），对方做完、出错或等你回答时会自动回报；也能停下它们、查看改了哪些文件。适合用一个对话统筹其他对话。关掉后 Agent 看不到也不能操作其他对话，已派出的也不再回报。';

  @override
  String get generalSettingsCommandLine => '命令行';

  @override
  String get baoBashRecommended => 'BaoCode Bash（推荐）';

  @override
  String get baoBashDescription =>
      '让智能体在 Windows 上用上完整的 bash：自带 rg、grep、sed、awk、find、jq、tar 等八十多个常用命令，不需要装 Git for Windows；C:\\ 和 /c/ 两种路径都认。内置内核和 Claude Code 内核都会用它运行命令。';

  @override
  String get baoBashNotInstalled => '还没安装。';

  @override
  String baoBashInstalled(String version) {
    return '已安装 $version。';
  }

  @override
  String baoBashUpdateAvailable(String version) {
    return '有新版本 $version。';
  }

  @override
  String baoBashDownloading(int percent) {
    return '正在下载… $percent%';
  }

  @override
  String get baoBashInstall => '安装';

  @override
  String baoBashInstallSize(String size) {
    return '安装（$size）';
  }

  @override
  String get baoBashUpdate => '更新';

  @override
  String get baoBashUninstall => '卸载';

  @override
  String baoBashFailed(String error) {
    return '安装失败：$error';
  }

  @override
  String get baoBashNoticeTitle => '在 Windows 上，推荐安装 BaoCode Bash';

  @override
  String get baoBashNoticeBody =>
      '智能体运行命令会更稳。它自带 bash 和 rg、grep、sed、awk、find、jq、tar 等八十多个常用命令，不需要装 Git for Windows；C:\\ 和 /c/ 两种路径都认，不会再因为 cmd 和 PowerShell 写法不同而出错。';

  @override
  String get baoBashNoticeLater => '暂不';

  @override
  String get baoBashSource => '开源地址：';

  @override
  String get baoBashHintInstall => '安装并使用';

  @override
  String get commandLineShell => '运行命令的 Shell';

  @override
  String get commandLineShellDescription =>
      '智能体在 Windows 上用它运行命令。Claude Code CLI 内核只能用 bash：选了 cmd 或 PowerShell 时，它仍用 Git Bash。';

  @override
  String get commandLineShellCustom => '自定义…';

  @override
  String commandLineShellInUse(String path) {
    return '正在使用：$path';
  }

  @override
  String commandLineShellFallback(String shell, String path) {
    return '$shell 还不能用，命令暂时用 $path 运行。';
  }

  @override
  String get commandLineCustomPath => '自定义 Shell';

  @override
  String get commandLineCustomPathDescription =>
      '运行命令的程序：bash.exe、cmd.exe、powershell.exe 或 pwsh.exe。';

  @override
  String remoteBrowserFolderTitle(String host) {
    return '在 $host 上打开文件夹';
  }

  @override
  String remoteBrowserFileTitle(String host) {
    return '在 $host 上打开文件';
  }

  @override
  String get remoteBrowserPlaces => '位置';

  @override
  String get remoteBrowserRecent => '最近位置';

  @override
  String get remoteBrowserHome => '主目录';

  @override
  String get remoteBrowserThisPc => '此电脑';

  @override
  String get remoteBrowserRoot => '根目录';

  @override
  String remoteBrowserLocalDisk(String drive) {
    return '本地磁盘 ($drive)';
  }

  @override
  String get remoteBrowserBack => '后退';

  @override
  String get remoteBrowserForward => '前进';

  @override
  String get remoteBrowserRefresh => '刷新';

  @override
  String get remoteBrowserFilter => '筛选';

  @override
  String get remoteBrowserView => '显示选项';

  @override
  String get remoteBrowserShowHidden => '隐藏的项目';

  @override
  String get remoteBrowserShowSystem => '受保护的操作系统文件';

  @override
  String get remoteBrowserNewFolder => '新建文件夹';

  @override
  String get remoteBrowserOpen => '打开';

  @override
  String get remoteBrowserEmpty => '这个文件夹是空的。';

  @override
  String get remoteBrowserNoFolders => '这里没有文件夹。';

  @override
  String remoteBrowserNoMatch(String filter) {
    return '没有与“$filter”匹配的项目。';
  }

  @override
  String remoteBrowserHiddenCount(int count) {
    return '$count 个隐藏的项目';
  }

  @override
  String get remoteBrowserShowHiddenNow => '显示';

  @override
  String get remoteBrowserEditPath => '前往路径';

  @override
  String get remoteBrowserPathPlaceholder => '输入路径，如 ~/code、/srv/app、D:\\work';

  @override
  String remoteBrowserNotFound(String path) {
    return '找不到 $path。';
  }

  @override
  String remoteBrowserNotFolder(String path) {
    return '$path 是文件，不是文件夹。';
  }

  @override
  String remoteBrowserMakeFailed(String error) {
    return '无法新建文件夹：$error';
  }

  @override
  String get remoteBrowserFolderAction => '打开文件夹';

  @override
  String get remoteBrowserFileAction => '打开文件';

  @override
  String remoteBrowserSaveTitle(String host) {
    return '保存到 $host';
  }

  @override
  String get remoteBrowserSaveAction => '另存为';

  @override
  String get remoteBrowserSaveName => '保存为：';

  @override
  String get remoteBrowserSave => '保存';

  @override
  String remoteBrowserReplace(String name) {
    return '“$name”已存在，要替换它吗？';
  }

  @override
  String get tailStart => '实时追踪(tail -f)';

  @override
  String get tailStop => '停止实时追踪(tail -f)';

  @override
  String get tailSaveFirst => '请先保存更改后再开启实时追踪';

  @override
  String get tailResume => '滚动到底部并继续追踪';

  @override
  String get cmdToggleTail => '切换实时追踪(tail -f)';

  @override
  String get tailReadOnlyHint => '实时追踪(tail -f)中为只读，关闭追踪后可编辑';

  @override
  String get mobileRemoteScreen => '远程屏幕与控制';

  @override
  String get mobileRemoteScreenDescription =>
      '通过端到端加密通道，在已配对的手机上实时查看或操作这台电脑的屏幕。';

  @override
  String get mobileScreenAllowView => '允许已配对设备查看屏幕';

  @override
  String get mobileScreenAllowViewDescription =>
      '允许已配对的手机实时查看这台电脑的屏幕。查看期间顶部会显示状态提示条，可随时停止。';

  @override
  String get mobileScreenAllowControl => '允许远程操作键鼠';

  @override
  String get mobileScreenAllowControlDescription =>
      '允许已配对的手机在电脑上移动光标、点击、滚动和输入文字。';

  @override
  String get mobileScreenPermissionScreen => '屏幕录制权限';

  @override
  String get mobileScreenPermissionScreenMissing => 'macOS 需要此权限才能采集并传输屏幕画面。';

  @override
  String get mobileScreenPermissionInput => '辅助功能权限';

  @override
  String get mobileScreenPermissionInputMissing => 'macOS 需要此权限才能远程操控鼠标和键盘。';

  @override
  String get mobileScreenPermissionGranted => '已授权';

  @override
  String get mobileScreenVirtualDisplay => '无显示器自动虚拟屏';

  @override
  String get mobileScreenVirtualDisplayDescription =>
      '当这台 Windows 电脑未连接物理显示器时自动启用虚拟屏，远程查看结束后自动关闭。';

  @override
  String get mobileScreenVirtualDisplayInstall => '安装驱动';

  @override
  String get mobileScreenVirtualDisplayInstalling => '安装中…';

  @override
  String get mobileScreenVirtualDisplayRepair => '修复服务';

  @override
  String get mobileScreenVirtualDisplayUninstall => '卸载';

  @override
  String get mobileScreenVirtualDisplayUninstalling => '卸载中…';

  @override
  String get mobileScreenVirtualDisplayActive => '运行中';

  @override
  String get mobileScreenVirtualDisplayStandby => '待机中';

  @override
  String mobileScreenVirtualDisplayError(String error) {
    return '虚拟显示器操作失败：$error';
  }

  @override
  String get mobileScreenOpenSettings => '前往系统设置';

  @override
  String get mobileScreenRefreshPermissions => '刷新权限状态';

  @override
  String mobileScreenBannerViewing(String device) {
    return '$device 正在查看此屏幕';
  }

  @override
  String mobileScreenBannerViewingDisplay(String device, String display) {
    return '$device 正在查看「$display」';
  }

  @override
  String mobileScreenBannerControlling(String device) {
    return '$device 正在控制这台电脑';
  }

  @override
  String mobileScreenBannerControllingDisplay(String device, String display) {
    return '$device 正在控制「$display」';
  }

  @override
  String get mobileScreenBannerStop => '停止';

  @override
  String get mobileScreenBannerStopTooltip => '立即断开远程屏幕连接';

  @override
  String get mobileScreenDefaultDevice => '手机';

  @override
  String get mobileScreenPrivacy => '远程隐私屏';

  @override
  String get mobileScreenPrivacyDescription =>
      '远程查看或控制时自动遮蔽本地物理显示器，手机端仍可正常查看真实桌面。本地连续按 3 次 Esc 或 Ctrl+Option+P（Windows 为 Ctrl+Alt+P）可随时退出。';

  @override
  String get mobileScreenPrivacyUnsupported =>
      '当前系统不支持隐私屏（需要 macOS 12.3+ 或 Windows 10 2004+）。';

  @override
  String get mobileScreenPrivacyVisual => '隐私屏画面';

  @override
  String get mobileScreenPrivacyVisualDescription =>
      '支持默认暗色幕布、自定义图片/HTML，或由 AI / Agent 直接生成画面。';

  @override
  String get mobileScreenPrivacyModeBuiltin => '默认幕布';

  @override
  String get mobileScreenPrivacyModeImage => '自定义图片';

  @override
  String get mobileScreenPrivacyModeHtml => '自定义网页画面';

  @override
  String get mobileScreenPrivacyPickFile => '选择画面';

  @override
  String get mobileScreenPrivacyGenerate => 'AI 生成';

  @override
  String get mobileScreenPrivacyGenerating => '生成中…';

  @override
  String get mobileScreenPrivacyGeneratePlaceholder =>
      '描述想要的隐私屏画面，例如：极简暗黑星空、安静的深夜书桌…';

  @override
  String get mobileScreenPrivacyGenerateNoModel =>
      '未在「设置 → 模型」中启用生图模型。可先启用生图模型，或直接在聊天中让 Agent 生成画面。';

  @override
  String get mobileScreenPrivacyPreview => '预览';

  @override
  String get mobileScreenPrivacyReset => '恢复默认';

  @override
  String get mobileScreenPrivacyFitCover => '铺满屏幕';

  @override
  String get mobileScreenPrivacyFitContain => '完整显示';

  @override
  String get mobileScreenPrivacyBannerOn => '隐私屏已开';

  @override
  String get mobileScreenPrivacyBannerOff => '开启隐私屏';

  @override
  String get mobileScreenPrivacyBannerTooltip => '切换本地隐私屏';

  @override
  String get mobileScreenPrivacyOverlayTitle => '隐私屏已开启';

  @override
  String get mobileScreenPrivacyOverlaySubtitle => '正在远程访问此电脑，本地画面已隐藏';

  @override
  String get mobileScreenPrivacyOverlayHintMac =>
      '连续按 3 次 Esc 或 Ctrl+Option+P 退出隐私屏';

  @override
  String get mobileScreenPrivacyOverlayHintWin =>
      '连续按 3 次 Esc 或 Ctrl+Alt+P 退出隐私屏';

  @override
  String get mobileScreenPrivacyOverlayPreviewHint => '点击任意位置或按 Esc 关闭预览';

  @override
  String get remoteHostDialogTitle => '打开远程项目';

  @override
  String get remoteHostDialogSubtitle => '选择已有服务器，或新增 SSH 连接';

  @override
  String get remoteFileHostDialogTitle => '打开远程文件';

  @override
  String get remoteFileHostDialogSubtitle => '选择主机以浏览其文件';

  @override
  String get remoteHostSearchPlaceholder => '筛选主机，或直接输入 user@host[:port]';

  @override
  String get remoteNoMatchingHosts => '没有匹配的主机';

  @override
  String get remoteDirectConnectSubtitle => '直接通过 SSH 连接';

  @override
  String get remoteClearSearch => '清空';

  @override
  String get terminalCopyOnSelectionSetting => '终端选中时自动复制';

  @override
  String get terminalCopyOnSelectionSettingDescription => '在终端中选中文本时自动复制到剪贴板。';

  @override
  String get termCopyOnSelection => '选中时自动复制';

  @override
  String get wbSelectEncoding => '选择编码';

  @override
  String get cmdChangeEncoding => '更改文件编码';

  @override
  String get encodingSelectAction => '选择操作';

  @override
  String get encodingReopenWith => '通过编码重新打开';

  @override
  String get encodingReopenWithDescription => '使用指定编码重新打开当前文件';

  @override
  String get encodingSaveWith => '通过编码保存';

  @override
  String get encodingSaveWithDescription => '使用指定编码保存当前文件';

  @override
  String get encodingSelectToReopen => '选择用于重新打开文件的编码';

  @override
  String get encodingSelectToSave => '选择用于保存文件的编码';

  @override
  String get encodingAutoDetect => '自动检测';

  @override
  String get encodingGuessed => '从内容推测';

  @override
  String get encodingDirtyReopenTitle => '通过编码重新打开';

  @override
  String get encodingDirtyReopenMessage => '此文件有未保存的更改。使用其他编码重新打开将放弃这些更改。';

  @override
  String get encodingDiscardAndReopen => '放弃并重新打开';

  @override
  String get generalSettingsFileEncoding => '默认文件编码';

  @override
  String get generalSettingsFileEncodingDescription =>
      '读写文件时使用的默认字符集编码（files.encoding）。';

  @override
  String generalSettingsFileEncodingLabel(String encoding) {
    return '默认文件编码：$encoding';
  }

  @override
  String get generalSettingsAutoGuessEncoding => '自动推测文件编码';

  @override
  String get generalSettingsAutoGuessEncodingDescription =>
      '打开非 UTF-8 文件时自动推测其字符集编码（如 GBK、Shift JIS、Big5 等）。';

  @override
  String get claudeSettingsGuardTitle => '检测到 Claude Code 配置被修改';

  @override
  String get claudeSettingsGuardLead =>
      '你的 Claude Code 配置文件中存在外部接管或覆盖项。直接修改该文件（或让第三方工具接管）会导致上下文大小、模型、思考强度等选项失效或异常。';

  @override
  String claudeSettingsGuardSourceNote(String source) {
    return '疑似由 $source 写入。请通过 BaoCode 的「设置 → 模型」统一管理上游，避免修改 Claude Code 原生配置文件。';
  }

  @override
  String get claudeSettingsGuardGuidance =>
      '建议不要直接修改 Claude Code 配置文件，改在 BaoCode 的「设置 → 模型」中添加和切换自定义上游。';

  @override
  String get claudeSettingsGuardBackupNote =>
      '点击「恢复默认」会先将原文件备份为 settings.json.bak，并仅移除上述接管与覆盖项，保留插件、权限、钩子等其他设置。';

  @override
  String get claudeSettingsGuardKindGateway => '网关与鉴权接管';

  @override
  String get claudeSettingsGuardKindModel => '模型与选择器接管';

  @override
  String get claudeSettingsGuardKindBehavior => '上下文与思考覆盖';

  @override
  String get claudeSettingsGuardRestore => '恢复默认';

  @override
  String get claudeSettingsGuardOpenModels => '前往模型设置';

  @override
  String get claudeSettingsGuardIgnore => '暂不处理';

  @override
  String claudeSettingsGuardRestoreFailed(String error) {
    return '无法恢复默认配置：$error';
  }

  @override
  String claudeSettingsGuardBanner(int count) {
    return '检测到 ~/.claude/settings.json 中存在 $count 项外部接管或覆盖配置，可能干扰模型或上下文选择。';
  }

  @override
  String get claudeSettingsGuardReview => '查看并恢复';

  @override
  String get claudeSettingsGuardReviewEnv => '查看详情';

  @override
  String get claudeSettingsGuardEnvTitle => '本机 / 系统环境变量';

  @override
  String get claudeSettingsGuardEnvNote =>
      '以上变量来自系统或终端环境（如 Windows 用户/系统环境变量或 shell 配置文件），BaoCode 无法自动移除，请手动删除后重启 BaoCode。';

  @override
  String claudeSettingsGuardEnvBanner(int count) {
    return '检测到本机环境变量中存在 $count 项外部接管或覆盖配置，可能干扰 Claude Code 模型或上下文选择。';
  }

  @override
  String claudeSettingsGuardBannerBoth(int fileCount, int envCount) {
    return '检测到 ~/.claude/settings.json 中有 $fileCount 项、本机环境变量中有 $envCount 项外部接管或覆盖配置，可能干扰模型或上下文选择。';
  }

  @override
  String get remoteFilterConfig => 'Config';

  @override
  String remoteGitHostsCollapsed(int count) {
    return '$count 个 Git 主机已折叠';
  }

  @override
  String get remoteSourceConfig => '来自 ~/.ssh/config';

  @override
  String get remoteSourceWsl => 'WSL 子系统';

  @override
  String get remoteConfigManagedHint => '连接地址与登录凭据由 ~/.ssh/config 管理。';

  @override
  String get remoteWslHint => '直接连接本机 WSL 发行版，无需 SSH 凭据。';

  @override
  String get remoteOpenSshConfig => '打开 ~/.ssh/config';

  @override
  String get remoteDialogShortcutHint => '↑↓ 切换 · ↵ 连接';

  @override
  String get modelPickerBuiltin => '内置';

  @override
  String get modelPickerManagePlugins => '管理插件…';

  @override
  String get modelPickerDefaultModel => '默认';

  @override
  String get modelPickerLoadingModels => '正在加载模型…';

  @override
  String get modelPickerConfigurePlugin => '配置插件…';

  @override
  String get pluginsInstallButton => '安装插件';

  @override
  String get pluginsUnsupported => '插件仅在桌面端应用中可用。';

  @override
  String get pluginsSectionInstalled => '已安装';

  @override
  String get pluginsSectionExtensions => 'Claude Code 扩展';

  @override
  String get pluginsSectionAvailable => '可安装';

  @override
  String get pluginsEmptyInstalled => '尚未安装插件。';

  @override
  String get pluginsEmptyDetailTitle => '选择一个插件';

  @override
  String get pluginsEmptyDetailHint =>
      '从列表中选择一个插件进行查看或配置，或从 GitHub、npm 或本地文件夹安装。';

  @override
  String get pluginsCatalogLoading => '正在加载可安装插件…';

  @override
  String get pluginsCatalogEmpty => '暂无可安装的插件。';

  @override
  String get pluginsNoMatches => '没有匹配搜索条件的插件。';

  @override
  String get pluginsSourceOfficial => '官方';

  @override
  String get pluginsSourceGitHub => 'GitHub';

  @override
  String get pluginsSourceNpm => 'npm';

  @override
  String get pluginsSourceLocalLink => '本地链接';

  @override
  String get pluginsSourceLocal => '本地';

  @override
  String get pluginsCliReady => '就绪';

  @override
  String get pluginsCliNotFound => '未找到 CLI';

  @override
  String get pluginsCliSectionHeading => 'CLI 状态与设置';

  @override
  String get pluginsCliInstallLabel => '安装命令';

  @override
  String pluginsCliExecutable(String path) {
    return '可执行文件：$path';
  }

  @override
  String get pluginsCliOpenHomepage => '打开主页';

  @override
  String get pluginsCliLoginHintLabel => '登录提示';

  @override
  String get pluginsHealthReady => '正常';

  @override
  String get pluginsHealthStarting => '启动中';

  @override
  String get pluginsHealthIdle => '空闲';

  @override
  String get pluginsHealthFailed => '异常';

  @override
  String pluginsToggleSemantic(String name) {
    return '启用 $name';
  }

  @override
  String get pluginsConfigHeading => '配置';

  @override
  String get pluginsConfigSaved => '已保存';

  @override
  String pluginsConfigInvalidNumber(String field) {
    return '$field 必须是有效的数字。';
  }

  @override
  String get pluginsConfigSelectPlaceholder => '请选择…';

  @override
  String get pluginsSecretSavedPlaceholder => '已保存 — 留空则保持不变';

  @override
  String get pluginsSecretClearedHint => '保存后将清除';

  @override
  String get pluginsSecretClear => '清除';

  @override
  String get pluginsActionCheckStatus => '检查状态';

  @override
  String get pluginsActionCheckingStatus => '正在检查状态…';

  @override
  String get pluginsActionReload => '重载';

  @override
  String get pluginsActionReloading => '正在重载…';

  @override
  String get pluginsActionUpdate => '更新';

  @override
  String get pluginsActionUpdating => '正在更新…';

  @override
  String get pluginsActionLogs => '日志';

  @override
  String get pluginsActionUninstall => '卸载';

  @override
  String get pluginsActionUninstalling => '正在卸载…';

  @override
  String get pluginsCopied => '已复制';

  @override
  String get pluginsProtocolAcp => 'ACP';

  @override
  String get pluginsProtocolNative => '原生';

  @override
  String get pluginsCapabilitiesHeading => '能力';

  @override
  String get pluginsInstall => '安装';

  @override
  String get pluginsInstalling => '正在安装…';

  @override
  String get pluginsStageRuntime => '正在准备运行环境…';

  @override
  String get pluginsStageFetching => '正在下载插件…';

  @override
  String get pluginsStageExtracting => '正在解压文件…';

  @override
  String get pluginsStageDependencies => '正在安装依赖…';

  @override
  String get pluginsStageInstalling => '正在完成安装…';

  @override
  String get pluginsStageDone => '完成';

  @override
  String get pluginsRuntimeError => '无法准备插件运行环境。';

  @override
  String get pluginsErrorGeneric => '操作失败，请重试。';

  @override
  String get pluginsInstallDialogTitle => '安装插件';

  @override
  String get pluginsInstallSourceLabel => '插件来源';

  @override
  String get pluginsInstallSourcePlaceholder =>
      'github:owner/repo、npm:pkg 或 /path/to/plugin';

  @override
  String get pluginsInstallSourceHint =>
      '支持 GitHub URL（含 /tree/<ref>/<subdir>）、github:owner/repo[/subdir][#ref]、npm:package 以及本地文件夹。';

  @override
  String get pluginsInstallBrowseFolder => '选择文件夹…';

  @override
  String get pluginsConfigBrowseFile => '选择文件…';

  @override
  String pluginsInstallSourceSummary(String source) {
    return '来源：$source';
  }

  @override
  String get pluginsInstallLinkLocal => '链接本地文件夹（用于开发）';

  @override
  String get pluginsInstallUntrustedWarning =>
      '此插件将以你当前的用户权限在你的计算机上运行。已禁用自动安装脚本。请仅安装来自可信来源的插件。';

  @override
  String get pluginsInstallTrustCheckbox => '我信任此来源';

  @override
  String get pluginsInstallTrustAndInstall => '信任并安装';

  @override
  String pluginsLogsTitle(String name) {
    return '$name 日志';
  }

  @override
  String get pluginsLogsEmpty => '该插件暂无日志记录。';

  @override
  String pluginsUninstallTitle(String name) {
    return '卸载 $name？';
  }

  @override
  String pluginsUninstallBody(String name) {
    return '将移除 $name，若其进程正在运行则会先停止。';
  }

  @override
  String pluginsUninstallLinkedBody(String name) {
    return '将取消链接 $name，若其进程正在运行则会先停止。不会删除你磁盘上的源目录。';
  }

  @override
  String get pluginsUninstallDeleteData => '同时删除插件数据与已保存的设置';

  @override
  String get pluginsClose => '关闭插件';

  @override
  String get pluginsCreateWithChat => '在对话中创建';

  @override
  String get pluginsCreatePromptPlaceholder =>
      '(替换成你要实现的插件具体名称，最好附上本机安装路径或运行方式)';

  @override
  String pluginsCreatePrompt(String target) {
    return '请实现 $target 插件\n\n你正在 BaoCode 内狗食开发这个插件（先读 `baocode-plugins` 技能）：\n1. 宿主源码参考：https://github.com/baocode-dev/baocode （按需查 `kernels/sdk`、`kernels/acp`、`kernels/plugins/antigravity`、`kernels/plugins/codex`、`lib/kernel/plugins` 核对协议与写法，只读不改宿主、不要整仓 clone）\n2. 能力对标官方 Antigravity 插件（`kernels/plugins/antigravity`）：目标 Agent/CLI 底层支持的每一项能力都要完整接入，拒绝只交最小可跑骨架——包括但不限于 Wire Protocol v2、流式输出与思考过程、工具调用与文件改动监听、权限与模式审批、模型/思考力度/斜杠命令、图片输入、MCP 桥接、上下文明细与 token 统计、无损跨插件交接、辅助标题/摘要、状态面板（`statusPanel`）与快捷操作（`actions`）、认证/多账号/配额、子代理/队列/远程支持；仅在底层明确不具备时如实省略，严禁虚标空壳 capability\n3. 产品图标：从 https://icon-sets.iconify.design 找贴合该产品的彩色 SVG 图标（优先 `thesvg-color` / `logos` / `selfhst`，调 `api.iconify.design` 拉取，保证 `viewBox` 完整、≤ 64 KB、`flutter_svg` 可渲染，深色背景看不清时补 `icon-dark.svg`）\n4. 跨平台：默认兼顾 macOS / Windows / Linux（路径探测、`.exe`、子进程 `windowsHide: true`），目标产品本身不支持的平台再在 `platforms` 里排除\n5. 真机狗食闭环：写完后必须走完 `plugin_validate` → `plugin_install(link: true)` → `plugin_check(refresh_models: true)`，有报错看 `plugin_logs` 修到在当前 BaoCode 里直接可用为止';
  }

  @override
  String get pluginsSearchPlaceholder => '搜索插件…';

  @override
  String get pluginsRemoteOnlyNote =>
      '当前显示此远程主机上的 Claude Code 扩展。Agent 插件仅在本机管理。';

  @override
  String get pluginsEmptyWelcomeTitle => '用插件扩展 BaoCode';

  @override
  String get pluginsEmptyWelcomeBody =>
      '从列表中选择一个插件进行查看或安装，也可以从 GitHub、npm 或本地文件夹安装，或在对话中创建你自己的插件。';

  @override
  String get pluginsSignIn => '登录';

  @override
  String get pluginsPromptConfirm => '确认';

  @override
  String get pluginsPromptShowSecret => '显示';

  @override
  String get pluginsPromptHideSecret => '隐藏';

  @override
  String pluginsPromptFormRequired(String field) {
    return '$field 为必填项。';
  }

  @override
  String pluginsPromptFormInvalidInteger(String field) {
    return '$field 必须是整数。';
  }

  @override
  String pluginsPromptFormNumberMin(String field, String min) {
    return '$field 不能小于 $min。';
  }

  @override
  String pluginsPromptFormNumberMax(String field, String max) {
    return '$field 不能大于 $max。';
  }

  @override
  String pluginsPromptFormNumberRange(String field, String min, String max) {
    return '$field 必须在 $min 到 $max 之间。';
  }

  @override
  String get pluginsStatusHeading => '状态';

  @override
  String get pluginsStatusLoading => '正在加载状态…';

  @override
  String get pluginsStatusEmpty => '暂无状态信息。';

  @override
  String pluginsStatusUpdatedAt(String time) {
    return '更新于 $time';
  }

  @override
  String get pluginsQuotaEmpty => '暂无用量数据。';

  @override
  String pluginsQuotaRemaining(int percent) {
    return '剩余 $percent%';
  }

  @override
  String pluginsQuotaResets(String time) {
    return '$time 重置';
  }

  @override
  String get pluginsActionsHeading => '操作';

  @override
  String get pluginsActionRunning => '正在执行…';

  @override
  String pluginsActionConfirmTitle(String action) {
    return '确认$action';
  }

  @override
  String get pluginsActionCancelled => '操作已取消。';

  @override
  String get pluginsActionFailed => '操作失败。';

  @override
  String get pluginsBundledHeading => '内置资源';

  @override
  String get pluginsBundledSkills => '技能';

  @override
  String pluginsBundledMcpServers(int count) {
    return '$count 个 MCP 服务器';
  }

  @override
  String get pluginsConfigOtherGroup => '常规';

  @override
  String get pluginsRemoteSupported => '支持远程';

  @override
  String get pluginsCapSwarm => '多 Agent 协作';

  @override
  String get pluginsCapSubagents => '子 Agent';

  @override
  String get pluginsCapQuota => '配额';

  @override
  String get pluginsCapAccounts => '多账号';

  @override
  String get pluginsAccountUse => '使用';

  @override
  String get pluginsAccountActive => '当前';

  @override
  String get pluginsAccountRenameTitle => '重命名账号';

  @override
  String get pluginsAccountRenamePlaceholder => '账号备注名';

  @override
  String get pluginsAccountMoveUp => '上移';

  @override
  String get pluginsAccountMoveDown => '下移';

  @override
  String pluginsAccountRemoveConfirm(String label) {
    return '确定移除账号「$label」吗？BaoCode 中保存的该账号凭据将被删除。';
  }

  @override
  String get pluginsCapAuxiliary => '辅助提示';

  @override
  String get pluginsCapRemote => '远程主机';

  @override
  String get pluginsCapAuth => '身份验证';

  @override
  String get pluginsCapActions => '操作';

  @override
  String get pluginsCapStatusPanel => '状态面板';

  @override
  String get pluginsCapSkills => '内置技能';

  @override
  String get pluginsCapMcpServers => '内置 MCP 服务器';

  @override
  String get pluginsCapClaudeStream => '流式透传';

  @override
  String get pluginsCapModel => '模型';

  @override
  String get pluginsCapMode => '模式';

  @override
  String get pluginsCapPermission => '权限';

  @override
  String get pluginsCapEffort => '推理强度';

  @override
  String get pluginsCapContextSize => '上下文长度';

  @override
  String get pluginsCapFast => '快速模式';

  @override
  String get pluginsCapCommands => '斜杠命令';

  @override
  String get pluginsCapSuggestFiles => '文件引用';

  @override
  String get pluginsCapContext => '上下文用量';

  @override
  String get pluginsCapUsage => '用量';

  @override
  String get pluginsCapUsageLimit => '用量限额';

  @override
  String get pluginsCapBackgroundTasks => '后台任务';

  @override
  String get pluginsCapQueue => '消息队列';

  @override
  String get pluginsCapRevertChanges => '撤销更改';

  @override
  String get pluginsCapWatchEdits => '文件编辑';

  @override
  String get pluginsCapRewind => '回退';

  @override
  String get pluginsCapFork => '分支会话';

  @override
  String get pluginsCapRename => '重命名会话';

  @override
  String get pluginsCapImages => '图片';

  @override
  String get pluginsCapLoadHistory => '会话历史';

  @override
  String get pluginsCapMcp => 'MCP 服务器';

  @override
  String get pluginsCapConfirmModelSwitch => '切换模型提示';

  @override
  String get pluginsCapModelFallback => '模型回退';

  @override
  String get pluginsCapStartPlans => '计划模式';

  @override
  String get pluginsCapCatalog => '会话列表';

  @override
  String get pluginsFilterAll => '全部';

  @override
  String get pluginsFilterEnabled => '已启用';

  @override
  String get pluginsFilterAvailable => '可安装';

  @override
  String get pluginsSectionEnabled => '已启用';

  @override
  String get pluginsEmptyEnabled => '暂无已启用的插件。';

  @override
  String get pluginsClearSearch => '清除搜索';

  @override
  String get pluginsCliPrerequisites => '前置条件';

  @override
  String get pluginsCliToolHeading => '命令行工具';

  @override
  String pluginsCliMissingTitle(String binary) {
    return '未检测到 $binary';
  }

  @override
  String get pluginsCliRecheck => '重新检测';

  @override
  String get pluginsCliSetupGuide => '安装与登录说明';

  @override
  String get pluginsAdvancedHeading => '高级选项';

  @override
  String pluginsAdvancedCount(int count) {
    return '$count 项';
  }

  @override
  String get pluginsMoreInfoHeading => '更多信息';

  @override
  String get pluginsInfoVersion => '版本';

  @override
  String get pluginsInfoSource => '来源';

  @override
  String get pluginsInfoHomepage => '主页';

  @override
  String get pluginsDefaultPathHint => '默认从 PATH 查找';

  @override
  String pluginsInstallSemantic(String name) {
    return '安装 $name';
  }

  @override
  String pluginsEnabledMissingCliToast(String name, String binary) {
    return '已启用 $name，尚未检测到 $binary';
  }

  @override
  String get pluginsToastConfigure => '去设置';

  @override
  String pluginsToastInstalled(String name) {
    return '已安装 $name';
  }

  @override
  String pluginsToastUninstalled(String name) {
    return '已卸载 $name';
  }

  @override
  String get pluginsSandboxDangerHint => '将允许智能体读写工作区外的任意文件并无限制执行命令。';

  @override
  String customizeSearchKind(String kind) {
    return '搜索$kind…';
  }

  @override
  String get customizeSaveIn => '保存位置';

  @override
  String get customizeReadOnlyShort => '只读';

  @override
  String get mcpConnectionHeading => '连接状态';

  @override
  String get mcpToolsHeading => '工具';

  @override
  String get stashResetFilters => '重置';

  @override
  String stashListHint(String modifier) {
    return '$modifier 点击多选 · 点击左侧图标快速完成 · 拖拽条目到输入框可引用';
  }

  @override
  String get orchestratorSavedModesHeading => '已保存的编排模式';

  @override
  String orchestratorSavedModesCount(int count) {
    return '$count 个';
  }

  @override
  String get orchestratorEditModeAction => '编辑';

  @override
  String get orchestratorEditModeTooltip => '在对话中调整此编排模式';

  @override
  String get orchestratorDeleteModeTooltip => '删除此编排模式';

  @override
  String orchestratorDeleteModeConfirm(String name) {
    return '删除编排模式「$name」？';
  }

  @override
  String get orchestratorDeleteModeDetail => '删除后无法撤销，不会影响已有对话记录。';

  @override
  String get orchestratorCreateModeAction => '新建编排模式…';

  @override
  String get orchestratorDesigningMode => '设计编排模式';

  @override
  String get orchestratorDesignPlaceholderEmpty =>
      '描述你想要的协作分工，或让 AI 结合当前项目给出方案…';

  @override
  String get orchestratorDesignPlaceholderRefine => '继续告诉 AI 怎么调整角色、模型或规则…';

  @override
  String get orchestratorWarRoomPlaceholder => '直接发消息给指挥官，或使用 @角色 向团队成员插话…';

  @override
  String get orchestratorTeamMembersLabel => '当前群成员：';

  @override
  String get orchestratorTeamBarHint => '点成员即可 @ 发言';

  @override
  String get orchestratorChimeInLabel => '插话给：';

  @override
  String get orchestratorCoordinatorName => '指挥官';

  @override
  String get orchestratorFallbackActive => '已替补接力';

  @override
  String get orchestratorExitDesignAction => '退出设计';

  @override
  String swarmStallUnanswered(String members, int seq) {
    return '蜂群停滞：$members 未响应 #$seq，全员互等中';
  }

  @override
  String swarmStallUnread(int count) {
    return '蜂群停滞：协调者有 $count 条未读消息，全员已休眠';
  }

  @override
  String swarmStallReported(int seq) {
    return '蜂群停滞：监控在 #$seq 报告停滞，等待推进';
  }

  @override
  String swarmStallMemberQuota(String member) {
    return '蜂群停滞：@$member 额度耗尽，需切换模型';
  }

  @override
  String swarmStallMemberFailed(String member) {
    return '蜂群停滞：@$member 执行出错，全员已停';
  }

  @override
  String get swarmStallResume => '唤醒继续';

  @override
  String get swarmStallDismiss => '忽略';

  @override
  String get orchestratorCoordinatorBlockedQuota => '指挥官已停止：额度受限';

  @override
  String orchestratorCoordinatorBlockedQuotaWithReset(String time) {
    return '指挥官已停止：额度受限（预计 $time恢复）';
  }

  @override
  String get orchestratorCoordinatorBlockedAuth => '指挥官已停止：登录失效或认证失败';

  @override
  String get orchestratorCoordinatorSwitchModel => '切换模型';

  @override
  String get orchestratorCoordinatorRetry => '重试';

  @override
  String get modelsDisplayNames => '模型显示名';

  @override
  String get modelsDisplayNamesDescription => '桌面端和手机端统一的模型显示名；留空时按默认规则自动精简。';

  @override
  String get modelsDisplayNamesEdit => '编辑';

  @override
  String modelsDisplayNamesCount(int count) {
    return '已自定义 $count 项';
  }

  @override
  String get modelsDisplayNamesSearch => '筛选模型…';

  @override
  String get modelsDisplayNamesCustomHeading => '自定义规则';

  @override
  String get modelsDisplayNamesAddRule => '添加规则';

  @override
  String get modelsDisplayNamesKeyPlaceholder => '模型 ID 或原名';

  @override
  String get modelsDisplayNamesValuePlaceholder => '显示名';

  @override
  String get modelsDisplayNamesResetAll => '全部重置';

  @override
  String get modelsDisplayNamesEmpty => '尚未发现模型，可在下方按模型 ID 或原名添加显示名规则。';

  @override
  String turnUsageBreakdownCost(String coordinator, String worker) {
    return '主控 $coordinator · Worker $worker';
  }

  @override
  String turnUsageBreakdownTokens(String coordinator, String worker) {
    return '主控 $coordinator · Worker $worker';
  }

  @override
  String turnUsageUnpriced(int count) {
    return '$count 次未定价';
  }

  @override
  String turnUsageUnclassified(String tokens) {
    return '未分类 $tokens';
  }

  @override
  String pluginsModelProxyTitle(String plugin) {
    return '允许「$plugin」使用应用模型？';
  }

  @override
  String get pluginsModelProxyDescription =>
      '请求经本地网关转发，上游 API Key 留在 BaoCode，不会交给插件。\n用量独立计入该插件，可随时在插件详情页撤销。';

  @override
  String get pluginsModelProxyDeny => '拒绝';

  @override
  String pluginsModelProxyAllow(int count) {
    return '允许所选 ($count)';
  }

  @override
  String get pluginsModelProxyHeading => '应用模型访问';

  @override
  String get pluginsModelProxyRevokeAll => '撤销全部';

  @override
  String get pluginsModelProxyFootnote =>
      '仅开启的服务商对插件可见，新增服务商默认不授权；用量在「设置 → 用量」按插件独立记录。';

  @override
  String get pluginsModelProxyEmpty => '暂无已启用的模型服务商';

  @override
  String pluginsModelProxyModelCount(int count) {
    return '$count 个模型';
  }

  @override
  String pluginsModelProxyAccountPool(String protocol, int count) {
    return '$protocol 账号池 · $count 个账号';
  }

  @override
  String get sidebarTags => '标签';

  @override
  String get sidebarAddTag => '添加标签…';

  @override
  String get sidebarNewTag => '新建标签…';

  @override
  String get sidebarEditTags => '编辑标签…';

  @override
  String get tagPickerTitle => '标签';

  @override
  String get tagPickerEditTitle => '编辑标签';

  @override
  String get tagPickerNameHint => '标签名（留空为纯色点）';

  @override
  String get tagPickerAdd => '添加';

  @override
  String get tagPickerClear => '清除';

  @override
  String get tagPickerEdit => '编辑';

  @override
  String get tagPickerExisting => '已有标签';

  @override
  String get tagPickerColorDot => '纯色点';

  @override
  String get tagPickerColorRed => '红色';

  @override
  String get tagPickerColorOrange => '橙色';

  @override
  String get tagPickerColorYellow => '黄色';

  @override
  String get tagPickerColorGreen => '绿色';

  @override
  String get tagPickerColorCyan => '青色';

  @override
  String get tagPickerColorBlue => '蓝色';

  @override
  String get tagPickerColorPurple => '紫色';

  @override
  String get tagPickerColorMagenta => '品红';

  @override
  String get tagPickerColorNeutral => '中性灰';

  @override
  String get cmdShowTodoTree => '显示待办树';

  @override
  String get todoTreeTitle => '待办树';

  @override
  String get todoTreeGroupByFile => '按文件分组';

  @override
  String get todoTreeGroupByTag => '按标签分组';

  @override
  String get todoTreeConfigureTags => '配置标签';

  @override
  String get todoTreeTagsLabel => '标签（逗号分隔）';

  @override
  String get todoTreeApplyTags => '应用标签';

  @override
  String get todoTreeResetTags => '恢复默认标签';

  @override
  String get todoTreeFilterPlaceholder => '筛选待办...';

  @override
  String get todoTreeClearFilter => '清除筛选';

  @override
  String get todoTreeEmpty => '未找到 TODO 注释。';

  @override
  String get todoTreeEmptyExcluded => '未找到 TODO 注释（已忽略部分文件或目录）。';

  @override
  String get todoTreeIgnore => '在待办树中忽略';

  @override
  String get todoTreeInclude => '在待办树中取消忽略';

  @override
  String todoTreeIgnoreFolder(String folder) {
    return '在待办树中忽略目录“$folder”';
  }

  @override
  String get todoTreeNoMatches => '没有匹配的 TODO 注释。';

  @override
  String get todoTreeLimitHit => '已达到结果上限';

  @override
  String todoTreeSummaryFiles(int items, int files) {
    return '$files 个文件中共 $items 项';
  }

  @override
  String todoTreeSummaryTags(int items, int tags) {
    return '$tags 个标签中共 $items 项';
  }

  @override
  String voiceModelDownloading(String model) {
    return '正在下载 $model…';
  }

  @override
  String voiceModelUnpacking(String model) {
    return '正在解压 $model…';
  }

  @override
  String voiceAutoDetectLanguage(String language) {
    return '自动检测 · $language';
  }

  @override
  String get voiceListening => '正在聆听…';

  @override
  String get voiceFinalizing => '正在整理…';

  @override
  String get voiceReleaseSpaceHint => '松开空格完成 · Esc 取消';

  @override
  String get voiceMicPermissionDenied => '麦克风权限被拒绝，请在系统隐私设置中允许 BaoCode 使用麦克风。';

  @override
  String get voiceNoMicDevice => '未检测到可用的麦克风设备。';

  @override
  String get voiceNoLinuxAudioBackend =>
      '未找到 Linux 录音工具，请安装 PipeWire (pw-record)、PulseAudio (parec) 或 ALSA (arecord)。';

  @override
  String voiceInputFailed(String error) {
    return '语音输入失败：$error';
  }

  @override
  String get sidebarTagFilterEmpty => '没有匹配所选标签的对话';

  @override
  String get sidebarTagFilterClear => '清除筛选';

  @override
  String get sidebarSchedules => '定时任务';

  @override
  String get schedulesClose => '关闭定时任务';

  @override
  String get schedulesFilterAll => '全部';

  @override
  String get schedulesFilterEnabled => '启用中';

  @override
  String get schedulesFilterPaused => '已暂停';

  @override
  String get schedulesSearchPlaceholder => '筛选定时任务…';

  @override
  String get schedulesNewButton => '新建任务';

  @override
  String get schedulesEmptyTitle => '暂无定时任务';

  @override
  String get schedulesEmptyBody =>
      '按循环 Cron 或一次性计划自动向会话发送提示词。可在此直接新建，或让 Agent 通过 baocode-schedule 创建。';

  @override
  String get schedulesNoMatches => '没有匹配的定时任务';

  @override
  String get schedulesClearFilters => '清除筛选';

  @override
  String get schedulesRunNow => '立即运行';

  @override
  String get schedulesEdit => '编辑';

  @override
  String get schedulesDelete => '删除';

  @override
  String schedulesToggleSemantic(String name) {
    return '切换定时任务 $name';
  }

  @override
  String get schedulesDeleteTitle => '删除定时任务';

  @override
  String schedulesDeleteConfirm(String name) {
    return '确定删除“$name”？此操作无法撤销。';
  }

  @override
  String get schedulesOpenSession => '打开绑定会话';

  @override
  String schedulesSessionMissing(String id) {
    return '会话不可用 ($id)';
  }

  @override
  String get schedulesTargetNewChat => '新建会话';

  @override
  String get schedulesTargetSession => '指定会话';

  @override
  String schedulesNextRun(String time) {
    return '下次 $time';
  }

  @override
  String schedulesLastRun(String time) {
    return '上次 $time';
  }

  @override
  String get schedulesDueSoon => '等待空闲执行';

  @override
  String get schedulesCompleted => '已完成';

  @override
  String schedulesRunCount(int count) {
    return '已运行 $count 次';
  }

  @override
  String schedulesRunCountCapped(int count, int max) {
    return '$count/$max 次';
  }

  @override
  String schedulesRunDelivered(String name) {
    return '已触发“$name”';
  }

  @override
  String get schedulesRunDeferred => '目标会话正忙，空闲后将自动执行';

  @override
  String schedulesRunFailed(String error) {
    return '触发失败：$error';
  }

  @override
  String get schedulesCannotResumeTooltip => '已完成或已过期，请编辑时间后重新启用';

  @override
  String get schedulesDetailPrompt => '提示词';

  @override
  String get schedulesDetailDirectory => '工作目录';

  @override
  String get schedulesDetailId => '任务 ID';

  @override
  String get schedulesDetailLastError => '最近错误';

  @override
  String get schedulesEditorCreateTitle => '新建定时任务';

  @override
  String get schedulesEditorEditTitle => '编辑定时任务';

  @override
  String get schedulesEditorSave => '保存';

  @override
  String get schedulesEditorCreate => '创建';

  @override
  String get schedulesFieldName => '名称';

  @override
  String get schedulesFieldNamePlaceholder => '可选，留空则从提示词自动生成';

  @override
  String get schedulesFieldPrompt => '提示词';

  @override
  String get schedulesFieldPromptPlaceholder => '触发时发送到会话的指令内容…';

  @override
  String get schedulesFieldKind => '调度方式';

  @override
  String get schedulesKindCron => '循环 (Cron)';

  @override
  String get schedulesKindOnce => '一次性';

  @override
  String get schedulesFieldCron => 'Cron 表达式';

  @override
  String get schedulesFieldCronPlaceholder => '分 时 日 月 周（如 */15 * * * *）';

  @override
  String get schedulesNextRunsLabel => '未来触发';

  @override
  String get schedulesFieldMaxRuns => '最大次数';

  @override
  String get schedulesFieldMaxRunsPlaceholder => '不限制';

  @override
  String get schedulesFieldRunAt => '执行时间';

  @override
  String get schedulesFieldRunAtPlaceholder => 'YYYY-MM-DD HH:mm';

  @override
  String get schedulesFieldRunAtInvalid => '请输入未来的日期时间（YYYY-MM-DD HH:mm）';

  @override
  String get schedulesFieldRunAtPast => '执行时间需至少晚于当前 5 秒';

  @override
  String get schedulesFieldTarget => '投递目标';

  @override
  String get schedulesFieldSession => '目标会话';

  @override
  String get schedulesFieldDirectory => '工作目录';

  @override
  String get schedulesFieldDirectoryPlaceholder => '本地项目路径（可选）';

  @override
  String get schedulesPickDirectory => '选择文件夹';

  @override
  String get schedulesNoSessions => '暂无可用的本地会话';

  @override
  String get schedulesNoProjects => '使用当前工作区';

  @override
  String get schedulesRemoteDirUnsupported => '定时任务暂不支持远程 SSH 目录';

  @override
  String get schedulesPresetEvery15m => '每 15 分钟';

  @override
  String get schedulesPresetHourly => '每小时';

  @override
  String get schedulesPresetDaily9 => '每天 09:00';

  @override
  String get schedulesPresetWeekdays9 => '工作日 09:00';

  @override
  String get schedulesPresetMonday9 => '每周一 09:00';

  @override
  String get schedulesOnceIn5m => '5 分钟后';

  @override
  String get schedulesOnceIn15m => '15 分钟后';

  @override
  String get schedulesOnceIn30m => '30 分钟后';

  @override
  String get schedulesOnceIn1h => '1 小时后';

  @override
  String get schedulesOnceTomorrow9 => '明天 09:00';

  @override
  String get schedulesHumanEveryMinute => '每分钟';

  @override
  String schedulesHumanEveryNMinutes(int count) {
    return '每 $count 分钟';
  }

  @override
  String get schedulesHumanHourly => '每小时';

  @override
  String schedulesHumanHourlyAt(String minute) {
    return '每小时 :$minute';
  }

  @override
  String schedulesHumanEveryNHours(int count) {
    return '每 $count 小时';
  }

  @override
  String schedulesHumanDaily(String time) {
    return '每天 $time';
  }

  @override
  String schedulesHumanWeekdays(String time) {
    return '工作日 $time';
  }

  @override
  String schedulesHumanWeekends(String time) {
    return '周末 $time';
  }

  @override
  String schedulesHumanWeekly(String weekday, String time) {
    return '每$weekday $time';
  }

  @override
  String schedulesHumanMonthly(int day, String time) {
    return '每月 $day 日 $time';
  }

  @override
  String schedulesHumanOnce(String time) {
    return '一次性 · $time';
  }

  @override
  String schedulesTimeToday(String time) {
    return '今天 $time';
  }

  @override
  String schedulesTimeTomorrow(String time) {
    return '明天 $time';
  }

  @override
  String schedulesTimeInMinutes(int count) {
    return '$count 分钟后';
  }

  @override
  String get schedulesTimeInLessThanMinute => '1 分钟内';

  @override
  String schedulesTimeMinutesAgo(int count) {
    return '$count 分钟前';
  }

  @override
  String get schedulesTimeJustNow => '刚刚';

  @override
  String get schedulesWeekdaySun => '周日';

  @override
  String get schedulesWeekdayMon => '周一';

  @override
  String get schedulesWeekdayTue => '周二';

  @override
  String get schedulesWeekdayWed => '周三';

  @override
  String get schedulesWeekdayThu => '周四';

  @override
  String get schedulesWeekdayFri => '周五';

  @override
  String get schedulesWeekdaySat => '周六';

  @override
  String get schedulesCronNoMatch => '该表达式在未来没有匹配日期';

  @override
  String get schedulesMaxRunsInvalid => '请输入大于 0 的整数';

  @override
  String get sidePanelOrchestrator => '编排';

  @override
  String orchestratorRunningCount(int count) {
    return '正在运行 $count';
  }

  @override
  String get orchestratorOpenSidePanel => '打开编排面板';

  @override
  String get orchestratorStatusQuotaBlocked => '额度受限';

  @override
  String get orchestratorStatusAuthBlocked => '需登录';

  @override
  String get orchestratorStatusStalled => '协作停滞';

  @override
  String orchestratorStatusErrors(int count) {
    return '$count 异常';
  }

  @override
  String get webhookEnabled => 'Webhook / 推送通知';

  @override
  String get webhookEnabledDescription => '向外部端点或推送应用发送仅含状态的通知，独立于本地系统弹窗。';

  @override
  String get webhookPreset => '通道预设';

  @override
  String webhookPresetLabel(String name) {
    return 'Webhook 通道：$name';
  }

  @override
  String get webhookPresetGeneric => '通用 Webhook';

  @override
  String get webhookPresetNtfy => 'ntfy';

  @override
  String get webhookPresetServerChan => 'Server酱';

  @override
  String get webhookPresetBark => 'Bark';

  @override
  String get webhookPresetGotify => 'Gotify';

  @override
  String get webhookUrl => 'Endpoint URL';

  @override
  String get webhookUrlDescription => '仅存于系统钥匙串，绝不写入 settings.json。';

  @override
  String get webhookUrlHint => 'https://ntfy.sh/your-topic';

  @override
  String get webhookToken => 'Auth Token';

  @override
  String get webhookTokenDescription => '可选鉴权令牌，仅存于系统钥匙串。';

  @override
  String get webhookTokenHint => '可选';

  @override
  String get webhookTokenShow => '显示令牌';

  @override
  String get webhookTokenHide => '隐藏令牌';

  @override
  String get webhookWhen => '触发时机';

  @override
  String webhookWhenLabel(String name) {
    return '发送时机：$name';
  }

  @override
  String get webhookEventInteraction => '审批与输入';

  @override
  String get webhookEventInteractionDetail => '对话停下来等待提问、权限或计划确认时。';

  @override
  String get webhookEventTurn => '回合完成与异常';

  @override
  String get webhookEventTurnDetail => '普通回合完成或异常中断时（忽略手动停止）。';

  @override
  String get webhookEventSwarm => '编排 / 蜂群';

  @override
  String get webhookEventSwarmDetail => '协作蜂群完成或因待确认、异常而阻塞时。';

  @override
  String get webhookEventSchedule => '定时任务';

  @override
  String get webhookEventScheduleDetail => '内置定时任务派发成功或失败时。';

  @override
  String get webhookIncludeTitle => '包含会话 / 任务标题';

  @override
  String get webhookIncludeTitleDescription =>
      '默认关闭以保护隐私。开启后将脱敏常见密钥并截断为最多 80 字符。';

  @override
  String get webhookAllowPrivateNetwork => '允许局域网自托管地址';

  @override
  String get webhookAllowPrivateNetworkDescription =>
      '允许访问 RFC1918 / ULA / CGNAT 内网地址（如自托管 ntfy 或 Gotify）；回环与云元数据仍永久拦截。';

  @override
  String get webhookTest => '测试发送';

  @override
  String get webhookTestButton => '发送测试通知';

  @override
  String get webhookTestSummary => '来自 BaoCode 的测试通知';

  @override
  String webhookTestSuccess(int status) {
    return '已发送（HTTP $status）。';
  }

  @override
  String webhookTestFailedHttp(int status) {
    return '发送失败（HTTP $status）。';
  }

  @override
  String webhookTestFailedRedirect(int status) {
    return '已拦截重定向（HTTP $status）。';
  }

  @override
  String get webhookTestFailedTimeout => '请求超时。';

  @override
  String get webhookTestFailedNetwork => '网络错误。';

  @override
  String get webhookTestFailedMissingUrl => '请先填写 Endpoint URL。';

  @override
  String get webhookErrorKeychain => '系统钥匙串不可用，凭据未写入 settings.json。';

  @override
  String get webhookErrorInvalidUrl => '请输入有效的 http:// 或 https:// URL。';

  @override
  String get webhookErrorControlChars => '内容不能包含控制字符。';

  @override
  String get webhookErrorUnsupportedScheme => '仅支持 http:// 与 https:// 协议。';

  @override
  String get webhookErrorUserInfo => 'URL 不能包含用户名或密码。';

  @override
  String get webhookErrorHttpsRequired => '公网地址必须使用 HTTPS。';

  @override
  String get webhookErrorLoopback => '回环地址（localhost、127.0.0.0/8、::1）永久拦截。';

  @override
  String get webhookErrorMetadata => '链路本地与云元数据地址永久拦截。';

  @override
  String get webhookErrorReserved => '未指定、组播或保留地址已拦截。';

  @override
  String get webhookErrorPrivateNetwork => '未开启局域网访问时拦截内网地址。';

  @override
  String get webhookSummaryInteractionRequired => '等待审批/输入';

  @override
  String get webhookSummaryTurnDone => '回合已完成';

  @override
  String get webhookSummaryTurnError => '回合异常中断';

  @override
  String get webhookSummarySwarmDone => '蜂群任务已完成';

  @override
  String get webhookSummarySwarmBlocked => '蜂群任务阻塞';

  @override
  String get webhookSummaryScheduleDone => '定时任务已派发';

  @override
  String get webhookSummaryScheduleFailed => '定时任务执行失败';

  @override
  String get schedulesFieldModel => '模型';

  @override
  String get schedulesModelDefault => '默认模型';

  @override
  String get generalSettingsIsolatePanelVisibility => '按对话独立记忆面板状态';

  @override
  String get generalSettingsIsolatePanelVisibilityDescription =>
      '开启后，切换对话时各对话单独保持右侧侧栏和底部终端的展开与收起状态；关闭时所有对话共享展开状态。';

  @override
  String pluginsUpdatesSidebarBadge(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个插件可更新',
    );
    return '$_temp0';
  }

  @override
  String pluginsUpdateAvailableTooltip(String version) {
    return '可更新至 $version';
  }

  @override
  String get pluginsUpdateBannerTitle => '有可用更新';

  @override
  String pluginsUpdateBannerVersion(String current, String latest) {
    return '$current → $latest';
  }

  @override
  String get pluginsUpdateNow => '更新';

  @override
  String get pluginsUpdating => '正在更新…';

  @override
  String get pluginsSectionCommunity => '社区插件';

  @override
  String get pluginsSubmitPlugin => '提交插件';

  @override
  String get pluginsCommunityLoading => '正在加载社区插件…';

  @override
  String get pluginsMetaSource => '源码仓库';

  @override
  String get pluginsMetaPlatforms => '支持平台';

  @override
  String get pluginsReadmeHeading => '插件介绍';

  @override
  String get pluginsReadmeLoading => '正在加载介绍…';

  @override
  String pluginsCommentsHeading(int count) {
    return '评论与意见（$count）';
  }

  @override
  String get pluginsCommentsHeadingLoading => '评论与意见';

  @override
  String get pluginsCommentsOpenOnGitHub => '在 GitHub 打开';

  @override
  String get pluginsCommentsLoading => '正在加载评论…';

  @override
  String get pluginsCommentsEmpty => '暂无评论。';

  @override
  String get pluginsCommentsAuthorBadge => '作者';

  @override
  String get pluginsCommentsReply => '回复';

  @override
  String get pluginsCommentsPlaceholder => '写下评论或意见…';

  @override
  String get pluginsCommentsPost => '发表评论';

  @override
  String get pluginsCommentsPosting => '正在发表…';

  @override
  String pluginsCommentsPostingAs(String login) {
    return '以 @$login 身份发表';
  }

  @override
  String pluginsCommentsTooLong(int max) {
    return '评论不能超过 $max 字。';
  }

  @override
  String get pluginsCommentsSignInPrompt => '登录 GitHub 后可直接在此发表评论。';

  @override
  String get pluginsCommentsSignInBrowser => '通过 GitHub 网页登录';

  @override
  String get pluginsCommentsSignInToken => 'Token 登录';

  @override
  String get pluginsCommentsSignInTokenToComment => '通过 Token 登录以直接评论';

  @override
  String get pluginsCommentsCommentOnGitHub => '在 GitHub 网页评论';

  @override
  String get pluginsCommentsReauthRequired => 'GitHub 登录已过期，请重新登录后再发表评论。';

  @override
  String get pluginsCommentsRateLimited =>
      'GitHub API 请求受限，请稍后重试或前往 GitHub 查看。';

  @override
  String pluginsCommentsLoadFailed(String error) {
    return '加载评论失败：$error';
  }

  @override
  String pluginsCommentsPostFailed(String error) {
    return '发表评论失败：$error';
  }

  @override
  String get orchestratorGraphScopeActive => '活跃';

  @override
  String get orchestratorGraphScopeAll => '全部';

  @override
  String get orchestratorGraphOverview => '全景';

  @override
  String get orchestratorGraphFocus => '聚焦';

  @override
  String get orchestratorGraphReset => '复位';

  @override
  String orchestratorGraphArchiveSection(int count) {
    return '历史归档 · $count';
  }
}
