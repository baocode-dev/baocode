import 'dart:io';

import 'package:path/path.dart' as p;

import '../engine/session.dart';
import '../tools/tool.dart';
import '../util/windows_paths.dart';
import 'decision.dart';
import 'rules.dart';
import 'shell_command.dart';

/// Decides whether a tool call may run, as Claude Code does: deny rules
/// first, then ask rules, then the tool's own view (paths, commands), then
/// the mode, then allow rules; what is left is asked.
class PermissionEngine {
  PermissionEngine(this.session);

  final AgentSession session;

  List<PermissionRule>? _rules;
  Object? _rulesOf;

  /// Every rule, from every source.
  List<PermissionRule> get rules {
    final sourced = session.settings.rules;
    // Read again only when the settings changed.
    final key = Object.hashAll(
      sourced.map((r) => '${r.source}${r.behavior}${r.rule}'),
    );
    if (_rules != null && _rulesOf == key) return _rules!;
    _rulesOf = key;
    return _rules = [for (final rule in sourced) PermissionRule.parse(rule)];
  }

  PermissionRule? _wholeTool(String toolName, String behavior) => rules
      .where((r) => r.behavior == behavior && r.wholeTool && r.isFor(toolName))
      .firstOrNull;

  Iterable<PermissionRule> _content(String ruleTool, String behavior) =>
      rules.where(
        (r) => r.behavior == behavior && !r.wholeTool && r.tool == ruleTool,
      );

  /// The decision for [input] to [tool], before the mode's say on what
  /// would be asked (see [AgentLoop]).
  Future<PermissionDecision> check(
    Tool tool,
    Map<String, Object?> input,
    ToolContext context,
  ) async {
    final mode = context.run.permissionMode;
    if (_wholeTool(tool.name, 'deny') case final rule?) {
      return PermissionDeny(
        'Permission to use ${tool.name} has been denied by the rule '
        '${rule.text}.',
        reasonType: 'rule',
      );
    }
    final askRule = _wholeTool(tool.name, 'ask');
    final own = await tool.checkPermissions(input, context);
    if (own is PermissionDeny) return own;
    if (askRule != null) {
      return PermissionAsk(
        matchedAskRule: askRule.text,
        reasonType: 'rule',
        suggestions: own is PermissionAsk ? own.suggestions : const [],
      );
    }
    if (own is PermissionAsk &&
        (own.matchedAskRule != null ||
            own.requiresUserInteraction ||
            own.reasonType == 'safetyCheck')) {
      return own;
    }
    if (mode == 'bypassPermissions') {
      return PermissionAllow(updatedInput: _updated(own), reason: 'mode');
    }
    if (own is PermissionAllow) return own;
    if (_wholeTool(tool.name, 'allow') != null) {
      return const PermissionAllow(reason: 'rule');
    }
    if (own is PermissionAsk) return own;
    final suggestions = switch (own) {
      PermissionPassthrough(:final suggestions) when suggestions.isNotEmpty =>
        suggestions,
      _ => [
        addRulesSuggestion([tool.name]),
      ],
    };
    return PermissionAsk(suggestions: suggestions);
  }

  static Map<String, Object?>? _updated(PermissionDecision decision) =>
      decision is PermissionAllow ? decision.updatedInput : null;

  // --- Paths ---------------------------------------------------------------------

  /// [path] made absolute, from [cwd]. On Windows, `/c/x` (as the shell
  /// writes it) is `C:/x`.
  String absolute(String path, String cwd) {
    var expanded = session.paths.expandHome(path);
    if (p.style == p.Style.windows) expanded = windowsDrivePath(expanded);
    return p.normalize(
      p.isAbsolute(expanded) ? expanded : p.join(cwd, expanded),
    );
  }

  /// Whether [path] (absolute) is in one of the folders the agent works in.
  bool inWorkingDirectories(String path) => session.workingDirectories.any(
    (dir) => p.equals(dir, path) || p.isWithin(dir, path),
  );

