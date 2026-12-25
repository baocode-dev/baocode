/**
 * Filesystem reader and incremental live watcher for Antigravity native swarms
 * under `<brainDir>/<sessionId>/.system_generated/swarm/` and worker
 * transcripts under `<brainDir>/<conversationId>/.system_generated/logs/transcript.jsonl`.
 *
 * 1:1 port of `packages/bao_remote/lib/src/acp/swarm_watcher.dart` using
 * `node:fs` / `node:fs/promises`, with safe path-containment and symlink checks.
 */

import {
  closeSync,
  openSync,
  readFileSync,
  readSync,
  realpathSync,
  statSync,
  watch,
  type FSWatcher,
} from "node:fs";
import { open, readFile, realpath, stat } from "node:fs/promises";
import { isAbsolute, join, relative, resolve } from "node:path";

import {
  RosterMentionIndex,
  SwarmBoardAccumulator,
  SwarmMemberRole,
  SwarmOverviewData,
  SwarmPlan,
  SwarmSnapshot,
  SwarmWorkerStep,
  WorkerTranscriptAccumulator,
  WorkerUsageEntry,
  buildSwarmSnapshot,
  buildSwarmSnapshotFromParsed,
  parseBoardTime,
  parseWorkerTranscriptSteps,
  summarizeWorkerTranscript,
  type MemberTranscriptSummary,
} from "./swarm_model.ts";

// --- Internal helpers & path safety ------------------------------------------

const utf8Lossy = new TextDecoder("utf-8", { fatal: false });
const utf8Strict = new TextDecoder("utf-8", { fatal: true });
const DRIVE_PREFIX = /^[A-Za-z]:/;

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function asString(value: unknown): string | null {
  return typeof value === "string" ? value : null;
}

function isSafeSegment(segment: string): boolean {
  if (segment.length === 0 || segment === "." || segment === "..") return false;
  if (
    segment.includes("/") ||
    segment.includes("\\") ||
    segment.includes("\0")
  ) {
    return false;
  }
  if (DRIVE_PREFIX.test(segment)) return false;
  return true;
}

function isWithinDir(root: string, candidate: string): boolean {
  const rel = relative(root, candidate);
  return rel === "" || (!rel.startsWith("..") && !isAbsolute(rel));
}

function resolveBrainRootSync(brainDir: string): string | null {
  if (!brainDir || brainDir.includes("\0")) return null;
  try {
    const resolved = realpathSync(resolve(brainDir));
    const st = statSync(resolved);
    return st.isDirectory() ? resolved : null;
  } catch {
    return null;
  }
}

async function resolveBrainRootAsync(brainDir: string): Promise<string | null> {
  if (!brainDir || brainDir.includes("\0")) return null;
  try {
    const resolved = await realpath(resolve(brainDir));
    const st = await stat(resolved);
    return st.isDirectory() ? resolved : null;
  } catch {
    return null;
  }
}

function swarmDirJoin(brainDir: string, swarmId: string): string {
  return join(brainDir, swarmId, ".system_generated", "swarm");
}

function transcriptFileJoin(brainDir: string, convId: string): string {
  return join(brainDir, convId, ".system_generated", "logs", "transcript.jsonl");
}

interface SafeFileStat {
  realPath: string;
  mtimeNs: bigint;
  modified: Date;
  size: number;
}

function safeStatFileSync(
  realRoot: string,
  candidatePath: string,
): SafeFileStat | null {
  try {
    const resolved = realpathSync(candidatePath);
    if (!isWithinDir(realRoot, resolved)) return null;
    const st = statSync(resolved, { bigint: true });
    if (!st.isFile()) return null;
    const size = Number(st.size);
    if (!Number.isSafeInteger(size) || size < 0) return null;
    return {
      realPath: resolved,
      mtimeNs: st.mtimeNs,
      modified: new Date(Number(st.mtimeNs / 1_000_000n)),
      size,
    };
  } catch {
    return null;
  }
}

async function safeStatFileAsync(
  realRoot: string,
  candidatePath: string,
): Promise<SafeFileStat | null> {
  try {
    const resolved = await realpath(candidatePath);
    if (!isWithinDir(realRoot, resolved)) return null;
    const st = await stat(resolved, { bigint: true });
    if (!st.isFile()) return null;
    const size = Number(st.size);
    if (!Number.isSafeInteger(size) || size < 0) return null;
    return {
      realPath: resolved,
      mtimeNs: st.mtimeNs,
      modified: new Date(Number(st.mtimeNs / 1_000_000n)),
      size,
    };
  } catch {
    return null;
  }
}

function safeResolveDirSync(
  realRoot: string,
  candidatePath: string,
): string | null {
  try {
    const resolved = realpathSync(candidatePath);
    if (!isWithinDir(realRoot, resolved)) return null;
    return statSync(resolved).isDirectory() ? resolved : null;
  } catch {
    return null;
  }
}

function lookupDate(
  source: ReadonlyMap<string, Date> | Readonly<Record<string, Date>> | undefined,
  key: string,
): Date | undefined {
  if (!source) return undefined;
  if (source instanceof Map) return source.get(key);
  const record = source as Readonly<Record<string, Date>>;
  return Object.prototype.hasOwnProperty.call(record, key)
    ? record[key]
    : undefined;
}

function sameStringSet(a: ReadonlySet<string>, b: ReadonlySet<string>): boolean {
  if (a.size !== b.size) return false;
  for (const item of a) {
    if (!b.has(item)) return false;
  }
  return true;
}

// --- One-shot readers --------------------------------------------------------

export interface ReadSwarmSnapshotOptions {
  activeSince?: Date | null;
  stoppedUntil?: ReadonlyMap<string, Date> | Readonly<Record<string, Date>>;
}

/**
 * Reads the current `SwarmSnapshot` for `sessionId` under `brainDir`, or `null`
 * when no swarm exists for that conversation yet.
 *
 * When `options.activeSince` is given, worker transcripts last modified before
 * `activeSince` are treated as stale (from a prior process) so orphaned
 * workers do not appear stuck as `working`.
 */
