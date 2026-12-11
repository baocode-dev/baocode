import type {
  CreateKernelSessionInput,
  KernelCapabilities,
  PluginContext,
} from '@baocode/api';
import {
  AntigravityAcpSession,
  type AntigravityAcpConfig,
} from './acp_session.ts';

export const ANTIGRAVITY_ACP_KERNEL_ID = 'antigravity-acp';

export const ANTIGRAVITY_ACP_CAPABILITIES: KernelCapabilities = {
  supportsImages: true,
  supportsThinking: true,
  supportsTools: true,
  supportsApproval: true,
  supportsQuestions: true,
  supportsHandoff: true,
  supportsCancel: true,
  supportsModelSelection: true,
  supportsModeSelection: true,
  supportsPermissionSelection: true,
  supportsFileEdits: true,
  contextWindow: 1_000_000,
  models: [
    {
      id: 'default',
      label: 'Default',
      description: 'Use Antigravity CLI default model',
    },
    {
      id: 'gemini-2.5-pro',
      label: 'Gemini 2.5 Pro',
      description: 'Deep reasoning and coding',
    },
    {
      id: 'gemini-2.5-flash',
      label: 'Gemini 2.5 Flash',
      description: 'Fast everyday coding',
    },
  ],
  modes: [
    {
      id: 'default',
      label: 'Code',
      description: 'Act and edit workspace directly',
    },
    {
      id: 'plan',
      label: 'Plan',
      description: 'Design a step-by-step plan before editing',
    },
  ],
  permissions: [
    {
      id: 'default',
      label: 'Ask before edits & commands',
      description: 'Prompt for approval on edits and shell commands',
    },
    {
      id: 'acceptEdits',
      label: 'Auto-approve file edits',
      description: 'Allow file edits automatically; prompt on commands',
    },
    {
      id: 'bypassPermissions',
      label: 'Bypass all approvals',
      description: 'Run all tools and commands without confirmation',
      caution: true,
    },
  ],
  commands: [
    {
      name: 'swarm',
      description: 'Coordinate a swarm of parallel agents on a shared board',
    },
    {
      name: 'plan',
      description: 'Create a step-by-step plan before implementing',
    },
    {
      name: 'goal',
      description: 'Run autonomously until the stated goal is verified',
    },
    {
      name: 'compact',
      description: 'Summarize conversation history to free context window',
    },
    {
      name: 'schedule',
      description: 'Run a recurring cron task or one-shot timer',
    },
    {
      name: 'browser',
      description: 'Browse the web or interact with shared browser tabs',
    },
    {
      name: 'grill-me',
      description: 'Align on design decisions through a short interview',
    },
    {
      name: 'teamwork',
      description: 'Run a coordinated team of subagents on a larger task',
    },
    {
      name: 'learn',
      description: 'Save a correction or workflow pattern for future tasks',
    },
    {
      name: 'boost',
      description: 'Deep planning, multiple perspectives, and rigorous checks',
    },
  ],
};

function parseConfig(raw: unknown): AntigravityAcpConfig {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return {};
  }
  const obj = raw as Record<string, unknown>;
  const extraArgs = Array.isArray(obj.extraArgs)
    ? obj.extraArgs.filter((x): x is string => typeof x === 'string')
    : undefined;

  return {
    executable: typeof obj.executable === 'string' ? obj.executable : undefined,
    geminiDir: typeof obj.geminiDir === 'string' ? obj.geminiDir : undefined,
    extraArgs,
    disableTelemetry:
      typeof obj.disableTelemetry === 'boolean'
        ? obj.disableTelemetry
        : undefined,
    cancelGraceMs:
      typeof obj.cancelGraceMs === 'number' ? obj.cancelGraceMs : undefined,
    approvesAll:
      typeof obj.approvesAll === 'boolean' ? obj.approvesAll : undefined,
  };
}

export async function activate(ctx: PluginContext): Promise<void> {
  ctx.kernels.provide(ANTIGRAVITY_ACP_KERNEL_ID, {
    label: 'Antigravity',
    icon: 'sparkle',
    description:
      'Google Antigravity coding agent over ACP JSON-RPC 2.0 stdio (local & SSH remote).',
    capabilities: ANTIGRAVITY_ACP_CAPABILITIES,

    async createSession(input: CreateKernelSessionInput) {
      const pluginConfig = parseConfig(await ctx.config.get());
      const sessionConfig: AntigravityAcpConfig = {
        ...pluginConfig,
        ...(typeof input.settings.executable === 'string'
          ? { executable: input.settings.executable }
          : {}),
        ...(typeof input.settings.geminiDir === 'string'
          ? { geminiDir: input.settings.geminiDir }
          : {}),
        ...(typeof input.settings.approvesAll === 'boolean'
          ? { approvesAll: input.settings.approvesAll }
          : {}),
        ...(typeof input.settings.cancelGraceMs === 'number'
          ? { cancelGraceMs: input.settings.cancelGraceMs }
          : {}),
      };
      return new AntigravityAcpSession(input, sessionConfig, ctx.log);
    },
  });
}
