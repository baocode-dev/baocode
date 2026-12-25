/// What running Git gave.
class IdeGitOutput {
  const IdeGitOutput(this.exitCode, this.stdout, [this.stderr = ''])
    : truncated = false;

  /// The output of a command stopped at its limit of records: [stdout] its
  /// first ones, and more were coming.
  const IdeGitOutput.truncated(this.stdout, [this.stderr = ''])
    : exitCode = 0,
      truncated = true;

  final int exitCode;
  final String stdout;
  final String stderr;

  /// Whether the command was stopped at its limit, with more to come.
  final bool truncated;
}

/// Git could not run, or failed.
class IdeGitException implements Exception {
  const IdeGitException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Git is not there to run: not installed, timed out, or the folder it was
/// to run in is gone. [message] says which, for the user; the type is what
/// the Source Control's welcome screen decides on (Git is not there, not
/// "no repository"), and [notInstalled] which welcome it shows.
class IdeGitUnavailableException extends IdeGitException {
  const IdeGitUnavailableException(super.message, {this.notInstalled = false});

  /// Whether installing Git is what would fix it, as opposed to a timeout
  /// or a folder that is gone.
  final bool notInstalled;
}

/// Git found a repository it refuses to read: its `.git` belongs to
/// another user (CVE-2022-24765, Git 2.30.3+). [root] is the repository's
/// top level.
class IdeGitDubiousOwnershipException extends IdeGitException {
  const IdeGitDubiousOwnershipException(this.root)
    : super(
        "Git refuses to read the repository at '$root': its .git is owned "
        'by another user.',
      );

  final String root;
}
