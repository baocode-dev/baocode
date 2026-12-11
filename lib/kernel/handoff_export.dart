import 'dart:convert';

import '../chat/chat_models.dart';
import '../remote/remote_location.dart';
import '../sessions/bao_session_store.dart';
import 'agent_kernel.dart';
import 'antigravity/handoff.dart';
import 'claude_code/claude_storage.dart';
import 'transcript.dart';

/// Exports standard cross-kernel handoff Markdown prioritizing BaoCode's own
/// platform session ledger ([BaoSessionStore]), then in-memory [transcript],
/// and only falling back to legacy local Claude Code JSONL files when neither
/// platform ledger nor in-memory transcript produced content and
/// [allowLegacyClaudeJsonlFallback] is explicitly enabled.
Future<String?> exportHandoffFromAssetStore({
  String? sessionId,
  BaoSessionStore? sessionStore,
  Transcript? transcript,
  String? cwd,
  SessionRecord? resume,
  int maxChars = BaoSessionStore.defaultHandoffMaxChars,
  bool allowLegacyClaudeJsonlFallback = false,
}) async {
  if (maxChars <= 0) {
    throw ArgumentError.value(maxChars, 'maxChars', 'must be positive');
  }

  final effectiveSessionId = _nonEmpty(sessionId) ?? _nonEmpty(resume?.id);
  if (effectiveSessionId != null) {
    final store = sessionStore ?? BaoSessionStore();
    try {
      final fromStore = await store.exportHandoffMarkdown(
        effectiveSessionId,
        maxChars: maxChars,
      );
      if (fromStore != null && fromStore.trim().isNotEmpty) {
        return fromStore;
      }
    } on Object {
      // Fall through to in-memory transcript / legacy fallback below.
    }
  }

  if (transcript != null) {
    final fromTranscript = exportTranscriptHandoffMarkdown(
      transcript,
      maxChars: maxChars,
    );
    if (fromTranscript != null && fromTranscript.trim().isNotEmpty) {
      return fromTranscript;
    }
  }

  if (allowLegacyClaudeJsonlFallback &&
      (cwd == null || !RemoteLocation.isRemote(cwd))) {
    final chain = await _readLocalClaudeChain(
      cwd: cwd,
      sessionId: effectiveSessionId,
      resume: resume,
    );
    if (chain.isNotEmpty) {
      final markdown = handoffTranscript(chain);
      if (markdown != null && markdown.trim().isNotEmpty) {
        return _capMarkdown(markdown, maxChars);
      }
    }
  }

  return null;
}

/// Builds Markdown handoff context for switching from the current kernel to
/// another kernel.
///
/// Priority order:
/// 1. BaoCode's own platform session ledger ([BaoSessionStore]) when a ledger
///    for [sessionId] (or [resume.id]) exists — zero dependency on `~/.claude`.
/// 2. Legacy compatibility fallback: when no platform ledger exists,
///    [preferClaudeJsonl] is true, and a local Claude Code JSONL session file
///    is readable via [resume] or [sessionId] in [cwd], reuses
///    [handoffTranscript].
/// 3. In-memory [transcript] exported into the same structured Markdown format.
Future<String?> buildKernelHandoffMarkdown({
  required Transcript transcript,
  required String? cwd,
  String? sessionId,
  SessionRecord? resume,
  bool preferClaudeJsonl = false,
  BaoSessionStore? sessionStore,
  int maxChars = BaoSessionStore.defaultHandoffMaxChars,
}) async {
  if (maxChars <= 0) {
    throw ArgumentError.value(maxChars, 'maxChars', 'must be positive');
  }

  final effectiveSessionId = _nonEmpty(sessionId) ?? _nonEmpty(resume?.id);
  if (effectiveSessionId != null) {
    final store = sessionStore ?? BaoSessionStore();
    try {
      final fromStore = await store.exportHandoffMarkdown(
        effectiveSessionId,
        maxChars: maxChars,
      );
      if (fromStore != null && fromStore.trim().isNotEmpty) {
        return fromStore;
      }
    } on Object {
      // Fall through to legacy CC JSONL / in-memory Transcript below.
    }
  }

  if (preferClaudeJsonl && (cwd == null || !RemoteLocation.isRemote(cwd))) {
    final chain = await _readLocalClaudeChain(
      cwd: cwd,
      sessionId: effectiveSessionId,
      resume: resume,
    );
    if (chain.isNotEmpty) {
      final markdown = handoffTranscript(chain);
      if (markdown != null && markdown.trim().isNotEmpty) {
        return _capMarkdown(markdown, maxChars);
      }
    }
  }

  return exportTranscriptHandoffMarkdown(transcript, maxChars: maxChars);
}

Future<List<Map<String, Object?>>> _readLocalClaudeChain({
  required String? cwd,
  String? sessionId,
  SessionRecord? resume,
}) async {
  try {
    if (resume?.path case final path? when path.isNotEmpty) {
      return await ClaudeStorage.read(resume!);
    }
    if (sessionId != null &&
        sessionId.isNotEmpty &&
        cwd != null &&
        cwd.isNotEmpty) {
      final sessions = await const ClaudeStorage().sessionsIn(cwd);
      for (final record in sessions) {
        if (record.id == sessionId &&
            record.path != null &&
            record.path!.isNotEmpty) {
          return await ClaudeStorage.read(record);
        }
      }
    }
  } on Object {
    // Fall back to in-memory Transcript export below.
  }
  return const [];
}

