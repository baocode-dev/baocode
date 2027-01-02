import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:bao_remote/client.dart' show SshServer;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show TextSelection;
import 'package:path/path.dart' as p;

import '../chat/chat_message_marks.dart';
import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../chat/composer/composer_draft.dart';
import '../chat/composer/composer_embeds.dart'
    show
        ComposerImageEmbed,
        composerContentFromOps,
        hasNonWhitespace,
        offloadComposerContent;
import '../chat/mock_conversation.dart';
import '../chat/resume_after_reset.dart';
import '../icons/emoji_sheet.dart';
import '../icons/icon_library.dart';
import '../icons/project_icon.dart';
import '../ide/host_paths.dart';
import '../kernel/agent_kernel.dart';
import '../kernel/kernel_registry.dart';
import '../kernel/kernel_types.dart';
import '../l10n/l10n.dart';
import '../models/model_providers.dart';
import '../orchestrator/orchestrator_board.dart'
    show
        OrchestratorBoardStore,
        OrchestratorCoordinatorBlock,
        orchestratorModeId;
import '../orchestrator/orchestrator_runtime.dart'
    show OrchestratorRuntimeRegistry;
import '../theme/workbench_theme.dart' show ColorThemeStorage;
import '../remote/remote_location.dart';
import '../remote/ssh_host.dart' show SshHostState, SshHosts;
import '../usage/usage_ledger.dart';
import 'agent_title.dart';
import 'chat_grid.dart';
import 'editor_launcher.dart';
import 'preference_store.dart';
import 'project_workspace.dart';
import 'temp_folder_stub.dart' if (dart.library.io) 'temp_folder_io.dart';
import 'thread_tag.dart';
import 'welcome.dart';

/// The arrangement of the project and its conversation in the window.
enum WorkspaceLayout { chat, ide }

/// A directory agents work in: on this machine, or on a host reached over
/// SSH ([host]), its [path] then a location (see [RemoteLocation]).
class Project {
  const Project(this.name, this.path);

  factory Project.at(String path) {
    if (RemoteLocation.isRemote(path)) {
      return Project(RemoteLocation.nameOf(path), path);
    }
    // The folder's own name, on either separator (Windows paths come with
    // backslashes).
    final name = p.basename(path);
    return Project(name.isEmpty ? path : name, path);
  }

  final String name;

  /// Where it is: its folder's path here, or its location on a remote host.
  final String path;

  /// The remote host it is on; null for this machine.
  String? get host => RemoteLocation.hostOf(path);

  /// Its folder's path on its host.
  String get root => RemoteLocation.pathOf(path);

  @override
  bool operator ==(Object other) => other is Project && other.path == path;

  @override
  int get hashCode => path.hashCode;
}

/// How [Workspace.relocateProject] went.
enum ProjectRelocation {
  moved,

  /// One of its agents works, or shows in a window of its own.
  busy,

  /// Its sessions could not be moved, or it cannot be (a remote project's,
  /// a workspace).
  failed,
}

/// How the agents of a folder the app keeps for itself (a bot's) are set
/// up: what they are told and the tools they have, and the settings they
/// start with, over the user's. Such a folder is no project of the
/// sidebar's.
class AgentSetup {
  const AgentSetup({
    required this.workspace,
    this.settings = const {},
    this.kernel,
  });

  /// What its agents are told, and the tools they have: as it is when
  /// one starts.
  final KernelWorkspace Function() workspace;

  /// The kernel its new agents run on ([KernelDescriptor.id]), over the
  /// one the user picked last.
  final String? kernel;

  /// By [KernelChoiceKind]'s name.
  final Map<String, String> settings;
}

/// How the sidebar orders the projects not pinned: by their latest agent's
/// time, or as the user dragged them.
enum ProjectSort { recent, manual }

/// What an agent needs from the user, most urgent first.
enum ThreadStatus {
  /// Stopped on a question only the user can answer.
  needsInput,
  running,

  /// Finished while the user was looking at another agent.
  unread,

  /// Explicitly marked by the user as unfinished / to come back to.
  pending,
  idle,
}

/// The mark beside a conversation, in priority order when asides are folded.
/// A background command keeps the thread active but has its own static mark.
enum ThreadIndicator {
  needsInput(ThreadStatus.needsInput),
  running(ThreadStatus.running),
  unread(ThreadStatus.unread),
  pending(ThreadStatus.pending),
  command(ThreadStatus.running),
  idle(ThreadStatus.idle);

  const ThreadIndicator(this.status);
  final ThreadStatus status;

  String? label(AppLocalizations l10n) => switch (this) {
    needsInput => l10n.sidebarNeedsInput,
    running => l10n.sidebarRunning,
    unread => l10n.sidebarUnread,
    pending => l10n.sidebarPending,
    command => l10n.sidebarBackgroundCommand,
    idle => null,
  };
}

/// Turns a user's message into a single-line plain-text snippet for compact
/// previews (stripping image refs, system-reminder tags, and Markdown syntax
/// while keeping inline code/angle brackets intact); null when empty.
String? plainUserMessagePreview(String? raw, {int maxChars = 240}) {
  if (raw == null || raw.isEmpty) return null;
  // Strip any leading <system-reminder> blocks and cap the scanned prefix so
  // multi-megabyte messages never stall the UI thread with full-text regexes.
  final cap = math.max(maxChars * 16, 4096);
  var slice = raw;
  while (true) {
    final trimmed = slice.trimLeft();
    if (!trimmed.startsWith('<system-reminder>')) break;
    final close = trimmed.indexOf('</system-reminder>');
    if (close < 0) break;
    slice = trimmed.substring(close + '</system-reminder>'.length);
  }
  if (slice.length > cap) {
    var end = cap;
    // Do not split a UTF-16 surrogate pair.
    if ((slice.codeUnitAt(end - 1) & 0xFC00) == 0xD800) end--;
    slice = slice.substring(0, end);
  }
  var text = slice
      .replaceAll('\r\n', '\n')
      .replaceAll(_systemReminderTag, '')
      .replaceAll(imageReferencePattern, '');
  text = text
      // Markdown images: drop url, keep alt text if any.
      .replaceAllMapped(_mdImage, (m) => m[1]!)
      // Markdown links: keep visible text.
      .replaceAllMapped(_mdLink, (m) => m[1]!)
      // Code fences, headings, quotes, list markers, and task checkboxes.
      .replaceAll(_mdFence, '')
      .replaceAll(_mdHeading, '')
      .replaceAll(_mdQuote, '')
      .replaceAll(_mdList, '')
      // Emphasis, strike, inline code, and math delimiters.
      .replaceAll(_mdInlineMarks, '')
      .replaceAll(_mdStar, '')
      // Collapse all whitespace/newlines into single spaces.
      .replaceAll(_previewWhitespace, ' ')
      .trim();
  if (text.isEmpty) return null;
  if (text.runes.length > maxChars) {
    return '${String.fromCharCodes(text.runes.take(maxChars))}…';
  }
  return text;
}

final _systemReminderTag = RegExp(
  r'<system-reminder>[\s\S]*?</system-reminder>',
);
final _mdImage = RegExp(r'!\[([^\]\n]*)\]\([^)\n]*\)');
final _mdLink = RegExp(r'\[([^\]\n]*)\]\([^)\n]*\)');
final _mdFence = RegExp(r'^\s*(```+|~~~+).*$', multiLine: true);
final _mdHeading = RegExp(r'^\s{0,3}#{1,6}\s+', multiLine: true);
final _mdQuote = RegExp(r'^\s*>\s?', multiLine: true);
final _mdList = RegExp(
  r'^\s*([-*+]|\d+[.)])\s+(\[[ xX]\]\s+)?',
  multiLine: true,
);
final _mdInlineMarks = RegExp(r'(\*\*|__|~~|`|\$\$?)');
final _mdStar = RegExp(r'(?<![\w*])\*(?!\s)|(?<!\s)\*(?![\w*])');
final _previewWhitespace = RegExp(r'\s+');

/// One agent conversation in the sidebar. A kept session's conversation
/// is only read, and its kernel only started, once it is opened.
class AgentThread {
  AgentThread._({
    required this.project,
    required this._kernel,
    required this._open,
    required this.updatedAt,
    this.record,
    this._title = '',
    this.pinned = false,
    this.archived = false,
    bool unread = false,
    DateTime? pendingSince,
  }) : _seenSeq = unread ? -1 : 0,
       _wantsTitle = record == null && _title.isEmpty,
       _lastUserMessage = plainUserMessagePreview(record?.lastUserMessage) {
    _pendingSince = pendingSince;
  }

  /// Its project: replaced by one of the new name when a workspace is
  /// renamed.
  Project project;

  /// The kept session it continues, if any.
  final SessionRecord? record;

  final KernelDescriptor _kernel;
  final ChatSession Function() _open;
  ChatSession? _session;
  void Function(AgentThread thread)? _onOpened;

  /// The conversation, opened (and its history read) on first use.
  ChatSession get session {
    final session = _session;
    if (session != null) return session;
    final opened = _session = _open();
    _onOpened?.call(this);
    return opened;
  }

  bool get isOpen => _session != null;

  /// Its kept session was talked in elsewhere (in a terminal) since it was
  /// read here, its conversation idle: to be read anew (see
  /// [Workspace.reload]).
  bool get goneOnElsewhere => _goneOnElsewhere;
  bool _goneOnElsewhere = false;

  /// Since when its conversation here has been idle: what is said in its
  /// session after that is said elsewhere. Null while it runs.
  DateTime? _quietSince;

  /// Its session's id: none for a new agent until its first message.
  String? get id => (isOpen ? session.sessionId : null) ?? record?.id;
  String? get _id => id;

  /// A new agent of this run that nothing was sent to, nor named.
  bool get untouched =>
      record == null &&
      _title.isEmpty &&
      isOpen &&
      session.itemCount == 0 &&
      !archived;

  /// Empty until the first message names it (or the user does).
  String _title;
  String get title => _title.isEmpty ? 'New Chat' : _title;

  /// Named yet: by its first message, or by the user.
  bool get titled => _title.isNotEmpty;

  /// [title] as shown: an untitled agent's in [l10n]'s language.
  String localizedTitle(AppLocalizations l10n) =>
      _title.isEmpty ? l10n.agentUntitled : _title;

  /// A title is still to be generated for it: a new agent's, until one is
  /// asked for or the user names it.
  bool _wantsTitle;

  /// The user named it: a title generated meanwhile is dropped.
  bool _named = false;

  /// Incremented on every explicit user rename (via [Workspace.rename] or a
  /// live `/rename`), so in-flight title regeneration detects concurrent
  /// manual renames without being fooled by history-replay title updates.
  int _manualRenameVersion = 0;
  int get manualRenameVersion => _manualRenameVersion;

  /// The app's auxiliary titler is generating a title for it.
  bool _titling = false;

  /// The app already titled it (by its auxiliary titler or image name):
  /// a backend's automatic title does not overwrite it.
  bool _titledByApp = false;

  /// A backend's automatic title (e.g. Antigravity's) received while the
  /// auxiliary titler is still running; used only if the titler gives none.
  String? _fallbackTitle;

  /// Last time it started, stopped, or asked something.
  DateTime updatedAt;
  bool pinned;
  bool archived;

  /// When the latest non-interrupted turn finished in this run; null until
  /// a turn ends here.
  DateTime? get lastCompletedAt => _lastCompletedAt;
  DateTime? _lastCompletedAt;
  int _completedSeq = 0;

  /// Since when it has been waiting on the user ([ThreadStatus.needsInput]).
  DateTime? get needsInputSince => _needsInputSince;
  DateTime? _needsInputSince;

  /// Since when it has been running ([ThreadStatus.running]), including
  /// background tasks.
  DateTime? get runningSince => _runningSince;
  DateTime? _runningSince;

  /// The pending approval or question, without opening a closed session.
  InteractionRequest? get pendingInteraction => _session?.pendingInteraction;

  /// Whether a written plan awaits the user's go-ahead, without opening a
  /// closed session.
  bool get canStartPlan => _session?.canStartPlan ?? false;

  /// The last turn end the user has seen (see [ChatSession.lastTurnEndSeq]).
  int _seenSeq;

  /// When the user explicitly marked this conversation as unfinished
  /// ([ThreadStatus.pending]); null when not marked.
  DateTime? get pendingSince => _pendingSince;
  DateTime? _pendingSince;

  /// [ChatSession.userSendSeq] when [_pendingSince] was set, so sending a new
  /// user message automatically clears the pending mark.
  int _pendingUserSendSeq = 0;

  /// Explicitly marked by the user as unfinished / to come back to.
  bool get pending => _pendingSince != null;

  /// Whether this thread can be manually marked as unfinished: neither
  /// archived nor an untouched empty draft.
  bool get canMarkPending => !archived && !untouched;

  /// A turn ended since the user last looked.
  bool get unread => (_session?.lastTurnEndSeq ?? 0) > _seenSeq;

  void _markSeen() => _seenSeq = _session?.lastTurnEndSeq ?? 0;

  KernelDescriptor get kernel => _session?.kernel ?? _kernel;

  ThreadStatus get status {
    final session = _session;
    // A plan awaiting and a pending request both wait on the user, and
    // are told of the same way: a turn that ended on its own (what the
    // agent did about a background subagent's report) still needs their
    // say-so to go on. Not before the turn that put the plan is over: it
    // runs till then.
    if (session?.pendingInteraction != null ||
        (session?.canStartPlan ?? false)) {
      return ThreadStatus.needsInput;
    }
    if (session?.isStreaming ?? false) return ThreadStatus.running;
    if (unread) return ThreadStatus.unread;
    if (pending) return ThreadStatus.pending;
    return ThreadStatus.idle;
  }

  /// A subagent, a command, an orchestrator worker still running in the
  /// background, or a queued coordinator wake about to start the next turn,
  /// the turn that started it over or not.
  bool get runsInBackground =>
      (_session?.tasks?.isNotEmpty ?? false) ||
      (_session?.hasRunningOrchestratorMembers ?? false) ||
      (_session?.hasPendingCoordinatorWakes ?? false);

  /// Whether a background subagent, orchestrator worker, or queued
  /// coordinator wake is still active for this thread (excluding background
  /// shell commands such as dev servers or test watchers, which should not
  /// delay a finished turn's completion notification).
  bool get hasRunningSubagents {
    final session = _session;
    if (session == null) return false;
    if (session.hasRunningOrchestratorMembers ||
        session.hasPendingCoordinatorWakes) {
      return true;
    }
    return session.tasks?.any((task) => task.kind == KernelTaskKind.agent) ??
        false;
  }

  /// Preserve the spinner for agents and tasks of unknown kinds. Only
  /// commands such as a dev server can be identified as shell work alone.
  KernelTaskKind? get _backgroundKind {
    if (hasRunningSubagents) return KernelTaskKind.agent;
    final tasks = _session?.tasks;
    if (tasks == null || tasks.isEmpty) return null;
    return tasks.every((task) => task.kind == KernelTaskKind.command)
        ? KernelTaskKind.command
        : KernelTaskKind.other;
  }

  ThreadIndicator get indicator => switch (status) {
    ThreadStatus.needsInput => ThreadIndicator.needsInput,
    ThreadStatus.running => ThreadIndicator.running,
    final status => switch (_backgroundKind) {
      KernelTaskKind.agent || KernelTaskKind.other => ThreadIndicator.running,
      _ when status == ThreadStatus.unread => ThreadIndicator.unread,
      _ when status == ThreadStatus.pending => ThreadIndicator.pending,
      KernelTaskKind.command => ThreadIndicator.command,
      null => ThreadIndicator.idle,
    },
  };

  /// [status] as the lists show it: running too while something it started
  /// runs on in the background. What tells the user a turn ended (a
  /// notification, the window's attention) goes by [status].
  ThreadStatus get shownStatus => switch (status) {
    ThreadStatus.unread ||
    ThreadStatus.pending ||
    ThreadStatus.idle when runsInBackground => ThreadStatus.running,
    final status => status,
  };

  /// Lines added and removed by its pending file changes, if any.
  ({int added, int removed})? get diff {
    final changes = _session?.fileChanges ?? const [];
    if (changes.isEmpty) return null;
    return (
      added: changes.fold(0, (sum, change) => sum + change.added),
      removed: changes.fold(0, (sum, change) => sum + change.removed),
    );
  }

  /// Plain-text preview of the user's most recent message in this thread,
  /// without opening a closed session (falls back to [record]).
  String? get lastUserMessage => _lastUserMessage;
  String? _lastUserMessage;
  UserMessageItem? _lastUserItem;

  /// Refreshes [_lastUserMessage] from the open session's latest user-authored
  /// message, short-circuiting when the same item is still the latest.
  void _refreshLastUserMessage() {
    final session = _session;
    if (session == null) return;
    for (var i = session.itemCount - 1; i >= 0; i--) {
      final item = session.itemAt(i);
      if (item is! UserMessageItem) continue;
      if (item.fromAgent != null || item.fromSession != null) continue;
      if (identical(item, _lastUserItem)) return;
      final preview = plainUserMessagePreview(item.text);
      if (preview == null) continue;
      _lastUserItem = item;
      _lastUserMessage = preview;
      return;
    }
    if (!session.loadingHistory && session.itemCount == 0) {
      _lastUserItem = null;
      _lastUserMessage = plainUserMessagePreview(record?.lastUserMessage);
    }
  }

  /// What the sidebar shows of it, to tell when that changed.
  _Snapshot get _snapshot => (
    sessionId: isOpen ? _session?.sessionId?.trim() : record?.id.trim(),
    status: status,
    pending: pending,
    background: _backgroundKind,
    lastCompletedSeq: _completedSeq,
    title: title,
    lastUserMessage: lastUserMessage,
    diff: diff,
    kernel: kernel.id,
    mode: _session?.activeModeId,
    permission: _session?.selected(KernelChoiceKind.permission),
    model: _session?.selected(KernelChoiceKind.model),
    effort: _session?.selected(KernelChoiceKind.effort),
    context: _session?.selected(KernelChoiceKind.context),
    fast: _session?.selected(KernelChoiceKind.fast),
    coordinatorBlock: _session?.orchestratorOrNull?.coordinatorBlock,
  );
}

typedef _Snapshot = ({
  String? sessionId,
  ThreadStatus status,
  bool pending,
  KernelTaskKind? background,
  int lastCompletedSeq,
  String title,
  String? lastUserMessage,
  ({int added, int removed})? diff,
  String kernel,
  String? mode,
  String? permission,
  String? model,
  String? effort,
  String? context,
  String? fast,
  OrchestratorCoordinatorBlock? coordinatorBlock,
});

/// Projects and their agents. Any number of agents may run at once; the
/// sidebar shows which need attention.
///
/// The projects and past sessions are the ones the kernels keep
/// ([SessionCatalog]), plus folders opened this run. Only what the user
/// picks is kept here, in [preferences]: the kernel, mode, model and so
/// on new agents start with, and those of each agent.
class Workspace extends ChangeNotifier implements ColorThemeStorage {
  Workspace({
    List<Project> projects = const [],
    List<KernelDescriptor>? kernels,
    PreferenceStore? preferences,
    PreferenceStore? drafts,
    IconLibrary? icons,
    this.titler,
    AppLocalizations Function()? l10n,
    this.workspaceDirectories = const ProjectWorkspaceDirectories(),
    ResumeAfterReset? resumes,
    this.welcome,
  }) : _projects = [...projects],
       resumes = resumes ?? ResumeAfterReset.current,
       icons = icons ?? IconLibrary(),
       l10n = l10n ?? (() => englishLocalizations),
       kernels = kernels ?? KernelRegistry.all,
       _preferredKernel = (kernels ?? KernelRegistry.all).first,
       _store = preferences,
       _draftStore = drafts {
    this.icons
      ..onRemoved = _forgetIconImage
      ..addListener(notifyListeners);
  }

  /// The kernels new agents may run on.
  final List<KernelDescriptor> kernels;

  /// Titles a new agent after its first message (images alone are titled
  /// after their file, see [agentImageTitle]); without it, the first
  /// message's first line stays its title.
  final AgentTitler? titler;

  /// The agents stopped at the usage limit, to go on once it resets: this
  /// continues them, once the agents are listed.
  final ResumeAfterReset resumes;

  /// The strings of the app's language, for the titles given here: they
  /// are kept with the session, so are in the language of when given.
  final AppLocalizations Function() l10n;

  /// What a new user is set up with, the first time: a folder to work in
  /// and the demo conversation there (see [_welcomeNew]). None, nothing.
  final Welcome? welcome;

  List<Project> get projects => List.unmodifiable(_projects);
  final List<Project> _projects;

  /// Whether [path] is a saved, visible remote project that may be reopened by
  /// a local launcher. This deliberately does not accept an arbitrary host or
  /// directory from an external request.
  bool isSavedVisibleRemoteProject(String path) {
    final host = RemoteLocation.hostOf(path);
    if (!RemoteLocation.isRemote(path) || host == null || host.isEmpty) {
      return false;
    }
    final project = _projects
        .where((project) => project.path == path)
        .firstOrNull;
    if (project != null) return !isHidden(project);
    if (!_folders.contains(path) && !_recentFolders.contains(path)) {
      return false;
    }
    return !_hiddenProjects.containsKey(path) && !_hiding.contains(path);
  }

  /// Whether [path] is a remote file the user already opened here (e.g. from
  /// the File menu's Open Recent) on a host that is still known and visible.
  bool isSavedVisibleRemoteFile(String path) {
    final host = RemoteLocation.hostOf(path);
    if (!RemoteLocation.isRemote(path) || host == null || host.isEmpty) {
      return false;
    }
    if (!_recentFiles.contains(path)) return false;
    if (_sshHosts.contains(host)) return true;
    for (final project in _projects) {
      if (project.host == host && !isHidden(project)) return true;
    }
    for (final folder in [..._folders, ..._recentFolders]) {
      if (RemoteLocation.hostOf(folder) == host &&
          !_hiddenProjects.containsKey(folder) &&
          !_hiding.contains(folder)) {
        return true;
      }
    }
    return false;
  }

  /// The agents, but those about to be deleted ([deleteLater]).
  List<AgentThread> get threads => List.unmodifiable(
    _deleting.isEmpty
        ? _threads
        : _threads.where((t) => !_deleting.contains(t)),
  );
  final List<AgentThread> _threads = [];

  /// The open agent, the one focused where several show; null only while
  /// there is no project yet.
  AgentThread? get current => _selected;
  AgentThread get selected => _selected!;
  AgentThread? _selected;

  /// The agents shown side by side, [current] one of them. It changes
  /// through [select], [openBeside], [openInPlaceOf] and [closePane]; only
  /// its lines are the view's to move.
  ChatGrid<AgentThread> get grid => _grid;
  final ChatGrid<AgentThread> _grid = ChatGrid();

  bool _loading = false;
  bool get loading => _loading;

  /// Completes once [load] has listed what the kernels keep.
  Future<void> get loaded => _loaded.future;
  final _loaded = Completer<void>();

  // --- Loading -------------------------------------------------------------

  /// Lists the projects and sessions the kernels keep, then opens a new
  /// agent in the most recent project.
  Future<void> load() async {
    _loading = true;
    notifyListeners();
    unawaited(icons.load());
    await (_restoring = _restore());
    var complete = true;
    final listed = <String>{};
    for (final kernel in kernels) {
      final catalog = kernel.catalog;
      if (catalog == null) continue;
      List<ProjectRecord> records;
      try {
        records = await catalog.projects();
      } on Object {
        records = const [];
        complete = false;
      }
      for (final record in records) {
        listed.add(record.path);
        final project = _project(record.path);
        for (final session in record.sessions) {
          _addKept(kernel, project, session);
        }
      }
    }
    // Listed though nothing was asked there yet, nor is its folder opened.
    for (final workspace in _workspaces.values) {
      _project(workspace.path);
    }
    final remoteToList = <Project>[];
    for (final folder in _folders) {
      if (listed.contains(folder)) continue;
      final project = _project(folder);
      // A remote project's sessions are its host's: no catalog lists them
      // with this machine's, so they are asked for there (not waited for).
      // Not one taken off the sidebar (its host removed, say): that would
      // connect, and ask to sign in, at each start; listed once back.
      if (!RemoteLocation.isRemote(folder)) continue;
      if (isHidden(project)) {
        _unlisted.add(folder);
      } else {
        remoteToList.add(project);
      }
    }
    final demo = await _welcomeNew();
    // Only once all were read: what one failed to list is not gone. Nor
    // while remote projects' sessions are still to be listed (or cannot
    // be, their host away): what is kept of those must stay.
    if (complete && !_folders.any(RemoteLocation.isRemote)) {
      _forgetGone(listed);
    }
    _loading = false;
    if (!_loaded.isCompleted) _loaded.complete();
    for (final folder in {?_ideFolder, ..._windowFolders}) {
      _ensureIdeChat(folder);
    }
    _restoreChatView();
    if (!_disposed) resumes.resume = _resumeAfterReset;
    if (_selected == null && demo != null) {
      select(demo);
    } else if (_selected == null && _projects.isNotEmpty) {
      create();
    } else {
      notifyListeners();
    }
    // Trigger background remote session listing only after the active view /
    // selected project is restored, and only for hosts currently shown in the
    // sidebar or open in a window/pane. Other remote hosts stay idle in
    // `_unlisted` until the user switches to them, avoiding simultaneous
    // startup connections against shared jump hosts.
    final openFolders = {
      ?_ideFolder,
      ..._windowFolders,
      ?_selected?.project.path,
    };
    for (final project in remoteToList) {
      if (listsHost(project.host) || openFolders.contains(project.path)) {
        unawaited(_listKept(project));
      } else {
        _unlisted.add(project.path);
      }
    }
  }

  /// Whether a user was set up yet ([welcome]): once, the first time no
  /// project was listed; never for one that had some.
  bool _welcomed = false;

  /// The demo conversation's folder and when it was first shown, while it
  /// is listed (till deleted).
  ({String folder, DateTime at})? _welcomeDemo;

  /// The first time nothing is listed: [welcome]'s folder opened, and the
  /// demo conversation in it. It is listed after as a kept one is, till
  /// deleted; the one shown, the first time.
  Future<AgentThread?> _welcomeNew() async {
    final welcome = this.welcome;
    if (welcome == null) return null;
    var first = false;
    if (!_welcomed) {
      _welcomed = true;
      if (_projects.isEmpty) {
        final folder = await welcome.folder();
        _welcomeDemo = (folder: folder, at: DateTime.now());
        _openProject(folder);
        first = true;
      }
      _save();
    }
    if (_welcomeDemo case (:final folder, :final at)) {
      final demo = await _addDemo(welcome, folder, at);
      if (first) return demo;
    }
    return null;
  }

  /// Opens the demo conversation, to play from the start: listed again if
  /// it was deleted, in the folder it was in, else [welcome]'s.
  Future<void> showWelcomeDemo() async {
    final welcome = this.welcome;
    if (welcome == null) return;
    var demo = _threads
        .where((thread) => thread.record?.id == WelcomeDemo.sessionId)
        .firstOrNull;
    if (demo == null) {
      final folder = _welcomeDemo?.folder ?? await welcome.folder();
      final at = DateTime.now();
      _welcomeDemo = (folder: folder, at: at);
      _removed.remove(WelcomeDemo.sessionId);
      _openProject(folder);
      _save();
      demo = await _addDemo(welcome, folder, at);
    }
    if (demo == null || _disposed) return;
    // Played already: from the start again.
    if (canReload(demo)) reload(demo);
    select(demo);
  }

  /// Lists the demo conversation, in [folder]: its note written there for
  /// it, read as Claude Code's sessions are; played as it opens.
  Future<AgentThread?> _addDemo(
    Welcome welcome,
    String folder,
    DateTime at,
  ) async {
    final kernel = kernels
        .where((kernel) => kernel.id == KernelRegistry.claudeCode.id)
        .firstOrNull;
    if (kernel == null || _removed.contains(WelcomeDemo.sessionId)) {
      return null;
    }
    final demo = await welcome.demo(folder, l10n().localeName);
    if (demo == null || _disposed) return null;
    final project = _project(folder);
    _addKept(
      welcomeKernel(kernel, demo.recording),
      project,
      SessionRecord(
        id: WelcomeDemo.sessionId,
        title: l10n().welcomeDemoTitle,
        updatedAt: at,
        cwd: folder,
        path: demo.path,
      ),
      // Played as it opens, after its note; again to whatever is sent.
      opened: (session) {
        session.healthAs = (health) =>
            welcomeHealth(health, note: l10n().welcomeDemoNoModel);
        void play() {
          if (session.loadingHistory) return;
          session.removeListener(play);
          // Not from within the kernel's own event, as it is told.
          scheduleMicrotask(
            () => session.send(ComposerMessage(text: demo.recording.prompt)),
          );
        }

        session.addListener(play);
        play();
      },
    );
    return _threads
        .where((thread) => thread.record?.id == WelcomeDemo.sessionId)
        .firstOrNull;
  }

  Future<void>? _refreshing;

  /// Picks up sessions the kernels kept since [load] (e.g. ones started in
  /// a terminal). What is listed stays as it is, except one talked in
  /// elsewhere while idle: it is read anew right away (see [reload]).
  Future<void> refresh() =>
      _refreshing ??= _refresh().whenComplete(() => _refreshing = null);

  Future<void> _refresh() async {
    if (_loading) return;
    final before = _threads.length;
    var goneOn = false;
    for (final kernel in kernels) {
      final List<ProjectRecord> records;
      try {
        records = await kernel.catalog?.projects() ?? const [];
      } on Object {
        continue;
      }
      for (final record in records) {
        final known = _projects.any((project) => project.path == record.path);
        final project = _project(record.path);
        if (!known) {
          // Newest first, like the kept projects.
          _projects
            ..remove(project)
            ..insert(0, project);
        }
        for (final session in record.sessions) {
          if (_noteGoneOn(session)) goneOn = true;
          _addKept(kernel, project, session);
        }
      }
    }
    if (_threads.length != before || goneOn) notifyListeners();
    _reloadGoneOn();
  }