export function readSwarmSnapshotSync(
  brainDir: string,
  sessionId: string,
  options?: ReadSwarmSnapshotOptions,
): SwarmSnapshot | null {
  if (!isSafeSegment(sessionId)) return null;
  const realRoot = resolveBrainRootSync(brainDir);
  if (realRoot === null) return null;

  const activeSince = options?.activeSince ?? null;
  const stoppedUntil = options?.stoppedUntil;

  const dirPath = safeResolveDirSync(realRoot, swarmDirJoin(realRoot, sessionId));
  if (dirPath === null) return null;

  const membersStat = safeStatFileSync(realRoot, join(dirPath, "members.json"));
  if (membersStat === null) return null;

  try {
    const membersJson = readFileSync(membersStat.realPath, "utf8");
    const allowUnwrittenWorking =
      activeSince === null ||
      membersStat.modified.getTime() >= activeSince.getTime();

    const boardStat = safeStatFileSync(realRoot, join(dirPath, "board.jsonl"));
    const boardJsonl =
      boardStat !== null ? readFileSync(boardStat.realPath, "utf8") : "";

    const planStat = safeStatFileSync(realRoot, join(dirPath, "plan.json"));
    const planJson =
      planStat !== null ? readFileSync(planStat.realPath, "utf8") : null;

    const viewStat = safeStatFileSync(realRoot, join(dirPath, "view.json"));
    const viewJson =
      viewStat !== null ? readFileSync(viewStat.realPath, "utf8") : null;

    const transcripts = new Map<string, MemberTranscriptSummary>();
    const stoppedMembers = new Set<string>();
    const parsed: unknown = JSON.parse(membersJson);
    if (isRecord(parsed) && isRecord(parsed.members)) {
      for (const [name, entry] of Object.entries(parsed.members)) {
        if (!isRecord(entry)) continue;
        const convId = entry.conversation_id;
        if (typeof convId !== "string" || !isSafeSegment(convId)) continue;
        const tStat = safeStatFileSync(
          realRoot,
          transcriptFileJoin(realRoot, convId),
        );
        const stopCutoff = lookupDate(stoppedUntil, name);
        if (tStat === null) {
          if (stopCutoff !== undefined) stoppedMembers.add(name);
          continue;
        }
        try {
          if (
            stopCutoff !== undefined &&
            tStat.modified.getTime() <= stopCutoff.getTime()
          ) {
            stoppedMembers.add(name);
          }
          const stale =
            activeSince !== null &&
            tStat.modified.getTime() < activeSince.getTime();
          transcripts.set(
            convId,
            summarizeWorkerTranscript(readFileSync(tStat.realPath, "utf8"), {
              stale,
            }),
          );
        } catch {
          // Being written; retry next poll.
        }
      }
    }

    return buildSwarmSnapshot({
      swarmId: sessionId,
      brainDir,
      membersJson,
      boardJsonl,
      planJson,
      viewJson,
      transcripts,
      stoppedMembers,
      allowUnwrittenWorking,
    });
  } catch {
    return null;
  }
}

/**
 * Reads a worker's compact transcript steps from disk for the Members detail
 * inspector.
 */
export async function readSwarmWorkerTranscript(
  brainDir: string,
  conversationId: string,
): Promise<SwarmWorkerStep[]> {
  if (!brainDir || !isSafeSegment(conversationId)) return [];
  const realRoot = await resolveBrainRootAsync(brainDir);
  if (realRoot === null) return [];
  const tStat = await safeStatFileAsync(
    realRoot,
    transcriptFileJoin(realRoot, conversationId),
  );
  if (tStat === null) return [];
  try {
    return parseWorkerTranscriptSteps(await readFile(tStat.realPath, "utf8"));
  } catch {
    return [];
  }
}

// --- Incremental JSONL reader ------------------------------------------------

interface FileStamp {
  mtimeNs: bigint;
  size: number;
}

function sameStamp(a: FileStamp | null, b: FileStamp | null): boolean {
  if (a === b) return true;
  if (a === null || b === null) return false;
  return a.mtimeNs === b.mtimeNs && a.size === b.size;
}

function stampOf(st: SafeFileStat | null): FileStamp | null {
  return st === null ? null : { mtimeNs: st.mtimeNs, size: st.size };
}

function splitTailBytes(bytes: Uint8Array): {
  committedBytes: number;
  committedText: string | null;
  trailingLine: string | null;
} {
  let lastNl = -1;
  for (let i = bytes.length - 1; i >= 0; i--) {
    if (bytes[i] === 0x0a) {
      lastNl = i;
      break;
    }
  }
  let committedBytes = 0;
  let committedText: string | null = null;
  if (lastNl >= 0) {
    committedBytes = lastNl + 1;
    committedText = utf8Lossy.decode(bytes.subarray(0, committedBytes));
  }
  const tailStart = lastNl + 1;
  let trailingLine: string | null = null;
  if (tailStart < bytes.length) {
    try {
      trailingLine = utf8Strict.decode(bytes.subarray(tailStart));
    } catch {
      // Incomplete multi-byte UTF-8 sequence at EOF; retry next poll.
      trailingLine = null;
    }
  }
  return { committedBytes, committedText, trailingLine };
}

/**
 * Incrementally reads an append-only UTF-8 JSONL file by byte offset.
 *
 * Only complete newline-terminated lines advance `offset`; any unterminated
 * trailing bytes are exposed as `trailingLine` without advancing `offset`, so
 * both half-written lines and final lines without a trailing `\n` are handled
 * safely without re-reading earlier bytes.
 */
class IncrementalJsonlReader {
  private stamp: FileStamp | null = null;
  private offset = 0;
  private _trailingLine: string | null = null;
  private _lastMtime: Date | null = null;

  get trailingLine(): string | null {
    return this._trailingLine;
  }

  get lastMtime(): Date | null {
    return this._lastMtime;
  }

  get exists(): boolean {
    return this.stamp !== null;
  }

  reset(): void {
    this.stamp = null;
    this.offset = 0;
    this._trailingLine = null;
    this._lastMtime = null;
  }

  clone(): IncrementalJsonlReader {
    const copy = new IncrementalJsonlReader();
    copy.stamp = this.stamp ? { ...this.stamp } : null;
    copy.offset = this.offset;
    copy._trailingLine = this._trailingLine;
    copy._lastMtime = this._lastMtime ? new Date(this._lastMtime.getTime()) : null;
    return copy;
  }

  hasChanged(st: SafeFileStat | null): boolean {
    const nextStamp = stampOf(st);
    if (nextStamp === null) {
      return (
        this.stamp !== null || this.offset !== 0 || this._trailingLine !== null
      );
    }
    return !sameStamp(nextStamp, this.stamp);
  }

  pendingBytesFor(
    st: SafeFileStat | null,
    options?: { forceReset?: boolean },
  ): number {
    const nextStamp = stampOf(st);
    if (nextStamp === null || st === null) return 0;
    if (options?.forceReset) return st.size;
    if (sameStamp(nextStamp, this.stamp)) return 0;
    if (
      st.size < this.offset ||
      (st.size === this.offset && this._trailingLine === null)
    ) {
      return st.size;
    }
    return st.size > this.offset ? st.size - this.offset : 0;
  }

