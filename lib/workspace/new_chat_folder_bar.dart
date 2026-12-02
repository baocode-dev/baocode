// Over a new chat's input: where it is to work. A menu of the projects
// (none, the Desktop, first; Add Folder to the project picked after this
// machine's; multi-folder workspaces under their own
// heading, with Create Workspace…; SSH hosts under theirs, each with a
// folder there to pick and its projects at its side, and Open Remote
// Project…) and a button to pick a folder in the system's file manager.

import 'package:flutter/material.dart';

import '../chat/composer/composer_picker.dart';
import '../chat/widgets/hover_builder.dart';
import '../icons/project_icon_view.dart';
import '../kernel/kernel_types.dart';
import '../l10n/l10n.dart';
import '../remote/remote_location.dart';
import '../platform/desktop_dir.dart'
    if (dart.library.io) '../platform/desktop_dir_io.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import 'window_controls.dart';
import 'workspace.dart';
import 'workspace_dialog.dart';

class NewChatFolderBar extends StatelessWidget {
  const NewChatFolderBar({
    super.key,
    required this.workspace,
    required this.thread,
    this.openRemote,
  });

  final Workspace workspace;

  /// The new agent, nothing sent to it yet.
  final AgentThread thread;

  /// Open Remote Project…: walks the user to a folder on an SSH host (on
  /// [host], given one, from its [directory]), then gives its location to
  /// the function given. None, none offered.
  final void Function(
    ValueChanged<String> onOpen, {
    String? host,
    String? directory,
  })?
  openRemote;

  /// The menu's row for Open Remote Project….
  static const _openRemoteId = 'baocode.remote.openFolder';

  /// The menu's row for Create Workspace….
  static const _createWorkspaceId = 'baocode.workspace.create';

  /// The menu's row that adds a folder to the project picked.
  static const _addFolderId = 'baocode.project.addFolder';

  /// Before an SSH host, the menu's row for it, which lists its projects
  /// at its side.
  static const _hostId = 'baocode.remote.host:';

  /// Before an SSH host, the row first at its side: a folder there to pick.
  static const _pickOnId = 'baocode.remote.pickOn:';

  /// The projects the menu lists of this machine, and of SSH hosts, the
  /// most recent first: the rest are reached by picking their folder.
  static const _listed = 8;

  /// The folder of a chat in no project; replaceable under test.
  @visibleForTesting
  static String? Function() desktop = () => desktopDirectory;

  /// Picks a folder; replaceable under test.
  @visibleForTesting
  static Future<String?> Function() pickDirectory =
      WindowControls.pickDirectory;

  void _moveTo(String path) => workspace.moveNew(thread, path);

  /// The button's: a folder of the host the agent is to work on, from the
  /// one holding where it is now; else this machine's.
  Future<void> _pick() async {
    final location = thread.project.path;
    if ((openRemote, thread.project.host) case (final open?, final host?)) {
      open(
        _moveTo,
        host: host,
        directory: RemoteLocation.pathsOf(location)
            .dirname(RemoteLocation.pathOf(location)),
      );
      return;
    }
    final path = await pickDirectory();
    if (path != null) workspace.moveNew(thread, path);
  }

  /// Adds a folder picked in the file manager to the project the agent is
  /// to work in: it works in that folder too.
  Future<void> _addFolder() async {
    final folder = await pickDirectory();
    if (folder != null) workspace.addFolder(thread.project.path, folder);
  }

