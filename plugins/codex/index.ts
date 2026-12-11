import type {
  KernelCapabilities,
  KernelProviderSpec,
  PluginContext,
} from '@baocode/api';

import { CodexSession, resolveCodexConfig } from './session.ts';
import { DEFAULT_CODEX_CONTEXT_WINDOW } from './types.ts';

export const CODEX_KERNEL_ID = 'codex';

export const CODEX_CAPABILITIES: KernelCapabilities = {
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
  contextWindow: DEFAULT_CODEX_CONTEXT_WINDOW,
  models: [
    {
      id: 'gpt-5.5-codex',
      label: 'GPT-5.5 Codex',
      description: 'Tuned for coding',
    },
    {
      id: 'gpt-5.5',
      label: 'GPT-5.5',
      description: 'General purpose',
    },
    {
      id: 'gpt-5.5-mini',
      label: 'GPT-5.5 mini',
      description: 'Fastest',
    },
  ],
  modes: [
    {
      id: 'agent',
      label: 'Agent',
      description: 'Edit the workspace, ask before commands',
    },
    {
      id: 'ask',
      label: 'Ask',
      description: 'Read-only: answer questions',
    },
  ],
  permissions: [
    {
      id: 'on-request',
      label: 'Ask on request',
      description: 'Ask before running commands or applying changes',
    },
    {
      id: 'untrusted',
      label: 'Ask unless trusted',
      description: 'Ask before running untrusted commands',
    },
    {
      id: 'on-failure',
      label: 'Ask on failure',
      description: 'Ask only when a sandboxed command fails',
    },
    {
      id: 'never',
      label: 'Never ask',
      description: 'Run without approval prompts',
      caution: true,
    },
  ],
  commands: [
    { name: 'review', description: 'Review uncommitted changes' },
    { name: 'compact', description: 'Summarize the conversation' },
    { name: 'init', description: 'Write an AGENTS.md for this project' },
    { name: 'diff', description: 'Show the git diff' },
    { name: 'new', description: 'Start a new chat' },
  ],
};

export function createCodexKernelSpec(ctx: PluginContext): KernelProviderSpec {
  return {
    label: 'Codex',
    icon: 'bolt',
    description: 'OpenAI Codex coding agent (codex app-server)',
    capabilities: CODEX_CAPABILITIES,
    createSession(input) {
      return new CodexSession({
        input,
        getConfig: async () => resolveCodexConfig(await ctx.config.get()),
        log: ctx.log,
        pluginVersion: ctx.version,
      });
    },
  };
}

export async function activate(ctx: PluginContext): Promise<void> {
  ctx.kernels.provide(CODEX_KERNEL_ID, createCodexKernelSpec(ctx));
}

export { CodexSession, resolveCodexConfig } from './session.ts';
export {
  CodexTurnMapper,
  buildHandoffReminder,
  buildTurnInput,
  mapApprovalDecision,
  mapServerRequest,
  resolveTurnPolicies,
} from './mapper.ts';
export { CodexRpcClient } from './rpc.ts';
export type * from './types.ts';
