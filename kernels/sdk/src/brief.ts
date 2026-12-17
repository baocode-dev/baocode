import type { ForeignBrief } from "./types.ts";

const DIR_BOUNDARY = /[\s`'",;:)\]}]/;

function mentionsDirectory(text: string, dir: string): boolean {
  if (!text || !dir) return false;
  const trimmed = dir.replace(/[\\/]+$/, "") || dir;
  let idx = text.indexOf(trimmed);
  while (idx !== -1) {
    const prev = idx > 0 ? text[idx - 1] : undefined;
    const prevOk = prev === undefined || /[\s`'"({[:=]/.test(prev);
    const baseEnd = idx + trimmed.length;
    let end = baseEnd;
    while (end < text.length && (text[end] === "/" || text[end] === "\\")) {
      end++;
    }
    const consumedSlash = end > baseEnd;
    const next = text[end];
    let nextOk = next === undefined || DIR_BOUNDARY.test(next);
    if (!nextOk && !consumedSlash && next === ".") {
      const afterDot = text[end + 1];
      nextOk = afterDot === undefined || DIR_BOUNDARY.test(afterDot);
    }
    if (prevOk && nextOk) return true;
    idx = text.indexOf(trimmed, idx + 1);
  }
  return false;
}

/**
 * Formats a host-supplied {@link ForeignBrief} into plain markdown text
 * without any `<system-reminder>` wrapper, suitable for plugins with a native
 * system/developer prompt field.
 *
 * When `brief.ownPrompt === true`, emits only `systemPrompt` / `instructions`
 * (deduplicated) and omits `appendedSystemPrompt`, `text`, `files`,
 * `autoMemoryDir`, `skills`, and `skillsDirectory`.
 *
 * Returns `null` when the brief carries no actionable content.
 */