  /// Reads anew the ones talked in elsewhere since they were read here, as
  /// they are come to, not left for the user to ask for (a reload notifies
  /// itself; the threads are only swapped, not moved).
  void _reloadGoneOn() {
    for (final thread in [..._threads]) {
      if (thread._goneOnElsewhere && canReload(thread)) reload(thread);
    }
  }

  /// When each open conversation's kept file was last seen changed (see
  /// [refreshIfChanged]).
  final Expando<DateTime> _seenModified = Expando();

  /// [refresh], only once an open conversation's kept file changed since it
  /// was last looked at and since its agent went quiet, as [modified] tells
  /// (null for none): cheap enough to ask every so often, where [refresh]
  /// reads every kept session. The file is written to besides what is said
  /// (titles, the last prompt), so [refresh] still tells whether it was.
  Future<void> refreshIfChanged(
    Future<DateTime?> Function(String path) modified,
  ) async {
    if (_loading) return;
    var changed = false;
    for (final thread in [..._threads]) {
      final path = thread.record?.path;
      final quiet = thread._quietSince;
      if (path == null || !thread.isOpen || quiet == null) continue;
      final at = await modified(path);
      if (at == null || at == _seenModified[thread]) continue;
      _seenModified[thread] = at;
      if (at.isAfter(quiet.add(_ownMessageLag))) changed = true;
    }
    if (changed) {
      await refresh();
    } else {
      // Noted while its agent was at work: read anew once it is done.
      _reloadGoneOn();
    }
  }

  /// A message of the conversation's own may be timed a moment after its
  /// turn is seen to end.
  static const _ownMessageLag = Duration(seconds: 5);

  /// Notes the conversation of [record] that was talked in elsewhere since
  /// it was read here (see [AgentThread.goneOnElsewhere]); whether one
  /// newly was.
  bool _noteGoneOn(SessionRecord record) {
    var noted = false;
    for (final thread in _threads) {
      if (thread.record?.id != record.id) continue;
      if (!thread.isOpen) {
        final preview = plainUserMessagePreview(record.lastUserMessage);
        if (preview != null && preview != thread._lastUserMessage) {
          thread._lastUserMessage = preview;
          noted = true;
        }
      }
      if (thread._goneOnElsewhere) continue;
      final quiet = thread._quietSince;
      if (thread.isOpen &&
          quiet != null &&
          record.updatedAt.isAfter(quiet.add(_ownMessageLag))) {
        thread._goneOnElsewhere = true;
        noted = true;
      }
    }
    return noted;
  }

  /// Whether [thread]'s kept session can be read anew now: not while its
  /// agent is at work or waits on the user, what they would lose.
  bool canReload(AgentThread thread) =>
      !_disposed &&
      thread.record != null &&
      thread.isOpen &&
      _threads.contains(thread) &&
      !thread.session.isStreaming &&
      thread.session.pendingInteraction == null;

  /// Reads [thread]'s kept session anew, in its place: what was said in it
  /// elsewhere since it was read here (gone on with in a terminal) shows.
  /// Asked for by the sidebar's reload button, and by [refresh] once it
  /// notes the conversation went on elsewhere while the agent was idle.
  /// The thread stays the same, its marks, draft and place with it; only
  /// its conversation is opened again, the one before stopped.
  void reload(AgentThread thread) {
    if (!canReload(thread)) return;
    final was = thread.session;
    // What is typed and not yet saved goes on in the conversation read anew
    // (none where it was never typed in, e.g. followed from the phone).
    if (was.draft.content != null) _draftChanged(thread);
    if (_listeners.remove(thread) case final listener?) {
      was.removeListener(listener);
    }
    thread._session = null;
    thread._pendingUserSendSeq = 0;
    thread._goneOnElsewhere = false;
    // Opened anew, and listened to (see [_listen]).
    thread.session;
    was
      ..stop()
      ..dispose();
    notifyListeners();
  }

  /// Opens [path] as a project (if not yet) and a new agent in it.
  Future<AgentThread> openFolder(String path) async =>
      create(project: _openProject(path));

  /// Lists local folders without creating an agent or changing the open panes.
  void addProjectFolders(Iterable<String> paths) {
    final seen = <String>{};
    final toOpen = <String>[];
    for (final path in paths) {
      final context = RemoteLocation.pathsFor(path);
      if (!context.isAbsolute(path)) continue;
      final folder = capitalDrive(context.normalize(path));
      if (!seen.add(context.canonicalize(folder))) continue;
      if (isAppFolder(folder)) continue;
      // Keep the spelling used by existing sessions, including hidden ones.
      final known = _projects
          .where(
            (project) =>
                project.host == null && context.equals(project.path, folder),
          )
          .firstOrNull;
      if (known != null &&
          (isAppFolder(known.path) ||
              _hiding.contains(known.path) ||
              !isHidden(known))) {
        continue;
      }
      toOpen.add(known?.path ?? folder);
    }
    if (toOpen.isEmpty) return;
    // Open in reverse so `_openProject`'s head inserts keep the drop order.
    for (final path in toOpen.reversed) {
      _openProject(path);
    }
    notifyListeners();
  }

  /// Has [thread], a new agent nothing was sent to yet, work in [path]
  /// instead: a new agent there (an untouched one reused) takes its pane,
  /// and it goes. [path] is opened as a project if it was not one. What is
  /// typed goes along: the project is often picked after it.
  AgentThread moveNew(AgentThread thread, String path) {
    final project = _openProject(path);
    if (project == thread.project || !_threads.contains(thread)) {
      return thread;
    }
    // Into its pane: the focused one is what [create] shows the new in.
    if (_grid.contains(thread)) _focus(thread);
    final moved = create(project: project);
    final draft = thread.session.draft;
    if (draft.content?.trim().isNotEmpty ?? false) {
      moved.session.draft.save(draft.content!, draft.selection, draft.images);
    }
    if (_isUntouched(thread)) _discard(thread);
    return moved;
  }

  /// [path]'s project, listed first if it was not; the sessions kept there
  /// follow once read (see [_listKept]).
  Project _openProject(String path) {
    // Opened again: listed again.
    _unhide(path);
    final known = _projects.any((project) => project.path == path);
    final project = _project(path);
    if (!known) {
      // Newest first, like the kept projects.
      _projects
        ..remove(project)
        ..insert(0, project);
      // Listed again next run, if no kernel keeps a session there by then.
      if (!_folders.contains(path)) {
        _folders.add(path);
        _save();
      }
      if (project.host case final host? when !_sshHosts.contains(host)) {
        _sshHosts.add(host);
        _save();
      }
      unawaited(_listKept(project));
    } else if (inTempFolder(path) && !_folders.contains(path)) {
      // Kept by Claude Code but off the sidebar until opened (see
      // [isHidden]): opened now.
      _folders.add(path);
      _save();
      notifyListeners();
    }
    return project;
  }

  /// Lists the sessions the kernels keep in [project]. Not waited for: to
  /// find them, Claude Code's are all read, which may take a while.
  Future<void> _listKept(Project project) async {
    final before = _threads.length;
    for (final kernel in kernels) {
      final List<SessionRecord> sessions;
      try {
        sessions = await kernel.catalog?.sessionsIn(project.path) ?? const [];
      } on Object {
        // Its host out of reach: listed once it is reached.
        if (project.host case final host?) _listWhenReached(host, project);
        continue;
      }
      if (_disposed) return;
      for (final session in sessions) {
        _addKept(kernel, project, session);
      }
    }
    if (_threads.length != before) notifyListeners();
  }

  /// Remote projects whose sessions were not asked for, being off the
  /// sidebar as the app started: asked for once listed again ([_unhide]).
  final Set<String> _unlisted = {};

  /// The listeners of the hosts that could not be reached to list their
  /// projects' sessions, by project.
  final Map<String, VoidCallback> _unreached = {};

  /// Lists [project]'s sessions once [host] is connected.
  void _listWhenReached(String host, Project project) {
    if (_disposed || _unreached.containsKey(project.path)) return;
    final ssh = SshHosts.instance[host];
    void listener() {
      if (ssh.state != SshHostState.connected) return;
      ssh.removeListener(listener);
      _unreached.remove(project.path);
      if (!_disposed) unawaited(_listKept(project));
    }

    _unreached[project.path] = listener;
    ssh.addListener(listener);
  }

  /// Lists [project], first, kept for the next run (see [_folders]).
  void _listProject(Project project) {
    _unhide(project.path);
    _projects
      ..remove(project)
      ..insert(0, project);
    if (!_folders.contains(project.path)) _folders.add(project.path);
    _save();
  }

  Project _project(String path) {
    for (final project in _projects) {
      if (project.path == path) return project;
    }
    final project = _projectNamed(path);
    _projects.add(project);
    return project;
  }

  /// [path]'s project: a workspace's of that name, or its folder's, named
  /// as the user named it, else after the folder.
  Project _projectNamed(String path) => switch (_workspaces[path]) {
    final workspace? => Project(workspace.name, path),
    null => switch (_projectNames[path]) {
      final name? => Project(name, path),
      null => Project.at(path),
    },
  };

  /// Has the project at [path], listed and its agents', be [project] (the
  /// same path, another name).
  void _replaceProject(String path, Project project) {
    final index = _projects.indexWhere((p) => p.path == path);
    if (index >= 0) _projects[index] = project;
    for (final thread in _threads) {
      if (thread.project.path == path) thread.project = project;
    }
  }

  void _addKept(
    KernelDescriptor kernel,
    Project project,
    SessionRecord session, {
    void Function(ChatSession session)? opened,
  }) {
    if (_removed.contains(session.id) ||
        _orchestratorWorkerIds.contains(session.id) ||
        OrchestratorRuntimeRegistry.isHiddenWorkerSession(session.id)) {
      return;
    }
    // Listed already, or it is an agent of this run (confirmed or pending id).
    if (_threads.any(
      (thread) =>
          thread.record?.id == session.id ||
          (thread.isOpen &&
              (thread.session.sessionId == session.id ||
                  thread.session.pendingSessionId == session.id)),
    )) {
      return;
    }
    final id = session.id;
    // Asked something there since it was taken off the list: back on it.
    if (_hiddenProjects[project.path] case final since?
        when session.updatedAt.isAfter(since)) {
      _unhide(project.path);
    }
    _add(
      AgentThread._(
        project: project,
        kernel: kernel,
        record: session,
        title:
            _names[id] ??
            (session.title.isEmpty ? l10n().agentImageUntitled : session.title),
        updatedAt: session.updatedAt,
        pinned: _pinned.contains(id),
        archived: _archived.contains(id),
        pendingSince: _archived.contains(id) ? null : _pending[id],
        open: () {
          final chat = ChatSession(
            kernel: kernel,
            kernels: kernels,
            kernelContext: KernelContext(
              cwd: session.cwd,
              resume: session,
              // As it was left, or as a new agent starts. Only inherit
              // Orchestrator when this session itself saved it — never from
              // the global default for new conversations.
              settings: _sanitizeModeForAgent(
                _setUp(session.cwd, {
                  ..._preferredSettingsFor(session.cwd),
                  ...?_agentSettings[session.id],
                }),
                disallowOrchestrator:
                    _agentSettings[session.id]?[KernelChoiceKind.mode.name] !=
                        orchestratorModeId ||
                    isAppFolder(session.cwd) ||
                    _orchestratorWorkerIds.contains(session.id),
              ),
              workspace: () => _kernelWorkspace(session.cwd),
            ),
            historyCount: 0,
          );
          opened?.call(chat);
          return chat;
        },
      ),
    );
  }

  // --- Mock ------------------------------------------------------------------

  /// Sample projects and agents at various ages and states, on the
  /// registered kernels (mock ones under test).
  factory Workspace.mock() {
    const baocode = Project('baocode', '~/code/baocode');
    const docs = Project('cursor-docs', '~/code/cursor-docs');
    const gateway = Project('api-gateway', '~/work/api-gateway');
    final workspace = Workspace(projects: const [baocode, docs, gateway]);
    final claude = workspace.kernels.first;
    final codex = workspace.kernels.lastOrNull ?? claude;
    final now = DateTime.now();
    void add(
      Project project,
      String title,
      Duration age, {
      int history = 16,
      bool pinned = false,
      bool unread = false,
      List<FileChange> changes = const [],
      KernelDescriptor? kernel,
    }) {
      final descriptor = kernel ?? claude;
      final isCodex = descriptor == codex && codex != claude;
      final session = ChatSession(
        kernel: descriptor,
        kernels: workspace.kernels,
        kernelContext: KernelContext(cwd: project.path),
        historyCount: history,
        changes: changes,
        usage: isCodex
            ? const ContextUsage(window: 272000, used: 52400)
            : history > 0
            ? MockConversation.usage
            : null,
      );
      workspace._add(
        AgentThread._(
          project: project,
          kernel: descriptor,
          open: () => session,
          title: title,
          updatedAt: now.subtract(age),
          pinned: pinned,
          unread: unread,
        ),
      );
    }

    add(
      baocode,
      'Optimize virtual list scrolling',
      const Duration(minutes: 2),
      history: MockConversation.itemCount,
    );
    add(
      baocode,
      'Sticky user message on scroll',
      const Duration(minutes: 38),
      unread: true,
      changes: const [
        FileChange(
          path: 'lib/chat/chat_history_view.dart',
          added: 186,
          removed: 4,
        ),
        FileChange(path: 'test/composer_test.dart', added: 64, removed: 9),
      ],
    );
    add(
      baocode,
      'Fix selection jitter in streaming thoughts',
      const Duration(hours: 3),
      history: 24,
    );
    add(
      baocode,
      'Floating layer for composer popovers',
      const Duration(days: 1, hours: 2),
      pinned: true,
    );
    add(baocode, 'Edit sent messages in history', const Duration(days: 4));
    add(
      docs,
      'Rewrite the agents quickstart',
      const Duration(hours: 1),
      changes: const [
        FileChange(path: 'docs/agents/quickstart.mdx', added: 42, removed: 7),
      ],
      kernel: codex,
    );
    add(
      docs,
      'Broken anchors in API reference',
      const Duration(days: 2),
      kernel: codex,
    );
    add(
      docs,
      'Translate rules guide to Chinese',
      const Duration(days: 12),
      kernel: codex,
    );
    add(gateway, 'Rate limit per API key', const Duration(minutes: 55));
    add(
      gateway,
      'Migrate auth middleware to JWT',
      const Duration(days: 1, hours: 6),
      kernel: codex,
    );
    add(gateway, 'Flaky integration test on CI', const Duration(days: 9));
    workspace._focus(workspace.threads.first);
    return workspace;
  }

  /// Starts a few background agents, on each kernel, to show running and
  /// waiting states in the sidebar.
  void startDemoRuns() {
    final others = _threads.where((thread) => thread.kernel != kernels.first);
    for (final thread in [..._threads.skip(1).take(2), ...others.take(1)]) {
      thread.session.send(
        const ComposerMessage(text: '把输入框改成随内容自动增高，并支持 @ 提及和 / 命令'),
      );
    }
  }

  // --- IDE -----------------------------------------------------------------

  /// The folder the IDE shows, apart from the chat's: opening one there
  /// neither starts an agent nor lists it as a project (one is listed once
  /// an agent there is sent something). None: the IDE's empty window.
  String? get ideFolder => _ideFolder;
  String? _ideFolder;

  /// Folders and files the IDE opened, the most recent first.
  ///
  /// A project hidden from the sidebar is not a selectable recent project
  /// either. Folders that are not projects yet remain available so opening a
  /// new folder in the IDE still works as before.
  List<String> get recentFolders => List.unmodifiable([
    for (final path in _recentFolders)
      if (!_projects.any((project) => project.path == path) ||
          !_hiddenProjects.containsKey(path))
        path,
  ]);
  List<String> get recentFiles => List.unmodifiable(_recentFiles);
  final List<String> _recentFolders = [], _recentFiles = [];

  /// Recent folders and files kept, each.
  static const _keptRecent = 30;

  /// How the IDE's window was left in [folder] (its widths, parts, view
  /// and editors; see `IdeWorkbench.viewState`), for the next run.
  Map<String, Object?>? ideView(String folder) => _ideViews[folder];
  final Map<String, Map<String, Object?>> _ideViews = {};

  void keepIdeView(String folder, Map<String, Object?> state) {
    _ideViews[folder] = state;
    _save();
  }

  /// How the agent window's side panel was left (shown, its width; see
  /// `AgentSidePanel.toJson`), for the next run.
  Map<String, Object?>? get sidePanelView => _sidePanelView;
  Map<String, Object?>? _sidePanelView;

  void keepSidePanelView(Map<String, Object?> state) {
    _sidePanelView = state;
    _save();
  }

  /// What the remote browser shows (its hidden entries; see
  /// `RemoteBrowserView`), for the next run.
  Map<String, Object?>? get remoteBrowserView => _remoteBrowserView;
  Map<String, Object?>? _remoteBrowserView;

  void keepRemoteBrowserView(Map<String, Object?> state) {
    _remoteBrowserView = state;
    _save();
  }

  /// The folders the remote browser was in on [host] lately, the latest
  /// first.
  List<String> remoteLocations(String host) =>
      List.unmodifiable(_remoteLocations[host] ?? const <String>[]);
  final Map<String, List<String>> _remoteLocations = {};

  void keepRemoteLocations(String host, List<String> paths) {
    _remoteLocations[host] = [...paths];
    _save();
  }

  /// [path]'s project: the listed one, or one that is not (yet) listed.
  Project projectAt(String path) {
    for (final project in _projects) {
      if (project.path == path) return project;
    }
    for (final thread in _threads) {
      if (thread.project.path == path) return thread.project;
    }
    return _projectNamed(path);
  }

  /// Has the IDE show [path], with a chat of its own there.
  void openIdeFolder(String path) {
    _unhide(path);
    if (ideWindows case final route?) {
      noteIdeFolder(path);
      route(path, null);
      return;
    }
    _ideFolder = path;
    _recent(_recentFolders, path);
    _ensureIdeChat(path);
    _save();
    notifyListeners();
  }

  // --- The IDE's windows ------------------------------------------------------

  /// Where the IDE shows once it has windows of its own (see
  /// lib/window/app_windows.dart): asked for [folder]'s window (null: the
  /// one last in front, or an empty one) with [thread] its chat's tab.
  /// Unset, the IDE is this window's [layout], at [ideFolder].
  void Function(String? folder, AgentThread? thread)? ideWindows;

  /// The folders the IDE's windows show, and whether the chat's window
  /// shows: what [isShown] counts.
  Set<String> _windowFolders = const {};
  bool _chatWindowShown = true;

  void showWindows({required Iterable<String> folders, required bool chat}) {
    final shown = folders.toSet();
    final added = shown.difference(_windowFolders);
    _windowFolders = shown;
    _chatWindowShown = chat;
    added.forEach(_ensureIdeChat);
    if (_markShownSeen() || added.isNotEmpty) notifyListeners();
  }

  /// The agents shown each in a window of its own (Explorer's Open with
  /// BaoCode; see AppWindows.openAgent): what [isShown] counts too.
  Set<AgentThread> _windowAgents = const {};

  AgentThread? _pendingOrchestratorPanelThread;

  /// Requests the main chat window to select [thread] and open its right side
  /// panel onto `SidePanelSection.orchestrator` (used by detached IDE windows
  /// whose own side panel is not mounted).
  void requestOrchestratorPanel(AgentThread thread) {
    if (_disposed ||
        !_threads.contains(thread) ||
        isAppFolder(thread.project.path) ||
        (thread.isOpen && thread.session.isDisposed)) {
      return;
    }
    _pendingOrchestratorPanelThread = thread;
    if (!identical(thread, current)) select(thread);
    if (_pendingOrchestratorPanelThread != null) notifyListeners();
  }

  /// Consumes any one-shot [requestOrchestratorPanel] request.
  AgentThread? takeOrchestratorPanelRequest() {
    final thread = _pendingOrchestratorPanelThread;
    _pendingOrchestratorPanelThread = null;
    if (thread == null ||
        _disposed ||
        !_threads.contains(thread) ||
        isAppFolder(thread.project.path) ||
        (thread.isOpen && thread.session.isDisposed)) {
      return null;
    }
    return thread;
  }

  void showAgentWindows(Iterable<AgentThread> threads) {
    _windowAgents = threads.toSet();
    if (_markShownSeen()) notifyListeners();
  }

  /// A new agent in [path] (opened as a project if it was not), for a
  /// window of its own: not in the chat's panes, nor reused (each window
  /// its own agent).
  AgentThread newWindowAgent(String path) {
    final thread = _newThread(_openProject(path), inheritOrchestrator: true);
    notifyListeners();
    return thread;
  }

  /// A new agent in [project], to drag beside the panes (a project's New
  /// Agent dragged): listed, not shown, the panes left as they are. An
  /// untouched one there that does not show is reused.
  AgentThread dragAgent(Project project) => startAgent(project);

  /// [thread], made to be dragged ([dragAgent]), was not dropped anywhere:
  /// dropped too, unless it shows or something was sent to it.
  void dropDragAgent(AgentThread thread) {
    if (!_threads.contains(thread) || !_isUntouched(thread)) return;
    if (_hasPane(thread)) return;
    if (_windowAgents.contains(thread)) return;
    if (_ideChats.values.any((tabs) => tabs.contains(thread))) return;
    _discard(thread);
  }

  /// [thread]'s window closed: a new agent nothing was sent to is dropped,
  /// unless it shows elsewhere too.
  void closeWindowAgent(AgentThread thread) {
    if (!_threads.contains(thread) || !_isUntouched(thread)) return;
    if (_hasPane(thread)) return;
    if (_ideChats.values.any((tabs) => tabs.contains(thread))) return;
    _discard(thread);
  }

  /// [path] opened by the IDE's window of its own: among the recent, with a
  /// chat of its own there.
  void noteIdeFolder(String path) {
    _unhide(path);
    _recent(_recentFolders, path);
    _ensureIdeChat(path);
    _save();
    notifyListeners();
  }

  /// The IDE's folder and whether it showed, as a run before the IDE's
  /// windows left them in the one window: taken, for its own window to
  /// open them (the chat shows here from now on).
  ({String? folder, bool shown}) takeSingleWindowIde() {
    final taken = (folder: _ideFolder, shown: _layout == WorkspaceLayout.ide);
    if (taken.folder == null && !taken.shown) return taken;
    _ideFolder = null;
    _layout = WorkspaceLayout.chat;
    _save();
    return taken;
  }

  /// Back to the IDE's empty window.
  void closeIdeFolder() {
    if (_ideFolder == null) return;
    _ideFolder = null;
    _save();
    notifyListeners();
  }

  /// Notes [path] among the files the IDE opened.
  void addRecentFile(String path) {
    if (_recentFiles.firstOrNull == path) return;
    _recent(_recentFiles, path);
    _save();
    notifyListeners();
  }

  /// Forgets the folders and files the IDE opened.
  void clearRecent() {
    if (_recentFolders.isEmpty && _recentFiles.isEmpty) return;
    _recentFolders.clear();
    _recentFiles.clear();
    _save();
    notifyListeners();
  }

  void _recent(List<String> list, String path) {
    list
      ..remove(path)
      ..insert(0, path);
    if (list.length > _keptRecent) list.removeRange(_keptRecent, list.length);
  }

  /// Shows [thread] in the IDE: its folder, with it the chat there.
  void openInIde(AgentThread thread) {
    final folder = thread.project.path;
    _unhide(folder);
    if (ideWindows case final route?) {
      _recent(_recentFolders, folder);
      _addIdeChat(folder, thread);
      _markShownSeen();
      _save();
      notifyListeners();
      route(folder, thread);
      return;
    }
    _ideFolder = folder;
    _recent(_recentFolders, folder);
    _addIdeChat(folder, thread);
    _layout = WorkspaceLayout.ide;
    _save();
    notifyListeners();
  }

  /// The chats the IDE shows as tabs in [folder], in their order: agents,
  /// or (until those are listed) the ids of their sessions.
  final Map<String, List<Object>> _ideChats = {};

  /// The tab shown in each folder, the same way.
  final Map<String, Object> _ideChatShown = {};

  /// New agents in the IDE's tabs, not kept until their session has an id.
  final Set<AgentThread> _ideChatsUnkept = {};

  AgentThread? _threadWithId(String id) {
    for (final thread in _threads) {
      if (thread.id == id) return thread;
    }
    return null;
  }

  /// The chats open as tabs in [folder] (once listed, for those of the last
  /// run).
  List<AgentThread> ideChats(String folder) {
    final tabs = _ideChats[folder];
    if (tabs == null) return const [];
    for (final (i, tab) in tabs.indexed) {
      if (tab is String) tabs[i] = _threadWithId(tab) ?? tab;
    }
    if (_ideChatShown[folder] case final String id) {
      if (_threadWithId(id) case final thread?) _ideChatShown[folder] = thread;
    }
    return [...tabs.whereType<AgentThread>()];
  }

  /// The tab shown in [folder].
  AgentThread? ideChat(String folder) {
    final tabs = ideChats(folder);
    return switch (_ideChatShown[folder]) {
      final AgentThread thread when tabs.contains(thread) => thread,
      _ => tabs.firstOrNull,
    };
  }

  /// Shows [thread] in [folder]'s tabs, as one of them if it was not.
  void openIdeChat(String folder, AgentThread thread) {
    _addIdeChat(folder, thread);
    _markShownSeen();
    _save();
    notifyListeners();
  }

  bool _untouchedMatchesMode(
    AgentThread thread,
    String folder, {
    required bool inheritOrchestrator,
  }) {
    if (!inheritOrchestrator) {
      if (thread.session.isOrchestratorMode) return false;
      final expectedMode = switch (_settings[KernelChoiceKind.mode.name]) {
        null || orchestratorModeId => 'agent',
        final mode => mode,
      };
      final actual = thread.session.activeModeId;
      return actual == null || actual == expectedMode;
    }
    final hasDraft =
        (thread.session.draft.content?.isNotEmpty ?? false) ||
        thread.session.draft.images.isNotEmpty;
    if (hasDraft) return true;
    final expectedMode = isAppFolder(folder)
        ? 'agent'
        : (_settings[KernelChoiceKind.mode.name] ?? 'agent');
    final actual = thread.session.activeModeId;
    return actual == null || actual == expectedMode;
  }

  /// A new chat in [folder]'s tabs, shown: an untouched one there reused.
  AgentThread newIdeChat(String folder) {
    final thread =
        ideChats(folder)
            .where(
              (t) =>
                  _isUntouched(t) &&
                  !isOrchestratorWorkerThread(t) &&
                  _untouchedMatchesMode(t, folder, inheritOrchestrator: true),
            )
            .firstOrNull ??
        _newThread(projectAt(folder), inheritOrchestrator: true);
    _addIdeChat(folder, thread);
    _save();
    notifyListeners();
    return thread;
  }

  /// Closes [thread]'s tab in [folder]; the agent goes on, in the sidebar
  /// (a new one nothing was sent to is dropped). The last closed, a new
  /// one takes its place.
  void closeIdeChat(String folder, AgentThread thread) =>
      closeIdeChats(folder, [thread]);

  /// Closes the tabs of [threads] in [folder] at once (a tab's Close
  /// Others, Close to the Right, Close All), as [closeIdeChat] each.
  void closeIdeChats(String folder, Iterable<AgentThread> threads) {
    var closed = false;
    for (final thread in [...threads]) {
      closed = _closeIdeChat(folder, thread) || closed;
    }
    if (!closed) return;
    _ensureIdeChat(folder);
    _save();
    notifyListeners();
  }

  bool _closeIdeChat(String folder, AgentThread thread) {
    final tabs = _ideChats[folder];
    if (tabs == null) return false;
    final at = tabs.indexOf(thread);
    if (at < 0) return false;
    tabs.removeAt(at);
    _ideChatsUnkept.remove(thread);
    if (identical(_ideChatShown[folder], thread)) {
      final heirs = tabs.whereType<AgentThread>().toList();
      if (heirs.isEmpty) {
        _ideChatShown.remove(folder);
      } else {
        _ideChatShown[folder] = heirs[(at - 1).clamp(0, heirs.length - 1)];
      }
    }
    if (_isUntouched(thread) && !_hasPane(thread)) {
      _discard(thread);
    }
    return true;
  }

  /// Moves [thread]'s tab in [folder] to [index] among the tabs (a tab
  /// dragged); those of the last run not listed yet keep their places.
  void moveIdeChat(String folder, AgentThread thread, int index) {
    final shown = ideChats(folder);
    final from = shown.indexOf(thread);
    if (from < 0) return;
    shown.removeAt(from);
    final to = index.clamp(0, shown.length);
    if (to == from) return;
    shown.insert(to, thread);
    final tabs = _ideChats[folder]!;
    var next = 0;
    for (var i = 0; i < tabs.length; i++) {
      if (tabs[i] is AgentThread) tabs[i] = shown[next++];
    }
    _save();
    notifyListeners();
  }

  void _addIdeChat(String folder, AgentThread thread) {
    final tabs = _ideChats.putIfAbsent(folder, () => []);
    ideChats(folder);
    if (!tabs.contains(thread)) {
      // An aside in the tab of the one it was asked beside, or of another
      // of its asides; and that one in its aside's (see [_focus]).
      final root = parentOf(thread) ?? thread;
      final family = tabs.indexWhere(
        (tab) =>
            tab is AgentThread &&
            (identical(tab, root) || identical(parentOf(tab), root)),
      );
      if (family >= 0) {
        tabs[family] = thread;
      } else {
        final shown = tabs.indexOf(_ideChatShown[folder] ?? thread);
        tabs.insert(shown < 0 ? tabs.length : shown + 1, thread);
      }
    }
    _ideChatShown[folder] = thread;
    if (thread.id == null) _ideChatsUnkept.add(thread);
  }

  /// A chat for [folder]'s panel, where it has none: the IDE's without a
  /// folder, in that of its file in front.
  void ensureIdeChat(String folder) {
    if (ideChats(folder).isNotEmpty) return;
    _ensureIdeChat(folder);
    _save();
    notifyListeners();
  }