  sync(
    st: SafeFileStat | null,
    callbacks: {
      onReset: () => void;
      onCommittedChunk: (chunk: string) => void;
    },
  ): boolean {
    const nextStamp = stampOf(st);
    if (nextStamp === null || st === null) {
      const hadFile =
        this.stamp !== null || this.offset !== 0 || this._trailingLine !== null;
      if (hadFile) {
        this.reset();
        callbacks.onReset();
      }
      return hadFile;
    }
    if (sameStamp(nextStamp, this.stamp)) {
      this._lastMtime = st.modified;
      return false;
    }

    // Truncated or overwritten in place with identical byte length.
    if (
      st.size < this.offset ||
      (st.size === this.offset && this._trailingLine === null)
    ) {
      this.offset = 0;
      this._trailingLine = null;
      callbacks.onReset();
    }

    if (st.size > this.offset) {
      const toRead = st.size - this.offset;
      const fd = openSync(st.realPath, "r");
      try {
        const buf = new Uint8Array(toRead);
        let totalRead = 0;
        while (totalRead < toRead) {
          const n = readSync(
            fd,
            buf,
            totalRead,
            toRead - totalRead,
            this.offset + totalRead,
          );
          if (n <= 0) break;
          totalRead += n;
        }
        const bytes = totalRead === toRead ? buf : buf.subarray(0, totalRead);
        const { committedBytes, committedText, trailingLine } =
          splitTailBytes(bytes);
        if (committedText !== null) {
          this.offset += committedBytes;
          callbacks.onCommittedChunk(committedText);
        }
        this._trailingLine = trailingLine;
      } finally {
        closeSync(fd);
      }
    } else {
      this._trailingLine = null;
    }

    this.stamp = nextStamp;
    this._lastMtime = st.modified;
    return true;
  }

  async syncAsync(
    st: SafeFileStat | null,
    callbacks: {
      onReset: () => void;
      onCommittedChunk: (chunk: string) => void;
    },
  ): Promise<boolean> {
    const nextStamp = stampOf(st);
    if (nextStamp === null || st === null) {
      const hadFile =
        this.stamp !== null || this.offset !== 0 || this._trailingLine !== null;
      if (hadFile) {
        this.reset();
        callbacks.onReset();
      }
      return hadFile;
    }
    if (sameStamp(nextStamp, this.stamp)) {
      this._lastMtime = st.modified;
      return false;
    }

    if (
      st.size < this.offset ||
      (st.size === this.offset && this._trailingLine === null)
    ) {
      this.offset = 0;
      this._trailingLine = null;
      callbacks.onReset();
    }

    if (st.size > this.offset) {
      const toRead = st.size - this.offset;
      const handle = await open(st.realPath, "r");
      try {
        const buf = new Uint8Array(toRead);
        let totalRead = 0;
        while (totalRead < toRead) {
          const { bytesRead } = await handle.read(
            buf,
            totalRead,
            toRead - totalRead,
            this.offset + totalRead,
          );
          if (bytesRead <= 0) break;
          totalRead += bytesRead;
        }
        const bytes = totalRead === toRead ? buf : buf.subarray(0, totalRead);
        const { committedBytes, committedText, trailingLine } =
          splitTailBytes(bytes);
        if (committedText !== null) {
          this.offset += committedBytes;
          callbacks.onCommittedChunk(committedText);
        }
        this._trailingLine = trailingLine;
      } finally {
        await handle.close();
      }
    } else {
      this._trailingLine = null;
    }

    this.stamp = nextStamp;
    this._lastMtime = st.modified;
    return true;
  }
}

class CachedWorkerTranscript {
  reader: IncrementalJsonlReader;
  accumulator: WorkerTranscriptAccumulator;
  summary: MemberTranscriptSummary | null = null;
  lastStale: boolean | null = null;

  constructor(
    reader = new IncrementalJsonlReader(),
    accumulator = new WorkerTranscriptAccumulator(),
  ) {
    this.reader = reader;
    this.accumulator = accumulator;
  }

  clone(): CachedWorkerTranscript {
    const copy = new CachedWorkerTranscript(
      this.reader.clone(),
      this.accumulator.clone(),
    );
    copy.summary = this.summary;
    copy.lastStale = this.lastStale;
    return copy;
  }
}

type DiskPollPlan = "unchanged" | "syncLocal" | "offloadIsolate";

/**
 * Persistent incremental disk state for one `(brainDir, swarmId)` so reopening
 * a previously viewed swarm conversation only runs `stat` checks instead of
 * re-reading and re-decoding every JSONL log from byte 0.
 */
class SwarmDiskState {
  membersStamp: FileStamp | null = null;
  membersMtime: Date | null = null;
  title = "";
  rawRoster: Record<string, unknown> | null = null;
  rosterNames = new Set<string>();
  mentionIndex = new RosterMentionIndex([]);

  boardReader = new IncrementalJsonlReader();
  board = new SwarmBoardAccumulator();

  planStamp: FileStamp | null = null;
  plan: SwarmPlan | null = null;

  viewStamp: FileStamp | null = null;
  overview: SwarmOverviewData | null = null;

  workers = new Map<string, CachedWorkerTranscript>();

  reset(): void {
    this.membersStamp = null;
    this.membersMtime = null;
    this.title = "";
    this.rawRoster = null;
    this.rosterNames = new Set();
    this.mentionIndex = new RosterMentionIndex([]);
    this.boardReader.reset();
    this.board.reset();
    this.planStamp = null;
    this.plan = null;
    this.viewStamp = null;
    this.overview = null;
    this.workers.clear();
  }

  clone(): SwarmDiskState {
    const copy = new SwarmDiskState();
    copy.membersStamp = this.membersStamp ? { ...this.membersStamp } : null;
    copy.membersMtime = this.membersMtime
      ? new Date(this.membersMtime.getTime())
      : null;
    copy.title = this.title;
    copy.rawRoster = this.rawRoster ? { ...this.rawRoster } : null;
    copy.rosterNames = new Set(this.rosterNames);
    copy.mentionIndex = this.mentionIndex;
    copy.boardReader = this.boardReader.clone();
    copy.board = this.board.clone();
    copy.planStamp = this.planStamp ? { ...this.planStamp } : null;
    copy.plan = this.plan;
    copy.viewStamp = this.viewStamp ? { ...this.viewStamp } : null;
    copy.overview = this.overview;
    for (const [k, v] of this.workers) {
      copy.workers.set(k, v.clone());
    }
    return copy;
  }

