/// BaoCode's own coding agent: Claude Code's protocol, written in Dart.
///
/// A session is an [AgentEngine] (in the caller's isolate) or an
/// [AgentIsolate] (in one of its own), made with [EngineOptions]; it takes
/// and sends the messages of `claude -p --input-format stream-json
/// --output-format stream-json`.
library;

export 'src/api/anthropic_client.dart' show AnthropicClient, ApiConfig;
export 'src/api/model_catalog.dart' show ModelCatalog, ModelInfo;
export 'src/api/model_client.dart'
    show ApiError, ModelClient, ModelRequest, RetryInfo, requestHints;
export 'src/api/sse.dart' show SseDecoder;
export 'src/cli/agent_cli.dart' show AgentCommandLine, runAgentCommandLine;
export 'src/config/foreign_brief.dart' show ForeignBrief, foreignAgentBrief;
export 'src/config/paths.dart' show AgentPaths;
export 'src/mcp/host_mcp_hub.dart'
    show
        HostMcpHub,
        HostMcpHubServer,
        HostMcpSessionLease,
        hubMcpProjectToggleHeader,
        hubMcpReconnectHeader;
export 'src/mcp/mcp_bridge.dart' show McpBridge, McpTransportFactory;
export 'src/mcp/mcp_manager.dart'
    show McpManager, McpServer, mcpNormalize, mcpProtocolVersion, mcpToolName;
export 'src/mcp/mcp_pool.dart'
    show
        McpPool,
        McpPoolKey,
        McpPoolScope,
        McpPoolStats,
        McpSessionRegistration;
export 'src/mcp/mcp_schema_cache.dart' show McpCachedSchema, McpSchemaCache;
export 'src/engine/engine.dart'
    show AgentEngine, BuiltInCommand, builtInCommands, engineVersion;
export 'src/engine/isolate.dart' show AgentIsolate;
export 'src/engine/session.dart' show EngineOptions, MissingCredentials;
export 'src/engine/session_store.dart'
    show ParsedSessionTranscript, SessionStore, agentVersion;
export 'src/permissions/permission_engine.dart'
    show BashAutoAllow, checkBashAutoAllow;
export 'src/permissions/shell_command.dart'
    show
        ShellCommand,
        fileSystemPrograms,
        isDangerousWords,
        isReadOnlyCommand,
        isReadOnlyWords;
export 'src/prompts/system_prompt.dart' show defaultCoreSystemPrompt;
export 'src/tools/bash_tool.dart' show BashTool, TaskStopTool;
export 'src/tools/diff.dart' show Hunk, diffLines, patchJson;
export 'src/tools/edit_tools.dart'
    show EditTool, WriteTool, applyTextReplacement, changedSnippet;
export 'src/tools/file_index.dart' show FileIndex;
export 'src/tools/file_state.dart'
    show
        FileRecord,
        FileText,
        ReadFileState,
        decodeText,
        looksBinary,
        numberLines,
        readText,
        snippetAround;
export 'src/tools/image_fit.dart'
    show
        FittedImage,
        ImageFitException,
        fitImage,
        maxImageBytes,
        maxImageSide,
        sniffImageType;
export 'src/tools/pdf_info.dart' show looksLikePdf, pdfPageCount;
export 'src/tools/read_tool.dart' show ReadTool;
export 'src/tools/tool.dart' show ToolOutput;
export 'src/util/cancel.dart' show CancelToken, Cancelled;
export 'src/util/ids.dart' show isSafeId, newUuid, randomId;
export 'src/util/processes.dart'
    show
        PosixEscalationPlan,
        ProcessOutput,
        ProcessTableEntry,
        ProcessTreePlan,
        ProcessTreeSnapshot,
        Shell,
        ShellKind,
        WindowsChildJob,
        WindowsProcessIdentity,
        caseFoldedEnvironment,
        collectProcessTree,
        evaluateWindowsTerminateGuard,
        isProtectedWindowsProcessName,
        killTree,
        parsePosixEtimeSeconds,
        parseProcessTable,
        parseProcessTableWithCommands,
        planPosixEscalation,
        posixIsProcessAlive,
        posixKillPid,
        posixKillProcessGroup,
        posixOwnPgid,
        posixPgidOf,
        posixProcessGroupHasMembers,
        posixSignalNumber,
        reapWindowsSnapshotSurvivors,
        snapshotProcessTreeSync,
        trackManagedChildProcess,
        windowsIsProcessAlive,
        windowsListProcessRelations,
        windowsProcessIdentity,
        windowsTerminatePid;
export 'src/util/windows_paths.dart' show windowsDrivePath;
