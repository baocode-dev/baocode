/**
 * Unprivileged Claude Code Agent Kernel Plugin (`plugins/claude-code`).
 *
 * Speaks Claude Code CLI's `stream-json` protocol exclusively over the host's
 * location-transparent `host.which` / `host.spawn` / `host.fs` primitives so
 * local and SSH remote sessions run identically without host privileges.
 */

import type {
  CreateKernelSessionInput,
  KernelCapabilities,
  PluginContext,
} from '@baocode/api';
import { ClaudeCodeSession, type ClaudeSessionConfig } from './session.ts';

export const CLAUDE_CODE_KERNEL_ID = 'claude-code';

export const CLAUDE_CODE_CAPABILITIES: KernelCapabilities = {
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
  contextWindow: 200_000,
  models: [
    {
      id: 'default',
      label: 'Default',
      description: 'Claude Code default model',
    },
    {
      id: 'opus',
      label: 'Claude Opus',
      description: 'Most capable for complex work',
    },
    {
      id: 'opus[1m]',
      label: 'Claude Opus (1M)',
      description: 'Most capable with 1M context window',
    },
    {
      id: 'sonnet',
      label: 'Claude Sonnet',
      description: 'Balanced speed and capability',
    },
    {
      id: 'haiku',
      label: 'Claude Haiku',
      description: 'Fastest for lightweight tasks',
    },
  ],
  modes: [
    {
      id: 'agent',
      label: 'Agent',
      description: 'Plan, edit and run code',
    },
    {
      id: 'ask',
      label: 'Ask',
      description: 'Talk it through, suggest changes',
    },
    {
      id: 'plan',
      label: 'Plan',
      description: 'Research and plan, then build',
    },
  ],
  permissions: [
    {
      id: 'default',
      label: 'Ask for approval',
      description: 'Ask before edits and commands',
    },
    {
      id: 'acceptEdits',
      label: 'Accept edits',
      description: 'Edit files freely, ask before commands',
    },
    {
      id: 'auto',
      label: 'Approve for me',
      description: 'Run what is safe, block what looks risky',
    },
    {
      id: 'dontAsk',
      label: "Don't ask",
      description: 'Deny whatever is not pre-approved',
    },
    {
      id: 'bypassPermissions',
      label: 'Full access',
      description: 'No checks: edits and commands run without asking',
      caution: true,
    },
  ],
  commands: [
    {
      name: 'compact',
      description: 'Clear conversation history but keep a summary',
      argumentHint: '<optional instructions>',
    },
    {
      name: 'context',
      description: 'Show current context usage',
    },
    {
      name: 'init',
      description: 'Initialize a new CLAUDE.md file',
    },
    {
      name: 'review',
      description: 'Review uncommitted changes',
    },
    {
      name: 'plan',
      description: 'Draft a plan before editing',
    },
  ],
};

export function createClaudeCodeSession(
  ctx: PluginContext,
  input: CreateKernelSessionInput,
  configOverrides?: Partial<ClaudeSessionConfig>,
): ClaudeCodeSession {
  return new ClaudeCodeSession(ctx, input, configOverrides);
}

export async function activate(ctx: PluginContext): Promise<void> {
  ctx.kernels.provide(CLAUDE_CODE_KERNEL_ID, {
    label: 'Claude Code',
    icon: 'terminal',
    description:
      'Claude Code CLI agent kernel (stream-json over location-transparent host.spawn and host.fs).',
    capabilities: CLAUDE_CODE_CAPABILITIES,
    createSession(input: CreateKernelSessionInput) {
      return createClaudeCodeSession(ctx, input);
    },
  });
}

export { ClaudeCodeSession, type ClaudeSessionConfig } from './session.ts';
export { ControlChannel, ControlError } from './control_channel.ts';
export * from './protocol.ts';