  private applyMembersJson(
    membersJson: string,
    nextMembersStamp: FileStamp,
    membersModified: Date,
  ): boolean | null {
    try {
      const decoded: unknown = JSON.parse(membersJson);
      if (!isRecord(decoded)) return null;
      const nextTitle =
        decoded.title == null ? "" : String(decoded.title).trim();
      const nextRoster = isRecord(decoded.members) ? decoded.members : {};
      const nextNames = new Set(Object.keys(nextRoster));
      const rosterNamesChanged = !sameStringSet(this.rosterNames, nextNames);
      this.title = nextTitle;
      this.rawRoster = nextRoster;
      if (rosterNamesChanged) {
        this.rosterNames = nextNames;
        this.mentionIndex = new RosterMentionIndex(nextNames);
      }
      this.membersStamp = nextMembersStamp;
      this.membersMtime = membersModified;

      const activeConvIds = new Set<string>();
      for (const entry of Object.values(nextRoster)) {
        if (isRecord(entry)) {
          const convId = entry.conversation_id;
          if (typeof convId === "string" && isSafeSegment(convId)) {
            activeConvIds.add(convId);
          }
        }
      }
      for (const convId of this.workers.keys()) {
        if (!activeConvIds.has(convId)) {
          this.workers.delete(convId);
        }
      }
      return rosterNamesChanged;
    } catch {
      // Half-written members.json; retry next poll.
      return null;
    }
  }

  syncFromDisk(brainDir: string, swarmId: string): boolean {
    if (!isSafeSegment(swarmId)) return false;
    const realRoot = resolveBrainRootSync(brainDir);
    if (realRoot === null) {
      if (this.membersStamp !== null) this.reset();
      return false;
    }
    const swarmDirPath = swarmDirJoin(realRoot, swarmId);
    const membersStat = safeStatFileSync(
      realRoot,
      join(swarmDirPath, "members.json"),
    );
    const nextMembersStamp = stampOf(membersStat);
    if (nextMembersStamp === null || membersStat === null) {
      if (this.membersStamp !== null) this.reset();
      return false;
    }

    let anyChanged = false;
    let rosterNamesChanged = false;

    // 1. members.json
    if (!sameStamp(nextMembersStamp, this.membersStamp)) {
      let membersJson: string;
      try {
        membersJson = readFileSync(membersStat.realPath, "utf8");
      } catch {
        return false;
      }
      const changed = this.applyMembersJson(
        membersJson,
        nextMembersStamp,
        membersStat.modified,
      );
      if (changed === null) return false;
      rosterNamesChanged = changed;
      anyChanged = true;
    }

    const roster = this.rawRoster;
    if (roster === null || this.membersMtime === null) return false;

    // 2. board.jsonl
    const boardStat = safeStatFileSync(
      realRoot,
      join(swarmDirPath, "board.jsonl"),
    );
    if (rosterNamesChanged) {
      this.boardReader.reset();
      this.board.reset();
    }
    try {
      if (
        this.boardReader.sync(boardStat, {
          onReset: () => this.board.reset(),
          onCommittedChunk: (chunk) =>
            this.board.addContent(chunk, this.mentionIndex),
        })
      ) {
        anyChanged = true;
      }
    } catch {
      // Being written; retry next poll.
    }

    // 3. plan.json
    const planStat = safeStatFileSync(realRoot, join(swarmDirPath, "plan.json"));
    const nextPlanStamp = stampOf(planStat);
    if (!sameStamp(nextPlanStamp, this.planStamp)) {
      if (nextPlanStamp === null || planStat === null) {
        this.plan = null;
        this.planStamp = null;
        anyChanged = true;
      } else {
        try {
          const raw = readFileSync(planStat.realPath, "utf8");
          if (raw.trim().length === 0) {
            this.plan = null;
          } else {
            const pMap: unknown = JSON.parse(raw);
            if (isRecord(pMap)) this.plan = SwarmPlan.fromJson(pMap);
          }
          this.planStamp = nextPlanStamp;
          anyChanged = true;
        } catch {
          // Ignore half-written plan.json; retry next poll.
        }
      }
    }

    // 4. view.json
    const viewStat = safeStatFileSync(realRoot, join(swarmDirPath, "view.json"));
    const nextViewStamp = stampOf(viewStat);
    if (!sameStamp(nextViewStamp, this.viewStamp)) {
      if (nextViewStamp === null || viewStat === null) {
        this.overview = null;
        this.viewStamp = null;
        anyChanged = true;
      } else {
        try {
          const raw = readFileSync(viewStat.realPath, "utf8");
          if (raw.trim().length === 0) {
            this.overview = null;
          } else {
            const vMap: unknown = JSON.parse(raw);
            if (isRecord(vMap)) {
              this.overview = SwarmOverviewData.fromJson(vMap);
            }
          }
          this.viewStamp = nextViewStamp;
          anyChanged = true;
        } catch {
          // Ignore half-written view.json; retry next poll.
        }
      }
    }

    // 5. Worker transcripts
    for (const entry of Object.values(roster)) {
      if (!isRecord(entry)) continue;
      const convId = entry.conversation_id;
      if (typeof convId !== "string" || !isSafeSegment(convId)) continue;
      const tStat = safeStatFileSync(
        realRoot,
        transcriptFileJoin(realRoot, convId),
      );
      let cached = this.workers.get(convId);
      if (!cached) {
        cached = new CachedWorkerTranscript();
        this.workers.set(convId, cached);
      }
      try {
        if (
          cached.reader.sync(tStat, {
            onReset: () => cached.accumulator.reset(),
            onCommittedChunk: (chunk) => cached.accumulator.addContent(chunk),
          })
        ) {
          cached.summary = null;
          anyChanged = true;
        }
      } catch {
        // Being written; reuse previous summary and retry next poll.
      }
    }

    return anyChanged;
  }

