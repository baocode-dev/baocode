import 'dart:io';

import 'package:path/path.dart' as p;

import '../prompts/system_prompt.dart';
import 'extensions.dart';
import 'memory.dart';
import 'paths.dart';
import 'settings.dart';

/// What an agent other than this one, working on a session of [cwd]'s (the
/// Antigravity CLI's), is told of the user's setup, as this agent would
/// have it: the instructions (CLAUDE.md files, rules, and auto memory index)
/// in full, how to keep auto memory when enabled, and the skills by name,
/// what each is for, and its file, for it to read when one fits. Null when
/// there is none of any of them.
///
/// [flagSettings] are the session's own (its `skillOverrides`,
/// `autoMemoryEnabled`, …); the instructions of the [additional] folders are
/// read when [readAdditional].
String? foreignAgentBrief({
  required Map<String, String> environment,
  required String cwd,
  List<String> additional = const [],
  bool readAdditional = false,
  Map<String, Object?> flagSettings = const {},
  bool prepareAutoMemory = true,
}) => ForeignBrief.of(
  environment: environment,
  cwd: cwd,
  additional: additional,
  readAdditional: readAdditional,
  flagSettings: flagSettings,
  prepareAutoMemory: prepareAutoMemory,
).text;

/// [foreignAgentBrief]'s, and what it is made of: each instructions file's
/// part of it and each skill's, for what fills the other agent's context
/// to be told of.
class ForeignBrief {
  const ForeignBrief({
    this.text,
    this.files = const [],
    this.skills = const [],
    this.commands = const [],
    this.commandsKnown = true,
    this.autoMemoryDir,
  });

  /// As [foreignAgentBrief] has it, with its arguments.
  ///
  /// - [extraSkillDirs]: additional `<skill>/SKILL.md` directories (e.g.
  ///   enabled plugin skill folders or staged remote skill folders).
  /// - [includeAgentsMd]: fall back to `AGENTS.md` / `.claude/AGENTS.md` when
  ///   a folder has neither `CLAUDE.md` nor `.claude/CLAUDE.md`.
  /// - [includeSyncedSkills]: include
  ///   `<configDir>/skills/synced/<bucket>/<skill>/SKILL.md`.
  /// - [includeConditionalRules]: emit path-scoped rules (`paths:`/`globs:`
  ///   frontmatter) as concise path + glob pointers instead of dropping them.
  factory ForeignBrief.of({
    required Map<String, String> environment,
    required String cwd,
    List<String> additional = const [],
    bool readAdditional = false,
    Map<String, Object?> flagSettings = const {},
    bool prepareAutoMemory = true,
    List<String> extraSkillDirs = const [],
    bool includeAgentsMd = false,
    bool includeSyncedSkills = false,
    bool includeConditionalRules = false,
  }) {
    final paths = AgentPaths.from(environment);
    final settings = AgentSettings(paths: paths, cwd: cwd, flag: flagSettings);
    final autoMemoryDir = MemoryLoader.autoMemoryDir(
      paths: paths,
      settings: settings,
      environment: environment,
      cwd: cwd,
    );
    final memory = MemoryLoader(paths).load(
      cwd,
      additional: additional,
      readAdditional: readAdditional,
      autoMemory: autoMemoryDir == null
          ? null
          : p.join(autoMemoryDir, 'MEMORY.md'),
      includeAgentsMd: includeAgentsMd,
    );
    String? memoryInstructions;
    if (autoMemoryDir != null) {
      try {
        if (prepareAutoMemory) {
          Directory(autoMemoryDir).createSync(recursive: true);
        }
        memoryInstructions = autoMemorySection('$autoMemoryDir${p.separator}');
      } on FileSystemException {
        // Left out when the memory folder cannot be made.
      }
    }
    final overrides = settings.skillOverrides;
    final loaded = loadPromptCommands(
      paths: paths,
      cwd: cwd,
      plugins: loadPlugins(paths, settings),
      additional: additional,
      extraSkillDirs: extraSkillDirs,
      includeSyncedSkills: includeSyncedSkills,
    );
    final skills = [
      for (final command in loaded)
        if (command.isSkill &&
            command.modelInvocable &&
            command.source != 'bundled' &&
            overrides[command.name] != 'off' &&
            overrides[command.name] != 'user-invocable-only')
          command,
    ];
    final commands = [
      for (final command in loaded)
        if (command.userInvocable &&
            command.source != 'bundled' &&
            overrides[command.name] != 'off')
          (
            name: command.name,
            description: command.description,
            path: command.path,
            argumentHint: command.argumentHint,
            isSkill: command.isSkill,
            pluginRoot: command.plugin?.root,
          ),
    ];
    final files = [
      for (final file in memory)
        if (!file.conditional)
          (
            path: file.path,
            type: file.type.name,
            text: '## ${file.path} (${file.description})\n\n${file.content}',
          )
        else if (includeConditionalRules)
          (
            path: file.path,
            type: file.type.name,
            text:
                '## ${file.path} (${file.description}; conditional rule)\n\n'
                'Applies to: ${file.globs.join(', ')}\n'
                'Read this file when working on matching files and follow its '
                'rules.',
          ),
    ];
    final listed = [
      for (final skill in skills)
        (
          name: skill.name,
          text:
              '- ${skill.name}: ${skill.description}'
              '${skill.whenToUse == null ? '' : ' - ${skill.whenToUse}'}'
              ' (${skill.path})',
        ),
    ];
    final parts = [
      if (files.isNotEmpty)
        [
          "# The user's instructions",
          "The user's and the project's instructions follow (CLAUDE.md files, "
              "rules, and your own memory). Follow them as written: where they "
              'differ from how you would work otherwise, they win.',
          for (final file in files) file.text,
        ].join('\n\n'),
      ?memoryInstructions,
      if (listed.isNotEmpty)
        [
          '# Skills',
          'Skills are instructions for kinds of tasks, each in a SKILL.md '
              'file. Before taking on a task, see whether one fits it: if one '
              'does, read its file first and follow it. A "/<name>" the user '
              'writes is the skill of that name.',
          for (final skill in listed) skill.text,
        ].join('\n'),
    ];
    return ForeignBrief(
      text: parts.isEmpty ? null : parts.join('\n\n'),
      files: files,
      skills: listed,
      commands: commands,
      autoMemoryDir: autoMemoryDir,
    );
  }

  /// The whole of it; null when there is nothing to tell.
  final String? text;

  /// Each instructions file's part: the file, its kind (`MemoryType`'s
  /// name), and its heading and content as told.
  final List<({String path, String type, String text})> files;

  /// Each model-invocable skill's line (advertised in `# Skills`).
  final List<({String name, String text})> skills;

  /// Each user-invocable slash command or skill (including skills with
  /// `disable-model-invocation: true`, `user-invocable-only`, and custom
  /// `.claude/commands/*.md` files), kept separate from [skills] so plugins
  /// expose `/name` completion and expand on explicit invocation without
  /// advertising model-disabled skills in the system prompt.
  final List<
    ({
      String name,
      String description,
      String path,
      String? argumentHint,
      bool isSkill,
      String? pluginRoot,
    })
  >
  commands;

  /// False when decoded from an older remote server that omitted `commands`.
  final bool commandsKnown;

  /// The folder the agent's own memory of this project is kept in; null when
  /// auto memory is turned off.
  final String? autoMemoryDir;
}