  /// Asks for a new workspace (the folder the agent was to work in, in it
  /// to begin with), and has the agent work there.
  Future<void> _createWorkspace(BuildContext context, String? desktop) async {
    final current = thread.project;
    final made = await showWorkspaceDialog(
      context,
      workspace: workspace,
      folders: [
        if (current.host == null &&
            current.path != desktop &&
            workspace.workspaceOf(current) == null)
          current.path,
      ],
    );
    if (made != null) _moveTo(made.path);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final desktop = NewChatFolderBar.desktop();
    final current = thread.project;
    final noFolder = desktop == null
        ? null
        : KernelOption(
            desktop,
            l10n.newChatNoFolder,
            Codicons.deviceDesktop,
            l10n.newChatNoFolderDetail,
          );
    final remoteGroup = KernelOptionGroup('remote', l10n.newChatRemoteGroup);
    final workspaceGroup = KernelOptionGroup(
      'workspaces',
      l10n.newChatWorkspaceGroup,
    );
    // Takes the room of a glyph of [size]; a picture spills over it a
    // little, as large as the glyph looks.
    Widget Function(double size, Color color)? iconOf(Project project) =>
        switch (workspace.iconOf(project)) {
          null => null,
          final icon => (size, color) => SizedBox.square(
            dimension: size,
            child: OverflowBox(
              maxWidth: size + 3,
              maxHeight: size + 3,
              child: ProjectIconView(
                icon: icon,
                library: workspace.icons,
                size: size + 3,
                color: color,
              ),
            ),
          ),
        };
    // A host's projects are at its side, under its name: each of them
    // with its folder there only.
    KernelOption option(Project project) => KernelOption(
      project.path,
      project.name,
      workspace.workspaceOf(project) != null
          ? Codicons.folderLibrary
          : project.host == null
          ? Codicons.folder
          : Codicons.remote,
      switch ((project.host, workspace.multiRootAt(project.path))) {
        (_, final multi?) when multi.inProject =>
          l10n.newChatProjectAddedFolders(project.path, multi.added.length),
        (_, final multi?) => l10n.newChatWorkspaceDetail(
          multi.folders.length,
          multi.folders.map(RemoteLocation.nameOf).join(', '),
        ),
        (_?, _) => project.root,
        (null, _) => project.path,
      },
      group: workspace.workspaceOf(project) != null
          ? workspaceGroup
          : project.host == null
          ? null
          : remoteGroup,
      iconBuilder: iconOf(project),
    );
    final projects = [
      for (final project in workspace.sidebarProjects)
        if (project.path != desktop) project,
    ];
    bool isWorkspace(Project project) => workspace.workspaceOf(project) != null;
    final local = [
      ...projects
          .where((project) => project.host == null && !isWorkspace(project))
          .take(_listed),
    ];
    final workspaces = [...projects.where(isWorkspace).take(_listed)];
    // Each host's, the host of the most recent first.
    final remote = <String, List<Project>>{};
    for (final project in projects) {
      if (project.host case final host? when !isWorkspace(project)) {
        final listed = remote.putIfAbsent(host, () => []);
        if (listed.length < _listed) listed.add(project);
      }
    }
    if (current.path != desktop &&
        !workspace.isHidden(current) &&
        !local.contains(current) &&
        !workspaces.contains(current) &&
        !(remote[current.host]?.contains(current) ?? false)) {
      switch ((isWorkspace(current), current.host)) {
        case (true, _):
          workspaces.add(current);
        case (false, final host?):
          remote.putIfAbsent(host, () => []).add(current);
        case (false, null):
          local.add(current);
      }
    }
    // The menu's row for each host, by id: at its side a folder there to
    // pick, then its projects.
    final onHosts = {
      for (final MapEntry(key: host, value: projects) in remote.entries)
        '${NewChatFolderBar._hostId}$host': [
          if (openRemote != null)
            KernelOption(
              '${NewChatFolderBar._pickOnId}$host',
              l10n.newChatPickRemoteFolder,
              Codicons.folderOpened,
              l10n.newChatPickRemoteFolderDetail,
            ),
          for (final project in projects) option(project),
        ],
    };
    final canCreate = workspace.workspaceDirectories.root != null;
    final canAdd =
        WindowControls.canPickDirectory &&
        current.host == null &&
        current.path != desktop &&
        !isWorkspace(current);
    final options = [
      ?noFolder,
      for (final project in local) option(project),
      if (canAdd)
        KernelOption(
          NewChatFolderBar._addFolderId,
          l10n.newChatAddFolderTo(current.name),
          Codicons.add,
          l10n.newChatAddFolderToDetail,
        ),
      for (final project in workspaces) option(project),
      if (canCreate)
        KernelOption(
          NewChatFolderBar._createWorkspaceId,
          l10n.newChatCreateWorkspace,
          Codicons.add,
          l10n.newChatCreateWorkspaceDetail,
          group: workspaceGroup,
        ),
      for (final MapEntry(key: host, value: projects) in remote.entries)
        KernelOption(
          '${NewChatFolderBar._hostId}$host',
          workspace.hostLabel(host),
          Codicons.remote,
          l10n.newChatHostProjects(projects.length),
          group: remoteGroup,
          iconBuilder: iconOf(workspace.hostIconProject(host)),
        ),
      if (openRemote != null)
        KernelOption(
          NewChatFolderBar._openRemoteId,
          l10n.cmdOpenRemoteFolder,
          Codicons.plug,
          l10n.newChatOpenRemoteDetail,
          group: remoteGroup,
        ),
    ];
    final selected = current.path == desktop ? noFolder! : option(current);
    // A project with folders added to it: how many after its name.
    final added = workspace.multiRootAt(current.path);
    final fileManager = l10n.fileManager;
    return Row(
      children: [
        Flexible(
          child: ComposerPicker(
            options: options,
            selected: selected,
            label: added != null && added.inProject
                ? '${current.name} +${added.added.length}'
                : null,
            title: l10n.newChatWorkingFolder,
            menuWidth: 290,
            submenuOf: (option) => onHosts[option.id] ?? const [],
            onSelected: (option) => switch (option.id) {
              NewChatFolderBar._openRemoteId => openRemote?.call(_moveTo),
              final id when id.startsWith(NewChatFolderBar._pickOnId) =>
                openRemote?.call(
                  _moveTo,
                  host: id.substring(NewChatFolderBar._pickOnId.length),
                ),
              NewChatFolderBar._createWorkspaceId => _createWorkspace(
                context,
                desktop,
              ),
              NewChatFolderBar._addFolderId => _addFolder(),
              final path => _moveTo(path),
            },
          ),
        ),
        if (WindowControls.canPickDirectory) ...[
          const SizedBox(width: 2),
          _Button(
            icon: Codicons.folderOpened,
            // On a host, its folders: not this machine's file manager.
            label: l10n.newChatOpenFrom(switch (current.host) {
              final host? when openRemote != null => workspace.hostLabel(host),
              _ => fileManager,
            }),
            onTap: _pick,
          ),
        ],
      ],
    );
  }
}

/// A toolbar item, as the pickers beside it are.
class _Button extends StatelessWidget {
  const _Button({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final style = ThemeSurfaceStyle.current;
          const radius = BorderRadius.all(Radius.circular(11));
          final fg = style != null && hovered
              ? AppColors.textPrimary
              : AppColors.textMuted;
          final pill = AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            height: 22,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: style != null
                  ? null
                  : hovered
                  ? themeColors['toolbar.hoverBackground']
                  : Colors.transparent,
              gradient: style != null && hovered
                  ? LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [style.rowHoverTop, style.rowHoverBottom],
                    )
                  : null,
              borderRadius: radius,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 13, color: fg),
                const SizedBox(width: 4),
                Text(label, style: TextStyle(color: fg, fontSize: 12)),
              ],
            ),
          );
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: style != null
                ? OpticalHoverRim(
                    scale: SpecularScale.compact,
                    borderRadius: radius,
                    showInnerTopHighlight: hovered,
                    child: pill,
                  )
                : pill,
          );
        },
      ),
    );
  }
}