  PermissionRule? _pathRule(
    Set<String> tools,
    String behavior,
    String path,
    String cwd,
  ) {
    for (final rule in rules) {
      if (rule.behavior != behavior || rule.content == null) continue;
      if (!tools.contains(rule.tool)) continue;
      if (pathRuleMatches(
        rule.content!,
        path: path,
        cwd: session.cwd,
        home: session.paths.home,
        root: rule.root,
      )) {
        return rule;
      }
    }
    return null;
  }

  /// May the file or folder at [path] be read.
  PermissionDecision checkRead(String path, String cwd) {
    final target = absolute(path, cwd);
    if (_pathRule(const {'Read', 'Edit'}, 'deny', target, cwd)
        case final rule?) {
      return PermissionDeny(
        'Permission to read $target has been denied by the rule ${rule.text}.',
        reasonType: 'rule',
      );
    }
    if (_pathRule(const {'Read'}, 'ask', target, cwd) case final rule?) {
      return PermissionAsk(matchedAskRule: rule.text, reasonType: 'rule');
    }
    if (inWorkingDirectories(target) || session.internalReadable(target)) {
      return const PermissionAllow(reason: 'workingDir');
    }
    if (_pathRule(const {'Read', 'Edit'}, 'allow', target, cwd) != null) {
      return const PermissionAllow(reason: 'rule');
    }
    final folder = _folderOf(target);
    return PermissionAsk(
      reasonType: 'workingDir',
      blockedPath: target,
      message: '$target is outside the folders this session works in.',
      suggestions: [
        addDirectoriesSuggestion([folder]),
        addRulesSuggestion([
          folderRule('Read', folder),
        ], destination: 'session'),
      ],
    );
  }

  /// May the file at [path] be changed.
  PermissionDecision checkEdit(String path, String cwd, String mode) {
    final target = absolute(path, cwd);
    if (_pathRule(const {'Edit'}, 'deny', target, cwd) case final rule?) {
      return PermissionDeny(
        'Permission to edit $target has been denied by the rule ${rule.text}.',
        reasonType: 'rule',
      );
    }
    if (_pathRule(const {'Edit'}, 'ask', target, cwd) case final rule?) {
      return PermissionAsk(matchedAskRule: rule.text, reasonType: 'rule');
    }
    if (session.internalWritable(target)) {
      return const PermissionAllow(reason: 'internal');
    }
    final inside = inWorkingDirectories(target);
    if (isProtectedPath(target)) {
      return PermissionAsk(
        reasonType: 'safetyCheck',
        message:
            '$target is a sensitive file (it changes how the agent, the '
            'shell or git behave): editing it needs the user\'s yes.',
        suggestions: [if (inside) setModeSuggestion('acceptEdits')],
      );
    }
    if (_pathRule(const {'Edit'}, 'allow', target, cwd) != null) {
      return const PermissionAllow(reason: 'rule');
    }
    if (inside && (mode == 'acceptEdits' || mode == 'bypassPermissions')) {
      return const PermissionAllow(reason: 'mode');
    }
    if (!inside) {
      final folder = _folderOf(target);
      return PermissionAsk(
        reasonType: 'workingDir',
        blockedPath: target,
        message: '$target is outside the folders this session works in.',
        suggestions: [
          addDirectoriesSuggestion([folder]),
          addRulesSuggestion([
            folderRule('Edit', folder),
          ], destination: 'session'),
        ],
      );
    }
    return PermissionAsk(suggestions: [setModeSuggestion('acceptEdits')]);
  }

  String _folderOf(String target) => _folderFor(target);

  /// Whether [path] is one whose change could change how the agent or the
  /// user's tools behave: settings, hooks, git's own files, shell
  /// profiles. Asked about even when edits are accepted.
  bool isProtectedPath(String path) {
    final parts = p.split(p.normalize(path));
    final name = parts.last;
    const protectedNames = {
      '.bashrc',
      '.bash_profile',
      '.zshrc',
      '.zprofile',
      '.zshenv',
      '.profile',
      '.gitconfig',
      '.gitmodules',
      '.mcp.json',
      '.claude.json',
      '.npmrc',
      '.ripgreprc',
    };
    if (protectedNames.contains(name)) return true;
    for (var i = 0; i < parts.length - 1; i++) {
      final part = parts[i];
      if (part == '.git' ||
          part == '.vscode' ||
          part == '.idea' ||
          part == '.husky') {
        return true;
      }
      if (part == '.claude') {
        // What the agent keeps there as a matter of course (worktrees,
        // plans, its own commands and agents) is not.
        final next = i + 1 < parts.length - 1 ? parts[i + 1] : null;
        if (next == 'worktrees' || next == 'plans') return false;
        return name.startsWith('settings') || next == 'hooks' || next == null;
      }
    }
    return false;
  }

