import 'git_service.dart';

Future<IdeGitOutput> runGit(
  List<String> arguments, {
  required String workingDirectory,
  int? limit,
  String? stdin,
  Map<String, String>? environment,
}) async => throw const IdeGitUnavailableException(
  'Git is unavailable in the browser. Open this project in the desktop app.',
);

Stream<String> watchRepository(String repositoryRoot) => const Stream.empty();

/// Has [to] as [from] is: the same file or link, or gone where it is. A
/// folder at [from] is left out, but nothing else stays in its place.
Future<void> mirrorFile(String from, String to) =>
    throw UnsupportedError('There are no files in the browser.');

/// [data] inflated from zlib's format.
List<int> zlibInflate(List<int> data) =>
    throw UnsupportedError('zlib is unavailable in the browser.');
