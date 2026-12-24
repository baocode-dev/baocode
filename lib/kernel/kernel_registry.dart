import 'package:flutter/material.dart';

import 'agent_kernel.dart';
import 'claude_code/claude_code_kernel.dart';
import '../remote/remote_claude.dart';

/// The kernels the user can pick from. Another kernel is an adapter and a
/// line here.
abstract final class KernelRegistry {
  static final KernelDescriptor claudeCode = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: 'Anthropic’s coding agent',
    create: (context) => ClaudeCodeKernel(
      claudeCode,
      context,
      // On the project's host: this machine, or a remote one's.
      start: startClaude,
      readHistory: readClaudeHistory,
      readHistoryPage: readClaudeHistoryPage,
      readHistoryUntil: (session, {required turns, before, required until}) =>
          readClaudeHistoryPage(
            session,
            turns: turns,
            before: before,
            until: until,
          ),
      searchEarlierHistory: searchClaudeEarlierHistory,
      readGoal: readClaudeGoal,
      forkSession: forkClaudeSession,
      usageOffBy: () => claudeUsageOffByAt(context.cwd),
      rejectTooOld: rejectTooOldClaude,
      stallWarnAfter: ClaudeCodeKernel.defaultStallWarnAfter,
      toolStallWarnAfter: ClaudeCodeKernel.defaultToolStallWarnAfter,
      stallAfter: ClaudeCodeKernel.defaultStallAfter,
      toolStallAfter: ClaudeCodeKernel.defaultToolStallAfter,
    ),
    catalog: const ClaudeCatalog(),
  );

  static List<KernelDescriptor> _all = [claudeCode];

  static List<KernelDescriptor> get all => _all;

  /// Replaces the kernels on offer, e.g. with mock ones under test.
  static void use(List<KernelDescriptor> kernels) => _all = kernels;
}