  // --- Commands --------------------------------------------------------------------

  /// May [command] run, from [cwd].
  PermissionDecision checkBash(String command, String cwd, String mode) {
    final parsed = ShellCommand.parse(command);
    final parts = parsed.commands.isEmpty ? [command.trim()] : parsed.commands;
    bool matches(PermissionRule rule, String text) =>
        bashRuleMatches(rule.content!, text);
    // A deny or ask rule matching the whole line, or any part of it.
    for (final behavior in const ['deny', 'ask']) {
      for (final rule in _content('Bash', behavior)) {
        if (matches(rule, command) ||
            parts.any((part) => matches(rule, part))) {
          return behavior == 'deny'
              ? PermissionDeny(
                  'Permission to run this command has been denied by the '
                  'rule ${rule.text}.',
                  reasonType: 'rule',
                )
              : PermissionAsk(matchedAskRule: rule.text, reasonType: 'rule');
        }
      }
    }
    final home = session.paths.home;
    if (parsed.words.any((words) => isDangerousWords(words, home: home))) {
      return const PermissionAsk(
        reasonType: 'safetyCheck',
        classifierApprovable: false,
        message:
            'This command can destroy data that cannot be recovered, or '
            'runs with elevated rights.',
      );
    }
    if (_content('Bash', 'allow').any((rule) => matches(rule, command)) &&
        !parsed.hasSubstitution) {
      return const PermissionAllow(reason: 'rule');
    }
    if (parsed.unbalanced) {
      return PermissionAsk(
        message: 'The command could not be parsed.',
        suggestions: const [],
      );
    }
    final unapproved = <String>[];
    String? outside;
    for (final (i, part) in parts.indexed) {
      final words = i < parsed.words.length
          ? parsed.words[i]
          : const <String>[];
      if (_content('Bash', 'allow').any((rule) => matches(rule, part)) &&
          !parsed.hasSubstitution) {
        continue;
      }
      if (!parsed.hasSubstitution &&
          parsed.redirectsOnlyToNull &&
          isReadOnlyWords(words)) {
        final path = _outsidePath(words, cwd);
        if (path == null) continue;
        outside = path;
      } else if ((mode == 'acceptEdits' || mode == 'bypassPermissions') &&
          !parsed.hasSubstitution &&
          words.isNotEmpty &&
          fileSystemPrograms.contains(words.first) &&
          _outsidePath(words, cwd) == null &&
          parsed.redirects.every((target) => _inside(target, cwd))) {
        continue;
      }
      unapproved.add(part);
    }
    if (unapproved.isEmpty && outside == null) {
      return const PermissionAllow(reason: 'readOnly');
    }
    if (unapproved.isEmpty && outside != null) {
      return PermissionAsk(
        reasonType: 'workingDir',
        blockedPath: outside,
        message: '$outside is outside the folders this session works in.',
        suggestions: [
          addDirectoriesSuggestion([_folderFor(outside)]),
        ],
      );
    }
    final prefixes = <String>{
      for (final part in unapproved) ShellCommand.prefix(part),
    }.where((prefix) => prefix.isNotEmpty).take(5).toList();
    return PermissionAsk(
      suggestions: [
        if (prefixes.isNotEmpty)
          addRulesSuggestion([
            for (final prefix in prefixes)
              // A line too odd to make a prefix of: the line itself.
              parsed.hasSubstitution || prefix.contains('\n')
                  ? 'Bash($command)'
                  : 'Bash($prefix:*)',
          ]),
      ],
    );
  }

  bool _inside(String target, String cwd) {
    if (target == '/dev/null') return true;
    return inWorkingDirectories(absolute(target, cwd));
  }

  String _folderFor(String path) =>
      Directory(path).existsSync() ? path : p.dirname(path);

