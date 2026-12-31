import '../l10n/l10n.dart';
import '../workspace/workspace.dart';

/// The note once [threads] are deleted, saying how many sub-conversations go
/// with them: first, the note being cut to one line. Asked for before they
/// are deleted.
String deletedNote(
  AppLocalizations l10n,
  Workspace workspace,
  List<AgentThread> threads,
) {
  final message = threads.length == 1
      ? l10n.sidebarAgentDeleted(threads.single.localizedTitle(l10n))
      : l10n.sidebarAgentsDeleted(threads.length);
  final along = workspace.deletedAlong(threads);
  return along == 0 ? message : l10n.sidebarDeletedWithSubs(along, message);
}