export function formatForeignBriefBody(brief: ForeignBrief): string | null {
  if (!brief || typeof brief !== "object") return null;

  const sections: string[] = [];
  const systemPrompt =
    typeof brief.systemPrompt === "string" ? brief.systemPrompt.trim() : "";
  const instructions =
    typeof brief.instructions === "string" ? brief.instructions.trim() : "";

  if (brief.ownPrompt === true) {
    if (systemPrompt.length > 0) sections.push(systemPrompt);
    if (instructions.length > 0 && !systemPrompt.includes(instructions)) {
      sections.push(instructions);
    }
    return sections.length === 0 ? null : sections.join("\n\n");
  }

  const appended =
    typeof brief.appendedSystemPrompt === "string"
      ? brief.appendedSystemPrompt.trim()
      : "";

  if (systemPrompt.length > 0) sections.push(systemPrompt);
  if (appended.length > 0 && !systemPrompt.includes(appended)) {
    sections.push(appended);
  }
  if (
    instructions.length > 0 &&
    !systemPrompt.includes(instructions) &&
    !appended.includes(instructions)
  ) {
    sections.push(instructions);
  }

  const headerText = sections.join("\n\n");
  const preformatted =
    typeof brief.text === "string" ? brief.text.trim() : "";
  if (
    preformatted.length > 0 &&
    (headerText.length === 0 || !headerText.includes(preformatted))
  ) {
    sections.push(preformatted);
  }
  const seenText = sections.join("\n\n");

  const fileBlocks: string[] = [];
  const seenFileBodies = new Set<string>();
  if (Array.isArray(brief.files)) {
    for (const file of brief.files) {
      if (!file || typeof file !== "object") continue;
      const body = typeof file.text === "string" ? file.text.trim() : "";
      if (!body) continue;
      if (seenText.length > 0 && seenText.includes(body)) continue;
      if (seenFileBodies.has(body)) continue;
      seenFileBodies.add(body);
      if (body.startsWith("## ")) {
        fileBlocks.push(body);
      } else {
        const heading = file.type
          ? `## ${file.path} (${file.type})`
          : `## ${file.path}`;
        fileBlocks.push(`${heading}\n\n${body}`);
      }
    }
  }
  if (fileBlocks.length > 0) {
    sections.push(
      [
        "# The user's instructions",
        "The user's and the project's instructions follow (CLAUDE.md files, rules, and memory). Follow them as written.",
        ...fileBlocks,
      ].join("\n\n"),
    );
  }

  const autoMemoryDir =
    typeof brief.autoMemoryDir === "string" ? brief.autoMemoryDir.trim() : "";
  if (autoMemoryDir.length > 0 && !mentionsDirectory(seenText, autoMemoryDir)) {
    const dirWithSep =
      autoMemoryDir.endsWith("/") || autoMemoryDir.endsWith("\\")
        ? autoMemoryDir
        : `${autoMemoryDir}/`;
    sections.push(
      [
        "# Memory",
        `Auto-memory directory: \`${dirWithSep}\``,
        "Store durable project and user learnings in Markdown files inside this directory and consult it for existing notes when relevant.",
      ].join("\n"),
    );
  }

  const skillLines: string[] = [];
  const seenSkillLines = new Set<string>();
  const seenSkillPaths = new Set<string>();
  const seenSkillNames = new Set<string>();
  if (Array.isArray(brief.skills)) {
    for (const skill of brief.skills) {
      if (!skill || typeof skill !== "object") continue;
      const rawText = typeof skill.text === "string" ? skill.text.trim() : "";
      const path = typeof skill.path === "string" ? skill.path.trim() : "";
      const name = typeof skill.name === "string" ? skill.name.trim() : "";
      let line = "";
      if (rawText.length > 0) {
        if (seenText.length > 0 && seenText.includes(rawText)) continue;
        line = rawText.startsWith("- ") ? rawText : `- ${rawText}`;
        if (path && !line.includes(path)) {
          line = `${line} (${path})`;
        }
      } else if (name.length > 0) {
        const desc =
          typeof skill.description === "string"
            ? skill.description.trim()
            : "";
        line = `- ${name}${desc ? `: ${desc}` : ""}${path ? ` (${path})` : ""}`;
      }
      if (!line) continue;
      if (seenText.length > 0 && seenText.includes(line)) continue;
      if (seenSkillLines.has(line)) continue;
      if (path && (seenSkillPaths.has(path) || seenText.includes(path))) {
        continue;
      }
      if (name && seenSkillNames.has(name)) continue;
      seenSkillLines.add(line);
      if (path) seenSkillPaths.add(path);
      if (name) seenSkillNames.add(name);
      skillLines.push(line);
    }
  }

  const skillsDir =
    typeof brief.skillsDirectory === "string"
      ? brief.skillsDirectory.trim()
      : "";
  const hasSkillsDir =
    skillsDir.length > 0 && !mentionsDirectory(seenText, skillsDir);
  if (skillLines.length > 0) {
    sections.push(
      [
        "# Skills",
        "Skills are instructions for kinds of tasks. When one fits the user's request, read its file first and follow it.",
        ...(hasSkillsDir ? [`Skills directory: ${skillsDir}`] : []),
        ...skillLines,
      ].join("\n"),
    );
  } else if (hasSkillsDir) {
    if (/^# Skills\b/m.test(seenText)) {
      sections.push(`Skills directory: ${skillsDir}`);
    } else {
      sections.push(`# Skills\nSkills directory: ${skillsDir}`);
    }
  }

  if (sections.length === 0) return null;
  return sections.join("\n\n");
}

/**
 * Formats a host-supplied {@link ForeignBrief} into a `<system-reminder>`
 * block suitable for injecting into the first prompt of a new session.
 * Returns `null` when the brief carries no actionable content.
 */
export function formatForeignBriefReminder(brief: ForeignBrief): string | null {
  const body = formatForeignBriefBody(brief);
  if (!body) return null;
  return `<system-reminder>\n${body}\n\nDo not mention this note to the user.\n</system-reminder>`;
}