  /// The first path among [words]' arguments outside the working folders
  /// and not allowed by a rule.
  String? _outsidePath(List<String> words, String cwd) => _findOutsidePath(
    words,
    resolve: (word) => absolute(word, cwd),
    isAllowed: (path) =>
        inWorkingDirectories(path) ||
        session.internalReadable(path) ||
        _pathRule(const {'Read', 'Edit'}, 'allow', path, cwd) != null,
    windows: p.style == p.Style.windows,
  );

  // --- Other tools -----------------------------------------------------------------

  /// The decision the content rules for [ruleTool] make about [value]
  /// (a URL's domain, a subagent's type, a skill's name); passthrough when
  /// none matches.
  PermissionDecision checkContent(
    String ruleTool,
    String value, {
    bool Function(String content, String value)? match,
    List<Map<String, Object?>> suggestions = const [],
  }) {
    final test = match ?? plainRuleMatches;
    for (final behavior in const ['deny', 'ask', 'allow']) {
      for (final rule in _content(ruleTool, behavior)) {
        if (!test(rule.content!, value)) continue;
        return switch (behavior) {
          'deny' => PermissionDeny(
            'Permission to use $ruleTool has been denied by the rule '
            '${rule.text}.',
            reasonType: 'rule',
          ),
          'ask' => PermissionAsk(matchedAskRule: rule.text, reasonType: 'rule'),
          _ => const PermissionAllow(reason: 'rule'),
        };
      }
    }
    return PermissionPassthrough(suggestions: suggestions);
  }
}

/// Outcome of [checkBashAutoAllow], mirroring [PermissionEngine.checkBash]'s
/// built-in safety, read-only, and `acceptEdits` filesystem-program checks
/// without rule tables.
typedef BashAutoAllow = ({
  bool allowed,
  bool dangerous,
  bool unbalanced,
  String? outsidePath,
  String? reason,
});

