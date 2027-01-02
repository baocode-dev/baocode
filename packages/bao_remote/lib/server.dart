/// The server of a remote project (see bin/baocode_server.dart).
library;

export 'protocol.dart';
export 'src/claude/claude_settings_file.dart';
export 'src/platform/oom_score.dart' show resetInheritedNegativeOomScoreAdj;
export 'src/server/bash_exe.dart' show ServerBashExe, verifyAndUnpackBashGz;
export 'src/server/remote_lsp_registry.dart';
export 'src/server/remote_server.dart';
export 'src/server/server_builds.dart';
export 'src/server/server_claude.dart' show ServerClaude;
export 'src/server/server_cli.dart' show ServerCli, runCodeCommand;
export 'src/server/server_mux.dart';
export 'src/server/server_plugins.dart' show ServerPlugins;
export 'src/server/server_session.dart';
export 'src/server/server_skills.dart' show ServerSkills;
export 'src/server/server_streams.dart'
    show
        FlagStreamCoalescer,
        GitWatchCoalescer,
        ServerStreams,
        StreamCoalescer,
        TreeWatchCoalescer;
export 'src/server/server_tools.dart' show ServerTools;
