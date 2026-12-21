import { dirname } from "node:path";
import { readFileSync } from "node:fs";
import type { ForeignBrief, ForeignBriefCommand, KernelCommand } from "@baocode/kernel-sdk";

export const builtins: KernelCommand[] = [
  { name: "review", description: "Review uncommitted changes" },
  { name: "compact", description: "Summarize the conversation" },
  { name: "init", description: "Write an AGENTS.md for this project" },
  { name: "diff", description: "Ask Codex to summarize the current Git diff" },
  { name: "new", description: "Start a new chat" },
];

export function commandsFor(brief: ForeignBrief | null) {
  const available = new Map<string, ForeignBriefCommand>();
  if (!brief || brief.ownPrompt) return available;
  const reserved = new Set(builtins.map((c) => c.name));
  for (const command of brief.commands ?? brief.skills ?? []) {
    const name = command.name.trim().toLowerCase();
    if (name && command.path && !reserved.has(name) && !available.has(name)) {
      available.set(name, { ...command, name, path: command.path });
    }
  }
  return available;
}

// Expand only a command supplied by the host. Replace placeholders in one
// pass so the user's literal "$1" or "$ARGUMENTS" is not interpreted again.
export function expandCommand(
  text: string,
  commands: Map<string, ForeignBriefCommand>,
  sessionId: string,
  allowLocalRead: boolean,
) {
  const match = /^\/([^\s]+)(?:\s+([\s\S]*))?$/.exec(text.trim());
  if (!match) return text;
  const cmd = commands.get(match[1].toLowerCase());
  if (!cmd) return text;
  const args = match[2] ?? "";
  if (!allowLocalRead) {
    return (
      `Follow the instructions in ${cmd.path} for /${cmd.name}.` +
      (args ? "\n\nARGUMENTS: " + args : "")
    );
  }
  const words = [...args.matchAll(/"([^"]*)"|'([^']*)'|(\S+)/g)].map((m) => m[1] ?? m[2] ?? m[3]);
  const dir = dirname(cmd.path);
  let body: string;
  try {
    body = readFileSync(cmd.path, "utf8")
      .replace(/^\uFEFF/, "")
      .replace(/^---[ \t]*\r?\n(?:[\s\S]*?\r?\n)?---[ \t]*(?:\r?\n|$)/, "");
  } catch {
    body = `Follow the instructions in ${cmd.path} for /${cmd.name}.`;
  }
  let usedArgs = false;
  body = body.replace(
    /\$\{CLAUDE_(PLUGIN_ROOT|SKILL_DIR|SESSION_ID)\}|\$ARGUMENTS(?:\[(\d+)\])?|\$(\d+)/g,
    (raw, field, index, ordinal) => {
      if (field === "PLUGIN_ROOT") return cmd.pluginRoot ?? raw;
      if (field === "SKILL_DIR") return dir;
      if (field === "SESSION_ID") return sessionId;
      usedArgs = true;
      if (index !== undefined) return words[Number(index)] ?? "";
      if (ordinal !== undefined) return words[Number(ordinal) - 1] ?? "";
      return args;
    },
  );
  if (!usedArgs && args) body += "\n\nARGUMENTS: " + args;
  return cmd.isSkill === false ? body : "Base directory for this skill: " + dir + "\n\n" + body;
}