/// Renders the visible conversation history in [transcript] into standard
/// Markdown for cross-kernel handoff (excluding thinking traces and ephemeral
/// runtime notices). Returns null when there are no substantive items.
String? exportTranscriptHandoffMarkdown(
  Transcript transcript, {
  int? maxChars,
}) {
  if (maxChars != null && maxChars <= 0) {
    throw ArgumentError.value(maxChars, 'maxChars', 'must be positive');
  }
  final sections = <String>[];
  var turn = 0;

  for (var i = 0; i < transcript.length; i++) {
    final item = transcript.itemAt(i);
    switch (item) {
      case UserMessageItem(:final text, :final images, :final queued):
        if (queued) continue;
        final cleaned = withoutReminders(text);
        final parts = <String>[
          if (cleaned.isNotEmpty) cleaned,
          for (var j = 0; j < images.length; j++) '[image]',
        ];
        if (parts.isEmpty) continue;
        turn++;
        sections.add('## [$turn] User\n\n${parts.join('\n\n')}');

      case AssistantTextItem(:final text):
        final cleaned = withoutReminders(text);
        if (cleaned.isEmpty) continue;
        turn++;
        sections.add('## [$turn] Assistant\n\n$cleaned');

      case ToolCallItem(
        :final kind,
        :final target,
        :final label,
        :final tool,
        :final callId,
        :final input,
        :final output,
        :final status,
      ):
        final name = tool ?? label ?? kind.name;
        final idLabel = callId != null && callId.isNotEmpty ? ' ($callId)' : '';
        final payload = input.isNotEmpty
            ? _encodeSafeJson(input)
            : _encodeSafeJson({'target': target});
        final block = StringBuffer(
          '### Tool Call: $name$idLabel\n```json\n$payload\n```',
        );
        if (output != null && output.isNotEmpty) {
          final errTag =
              status == ToolStatus.failed || status == ToolStatus.denied
              ? ' [ERROR]'
              : '';
          block
            ..write('\n\n### Tool Result: $name$idLabel$errTag\n')
            ..write(output);
        }
        sections.add(block.toString());

      case TerminalItem(:final command, :final output, :final status):
        final payload = _encodeSafeJson({'command': command});
        final block = StringBuffer(
          '### Tool Call: command\n```json\n$payload\n```',
        );
        if (output.isNotEmpty) {
          final errTag = status == CommandStatus.failed ? ' [ERROR]' : '';
          block
            ..write('\n\n### Tool Result: command$errTag\n')
            ..write(output);
        }
        sections.add(block.toString());

      case CodeDiffItem(:final path, :final added, :final removed, :final lines):
        final diffText = [
          for (final line in lines.take(80))
            '${switch (line.type) {
              DiffLineType.added => '+',
              DiffLineType.removed => '-',
              DiffLineType.context => ' ',
            }}${line.text}',
        ].join('\n');
        final suffix = diffText.isEmpty ? '' : '\n```diff\n$diffText\n```';
        sections.add(
          '### File Edited: $path (+$added -$removed)$suffix',
        );

      case KernelSwitchItem(
        :final fromKernel,
        :final toKernel,
        :final fromName,
        :final toName,
      ):
        sections.add(
          '> Switched kernel from ${fromName ?? fromKernel} to '
          '${toName ?? toKernel}.',
        );

      case ThinkingItem() ||
          AgentItem() ||
          PlanItem() ||
          NoticeItem() ||
          LiveStatusItem():
        continue;
    }
  }

  if (sections.isEmpty) return null;
  final markdown = [
    '# Conversation Handoff Transcript',
    '',
    'Conversation history exported for cross-kernel handoff '
        '(excluding internal metadata and thinking traces).',
    '',
    sections.join('\n\n---\n\n'),
    '',
  ].join('\n');
  return maxChars == null ? markdown : _capMarkdown(markdown, maxChars);
}

/// Wraps [markdown] in a `<system-reminder>` note suitable for injection into
/// [KernelTurn.notes] when handing off back into Claude Code or Antigravity
/// ACP without polluting chat UI bubbles.
String wrapHandoffSystemReminder(String markdown, {String? fromLabel}) {
  final source = fromLabel == null || fromLabel.trim().isEmpty
      ? 'another agent kernel'
      : fromLabel.trim();
  return [
    '<system-reminder>',
    'This conversation began with $source before being handed off to you. '
        'Below is the prior conversation transcript in Markdown so you can '
        'continue seamlessly. Do not mention this system note to the user.',
    '',
    markdown.trim(),
    '</system-reminder>',
  ].join('\n');
}

String _encodeSafeJson(Object? value) {
  try {
    return jsonEncode(value);
  } on Object {
    return '$value';
  }
}

String? _nonEmpty(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String _capMarkdown(String markdown, int maxChars) {
  if (markdown.length <= maxChars) return markdown;
  if (maxChars <= 1) return markdown.substring(markdown.length - maxChars);
  return '…${markdown.substring(markdown.length - (maxChars - 1))}';
}