  async syncFromDiskAsync(brainDir: string, swarmId: string): Promise<boolean> {
    if (!isSafeSegment(swarmId)) return false;
    const realRoot = await resolveBrainRootAsync(brainDir);
    if (realRoot === null) {
      if (this.membersStamp !== null) this.reset();
      return false;
    }
    const swarmDirPath = swarmDirJoin(realRoot, swarmId);
    const membersStat = await safeStatFileAsync(
      realRoot,
      join(swarmDirPath, "members.json"),
    );
    const nextMembersStamp = stampOf(membersStat);
    if (nextMembersStamp === null || membersStat === null) {
      if (this.membersStamp !== null) this.reset();
      return false;
    }

    let anyChanged = false;
    let rosterNamesChanged = false;

    // 1. members.json
    if (!sameStamp(nextMembersStamp, this.membersStamp)) {
      let membersJson: string;
      try {
        membersJson = await readFile(membersStat.realPath, "utf8");
      } catch {
        return false;
      }
      const changed = this.applyMembersJson(
        membersJson,
        nextMembersStamp,
        membersStat.modified,
      );
      if (changed === null) return false;
      rosterNamesChanged = changed;
      anyChanged = true;
    }

    const roster = this.rawRoster;
    if (roster === null || this.membersMtime === null) return false;

    // 2. board.jsonl
    const boardStat = await safeStatFileAsync(
      realRoot,
      join(swarmDirPath, "board.jsonl"),
    );
    if (rosterNamesChanged) {
      this.boardReader.reset();
      this.board.reset();
    }
    try {
      if (
        await this.boardReader.syncAsync(boardStat, {
          onReset: () => this.board.reset(),
          onCommittedChunk: (chunk) =>
            this.board.addContent(chunk, this.mentionIndex),
        })
      ) {
        anyChanged = true;
      }
    } catch {
      // Being written; retry next poll.
    }

    // 3. plan.json
    const planStat = await safeStatFileAsync(
      realRoot,
      join(swarmDirPath, "plan.json"),
    );
    const nextPlanStamp = stampOf(planStat);
    if (!sameStamp(nextPlanStamp, this.planStamp)) {
      if (nextPlanStamp === null || planStat === null) {
        this.plan = null;
        this.planStamp = null;
        anyChanged = true;
      } else {
        try {
          const raw = await readFile(planStat.realPath, "utf8");
          if (raw.trim().length === 0) {
            this.plan = null;
          } else {
            const pMap: unknown = JSON.parse(raw);
            if (isRecord(pMap)) this.plan = SwarmPlan.fromJson(pMap);
          }
          this.planStamp = nextPlanStamp;
          anyChanged = true;
        } catch {
          // Ignore half-written plan.json; retry next poll.
        }
      }
    }

    // 4. view.json
    const viewStat = await safeStatFileAsync(
      realRoot,
      join(swarmDirPath, "view.json"),
    );
    const nextViewStamp = stampOf(viewStat);
    if (!sameStamp(nextViewStamp, this.viewStamp)) {
      if (nextViewStamp === null || viewStat === null) {
        this.overview = null;
        this.viewStamp = null;
        anyChanged = true;
      } else {
        try {
          const raw = await readFile(viewStat.realPath, "utf8");
          if (raw.trim().length === 0) {
            this.overview = null;
          } else {
            const vMap: unknown = JSON.parse(raw);
            if (isRecord(vMap)) {
              this.overview = SwarmOverviewData.fromJson(vMap);
            }
          }
          this.viewStamp = nextViewStamp;
          anyChanged = true;
        } catch {
          // Ignore half-written view.json; retry next poll.
        }
      }
    }

    // 5. Worker transcripts
    for (const entry of Object.values(roster)) {
      if (!isRecord(entry)) continue;
      const convId = entry.conversation_id;
      if (typeof convId !== "string" || !isSafeSegment(convId)) continue;
      const tStat = await safeStatFileAsync(
        realRoot,
        transcriptFileJoin(realRoot, convId),
      );
      let cached = this.workers.get(convId);
      if (!cached) {
        cached = new CachedWorkerTranscript();
        this.workers.set(convId, cached);
      }
      try {
        if (
          await cached.reader.syncAsync(tStat, {
            onReset: () => cached.accumulator.reset(),
            onCommittedChunk: (chunk) => cached.accumulator.addContent(chunk),
          })
        ) {
          cached.summary = null;
          anyChanged = true;
        }
      } catch {
        // Being written; reuse previous summary and retry next poll.
      }
    }

    return anyChanged;
  }

  planDiskSync(
    brainDir: string,
    swarmId: string,
    deltaThresholdBytes: number,
  ): DiskPollPlan {
    if (!isSafeSegment(swarmId)) return "unchanged";
    const realRoot = resolveBrainRootSync(brainDir);
    if (realRoot === null) {
      return this.membersStamp !== null ? "syncLocal" : "unchanged";
    }
    const swarmDirPath = swarmDirJoin(realRoot, swarmId);
    const membersStat = safeStatFileSync(
      realRoot,
      join(swarmDirPath, "members.json"),
    );
    const nextMembersStamp = stampOf(membersStat);
    if (nextMembersStamp === null || membersStat === null) {
      return this.membersStamp !== null ? "syncLocal" : "unchanged";
    }

    let anyChanged = false;
    let roster = this.rawRoster;
    let rosterNamesChanged = false;
    const hadRoster = this.membersStamp !== null;

    if (!sameStamp(nextMembersStamp, this.membersStamp)) {
      anyChanged = true;
      if (membersStat.size > deltaThresholdBytes) {
        return "offloadIsolate";
      }
      try {
        const decoded: unknown = JSON.parse(
          readFileSync(membersStat.realPath, "utf8"),
        );
        if (!isRecord(decoded)) return "unchanged";
        const nextRoster = isRecord(decoded.members) ? decoded.members : {};
        const nextNames = new Set(Object.keys(nextRoster));
        rosterNamesChanged = !sameStringSet(this.rosterNames, nextNames);
        roster = nextRoster;
      } catch {
        // Half-written members.json; retry next poll.
        return "unchanged";
      }
    }

    if (roster === null) return "unchanged";

    let unreadBytes = 0;

    // 2. board.jsonl
    const boardStat = safeStatFileSync(
      realRoot,
      join(swarmDirPath, "board.jsonl"),
    );
    if (
      rosterNamesChanged &&
      hadRoster &&
      boardStat !== null &&
      boardStat.size > 0
    ) {
      return "offloadIsolate";
    }
    if (rosterNamesChanged || this.boardReader.hasChanged(boardStat)) {
      anyChanged = true;
      unreadBytes += this.boardReader.pendingBytesFor(boardStat, {
        forceReset: rosterNamesChanged,
      });
      if (unreadBytes > deltaThresholdBytes) return "offloadIsolate";
    }

    // 3. plan.json
    const planStat = safeStatFileSync(realRoot, join(swarmDirPath, "plan.json"));
    const nextPlanStamp = stampOf(planStat);
    if (!sameStamp(nextPlanStamp, this.planStamp)) {
      anyChanged = true;
      if (planStat !== null) {
        unreadBytes += planStat.size;
        if (unreadBytes > deltaThresholdBytes) return "offloadIsolate";
      }
    }

    // 4. view.json
    const viewStat = safeStatFileSync(realRoot, join(swarmDirPath, "view.json"));
    const nextViewStamp = stampOf(viewStat);
    if (!sameStamp(nextViewStamp, this.viewStamp)) {
      anyChanged = true;
      if (viewStat !== null) {
        unreadBytes += viewStat.size;
        if (unreadBytes > deltaThresholdBytes) return "offloadIsolate";
      }
    }

    // 5. Worker transcripts
    for (const entry of Object.values(roster)) {
      if (!isRecord(entry)) continue;
      const convId = entry.conversation_id;
      if (typeof convId !== "string" || !isSafeSegment(convId)) continue;
      const tStat = safeStatFileSync(
        realRoot,
        transcriptFileJoin(realRoot, convId),
      );
      const cached = this.workers.get(convId);
      if (!cached) {
        if (tStat !== null) {
          anyChanged = true;
          unreadBytes += tStat.size;
          if (unreadBytes > deltaThresholdBytes) return "offloadIsolate";
        }
      } else if (cached.reader.hasChanged(tStat)) {
        anyChanged = true;
        unreadBytes += cached.reader.pendingBytesFor(tStat);
        if (unreadBytes > deltaThresholdBytes) return "offloadIsolate";
      }
    }

    return anyChanged ? "syncLocal" : "unchanged";
  }
}