  /// A chat for [folder]'s panel, where it has none.
  void _ensureIdeChat(String folder) {
    if (ideChats(folder).isNotEmpty) return;
    // Those of the last run are listed once loaded.
    if (_loading || _ideChats[folder]?.isNotEmpty == true) return;
    _addIdeChat(
      folder,
      _newThread(projectAt(folder), inheritOrchestrator: true),
    );
  }

  /// Takes [thread], deleted or dropped, out of the IDE's tabs.
  void _closeIdeChats(AgentThread thread, {bool save = true}) {
    _ideChatsUnkept.remove(thread);
    for (final folder in [..._ideChats.keys]) {
      if (!_ideChats[folder]!.remove(thread)) continue;
      if (identical(_ideChatShown[folder], thread)) {
        _ideChatShown.remove(folder);
      }
      if (folder == _ideFolder || _windowFolders.contains(folder)) {
        _ensureIdeChat(folder);
      }
      if (save) _save();
    }
  }

  // --- Preferences ------------------------------------------------------------

  WorkspaceLayout get layout => _layout;
  WorkspaceLayout _layout = WorkspaceLayout.chat;
  set layout(WorkspaceLayout layout) {
    // The IDE has windows of its own: the one last in front shows.
    if (ideWindows case final route? when layout == WorkspaceLayout.ide) {
      route(null, null);
      return;
    }
    if (_layout == layout) return;
    _layout = layout;
    _markShownSeen();
    _save();
    notifyListeners();
  }

  /// Where "Open" in the title bar opens a project: the Fast Ide until the
  /// user picks another (kept with the rest, so an earlier pick stays).
  Editor get preferredEditor => _preferredEditor;
  Editor _preferredEditor = Editor.fastIde;
  set preferredEditor(Editor editor) {
    if (editor == _preferredEditor) return;
    _preferredEditor = editor;
    _save();
    notifyListeners();
  }

  /// The kernel a new agent starts with: the last one picked.
  KernelDescriptor get preferredKernel => _preferredKernel;
  KernelDescriptor _preferredKernel;

  /// The mode, model, context and effort a new agent starts with in [cwd]:
  /// the last ones picked, with the last model kept apart for each SSH host
  /// so a local model pick does not spill over onto remote servers (and vice
  /// versa).
  Map<String, String> _preferredSettingsFor(String? cwd) {
    final host = cwd == null ? null : RemoteLocation.hostOf(cwd);
    if (host == null) return Map.unmodifiable(_settings);
    final result = Map<String, String>.of(_settings)
      ..remove(KernelChoiceKind.model.name);
    if (_hostModels[host] case final model?) {
      result[KernelChoiceKind.model.name] = model;
    }
    return Map.unmodifiable(result);
  }

  /// The model a new agent starts on: Settings → Models' pick, else the
  /// one last picked; null for its kernel's own.
  String? get newAgentModel =>
      ModelProviders.current.defaultModel ??
      _settings[KernelChoiceKind.model.name];
  final Map<String, String> _settings = {};

  /// The model last picked on each SSH host, by host key: kept apart from
  /// local [_settings] so local and remote hosts keep independent defaults.
  final Map<String, String> _hostModels = {};

  /// Language servers the Fast Ide is not to recommend installing again.
  Set<String> get ignoredServerRecommendations =>
      Set.unmodifiable(_ignoredRecommendations);
  final Set<String> _ignoredRecommendations = {};

  /// Don't Show Again for this Language Server: kept between runs.
  void ignoreServerRecommendation(String serverId) {
    if (!_ignoredRecommendations.add(serverId)) return;
    _save();
    notifyListeners();
  }

  /// Each agent's choices, by session: those it opens with again.
  final Map<String, Map<String, String>> _agentSettings = {};

  /// [thread]'s choice of [kind] as kept for when it opens again (the
  /// model it runs on, say); null when none is.
  String? keptChoice(AgentThread thread, KernelChoiceKind kind) =>
      _agentSettings[thread.id]?[kind.name];

  /// Agents' choices kept, the most recent ones.
  static const _keptAgents = 500;

  // --- Sidebar ------------------------------------------------------------

  /// How the sidebar groups agents, by name; null for its default.
  String? get sidebarGrouping => _sidebarGrouping;
  String? _sidebarGrouping;
  set sidebarGrouping(String? grouping) {
    if (grouping == _sidebarGrouping) return;
    _sidebarGrouping = grouping;
    _save();
    notifyListeners();
  }

  /// Whether the sidebar group [group] (by key) is folded.
  bool isCollapsed(String group) => _collapsedGroups.contains(group);
  final Set<String> _collapsedGroups = {};

  void toggleCollapsed(String group) {
    if (!_collapsedGroups.remove(group)) _collapsedGroups.add(group);
    _save();
    notifyListeners();
  }

  /// [groups] (by key) folded, or unfolded, all at once (the sidebar's
  /// Collapse All and Expand All).
  void setCollapsed(Iterable<String> groups, bool collapsed) {
    final before = _collapsedGroups.length;
    collapsed
        ? _collapsedGroups.addAll(groups)
        : _collapsedGroups.removeAll(groups);
    if (_collapsedGroups.length == before) return;
    _save();
    notifyListeners();
  }

  /// Whether the sidebar lists archived agents.
  bool get showArchived => _showArchived;
  bool _showArchived = false;
  set showArchived(bool show) {
    if (show == _showArchived) return;
    _showArchived = show;
    _save();
    notifyListeners();
  }

  /// Whether the sidebar group [group] (by key) shows all its agents,
  /// not only the most recent ones.
  bool isExpanded(String group) => _expandedGroups.contains(group);
  final Set<String> _expandedGroups = {};

  void toggleExpanded(String group) {
    if (!_expandedGroups.remove(group)) _expandedGroups.add(group);
    _save();
    notifyListeners();
  }

  /// Whether [thread] is an AI-delegated temporary sub-conversation created by
  /// `session_new` / [attachChild] (`at == null`), excluding user-opened
  /// `/btw` side conversations (`at != null`).
  bool isDelegatedSubConversation(AgentThread thread) {
    if (_pendingAsides.containsKey(thread)) return true;
    final id = thread.id;
    if (id != null) {
      if (_asides[id] case final aside? when aside.at == null) {
        return true;
      }
    }
    final recordId = thread.record?.id;
    if (recordId != null && recordId != id) {
      if (_asides[recordId] case final aside? when aside.at == null) {
        return true;
      }
    }
    return false;
  }

  /// Whether the sidebar lists [thread]: not an orchestrator worker, not an
  /// AI-delegated temporary sub-conversation (`at == null`; user `/btw` with
  /// `at != null` stays visible), not a new agent nothing was sent to (but the
  /// one shown), nor one of a project not listed (the IDE's folder's, until it
  /// is sent something).
  bool listsInSidebar(AgentThread thread) =>
      !isOrchestratorWorkerThread(thread) &&
      !isDelegatedSubConversation(thread) &&
      _projects.contains(thread.project) &&
      !isAppFolder(thread.project.path) &&
      (!_isUntouched(thread) || _hasPane(thread));

  /// The sidebar's key for the group of [path]'s project.
  static String projectGroup(String path) => 'project:$path';

  static const _folderGroupPrefix = 'folder:';

  /// The sidebar's key for a parent folder group at [path] in the folder tree.
  static String folderGroup(String path) =>
      '$_folderGroupPrefix${normalizeFolderPath(path)}';

  /// Normalizes a local path for folder-tree grouping: Windows paths use
  /// backslashes and an uppercase drive letter.
  static String normalizeFolderPath(String path) {
    final context = hostContext(path);
    final normalized = context.normalize(path);
    return context.style == p.Style.windows
        ? capitalDrive(normalized)
        : normalized;
  }

  /// Normalized ancestor paths along [path] (root first). Returns empty for
  /// relative paths.
  static List<String> folderTreePaths(String path, {bool parentOnly = false}) {
    final context = hostContext(path);
    if (!context.isAbsolute(path)) return const [];
    final normalized = normalizeFolderPath(path);
    final target = parentOnly ? context.dirname(normalized) : normalized;
    final result = <String>[];
    var key = '';
    for (final part in context.split(target)) {
      key = key.isEmpty ? part : context.join(key, part);
      result.add(key);
    }
    return result;
  }

  /// Sessions pinned, by id, in the order the sidebar lists them; and
  /// archived. Claude Code keeps neither.
  final Set<String> _pinned = {}, _archived = {};
  final Map<String, DateTime> _pending = {};

  /// Session ids created internally by cross-agent orchestration workers:
  /// persisted so catalog refreshes / restarts never pull internal worker
  /// conversations into the user's formal sidebar conversation list.
  final Set<String> _orchestratorWorkerIds = {};
  static const _maxOrchestratorWorkerIds = 2000;

  /// Live orchestrator worker threads tracked by identity even before their
  /// kernel session id arrives. Kept in [_threads] so `SessionLinks.open(id)`
  /// and cold-start restoration can open them for 1-on-1 chat, while
  /// [listsInSidebar] hides them from the sidebar.
  final Set<AgentThread> _orchestratorWorkerThreads = Set.identity();
  final Set<AgentThread> _isolatedModelChoiceThreads = Set.identity();

  /// Coordinator `parentSessionId` bound to an orchestrator worker thread
  /// (before and after its kernel session id arrives), for usage roll-up and
  /// back-navigation resolution.
  final Map<AgentThread, String> _orchestratorParentByThread = Map.identity();
  final Map<String, String> _orchestratorParentBySessionId = {};

  /// Tracks direct user 1-on-1 messages sent inside orchestrator worker
  /// conversations (excluding history replay, `<agent-message>` items, and
  /// in-place `UserMessageItem.copyWith` updates on `TurnEnded`).
  final Set<AgentThread> _workerDirectWatchReady = Set.identity();
  final Map<AgentThread, Set<String>> _seenWorkerUserMessageKeys =
      Map.identity();

  /// Optional callback invoked when the user sends a direct 1-on-1 message in
  /// an orchestrator worker's native conversation view.
  void Function(String workerSessionId, String text)?
  onOrchestratorWorkerUserMessage;

  /// Resolves `<system-reminder>` notes for `[Session <id>: <title>]`
  /// references in a message sent from [thread] (wired by [SessionTools]).
  List<String> Function(AgentThread thread, String text)? sessionReferenceNotes;

  /// Whether [id] belongs to an internal orchestrator worker session rather
  /// than a formal user conversation.
  bool isOrchestratorWorkerSessionId(String id) =>
      _orchestratorWorkerIds.contains(id);

  /// Whether [thread] is an orchestrator worker thread (hidden from the
  /// sidebar, even before its kernel session id arrives or while open in a
  /// pane).
  bool isOrchestratorWorkerThread(AgentThread thread) {
    if (_orchestratorWorkerThreads.contains(thread)) return true;
    final id = thread.id;
    if (id != null &&
        (_orchestratorWorkerIds.contains(id) ||
            OrchestratorRuntimeRegistry.isHiddenWorkerSession(id))) {
      return true;
    }
    final recordId = thread.record?.id;
    if (recordId != null &&
        (_orchestratorWorkerIds.contains(recordId) ||
            OrchestratorRuntimeRegistry.isHiddenWorkerSession(recordId))) {
      return true;
    }
    return false;
  }

  /// Coordinator session id that owns worker [sessionId], if known.
  String? orchestratorParentSessionIdOf(String sessionId) =>
      _orchestratorParentBySessionId[sessionId];

  bool _wouldCreateAsideCycle(String childId, String parentId) {
    if (childId.isEmpty || parentId.isEmpty || childId == parentId) {
      return true;
    }
    final visited = <String>{childId};
    String? cur = parentId;
    while (cur != null && cur.isNotEmpty) {
      if (!visited.add(cur)) return true;
      cur = _asides[cur]?.parent;
    }
    return false;
  }

  /// Parent session id of an AI-delegated sub-conversation attached via
  /// [attachChild] (`at == null`), excluding user-opened `/btw` side chats
  /// (`at != null`), for usage roll-up without marking it as a hidden
  /// orchestrator worker.
  String? childParentSessionIdOf(String sessionId) {
    final aside = _asides[sessionId];
    if (aside == null || aside.at != null) return null;
    final parent = aside.parent;
    if (parent.isEmpty || parent == sessionId) return null;
    return parent;
  }

  /// All session ids of AI-delegated sub-conversations attached under
  /// [parentSessionId] (`at == null`), excluding user-opened `/btw` side chats
  /// (`at != null`), for usage roll-up.
  Set<String> attachedChildSessionIdsOf(String parentSessionId) {
    final parent = parentSessionId.trim();
    if (parent.isEmpty) return const {};
    return {
      for (final entry in _asides.entries)
        if (entry.value.at == null &&
            entry.value.parent == parent &&
            entry.key != parent)
          entry.key,
    };
  }

  /// All known orchestrator worker session ids owned by [parentSessionId].
  Set<String> orchestratorChildSessionIdsOf(String parentSessionId) {
    final parent = parentSessionId.trim();
    if (parent.isEmpty) return const {};
    return {
      for (final entry in _orchestratorParentBySessionId.entries)
        if (entry.value == parent && entry.key != parent) entry.key,
    };
  }

  /// Coordinator session id that owns worker [thread], if known.
  String? orchestratorParentSessionIdOfThread(AgentThread thread) =>
      _orchestratorParentByThread[thread] ??
      switch (thread.id) {
        final id? => _orchestratorParentBySessionId[id],
        null => null,
      };

  /// Records [childSessionId] as belonging to coordinator [parentSessionId]
  /// (persisted for usage roll-up and cold-start back navigation).
  void recordOrchestratorParentSession(
    String childSessionId,
    String parentSessionId,
  ) {
    final child = childSessionId.trim();
    final parent = parentSessionId.trim();
    if (child.isEmpty || parent.isEmpty || child == parent) return;
    final changed = _orchestratorParentBySessionId[child] != parent;
    _orchestratorParentBySessionId[child] = parent;
    while (_orchestratorParentBySessionId.length > _maxOrchestratorWorkerIds) {
      _orchestratorParentBySessionId.remove(
        _orchestratorParentBySessionId.keys.first,
      );
    }
    UsageLedger.registerParentSession(child, parent);
    if (changed) _save();
  }

  /// Records [id] as an internal orchestrator worker session and marks any
  /// existing [AgentThread] with that id as hidden from the sidebar while
  /// keeping it in [_threads] so `SessionLinks.open(id)` can open it natively.
  void markOrchestratorWorkerSession(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return;
    final added = _orchestratorWorkerIds.add(trimmed);
    while (_orchestratorWorkerIds.length > _maxOrchestratorWorkerIds) {
      _orchestratorWorkerIds.remove(_orchestratorWorkerIds.first);
    }
    var changed = false;
    for (final thread in _threads) {
      if (thread.record?.id == trimmed ||
          (thread.isOpen && thread.session.sessionId == trimmed)) {
        if (_orchestratorWorkerThreads.add(thread)) changed = true;
        if (_asides.remove(trimmed) != null) changed = true;
        if (_pendingAsides.remove(thread) != null) changed = true;
      }
    }
    if (added && _store != null) {
      unawaited(OrchestratorBoardStore.instance.recordWorkerId(trimmed));
    }
    if (added || changed) _save();
    if (changed) notifyListeners();
  }

  void _setPinnedIds(Iterable<String> ids) {
    final ordered = {...ids};
    _pinned
      ..clear()
      ..addAll(ordered);
  }

  /// [threads] (pinned ones) as the user ordered them: the last pinned on
  /// top, those not yet with an id above all.
  List<AgentThread> inPinnedOrder(Iterable<AgentThread> threads) {
    final rank = {for (final (i, id) in _pinned.indexed) id: i};
    final ranked = [
      for (final thread in threads)
        if (rank[thread.id] != null) thread,
    ]..sort((a, b) => rank[a.id]!.compareTo(rank[b.id]!));
    return [
      for (final thread in threads)
        if (rank[thread.id] == null) thread,
      ...ranked,
    ];
  }

  /// Pins what of [ordered] is not, and has them listed in that order while
  /// preserving the relative positions of pinned threads not shown in the
  /// Pinned group (e.g. promoted to Pending or on another host).
  void reorderPinned(List<AgentThread> ordered) {
    final existing = _pinned.toList();
    for (final thread in ordered) {
      thread.pinned = true;
      _keepMarks(thread, save: false);
    }
    final ids = [for (final thread in ordered) ?thread.id];
    final moved = ids.toSet();
    final existingSet = existing.toSet();
    final hasHidden = existing.any((id) => !moved.contains(id));
    if (!hasHidden) {
      _setPinnedIds([...ids, ..._pinned]);
    } else if (ids.every(existingSet.contains)) {
      // Pure reorder among visible pinned threads: keep hidden pinned threads
      // at their exact slots and fill the visible slots in the new order.
      final next = ids.iterator;
      final merged = <String>[];
      for (final id in existing) {
        if (!moved.contains(id)) {
          merged.add(id);
        } else if (next.moveNext()) {
          merged.add(next.current);
        }
      }
      _setPinnedIds([...merged, ..._pinned]);
    } else {
      // Includes newly pinned threads: anchor each hidden pinned thread after
      // the preceding visible pinned thread it originally followed.
      final afterAnchor = <String?, List<String>>{};
      String? lastVisible;
      for (final id in existing) {
        if (moved.contains(id)) {
          lastVisible = id;
        } else {
          (afterAnchor[lastVisible] ??= []).add(id);
        }
      }
      final merged = <String>[
        ...?afterAnchor[null],
        for (final id in ids) ...[
          id,
          if (existingSet.contains(id)) ...?afterAnchor[id],
        ],
      ];
      _setPinnedIds([...merged, ..._pinned]);
    }
    _save();
    notifyListeners();
  }

  /// The order the user dragged each project's agents in, by path: ids,
  /// top first. A project not here lists them newest first.
  final Map<String, List<String>> _order = {};

  /// Whether [project]'s agents are in the order the user dragged them in,
  /// rather than newest first.
  bool isManuallyOrdered(Project project) => _order.containsKey(project.path);

  /// [threads] (of [project], newest first) as the user ordered them:
  /// those not ordered yet (e.g. new) on top, newest first.
  List<AgentThread> inProjectOrder(Project project, List<AgentThread> threads) {
    final order = _order[project.path];
    if (order == null) return threads;
    final rank = {for (final (i, id) in order.indexed) id: i};
    final ranked = [
      for (final thread in threads)
        if (rank[thread.id] != null) thread,
    ]..sort((a, b) => rank[a.id]!.compareTo(rank[b.id]!));
    return [
      for (final thread in threads)
        if (rank[thread.id] == null) thread,
      ...ranked,
    ];
  }

