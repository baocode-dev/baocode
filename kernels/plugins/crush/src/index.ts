import {
  defineKernel,
  findExecutable,
  parseCliArgs,
  type HealthCheckResult,
  type KernelCapability,
  type KernelHostContext,
  type KernelOption,
  type KernelSession,
  type KernelTurn,
  type SessionEmitter,
  type SessionRecord,
} from "@baocode/kernel-sdk";

const BINARY = "crush";
const INSTALL_COMMAND = "npm install -g @charmland/crush";
const LOGIN_HINT =
  "Run `crush login` (or `crush`) in a terminal to configure your provider API keys.";
const CMD_TIMEOUT_MS = 4000;
const KILL_GRACE_MS = 1500;
const MAX_STDERR_CHARS = 16 * 1024;
const MAX_ARG_PROMPT_CHARS = 8192;

// Strip ANSI CSI sequences if a Crush build emits styling over a pipe.
const ANSI_CSI_RE = /\x1b\[[0-9;?]*[ -/]*[@-~]/g;

export const CRUSH_CAPABILITIES: readonly KernelCapability[] = [
  "permission",
  "effort",
  "rename",
  "catalog",
];

const PERMISSION_OPTIONS: KernelOption[] = [
  {
    id: "normal",
    label: "Normal",
    description: "Pass --normal (uses Crush non-interactive defaults)",
  },
  {
    id: "yolo",
    label: "Yolo (-y)",
    description: "Skip permission prompts; still blocks dangerous commands",
  },
  {
    id: "sysadmin",
    label: "Sysadmin (--sysadmin)",
    description: "Skip permission prompts and allow dangerous commands",
    caution: true,
  },
];

const EFFORT_OPTIONS: KernelOption[] = [
  { id: "default", label: "Default", description: "Use model default" },
  { id: "low", label: "Low" },
  { id: "medium", label: "Medium" },
  { id: "high", label: "High" },
];

function asString(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function asRecord(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function resolveBinary(ctx: KernelHostContext): string | null {
  const configuredPath = asString(ctx.config.binaryPath);
  return findExecutable(BINARY, { configuredPath, env: ctx.env });
}

function formatPrompt(turn: KernelTurn): string {
  const parts: string[] = [];
  if (turn.notes && turn.notes.length > 0) {
    for (const note of turn.notes) {
      if (note.trim()) parts.push(note.trim());
    }
  }
  parts.push(turn.text);
  return parts.join("\n\n");
}

function globalFlags(ctx: KernelHostContext, cwd?: string): string[] {
  const args: string[] = [];
  if (cwd) args.push("--cwd", cwd);
  const dataDir = asString(ctx.config.dataDir)?.trim();
  if (dataDir) args.push("--data-dir", dataDir);
  return args;
}

function terminateProcess(proc: ReturnType<typeof Bun.spawn>): void {
  try {
    proc.kill("SIGTERM");
  } catch {
    return;
  }
  const timer = setTimeout(() => {
    try {
      proc.kill("SIGKILL");
    } catch {
      // ignore
    }
  }, KILL_GRACE_MS);
  proc.exited.finally(() => clearTimeout(timer));
}

async function runQuick(
  executable: string,
  args: string[],
  env: Record<string, string | undefined>,
  cwd?: string,
  timeoutMs = CMD_TIMEOUT_MS,
): Promise<{ ok: boolean; stdout: string; stderr: string; exitCode: number }> {
  let proc: ReturnType<typeof Bun.spawn> | undefined;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    proc = Bun.spawn([executable, ...args], {
      cwd,
      env,
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
    });
    const timeout = new Promise<"timeout">((resolve) => {
      timer = setTimeout(() => resolve("timeout"), timeoutMs);
    });
    const exit = await Promise.race([proc.exited, timeout]);
    if (exit === "timeout") {
      try {
        proc.kill();
      } catch {
        // ignore
      }
      return {
        ok: false,
        stdout: "",
        stderr: `Timed out running ${BINARY} ${args.join(" ")}`,
        exitCode: -1,
      };
    }
    const stdout = await new Response(proc.stdout as ReadableStream).text();
    const stderr = await new Response(proc.stderr as ReadableStream).text();
    return { ok: exit === 0, stdout, stderr, exitCode: exit };
  } catch (err) {
    return {
      ok: false,
      stdout: "",
      stderr: err instanceof Error ? err.message : String(err),
      exitCode: -1,
    };
  } finally {
    if (timer) clearTimeout(timer);
  }
}

function parseSessionRecord(
  raw: unknown,
  cwd: string,
): SessionRecord | null {
  const rec = asRecord(raw);
  if (!rec) return null;
  const id = asString(rec.uuid)?.trim() || asString(rec.id)?.trim();
  if (!id) return null;
  const title = asString(rec.title)?.trim() || id;
  const modified = asString(rec.modified) ?? asString(rec.created);
  const parsedTime = modified ? Date.parse(modified) : Number.NaN;
  const updatedAt = Number.isFinite(parsedTime) ? parsedTime : Date.now();
  return { id, title, updatedAt, cwd };
}

export default defineKernel({
  capabilities: [...CRUSH_CAPABILITIES],

  async checkHealth(ctx: KernelHostContext): Promise<HealthCheckResult> {
    const executable = resolveBinary(ctx);
    if (!executable) {
      return {
        status: "failed",
        message: `${BINARY} not found`,
        installCommand: INSTALL_COMMAND,
        loginHint: LOGIN_HINT,
      };
    }
    const probe = await runQuick(executable, ["--version"], { ...ctx.env });
    if (!probe.ok) {
      return {
        status: "failed",
        message: `Failed to run ${BINARY}`,
        detail: (probe.stderr || probe.stdout).trim() || undefined,
        installCommand: INSTALL_COMMAND,
        loginHint: LOGIN_HINT,
      };
    }
    const firstLine = probe.stdout
      .replace(ANSI_CSI_RE, "")
      .trim()
      .split(/\r?\n/)[0]
      ?.trim();
    return {
      status: "ready",
      version: firstLine || undefined,
    };
  },

  catalog: {
    async projects() {
      // Crush stores sessions scoped per workspace `--cwd` without a global index.
      return [];
    },

    async sessionsIn(cwd, ctx) {
      const executable = resolveBinary(ctx);
      if (!executable) return [];
      const res = await runQuick(
        executable,
        ["session", "list", "--json", ...globalFlags(ctx, cwd)],
        { ...ctx.env },
        cwd,
      );
      if (!res.ok) return [];
      try {
        const parsed = JSON.parse(res.stdout);
        if (!Array.isArray(parsed)) return [];
        return parsed
          .map((entry) => parseSessionRecord(entry, cwd))
          .filter((rec): rec is SessionRecord => rec !== null);
      } catch {
        return [];
      }
    },

    async delete(id, ctx, cwd) {
      const executable = resolveBinary(ctx);
      if (!executable) {
        throw new Error(`${BINARY} not found`);
      }
      const res = await runQuick(
        executable,
        ["session", "delete", id, "--json", ...globalFlags(ctx, cwd)],
        { ...ctx.env },
        cwd,
      );
      if (!res.ok) {
        throw new Error(
          (res.stderr || res.stdout).trim() || `Failed to delete session ${id}`,
        );
      }
    },
  },

  createSession(ctx): KernelSession {
    let sessionId: string | null = ctx.resume?.id ?? null;
    let hadCompletedTurn = false;
    let selectedPermission =
      ctx.settings.permission?.trim() ||
      asString(ctx.host.config.permissionMode)?.trim() ||
      "normal";
    let selectedEffort =
      ctx.settings.effort?.trim() ||
      asString(ctx.host.config.reasoningEffort)?.trim() ||
      "default";
    let activeProc: ReturnType<typeof Bun.spawn> | null = null;
    let cancelled = false;
    let statePublished = false;

    const publishState = (emit: SessionEmitter) => {
      statePublished = true;
      emit.state({
        sessionId,
        permission: {
          options: PERMISSION_OPTIONS,
          selected: selectedPermission,
        },
        effort: {
          options: EFFORT_OPTIONS,
          selected: selectedEffort,
        },
      });
    };

    const buildRunArgs = (prompt: string): { args: string[]; useStdin: boolean } => {
      const args: string[] = ["run", "--quiet", ...globalFlags(ctx.host, ctx.cwd)];
      const model =
        ctx.settings.model?.trim() || asString(ctx.host.config.model)?.trim();
      if (model) args.push("--model", model);
      const smallModel = asString(ctx.host.config.smallModel)?.trim();
      if (smallModel) args.push("--small-model", smallModel);
      if (selectedEffort && selectedEffort !== "default") {
        args.push("--reasoning-effort", selectedEffort);
      }
      if (sessionId) {
        args.push("--session", sessionId);
      } else if (hadCompletedTurn) {
        args.push("--continue");
      }
      if (selectedPermission === "sysadmin") {
        args.push("--sysadmin");
      } else if (selectedPermission === "yolo") {
        args.push("--yolo");
      } else if (selectedPermission === "normal") {
        args.push("--normal");
      }
      args.push(...parseCliArgs(asString(ctx.host.config.extraArgs)));

      const useStdin =
        prompt.length > MAX_ARG_PROMPT_CHARS || prompt.includes("\0");
      if (!useStdin) {
        args.push("--", prompt);
      }
      return { args, useStdin };
    };

    const captureLatestSessionId = async (
      executable: string,
      emit: SessionEmitter,
    ) => {
      const res = await runQuick(
        executable,
        ["session", "last", "--json", ...globalFlags(ctx.host, ctx.cwd)],
        { ...ctx.host.env },
        ctx.cwd,
      );
      if (!res.ok) return;
      try {
        const rec = asRecord(JSON.parse(res.stdout));
        const id = asString(rec?.uuid)?.trim() || asString(rec?.id)?.trim();
        if (id && id !== sessionId) {
          sessionId = id;
          emit.state({ sessionId });
        }
      } catch {
        // ignore if Crush returned plain text or no session
      }
    };

    return {
      prepare(emit) {
        publishState(emit);
      },

      select(kind, id) {
        if (
          kind === "permission" &&
          PERMISSION_OPTIONS.some((opt) => opt.id === id)
        ) {
          selectedPermission = id;
          ctx.emit.state({
            permission: {
              options: PERMISSION_OPTIONS,
              selected: selectedPermission,
            },
          });
        } else if (
          kind === "effort" &&
          EFFORT_OPTIONS.some((opt) => opt.id === id)
        ) {
          selectedEffort = id;
          ctx.emit.state({
            effort: {
              options: EFFORT_OPTIONS,
              selected: selectedEffort,
            },
          });
        }
      },

      async rename(title) {
        if (!sessionId) return;
        const executable = resolveBinary(ctx.host);
        if (!executable) {
          throw new Error(`${BINARY} not found`);
        }
        const res = await runQuick(
          executable,
          [
            "session",
            "rename",
            sessionId,
            title,
            "--json",
            ...globalFlags(ctx.host, ctx.cwd),
          ],
          { ...ctx.host.env },
          ctx.cwd,
        );
        if (!res.ok) {
          throw new Error(
            (res.stderr || res.stdout).trim() || "Failed to rename Crush session",
          );
        }
        ctx.emit.sessionRenamed(title, false);
      },

      async send(turn, emit) {
        const startedAt = Date.now();
        cancelled = false;
        if (!statePublished) publishState(emit);

        emit.turnStarted(turn.id);
        emit.userMessage(`${turn.id}:user`, turn);

        const executable = resolveBinary(ctx.host);
        if (!executable) {
          emit.health({
            status: "failed",
            message: `${BINARY} not found. Install with: ${INSTALL_COMMAND}`,
          });
          emit.notice(
            `${turn.id}:error`,
            "error",
            `${BINARY} CLI not found. Install it with \`${INSTALL_COMMAND}\` and run \`crush login\`.`,
          );
          emit.turnEnded(turn.id, {
            workedMs: Date.now() - startedAt,
            finishedAt: Date.now(),
          });
          return;
        }

        emit.activity("waiting", startedAt);
        const prompt = formatPrompt(turn);
        const { args, useStdin } = buildRunArgs(prompt);

        let proc: ReturnType<typeof Bun.spawn>;
        try {
          proc = Bun.spawn([executable, ...args], {
            cwd: ctx.cwd,
            env: { ...ctx.host.env },
            stdin: useStdin ? "pipe" : "ignore",
            stdout: "pipe",
            stderr: "pipe",
          });
        } catch (err) {
          const message = err instanceof Error ? err.message : String(err);
          emit.activity(null);
          emit.notice(
            `${turn.id}:error`,
            "error",
            `Failed to start crush: ${message}`,
          );
          emit.turnEnded(turn.id, {
            workedMs: Date.now() - startedAt,
            finishedAt: Date.now(),
          });
          return;
        }

        activeProc = proc;

        if (useStdin) {
          try {
            const stdin = proc.stdin;
            if (stdin && typeof stdin !== "number") {
              stdin.write(prompt);
              await stdin.flush();
              stdin.end();
            }
          } catch {
            // ignore broken pipe; exit code/stderr captured below
          }
        }

        const replyId = `${turn.id}:reply`;
        let startedReply = false;
        let offset = 0;
        let fullText = "";

        const stdoutTask = (async () => {
          const reader = (proc.stdout as ReadableStream<Uint8Array>).getReader();
          const decoder = new TextDecoder("utf-8");
          const pushChunk = (raw: string) => {
            const clean = raw.replace(ANSI_CSI_RE, "");
            if (!clean) return;
            if (!startedReply) {
              startedReply = true;
              emit.assistantStart(replyId);
            }
            emit.textDelta(replyId, offset, clean);
            offset += clean.length;
            fullText += clean;
          };
          try {
            while (true) {
              const { value, done } = await reader.read();
              if (done) break;
              pushChunk(decoder.decode(value, { stream: true }));
            }
            pushChunk(decoder.decode());
          } finally {
            reader.releaseLock();
          }
        })();

        let stderrBuf = "";
        const stderrTask = (async () => {
          const reader = (proc.stderr as ReadableStream<Uint8Array>).getReader();
          const decoder = new TextDecoder("utf-8");
          try {
            while (true) {
              const { value, done } = await reader.read();
              if (done) break;
              stderrBuf += decoder.decode(value, { stream: true });
              if (stderrBuf.length > MAX_STDERR_CHARS) {
                stderrBuf = stderrBuf.slice(-MAX_STDERR_CHARS);
              }
            }
          } finally {
            reader.releaseLock();
          }
        })();

        await Promise.all([stdoutTask, stderrTask]);
        const exitCode = await proc.exited;
        if (activeProc === proc) activeProc = null;

        if (startedReply) {
          emit.assistantDone(replyId, fullText);
        }
        emit.activity(null);

        if (exitCode !== 0 && !cancelled) {
          const detail = stderrBuf.replace(ANSI_CSI_RE, "").trim();
          emit.notice(
            `${turn.id}:error`,
            "error",
            detail
              ? `crush exited with code ${exitCode}: ${detail}`
              : `crush exited with code ${exitCode}.`,
          );
        } else if (!cancelled) {
          hadCompletedTurn = true;
          if (!sessionId) {
            await captureLatestSessionId(executable, emit);
          }
        }

        const finishedAt = Date.now();
        emit.turnEnded(turn.id, {
          interrupted: cancelled || undefined,
          workedMs: finishedAt - startedAt,
          finishedAt,
        });
      },

      cancel() {
        cancelled = true;
        if (activeProc) {
          terminateProcess(activeProc);
        }
      },

      dispose() {
        cancelled = true;
        if (activeProc) {
          terminateProcess(activeProc);
          activeProc = null;
        }
      },
    };
  },
});