function yieldMacrotask(): Promise<void> {
  return new Promise((resolvePromise) => {
    setTimeout(resolvePromise, 0);
  });
}

// --- SwarmWatcher ------------------------------------------------------------

/**
 * One newly observed model-call usage entry from a non-coordinator swarm
 * member's `transcript.jsonl`.
 */
export interface SwarmWorkerUsageEvent {
  memberName: string;
  conversationId: string;
  role: SwarmMemberRole;
  memberModel: string | null;
  brief: string | null;
  usage: WorkerUsageEntry;
}

export interface SwarmWatcherOptions {
  brainDir: string;
  swarmId: string;
  onSnapshot: (snapshot: SwarmSnapshot) => void;
  onWorkerUsage?: (events: SwarmWorkerUsageEvent[]) => void;
  activeSince?: Date | null;
  recordUsageSince?: Date | null;
  pollIntervalMs?: number;
  debounceMs?: number;
}

/**
 * Watches an Antigravity conversation's `.system_generated/swarm/` directory
 * and emits a fresh `SwarmSnapshot` whenever the board, roster, plan, or
 * worker transcripts change.
 */
export class SwarmWatcher {
  /**
   * Unread byte delta threshold above which a single poll runs asynchronously
   * off the synchronous poll turn instead of reading in-line.
   */
  static isolateDeltaThresholdBytes = 256 * 1024;

  private static readonly defaultPollIntervalMs = 1200;
  private static readonly defaultFsDebounceMs = 50;
  static readonly maxCachedSwarms = 4;
  private static readonly maxEmittedUsageKeys = 20000;

  private static readonly diskCache = new Map<string, SwarmDiskState>();
  private static readonly emittedUsageKeys = new Set<string>();

  /** Clears cached incremental disk states and emitted usage keys (for tests). */
  static clearDiskCache(): void {
    SwarmWatcher.diskCache.clear();
    SwarmWatcher.emittedUsageKeys.clear();
  }

  private static markUsageEmitted(key: string): boolean {
    if (SwarmWatcher.emittedUsageKeys.has(key)) return false;
    SwarmWatcher.emittedUsageKeys.add(key);
    while (
      SwarmWatcher.emittedUsageKeys.size > SwarmWatcher.maxEmittedUsageKeys
    ) {
      const oldest = SwarmWatcher.emittedUsageKeys.values().next().value;
      if (oldest === undefined) break;
      SwarmWatcher.emittedUsageKeys.delete(oldest);
    }
    return true;
  }

  private static cacheKey(brainDir: string, swarmId: string): string {
    return `${brainDir}\0${swarmId}`;
  }

  private static acquireDiskState(
    brainDir: string,
    swarmId: string,
  ): SwarmDiskState {
    const key = SwarmWatcher.cacheKey(brainDir, swarmId);
    const existing = SwarmWatcher.diskCache.get(key);
    if (existing !== undefined) SwarmWatcher.diskCache.delete(key);
    const state = existing ?? new SwarmDiskState();
    SwarmWatcher.diskCache.set(key, state);
    while (SwarmWatcher.diskCache.size > SwarmWatcher.maxCachedSwarms) {
      const oldest = SwarmWatcher.diskCache.keys().next().value;
      if (oldest === undefined) break;
      SwarmWatcher.diskCache.delete(oldest);
    }
    return state;
  }

  private static storeDiskState(
    brainDir: string,
    swarmId: string,
    state: SwarmDiskState,
  ): void {
    const key = SwarmWatcher.cacheKey(brainDir, swarmId);
    SwarmWatcher.diskCache.delete(key);
    SwarmWatcher.diskCache.set(key, state);
    while (SwarmWatcher.diskCache.size > SwarmWatcher.maxCachedSwarms) {
      const oldest = SwarmWatcher.diskCache.keys().next().value;
      if (oldest === undefined) break;
      SwarmWatcher.diskCache.delete(oldest);
    }
  }

  readonly brainDir: string;
  readonly swarmId: string;
  readonly recordUsageSince: Date | null;
  readonly pollIntervalMs: number;
  activeSince: Date | null;

  private readonly onSnapshot: (snapshot: SwarmSnapshot) => void;
  private readonly onWorkerUsage?: (events: SwarmWorkerUsageEvent[]) => void;
  private readonly debounceMs: number;

  private readonly stoppedUntil = new Map<string, Date>();
  private readonly reportedUsageCount = new Map<string, number>();
  private timer: ReturnType<typeof setInterval> | null = null;
  private fsDebounceTimer: ReturnType<typeof setTimeout> | null = null;
  private fsWatch: FSWatcher | null = null;
  private lastSignature: string | null = null;
  private disposed = false;

  private stateVersion = 0;
  private lastPolledStateVersion = -1;
  private hasBuiltSnapshot = false;
  private syncInFlight = false;
  private pollQueued = false;
  private _isolateOffloadCount = 0;
  private disk: SwarmDiskState;

  constructor(options: SwarmWatcherOptions) {
    this.brainDir = options.brainDir;
    this.swarmId = options.swarmId;
    this.onSnapshot = options.onSnapshot;
    this.onWorkerUsage = options.onWorkerUsage;
    this.activeSince = options.activeSince ?? null;
    this.recordUsageSince = options.recordUsageSince ?? null;
    this.pollIntervalMs =
      options.pollIntervalMs ?? SwarmWatcher.defaultPollIntervalMs;
    this.debounceMs = options.debounceMs ?? SwarmWatcher.defaultFsDebounceMs;
    this.disk = SwarmWatcher.acquireDiskState(this.brainDir, this.swarmId);
  }

  /** Number of times this watcher offloaded disk reading/parsing asynchronously. */
  get isolateOffloadCount(): number {
    return this._isolateOffloadCount;
  }

  /** Whether an asynchronous offloaded sync is currently in flight. */
  get isSyncInFlight(): boolean {
    return this.syncInFlight;
  }