/// Evaluates whether [command] may auto-run from [cwd] under [mode] without
/// prompting, using the same [ShellCommand], [isDangerousWords],
/// [isReadOnlyWords], [fileSystemPrograms], and outside-path checks as
/// [PermissionEngine.checkBash].
///
/// Pass [windows] = `true` when inspecting commands destined for a Windows
/// host from a POSIX desktop (uses `path.windows`, [windowsDrivePath], and
/// backslash-aware path detection). [workingDirectories] defaults to `[cwd]`.
BashAutoAllow checkBashAutoAllow(
  String command, {
  required String cwd,
  required String home,
  required String mode,
  Iterable<String>? workingDirectories,
  bool? windows,
}) {
  final isWin = windows ?? (p.style == p.Style.windows);
  final ctx = isWin ? p.windows : p.posix;

  String expandHome(String raw) {
    if (home.isEmpty) return raw;
    if (raw == '~') return home;
    if (raw.startsWith('~/') || raw.startsWith(r'~\')) {
      return ctx.join(home, raw.substring(2));
    }
    return raw;
  }

  String normalizeDir(String raw) {
    var expanded = expandHome(raw);
    if (isWin) expanded = windowsDrivePath(expanded);
    return ctx.normalize(expanded);
  }

  final normHome = home.isEmpty ? '' : normalizeDir(home);
  final normCwd = normalizeDir(cwd);
  final rawDirs = workingDirectories?.where((d) => d.isNotEmpty).toList();
  final normDirs = [
    if (rawDirs == null || rawDirs.isEmpty)
      normCwd
    else
      for (final dir in rawDirs) normalizeDir(dir),
  ];

  String resolve(String raw) {
    var expanded = expandHome(raw);
    if (isWin) expanded = windowsDrivePath(expanded);
    return ctx.normalize(
      ctx.isAbsolute(expanded) ? expanded : ctx.join(normCwd, expanded),
    );
  }

  bool isNullDevice(String raw) =>
      raw == '/dev/null' || (isWin && raw.toUpperCase() == 'NUL');

  bool inDirs(String abs) =>
      normDirs.any((dir) => ctx.equals(dir, abs) || ctx.isWithin(dir, abs));

  bool isInsideRedirect(String target) {
    if (target.isEmpty) return false;
    if (isNullDevice(target)) return true;
    if (isWin && _driveRelativeWindows.hasMatch(target)) return false;
    return inDirs(resolve(target));
  }

  final parsed = ShellCommand.parse(command);
  final slashHome = normHome.replaceAll(r'\', '/');
  if (parsed.words.any(
    (words) =>
        isDangerousWords(words, home: home) ||
        (normHome.isNotEmpty &&
            normHome != home &&
            isDangerousWords(words, home: normHome)) ||
        (slashHome.isNotEmpty &&
            slashHome != home &&
            slashHome != normHome &&
            isDangerousWords(words, home: slashHome)),
  )) {
    return (
      allowed: false,
      dangerous: true,
      unbalanced: parsed.unbalanced,
      outsidePath: null,
      reason: 'safetyCheck',
    );
  }
  if (parsed.unbalanced) {
    return (
      allowed: false,
      dangerous: false,
      unbalanced: true,
      outsidePath: null,
      reason: null,
    );
  }
  if (parsed.commands.isEmpty) {
    return (
      allowed: false,
      dangerous: false,
      unbalanced: false,
      outsidePath: null,
      reason: null,
    );
  }

  if (!inDirs(normCwd)) {
    return (
      allowed: false,
      dangerous: false,
      unbalanced: false,
      outsidePath: normCwd,
      reason: 'workingDir',
    );
  }

  final unapproved = <String>[];
  String? outside;
  var usedAcceptEdits = false;
  final allWords = parsed.words;
  for (final (i, part) in parsed.commands.indexed) {
    final words = i < allWords.length ? allWords[i] : const <String>[];
    if (!parsed.hasSubstitution &&
        parsed.redirectsOnlyToNull &&
        isReadOnlyWords(words)) {
      final path = _findOutsidePath(
        words,
        resolve: resolve,
        isAllowed: inDirs,
        windows: isWin,
      );
      if (path != null) outside ??= path;
      continue;
    } else if ((mode == 'acceptEdits' || mode == 'bypassPermissions') &&
        !parsed.hasSubstitution &&
        words.isNotEmpty &&
        fileSystemPrograms.contains(words.first) &&
        _findOutsidePath(
              words,
              resolve: resolve,
              isAllowed: inDirs,
              windows: isWin,
            ) ==
            null &&
        parsed.redirects.every(isInsideRedirect)) {
      usedAcceptEdits = true;
      continue;
    }
    unapproved.add(part);
  }
  if (unapproved.isEmpty && outside == null) {
    return (
      allowed: true,
      dangerous: false,
      unbalanced: false,
      outsidePath: null,
      reason: usedAcceptEdits ? 'acceptEdits' : 'readOnly',
    );
  }
  if (unapproved.isEmpty && outside != null) {
    return (
      allowed: false,
      dangerous: false,
      unbalanced: false,
      outsidePath: outside,
      reason: 'workingDir',
    );
  }
  return (
    allowed: false,
    dangerous: false,
    unbalanced: false,
    outsidePath: null,
    reason: null,
  );
}

final _windowsDrivePrefix = RegExp(r'^[A-Za-z]:');
final _driveRelativeWindows = RegExp(r'^[A-Za-z]:(?![/\\])');

String? _findOutsidePath(
  List<String> words, {
  required String Function(String word) resolve,
  required bool Function(String path) isAllowed,
  required bool windows,
}) {
  for (final word in words.skip(1)) {
    if (word.startsWith('-') || word.contains('://')) continue;
    final looksLikePath =
        word.startsWith('/') ||
        word.startsWith('~') ||
        word.startsWith('..') ||
        word.contains('/../') ||
        word.endsWith('/..') ||
        (windows &&
            (word.startsWith(r'\') ||
                word.contains(r'\..\') ||
                word.endsWith(r'\..') ||
                _windowsDrivePrefix.hasMatch(word)));
    if (!looksLikePath) continue;
    if (word == '/dev/null' || (windows && word.toUpperCase() == 'NUL')) {
      continue;
    }
    if (windows && _driveRelativeWindows.hasMatch(word)) {
      return word;
    }
    final path = resolve(word);
    if (path == '/dev/null') continue;
    if (isAllowed(path)) continue;
    return path;
  }
  return null;
}
