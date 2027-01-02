import 'dart:io';

/// Resets an inherited negative `/proc/self/oom_score_adj` to `0` on Linux.
///
/// Linux allows an unprivileged process to raise its own `oom_score_adj`
/// one-way (`-1000 -> 0`), so the reset propagates to every child process.
/// Returns the inherited negative value when it was reset, or `null` when
/// nothing was written (non-Linux, non-negative value, or read/write error).
int? resetInheritedNegativeOomScoreAdj({
  String path = '/proc/self/oom_score_adj',
  bool? isLinux,
}) {
  if (!(isLinux ?? Platform.isLinux)) return null;
  try {
    final file = File(path);
    final current = int.tryParse(file.readAsStringSync().trim());
    if (current == null || current >= 0) return null;
    file.writeAsStringSync('0');
    return current;
  } on Object {
    return null;
  }
}