  /**
   * Marks `memberName` as stopped so the UI settles immediately and ignores
   * any trailing flush written while `session/cancel` unwinds; if the member
   * is later re-woken with writes past the grace window, it resumes working.
   */
  markStopped(memberName: string, graceMs = 2000): void {
    this.stoppedUntil.set(memberName, new Date(Date.now() + graceMs));
    this.lastSignature = null;
    this.stateVersion++;
  }

  /**
   * Updates the process start timestamp used to ignore stale transcripts from
   * prior `agy` processes.
   */
  updateActiveSince(time: Date): void {
    this.activeSince = time;
    this.lastSignature = null;
    this.stateVersion++;
  }

  start(): void {
    if (this.disposed || this.timer !== null) return;
    this.poll();
    if (this.disposed) return;
    this.timer = setInterval(() => this.poll(), this.pollIntervalMs);
  }

  /**
   * Like `start`, but when this swarm has not been parsed in this process yet
   * and exists on disk, reads and parses its initial JSONL logs asynchronously
   * so switching into a large swarm conversation does not stall the caller turn.
   */
  startAsync(): void {
    if (this.disposed || this.timer !== null || this.syncInFlight) return;
    if (this.disk.membersStamp !== null) {
      this.poll();
      if (!this.disposed && this.timer === null) {
        this.timer = setInterval(() => this.poll(), this.pollIntervalMs);
      }
      return;
    }
    if (!isSafeSegment(this.swarmId)) {
      this.timer = setInterval(() => this.poll(), this.pollIntervalMs);
      return;
    }
    const realRoot = resolveBrainRootSync(this.brainDir);
    const membersStat =
      realRoot === null
        ? null
        : safeStatFileSync(
            realRoot,
            join(swarmDirJoin(realRoot, this.swarmId), "members.json"),
          );
    if (membersStat === null) {
      this.timer = setInterval(() => this.poll(), this.pollIntervalMs);
      return;
    }
    this.attachDirWatch();
    this.syncInFlight = true;
    this._isolateOffloadCount++;
    const dir = this.brainDir;
    const id = this.swarmId;

    void (async () => {
      try {
        await yieldMacrotask();
        if (this.disposed) {
          this.syncInFlight = false;
          return;
        }
        const loaded = new SwarmDiskState();
        await loaded.syncFromDiskAsync(dir, id);
        this.syncInFlight = false;
        if (this.disposed) return;
        if (this.disk.membersStamp === null && loaded.membersStamp !== null) {
          this.disk = loaded;
          SwarmWatcher.storeDiskState(dir, id, loaded);
        }
        this.pollQueued = false;
        this.poll();
        if (!this.disposed && this.timer === null) {
          this.timer = setInterval(() => this.poll(), this.pollIntervalMs);
        }
      } catch {
        this.syncInFlight = false;
        if (this.disposed) return;
        this.pollQueued = false;
        this.poll();
        if (!this.disposed && this.timer === null) {
          this.timer = setInterval(() => this.poll(), this.pollIntervalMs);
        }
      }
    })();
  }

  private attachDirWatch(): void {
    if (this.fsWatch !== null || this.disposed) return;
    if (!isSafeSegment(this.swarmId)) return;
    const realRoot = resolveBrainRootSync(this.brainDir);
    if (realRoot === null) return;
    const resolvedDir = safeResolveDirSync(
      realRoot,
      swarmDirJoin(realRoot, this.swarmId),
    );
    if (resolvedDir === null) return;
    try {
      const watcher = watch(resolvedDir, { persistent: false }, () => {
        this.scheduleFsPoll();
      });
      watcher.on("error", () => {
        if (this.fsWatch === watcher) {
          this.fsWatch = null;
        }
        try {
          watcher.close();
        } catch {
          // Ignore close errors after watch failure.
        }
      });
      this.fsWatch = watcher;
    } catch {
      // Timer polling still runs as fallback.
    }
  }

  private scheduleFsPoll(): void {
    if (this.disposed || this.fsDebounceTimer !== null) return;
    this.fsDebounceTimer = setTimeout(() => {
      this.fsDebounceTimer = null;
      this.poll();
    }, this.debounceMs);
  }

  /**
   * Triggers an immediate synchronous read (e.g., right after a `swarm` or
   * `post_message` tool completes), or kicks off/coalesces an async sync when
   * the delta exceeds `isolateDeltaThresholdBytes` or roster names changed.
   */
  checkNow(): void {
    if (this.fsDebounceTimer !== null) {
      clearTimeout(this.fsDebounceTimer);
      this.fsDebounceTimer = null;
    }
    this.poll();
  }

  private poll(): void {
    if (this.disposed) return;
    if (this.syncInFlight) {
      this.pollQueued = true;
      return;
    }
    const plan = this.disk.planDiskSync(
      this.brainDir,
      this.swarmId,
      SwarmWatcher.isolateDeltaThresholdBytes,
    );
    if (plan === "offloadIsolate") {
      this.runOffloadedSync();
      return;
    }
    const diskChanged =
      plan === "syncLocal" &&
      this.disk.syncFromDisk(this.brainDir, this.swarmId);
    this.emitFromDiskState(diskChanged);
  }

  private runOffloadedSync(): void {
    this.syncInFlight = true;
    this._isolateOffloadCount++;
    const dir = this.brainDir;
    const id = this.swarmId;
    const snapshotState = this.disk.clone();

    void (async () => {
      try {
        await yieldMacrotask();
        if (this.disposed) {
          this.syncInFlight = false;
          return;
        }
        const changed = await snapshotState.syncFromDiskAsync(dir, id);
        this.syncInFlight = false;
        if (this.disposed) return;
        this.disk = snapshotState;
        SwarmWatcher.storeDiskState(dir, id, snapshotState);
        this.emitFromDiskState(changed);
        if (!this.disposed && this.pollQueued) {
          this.pollQueued = false;
          this.poll();
        }
      } catch {
        this.syncInFlight = false;
        if (this.disposed) return;
        if (this.pollQueued) {
          this.pollQueued = false;
          this.poll();
        }
      }
    })();
  }

