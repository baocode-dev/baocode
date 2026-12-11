/**
 * Wire protocol definitions for OpenAI Codex (`codex app-server`) JSON-RPC 2.0
 * over stdio (NDJSON, one JSON object per line).
 */

export type JsonRpcId = number | string;

export interface JsonRpcErrorObject {
  code: number;
  message: string;
  data?: unknown;
}

export interface JsonRpcMessage {
  jsonrpc?: '2.0';
  id?: JsonRpcId;
  method?: string;
  params?: Record<string, unknown>;
  result?: unknown;
  error?: JsonRpcErrorObject;
}

export type CodexApprovalPolicy =
  | 'on-request'
  | 'untrusted'
  | 'on-failure'
  | 'never';

export type CodexSandboxMode =
  | 'read-only'
  | 'workspace-write'
  | 'danger-full-access';

export interface CodexSandboxPolicy {
  type: 'readOnly' | 'workspaceWrite' | 'dangerFullAccess';
}

export type CodexTurnInputItem =
  | { type: 'text'; text: string }
  | { type: 'image'; url: string }
  | { type: 'localImage'; path: string };

export interface CodexCommandAction {
  type: string;
  path?: string;
  name?: string;
  query?: string;
  command?: string;
}

export interface CodexFileChangeEntry {
  path: string;
  kind?: { type?: string; move_path?: string } | string;
  diff?: string;
}

export interface CodexThreadItem {
  id: string;
  type: string;
  status?: string;
  // reasoning
  summary?: string[];
  content?: string[];
  // agentMessage / plan / reasoning fallback
  text?: string;
  // commandExecution
  command?: string | string[];
  cwd?: string;
  commandActions?: CodexCommandAction[];
  aggregatedOutput?: string;
  exitCode?: number | null;
  durationMs?: number;
  // fileChange
  changes?: CodexFileChangeEntry[];
  // mcpToolCall
  server?: string;
  tool?: string;
  arguments?: unknown;
  result?: unknown;
  error?: { message?: string; code?: unknown } | string | null;
  // webSearch
  query?: string;
  action?: Record<string, unknown>;
}

export interface CodexTokenBreakdown {
  totalTokens?: number;
  inputTokens?: number;
  cachedInputTokens?: number;
  outputTokens?: number;
  reasoningOutputTokens?: number;
}

export interface CodexTokenUsagePayload {
  total?: CodexTokenBreakdown;
  last?: CodexTokenBreakdown;
  modelContextWindow?: number;
}

export interface CodexTurnSummary {
  id: string;
  status?: string;
  error?: {
    message?: string;
    codexErrorInfo?: unknown;
    additionalDetails?: string;
  } | null;
}

export interface CodexPlanStep {
  id?: string;
  step?: string;
  content?: string;
  status?: string;
  priority?: string;
}

export interface CodexPluginConfig {
  executable: string;
  extraArgs: string[];
  useProxy: boolean;
  interruptGraceMs: number;
}

export const DEFAULT_CODEX_CONFIG: CodexPluginConfig = {
  executable: 'codex',
  extraArgs: [],
  useProxy: false,
  interruptGraceMs: 2000,
};

export const DEFAULT_CODEX_MODEL = 'gpt-5.5-codex';
export const DEFAULT_CODEX_CONTEXT_WINDOW = 272000;