  /// The conversations [from]'s message may refer to (see the composer's
  /// `@`): those the sidebar lists, not archived, with a session to find
  /// them by, but [from] itself; under their projects, in the sidebar's
  /// order of both.
  List<({Project project, List<AgentThread> threads})> mentionable(
    AgentThread? from,
  ) {
    final threads = [
      for (final thread in _threads)
        if (!identical(thread, from) &&
            !thread.archived &&
            thread.id != null &&
            listsInSidebar(thread))
          thread,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return [
      for (final project in sidebarProjects)
        if (inProjectOrder(project, [
              for (final thread in threads)
                if (thread.project == project) thread,
            ])
            case final listed when listed.isNotEmpty)
          (project: project, threads: listed),
    ];
  }

  /// Lists [project]'s agents in the order of [ordered] from now on.
  void reorder(
    Project project,
    List<AgentThread> ordered, {
    bool unpin = false,
  }) {
    if (unpin) {
      for (final thread in ordered) {
        if (thread.project != project) continue;
        thread.pinned = false;
        _keepMarks(thread, save: false);
      }
    }
    final ids = [for (final thread in ordered) ?thread.id];
    final listed = ids.toSet();
    _order[project.path] = [
      ...ids,
      // Those not listed now (e.g. archived) keep their place after.
      for (final id in _order[project.path] ?? const <String>[])
        if (!listed.contains(id)) id,
    ];
    _save();
    notifyListeners();
  }

  /// Lists [project]'s agents newest first again.
  void sortByTime(Project project) {
    if (_order.remove(project.path) == null) return;
    _save();
    notifyListeners();
  }

  /// Projects the user took off the sidebar, by path, and when: listed
  /// again once opened, or asked something since (see [_unhide]).
  final Map<String, DateTime> _hiddenProjects = {};

  bool _isNonAppHidden(Project project) =>
      _hiddenProjects.containsKey(project.path) ||
      _hiding.contains(project.path) ||
      _isUnopenedTemp(project.path);

  bool isHidden(Project project) =>
      _isNonAppHidden(project) || isAppFolder(project.path);

  /// Whether [thread] is both listed in the sidebar and belongs to a visible
  /// (non-hidden) project, evaluating [isAppFolder] at most once.
  bool isVisibleInSidebar(AgentThread thread) =>
      !_isNonAppHidden(thread.project) && listsInSidebar(thread);

  /// Whether [path] is in the system's temporary folder and was never
  /// opened here, nor sent anything from here: an agent's clone to run
  /// other agents in with `claude -p`, say, whose sessions are no
  /// conversations of the user's.
  bool _isUnopenedTemp(String path) =>
      !_folders.contains(path) &&
      !_workspaces.containsKey(path) &&
      inTempFolder(path);

  /// Whether a path is in the system's temporary folder (see
  /// [isTempFolder]); tests, whose projects are in `/tmp`, have none.
  @visibleForTesting
  static bool Function(String path) inTempFolder = isTempFolder;

  /// The setup of agents in a folder the app keeps for itself, by its path;
  /// null for a project's (see [AgentSetup]). Set, those folders' agents
  /// shown (kept from before, say) are shown no longer.
  AgentSetup? Function(String path)? get agentSetup => _agentSetup;
  AgentSetup? Function(String path)? _agentSetup;
  set agentSetup(AgentSetup? Function(String path)? setup) {
    _agentSetup = setup;
    if (setup != null) _leaveAppFolders();
  }

  /// The agents of the app's own folders (a bot's) out of the panes: never
  /// shown here, their user on the phone.
  void _leaveAppFolders() {
    for (final thread in _threads) {
      if (isAppFolder(thread.project.path)) _grid.forget(thread);
    }
    final shown = [
      for (final thread in _grid.panes)
        if (isAppFolder(thread.project.path)) thread,
    ];
    if (shown.isEmpty) return;
    for (final thread in shown) {
      if (_grid.uncover(thread) == null) _grid.remove(thread);
    }
    if (_grid.isEmpty) {
      _selected = null;
      final latest = [
        for (final thread in _threads)
          if (!thread.archived && listsInSidebar(thread)) thread,
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      if (latest.isEmpty) {
        create();
        return;
      }
      _focus(latest.first);
    } else if (_selected == null || shown.contains(_selected)) {
      _focus(_grid.panes.first);
    }
    notifyListeners();
  }

  String? _appFolderRoot;
  String? _appFolderRootTrimmed;
  String? _appFolderRootWindowsNorm;
  final Map<String, bool> _appFolderRootCache = {};

  static String _trimTrailingSeparators(String value) {
    var trimmed = value;
    while (trimmed.length > 1 &&
        (trimmed.endsWith('/') || trimmed.endsWith('\\'))) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  /// Normalizes a Windows absolute path (drive-letter `X:\...` / `X:/...` or
  /// UNC `\\server\share...` / `//server/share...`) to lowercase forward-slash
  /// form without calling `Directory.current`. Returns null for relative,
  /// drive-relative (`C:foo`), root-relative (`\foo`), device (`\\?\`, `\\.\`),
  /// or paths containing `.` / `..` segments so callers fall back to
  /// [p.Context].
  @visibleForTesting
  static String? normalizeWindowsAbsolutePath(String path) {
    if (path.length < 3) return null;
    final c0 = path.codeUnitAt(0);
    final c1 = path.codeUnitAt(1);
    final c2 = path.codeUnitAt(2);
    bool isSep(int unit) => unit == 0x2F || unit == 0x5C;

    final StringBuffer out;
    int start;
    var minSegments = 0;

    if (((c0 >= 0x41 && c0 <= 0x5A) || (c0 >= 0x61 && c0 <= 0x7A)) &&
        c1 == 0x3A &&
        isSep(c2)) {
      out = StringBuffer()
        ..writeCharCode(c0 | 0x20)
        ..write(':/');
      start = 3;
    } else if (isSep(c0) && isSep(c1)) {
      if (isSep(c2) || c2 == 0x3F || c2 == 0x2E) return null;
      out = StringBuffer('//');
      start = 2;
      minSegments = 2;
    } else {
      return null;
    }

    var segments = 0;
    var i = start;
    while (i < path.length) {
      final sepStart = i;
      while (i < path.length && isSep(path.codeUnitAt(i))) {
        i++;
      }
      if (minSegments == 2 && segments == 1 && i - sepStart > 1) return null;
      if (i >= path.length) break;
      final segStart = i;
      while (i < path.length && !isSep(path.codeUnitAt(i))) {
        i++;
      }
      final segLen = i - segStart;
      if (segLen == 1 && path.codeUnitAt(segStart) == 0x2E) return null;
      if (segLen == 2 &&
          path.codeUnitAt(segStart) == 0x2E &&
          path.codeUnitAt(segStart + 1) == 0x2E) {
        return null;
      }
      if (segments > 0) out.write('/');
      out.write(path.substring(segStart, i).toLowerCase());
      segments++;
    }

    if (segments < minSegments) return null;
    return out.toString();
  }

  /// Whether [path] equals or is within [root], using zero-syscall fast paths
  /// for POSIX and Windows absolute paths before falling back to [context].
  @visibleForTesting
  static bool isPathWithinOrEqual(
    String root,
    String path, {
    p.Context? context,
    String? preTrimmedRoot,
    String? preNormalizedWindowsRoot,
  }) {
    if (root.isEmpty) return false;
    if (path == root) return true;
    final ctx = context ?? p.context;
    if (!RemoteLocation.isRemote(root) && RemoteLocation.isRemote(path)) {
      return false;
    }
    if (ctx.style == p.Style.posix) {
      final trimmed = preTrimmedRoot ?? _trimTrailingSeparators(root);
      if (trimmed.length > 1 &&
          trimmed.startsWith('/') &&
          path.startsWith('/') &&
          !trimmed.contains('..') &&
          !trimmed.contains('//') &&
          !path.contains('..') &&
          !path.contains('//')) {
        if (path == trimmed) return true;
        return path.length > trimmed.length &&
            path.startsWith(trimmed) &&
            path.codeUnitAt(trimmed.length) == 0x2F;
      }
    } else if (ctx.style == p.Style.windows) {
      final normRoot =
          preNormalizedWindowsRoot ?? normalizeWindowsAbsolutePath(root);
      if (normRoot != null) {
        final normPath = normalizeWindowsAbsolutePath(path);
        if (normPath != null) {
          if (normPath == normRoot) return true;
          if (normRoot.endsWith('/')) {
            return normPath.startsWith(normRoot);
          }
          return normPath.length > normRoot.length &&
              normPath.startsWith(normRoot) &&
              normPath.codeUnitAt(normRoot.length) == 0x2F;
        }
      }
    }
    return ctx.isWithin(root, path);
  }

  /// The folder the app keeps its own things in (the bots'), whose every
  /// folder is its own: never listed, even one whose bot is gone.
  String? get appFolderRoot => _appFolderRoot;
  set appFolderRoot(String? value) {
    _appFolderRoot = value;
    _appFolderRootCache.clear();
    if (value == null || value.isEmpty) {
      _appFolderRootTrimmed = null;
      _appFolderRootWindowsNorm = null;
      return;
    }
    _appFolderRootTrimmed = _trimTrailingSeparators(value);
    _appFolderRootWindowsNorm = normalizeWindowsAbsolutePath(value);
  }

  /// Whether [path] is a folder the app keeps for itself: never listed.
  bool isAppFolder(String path) {
    if (agentSetup?.call(path) != null) return true;
    final root = _appFolderRoot;
    if (root == null) return false;
    if (path == root) return true;
    final cached = _appFolderRootCache[path];
    if (cached != null) return cached;
    final result = isPathWithinOrEqual(
      root,
      path,
      preTrimmedRoot: _appFolderRootTrimmed,
      preNormalizedWindowsRoot: _appFolderRootWindowsNorm,
    );
    if (_appFolderRootCache.length < 1024 &&
        (RemoteLocation.isRemote(path) ||
            (p.style == p.Style.posix && path.startsWith('/')) ||
            (p.style == p.Style.windows &&
                normalizeWindowsAbsolutePath(path) != null))) {
      _appFolderRootCache[path] = result;
    }
    return result;
  }

  /// [settings] with those of the app's folder [cwd] over them.
  Map<String, String> _setUp(String? cwd, Map<String, String> settings) =>
      switch (cwd == null ? null : agentSetup?.call(cwd)) {
        final setup? => {...settings, ...setup.settings},
        null => settings,
      };

  /// Takes [project] off the sidebar; nothing of it is deleted.
  void hideProject(Project project) {
    _hiddenProjects[project.path] = DateTime.now();
    _save();
    notifyListeners();
  }

  void _unhide(String path) {
    if (_hiddenProjects.remove(path) != null) _save();
    _listUnlisted(path);
  }

  /// Lists the sessions of the remote project at [path], back on the
  /// sidebar, if they were not asked for (see [_unlisted]).
  void _listUnlisted(String path) {
    if (_unlisted.remove(path)) unawaited(_listKept(_project(path)));
  }

  /// Lists deferred remote projects whose host is now shown in the sidebar.
  void _listShownRemoteProjects() {
    if (_unlisted.isEmpty) return;
    final due = <String>[];
    for (final path in _unlisted) {
      final project = _project(path);
      if (isHidden(project)) continue;
      if (listsHost(project.host)) due.add(path);
    }
    for (final path in due) {
      _unlisted.remove(path);
      unawaited(_listKept(_project(path)));
    }
  }

  /// The order the user dragged projects in, by path.
  final List<String> _projectOrder = [];

  /// The projects the user pinned, by path, in their order on top.
  final List<String> _pinnedProjects = [];

  bool isPinnedProject(Project project) =>
      _pinnedProjects.contains(project.path);

  /// Pins [project] (on top of those pinned) or unpins it (on top of the
  /// rest, as if never dragged).
  void setPinnedProject(Project project, bool pinned) {
    if (isPinnedProject(project) == pinned) return;
    if (pinned) {
      _pinnedProjects.insert(0, project.path);
    } else {
      _pinnedProjects.remove(project.path);
      _projectOrder.remove(project.path);
    }
    _save();
    notifyListeners();
  }

  /// How the projects not pinned are ordered: as chosen; else by their
  /// agents' time, unless the user dragged some already (from before there
  /// was a choice: their order kept).
  ProjectSort get projectSort =>
      _projectSort ??
      (_projectOrder.isEmpty ? ProjectSort.recent : ProjectSort.manual);
  ProjectSort? _projectSort;
  set projectSort(ProjectSort sort) {
    if (sort == _projectSort) return;
    _projectSort = sort;
    _save();
    notifyListeners();
  }

  /// The projects the sidebar lists, in its order: those pinned first; then
  /// by [projectSort] the others, their latest agent's first or as the user
  /// dragged them (those not dragged yet, e.g. new, before).
  List<Project> get sidebarProjects {
    if (_sidebarProjects case final projects?) return projects;
    // Asked of each of the sidebar's groups as it builds, and of each key:
    // ordered once for the work at hand, again after it (a project's
    // activity, a bot's folder change without a notice) or a change.
    scheduleMicrotask(() => _sidebarProjects = null);
    return _sidebarProjects = List.unmodifiable(_orderSidebarProjects());
  }

  List<Project>? _sidebarProjects;

  List<Project> _orderSidebarProjects() {
    final shown = [
      for (final project in _projects)
        if (!isHidden(project)) project,
    ];
    final pinRank = {for (final (i, path) in _pinnedProjects.indexed) path: i};
    final pinned = [
      for (final project in shown)
        if (pinRank[project.path] != null) project,
    ]..sort((a, b) => pinRank[a.path]!.compareTo(pinRank[b.path]!));
    final rest = [
      for (final project in shown)
        if (pinRank[project.path] == null) project,
    ];
    if (projectSort == ProjectSort.recent) {
      return [...pinned, ..._byActivity(rest)];
    }
    final rank = {for (final (i, path) in _projectOrder.indexed) path: i};
    final ranked = [
      for (final project in rest)
        if (rank[project.path] != null) project,
    ]..sort((a, b) => rank[a.path]!.compareTo(rank[b.path]!));
    return [
      ...pinned,
      for (final project in rest)
        if (rank[project.path] == null) project,
      ...ranked,
    ];
  }

  /// [projects] by their latest agent's time, the most recent first; those
  /// with none yet (their agents not read yet, say) after, as they were.
  List<Project> _byActivity(List<Project> projects) {
    final latest = <Project, DateTime>{};
    for (final thread in _threads) {
      // Only one asked something: a new agent, still empty, is no activity.
      if (thread.id == null) continue;
      final time = latest[thread.project];
      if (time == null || thread.updatedAt.isAfter(time)) {
        latest[thread.project] = thread.updatedAt;
      }
    }
    final at = {for (final (i, project) in projects.indexed) project: i};
    return [...projects]..sort((a, b) {
      final (ta, tb) = (latest[a], latest[b]);
      if (ta != null && tb != null && ta != tb) return tb.compareTo(ta);
      if ((ta == null) != (tb == null)) return ta == null ? 1 : -1;
      return at[a]!.compareTo(at[b]!);
    });
  }

  // --- SSH hosts ------------------------------------------------------------

  /// The SSH hosts the user added, in that order.
  final List<String> _sshHosts = [];

  /// The SSH hosts the sidebar switches to, besides this machine: those
  /// added, then those of listed projects (opened before hosts were kept).
  List<String> get sshHosts => {
    ..._sshHosts,
    for (final project in sidebarProjects) ?project.host,
  }.toList();

  /// Keeps [host] among [sshHosts], with no project there yet. Added
  /// again, its projects taken off with it ([removeSshHost]) are listed
  /// again; not those the user took off one by one ([hideProject]), nor
  /// any as it is connected to again, kept already.
  void addSshHost(String host) {
    if (_sshHosts.contains(host)) return;
    _sshHosts.add(host);
    final hidden = {
      for (final project in _projects)
        if (project.host == host) project.path: ?_hiddenProjects[project.path],
      for (final path in [..._folders, ..._recentFolders])
        if (RemoteLocation.hostOf(path) == host) path: ?_hiddenProjects[path],
    };
    if (hidden.isNotEmpty) {
      // Taken off with the host: at the time it went, the last.
      final removed = hidden.values.reduce((a, b) => a.isAfter(b) ? a : b);
      hidden.forEach((path, since) {
        if (since == removed) {
          _hiddenProjects.remove(path);
          _listUnlisted(path);
        }
      });
    }
    _save();
    notifyListeners();
  }

  /// Takes [host] off, its projects off the sidebar ([hideProject]):
  /// nothing of them is deleted. What the form saved of it goes.
  void removeSshHost(String host) {
    _sshHosts.remove(host);
    _sshServers.remove(host);
    final now = DateTime.now();
    for (final project in _projects) {
      // Those off already stay as they were (see [addSshHost]).
      if (project.host == host) {
        _hiddenProjects.putIfAbsent(project.path, () => now);
      }
    }
    for (final path in [..._folders, ..._recentFolders]) {
      if (RemoteLocation.hostOf(path) == host) {
        _hiddenProjects.putIfAbsent(path, () => now);
      }
    }
    if (_sidebarHost == host) _sidebarHost = null;
    _save();
    notifyListeners();
  }

  /// The SSH host whose projects and agents the sidebar lists; null for
  /// this machine's (and while there is no host to switch to, or it lists
  /// all of them, [sidebarAllHosts]).
  String? get sidebarHost => switch (_sidebarHost) {
    final host? when !sidebarAllHosts && _isSshHost(host) => host,
    _ => null,
  };
  String? _sidebarHost;
  set sidebarHost(String? host) {
    if (host == _sidebarHost && !_sidebarAll) return;
    _sidebarHost = host;
    _sidebarAll = false;
    _save();
    notifyListeners();
    _listShownRemoteProjects();
  }

  /// Whether the sidebar lists the projects and agents of this machine and
  /// of every SSH host together (while there are hosts).
  bool get sidebarAllHosts => _sidebarAll && _isSshHost(null);
  bool _sidebarAll = false;

  /// Whether [host] is among [sshHosts] (any is, for null), without
  /// ordering the sidebar's projects: the sidebar asks it of each agent it
  /// lists ([listsHost]), on every key the window resolves.
  bool _isSshHost(String? host) =>
      (host == null ? _sshHosts.isNotEmpty : _sshHosts.contains(host)) ||
      _projects.any(
        (project) =>
            project.host != null &&
            (host == null || project.host == host) &&
            !isHidden(project),
      );
  set sidebarAllHosts(bool all) {
    if (all == _sidebarAll) return;
    _sidebarAll = all;
    _save();
    notifyListeners();
    if (all) _listShownRemoteProjects();
  }

  /// Whether the sidebar lists what is on [host] (this machine for null).
  bool listsHost(String? host) => sidebarAllHosts || host == sidebarHost;

  /// The projects the sidebar lists where it is: on its host, or all.
  List<Project> get sidebarProjectsHere =>
      sidebarAllHosts ? sidebarProjects : sidebarProjectsOn(sidebarHost);

  /// The servers the user saved with the app's form, by host (see
  /// [SshServer]): reached as saved rather than as the host's text says.
  final Map<String, SshServer> _sshServers = {};
  Map<String, SshServer> get sshServers => Map.unmodifiable(_sshServers);

  /// Saves [server] as [host]'s, kept among [sshHosts] and called [name]
  /// (by itself for none).
  void saveSshServer(String host, SshServer server, {String? name}) {
    _sshServers[host] = server;
    if (!_sshHosts.contains(host)) _sshHosts.add(host);
    name = name?.trim();
    if (name == null || name.isEmpty || name == host) {
      _hostNames.remove(host);
    } else {
      _hostNames[host] = name;
    }
    _save();
    notifyListeners();
  }

  /// Names the user gave SSH hosts, by host.
  final Map<String, String> _hostNames = {};

  /// What the app calls [host]: the name the user gave it, else itself (a
  /// WSL distribution by its name).
  String hostLabel(String host) =>
      _hostNames[host] ?? RemoteLocation.hostName(host);

  /// What a pane says [project] is: its name, and on another computer
  /// that computer's ([hostLabel]), `api · devbox`.
  String projectLabel(Project project) => switch (project.host) {
    final host? => '${project.name} · ${hostLabel(host)}',
    null => project.name,
  };

  /// Calls [host] [name]; by itself again when null or empty.
  void renameHost(String host, String? name) {
    name = name?.trim();
    final before = _hostNames[host];
    if (name == null || name.isEmpty || name == host) {
      _hostNames.remove(host);
    } else {
      _hostNames[host] = name;
    }
    if (_hostNames[host] == before) return;
    _save();
    notifyListeners();
  }

  /// What an SSH host's icon is kept under, as a project's is (see
  /// [iconOf], [setIcon]): a project of no folder, named after it.
  Project hostIconProject(String host) =>
      Project(hostLabel(host), '$_hostIcon$host');
  static const _hostIcon = 'ssh-host:';

  /// [sidebarProjects] on [host] (this machine's for null).
  List<Project> sidebarProjectsOn(String? host) => [
    for (final project in sidebarProjects)
      if (project.host == host) project,
  ];

  /// The sidebar lists where an agent picked is: its host's.
  void _followInSidebar(AgentThread thread) {
    final host = thread.project.host;
    if (listsHost(host) || isHidden(thread.project)) return;
    _sidebarHost = host;
    _save();
    _listShownRemoteProjects();
  }

  /// Moves [project] in [sidebarProjects] to just before [before], or
  /// last, among those pinned or among the rest, as it is (last there when
  /// [before] is of the others): all listed are in the user's order from
  /// then on, [ProjectSort.manual] (one not pinned dragged).
  void moveProject(Project project, {Project? before}) {
    final pinned = isPinnedProject(project);
    final order = [
      for (final other in sidebarProjects)
        if (isPinnedProject(other) == pinned && other != project) other,
    ];
    final at = before == null ? -1 : order.indexOf(before);
    order.insert(at < 0 ? order.length : at, project);
    final paths = [for (final project in order) project.path];
    final kept = pinned ? _pinnedProjects : _projectOrder;
    final rest = [
      for (final path in kept)
        if (!paths.contains(path)) path,
    ];
    kept
      ..clear()
      ..addAll([...paths, ...rest]);
    if (!pinned) _projectSort = ProjectSort.manual;
    _save();
    notifyListeners();
  }

  /// Pins or unpins [threads], saving and notifying once.
  void setPinnedAll(Iterable<AgentThread> threads, bool pinned) {
    final ordered = threads.toSet().toList();
    var changed = false;
    for (final thread in pinned ? ordered.reversed : ordered) {
      changed = _setPinned(thread, pinned, save: false) || changed;
    }
    if (!changed) return;
    _save();
    notifyListeners();
  }

  /// Returns hidden orchestrator worker threads owned by [parent] so archive
  /// and delete operations cascade cleanly without leaving orphan workers.
  List<AgentThread> _hiddenWorkersOf(AgentThread parent) {
    final parentId = parent.id;
    final parentFallback = parent.record?.id;
    return [
      for (final candidate in _threads)
        if (!identical(candidate, parent) &&
            isOrchestratorWorkerThread(candidate) &&
            ((parentId != null &&
                    parentId.isNotEmpty &&
                    orchestratorParentSessionIdOfThread(candidate) ==
                        parentId) ||
                (parentFallback != null &&
                    parentFallback.isNotEmpty &&
                    orchestratorParentSessionIdOfThread(candidate) ==
                        parentFallback)))
          candidate,
    ];
  }

  /// Archives or unarchives [threads], saving and notifying once.
  void setArchivedAll(Iterable<AgentThread> threads, bool archived) {
    // Their asides and owned hidden workers with them.
    final selected = {
      ...threads,
      for (final t in threads) ...asidesOf(t),
      for (final t in threads) ..._hiddenWorkersOf(t),
    };
    var changed = false;
    for (final thread in selected) {
      changed =
          _setArchived(thread, archived, leave: false, save: false) || changed;
    }
    if (!changed) return;
    if (archived) _leaveMany(selected);
    _save();
    notifyListeners();
  }

  /// Deletes [threads], stopping them and removing their catalog records.
  void deleteAll(Iterable<AgentThread> threads) {
    // Their asides and owned hidden workers with them.
    final selected = {
      ...threads,
      for (final t in threads) ...asidesOf(t),
      for (final t in threads) ..._hiddenWorkersOf(t),
    };
    var changed = false;
    for (final thread in selected) {
      changed = _delete(thread, leave: false, save: false) || changed;
    }
    if (!changed) return;
    _leaveMany(selected);
    // Kept until they left, for an aside to give way to its parent.
    final ids = {for (final thread in _threads) ?thread.id};
    _asides.removeWhere((id, _) => !ids.contains(id));
    _save();
    notifyListeners();
  }

  // --- Deleting a moment later ----------------------------------------------

  /// How long a deletion waits to be done ([deleteLater],
  /// [hideProjectLater], [deleteWorkspaceLater]), shown done meanwhile: as
  /// long as it can be called off.
  static const deleteDelay = Duration(seconds: 5);

  /// What waits to be done ([_later]).
  final Set<Timer> _waiting = {};

  /// Does [act] once [deleteDelay] is over. What calls it off is given
  /// back, [calledOff] then putting things as they were.
  VoidCallback _later(VoidCallback act, VoidCallback calledOff) {
    late final Timer timer;
    timer = Timer(deleteDelay, () {
      _waiting.remove(timer);
      act();
    });
    _waiting.add(timer);
    return () {
      if (!_waiting.remove(timer) || _disposed) return;
      timer.cancel();
      calledOff();
      notifyListeners();
    };
  }

  /// The agents to be deleted once [deleteDelay] is over ([deleteLater]).
  final Set<AgentThread> _deleting = {};

  /// Deletes [threads] (their asides with them) as [deleteAll] does, once
  /// [deleteDelay] is over; what calls it off is given back. Meanwhile
  /// nothing of them changes (nor if the app quits first), but they are
  /// not in [threads], so not on the sidebar nor the phone, nor in a pane.
  VoidCallback deleteLater(Iterable<AgentThread> threads) {
    final selected = {
      ...threads,
      for (final t in threads) ...asidesOf(t),
      for (final t in threads) ..._hiddenWorkersOf(t),
    }..removeWhere((t) => !_threads.contains(t) || _deleting.contains(t));
    if (selected.isEmpty) return () {};
    _deleting.addAll(selected);
    _leaveMany(selected);
    notifyListeners();
    return _later(() {
      _deleting.removeAll(selected);
      deleteAll(selected.where(_threads.contains));
    }, () => _deleting.removeAll(selected));
  }

  /// The projects to be taken off the sidebar once [deleteDelay] is over,
  /// by path ([hideProjectLater], [deleteWorkspaceLater]): hidden
  /// meanwhile, nothing kept of it.
  final Set<String> _hiding = {};

  /// [hideProject] once [deleteDelay] is over; what calls it off is given
  /// back.
  VoidCallback hideProjectLater(Project project) =>
      _hideLater(project.path, () => hideProject(project));

  /// [deleteWorkspace] once [deleteDelay] is over; what calls it off is
  /// given back.
  VoidCallback deleteWorkspaceLater(ProjectWorkspace workspace) =>
      _hideLater(workspace.path, () => deleteWorkspace(workspace));

  VoidCallback _hideLater(String path, VoidCallback act) {
    if (!_hiding.add(path)) return () {};
    notifyListeners();
    return _later(() {
      _hiding.remove(path);
      act();
    }, () => _hiding.remove(path));
  }

  /// Archives [project]'s agents (not a new one nothing was sent to): the
  /// folder goes with them, off the sidebar, its agents under Archived
  /// (back once one is unarchived, or the folder opened).
  void archiveAll(Project project) {
    setArchivedAll([
      for (final thread in [..._threads])
        if (thread.project == project && !thread.archived && !thread.untouched)
          thread,
    ], true);
    if (_threads.any((t) => t.project == project && t.archived)) {
      hideProject(project);
    }
  }

  /// Unarchives every archived agent ([where] there is one, those it takes).
  void unarchiveAll({bool Function(AgentThread thread)? where}) {
    for (final thread in _threads) {
      if (!thread.archived || !(where?.call(thread) ?? true)) continue;
      thread.archived = false;
      _keepMarks(thread);
      _unhide(thread.project.path);
    }
    notifyListeners();
  }

  /// Deletes every archived agent ([where] there is one, those it takes),
  /// each as [delete] does.
  void deleteArchived({bool Function(AgentThread thread)? where}) {
    deleteAll([
      for (final thread in [..._threads])
        if (thread.archived && (where?.call(thread) ?? true)) thread,
    ]);
  }

  // --- Workspaces -------------------------------------------------------------

  /// Where workspaces' folders are made.
  final ProjectWorkspaceDirectories workspaceDirectories;

  /// The multi-folder workspaces, by their folder's path, oldest first.
  final Map<String, ProjectWorkspace> _workspaces = {};

  List<ProjectWorkspace> get workspaces =>
      List.unmodifiable(_workspaces.values);

  /// The workspace whose folder is [path]; null for a folder's project.
  ProjectWorkspace? workspaceAt(String path) => _workspaces[path];

  /// [project]'s workspace; null when it is a folder.
  ProjectWorkspace? workspaceOf(Project project) => _workspaces[project.path];

  /// The folders added to projects' own, by the project's folder: its
  /// agents work across them too, its IDE shows each as a root besides
  /// its own (see [multiRootAt]).
  final Map<String, List<String>> _addedFolders = {};

  /// The folders of the projects with folders added to them.
  Iterable<String> get projectsWithFolders => _addedFolders.keys;

  /// The folders the project at [path] spans, as roots: a workspace's, or
  /// a project's with folders added to it ([ProjectWorkspace.inProject]);
  /// null for a folder's alone.
  ProjectWorkspace? multiRootAt(String path) =>
      _workspaces[path] ??
      switch (_addedFolders[path]) {
        final added? when added.isNotEmpty => ProjectWorkspace(
          id: '',
          name: _projectNamed(path).name,
          path: path,
          folders: [path, ...added],
          inProject: true,
        ),
        _ => null,
      };

  /// Whether folders can be added to the project at [path]: a workspace,
  /// or a folder of this machine.
  bool canAddFolders(String path) =>
      _workspaces.containsKey(path) || !RemoteLocation.isRemote(path);

  /// Adds [folder] to the project at [path] (see [canAddFolders]): its
  /// agents started from then on work in it too.
  void addFolder(String path, String folder) {
    if (_workspaces[path] case final multi?) {
      return addWorkspaceFolder(multi, folder);
    }
    final added = _addedFolders[path] ?? const [];
    if (!canAddFolders(path) || folder == path || added.contains(folder)) {
      return;
    }
    setAddedFolders(path, [...added, folder]);
  }

  /// Takes [folder] out of the project at [path]; nothing of it is
  /// deleted. Not the project's own.
  void removeFolder(String path, String folder) {
    if (_workspaces[path] case final multi?) {
      return removeWorkspaceFolder(multi, folder);
    }
    setAddedFolders(path, [
      for (final kept in _addedFolders[path] ?? const <String>[])
        if (kept != folder) kept,
    ]);
  }

  /// Has the project at [path] (a folder's, not a workspace's) have
  /// [folders] added to its own; none, it is its folder alone again.
  void setAddedFolders(String path, List<String> folders) {
    if (_workspaces.containsKey(path)) return;
    final added = [
      for (final folder in {...folders})
        if (folder != path) folder,
    ];
    if (listEquals(added, _addedFolders[path] ?? const [])) return;
    if (added.isEmpty) {
      _addedFolders.remove(path);
    } else {
      _addedFolders[path] = added;
    }
    _save();
    notifyListeners();
  }

  KernelWorkspace? _kernelWorkspace(String? cwd) =>
      switch (cwd == null ? null : multiRootAt(cwd)) {
        final multi? => KernelWorkspace(
          folders: multi.added,
          instructions: multi.systemPrompt,
        ),
        null when cwd != null => agentSetup?.call(cwd)?.workspace(),
        null => null,
      };

  /// Makes a workspace of [folders] named [name], listed first: new agents
  /// in it work across them. Null where workspaces cannot be kept (the
  /// web).
  ProjectWorkspace? createWorkspace(String name, List<String> folders) {
    final root = workspaceDirectories.root;
    if (root == null) return null;
    final id = _newWorkspaceId(root);
    final workspace = ProjectWorkspace(
      id: id,
      name: name.trim(),
      path: p.join(root, id),
      folders: [
        ...{...folders},
      ],
    );
    workspaceDirectories.write(workspace);
    _workspaces[workspace.path] = workspace;
    _openProject(workspace.path);
    _save();
    notifyListeners();
    return workspace;
  }

  String _newWorkspaceId(String root) {
    final now = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    var id = now;
    for (var n = 2; _workspaces.containsKey(p.join(root, id)); n++) {
      id = '$now-$n';
    }
    return id;
  }

  /// Renames [workspace], or has it hold [folders] instead: agents started
  /// from then on (and those that start again) work across those.
  void updateWorkspace(
    ProjectWorkspace workspace, {
    String? name,
    List<String>? folders,
  }) {
    final current = _workspaces[workspace.path];
    if (current == null) return;
    final updated = current.copyWith(
      name: name?.trim(),
      folders: folders == null
          ? null
          : [
              ...{...folders},
            ],
    );
    if (updated == current) return;
    workspaceDirectories.write(updated);
    _workspaces[updated.path] = updated;
    if (updated.name != current.name) {
      _replaceProject(updated.path, Project(updated.name, updated.path));
    }
    _save();
    notifyListeners();
  }

  /// Adds [folder] to [workspace], if not in it.
  void addWorkspaceFolder(ProjectWorkspace workspace, String folder) {
    final current = _workspaces[workspace.path] ?? workspace;
    if (current.folders.contains(folder)) return;
    updateWorkspace(current, folders: [...current.folders, folder]);
  }

  /// Takes [folder] out of [workspace]; nothing of it is deleted.
  void removeWorkspaceFolder(ProjectWorkspace workspace, String folder) {
    final current = _workspaces[workspace.path] ?? workspace;
    updateWorkspace(
      current,
      folders: [
        for (final kept in current.folders)
          if (kept != folder) kept,
      ],
    );
  }

  /// Forgets [workspace] and takes it off the sidebar. Its folders, and
  /// the sessions kept in it, stay as they are.
  void deleteWorkspace(ProjectWorkspace workspace) {
    if (_workspaces.remove(workspace.path) == null) return;
    _folders.remove(workspace.path);
    _hiddenProjects[workspace.path] = DateTime.now();
    _save();
    notifyListeners();
  }

  // --- A project's name and folder -------------------------------------------

  /// The names the user gave projects, by path: the app calls them so,
  /// their folders as they are.
  final Map<String, String> _projectNames = {};

  /// Calls [project] [name]; after its folder again when null, empty or
  /// that. A workspace is renamed with [updateWorkspace].
  void renameProject(Project project, String? name) {
    final path = project.path;
    if (_workspaces.containsKey(path)) return;
    name = name?.trim();
    final before = _projectNames[path];
    if (name == null || name.isEmpty || name == Project.at(path).name) {
      _projectNames.remove(path);
    } else {
      _projectNames[path] = name;
    }
    if (_projectNames[path] == before) return;
    _replaceProject(path, _projectNamed(path));
    _save();
    notifyListeners();
  }

  /// Whether [project] can be had in another folder ([relocateProject]):
  /// a folder of this machine, not a workspace.
  bool canRelocate(Project project) =>
      project.host == null && !_workspaces.containsKey(project.path);

  /// Has [project] be the folder [path] instead (its folder moved, say):
  /// the sessions its kernels keep for it move there (see [MovesSessions]),
  /// its agents listed there from then on, and what is kept of it (its
  /// name, icon, pin, order, drafts) goes along. Into a project listed
  /// already, the two are one. Not while one of its agents works, or shows
  /// in a window of its own.
  Future<ProjectRelocation> relocateProject(
    Project project,
    String path,
  ) async {
    final from = project.path;
    if (path == from) return ProjectRelocation.moved;
    if (!canRelocate(project) ||
        RemoteLocation.isRemote(path) ||
        _workspaces.containsKey(path)) {
      return ProjectRelocation.failed;
    }
    bool busy() => _threads.any(
      (thread) =>
          thread.project.path == from &&
          (_windowAgents.contains(thread) ||
              (thread.isOpen &&
                  (thread.status == ThreadStatus.running ||
                      thread.status == ThreadStatus.needsInput ||
                      thread.runsInBackground))),
    );
    if (busy()) return ProjectRelocation.busy;
    final kept = <(KernelDescriptor, SessionRecord)>[];
    try {
      for (final kernel in kernels) {
        if (kernel.catalog case final MovesSessions catalog) {
          await catalog.moveSessions(from, path);
        }
      }
      for (final kernel in kernels) {
        for (final session
            in await kernel.catalog?.sessionsIn(path) ?? const []) {
          kept.add((kernel, session));
        }
      }
    } on Object {
      return ProjectRelocation.failed;
    }
    if (_disposed) return ProjectRelocation.failed;
    _relocate(from, path, kept);
    return ProjectRelocation.moved;
  }

  /// The project at [from] at [to] instead, its agents those [kept] there
  /// now (see [relocateProject]).
  void _relocate(
    String from,
    String to,
    List<(KernelDescriptor, SessionRecord)> kept,
  ) {
    _rekey(from, to);
    final listed = _projects.where((p) => p.path == to).firstOrNull;
    final project = listed ?? _projectNamed(to);
    final at = _projects.indexWhere((p) => p.path == from);
    if (listed != null) {
      if (at >= 0) _projects.removeAt(at);
    } else if (at >= 0) {
      _projects[at] = project;
    } else {
      _projects.insert(0, project);
    }
    // Its agents listed again, as kept there now: opened from there.
    final gone = [
      for (final thread in _threads)
        if (thread.project.path == from) thread,
    ];
    final ids = {for (final thread in gone) thread: thread.id};
    gone.forEach(_drop);
    for (final (kernel, session) in kept) {
      _addKept(kernel, project, session);
    }
    final heirs = <AgentThread, AgentThread>{};
    AgentThread heirOf(AgentThread thread) => heirs[thread] ??=
        switch (ids[thread]) {
          final id? => _threadWithId(id),
          null => null,
        } ??
        _threads
            .where(
              (t) =>
                  t.project == project &&
                  _isUntouched(t) &&
                  !isOrchestratorWorkerThread(t) &&
                  !_hasPane(t) &&
                  !heirs.containsValue(t) &&
                  _untouchedMatchesMode(
                    t,
                    project.path,
                    inheritOrchestrator: true,
                  ),
            )
            .firstOrNull ??
        _newThread(project, inheritOrchestrator: true);
    for (final thread in gone) {
      if (!_grid.contains(thread)) continue;
      final heir = heirOf(thread);
      if (_grid.contains(heir)) {
        _grid.remove(thread);
      } else {
        _grid.replace(thread, heir);
      }
    }
    if (_selected case final selected? when gone.contains(selected)) {
      _focus(heirOf(selected));
    }
    // The IDE's tabs: by their sessions' ids, the agents listed again
    // taking them once asked for (see [ideChats]).
    final tabs = _ideChats.remove(from);
    final shown = _ideChatShown.remove(from);
    for (final list in _ideChats.values) {
      list.removeWhere((tab) => gone.contains(tab) && ids[tab] == null);
      for (final (i, tab) in list.indexed) {
        if (ids[tab] case final id?) list[i] = id;
      }
    }
    for (final MapEntry(key: folder, value: tab) in [
      ..._ideChatShown.entries,
    ]) {
      if (gone.contains(tab)) {
        if (ids[tab] case final id?) {
          _ideChatShown[folder] = id;
        } else {
          _ideChatShown.remove(folder);
        }
      }
    }
    if (tabs != null) {
      final there = _ideChats.putIfAbsent(to, () => []);
      for (final tab in tabs) {
        final kept = gone.contains(tab) ? ids[tab] : tab;
        if (kept != null && !there.contains(kept)) there.add(kept);
      }
      final shownThere = gone.contains(shown) ? ids[shown] : shown;
      if (shownThere != null) _ideChatShown.putIfAbsent(to, () => shownThere);
    }
    if (to == _ideFolder || _windowFolders.contains(to)) _ensureIdeChat(to);
    _save();
    notifyListeners();
  }

  /// What is kept of the project at [from], kept of [to]'s instead; what
  /// [to] has of its own stays.
  void _rekey(String from, String to) {
    void move<V>(Map<String, V> map) {
      if (!map.containsKey(from)) return;
      final value = map.remove(from) as V;
      map.putIfAbsent(to, () => value);
    }

    void replace(List<String> list) {
      final at = list.indexOf(from);
      if (at < 0) return;
      if (list.contains(to)) {
        list.removeAt(at);
      } else {
        list[at] = to;
      }
    }

    move(_projectNames);
    move(_projectIcons);
    move(_addedFolders);
    move(_order);
    move(_ideViews);
    _hiddenProjects
      ..remove(from)
      ..remove(to);
    replace(_projectOrder);
    replace(_pinnedProjects);
    replace(_recentFolders);
    _folders.remove(from);
    // Listed next run though no session is kept there (see [_forgetGone]).
    if (!_folders.contains(to)) _folders.add(to);
    for (final groups in [_collapsedGroups, _expandedGroups]) {
      if (groups.remove(projectGroup(from))) groups.add(projectGroup(to));
    }
    if (_ideFolder == from) _ideFolder = to;
    // A new agent's there takes it.
    _newDrafts.remove(from);
    if (_drafts.remove('$_newDraft$from') case final draft?) {
      _drafts.putIfAbsent('$_newDraft$to', () => draft);
      _newDrafts.add(to);
      _saveDrafts();
    }
  }

  /// Takes [thread] off the list, to be listed again from where its
  /// session is kept now: nothing of it forgotten, its session closed.
  void _drop(AgentThread thread) {
    _grid.forget(thread);
    final listener = _listeners.remove(thread);
    if (listener != null) thread.session.removeListener(listener);
    _snapshots.remove(thread);
    _turnsRun.remove(thread);
    _draftKeys.remove(thread);
    _ideChatsUnkept.remove(thread);
    _threads.remove(thread);
    if (thread.isOpen) {
      thread.session
        ..stop()
        ..dispose();
    }
  }

  // --- Project icons --------------------------------------------------------

  /// The pictures uploaded as icons, shared by the projects.
  final IconLibrary icons;

  /// What each project shows in place of its folder, by path.
  final Map<String, ProjectIcon> _projectIcons = {};

  /// The icons last picked, the last first.
  List<ProjectIcon> get recentIcons => List.unmodifiable(_recentIcons);
  final List<ProjectIcon> _recentIcons = [];
  static const _keptRecentIcons = 16;

  /// [project]'s icon; null for its folder.
  ProjectIcon? iconOf(Project project) => _projectIcons[project.path];

  /// Gives [project] [icon], or its folder back when null; [remember]
  /// notes it among the [recentIcons].
  void setIcon(Project project, ProjectIcon? icon, {bool remember = true}) {
    if (icon == null) {
      _projectIcons.remove(project.path);
    } else {
      _projectIcons[project.path] = icon;
      if (remember) _remember(icon);
    }
    _save();
    notifyListeners();
  }

  /// Notes [icon], picked for something else than a project (an upstream
  /// of models), among the [recentIcons].
  void rememberIcon(ProjectIcon icon) {
    _remember(icon);
    _save();
    notifyListeners();
  }

  void _remember(ProjectIcon icon) {
    _recentIcons
      ..remove(icon)
      ..insert(0, icon);
    if (_recentIcons.length > _keptRecentIcons) {
      _recentIcons.removeRange(_keptRecentIcons, _recentIcons.length);
    }
  }

  /// Whose pictures the emoji are drawn from ([EmojiSheet.style]); null
  /// until the user picks, for the system's own.
  EmojiStyle? _emojiStyle;

  void setEmojiStyle(EmojiStyle style) {
    if (style == _emojiStyle) return;
    _emojiStyle = style;
    EmojiSheet.style.value = style;
    _save();
    notifyListeners();
  }

  /// A picture deleted from the library: the projects that showed it show
  /// their folder again.
  void _forgetIconImage(String id) {
    final icon = LibraryIcon(id);
    final count = _projectIcons.length + _recentIcons.length;
    _projectIcons.removeWhere((_, value) => value == icon);
    _recentIcons.remove(icon);
    if (_projectIcons.length + _recentIcons.length == count) return;
    _save();
    notifyListeners();
  }

  // --- Thread tags ----------------------------------------------------------

  /// User-defined tags available to attach to conversations.
  List<ThreadTag> get threadTags => List.unmodifiable(_threadTags);
  final List<ThreadTag> _threadTags = [];

  /// Tag ids attached to each kept conversation, by session id.
  final Map<String, List<String>> _threadTagLinks = {};

  /// Tag ids attached to a brand-new conversation before it receives a session
  /// id (migrated into [_threadTagLinks] by [_keepThreadTags]).
  final Map<AgentThread, List<String>> _pendingThreadTags = {};

  int _nextTagCounter = 0;

  List<String> _tagIdsOf(AgentThread thread) {
    if (thread._id case final id?) {
      final kept = _threadTagLinks[id];
      final pending = _pendingThreadTags[thread];
      if (pending == null || pending.isEmpty) return kept ?? const [];
      if (kept == null || kept.isEmpty) return pending;
      return [
        ...kept,
        for (final tagId in pending)
          if (!kept.contains(tagId)) tagId,
      ];
    }
    return _pendingThreadTags[thread] ?? const [];
  }

  /// Tags currently attached to [thread], in attachment order.
  List<ThreadTag> tagsOf(AgentThread thread) {
    final ids = _tagIdsOf(thread);
    if (ids.isEmpty || _threadTags.isEmpty) return const [];
    final byId = {for (final tag in _threadTags) tag.id: tag};
    return [for (final id in ids) ?byId[id]];
  }

  /// Whether [thread] currently carries the tag [tagId].
  bool hasThreadTag(AgentThread thread, String tagId) =>
      _tagIdsOf(thread).contains(tagId);

  /// Active sidebar tag filter (in-memory view state). Empty means "All"
  /// (all conversations including untagged ones are shown).
  final Set<String> _sidebarTagFilter = {};

  /// Tag IDs currently filtering sidebar and attention conversations.
  Set<String> get sidebarTagFilter => Set.unmodifiable(_sidebarTagFilter);

  /// Whether any sidebar tag filter is currently active.
  bool get hasSidebarTagFilter => _sidebarTagFilter.isNotEmpty;

  /// Whether [tagId] is currently active in the sidebar tag filter.
  bool isSidebarTagFilterSelected(String tagId) =>
      _sidebarTagFilter.contains(tagId);

  /// Whether [thread] passes the active sidebar tag filter.
  /// Empty filter ("All") matches every conversation; non-empty matches any
  /// conversation carrying at least one selected tag.
  bool matchesSidebarTagFilter(AgentThread thread) {
    if (_sidebarTagFilter.isEmpty) return true;
    for (final id in _tagIdsOf(thread)) {
      if (_sidebarTagFilter.contains(id)) return true;
    }
    return false;
  }

  /// Toggles [tagId] in the sidebar tag filter. Unselecting the last active
  /// tag automatically returns to "All".
  void toggleSidebarTagFilter(String tagId) {
    if (!_threadTags.any((tag) => tag.id == tagId)) return;
    if (!_sidebarTagFilter.remove(tagId)) {
      _sidebarTagFilter.add(tagId);
    }
    notifyListeners();
  }

  /// Clears all active sidebar tag filters, returning to "All".
  void clearSidebarTagFilter() {
    if (_sidebarTagFilter.isEmpty) return;
    _sidebarTagFilter.clear();
    notifyListeners();
  }

  /// Creates a new tag definition, optionally attaching it to [attachTo].
  ThreadTag createThreadTag({
    String label = '',
    String? color,
    Iterable<AgentThread> attachTo = const [],
  }) {
    final existingIds = {for (final tag in _threadTags) tag.id};
    String id;
    do {
      final stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      id = 'tag-$stamp-${_nextTagCounter++}';
    } while (existingIds.contains(id));
    final tag = ThreadTag(id: id, label: label.trim(), color: color);
    _threadTags.add(tag);
    for (final thread in attachTo) {
      _setThreadTag(thread, tag.id, true);
    }
    _save();
    notifyListeners();
    return tag;
  }

  /// Updates an existing tag definition in place so every conversation carrying
  /// it reflects the new [label] and [color] immediately.
  bool updateThreadTag(
    String id, {
    required String label,
    required String? color,
  }) {
    final index = _threadTags.indexWhere((tag) => tag.id == id);
    if (index < 0) return false;
    final updated = ThreadTag(id: id, label: label.trim(), color: color);
    if (updated == _threadTags[index]) return false;
    _threadTags[index] = updated;
    _save();
    notifyListeners();
    return true;
  }

  /// Deletes the tag definition [id] and clears all references from threads.
  bool deleteThreadTag(String id) {
    final before = _threadTags.length;
    _threadTags.removeWhere((tag) => tag.id == id);
    if (_threadTags.length == before) return false;
    _threadTagLinks.removeWhere((_, tags) {
      tags.remove(id);
      return tags.isEmpty;
    });
    _pendingThreadTags.removeWhere((_, tags) {
      tags.remove(id);
      return tags.isEmpty;
    });
    _sidebarTagFilter.remove(id);
    _save();
    notifyListeners();
    return true;
  }

  /// Attaches or detaches [tagId] on [thread].
  void toggleThreadTag(AgentThread thread, String tagId) =>
      setThreadTag(thread, tagId, !hasThreadTag(thread, tagId));

  /// Sets whether [thread] carries [tagId].
  void setThreadTag(AgentThread thread, String tagId, bool applied) =>
      setThreadTagAll([thread], tagId, applied);

  /// Sets whether each conversation in [threads] carries [tagId].
  void setThreadTagAll(
    Iterable<AgentThread> threads,
    String tagId,
    bool applied,
  ) {
    if (applied && !_threadTags.any((tag) => tag.id == tagId)) return;
    var changed = false;
    for (final thread in threads) {
      if (_setThreadTag(thread, tagId, applied)) changed = true;
    }
    if (!changed) return;
    _save();
    notifyListeners();
  }

  /// Removes all tags from every conversation in [threads].
  void clearThreadTags(Iterable<AgentThread> threads) {
    var changed = false;
    for (final thread in threads) {
      if (_pendingThreadTags.remove(thread) != null) changed = true;
      if (thread._id case final id?) {
        if (_threadTagLinks.remove(id) != null) changed = true;
      }
    }
    if (!changed) return;
    _save();
    notifyListeners();
  }

  bool _setThreadTag(AgentThread thread, String tagId, bool applied) {
    if (thread._id case final id?) {
      final list = _threadTagLinks[id];
      if (applied) {
        if (list != null && list.contains(tagId)) return false;
        (_threadTagLinks[id] ??= []).add(tagId);
        return true;
      }
      var changed = false;
      if (list != null && list.remove(tagId)) {
        if (list.isEmpty) _threadTagLinks.remove(id);
        changed = true;
      }
      if (_pendingThreadTags[thread] case final pending?
          when pending.remove(tagId)) {
        if (pending.isEmpty) _pendingThreadTags.remove(thread);
        changed = true;
      }
      return changed;
    }
    final pending = _pendingThreadTags[thread];
    if (applied) {
      if (pending != null && pending.contains(tagId)) return false;
      (_pendingThreadTags[thread] ??= []).add(tagId);
      return true;
    }
    if (pending == null || !pending.remove(tagId)) return false;
    if (pending.isEmpty) _pendingThreadTags.remove(thread);
    return true;
  }

  /// Persists tags attached to a new conversation once it receives a session
  /// id (see [_sync]).
  bool _keepThreadTags(AgentThread thread) {
    final id = thread._id;
    if (id == null) return false;
    final pending = _pendingThreadTags.remove(thread);
    if (pending == null || pending.isEmpty) return false;
    final knownIds = {for (final tag in _threadTags) tag.id};
    final target = _threadTagLinks.putIfAbsent(id, () => []);
    var changed = false;
    for (final tagId in pending) {
      if (knownIds.contains(tagId) && !target.contains(tagId)) {
        target.add(tagId);
        changed = true;
      }
    }
    if (target.isEmpty) _threadTagLinks.remove(id);
    if (changed) _save();
    return changed;
  }

  /// Names the user gave sessions whose CLI was not running, by id: it
  /// takes them once it is, until then the catalog lists the old title.
  final Map<String, String> _names = {};

  /// Folders opened where no kernel keeps a session yet, or where it kept
  /// none since the last one was deleted; those in the system's temporary
  /// folder opened here, sessions kept there or not.
  final List<String> _folders = [];

  /// Forgets what was kept for sessions and folders the catalogs no longer
  /// list as such ([listed]: the project paths they do).
  void _forgetGone(Set<String> listed) {
    final titles = {
      for (final thread in _threads)
        if (thread.record case final record?) record.id: record.title,
    };
    final count =
        _pinned.length + _archived.length + _pending.length + _folders.length;
    final names = _names.length;
    _pinned.retainAll(titles.keys);
    _archived.retainAll(titles.keys);
    _pending.removeWhere((id, _) => !titles.containsKey(id));
    // A name the catalog lists is the CLI's now.
    _names.removeWhere((id, name) => titles[id] == null || titles[id] == name);
    // Not one in the temporary folder: listed only for being kept here
    // (see [isHidden]).
    _folders.removeWhere(
      (path) => listed.contains(path) && !inTempFolder(path),
    );
    final paths = {for (final project in _projects) project.path};
    final folderKeys = <String>{};
    for (final project in _projects) {
      if (project.host != null) continue;
      final space = _workspaces[project.path];
      final path = switch (space?.folders) {
        null => project.path,
        [final folder] => folder,
        _ => null,
      };
      if (path == null || RemoteLocation.isRemote(path)) continue;
      for (final folder in folderTreePaths(path, parentOnly: space != null)) {
        folderKeys.add(folderGroup(folder));
      }
    }
    bool gone(String group) =>
        (group.startsWith(projectGroup('')) &&
            !paths.contains(group.substring(projectGroup('').length))) ||
        (group.startsWith(_folderGroupPrefix) && !folderKeys.contains(group));
    int size() => Object.hashAll([
      _collapsedGroups.length,
      _expandedGroups.length,
      _projectOrder.length,
      _pinnedProjects.length,
      _hiddenProjects.length,
      _order.length,
      _projectIcons.length,
      _projectNames.length,
      _addedFolders.length,
      for (final order in _order.values) order.length,
    ]);
    final before = size();
    _collapsedGroups.removeWhere(gone);
    _expandedGroups.removeWhere(gone);
    _projectOrder.retainWhere(paths.contains);
    _pinnedProjects.retainWhere(paths.contains);
    _hiddenProjects.removeWhere((path, _) => !paths.contains(path));
    _order.removeWhere((path, _) => !paths.contains(path));
    _projectIcons.removeWhere(
      (path, _) => !paths.contains(path) && !path.startsWith(_hostIcon),
    );
    _projectNames.removeWhere((path, _) => !paths.contains(path));
    _addedFolders.removeWhere((path, _) => !paths.contains(path));
    for (final order in _order.values) {
      order.retainWhere(titles.containsKey);
    }
    final ids = {...titles.keys, for (final thread in _threads) ?thread.id};
    final asides = _forgetGoneAsides(ids);
    final tagLinks = _threadTagLinks.length;
    _threadTagLinks.removeWhere((id, _) => !ids.contains(id));
    final drafts = _drafts.length;
    _drafts.removeWhere(
      (key, _) => key.startsWith(_newDraft)
          ? !paths.contains(key.substring(_newDraft.length))
          : !ids.contains(key),
    );
    if (_drafts.length != drafts) _saveDrafts();
    for (final tabs in _ideChats.values) {
      tabs.removeWhere((tab) => tab is String && !titles.containsKey(tab));
    }
    _ideChatShown.removeWhere(
      (_, tab) => tab is String && !titles.containsKey(tab),
    );
    if (_pinned.length + _archived.length + _pending.length + _folders.length !=
            count ||
        _names.length != names ||
        asides ||
        _threadTagLinks.length != tagLinks ||
        size() != before) {
      _save();
    }
  }

  // --- Drafts ---------------------------------------------------------------

  /// What is typed and not sent in each agent's composer, kept between
  /// runs apart from [_store] (written as it is typed): by session id, or
  /// [_newDraft] and the project's path for a new agent's.
  final PreferenceStore? _draftStore;
  final Map<String, Map<String, Object?>> _drafts = {};
  static const _newDraft = 'new:';

  /// Projects whose new agent's draft no agent of this run has taken yet:
  /// the first new agent there does.
  final Set<String> _newDrafts = {};

  /// The key each agent's draft was last kept under: a new agent's moves
  /// to its session's.
  final Map<AgentThread, String> _draftKeys = {};
  Timer? _draftTimer;

  Future<void> _restoreDrafts() async {
    final kept = await _draftStore?.read() ?? const {};
    var healed = false;
    for (final MapEntry(:key, :value) in kept.entries) {
      if (value is Map<String, Object?>) {
        if (value['text'] case final String text) {
          final next = offloadComposerContent(text);
          if (!identical(next, text) && next != text) {
            final base = (value['base'] as int? ?? next.length).clamp(
              0,
              next.length,
            );
            final extent = (value['extent'] as int? ?? next.length).clamp(
              0,
              next.length,
            );
            _drafts[key] = {
              ...value,
              'text': next,
              'base': base,
              'extent': extent,
            };
            healed = true;
          } else {
            _drafts[key] = value;
          }
        } else {
          _drafts[key] = value;
        }
      }
      if (key.startsWith(_newDraft)) {
        _newDrafts.add(key.substring(_newDraft.length));
      }
    }
    if (healed) _writeDrafts();
  }

  /// Puts back [thread]'s draft from the last run, and keeps it as it
  /// changes.
  void _followDraft(AgentThread thread) {
    final draft = thread.session.draft;
    final id = thread.id;
    final key = id ?? '$_newDraft${thread.project.path}';
    if (id != null || _newDrafts.remove(thread.project.path)) {
      if (_drafts[key] case final kept?) {
        if (_decodeDraft(kept, draft)) {
          _drafts[key] = _encodeDraft(draft);
          _saveDrafts();
        }
      }
    }
    draft.onSaved = () => _draftChanged(thread);
  }

  void _draftChanged(AgentThread thread) {
    final draft = thread.session.draft;
    final key = thread.id ?? '$_newDraft${thread.project.path}';
    if (_draftKeys[thread] case final was? when was != key) {
      _drafts.remove(was);
    }
    _draftKeys[thread] = key;
    // Its things are no space.
    final empty = !hasNonWhitespace(draft.content!);
    if (empty) {
      if (_drafts.remove(key) == null) return;
    } else {
      _drafts[key] = _encodeDraft(draft);
    }
    _saveDrafts();
  }

  /// As the app quits: the messages queued in each conversation (including
  /// held/待定 prompts) would go with the session the quit stops. Each goes
  /// back in its composer instead, after what is typed there, to be sent again
  /// after restart; kept before this returns.
  Future<void> keepQueued() async {
    var kept = false;
    for (final thread in _threads) {
      if (!thread.isOpen) continue;
      final queued = [
        for (final (_, message) in thread.session.queued)
          // Typed by the user; not a report another agent sent.
          if (message.fromAgent == null && message.fromSession == null) message,
      ];
      if (queued.isEmpty) continue;
      _appendQueued(thread.session, queued);
      _draftChanged(thread);
      kept = true;
    }
    if (!kept) return;
    _draftTimer?.cancel();
    await _draftStore?.write({..._drafts}).catchError((Object error) {
      debugPrint('Workspace drafts not kept: $error');
    });
  }

  static void _appendQueued(ChatSession session, List<UserMessageItem> queued) {
    final draft = session.draft;
    final typed = draft.content ?? '';
    final images = [...draft.images];
    final used = {for (final image in images) ?image.number};
    // Reserve the original numbers of later messages, including held ones.
    late var last = [
      ...used,
      for (final message in queued)
        for (final image in message.images) ?image.number,
    ].fold(session.lastImageNumber, math.max);

    final parts = [if (typed.trim().isNotEmpty) typed];
    for (final message in queued) {
      if (message.images.isEmpty) {
        parts.add(message.text);
        continue;
      }
      // Each message's references belong to its own images. The composer
      // sends only the images its draft refers to with an embed.
      final numbers = <int, int>{};
      final unreferenced = <int>{};
      for (final image in message.images) {
        final original = image.number;
        final number = original == null || used.contains(original)
            ? ++last
            : original;
        used.add(number);
        images.add(image.withNumber(number));
        if (original != null) numbers[original] ??= number;
        unreferenced.add(number);
      }
      final content = message.text.replaceAllMapped(imageReferencePattern, (
        match,
      ) {
        final number = numbers[int.tryParse(match[1]!)];
        if (number == null) return match[0]!;
        unreferenced.remove(number);
        return ComposerImageEmbed.of(number).atom;
      });
      parts.add(
        [
          for (final number in unreferenced) ComposerImageEmbed.of(number).atom,
          if (content.isNotEmpty) content,
        ].join(' '),
      );
    }
    final text = parts.join('\n\n');
    draft
      ..content = text
      ..selection = TextSelection.collapsed(offset: text.length)
      ..images = images;
  }

  void _forgetDraft(String id) {
    if (_drafts.remove(id) != null) _saveDrafts();
  }

  /// Written a moment after typing stops, not on every key.
  void _saveDrafts() {
    if (_draftStore == null) return;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), _writeDrafts);
  }

  void _writeDrafts() => unawaited(
    _draftStore?.write({..._drafts}).catchError((Object error) {
      debugPrint('Workspace drafts not kept: $error');
    }),
  );

  static Map<String, Object?> _encodeDraft(ComposerDraft draft) => {
    'text': draft.content,
    'base': draft.selection.baseOffset,
    'extent': draft.selection.extentOffset,
    'images': [
      for (final image in draft.images)
        {
          'bytes': _base64Of(image.bytes),
          'mediaType': image.mediaType,
          'name': ?image.name,
          'number': ?image.number,
        },
    ],
  };

  /// Each picture's bytes as base64, made once: a draft is encoded again
  /// on every key, its pictures (megabytes each) with it (E0A7T8YQ).
  static final _base64 = Expando<String>();

  static String _base64Of(Uint8List bytes) =>
      _base64[bytes] ??= base64Encode(bytes);

  /// [base64]'s bytes, it kept for them.
  static Uint8List _bytesOf(String base64) {
    final bytes = base64Decode(base64);
    _base64[bytes] = base64;
    return bytes;
  }

  /// Into [draft]; nothing of one that cannot be read. Returns true when an
  /// oversized draft was offloaded to [PasteStore] so the caller persists the
  /// shrunk draft back to `drafts.json`.
  static bool _decodeDraft(Map<String, Object?> kept, ComposerDraft draft) {
    try {
      final images = [
        for (final image in kept['images']! as List<Object?>)
          if (image case {
            'bytes': final String bytes,
            'mediaType': final String mediaType,
          })
            ImageAttachment(
              bytes: _bytesOf(bytes),
              mediaType: mediaType,
              name: image['name'] as String?,
              number: image['number'] as int?,
            ),
      ];
      var base = kept['base']! as int;
      var extent = kept['extent']! as int;
      final String rawContent;
      if (kept['text'] case final String text) {
        rawContent = text;
      } else {
        // Kept as the old editor's operations, by a version before: as
        // plain text, not with a style kept from before the composer's
        // text was kept plain (a header ⌘2 made, several times its size).
        final converted = composerContentFromOps(
          kept['content']! as List<Object?>,
        );
        rawContent = converted.content;
        base = converted.offset(base);
        extent = converted.offset(extent);
      }
      final content = offloadComposerContent(rawContent);
      final healed = !identical(content, rawContent) && content != rawContent;
      final selection = TextSelection(
        baseOffset: base.clamp(0, content.length),
        extentOffset: extent.clamp(0, content.length),
      );
      draft
        ..content = content
        ..selection = selection
        ..images = images;
      return healed;
    } on Object {
      // Kept by another version, or broken: not put back.
      return false;
    }
  }

  // --- Color theme --------------------------------------------------------

  /// The `workbench.colorTheme` setting.
  @override
  String? get colorThemeSetting => _colorTheme;
  String? _colorTheme;

  /// The current theme as `ColorThemeData.toStorage` keeps it.
  @override
  String? get colorThemeData => _colorThemeData;
  String? _colorThemeData;
  bool _colorThemeStored = false;

  @override
  bool get autoDetectColorScheme => _autoDetectColorScheme;
  bool _autoDetectColorScheme = false;

  @override
  String? get preferredLightColorTheme => _preferredLightColorTheme;
  String? _preferredLightColorTheme;

  @override
  String? get preferredDarkColorTheme => _preferredDarkColorTheme;
  String? _preferredDarkColorTheme;

  @override
  Future<void> storeColorTheme({
    required String setting,
    String? data,
    bool autoDetectColorScheme = false,
    String? preferredLightColorTheme,
    String? preferredDarkColorTheme,
    bool cacheOnly = false,
  }) async {
    if (cacheOnly) {
      await _restoring;
      if (_colorThemeData == data) return;
      final old = _colorThemeData;
      _colorThemeData = data;
      try {
        await _writePreferences();
      } catch (_) {
        if (_colorThemeData == data) _colorThemeData = old;
        rethrow;
      }
      return;
    }
    final nextLight = preferredLightColorTheme ?? _preferredLightColorTheme;
    final nextDark = preferredDarkColorTheme ?? _preferredDarkColorTheme;
    final old = (
      _colorTheme,
      _colorThemeData,
      _autoDetectColorScheme,
      _preferredLightColorTheme,
      _preferredDarkColorTheme,
      _colorThemeStored,
    );
    _colorTheme = setting;
    _colorThemeData = data;
    _autoDetectColorScheme = autoDetectColorScheme;
    _preferredLightColorTheme = nextLight;
    _preferredDarkColorTheme = nextDark;
    _colorThemeStored = true;
    try {
      // Not before what was kept is read: that would be written over.
      await _restoring;
      await _writePreferences();
    } catch (_) {
      if (_colorTheme == setting &&
          _colorThemeData == data &&
          _autoDetectColorScheme == autoDetectColorScheme &&
          _preferredLightColorTheme == nextLight &&
          _preferredDarkColorTheme == nextDark) {
        _colorTheme = old.$1;
        _colorThemeData = old.$2;
        _autoDetectColorScheme = old.$3;
        _preferredLightColorTheme = old.$4;
        _preferredDarkColorTheme = old.$5;
        _colorThemeStored = old.$6;
      }
      rethrow;
    }
  }

  /// What was kept, read once [load] has read it.
  Future<void> get restored => _restoring;
  Future<void> _restoring = Future.value();

  final PreferenceStore? _store;

  Future<void> _restore() async {
    await _restoreDrafts();
    final store = _store;
    if (store == null) return;
    _orchestratorWorkerIds.addAll(
      await OrchestratorBoardStore.instance.loadWorkerIds(),
    );
    final kept = await store.read();
    Map<String, String> strings(Object? raw) => {
      if (raw is Map)
        for (final MapEntry(:key, :value) in raw.entries)
          if ((key, value) case (final String key, final String value))
            key: value,
    };
    if (kernels.where((k) => k.id == kept['kernel']).firstOrNull
        case final kernel?) {
      _preferredKernel = kernel;
    }
    // The file manager was kept as `finder` before it was `folder`.
    final editor = kept['editor'] == 'finder'
        ? Editor.folder.name
        : kept['editor'];
    if (Editor.availableEditors.where((e) => e.name == editor).firstOrNull
        case final editor?) {
      _preferredEditor = editor;
    }
    _paneTabs = kept['paneTabs'] == true;
    if (kept['layout'] == WorkspaceLayout.ide.name) {
      _layout = WorkspaceLayout.ide;
    }
    _settings.addAll(strings(kept['settings']));
    // Plan mode is scoped to a single session; ignore any stale global `plan`
    // default so new conversations never start trapped in Plan mode.
    // Agent, Ask, and Orchestrator are remembered globally for new user chats
    // (while workers, sub-sessions, bots, and forks still never inherit
    // Orchestrator).
    if (_settings[KernelChoiceKind.mode.name] == 'plan') {
      _settings.remove(KernelChoiceKind.mode.name);
    }
    _hostModels.addAll(strings(kept['hostModels']));
    // A provider's model's context (by its number of tokens) was kept as
    // shown, picked or not, before #914: let go once, for each to follow
    // its upstream until one is picked.
    if (kept['contextPicks'] != 1) {
      _settings.removeWhere(
        (key, value) =>
            key.startsWith(modelSettingKey(KernelChoiceKind.context, '')) &&
            int.tryParse(value) != null,
      );
    }
    _welcomed = kept['welcomed'] == true;
    if (kept['welcomeDemo']
        case {'folder': final String folder, 'at': final String at}
        when DateTime.tryParse(at) != null) {
      _welcomeDemo = (folder: folder, at: DateTime.parse(at));
    }
    if (kept['ignoredRecommendations'] case final List<Object?> ignored) {
      _ignoredRecommendations.addAll(ignored.whereType<String>());
    }
    if (kept['agents'] case final Map<Object?, Object?> agents) {
      for (final MapEntry(:key, :value) in agents.entries) {
        if (key is String) _agentSettings[key] = strings(value);
      }
    }
    if (kept['sidebar'] case final Map<Object?, Object?> sidebar) {
      Iterable<String> list(String key) => switch (sidebar[key]) {
        final List<Object?> list => list.whereType<String>(),
        _ => const [],
      };
      if (sidebar['grouping'] case final String grouping) {
        _sidebarGrouping = grouping;
      }
      if (sidebar['projectSort'] case final String sort) {
        _projectSort = ProjectSort.values.asNameMap()[sort];
      }
      _collapsedGroups.addAll(list('collapsed'));
      _showArchived = sidebar['showArchived'] == true;
      _pinned.addAll(list('pinned'));
      _archived.addAll(list('archived'));
      for (final MapEntry(:key, :value) in strings(
        sidebar['pending'],
      ).entries) {
        if (key.isEmpty || _archived.contains(key)) continue;
        if (DateTime.tryParse(value) case final at?) {
          _pending[key] = at;
        }
      }
      _names.addAll(strings(sidebar['names']));
      _folders.addAll(list('folders'));
      _expandedGroups.addAll(list('expanded'));
      _projectOrder.addAll(list('projectOrder'));
      _pinnedProjects.addAll(list('pinnedProjects'));
      _sshHosts.addAll(list('sshHosts'));
      _hostNames.addAll(strings(sidebar['hostNames']));
      _projectNames.addAll(strings(sidebar['projectNames']));
      if (sidebar['sshServers'] case final Map<Object?, Object?> servers) {
        for (final MapEntry(:key, :value) in servers.entries) {
          final server = SshServer.fromJson(value);
          if (key is String && server != null) _sshServers[key] = server;
        }
      }
      if (sidebar['host'] case final String host) _sidebarHost = host;
      _sidebarAll = sidebar['allHosts'] == true;
      for (final MapEntry(:key, :value) in strings(
        sidebar['hiddenProjects'],
      ).entries) {
        if (DateTime.tryParse(value) case final since?) {
          _hiddenProjects[key] = since;
        }
      }
      if (sidebar['order'] case final Map<Object?, Object?> order) {
        for (final MapEntry(:key, :value) in order.entries) {
          if ((key, value) case (final String path, final List<Object?> ids)) {
            _order[path] = ids.whereType<String>().toList();
          }
        }
      }
      if (sidebar['asides'] case final Map<Object?, Object?> asides) {
        for (final MapEntry(:key, :value) in asides.entries) {
          if ((key, value) case (
            final String id,
            {'parent': final String parent, 'from': final String from},
          )) {
            if (id.isEmpty ||
                parent.isEmpty ||
                _wouldCreateAsideCycle(id, parent)) {
              continue;
            }
            final at = (value as Map)['at'] as String?;
            _asides[id] = (parent: parent, from: from, at: at);
            if (at == null) {
              UsageLedger.registerParentSession(id, parent);
            }
          }
        }
      }
      if (sidebar['foldedAsides'] case final List<Object?> folded) {
        _foldedAsides.addAll(folded.whereType<String>());
      }
      _orchestratorWorkerIds.addAll(list('orchestratorWorkers'));
      for (final MapEntry(:key, :value) in strings(
        sidebar['orchestratorParents'],
      ).entries) {
        if (key.isNotEmpty && value.isNotEmpty && key != value) {
          _orchestratorParentBySessionId[key] = value;
          UsageLedger.registerParentSession(key, value);
        }
      }
    }
    if (kept['workspaces'] case final List<Object?> workspaces) {
      final root = workspaceDirectories.root;
      for (final json in workspaces) {
        if (ProjectWorkspace.fromJson(json, root: root) case final workspace?) {
          _workspaces[workspace.path] = workspace;
        }
      }
    }
    if (kept['addedFolders'] case final Map<Object?, Object?> added) {
      for (final MapEntry(:key, :value) in added.entries) {
        if ((key, value) case (final String path, final List<Object?> folders)
            when folders.isNotEmpty) {
          _addedFolders[path] = folders.whereType<String>().toList();
        }
      }
    }
    if (kept['projectIcons'] case final Map<Object?, Object?> icons) {
      for (final MapEntry(:key, :value) in icons.entries) {
        if ((key, ProjectIcon.fromJson(value)) case (
          final String path,
          final icon?,
        )) {
          _projectIcons[path] = icon;
        }
      }
    }
    if (kept['recentIcons'] case final List<Object?> recent) {
      _recentIcons.addAll(recent.map(ProjectIcon.fromJson).nonNulls);
    }
    if (EmojiStyle.values.asNameMap()[kept['emojiStyle']] case final style?) {
      _emojiStyle = style;
      EmojiSheet.style.value = style;
    }
    if (kept['threadTags'] case final List<Object?> rawTags) {
      final seen = <String>{};
      for (final raw in rawTags) {
        if (ThreadTag.fromJson(raw) case final tag? when seen.add(tag.id)) {
          _threadTags.add(tag);
        }
      }
      _sidebarTagFilter.retainWhere(seen.contains);
    }
    if (kept['threadTagLinks'] case final Map<Object?, Object?> rawLinks) {
      final knownIds = {for (final tag in _threadTags) tag.id};
      for (final MapEntry(:key, :value) in rawLinks.entries) {
        if ((key, value) case (final String sessionId, final List<Object?> ids)
            when sessionId.isNotEmpty) {
          final seen = <String>{};
          final valid = [
            for (final id in ids.whereType<String>())
              if (knownIds.contains(id) && seen.add(id)) id,
          ];
          if (valid.isNotEmpty) _threadTagLinks[sessionId] = valid;
        }
      }
    }
    if (kept['chat'] case final Map<Object?, Object?> chat) {
      _keptChatView = chat;
    }
    if (kept['ide'] case final Map<Object?, Object?> ide) {
      Iterable<String> list(Object? raw) => switch (raw) {
        final List<Object?> list => list.whereType<String>(),
        _ => const [],
      };
      if (ide['folder'] case final String folder) _ideFolder = folder;
      _recentFolders.addAll(list(ide['recentFolders']));
      _recentFiles.addAll(list(ide['recentFiles']));
      if (ide['views'] case final Map<Object?, Object?> views) {
        for (final MapEntry(:key, :value) in views.entries) {
          if ((key, value) case (final String folder, final Map view)) {
            _ideViews[folder] = view.cast<String, Object?>();
          }
        }
      }
      if (ide['chats'] case final Map<Object?, Object?> chats) {
        for (final MapEntry(:key, :value) in chats.entries) {
          if ((key, value) case (
            final String folder,
            final Map<Object?, Object?> chat,
          )) {
            _ideChats[folder] = [...list(chat['tabs'])];
            if (chat['shown'] case final String id) _ideChatShown[folder] = id;
          }
        }
      }
    }
    if (kept['sidePanel'] case final Map<Object?, Object?> panel) {
      _sidePanelView = panel.cast<String, Object?>();
    }
    if (kept['remoteBrowser'] case final Map<Object?, Object?> view) {
      _remoteBrowserView = view.cast<String, Object?>();
    }
    if (kept['remoteLocations'] case final Map<Object?, Object?> hosts) {
      for (final MapEntry(:key, :value) in hosts.entries) {
        if (key is String && value is List) {
          _remoteLocations[key] = [...value.whereType<String>()];
        }
      }
    }
    if (!_colorThemeStored) {
      _autoDetectColorScheme = kept['autoDetectColorScheme'] == true;
      if (kept['colorTheme'] case final String setting) _colorTheme = setting;
      if (kept['colorThemeData'] case final String data) {
        _colorThemeData = data;
      }
      if (kept['preferredLightColorTheme'] case final String light) {
        _preferredLightColorTheme = light;
      }
      if (kept['preferredDarkColorTheme'] case final String dark) {
        _preferredDarkColorTheme = dark;
      }
    }
  }

  void _save() => unawaited(
    _writePreferences().catchError((Object error) {
      debugPrint('Workspace preferences not kept: $error');
    }),
  );

  Future<void> _writePreferences() async {
    await _store?.write({
      'kernel': _preferredKernel.id,
      'editor': _preferredEditor.name,
      'layout': _layout.name,
      if (_paneTabs) 'paneTabs': true,
      'settings': _settings,
      if (_hostModels.isNotEmpty) 'hostModels': _hostModels,
      'contextPicks': 1,
      'agents': _agentSettings,
      'ignoredRecommendations': [..._ignoredRecommendations],
      if (_welcomed) 'welcomed': true,
      if (_welcomeDemo case (:final folder, :final at))
        'welcomeDemo': {'folder': folder, 'at': at.toIso8601String()},
      'sidebar': {
        'grouping': ?_sidebarGrouping,
        'projectSort': ?_projectSort?.name,
        'collapsed': [..._collapsedGroups],
        'showArchived': _showArchived,
        'pinned': [..._pinned],
        'archived': [..._archived],
        if (_pending.isNotEmpty)
          'pending': {
            for (final MapEntry(:key, :value) in _pending.entries)
              key: value.toIso8601String(),
          },
        'names': {..._names},
        'folders': [..._folders],
        'expanded': [..._expandedGroups],
        'projectOrder': [..._projectOrder],
        'pinnedProjects': [..._pinnedProjects],
        'sshHosts': [..._sshHosts],
        'hostNames': {..._hostNames},
        'projectNames': {..._projectNames},
        'sshServers': {
          for (final MapEntry(:key, :value) in _sshServers.entries)
            key: value.toJson(),
        },
        'host': ?_sidebarHost,
        if (_sidebarAll) 'allHosts': true,
        'hiddenProjects': {
          for (final MapEntry(:key, :value) in _hiddenProjects.entries)
            key: value.toIso8601String(),
        },
        'order': {
          for (final MapEntry(:key, :value) in _order.entries) key: [...value],
        },
        'asides': {
          for (final MapEntry(key: id, value: aside) in _asides.entries)
            id: {'parent': aside.parent, 'from': aside.from, 'at': ?aside.at},
        },
        'foldedAsides': [..._foldedAsides],
        if (_orchestratorWorkerIds.isNotEmpty)
          'orchestratorWorkers': [..._orchestratorWorkerIds],
        if (_orchestratorParentBySessionId.isNotEmpty)
          'orchestratorParents': {..._orchestratorParentBySessionId},
      },
      'ide': {
        'folder': ?_ideFolder,
        'recentFolders': [..._recentFolders],
        'recentFiles': [..._recentFiles],
        // Those of the folders still recent.
        'views': {
          for (final MapEntry(key: folder, :value) in _ideViews.entries)
            if (folder == _ideFolder || _recentFolders.contains(folder))
              folder: value,
        },
        'chats': {
          for (final MapEntry(key: folder, value: tabs) in _ideChats.entries)
            if (_keptTabs(tabs) case final ids when ids.isNotEmpty)
              folder: {'tabs': ids, 'shown': ?_keptTab(_ideChatShown[folder])},
        },
      },
      'workspaces': [
        for (final workspace in _workspaces.values) workspace.toJson(),
      ],
      'addedFolders': _addedFolders,
      'projectIcons': {
        for (final MapEntry(:key, :value) in _projectIcons.entries)
          key: value.toJson(),
      },
      'recentIcons': [for (final icon in _recentIcons) icon.toJson()],
      'emojiStyle': ?_emojiStyle?.name,
      if (_threadTags.isNotEmpty)
        'threadTags': [for (final tag in _threadTags) tag.toJson()],
      if (_threadTagLinks.isNotEmpty)
        'threadTagLinks': {
          for (final MapEntry(:key, :value) in _threadTagLinks.entries)
            if (value.isNotEmpty) key: [...value],
        },
      'chat': ?_chatViewToSave(),
      'sidePanel': ?_sidePanelView,
      'remoteBrowser': ?_remoteBrowserView,
      if (_remoteLocations.isNotEmpty) 'remoteLocations': _remoteLocations,
      'colorTheme': ?_colorTheme,
      'colorThemeData': ?_colorThemeData,
      if (_autoDetectColorScheme) 'autoDetectColorScheme': true,
      'preferredLightColorTheme': ?_preferredLightColorTheme,
      'preferredDarkColorTheme': ?_preferredDarkColorTheme,
    });
  }

  /// The panes to save: as kept, until [load] has shown them again.
  Object? _chatViewToSave() {
    if (!_chatViewRestored) return _keptChatView;
    final view = _chatView;
    _chatViewSaved = jsonEncode(view);
    return view;
  }

  /// An IDE tab as kept: its session's id, none for a new agent's.
  static String? _keptTab(Object? tab) => switch (tab) {
    final String id => id,
    final AgentThread thread => thread.id,
    _ => null,
  };

  static List<String> _keptTabs(List<Object> tabs) => [
    for (final tab in tabs) ?_keptTab(tab),
  ];

  static Map<String, String> _sanitizeModeForAgent(
    Map<String, String> settings, {
    required bool disallowOrchestrator,
  }) {
    if (disallowOrchestrator &&
        settings[KernelChoiceKind.mode.name] == orchestratorModeId) {
      settings[KernelChoiceKind.mode.name] = 'agent';
    }
    return settings;
  }

  /// Keeps [thread]'s choices for when it is opened again, e.g. after a
  /// restart. True if they changed.
  bool _keepChoices(AgentThread thread, _Snapshot snapshot) {
    final id = thread.isOpen ? thread.session.sessionId : thread.record?.id;
    if (id == null) return false;
    final disallowOrchestrator =
        isAppFolder(thread.project.path) || isOrchestratorWorkerThread(thread);
    final keptMode = disallowOrchestrator && snapshot.mode == orchestratorModeId
        ? 'agent'
        : snapshot.mode;
    final choices = {
      for (final (kind, value) in [
        (KernelChoiceKind.mode, keptMode),
        (KernelChoiceKind.permission, snapshot.permission),
        (KernelChoiceKind.model, snapshot.model),
        (KernelChoiceKind.effort, snapshot.effort),
        (KernelChoiceKind.context, snapshot.context),
        (KernelChoiceKind.fast, snapshot.fast),
      ])
        kind.name: ?value,
      for (final entry
          in _agentSettings[id]?.entries ?? <String, String>{}.entries)
        if (entry.key.startsWith('${KernelChoiceKind.fast.name}@'))
          entry.key: entry.value,
      if (snapshot.model case final model? when snapshot.fast != null)
        modelSettingKey(KernelChoiceKind.fast, model): snapshot.fast!,
    };
    if (choices.isEmpty || mapEquals(choices, _agentSettings[id])) {
      return false;
    }
    // The most recent last, the oldest dropped.
    _agentSettings
      ..remove(id)
      ..[id] = choices;
    while (_agentSettings.length > _keptAgents) {
      _agentSettings.remove(_agentSettings.keys.first);
    }
    return true;
  }

  // --- Threads -------------------------------------------------------------------

  /// Sessions taken off the list this run: a refresh does not bring them
  /// back.
  final Set<String> _removed = {};

  final Map<AgentThread, VoidCallback> _listeners = {};
  final Map<AgentThread, _Snapshot> _snapshots = {};

  void _add(AgentThread thread) {
    _threads.add(thread);
    thread._onOpened = _listen;
    if (thread.isOpen) _listen(thread);
    _snapshots[thread] = thread._snapshot;
  }

  void _listen(AgentThread thread) {
    if (_listeners.containsKey(thread)) return;
    // Named while closed: its CLI keeps the name once running.
    if (_names[thread.record?.id] case final name?) thread.session.rename(name);
    thread.session.sessionReferenceNotes = (text) =>
        sessionReferenceNotes?.call(thread, text) ?? const [];
    _followDraft(thread);
    thread._quietSince = DateTime.now();
    thread._refreshLastUserMessage();
    void listener() => _sync(thread);
    _listeners[thread] = listener;
    thread.session.addListener(listener);
    _snapshots[thread] = thread._snapshot;
  }

  /// Busy open shadow threads deferred until they become safely idle.
  final Map<AgentThread, AgentThread> _deferredShadowConverge = {};

  static bool _canAbsorbOpenShadow(ChatSession session) {
    if (session.isDisposed) return false;
    if (session.isStreaming ||
        session.pendingInteraction != null ||
        session.canStartPlan) {
      return false;
    }
    if (session.tasks?.isNotEmpty ?? false) return false;
    if (session.queued.isNotEmpty) return false;
    final draftContent = session.draft.content;
    if (draftContent != null && hasNonWhitespace(draftContent)) return false;
    return true;
  }

  /// Absorbs any disk-shadow thread on the same machine/remote host whose
  /// `record.id` matches [thread]'s authoritative live [sessionId]. Returns
  /// `true` if at least one shadow was merged and removed.
  bool _absorbShadowThreads(AgentThread thread, String sessionId) {
    final shadows = <AgentThread>[];
    for (final other in _threads) {
      if (identical(other, thread) ||
          other.project.host != thread.project.host ||
          other.record?.id != sessionId) {
        continue;
      }
      if (other.isOpen && !_canAbsorbOpenShadow(other.session)) {
        _deferredShadowConverge[other] = thread;
        continue;
      }
      _deferredShadowConverge.remove(other);
      shadows.add(other);
    }
    if (shadows.isEmpty) return false;
    final focusedBefore = _selected;
    var becameArchived = false;
    var tagsChanged = false;
    final toDispose = <ChatSession>[];
    for (final other in shadows) {
      if (other._named && !thread._named) {
        thread._title = other._title;
        thread._named = true;
        thread._wantsTitle = false;
        thread._fallbackTitle = null;
        if (other._manualRenameVersion > thread._manualRenameVersion) {
          thread._manualRenameVersion = other._manualRenameVersion;
        }
        thread.session.rename(other._title);
      } else if (thread._title.isEmpty && other._title.isNotEmpty) {
        thread._title = other._title;
      }
      if (thread._lastUserMessage == null && other._lastUserMessage != null) {
        thread._lastUserMessage = other._lastUserMessage;
      }
      final wasArchived = thread.archived;
      final mergedArchived = thread.archived || other.archived;
      final mergedPinned = !mergedArchived && (thread.pinned || other.pinned);
      thread.archived = mergedArchived;
      thread.pinned = mergedPinned;
      if (!wasArchived && mergedArchived) becameArchived = true;
      if (other.updatedAt.isAfter(thread.updatedAt)) {
        thread.updatedAt = other.updatedAt;
      }
      if (_draftKeys.remove(other) case final key?) {
        _draftKeys.putIfAbsent(thread, () => key);
      }
      if (_pendingThreadTags.remove(other) case final otherTags?) {
        final merged = _threadTagLinks.putIfAbsent(sessionId, () => []);
        for (final tag in otherTags) {
          if (!merged.contains(tag)) {
            merged.add(tag);
            tagsChanged = true;
          }
        }
      }
      final otherShown = _grid.contains(other);
      final otherCovered = _grid.isCovered(other);
      final threadShown = _grid.contains(thread);
      final threadCovered = _grid.isCovered(thread);
      if (otherShown) {
        if (threadShown) {
          if (threadCovered && identical(_grid.ownerOf(thread), other)) {
            _grid.forget(thread);
          }
          if (_grid.uncover(other) == null) _grid.remove(other);
          _grid.forget(other);
        } else {
          if (threadCovered) _grid.forget(thread);
          _grid.replace(other, thread);
        }
      } else if (otherCovered) {
        _grid.forget(other);
      }
      if (identical(focusedBefore, other)) {
        _selected = thread;
      }
      for (final history in [_agentsBack, _agentsForward]) {
        for (var i = 0; i < history.length; i++) {
          if (identical(history[i], other)) history[i] = thread;
        }
      }
      if (_windowAgents.contains(other)) {
        _windowAgents = {
          for (final t in _windowAgents)
            if (identical(t, other)) thread else t,
        };
      }
      for (final folder in [..._ideChats.keys]) {
        final tabs = _ideChats[folder]!;
        final at = tabs.indexOf(other);
        if (at >= 0) {
          if (tabs.contains(thread)) {
            tabs.removeAt(at);
          } else {
            tabs[at] = thread;
          }
        }
        if (identical(_ideChatShown[folder], other)) {
          _ideChatShown[folder] = thread;
        }
      }
      for (final key in [..._pendingAsides.keys]) {
        final entry = _pendingAsides[key]!;
        if (identical(key, other)) {
          _pendingAsides.remove(other);
          if (!identical(entry.parent, thread)) {
            _pendingAsides.putIfAbsent(thread, () => entry);
          }
          continue;
        }
        if (identical(entry.parent, other) || identical(entry.from, other)) {
          final nextParent = identical(entry.parent, other)
              ? thread
              : entry.parent;
          final nextFrom = identical(entry.from, other) ? thread : entry.from;
          if (!identical(key, nextParent)) {
            _pendingAsides[key] = (parent: nextParent, from: nextFrom);
          } else {
            _pendingAsides.remove(key);
          }
        }
      }
      _deleting.remove(other);
      _deferredShadowConverge.remove(other);
      _deferredShadowConverge.removeWhere(
        (_, owner) => identical(owner, other),
      );
      _snapshots.remove(other);
      _turnsRun.remove(other);
      _ideChatsUnkept.remove(other);
      _orchestratorWorkerThreads.remove(other);
      _isolatedModelChoiceThreads.remove(other);
      _orchestratorParentByThread.remove(other);
      _workerDirectWatchReady.remove(other);
      _seenWorkerUserMessageKeys.remove(other);
      if (identical(_pendingOrchestratorPanelThread, other)) {
        _pendingOrchestratorPanelThread = thread;
      }
      final listener = _listeners.remove(other);
      if (other.isOpen) {
        final shadowSession = other.session;
        if (listener != null) shadowSession.removeListener(listener);
        toDispose.add(shadowSession);
      }
      _threads.remove(other);
    }
    if (becameArchived) _leave(thread);
    if (tagsChanged) _save();
    for (final session in toDispose) {
      session
        ..stop()
        ..dispose();
    }
    return true;
  }

  /// Keeps the sidebar current as the agent works: names a new agent after
  /// its first message, notes what was seen, and notifies only when
  /// something shown changed (not on every streamed character).
  void _sync(AgentThread thread) {
    if (!_threads.contains(thread)) return;
    final session = thread.session;
    if (_deferredShadowConverge[thread] case final owner?) {
      if (!_threads.contains(owner) || !owner.isOpen) {
        _deferredShadowConverge.remove(thread);
      } else if (_canAbsorbOpenShadow(session)) {
        final ownerSid = owner.session.sessionId?.trim();
        if (ownerSid != null && ownerSid.isNotEmpty) {
          _deferredShadowConverge.remove(thread);
          if (_absorbShadowThreads(owner, ownerSid)) {
            _snapshots[owner] = owner._snapshot;
            notifyListeners();
          }
          return;
        }
      }
    }
    final before = _snapshots[thread];
    final liveSessionId = thread.isOpen ? session.sessionId?.trim() : null;
    final absorbed =
        liveSessionId != null &&
        liveSessionId.isNotEmpty &&
        before?.sessionId != liveSessionId &&
        _absorbShadowThreads(thread, liveSessionId);
    thread._refreshLastUserMessage();
    if (thread.id case final sid? when sid.isNotEmpty) {
      if (_orchestratorWorkerThreads.contains(thread) &&
          !_orchestratorWorkerIds.contains(sid)) {
        markOrchestratorWorkerSession(sid);
      }
      if (_orchestratorParentByThread[thread] case final parentId?
          when _orchestratorParentBySessionId[sid] != parentId) {
        recordOrchestratorParentSession(sid, parentId);
      }
    }
    if (isOrchestratorWorkerThread(thread) && !session.loadingHistory) {
      final seen = _seenWorkerUserMessageKeys[thread] ??= <String>{};
      if (_workerDirectWatchReady.add(thread)) {
        for (var i = 0; i < session.itemCount; i++) {
          final item = session.itemAt(i);
          if (item is UserMessageItem &&
              item.fromAgent == null &&
              item.fromSession == null) {
            seen.add(session.itemIdAt(i) ?? '#$i:${item.text}');
          }
        }
      } else if (thread.id case final sid? when sid.isNotEmpty) {
        for (var i = 0; i < session.itemCount; i++) {
          final item = session.itemAt(i);
          if (item is UserMessageItem &&
              item.fromAgent == null &&
              item.fromSession == null) {
            final key = session.itemIdAt(i) ?? '#$i:${item.text}';
            if (seen.add(key)) {
              onOrchestratorWorkerUserMessage?.call(sid, item.text);
            }
          }
        }
      }
    }
    _noteLimit(thread);
    if (session.isStreaming) {
      thread._quietSince = null;
      thread._goneOnElsewhere = false;
    } else {
      thread._quietSince ??= DateTime.now();
    }
    // Renamed in Claude Code (/rename): named so here too. A backend's own
    // automatic title (e.g. Antigravity) yields to the auxiliary titler.
    if (session.takeRenamed() case (:final title, :final automatic)?) {
      if (automatic) {
        _noteAutomaticTitle(thread, title);
      } else {
        _applyRename(thread, title, manual: !session.loadingHistory);
      }
    }
    // An agent of the app's own (a bot's) or an orchestrator worker is named
    // explicitly, not by what it was first told nor by an auxiliary model.
    if (isAppFolder(thread.project.path) ||
        isOrchestratorWorkerThread(thread)) {
      thread._wantsTitle = false;
    } else {
      if (thread._title.isEmpty && session.itemCount > 0) {
        if (session.itemAt(0) case UserMessageItem(:final text)) {
          thread._title = text.trim().split('\n').first;
        }
      }
      if (thread._wantsTitle) _askTitle(thread);
    }
    // Sent something: its folder is a project now, if it was not.
    if (!_isUntouched(thread) &&
        (!_projects.contains(thread.project) ||
            _isUnopenedTemp(thread.project.path))) {
      _listProject(thread.project);
    }
    if (_ideChatsUnkept.contains(thread) && thread.id != null) {
      _ideChatsUnkept.remove(thread);
      _save();
    }
    // Sending a new user message automatically clears a manual pending mark,
    // while background completions / unread updates preserve it.
    if (thread.pending && session.userSendSeq > thread._pendingUserSendSeq) {
      thread._pendingSince = null;
      _keepMarks(thread);
    }
    // What ends in view is seen, while the window is in front.
    if (_windowActive && isShown(thread)) thread._markSeen();
    if (session.lastTurnEndSeq > thread._completedSeq) {
      thread._completedSeq = session.lastTurnEndSeq;
      if (!session.lastTurnInterrupted) {
        thread._lastCompletedAt = DateTime.now();
      }
    }
    if (thread.status == ThreadStatus.needsInput) {
      thread._needsInputSince ??= DateTime.now();
    } else {
      thread._needsInputSince = null;
    }
    if (thread.shownStatus == ThreadStatus.running) {
      thread._runningSince ??= DateTime.now();
    } else {
      thread._runningSince = null;
    }
    // Pinned, archived or pending before its first message gave it an id.
    if (thread.pinned || thread.archived || thread.pending) _keepMarks(thread);
    // Attached under a parent before its first message gave it an id.
    _keepAside(thread);
    // Tagged before its first message gave it an id.
    _keepThreadTags(thread);
    final snapshot = thread._snapshot;
    if (snapshot == before && !absorbed) return;
    var changed = _keepChoices(thread, snapshot);
    // Picked for an agent of the app's own (a bot's), an orchestrator
    // worker, or an isolated thread (e.g. scheduled task): its alone, never
    // overwriting the user's global defaults.
    if (before != null &&
        !isAppFolder(thread.project.path) &&
        !isOrchestratorWorkerThread(thread) &&
        !_isolatedModelChoiceThreads.contains(thread)) {
      // Picked for this agent: the next new one starts with it too.
      if (before.kernel != snapshot.kernel) {
        _preferredKernel = thread.kernel;
        changed = true;
      }
      void remember(KernelChoiceKind kind, String? was, String? now) {
        if (now != null && was != null && now != was) {
          _settings[kind.name] = now;
          changed = true;
        }
      }

      if (snapshot.mode == 'plan') {
        // Plan stays per-session; if switching directly out of Orchestrator
        // into Plan, clear the global Orchestrator default so the next new
        // user conversation does not stay stuck in Orchestrator mode.
        if (before.mode == orchestratorModeId &&
            _settings[KernelChoiceKind.mode.name] == orchestratorModeId) {
          _settings.remove(KernelChoiceKind.mode.name);
          changed = true;
        }
      } else {
        remember(KernelChoiceKind.mode, before.mode, snapshot.mode);
      }
      remember(
        KernelChoiceKind.permission,
        before.permission,
        snapshot.permission,
      );
      if (RemoteLocation.hostOf(thread.project.path) case final host?) {
        final now = snapshot.model;
        if (now != null && before.model != null && now != before.model) {
          _hostModels[host] = now;
          changed = true;
        }
      } else {
        remember(KernelChoiceKind.model, before.model, snapshot.model);
      }
      remember(KernelChoiceKind.effort, before.effort, snapshot.effort);
      remember(KernelChoiceKind.context, before.context, snapshot.context);
      // And each model's own, for it to go back to (see modelSettingKey):
      // its context only as picked with it, not as it came with a switch
      // to it (its upstream's, else another model's), for it to follow its
      // upstream until one is (#914).
      if (snapshot.model case final model?) {
        for (final (kind, value) in [
          (KernelChoiceKind.effort, snapshot.effort),
          if (before.model == model &&
              before.context != null &&
              snapshot.context != before.context)
            (KernelChoiceKind.context, snapshot.context),
        ]) {
          final key = modelSettingKey(kind, model);
          if (value != null && _settings[key] != value) {
            _settings[key] = value;
            changed = true;
          }
        }
      }
    }
    if (before != null && before.status != snapshot.status) {
      thread.updatedAt = DateTime.now();
    }
    if (changed) _save();
    _snapshots[thread] = snapshot;
    notifyListeners();
  }

  /// Whether the window is in front: what ends in view while it is not
  /// is unread until it is again.
  bool get windowActive => _windowActive;
  bool _windowActive = true;
  set windowActive(bool active) {
    if (active == _windowActive) return;
    _windowActive = active;
    if (active && _markShownSeen()) notifyListeners();
  }

  /// Whether [thread] shows in the window: in one of the chat's panes, or,
  /// while the IDE shows, as its folder's chat. With the IDE's windows,
  /// in the chat's panes while its window shows, or as the chat of one of
  /// theirs. Either way, in a window of its own.
  bool isShown(AgentThread thread) =>
      _windowAgents.contains(thread) ||
      (ideWindows != null
          ? (_chatWindowShown && _grid.contains(thread)) ||
                _windowFolders.any(
                  (folder) => identical(ideChat(folder), thread),
                )
          : switch (_layout) {
              WorkspaceLayout.chat => _grid.contains(thread),
              WorkspaceLayout.ide => switch (_ideFolder) {
                final folder? => identical(ideChat(folder), thread),
                null => false,
              },
            });

  /// Marks every unread agent listed in the sidebar as seen without
  /// touching those waiting on the user ([ThreadStatus.needsInput]).
  void markAllUnreadSeen() {
    var changed = false;
    for (final thread in _threads) {
      if (thread.archived ||
          thread.indicator != ThreadIndicator.unread ||
          !isVisibleInSidebar(thread)) {
        continue;
      }
      thread._markSeen();
      _snapshots[thread] = thread._snapshot;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// Marks or clears [thread] as manually unfinished ([ThreadStatus.pending]).
  /// Ignored for archived or untouched empty conversations when setting true.
  void setPending(AgentThread thread, bool pending) {
    if (!_setPending(thread, pending)) return;
    notifyListeners();
  }

  /// Marks or clears [threads] as manually unfinished, saving and notifying once.
  void setPendingAll(Iterable<AgentThread> threads, bool pending) {
    var changed = false;
    var saved = false;
    for (final thread in threads) {
      final result = _setPendingResult(thread, pending, save: false);
      changed = result.changed || changed;
      saved = result.saved || saved;
    }
    if (!changed && !saved) return;
    if (saved) _save();
    notifyListeners();
  }

  /// Marks every unread or manually pending agent listed in the sidebar as
  /// handled without touching those waiting on the user
  /// ([ThreadStatus.needsInput]) or actively running. When [only] is given,
  /// nested child conversations ([asidesOf]) are expanded automatically so
  /// clearing a parent promoted for a folded aside clears that aside too.
  void markAllPendingHandled({Iterable<AgentThread>? only}) {
    final targets = only == null
        ? _threads
        : {
            for (final thread in only) ...[thread, ...asidesOf(thread)],
          };
    var changed = false;
    var saved = false;
    for (final thread in targets) {
      if (thread.archived || !isVisibleInSidebar(thread)) continue;
      final indicator = thread.indicator;
      if (indicator == ThreadIndicator.needsInput ||
          indicator == ThreadIndicator.running) {
        continue;
      }
      var touched = false;
      if (thread.unread) {
        thread._markSeen();
        touched = true;
      }
      if (thread.pending) {
        final result = _setPendingResult(thread, false, save: false);
        touched = result.changed || touched;
        saved = result.saved || saved;
      }
      if (touched) {
        _snapshots[thread] = thread._snapshot;
        changed = true;
      }
    }
    if (!changed && !saved) return;
    if (saved) _save();
    notifyListeners();
  }

  bool _setPending(AgentThread thread, bool pending, {bool save = true}) {
    final result = _setPendingResult(thread, pending, save: save);
    return result.changed || result.saved;
  }

  ({bool changed, bool saved}) _setPendingResult(
    AgentThread thread,
    bool pending, {
    bool save = true,
  }) {
    if (pending && !thread.canMarkPending) {
      return (changed: false, saved: false);
    }
    final changed = thread.pending != pending;
    if (!changed) return (changed: false, saved: false);
    if (pending) {
      thread._pendingSince = DateTime.now();
      thread._pendingUserSendSeq = thread.isOpen
          ? thread.session.userSendSeq
          : 0;
    } else {
      thread._pendingSince = null;
    }
    _snapshots[thread] = thread._snapshot;
    final kept = _keepMarks(thread, save: save);
    return (changed: true, saved: kept);
  }

  /// Marks what shows as seen, while the window is in front; whether any
  /// was unread.
  bool _markShownSeen() {
    if (!_windowActive) return false;
    var changed = false;
    for (final thread in _threads) {
      if (!thread.unread || !isShown(thread)) continue;
      thread._markSeen();
      _snapshots[thread] = thread._snapshot;
      changed = true;
    }
    return changed;
  }

  // --- The chat's panes, kept between runs ----------------------------------

  /// The panes as the last run left them, until [load] shows them again.
  Map<Object?, Object?>? _keptChatView;
  bool _chatViewRestored = false;

  /// What [_chatView] was last saved as.
  String? _chatViewSaved;

  /// The agents shown side by side, the grid's layout (see [ChatGrid.
  /// toJson]), the one focused and where the lines are; an agent by its
  /// session's id, a new one by its folder. Each pane's other tabs too, by id: those under it ([ChatGrid.
  /// under]'s order) and all its tabs in their order.
  Map<String, Object?>? get _chatView {
    if (_grid.isEmpty) return null;
    final panes = _grid.panes;
    final focused = _selected;
    List<List<String>> ids(List<AgentThread> Function(AgentThread) of) => [
      for (final pane in panes) [for (final thread in of(pane)) ?thread.id],
    ];
    return {
      'panes': [
        for (final thread in panes) thread.id ?? {'new': thread.project.path},
      ],
      ..._grid.toJson(panes.indexOf),
      if (panes.any((pane) => _grid.under(pane).isNotEmpty)) ...{
        'under': ids(_grid.under),
        'tabs': ids(_grid.tabs),
      },
      if (focused != null && panes.contains(focused))
        'focused': panes.indexOf(focused),
    };
  }

  /// The panes as [_chatView] kept them, those whose agent is gone left
  /// out; the agent focused focused. Nothing with none left.
  void _restoreChatView() {
    final kept = _keptChatView;
    _keptChatView = null;
    _chatViewRestored = true;
    if (kept == null || _selected != null) return;
    final panes = switch (kept['panes']) {
      final List<Object?> panes => panes,
      _ => const <Object?>[],
    };
    final cells = ChatGrid.fromJson(kept) ?? ChatGrid<int>();
    final shown = <int, AgentThread>{};
    for (final pane in cells.panes) {
      final thread = switch (panes.elementAtOrNull(pane)) {
        final String id =>
          _threads.where((t) => t.id == id && !t.archived).firstOrNull,
        {'new': final String path} => switch (_projects
            .where((project) => project.path == path)
            .firstOrNull) {
          final project? =>
            _threads
                    .where(
                      (t) =>
                          t.project == project &&
                          _isUntouched(t) &&
                          !isOrchestratorWorkerThread(t) &&
                          !shown.containsValue(t) &&
                          _untouchedMatchesMode(
                            t,
                            project.path,
                            inheritOrchestrator: true,
                          ),
                    )
                    .firstOrNull ??
                _newThread(project, inheritOrchestrator: true),
          null => null,
        },
        _ => null,
      };
      if (thread != null &&
          !shown.containsValue(thread) &&
          !isAppFolder(thread.project.path)) {
        shown[pane] = thread;
      }
    }
    for (final pane in cells.panes) {
      if (!shown.containsKey(pane)) cells.remove(pane);
    }
    if (cells.isEmpty) return;
    _grid.adopt(cells, (pane) => shown[pane]!);
    // Each pane's other tabs, those whose agent is gone left out.
    List<AgentThread> keptTabs(String key, int pane) => [
      if (kept[key] case final List<Object?> lists)
        if (lists.elementAtOrNull(pane) case final List<Object?> ids)
          for (final id in ids.whereType<String>())
            ?_threads
                .where(
                  (t) =>
                      t.id == id && !t.archived && !isAppFolder(t.project.path),
                )
                .firstOrNull,
    ];
    for (final MapEntry(key: pane, value: thread) in shown.entries) {
      _grid.restoreTabs(
        thread,
        keptTabs('tabs', pane),
        keptTabs('under', pane),
      );
    }
    final focused = switch (kept['focused']) {
      final int pane => shown[pane],
      _ => null,
    };
    _focus(focused ?? _grid.topLeft!);
  }

  /// A line between the panes moved: kept where it is now.
  void keepGridLines() => _save();

  /// Saves the panes whenever they change: an agent opened, split off,
  /// closed or given its id.
  @override
  void notifyListeners() {
    _sidebarProjects = null;
    if (_chatViewRestored && jsonEncode(_chatView) != _chatViewSaved) {
      _save();
    }
    super.notifyListeners();
  }

  /// Shows [thread] and focuses it: in its pane if it has one, else in
  /// place of the focused one.
  void select(AgentThread thread) {
    // A bot's: the phone's, never shown here.
    if (isAppFolder(thread.project.path)) return;
    if (_selected case final before?
        when !identical(before, thread) && !before.untouched) {
      if (!identical(_agentsBack.lastOrNull, before)) _agentsBack.add(before);
      if (_agentsBack.length > _agentsKept) _agentsBack.removeAt(0);
      _agentsForward.clear();
    }
    _focus(thread);
    _followInSidebar(thread);
    notifyListeners();
  }

  /// The agents selected before the one in front, the latest last, and
  /// those gone back from: where the mouse's back and forward buttons go
  /// (#516), as a browser's history.
  final List<AgentThread> _agentsBack = [];
  final List<AgentThread> _agentsForward = [];
  static const _agentsKept = 50;

  bool _navigable(AgentThread thread) =>
      !identical(thread, _selected) &&
      !thread.archived &&
      !thread.untouched &&
      !_deleting.contains(thread) &&
      _threads.contains(thread) &&
      _projects.contains(thread.project) &&
      isVisibleInSidebar(thread);

  AgentThread? _peekNavigable(List<AgentThread> stack) {
    for (var i = stack.length - 1; i >= 0; i--) {
      final candidate = stack[i];
      if (_navigable(candidate)) return candidate;
    }
    return null;
  }

  /// The agent [navigate] with `back: true` would jump to, or null when none.
  AgentThread? get navigateBackTarget => _peekNavigable(_agentsBack);

  /// The agent [navigate] with `back: false` would jump to, or null when none.
  AgentThread? get navigateForwardTarget => _peekNavigable(_agentsForward);

  /// Whether [navigate] with `back: true` has an agent to go back to.
  bool get canNavigateBack => navigateBackTarget != null;

  /// Whether [navigate] with `back: false` has an agent to go forward to.
  bool get canNavigateForward => navigateForwardTarget != null;

  /// Selects the agent before, or (not [back]) the one gone back from; not
  /// those archived or deleted since. Whether there was one.
  bool navigate({required bool back}) {
    final from = back ? _agentsBack : _agentsForward;
    final to = back ? _agentsForward : _agentsBack;
    while (from.isNotEmpty) {
      final thread = from.removeLast();
      if (!_navigable(thread)) {
        continue;
      }
      if (_selected case final here?) to.add(here);
      _focus(thread);
      _followInSidebar(thread);
      notifyListeners();
      return true;
    }
    return false;
  }

  void _focus(AgentThread thread) {
    thread._markSeen();
    _snapshots[thread] = thread._snapshot;
    // An aside shows where the one it was asked beside does, or another
    // of its asides, in its place; and that one where its aside does.
    if (!_grid.contains(thread) && !_grid.isCovered(thread)) {
      if (_familyPane(thread) case final pane?) _grid.replace(pane, thread);
    }
    if (!_grid.contains(thread)) {
      final focused = _selected;
      // Under a pane: shown there again. Else in its project's pane, the
      // focused one first; else in the focused pane.
      final covering = _grid.panes
          .where((pane) => _grid.under(pane).contains(thread))
          .firstOrNull;
      final target =
          _paneOf(thread.project) ??
          (focused != null && _grid.contains(focused) ? focused : null);
      if (covering != null) {
        _grid.raise(covering, thread);
      } else if (target != null) {
        _showInPlaceOf(target, thread);
      } else {
        _grid.show(thread);
      }
    }
    _selected = thread;
  }

  /// The pane showing an agent of [project]: the focused one if it does,
  /// else the first; null where none does.
  AgentThread? _paneOf(Project project) {
    final focused = _selected;
    if (focused != null &&
        _grid.contains(focused) &&
        focused.project == project) {
      return focused;
    }
    return _grid.panes.where((pane) => pane.project == project).firstOrNull;
  }

  /// [thread] in [target]'s pane: of several, over it, to show again once
  /// [thread] closes (see [ChatGrid.cover]); alone, in its place.
  void _showInPlaceOf(AgentThread target, AgentThread thread) {
    if (_grid.length > 1) {
      _grid.cover(target, thread);
    } else {
      _grid.replace(target, thread);
    }
  }

  /// Whether [thread] has a pane: shown, or covered by another.
  bool _hasPane(AgentThread thread) =>
      _grid.contains(thread) || _grid.isCovered(thread);

  /// Shows [thread] in the half of [target]'s pane on its [side], and
  /// focuses it; where it shows already, only focuses it. Nothing where
  /// [target]'s pane cannot be split that way (see [ChatGrid.canSplit]).
  void openBeside(AgentThread thread, AgentThread target, PaneSide side) {
    if (!_grid.contains(thread)) {
      if (!_grid.canSplit(target, side)) return;
      _grid.split(target, side, thread);
    }
    select(thread);
  }

  /// Shows [thread] in [target]'s pane (see [_showInPlaceOf]), and focuses
  /// it; where it shows already, only focuses it.
  void openInPlaceOf(AgentThread target, AgentThread thread) {
    if (!_grid.contains(target)) return;
    if (!_grid.contains(thread)) _showInPlaceOf(target, thread);
    select(thread);
  }

  /// Rearranges an existing pane: beside [target] on [side], or swapping
  /// their places. The agents keep running; the moved one stays focused.
  void rearrangePane(AgentThread thread, AgentThread target, {PaneSide? side}) {
    if (_grid.rearrange(thread, target, side: side)) select(thread);
  }

  /// Pulls [thread] out of its pane's tabs: beside [target] on [side], or
  /// over [target] (when [side] is null). Whatever was under it stays in
  /// its old pane; the moved agent is focused.
  void detachTab(AgentThread thread, AgentThread target, {PaneSide? side}) {
    if (_grid.detach(thread, target, side: side)) select(thread);
  }

  /// Shows [covered], under [pane] (see [ChatGrid.cover]), in [pane]'s
  /// place, [pane] going under it; focused.
  void raiseCovered(AgentThread pane, AgentThread covered) {
    if (!_grid.under(pane).contains(covered)) return;
    _grid.raise(pane, covered);
    select(covered);
  }

  /// Takes [covered] from under [pane]: its tab closed, the agent goes on
  /// in the sidebar.
  void closeCovered(AgentThread pane, AgentThread covered) {
    if (!_grid.under(pane).contains(covered)) return;
    _grid.forget(covered);
    notifyListeners();
  }

  /// Whether a pane shows the agents under it as tabs above its
  /// conversation, rather than behind a layers button.
  bool get paneTabs => _paneTabs;
  bool _paneTabs = false;
  set paneTabs(bool tabs) {
    if (tabs == _paneTabs) return;
    _paneTabs = tabs;
    _save();
    notifyListeners();
  }

  /// Whether [thread]'s pane can close: another shows beside it.
  bool canClosePane(AgentThread thread) =>
      _grid.contains(thread) && _grid.length > 1;

  /// Closes [thread]'s pane: the agent it covered shows there again, else
  /// the one beside it takes its place; the last one stays. The agent goes
  /// on, in the sidebar.
  void closePane(AgentThread thread) {
    if (!canClosePane(thread)) return;
    final heir = _grid.uncover(thread) ?? _grid.remove(thread)!;
    if (identical(thread, _selected)) _focus(heir);
    notifyListeners();
  }

  /// Opens a new, empty agent in [project] (by default the current one's,
  /// if it is where the sidebar lists: else the first project there). An
  /// untouched new agent there is reused rather than piling up.
  AgentThread create({Project? project}) {
    project ??= switch (_selected?.project) {
      final current? when !isHidden(current) && listsHost(current.host) =>
        current,
      final current =>
        sidebarProjectsHere.firstOrNull ??
            (current != null && !isHidden(current) ? current : null) ??
            sidebarProjects.firstOrNull ??
            _projects.firstOrNull,
    };
    if (project == null) {
      throw StateError('No project to create an agent in');
    }
    for (final thread in _threads) {
      if (thread.project == project &&
          _isUntouched(thread) &&
          !isOrchestratorWorkerThread(thread) &&
          _untouchedMatchesMode(
            thread,
            project.path,
            inheritOrchestrator: true,
          )) {
        select(thread);
        return thread;
      }
    }
    final thread = _newThread(project, inheritOrchestrator: true);
    select(thread);
    return thread;
  }

  /// Creates an isolated background [ChatSession] for an internal
  /// cross-agent orchestrator worker without registering it in [threads] or
  /// the sidebar. Once the underlying kernel reports a [ChatSession.sessionId],
  /// it is persisted in [_orchestratorWorkerIds] so catalog reloads never pull
  /// it into the user's formal conversation list.
  ChatSession openOrchestratorWorkerSession(
    Project project, {
    KernelDescriptor? kernel,
    String? cwd,
    SessionRecord? resume,
    bool approvesAll = false,
    bool noQuestions = false,
    List<String> disallowedTools = const [],
  }) {
    final workerCwd = (cwd != null && cwd.trim().isNotEmpty)
        ? cwd.trim()
        : project.path;
    final resolvedKernel =
        kernel ??
        switch (agentSetup?.call(project.path)?.kernel) {
          final id? => kernels.where((k) => k.id == id).firstOrNull,
          null => null,
        } ??
        _preferredKernel;
    final settings = _sanitizeModeForAgent(
      _setUp(project.path, {
        ..._preferredSettingsFor(project.path),
        KernelChoiceKind.model.name: ?ModelProviders.current.defaultModel,
        if (noQuestions) KernelChoiceKind.mode.name: 'agent',
        if (approvesAll) KernelChoiceKind.permission.name: 'bypassPermissions',
      }),
      disallowOrchestrator: true,
    );
    if (resume != null && resume.id.trim().isNotEmpty) {
      markOrchestratorWorkerSession(resume.id);
    }
    KernelWorkspace? workerWorkspace() {
      final base = _kernelWorkspace(workerCwd);
      if (!approvesAll && !noQuestions && disallowedTools.isEmpty) {
        return base;
      }
      final mergedDisallowed = <String>[
        ...?base?.disallowedTools,
        for (final tool in disallowedTools)
          if (!(base?.disallowedTools.contains(tool) ?? false)) tool,
      ];
      return KernelWorkspace(
        folders: base?.folders ?? const [],
        instructions: base?.instructions ?? '',
        ownPrompt: base?.ownPrompt ?? false,
        tools: base?.tools,
        userServers: base?.userServers ?? false,
        allowedTools: base?.allowedTools ?? const [],
        disallowedTools: mergedDisallowed,
        approvesAll: (base?.approvesAll ?? false) || approvesAll,
        noQuestions: (base?.noQuestions ?? false) || noQuestions,
        reaches: base?.reaches ?? const [],
        queuedMessages: base?.queuedMessages,
        queuedInPlace: base?.queuedInPlace ?? false,
      );
    }

    final session = ChatSession(
      kernel: resolvedKernel,
      kernels: kernels,
      kernelContext: KernelContext(
        cwd: workerCwd,
        resume: resume,
        settings: settings,
        workspace: workerWorkspace,
      ),
      historyCount: 0,
    );
    String? recordedId;
    void trackSessionId() {
      if (_disposed) return;
      final sid = session.sessionId;
      if (sid == null || sid.isEmpty || sid == recordedId) return;
      recordedId = sid;
      markOrchestratorWorkerSession(sid);
    }

    session.addListener(trackSessionId);
    trackSessionId();
    return session;
  }

  /// A new agent in [project] for something other than the window to send
  /// to (a paired phone, `session_new`, an orchestrator worker, or a
  /// scheduled task): not shown, the window left as it is. When called with
  /// default options, an untouched new agent there that does not show is
  /// reused. Set [fresh] to always create a new thread, and
  /// [persistModelChoice] to `false` to prevent model/effort/kernel changes on
  /// this thread from overwriting global workspace defaults.
  AgentThread startAgent(
    Project project, {
    KernelDescriptor? kernel,
    String? cwd,
    SessionRecord? resume,
    bool approvesAll = false,
    bool noQuestions = false,
    List<String> disallowedTools = const [],
    bool hideFromSidebar = false,
    String? parentSessionId,
    String? workerName,
    bool fresh = false,
    bool persistModelChoice = true,
  }) {
    final trimmedCwd = cwd?.trim();
    final trimmedParent = parentSessionId?.trim();
    final trimmedWorkerName = workerName?.trim();
    final customized =
        fresh ||
        !persistModelChoice ||
        kernel != null ||
        (trimmedCwd != null && trimmedCwd.isNotEmpty) ||
        resume != null ||
        approvesAll ||
        noQuestions ||
        disallowedTools.isNotEmpty ||
        hideFromSidebar ||
        (trimmedParent != null && trimmedParent.isNotEmpty) ||
        (trimmedWorkerName != null && trimmedWorkerName.isNotEmpty);
    if (!customized) {
      for (final thread in _threads) {
        if (thread.project == project &&
            _isUntouched(thread) &&
            !_hasPane(thread) &&
            !isOrchestratorWorkerThread(thread) &&
            !_isolatedModelChoiceThreads.contains(thread) &&
            _untouchedMatchesMode(
              thread,
              project.path,
              inheritOrchestrator: false,
            )) {
          return thread;
        }
      }
      final thread = _newThread(project);
      notifyListeners();
      return thread;
    }
    final thread = _newThread(
      project,
      kernel: kernel,
      cwd: trimmedCwd != null && trimmedCwd.isNotEmpty ? trimmedCwd : null,
      resume: resume,
      approvesAll: approvesAll,
      noQuestions: noQuestions,
      disallowedTools: disallowedTools,
      hideFromSidebar: hideFromSidebar,
      parentSessionId: trimmedParent != null && trimmedParent.isNotEmpty
          ? trimmedParent
          : null,
      workerName: trimmedWorkerName != null && trimmedWorkerName.isNotEmpty
          ? trimmedWorkerName
          : null,
      persistModelChoice: persistModelChoice,
    );
    notifyListeners();
    return thread;
  }

  /// Ensures a persisted orchestrator child conversation [sessionId] exists as
  /// a sidebar-hidden [AgentThread] in [_threads] so `SessionLinks.open(id)`
  /// and cold-start runtime dock cards can open and resume it natively for
  /// 1-on-1 chat.
  AgentThread? ensureOrchestratorWorkerThread(
    Project project, {
    required String sessionId,
    required String title,
    KernelDescriptor? kernel,
    String? model,
    String? effort,
    String? cwd,
    String? parentSessionId,
    String? workerName,
    bool hideFromSidebar = true,
  }) {
    final trimmedId = sessionId.trim();
    if (trimmedId.isEmpty) return null;
    final trimmedTitle = title.trim();
    final trimmedParent = parentSessionId?.trim();
    for (final existing in _threads) {
      if (existing.id == trimmedId || existing.record?.id == trimmedId) {
        if (hideFromSidebar) {
          _orchestratorWorkerThreads.add(existing);
          markOrchestratorWorkerSession(trimmedId);
        }
        if (trimmedTitle.isNotEmpty &&
            (!existing.titled || existing._title == 'New Chat')) {
          existing
            .._title = trimmedTitle
            .._named = true
            .._wantsTitle = false;
        }
        if (trimmedParent != null && trimmedParent.isNotEmpty) {
          _orchestratorParentByThread[existing] = trimmedParent;
          recordOrchestratorParentSession(trimmedId, trimmedParent);
        }
        return existing;
      }
    }
    final workerCwd = (cwd != null && cwd.trim().isNotEmpty)
        ? cwd.trim()
        : project.path;
    final resolvedKernel =
        kernel ??
        switch (agentSetup?.call(project.path)?.kernel) {
          final id? => kernels.where((k) => k.id == id).firstOrNull,
          null => null,
        } ??
        _preferredKernel;
    final record = SessionRecord(
      id: trimmedId,
      title: trimmedTitle,
      updatedAt: DateTime.now(),
      cwd: workerCwd,
    );
    final workerDisallowedTools = hideFromSidebar
        ? const ['AskUserQuestion', 'EnterPlanMode', 'ExitPlanMode']
        : const <String>[];
    final trimmedModel = model?.trim();
    final trimmedEffort = effort?.trim();
    final settings = _sanitizeModeForAgent(
      _setUp(project.path, {
        ..._preferredSettingsFor(project.path),
        KernelChoiceKind.model.name: ?ModelProviders.current.defaultModel,
        ...?_agentSettings[trimmedId],
        if (trimmedModel != null && trimmedModel.isNotEmpty)
          KernelChoiceKind.model.name: trimmedModel,
        if (trimmedEffort != null && trimmedEffort.isNotEmpty)
          KernelChoiceKind.effort.name: trimmedEffort,
        KernelChoiceKind.mode.name: 'agent',
        if (hideFromSidebar)
          KernelChoiceKind.permission.name: 'bypassPermissions',
      }),
      disallowOrchestrator: hideFromSidebar,
    );
    final thread = AgentThread._(
      project: project,
      kernel: resolvedKernel,
      record: record,
      title: trimmedTitle,
      updatedAt: record.updatedAt,
      open: () => ChatSession(
        kernel: resolvedKernel,
        kernels: kernels,
        kernelContext: KernelContext(
          cwd: workerCwd,
          resume: record,
          settings: settings,
          workspace: () => _buildAgentWorkspace(
            workerCwd,
            approvesAll: hideFromSidebar,
            noQuestions: hideFromSidebar,
            disallowedTools: workerDisallowedTools,
            parentSessionId: trimmedParent,
            workerName: trimmedTitle.isNotEmpty ? trimmedTitle : workerName,
          ),
        ),
        historyCount: 0,
      ),
    );
    thread
      .._named = trimmedTitle.isNotEmpty
      .._wantsTitle = false;
    if (hideFromSidebar) {
      _orchestratorWorkerThreads.add(thread);
      markOrchestratorWorkerSession(trimmedId);
    }
    if (trimmedParent != null && trimmedParent.isNotEmpty) {
      _orchestratorParentByThread[thread] = trimmedParent;
      recordOrchestratorParentSession(trimmedId, trimmedParent);
    }
    _add(thread);
    notifyListeners();
    return thread;
  }

  KernelWorkspace? _buildAgentWorkspace(
    String cwd, {
    required bool approvesAll,
    required bool noQuestions,
    required List<String> disallowedTools,
    String? parentSessionId,
    String? workerName,
  }) {
    final base = _kernelWorkspace(cwd);
    final trimmedParent = parentSessionId?.trim();
    final trimmedWorkerName = workerName?.trim();
    final effectiveParent = (trimmedParent != null && trimmedParent.isNotEmpty)
        ? trimmedParent
        : base?.parentSessionId;
    final effectiveWorkerName =
        (trimmedWorkerName != null && trimmedWorkerName.isNotEmpty)
        ? trimmedWorkerName
        : base?.workerName;
    if (!approvesAll &&
        !noQuestions &&
        disallowedTools.isEmpty &&
        effectiveParent == base?.parentSessionId &&
        effectiveWorkerName == base?.workerName) {
      return base;
    }
    final mergedDisallowed = <String>[
      ...?base?.disallowedTools,
      for (final tool in disallowedTools)
        if (!(base?.disallowedTools.contains(tool) ?? false)) tool,
    ];
    return KernelWorkspace(
      folders: base?.folders ?? const [],
      instructions: base?.instructions ?? '',
      ownPrompt: base?.ownPrompt ?? false,
      tools: base?.tools,
      userServers: base?.userServers ?? false,
      allowedTools: base?.allowedTools ?? const [],
      disallowedTools: mergedDisallowed,
      approvesAll: (base?.approvesAll ?? false) || approvesAll,
      noQuestions: (base?.noQuestions ?? false) || noQuestions,
      reaches: base?.reaches ?? const [],
      queuedMessages: base?.queuedMessages,
      queuedInPlace: base?.queuedInPlace ?? false,
      parentSessionId: effectiveParent,
      workerName: effectiveWorkerName,
    );
  }

  /// A new, empty agent in [project], listed here but not shown.
  AgentThread _newThread(
    Project project, {
    KernelDescriptor? kernel,
    String? cwd,
    SessionRecord? resume,
    bool approvesAll = false,
    bool noQuestions = false,
    List<String> disallowedTools = const [],
    bool hideFromSidebar = false,
    String? parentSessionId,
    String? workerName,
    bool inheritOrchestrator = false,
    bool persistModelChoice = true,
  }) {
    final resolvedKernel =
        kernel ??
        switch (agentSetup?.call(project.path)?.kernel) {
          final id? => kernels.where((k) => k.id == id).firstOrNull,
          null => null,
        } ??
        _preferredKernel;
    final allowOrchestrator =
        inheritOrchestrator &&
        !hideFromSidebar &&
        (parentSessionId == null || parentSessionId.isEmpty) &&
        !noQuestions &&
        !approvesAll &&
        !isAppFolder(project.path);
    final settings = _sanitizeModeForAgent(
      _setUp(project.path, {
        ..._preferredSettingsFor(project.path),
        // Settings → Models' pick, if any, over the last one.
        KernelChoiceKind.model.name: ?ModelProviders.current.defaultModel,
        if (noQuestions) KernelChoiceKind.mode.name: 'agent',
        if (approvesAll) KernelChoiceKind.permission.name: 'bypassPermissions',
      }),
      disallowOrchestrator: !allowOrchestrator,
    );
    final agentCwd = cwd ?? project.path;
    final thread = AgentThread._(
      project: project,
      kernel: resolvedKernel,
      record: resume,
      title: resume?.title ?? '',
      updatedAt: resume?.updatedAt ?? DateTime.now(),
      open: () => ChatSession(
        kernel: resolvedKernel,
        kernels: kernels,
        kernelContext: KernelContext(
          cwd: agentCwd,
          resume: resume,
          settings: settings,
          workspace: () => _buildAgentWorkspace(
            agentCwd,
            approvesAll: approvesAll,
            noQuestions: noQuestions,
            disallowedTools: disallowedTools,
            parentSessionId: parentSessionId,
            workerName: workerName,
          ),
        ),
        historyCount: 0,
      ),
    );
    if (hideFromSidebar) {
      thread._wantsTitle = false;
      _orchestratorWorkerThreads.add(thread);
      if (resume != null && resume.id.trim().isNotEmpty) {
        markOrchestratorWorkerSession(resume.id);
      }
      if (parentSessionId != null && parentSessionId.isNotEmpty) {
        _orchestratorParentByThread[thread] = parentSessionId;
        if (resume != null && resume.id.trim().isNotEmpty) {
          recordOrchestratorParentSession(resume.id, parentSessionId);
        }
      }
    }
    if (!persistModelChoice) {
      _isolatedModelChoiceThreads.add(thread);
    }
    _add(thread);
    _listen(thread); // Opens it.
    if (approvesAll) {
      final permChoice = thread.session.permissions;
      if (permChoice != null && permChoice.selected.id != 'bypassPermissions') {
        final full = permChoice.options
            .where((o) => o.id == 'bypassPermissions')
            .firstOrNull;
        if (full != null) permChoice.onSelected(full);
      }
    }
    return thread;
  }

  /// Copies [thread]'s conversation into a new agent of its project (see
  /// [ChatSession.fork]): listed, with [thread]'s settings, not shown. Null
  /// when it could not be (its conversation says why). [message], when not
  /// empty, is sent there once what it copied is read (`/fork …`). Up to
  /// the user's message [before] (by its id) when given: a fork from the
  /// turn before it.
  Future<AgentThread?> fork(
    AgentThread thread, {
    ComposerMessage? message,
    String? before,
  }) async {
    final forked = await _fork(
      thread,
      '${thread.localizedTitle(l10n())} (fork)',
      before: before,
    );
    if (forked != null && message != null && !message.isEmpty) {
      unawaited(_sendOnceRead(forked, message));
    }
    return forked;
  }

  /// Sends [message] in [thread] after what it copied, read as it opens:
  /// else it would come first.
  Future<void> _sendOnceRead(
    AgentThread thread,
    ComposerMessage message,
  ) async {
    final session = thread.session;
    if (session.loadingHistory) await _historyRead(session);
    if (_disposed || !_threads.contains(thread)) return;
    session.send(message);
    notifyListeners();
  }

  /// [fork], the copy titled [title].
  Future<AgentThread?> _fork(
    AgentThread thread,
    String title, {
    String? before,
  }) async {
    final session = thread.session;
    final record = await session.fork(title: title, before: before);
    if (record == null || _disposed) return null;
    final settings = {
      for (final kind in KernelChoiceKind.values)
        if (kind != KernelChoiceKind.fast) kind.name: ?session.selected(kind),
    };
    if (settings.isNotEmpty) {
      _agentSettings[record.id] = settings;
      while (_agentSettings.length > _keptAgents) {
        _agentSettings.remove(_agentSettings.keys.first);
      }
    }
    final kernel = thread.kernel;
    final forked = AgentThread._(
      project: thread.project,
      kernel: kernel,
      record: record,
      title: title,
      updatedAt: record.updatedAt,
      open: () => ChatSession(
        kernel: kernel,
        kernels: kernels,
        kernelContext: KernelContext(
          cwd: record.cwd,
          resume: record,
          settings: _sanitizeModeForAgent(
            _setUp(record.cwd, {
              ..._preferredSettingsFor(record.cwd),
              ...?_agentSettings[record.id],
            }),
            disallowOrchestrator: true,
          ),
          workspace: () => _kernelWorkspace(record.cwd),
        ),
        historyCount: 0,
      ),
    );
    _add(forked);
    _save();
    notifyListeners();
    return forked;
  }

  // --- Asides (/btw) -----------------------------------------------------

  /// The conversations asked beside others (`/btw`) or started from another
  /// conversation (`session_new`), by their session's id: [parent] the one
  /// each is listed under, [from] the one it came from (the parent, or
  /// another child of it), [at] the id of the last item of [from]'s it holds
  /// (for `/btw` cards; null for delegated sub-conversations).
  final Map<String, ({String parent, String from, String? at})> _asides = {};

  /// Sub-conversations attached before their session (or their parent's) had
  /// an id, moved into [_asides] once both ids are known (see [_keepAside]).
  final Map<AgentThread, ({AgentThread parent, AgentThread from})>
  _pendingAsides = Map.identity();

  /// What an aside's agent is told with its first message.
  static const asideNote =
      '<system-reminder>The user started this conversation with /btw, '
      'branching it off the conversation above to ask something else on '
      'the side. Take what follows as a task of its own: do not carry on '
      "the earlier conversation's work unless asked to. That conversation's "
      'agent may still be working in the same folder meanwhile: read a file '
      'again before changing it, and do not undo or overwrite what it is '
      'changing.</system-reminder>';

  /// Whether [thread] is a delegated child conversation started via
  /// `session_new` (an attached child with `at == null`), excluding
  /// user-initiated `/btw` side questions (which record a non-null `at`).
  bool isDelegatedChildThread(AgentThread thread) {
    if (_pendingAsides[thread] case (:final parent, from: _)) {
      return _threads.contains(parent);
    }
    final id = thread.id;
    if (id == null) return false;
    return switch (_asides[id]) {
      (:final parent, from: _, at: null) => _threadWithId(parent) != null,
      _ => false,
    };
  }

  /// The conversation [thread] is listed under (asked beside via [askBeside],
  /// or started from via [attachChild]); null for one that is not, or once
  /// that one is gone.
  AgentThread? parentOf(AgentThread thread) {
    if (_pendingAsides[thread] case (:final parent, from: _)) {
      return _threads.contains(parent) ? parent : null;
    }
    return switch (_asides[thread.id]) {
      (:final parent, from: _, at: _) => _threadWithId(parent),
      null => null,
    };
  }

  /// The sub-conversations listed under [thread], the first started first.
  List<AgentThread> asidesOf(AgentThread thread) {
    final result = <AgentThread>[];
    final id = thread.id;
    if (id != null) {
      for (final MapEntry(key: aside, :value) in _asides.entries) {
        if (value.parent == id) {
          if (_threadWithId(aside) case final child?) result.add(child);
        }
      }
    }
    for (final MapEntry(key: child, :value) in _pendingAsides.entries) {
      if (identical(value.parent, thread) &&
          _threads.contains(child) &&
          !result.contains(child)) {
        result.add(child);
      }
    }
    return result;
  }

  /// The sub-conversations each conversation has listed under it, of those
  /// that have.
  Map<AgentThread, List<AgentThread>> get asidesByParent {
    final byId = {for (final thread in _threads) ?thread.id: thread};
    final asides = <AgentThread, List<AgentThread>>{};
    for (final MapEntry(key: aside, :value) in _asides.entries) {
      if ((byId[value.parent], byId[aside]) case (
        final parent?,
        final child?,
      )) {
        asides.putIfAbsent(parent, () => []).add(child);
      }
    }
    for (final MapEntry(key: child, :value) in _pendingAsides.entries) {
      if (!_threads.contains(child) || !_threads.contains(value.parent)) {
        continue;
      }
      final list = asides.putIfAbsent(value.parent, () => []);
      if (!list.contains(child)) list.add(child);
    }
    return asides;
  }

  /// Lists [child] as a second-level conversation under [from] (or [from]'s
  /// parent, keeping nesting to one level), persisting once both have session
  /// ids.
  void attachChild(AgentThread child, AgentThread from) {
    if (isOrchestratorWorkerThread(child)) return;
    final parent = parentOf(from) ?? from;
    if (identical(child, parent) ||
        !_threads.contains(child) ||
        !_threads.contains(parent)) {
      return;
    }
    final (childId, parentId) = (child.id, parent.id);
    if (childId != null && parentId != null) {
      if (_wouldCreateAsideCycle(childId, parentId)) return;
      _pendingAsides.remove(child);
      _asides[childId] = (
        parent: parentId,
        from: from.id ?? parentId,
        at: null,
      );
      _save();
    } else {
      _pendingAsides[child] = (parent: parent, from: from);
    }
    notifyListeners();
  }

  /// Attaches [child] as a user-opened `/btw` side conversation (`at != null`)
  /// in unit/widget tests so sidebar nesting tests exercise visible `/btw`
  /// entries rather than hidden AI-delegated `attachChild` entries.
  @visibleForTesting
  void attachSideForTesting(
    AgentThread child,
    AgentThread from, {
    required String at,
  }) {
    final parent = parentOf(from) ?? from;
    final childId = child.id;
    final parentId = parent.id;
    if (childId == null ||
        parentId == null ||
        _wouldCreateAsideCycle(childId, parentId)) {
      return;
    }
    _asides[childId] = (parent: parentId, from: from.id ?? parentId, at: at);
    notifyListeners();
  }

  /// Moves pending sub-conversation links involving [thread] into [_asides]
  /// once session ids are available.
  void _keepAside(AgentThread thread) {
    if (_pendingAsides.isEmpty) return;
    final id = thread.id;
    if (id == null) return;
    var saved = false;
    if (_pendingAsides[thread] case (:final parent, :final from)) {
      final root = parentOf(parent) ?? parent;
      if (root.id case final parentId?) {
        _pendingAsides.remove(thread);
        if (!_wouldCreateAsideCycle(id, parentId)) {
          _asides[id] = (parent: parentId, from: from.id ?? parentId, at: null);
          saved = true;
        }
      }
    }
    for (final entry in [..._pendingAsides.entries]) {
      final child = entry.key;
      final childId = child.id;
      if (childId == null) continue;
      if (identical(entry.value.parent, thread) ||
          identical(entry.value.from, thread)) {
        final root = parentOf(entry.value.parent) ?? entry.value.parent;
        if (root.id case final parentId?) {
          _pendingAsides.remove(child);
          if (!_wouldCreateAsideCycle(childId, parentId)) {
            _asides[childId] = (
              parent: parentId,
              from: entry.value.from.id ?? parentId,
              at: null,
            );
            saved = true;
          }
        }
      }
    }
    if (saved) _save();
  }

  /// The conversations asked beside [thread] where it shows them: after
  /// its item of each id.
  Map<String, List<AgentThread>> asidesAt(AgentThread thread) {
    final id = thread.id;
    if (id == null) return const {};
    final at = <String, List<AgentThread>>{};
    for (final MapEntry(key: aside, :value) in _asides.entries) {
      if (value.from != id || value.at == null) continue;
      if (_threadWithId(aside) case final child?) {
        at.putIfAbsent(value.at!, () => []).add(child);
      }
    }
    return at;
  }

  /// Whether [thread] can have a conversation asked beside it: it has
  /// something to copy.
  bool canAskBeside(AgentThread thread) =>
      thread.id != null &&
      thread.session.canFork &&
      thread.session.forkEndsAt != null;

  /// Asks [question] in a new conversation beside [from] (`/btw`): a copy
  /// of all of it so far (see [ChatSession.fork]) with its choices, told
  /// it was asked on the side, titled after the question, listed under
  /// [from] (under [from]'s, for an aside of an aside: one level only).
  /// Not shown. Null when it could not be copied ([from] says why).
  Future<AgentThread?> askBeside(
    AgentThread from,
    ComposerMessage question,
  ) async {
    final parent = parentOf(from) ?? from;
    final (parentId, fromId) = (parent.id, from.id);
    if (parentId == null || fromId == null) return null;
    final at = from.session.forkEndsAt ?? '';
    final firstLine = question.text.trim().split('\n').first;
    final aside = await _fork(
      from,
      firstLine.isEmpty ? from.localizedTitle(l10n()) : firstLine,
    );
    final id = aside?.id;
    if (aside == null || id == null) return null;
    _asides[id] = (parent: parentId, from: fromId, at: at);
    _save();
    notifyListeners();
    // After what it copied, read as it opens: else it would come first.
    final session = aside.session;
    if (session.loadingHistory) await _historyRead(session);
    if (_disposed || !_threads.contains(aside)) return aside;
    session.send(question, notes: const [asideNote]);
    _titleAfter(aside, question.text, question.images);
    notifyListeners();
    return aside;
  }

  /// Whether the sidebar folds the asides listed under [thread].
  bool asidesFolded(AgentThread thread) => _foldedAsides.contains(thread.id);

  /// The conversations whose asides the sidebar folds, by session id.
  final Set<String> _foldedAsides = {};

  void toggleAsidesFolded(AgentThread thread) {
    final id = thread.id;
    if (id == null) return;
    if (!_foldedAsides.remove(id)) _foldedAsides.add(id);
    _save();
    notifyListeners();
  }

  /// Makes [aside] a conversation of its own, no longer listed under the
  /// one it was asked beside, nor shown from it.
  void detach(AgentThread aside) {
    final pending = _pendingAsides.remove(aside) != null;
    final id = aside.id;
    final stored = id != null && _asides.remove(id) != null;
    if (!pending && !stored) return;
    if (stored) _save();
    notifyListeners();
  }

  /// [thread]'s and its sub-conversations' panes: where a sub-conversation
  /// shows in place of the one shown (see [_focus]). When a parent and a
  /// sibling are split side by side, opening another sibling replaces the
  /// sibling pane so the parent stays visible beside it.
  AgentThread? _familyPane(AgentThread thread) {
    final root = parentOf(thread) ?? thread;
    final family = _grid.panes
        .where(
          (pane) =>
              !identical(pane, thread) &&
              (identical(pane, root) || identical(parentOf(pane), root)),
        )
        .toList();
    if (family.isEmpty) return null;
    if (!identical(thread, root)) {
      if (family.where((pane) => !identical(pane, root)).firstOrNull
          case final sibling?) {
        return sibling;
      }
    }
    return family.first;
  }

  /// Forgets the asides of sessions gone, and those whose parent is.
  bool _forgetGoneAsides(Set<String> ids) {
    final count = _asides.length + _foldedAsides.length;
    _asides.removeWhere(
      (id, aside) => !ids.contains(id) || !ids.contains(aside.parent),
    );
    _foldedAsides.retainAll(ids);
    return _asides.length + _foldedAsides.length != count;
  }

  static bool _isUntouched(AgentThread thread) => thread.untouched;

  /// Takes the untouched [thread] off the list: nothing of it was kept, so
  /// unlike [delete] there is no session to delete.
  void _discard(AgentThread thread) {
    final listener = _listeners.remove(thread);
    if (listener != null) thread.session.removeListener(listener);
    _snapshots.remove(thread);
    if (_draftKeys.remove(thread) case final key?) _forgetDraft(key);
    _orchestratorWorkerThreads.remove(thread);
    _isolatedModelChoiceThreads.remove(thread);
    _orchestratorParentByThread.remove(thread);
    _workerDirectWatchReady.remove(thread);
    _seenWorkerUserMessageKeys.remove(thread);
    _pendingAsides.remove(thread);
    _pendingAsides.removeWhere((_, value) => identical(value.parent, thread));
    if (identical(_pendingOrchestratorPanelThread, thread)) {
      _pendingOrchestratorPanelThread = null;
    }
    _threads.remove(thread);
    _leave(thread);
    _closeIdeChats(thread);
    thread.session
      ..stop()
      ..dispose();
    notifyListeners();
  }

  /// The agents with a turn under way since last seen: one that ends
  /// without the usage limit has gone on, nothing to continue then.
  final Set<AgentThread> _turnsRun = {};

  /// Lists [thread] to go on once the usage limit it hit resets; one
  /// gone on since, or switched to another provider (whose limits are its
  /// own), is no longer to be.
  void _noteLimit(AgentThread thread) {
    final session = thread.session;
    final id = thread.id;
    if (id == null) return;
    if (!session.usageLimitApplies) {
      _turnsRun.remove(thread);
      resumes.remove(id);
      return;
    }
    if (session.isStreaming) {
      _turnsRun.add(thread);
      return;
    }
    final ran = _turnsRun.remove(thread);
    if (session.usageLimitResetsAt case final at?) {
      resumes.hit(sessionId: id, resetsAt: at);
    } else if (ran) {
      resumes.remove(id);
    }
  }

  /// Sends the agent [sessionId] its message to continue, the usage limit
  /// it stopped at reset; whether it is no longer to be (sent, gone on, or
  /// gone).
  Future<bool> _resumeAfterReset(String sessionId) async {
    final thread = _threads
        .where((thread) => thread.id == sessionId)
        .firstOrNull;
    if (thread == null || _disposed) return true;
    // Not opened since the app started, say: its conversation read first.
    final session = thread.session;
    if (session.loadingHistory) await _historyRead(session);
    if (_disposed || !_threads.contains(thread)) return true;
    // On another provider now: nothing waited for the reset.
    if (session.isStreaming || !session.usageLimitApplies) return true;
    if (session.loadingHistory || !session.canSend) return false;
    session.send(ComposerMessage(text: l10n().resumeAfterResetPrompt));
    return true;
  }

  /// Completes once [session]'s conversation is read, or a while on.
  Future<void> _historyRead(ChatSession session) {
    final read = Completer<void>();
    void listener() {
      if (!session.loadingHistory && !read.isCompleted) read.complete();
    }

    session.addListener(listener);
    final timeout = Timer(const Duration(seconds: 30), () {
      if (!read.isCompleted) read.complete();
    });
    return read.future.whenComplete(() {
      timeout.cancel();
      session.removeListener(listener);
    });
  }

  /// Titles [thread] after its first message: images alone after their
  /// file; anything else by [titler], if its kernel keeps the title
  /// (Claude Code's: the message goes to Claude).
  void _askTitle(AgentThread thread) {
    final session = thread.session;
    // Not only added at the end: a message goes before the live status.
    for (var i = 0; i < session.itemCount; i++) {
      if (session.itemAt(i) case UserMessageItem(:final text, :final images)) {
        thread._wantsTitle = false;
        // A new session there: its project is listed again.
        _unhide(thread.project.path);
        // Within [_sync], which tells the change.
        _titleAfter(thread, text, images);
        return;
      }
    }
  }

  /// Titles [thread] after [text] and [images], what it was first asked
  /// (see [_askTitle]).
  void _titleAfter(
    AgentThread thread,
    String text,
    List<ImageAttachment> images,
  ) {
    final session = thread.session;
    if (agentImageTitle(text, images, l10n()) case final title?) {
      thread
        .._titledByApp = true
        .._fallbackTitle = null
        .._title = title;
      session.rename(title);
      return;
    }
    if (titler == null || !session.canRename) {
      _applyFallbackTitle(thread);
      return;
    }
    final model = session.selected(KernelChoiceKind.model);
    thread._titling = true;
    unawaited(
      _idOf(thread)
          .then(
            (id) => titler!(
              text,
              model: model,
              location: thread.project.path,
              session: id,
            ),
          )
          .then(
            (title) {
              thread._titling = false;
              if (thread._named || _disposed || !_threads.contains(thread)) {
                thread._fallbackTitle = null;
                return;
              }
              if (title != null) {
                thread
                  .._titledByApp = true
                  .._fallbackTitle = null;
                _retitle(thread, title);
              } else {
                _applyFallbackTitle(thread);
              }
            },
            onError: (_, _) {
              thread._titling = false;
              if (thread._named || _disposed || !_threads.contains(thread)) {
                thread._fallbackTitle = null;
                return;
              }
              _applyFallbackTitle(thread);
            },
          ),
    );
  }

  /// Notes a backend's automatic title (e.g. Antigravity's): held as a
  /// fallback while the auxiliary [titler] is running (or about to), dropped
  /// once the user or the app has already titled [thread], and applied
  /// otherwise.
  void _noteAutomaticTitle(AgentThread thread, String title) {
    final trimmed = title.trim();
    if (trimmed.isEmpty || thread._named || thread._titledByApp) return;
    if (isAppFolder(thread.project.path)) return;
    if (thread._titling ||
        (thread._wantsTitle && titler != null && thread.session.canRename)) {
      thread._fallbackTitle = trimmed;
      return;
    }
    thread._title = trimmed;
  }

  /// Applies any backend automatic title held while [titler] ran, when the
  /// titler gave none.
  void _applyFallbackTitle(AgentThread thread) {
    final fallback = thread._fallbackTitle;
    thread._fallbackTitle = null;
    if (fallback == null || thread._named || thread._titledByApp) return;
    if (isAppFolder(thread.project.path)) return;
    thread._title = fallback;
    _snapshots[thread] = thread._snapshot;
    notifyListeners();
  }

  /// [thread]'s id, once its agent has told it (a new one's, as it
  /// starts), or null a while on: what its title's call is kept under.
  Future<String?> _idOf(AgentThread thread) {
    if (thread.id case final id?) return Future.value(id);
    if (!thread.isOpen) return Future.value();
    final session = thread.session;
    final told = Completer<String?>();
    void listener() {
      if (thread.id case final id? when !told.isCompleted) told.complete(id);
    }

    session.addListener(listener);
    final timeout = Timer(const Duration(seconds: 5), () {
      if (!told.isCompleted) told.complete();
    });
    return told.future.whenComplete(() {
      timeout.cancel();
      session.removeListener(listener);
    });
  }

  void rename(AgentThread thread, String title) =>
      _applyRename(thread, title, manual: true);

  void _applyRename(AgentThread thread, String title, {required bool manual}) {
    final trimmed = title.trim();
    if (trimmed.isEmpty || trimmed == thread._title) return;
    thread
      .._named = true
      .._wantsTitle = false
      .._fallbackTitle = null;
    if (manual) thread._manualRenameVersion++;
    // Kept here too: its CLI takes the name only once running.
    if (thread._id case final id?) {
      _names[id] = trimmed;
      _save();
    }
    _retitle(thread, trimmed);
  }

  /// Whether [summarizeTitle] has what it needs for [thread], without
  /// opening a closed session (its history is read when asked).
  bool canSummarizeTitle(AgentThread thread) {
    if (titler == null) return false;
    if (!thread.isOpen) return thread.id != null;
    final session = thread.session;
    return session.loadingHistory ? thread.id != null : hasAskedText(session);
  }

  /// A new title for [thread] by [titler], from what the user asked in it
  /// (see [askedText]); null without [titler], or when it gives none.
  /// Not given to it: the title is the user's to keep, through [rename].
  Future<String?> summarizeTitle(AgentThread thread) async {
    final titler = this.titler;
    if (titler == null) return null;
    final session = thread.session;
    if (session.loadingHistory) await _historyRead(session);
    if (_disposed || !_threads.contains(thread)) return null;
    final text = askedText(session);
    if (text.isEmpty) return null;
    return titler(
      text,
      model: session.selected(KernelChoiceKind.model),
      location: thread.project.path,
      session: thread.id,
    );
  }

  void _retitle(AgentThread thread, String title) {
    thread._title = title;
    if (thread.isOpen) thread.session.rename(title);
    _snapshots[thread] = thread._snapshot;
    notifyListeners();
  }

  void setPinned(AgentThread thread, bool pinned) {
    _setPinned(thread, pinned);
    notifyListeners();
  }

  void setArchived(AgentThread thread, bool archived) {
    // Its asides and owned hidden workers with it: first, so the one shown
    // gives way to it.
    for (final aside in asidesOf(thread)) {
      _setArchived(aside, archived);
    }
    for (final worker in _hiddenWorkersOf(thread)) {
      _setArchived(worker, archived);
    }
    _setArchived(thread, archived);
    notifyListeners();
  }

  bool _setPinned(AgentThread thread, bool pinned, {bool save = true}) {
    final changed = thread.pinned != pinned;
    thread.pinned = pinned;
    final kept = _keepMarks(thread, save: save);
    return changed || kept;
  }

  bool _setArchived(
    AgentThread thread,
    bool archived, {
    bool leave = true,
    bool save = true,
  }) {
    final changed =
        thread.archived != archived ||
        (archived && (thread.pinned || thread.pending));
    thread.archived = archived;
    if (archived) {
      thread.pinned = false;
      thread._pendingSince = null;
    }
    // Its folder, archived with it, back on the sidebar with it.
    if (!archived && changed) _unhide(thread.project.path);
    final kept = _keepMarks(thread, save: save);
    if (archived && leave) _leave(thread);
    return changed || kept;
  }

  /// Keeps whether [thread] is pinned, archived and pending for the next run,
  /// once its session has an id (see [_sync] for a new agent's).
  bool _keepMarks(AgentThread thread, {bool save = true}) {
    final id = thread._id;
    if (id == null) return false;
    bool mark(Set<String> ids, bool on) => on ? ids.add(id) : ids.remove(id);
    // All of them, not only the first that changed.
    final pinned = mark(_pinned, thread.pinned);
    final archived = mark(_archived, thread.archived);
    bool pendingChanged;
    if (thread.pendingSince case final at?) {
      final previous = _pending[id];
      _pending[id] = at;
      pendingChanged = previous != at;
    } else {
      pendingChanged = _pending.remove(id) != null;
    }
    // Pinned last, it is on top (see [inPinnedOrder]).
    if (pinned && thread.pinned) _setPinnedIds([id, ..._pinned]);
    if (save && (pinned || archived || pendingChanged)) _save();
    return pinned || archived || pendingChanged;
  }

  /// Deletes [thread]: stops its agent, and once it has stopped, deletes
  /// the session its kernel kept (deleting it again does nothing).
  void delete(AgentThread thread) {
    // Its asides and owned hidden workers with it.
    final asides = asidesOf(thread);
    final workers = _hiddenWorkersOf(thread);
    if (!_delete(thread)) return;
    for (final aside in asides) {
      _delete(aside);
    }
    for (final worker in workers) {
      _delete(worker);
    }
    notifyListeners();
  }

  bool _delete(AgentThread thread, {bool leave = true, bool save = true}) {
    if (!_threads.contains(thread)) return false;
    final id =
        thread.record?.id ?? (thread.isOpen ? thread.session.sessionId : null);
    if (id == WelcomeDemo.sessionId && _welcomeDemo != null) {
      _welcomeDemo = null;
      if (save) _save();
    }
    _pendingThreadTags.remove(thread);
    if (id != null) {
      _removed.add(id);
      _forgetDraft(id);
      resumes.remove(id);
      ChatMessageMarks.removeSession(id);
      final kept = [
        _pinned.remove(id),
        _archived.remove(id),
        _pending.remove(id) != null,
      ];
      final named = _names.remove(id) != null;
      final tagged = _threadTagLinks.remove(id) != null;
      if (save && (named || tagged || kept.contains(true))) _save();
    }
    _agentsBack.removeWhere((t) => identical(t, thread));
    _agentsForward.removeWhere((t) => identical(t, thread));
    // The demo's file is the app's, not one the kernel keeps.
    final catalog = id == WelcomeDemo.sessionId ? null : thread.kernel.catalog;
    final listener = _listeners.remove(thread);
    if (listener != null) thread.session.removeListener(listener);
    _snapshots.remove(thread);
    _turnsRun.remove(thread);
    _orchestratorWorkerThreads.remove(thread);
    _isolatedModelChoiceThreads.remove(thread);
    _orchestratorParentByThread.remove(thread);
    _workerDirectWatchReady.remove(thread);
    _seenWorkerUserMessageKeys.remove(thread);
    if (_draftKeys.remove(thread) case final key?) _forgetDraft(key);
    if (identical(_pendingOrchestratorPanelThread, thread)) {
      _pendingOrchestratorPanelThread = null;
    }
    _threads.remove(thread);
    // Its project's last agent gone, the project stays listed: no catalog
    // lists a folder with no sessions (see [_folders]). A remote one is
    // there already: it is listed only for being opened.
    final project = thread.project;
    if (_projects.contains(project) &&
        !_threads.any((t) => t.project == project && t.id != null) &&
        !isHidden(project) &&
        !_folders.contains(project.path)) {
      _folders.add(project.path);
      if (save) _save();
    }
    if (leave) _leave(thread);
    // Left: an aside no more (see [deleteAll] for those yet to leave).
    _pendingAsides.remove(thread);
    _pendingAsides.removeWhere((_, value) => identical(value.parent, thread));
    if (leave && id != null && _asides.remove(id) != null && save) _save();
    _closeIdeChats(thread, save: save);
    var stopped = Future<void>.value();
    if (thread.isOpen) {
      thread.session
        ..stop()
        ..discardChanges()
        ..dispose();
      stopped = thread.session.stopped;
    }
    if ((catalog, id) case (final catalog?, final id?)) {
      final cwd = thread.record?.cwd ?? project.path;
      late final Future<void> pending;
      pending = stopped
          .then(
            (_) => switch (catalog) {
              final DeletesSessionIn scoped => scoped.deleteIn(id, cwd),
              _ => catalog.delete(id),
            },
          )
          .catchError((Object error) {
            debugPrint('Session $id not deleted: $error');
          })
          .whenComplete(() => _pendingDeletes.remove(pending));
      _pendingDeletes.add(pending);
      unawaited(pending);
    }
    return true;
  }

  final Set<Future<void>> _pendingDeletes = {};

  /// Waits for in-flight session deletions to finish (e.g. remote SSH RPCs)
  /// before quitting closes SSH connections.
  Future<void> finishPendingDeletes({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (_pendingDeletes.isEmpty) return;
    try {
      await Future.wait([..._pendingDeletes]).timeout(timeout);
    } on TimeoutException {
      // Do not stall quit if a remote host is unreachable.
    }
  }

  void _leaveMany(Set<AgentThread> gone) {
    gone.forEach(_grid.forget);
    final shown = gone.where(_grid.contains).toList();
    for (final thread in shown) {
      // An aside: the one it was asked beside, in its place.
      if (parentOf(thread) case final parent?
          when !gone.contains(parent) &&
              !parent.archived &&
              !_hasPane(parent)) {
        _grid.replace(thread, parent);
        if (identical(thread, _selected)) _selected = parent;
        continue;
      }
      if (_grid.uncover(thread) == null) _grid.remove(thread);
    }
    if (shown.isEmpty) return;
    if (_grid.isEmpty) {
      final candidates = [
        for (final thread in _threads)
          if (!thread.archived &&
              !_deleting.contains(thread) &&
              !isOrchestratorWorkerThread(thread) &&
              _projects.contains(thread.project) &&
              !isAppFolder(thread.project.path))
            thread,
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      if (candidates.isNotEmpty) {
        _focus(candidates.first);
      } else {
        _focus(_newThread(shown.first.project, inheritOrchestrator: true));
      }
    } else if (_selected == null || gone.contains(_selected)) {
      _focus(_grid.panes.first);
    }
  }

  /// After [gone] is archived or deleted: the agent it covered shows in its
  /// pane again; else its pane closes, the one beside it taking its place;
  /// the last one shows the most recent remaining agent instead, or a new
  /// one.
  void _leave(AgentThread gone) {
    _grid.forget(gone);
    if (!_grid.contains(gone)) return;
    // An aside: the one it was asked beside, in its place.
    if (parentOf(gone) case final parent?
        when !parent.archived && !_hasPane(parent)) {
      _grid.replace(gone, parent);
      if (identical(gone, _selected)) _focus(parent);
      return;
    }
    if (_grid.uncover(gone) case final heir?) {
      if (identical(gone, _selected)) _focus(heir);
      return;
    }
    if (_grid.length > 1) {
      final heir = _grid.remove(gone)!;
      if (identical(gone, _selected)) _focus(heir);
      return;
    }
    final candidates = [
      for (final thread in _threads)
        if (!thread.archived &&
            !identical(thread, gone) &&
            !_deleting.contains(thread) &&
            !isOrchestratorWorkerThread(thread) &&
            _projects.contains(thread.project) &&
            !isAppFolder(thread.project.path))
          thread,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    _grid.clear();
    _selected = null;
    if (candidates.isEmpty) {
      create(project: gone.project);
    } else {
      _focus(candidates.first);
    }
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _pendingOrchestratorPanelThread = null;
    // Not done, then: nothing of them changed (see [_later]).
    for (final timer in _waiting) {
      timer.cancel();
    }
    if (resumes.resume == _resumeAfterReset) resumes.resume = null;
    icons.removeListener(notifyListeners);
    for (final MapEntry(key: path, value: listener) in _unreached.entries) {
      SshHosts.instance[RemoteLocation.hostOf(path)!].removeListener(listener);
    }
    if (_draftTimer?.isActive ?? false) {
      _draftTimer!.cancel();
      _writeDrafts();
    }
    for (final MapEntry(key: thread, value: listener) in _listeners.entries) {
      thread.session
        ..removeListener(listener)
        ..stop()
        ..dispose();
    }
    super.dispose();
  }
}