  private emitFromDiskState(diskChanged: boolean): void {
    if (this.disposed) return;
    let anyChanged =
      diskChanged || this.lastPolledStateVersion !== this.stateVersion;

    const rawRoster = this.disk.rawRoster;
    const membersMtime = this.disk.membersMtime;
    if (rawRoster === null || membersMtime === null) {
      this.hasBuiltSnapshot = false;
      return;
    }
    this.attachDirWatch();

    const transcripts = new Map<string, MemberTranscriptSummary>();
    const stoppedMembers = new Set<string>();
    const activeSinceMs =
      this.activeSince === null ? null : this.activeSince.getTime();

    for (const [name, entry] of Object.entries(rawRoster)) {
      if (!isRecord(entry)) continue;
      const convId = entry.conversation_id;
      if (typeof convId !== "string" || convId.length === 0) continue;
      const cached = this.disk.workers.get(convId);
      const stopCutoff = this.stoppedUntil.get(name);
      const mtime = cached?.reader.lastMtime ?? null;
      if (!cached || !cached.reader.exists || mtime === null) {
        if (stopCutoff !== undefined) stoppedMembers.add(name);
        if (cached && cached.summary !== null) {
          cached.summary = null;
          cached.lastStale = null;
          anyChanged = true;
        }
        continue;
      }

      if (
        stopCutoff !== undefined &&
        mtime.getTime() <= stopCutoff.getTime()
      ) {
        stoppedMembers.add(name);
      }
      const stale = activeSinceMs !== null && mtime.getTime() < activeSinceMs;
      if (cached.summary === null || cached.lastStale !== stale) {
        cached.summary = cached.accumulator.buildSummary({
          stale,
          trailingLine: cached.reader.trailingLine,
        });
        cached.lastStale = stale;
        anyChanged = true;
      }
      if (cached.summary !== null) {
        transcripts.set(convId, cached.summary);
      }
    }

    // Fast path: nothing on disk and no watcher state changed since last build.
    if (!anyChanged && this.hasBuiltSnapshot) return;

    this.lastPolledStateVersion = this.stateVersion;
    this.hasBuiltSnapshot = true;

    const allowUnwrittenWorking =
      activeSinceMs === null || membersMtime.getTime() >= activeSinceMs;
    const { snapshot, usageEvents } = this.disk.board.withTrailingLine(
      this.disk.boardReader.trailingLine,
      this.disk.mentionIndex,
      (effectiveBoard) => {
        const snap = buildSwarmSnapshotFromParsed({
          swarmId: this.swarmId,
          title: this.disk.title,
          rawRoster,
          board: effectiveBoard,
          brainDir: this.brainDir,
          plan: this.disk.plan,
          overview: this.disk.overview,
          transcripts,
          stoppedMembers,
          allowUnwrittenWorking,
        });
        const events = this.collectWorkerUsageEvents(rawRoster, effectiveBoard);
        return { snapshot: snap, usageEvents: events };
      },
    );

    // Clear stop overrides once a member has woken up again past its cutoff.
    for (const m of snapshot.members) {
      if (m.status === "working") {
        this.stoppedUntil.delete(m.name);
      }
    }

    // Flush incremental worker usage even when the visual snapshot signature
    // does not change (e.g., cached tokens or resumed watcher state).
    if (usageEvents.length > 0 && this.onWorkerUsage && !this.disposed) {
      this.onWorkerUsage(usageEvents);
    }

    const sig = JSON.stringify({
      title: snapshot.title,
      head: snapshot.headSeq,
      msgs: snapshot.messages.length,
      members: snapshot.members.map((m) => [
        m.name,
        m.status,
        m.model,
        m.stepsCount,
        m.totalTokens,
        m.postsCount,
        m.unreadCount,
        m.currentActivity,
        m.failure,
        m.steps.length,
        m.steps.length > 0
          ? (m.steps[m.steps.length - 1]!.detail?.length ?? null)
          : null,
      ]),
      plan: snapshot.plan?.toJson() ?? null,
      overview: snapshot.overview?.toJson() ?? null,
    });
    if (sig === this.lastSignature) return;
    this.lastSignature = sig;
    this.onSnapshot(snapshot);
  }

  private collectWorkerUsageEvents(
    rawRoster: Readonly<Record<string, unknown>>,
    board: SwarmBoardAccumulator,
  ): SwarmWorkerUsageEvent[] {
    if (!this.onWorkerUsage || this.disposed) return [];
    const cutoffMs =
      this.recordUsageSince === null ? null : this.recordUsageSince.getTime();
    const events: SwarmWorkerUsageEvent[] = [];

    for (const [memberKey, entry] of Object.entries(rawRoster)) {
      if (!isRecord(entry)) continue;
      const convId = entry.conversation_id;
      if (
        typeof convId !== "string" ||
        convId.length === 0 ||
        convId === this.swarmId
      ) {
        continue;
      }
      const role = SwarmMemberRole.parse(asString(entry.role), memberKey);
      if (role === "coordinator") continue;
      const cached = this.disk.workers.get(convId);
      if (!cached || !cached.reader.exists) continue;

      const start = this.reportedUsageCount.get(convId) ?? 0;
      const { entries: committedPending, nextCursor } =
        cached.accumulator.usageSince(start);
      this.reportedUsageCount.set(convId, nextCursor);

      const pending: WorkerUsageEntry[] = [...committedPending];

      const trailing = cached.reader.trailingLine;
      if (trailing !== null && trailing.trim().length > 0) {
        const probe = new WorkerTranscriptAccumulator();
        probe.addLine(trailing);
        if (probe.usageEntries.length > 0) {
          pending.push(...probe.usageEntries);
        }
      }
      if (pending.length === 0) continue;

      const memberModel = asString(entry.model);
      const brief = board.briefs.get(memberKey) ?? null;
      const mtimeMs = cached.reader.lastMtime?.getTime() ?? null;

      for (const usage of pending) {
        if (cutoffMs !== null) {
          const parsedAt =
            usage.time !== null ? parseBoardTime(usage.time) : null;
          if (parsedAt !== null) {
            if (parsedAt.getTime() < cutoffMs) continue;
          } else if (mtimeMs !== null && mtimeMs < cutoffMs) {
            continue;
          }
        }
        if (!SwarmWatcher.markUsageEmitted(`${convId}:${usage.stepIndex}`)) {
          continue;
        }
        events.push({
          memberName: memberKey,
          conversationId: convId,
          role,
          memberModel,
          brief,
          usage,
        });
      }
    }

    return events;
  }

  /** Stops all timers and filesystem watchers cleanly. */
  dispose(): void {
    this.disposed = true;
    this.pollQueued = false;
    if (this.timer !== null) {
      clearInterval(this.timer);
      this.timer = null;
    }
    if (this.fsDebounceTimer !== null) {
      clearTimeout(this.fsDebounceTimer);
      this.fsDebounceTimer = null;
    }
    if (this.fsWatch !== null) {
      const watcher = this.fsWatch;
      this.fsWatch = null;
      try {
        watcher.close();
      } catch {
        // Ignore errors while closing watcher.
      }
    }
    this.hasBuiltSnapshot = false;
  }

  /** Alias for `dispose()`. */
  close(): void {
    this.dispose();
  }
}
