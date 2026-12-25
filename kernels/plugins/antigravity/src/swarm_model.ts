/**
 * Data model, JSON serialization, and pure incremental parsers for Antigravity
 * native swarms (`members.json`, `board.jsonl`, `plan.json`, `view.json`, and
 * per-member `transcript.jsonl`).
 *
 * 1:1 port of `packages/bao_remote/lib/src/acp/swarm_model.dart`.
 * Every serialized JSON key, omission rule, enum string, epoch-millisecond
 * timestamp, and UTF-16 code-unit sort order matches Dart's
 * `SwarmSnapshot.fromJson` / `SwarmWorkerStep.fromJson` verbatim.
 */

import { normalizeAcpPath } from "./translator.ts";

// --- Internal helpers --------------------------------------------------------

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function asString(value: unknown): string | null {
  return typeof value === "string" ? value : null;
}

function stringifyOrEmpty(value: unknown): string {
  return value == null ? "" : String(value);
}

function toInt(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value)
    ? Math.trunc(value)
    : null;
}

function parseStrictInt(raw: string): number | null {
  const trimmed = raw.trim();
  if (!/^[+-]?\d+$/.test(trimmed)) return null;
  const n = Number(trimmed);
  return Number.isSafeInteger(n) ? n : null;
}

function compareCodeUnits(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function splitLines(text: string): string[] {
  if (text.length === 0) return [];
  const lines = text.split(/\r\n|\r|\n/);
  if (lines.length > 0 && lines[lines.length - 1] === "") {
    lines.pop();
  }
  return lines;
}

function lookupMapOrRecord<V>(
  source: ReadonlyMap<string, V> | Readonly<Record<string, V>> | undefined,
  key: string,
): V | undefined {
  if (!source) return undefined;
  if (source instanceof Map) return source.get(key);
  const record = source as Readonly<Record<string, V>>;
  return Object.prototype.hasOwnProperty.call(record, key)
    ? record[key]
    : undefined;
}

// --- Enums & patterns --------------------------------------------------------

/** Lifecycle state of a member in an Antigravity native swarm. */
export type SwarmMemberStatus = "working" | "waiting" | "stopped" | "killed";

export const SwarmMemberStatus = {
  working: "working" as const,
  waiting: "waiting" as const,
  stopped: "stopped" as const,
  killed: "killed" as const,
  parse(raw?: string | null): SwarmMemberStatus {
    switch (raw?.toLowerCase()) {
      case "working":
      case "running":
      case "active":
        return "working";
      case "waiting":
        return "waiting";
      case "killed":
        return "killed";
      default:
        return "stopped";
    }
  },
};

export const parseSwarmMemberStatus = SwarmMemberStatus.parse;

const NARRATOR_NAME_PATTERN = /^narrator(-\d+)?$/;
const MONITOR_NAME_PATTERN = /^monitor(-\d+)?$/;
const DONE_PREFIX_PATTERN = /^(?:@[A-Za-z0-9_#-]+\s+)*\[done\](?:\s|$)/i;
const STALL_PREFIX_PATTERN = /^(?:@[A-Za-z0-9_#-]+\s+)*\[stall\](?:\s|$)/i;
const SHARD_GROUP_PATTERN = /^(.+)-\d+$/;
const QUOTA_ERROR_PATTERN = /RESOURCE_EXHAUSTED|429|quota|rate.?limit/i;
const PATH_SEP_PATTERN = /[/\\]/;

/** Functional role of a swarm member. */
export type SwarmMemberRole = "coordinator" | "worker" | "narrator" | "monitor";

export function isAuxiliaryRole(role: SwarmMemberRole): boolean {
  return role === "narrator" || role === "monitor";
}

export const SwarmMemberRole = {
  coordinator: "coordinator" as const,
  worker: "worker" as const,
  narrator: "narrator" as const,
  monitor: "monitor" as const,
  isAuxiliary: isAuxiliaryRole,
  parse(raw: string | null | undefined, name: string): SwarmMemberRole {
    switch (raw?.toLowerCase()) {
      case "coordinator":
        return "coordinator";
      case "narrator":
        return "narrator";
      case "monitor":
        return "monitor";
      case "worker":
        if (NARRATOR_NAME_PATTERN.test(name)) return "narrator";
        if (MONITOR_NAME_PATTERN.test(name)) return "monitor";
        return "worker";
    }
    if (name === "coordinator") return "coordinator";
    if (NARRATOR_NAME_PATTERN.test(name)) return "narrator";
    if (MONITOR_NAME_PATTERN.test(name)) return "monitor";
    return "worker";
  },
};

export const parseSwarmMemberRole = SwarmMemberRole.parse;

// --- JSON wire shapes --------------------------------------------------------

export type SwarmWorkerStepJson = {
  index: number;
  kind: string;
  title: string;
  detail?: string;
  time?: string;
  model?: string;
  toolName?: string;
  path?: string;
  target?: string;
  range?: string;
  isError?: true;
  inputTokens?: number;
  cacheReadTokens?: number;
  outputTokens?: number;
}

export type SwarmMemberJson = {
  name: string;
  conversationId: string;
  role: SwarmMemberRole;
  status: SwarmMemberStatus;
  model?: string;
  workspaceMode: string;
  channels?: string[];
  wakeMode?: string;
  waitSince: number;
  lastReadSeq: number;
  postsCount: number;
  unreadCount: number;
  stepsCount: number;
  currentActivity?: string;
  lastPostSeq?: number;
  lastPostTime?: string;
  failure?: string;
  failureIsQuota?: true;
  brief?: string;
  totalTokens?: number;
  steps?: SwarmWorkerStepJson[];
}

export type SwarmMessageJson = {
  seq: number;
  agent: string;
  text: string;
  time?: string;
  timestamp?: number;
  kind?: string;
  channel: string;
  mentions?: string[];
  channelMentions?: string[];
  isAll?: true;
}

export type SwarmChannelJson = {
  name: string;
  topic?: string;
  archived?: true;
  postCount: number;
}

export type SwarmEdgeJson = {
  from: string;
  to: string;
  directCount: number;
  viaAllCount?: number;
}

export type SwarmPlanThreadJson = {
  id: string;
  title: string;
  goal?: string;
  tasks: string[];
}

export type SwarmPlanJson = {
  goal?: { title?: string; line?: string };
  tasks?: Record<string, string>;
  threads?: SwarmPlanThreadJson[];
}

export type SwarmAttentionJson = {
  id: string;
  kind: string;
  severity: string;
  title: string;
  why?: string;
  member?: string;
  refSeq?: number;
}

export type SwarmWorkstreamJson = {
  id: string;
  title: string;
  state: string;
  owners?: string[];
  note?: string;
}

export type SwarmOverviewDataJson = {
  headline?: string;
  phase?: { label: string; index?: number; total?: number };
  attention?: SwarmAttentionJson[];
  workstreams?: SwarmWorkstreamJson[];
  milestones?: string[];
  risks?: string[];
}

export type SwarmSnapshotJson = {
  swarmId: string;
  title: string;
  brainDir?: string;
  members: SwarmMemberJson[];
  messages: SwarmMessageJson[];
  channels?: SwarmChannelJson[];
  edges: SwarmEdgeJson[];
  plan?: SwarmPlanJson;
  overview?: SwarmOverviewDataJson;
  updatedAt?: number;
}

// --- Model classes -----------------------------------------------------------

export interface SwarmMemberInit {
  name: string;
  conversationId: string;
  role: SwarmMemberRole;
  status: SwarmMemberStatus;
  model?: string | null;
  workspaceMode?: string;
  channels?: readonly string[];
  wakeMode?: string | null;
  waitSince?: number;
  lastReadSeq?: number;
  postsCount?: number;
  unreadCount?: number;
  stepsCount?: number;
  currentActivity?: string | null;
  lastPostSeq?: number | null;
  lastPostTime?: string | null;
  failure?: string | null;
  failureIsQuota?: boolean;
  brief?: string | null;
  totalTokens?: number;
  steps?: readonly SwarmWorkerStep[];
}

/** A single member (coordinator or worker) of an Antigravity swarm. */
export class SwarmMember {
  readonly name: string;
  readonly conversationId: string;
  readonly role: SwarmMemberRole;
  readonly status: SwarmMemberStatus;
  readonly model: string | null;
  readonly workspaceMode: string;
  readonly channels: readonly string[];
  readonly wakeMode: string | null;
  readonly waitSince: number;
  readonly lastReadSeq: number;
  readonly postsCount: number;
  readonly unreadCount: number;
  readonly stepsCount: number;
  readonly currentActivity: string | null;
  readonly lastPostSeq: number | null;
  readonly lastPostTime: string | null;
  readonly failure: string | null;
  readonly failureIsQuota: boolean;
  readonly brief: string | null;
  readonly totalTokens: number;
  readonly steps: readonly SwarmWorkerStep[];

  constructor(init: SwarmMemberInit) {
    this.name = init.name;
    this.conversationId = init.conversationId;
    this.role = init.role;
    this.status = init.status;
    this.model = init.model ?? null;
    this.workspaceMode = init.workspaceMode ?? "inherit";
    this.channels = init.channels ?? [];
    this.wakeMode = init.wakeMode ?? null;
    this.waitSince = init.waitSince ?? 0;
    this.lastReadSeq = init.lastReadSeq ?? 0;
    this.postsCount = init.postsCount ?? 0;
    this.unreadCount = init.unreadCount ?? 0;
    this.stepsCount = init.stepsCount ?? 0;
    this.currentActivity = init.currentActivity ?? null;
    this.lastPostSeq = init.lastPostSeq ?? null;
    this.lastPostTime = init.lastPostTime ?? null;
    this.failure = init.failure ?? null;
    this.failureIsQuota = init.failureIsQuota ?? false;
    this.brief = init.brief ?? null;
    this.totalTokens = init.totalTokens ?? 0;
    this.steps = init.steps ?? [];
  }

  get isWorking(): boolean {
    return this.status === "working";
  }

  get isKilled(): boolean {
    return this.status === "killed";
  }

  toJson(): SwarmMemberJson {
    const out: SwarmMemberJson = {
      name: this.name,
      conversationId: this.conversationId,
      role: this.role,
      status: this.status,
      workspaceMode: this.workspaceMode,
      waitSince: this.waitSince,
      lastReadSeq: this.lastReadSeq,
      postsCount: this.postsCount,
      unreadCount: this.unreadCount,
      stepsCount: this.stepsCount,
    };
    if (this.model !== null) out.model = this.model;
    if (this.channels.length > 0) out.channels = [...this.channels];
    if (this.wakeMode !== null) out.wakeMode = this.wakeMode;
    if (this.currentActivity !== null) {
      out.currentActivity = this.currentActivity;
    }
    if (this.lastPostSeq !== null) out.lastPostSeq = this.lastPostSeq;
    if (this.lastPostTime !== null) out.lastPostTime = this.lastPostTime;
    if (this.failure !== null) out.failure = this.failure;
    if (this.failureIsQuota) out.failureIsQuota = true;
    if (this.brief !== null) out.brief = this.brief;
    if (this.totalTokens > 0) out.totalTokens = this.totalTokens;
    if (this.steps.length > 0) out.steps = this.steps.map((s) => s.toJson());
    return out;
  }

  toJSON(): SwarmMemberJson {
    return this.toJson();
  }

  static fromJson(json: Record<string, unknown>): SwarmMember {
    const name = stringifyOrEmpty(json.name);
    const channels = Array.isArray(json.channels)
      ? json.channels.map((c) => (c == null ? "null" : String(c)))
      : [];
    const steps: SwarmWorkerStep[] = [];
    if (Array.isArray(json.steps)) {
      for (const raw of json.steps) {
        if (isRecord(raw)) steps.push(SwarmWorkerStep.fromJson(raw));
      }
    }
    return new SwarmMember({
      name,
      conversationId: stringifyOrEmpty(json.conversationId),
      role: SwarmMemberRole.parse(asString(json.role), name),
      status: SwarmMemberStatus.parse(asString(json.status)),
      model: asString(json.model),
      workspaceMode: asString(json.workspaceMode) ?? "inherit",
      channels,
      wakeMode: asString(json.wakeMode),
      waitSince: toInt(json.waitSince) ?? 0,
      lastReadSeq: toInt(json.lastReadSeq) ?? 0,
      postsCount: toInt(json.postsCount) ?? 0,
      unreadCount: toInt(json.unreadCount) ?? 0,
      stepsCount: toInt(json.stepsCount) ?? 0,
      currentActivity: asString(json.currentActivity),
      lastPostSeq: toInt(json.lastPostSeq),
      lastPostTime: asString(json.lastPostTime),
      failure: asString(json.failure),
      failureIsQuota: json.failureIsQuota === true,
      brief: asString(json.brief),
      totalTokens: toInt(json.totalTokens) ?? 0,
      steps,
    });
  }
}

export interface SwarmMessageInit {
  seq: number;
  agent: string;
  text: string;
  time?: string | null;
  timestamp?: Date | null;
  kind?: string | null;
  channel?: string;
  mentions?: readonly string[];
  channelMentions?: readonly string[];
  isAll?: boolean;
}

/** One post on the swarm's shared append-only message board (`board.jsonl`). */
export class SwarmMessage {
  readonly seq: number;
  readonly agent: string;
  readonly text: string;
  readonly time: string | null;
  readonly timestamp: Date | null;
  readonly kind: string | null;
  readonly channel: string;
  readonly mentions: readonly string[];
  readonly channelMentions: readonly string[];
  readonly isAll: boolean;

  constructor(init: SwarmMessageInit) {
    this.seq = init.seq;
    this.agent = init.agent;
    this.text = init.text;
    this.time = init.time ?? null;
    this.timestamp = init.timestamp ?? null;
    this.kind = init.kind ?? null;
    this.channel = init.channel ?? "main";
    this.mentions = init.mentions ?? [];
    this.channelMentions = init.channelMentions ?? [];
    this.isAll = init.isAll ?? false;
  }

  get isBrief(): boolean {
    return this.kind === "brief";
  }

  get isDone(): boolean {
    return !this.isBrief && DONE_PREFIX_PATTERN.test(this.text.trim());
  }

  get isStall(): boolean {
    return !this.isBrief && STALL_PREFIX_PATTERN.test(this.text.trim());
  }

  toJson(): SwarmMessageJson {
    const out: SwarmMessageJson = {
      seq: this.seq,
      agent: this.agent,
      text: this.text,
      channel: this.channel,
    };
    if (this.time !== null) out.time = this.time;
    if (this.timestamp !== null) out.timestamp = this.timestamp.getTime();
    if (this.kind !== null) out.kind = this.kind;
    if (this.mentions.length > 0) out.mentions = [...this.mentions];
    if (this.channelMentions.length > 0) {
      out.channelMentions = [...this.channelMentions];
    }
    if (this.isAll) out.isAll = true;
    return out;
  }

  toJSON(): SwarmMessageJson {
    return this.toJson();
  }

  static fromJson(json: Record<string, unknown>): SwarmMessage {
    const time = asString(json.time);
    const tsMs = toInt(json.timestamp);
    return new SwarmMessage({
      seq: toInt(json.seq) ?? 0,
      agent: stringifyOrEmpty(json.agent),
      text: stringifyOrEmpty(json.text),
      time,
      timestamp: tsMs !== null ? new Date(tsMs) : parseBoardTime(time),
      kind: asString(json.kind),
      channel: asString(json.channel) ?? "main",
      mentions: Array.isArray(json.mentions)
        ? json.mentions.map((m) => (m == null ? "null" : String(m)))
        : [],
      channelMentions: Array.isArray(json.channelMentions)
        ? json.channelMentions.map((c) => (c == null ? "null" : String(c)))
        : [],
      isAll: json.isAll === true,
    });
  }
}

export interface SwarmChannelInit {
  name: string;
  topic?: string | null;
  archived?: boolean;
  postCount?: number;
}

/** A named board channel when a large swarm splits into work-area channels. */
export class SwarmChannel {
  readonly name: string;
  readonly topic: string | null;
  readonly archived: boolean;
  readonly postCount: number;

  constructor(init: SwarmChannelInit) {
    this.name = init.name;
    this.topic = init.topic ?? null;
    this.archived = init.archived ?? false;
    this.postCount = init.postCount ?? 0;
  }

  toJson(): SwarmChannelJson {
    const out: SwarmChannelJson = {
      name: this.name,
      postCount: this.postCount,
    };
    if (this.topic !== null) out.topic = this.topic;
    if (this.archived) out.archived = true;
    return out;
  }

  toJSON(): SwarmChannelJson {
    return this.toJson();
  }

  static fromJson(json: Record<string, unknown>): SwarmChannel {
    return new SwarmChannel({
      name: json.name == null ? "main" : String(json.name),
      topic: asString(json.topic),
      archived: json.archived === true,
      postCount: toInt(json.postCount) ?? 0,
    });
  }
}

export interface SwarmEdgeInit {
  from: string;
  to: string;
  directCount: number;
  viaAllCount?: number;
}

/** Directed `@mention` communication edge between two swarm members. */
export class SwarmEdge {
  readonly from: string;
  readonly to: string;
  readonly directCount: number;
  readonly viaAllCount: number;

  constructor(init: SwarmEdgeInit) {
    this.from = init.from;
    this.to = init.to;
    this.directCount = init.directCount;
    this.viaAllCount = init.viaAllCount ?? 0;
  }

  get totalCount(): number {
    return this.directCount + this.viaAllCount;
  }

  toJson(): SwarmEdgeJson {
    const out: SwarmEdgeJson = {
      from: this.from,
      to: this.to,
      directCount: this.directCount,
    };
    if (this.viaAllCount > 0) out.viaAllCount = this.viaAllCount;
    return out;
  }

  toJSON(): SwarmEdgeJson {
    return this.toJson();
  }

  static fromJson(json: Record<string, unknown>): SwarmEdge {
    return new SwarmEdge({
      from: stringifyOrEmpty(json.from),
      to: stringifyOrEmpty(json.to),
      directCount: toInt(json.directCount) ?? 0,
      viaAllCount: toInt(json.viaAllCount) ?? 0,
    });
  }
}

export interface SwarmPlanThreadInit {
  id: string;
  title: string;
  goal?: string | null;
  tasks?: readonly string[];
}

/** A workstream thread in `plan.json` (written by coordinator via `swarm_pane`). */
export class SwarmPlanThread {
  readonly id: string;
  readonly title: string;
  readonly goal: string | null;
  readonly tasks: readonly string[];

  constructor(init: SwarmPlanThreadInit) {
    this.id = init.id;
    this.title = init.title;
    this.goal = init.goal ?? null;
    this.tasks = init.tasks ?? [];
  }

  toJson(): SwarmPlanThreadJson {
    const out: SwarmPlanThreadJson = {
      id: this.id,
      title: this.title,
      tasks: [...this.tasks],
    };
    if (this.goal !== null) out.goal = this.goal;
    return out;
  }

  toJSON(): SwarmPlanThreadJson {
    return this.toJson();
  }

  static fromJson(json: Record<string, unknown>): SwarmPlanThread {
    return new SwarmPlanThread({
      id: stringifyOrEmpty(json.id),
      title: stringifyOrEmpty(json.title),
      goal: asString(json.goal),
      tasks: Array.isArray(json.tasks)
        ? json.tasks.map((t) => (t == null ? "null" : String(t)))
        : [],
    });
  }
}

export interface SwarmPlanInit {
  goalTitle?: string | null;
  goalLine?: string | null;
  tasks?: Readonly<Record<string, string>>;
  threads?: readonly SwarmPlanThread[];
}

/** Coordinator-authored overview plan (`plan.json`). */
export class SwarmPlan {
  readonly goalTitle: string | null;
  readonly goalLine: string | null;
  readonly tasks: Readonly<Record<string, string>>;
  readonly threads: readonly SwarmPlanThread[];

  constructor(init: SwarmPlanInit = {}) {
    this.goalTitle = init.goalTitle ?? null;
    this.goalLine = init.goalLine ?? null;
    this.tasks = init.tasks ?? {};
    this.threads = init.threads ?? [];
  }

  toJson(): SwarmPlanJson {
    const out: SwarmPlanJson = {};
    if (this.goalTitle !== null || this.goalLine !== null) {
      const goal: { title?: string; line?: string } = {};
      if (this.goalTitle !== null) goal.title = this.goalTitle;
      if (this.goalLine !== null) goal.line = this.goalLine;
      out.goal = goal;
    }
    if (Object.keys(this.tasks).length > 0) {
      out.tasks = { ...this.tasks };
    }
    if (this.threads.length > 0) {
      out.threads = this.threads.map((t) => t.toJson());
    }
    return out;
  }

  toJSON(): SwarmPlanJson {
    return this.toJson();
  }

  static fromJson(json: Record<string, unknown>): SwarmPlan {
    const goal = isRecord(json.goal) ? json.goal : null;
    const rawTasks = isRecord(json.tasks) ? json.tasks : {};
    const tasks: Record<string, string> = {};
    for (const [k, v] of Object.entries(rawTasks)) {
      tasks[k] = v == null ? "null" : String(v);
    }
    const threads: SwarmPlanThread[] = [];
    if (Array.isArray(json.threads)) {
      for (const t of json.threads) {
        if (isRecord(t)) threads.push(SwarmPlanThread.fromJson(t));
      }
    }
    return new SwarmPlan({
      goalTitle: goal ? asString(goal.title) : null,
      goalLine: goal ? asString(goal.line) : null,
      tasks,
      threads,
    });
  }
}

export interface SwarmAttentionInit {
  id: string;
  kind: string;
  severity: string;
  title: string;
  why?: string | null;
  member?: string | null;
  refSeq?: number | null;
}

/** An attention/alert item in `view.json` or derived from member failures. */
export class SwarmAttention {
  readonly id: string;
  /** `decision | failure | review | stuck | quota | error | fyi` */
  readonly kind: string;
  /** `high | med | low` */
  readonly severity: string;
  readonly title: string;
  readonly why: string | null;
  readonly member: string | null;
  readonly refSeq: number | null;

  constructor(init: SwarmAttentionInit) {
    this.id = init.id;
    this.kind = init.kind;
    this.severity = init.severity;
    this.title = init.title;
    this.why = init.why ?? null;
    this.member = init.member ?? null;
    this.refSeq = init.refSeq ?? null;
  }

  toJson(): SwarmAttentionJson {
    const out: SwarmAttentionJson = {
      id: this.id,
      kind: this.kind,
      severity: this.severity,
      title: this.title,
    };
    if (this.why !== null) out.why = this.why;
    if (this.member !== null) out.member = this.member;
    if (this.refSeq !== null) out.refSeq = this.refSeq;
    return out;
  }

  toJSON(): SwarmAttentionJson {
    return this.toJson();
  }

  static fromJson(json: Record<string, unknown>): SwarmAttention {
    let refSeq = toInt(json.refSeq);
    let member = asString(json.member);
    if (Array.isArray(json.refs)) {
      for (const r of json.refs) {
        if (isRecord(r)) {
          if (refSeq === null) refSeq = toInt(r.seq);
          if (member === null) member = asString(r.member);
        }
      }
    }
    return new SwarmAttention({
      id: stringifyOrEmpty(json.id),
      kind: json.kind == null ? "fyi" : String(json.kind),
      severity: json.severity == null ? "med" : String(json.severity),
      title: stringifyOrEmpty(json.title),
      why: asString(json.why),
      member,
      refSeq,
    });
  }
}

export interface SwarmWorkstreamInit {
  id: string;
  title: string;
  state: string;
  owners?: readonly string[];
  note?: string | null;
}

/** A workstream item from `view.json`. */
export class SwarmWorkstream {
  readonly id: string;
  readonly title: string;
  /** `queued | active | blocked | review | done | failed` */
  readonly state: string;
  readonly owners: readonly string[];
  readonly note: string | null;

  constructor(init: SwarmWorkstreamInit) {
    this.id = init.id;
    this.title = init.title;
    this.state = init.state;
    this.owners = init.owners ?? [];
    this.note = init.note ?? null;
  }

  toJson(): SwarmWorkstreamJson {
    const out: SwarmWorkstreamJson = {
      id: this.id,
      title: this.title,
      state: this.state,
    };
    if (this.owners.length > 0) out.owners = [...this.owners];
    if (this.note !== null) out.note = this.note;
    return out;
  }

  toJSON(): SwarmWorkstreamJson {
    return this.toJson();
  }

  static fromJson(json: Record<string, unknown>): SwarmWorkstream {
    return new SwarmWorkstream({
      id: stringifyOrEmpty(json.id),
      title: stringifyOrEmpty(json.title),
      state: json.state == null ? "active" : String(json.state),
      owners: Array.isArray(json.owners)
        ? json.owners.map((o) => (o == null ? "null" : String(o)))
        : [],
      note: asString(json.note),
    });
  }
}

export interface SwarmOverviewDataInit {
  headline?: string | null;
  phaseLabel?: string | null;
  phaseIndex?: number | null;
  phaseTotal?: number | null;
  attention?: readonly SwarmAttention[];
  workstreams?: readonly SwarmWorkstream[];
  milestones?: readonly string[];
  risks?: readonly string[];
}

/** Narrator-authored structured overview (`view.json`). */
export class SwarmOverviewData {
  readonly headline: string | null;
  readonly phaseLabel: string | null;
  readonly phaseIndex: number | null;
  readonly phaseTotal: number | null;
  readonly attention: readonly SwarmAttention[];
  readonly workstreams: readonly SwarmWorkstream[];
  readonly milestones: readonly string[];
  readonly risks: readonly string[];

  constructor(init: SwarmOverviewDataInit = {}) {
    this.headline = init.headline ?? null;
    this.phaseLabel = init.phaseLabel ?? null;
    this.phaseIndex = init.phaseIndex ?? null;
    this.phaseTotal = init.phaseTotal ?? null;
    this.attention = init.attention ?? [];
    this.workstreams = init.workstreams ?? [];
    this.milestones = init.milestones ?? [];
    this.risks = init.risks ?? [];
  }

  toJson(): SwarmOverviewDataJson {
    const out: SwarmOverviewDataJson = {};
    if (this.headline !== null) out.headline = this.headline;
    if (this.phaseLabel !== null) {
      const phase: { label: string; index?: number; total?: number } = {
        label: this.phaseLabel,
      };
      if (this.phaseIndex !== null) phase.index = this.phaseIndex;
      if (this.phaseTotal !== null) phase.total = this.phaseTotal;
      out.phase = phase;
    }
    if (this.attention.length > 0) {
      out.attention = this.attention.map((a) => a.toJson());
    }
    if (this.workstreams.length > 0) {
      out.workstreams = this.workstreams.map((w) => w.toJson());
    }
    if (this.milestones.length > 0) out.milestones = [...this.milestones];
    if (this.risks.length > 0) out.risks = [...this.risks];
    return out;
  }

  toJSON(): SwarmOverviewDataJson {
    return this.toJson();
  }

  static fromJson(json: Record<string, unknown>): SwarmOverviewData {
    const phase = isRecord(json.phase) ? json.phase : null;
    const attention: SwarmAttention[] = [];
    if (Array.isArray(json.attention)) {
      for (const a of json.attention) {
        if (isRecord(a)) attention.push(SwarmAttention.fromJson(a));
      }
    }
    const workstreams: SwarmWorkstream[] = [];
    if (Array.isArray(json.workstreams)) {
      for (const w of json.workstreams) {
        if (isRecord(w)) workstreams.push(SwarmWorkstream.fromJson(w));
      }
    }
    const milestones: string[] = [];
    if (Array.isArray(json.milestones)) {
      for (const m of json.milestones) {
        if (isRecord(m) && m.text != null) milestones.push(String(m.text));
        else if (typeof m === "string") milestones.push(m);
      }
    }
    const risks: string[] = [];
    if (Array.isArray(json.risks)) {
      for (const r of json.risks) {
        if (isRecord(r) && r.text != null) risks.push(String(r.text));
        else if (typeof r === "string") risks.push(r);
      }
    }
    return new SwarmOverviewData({
      headline: asString(json.headline),
      phaseLabel: phase ? asString(phase.label) : null,
      phaseIndex: phase ? toInt(phase.index) : null,
      phaseTotal: phase ? toInt(phase.total) : null,
      attention,
      workstreams,
      milestones,
      risks,
    });
  }
}

export interface WorkerUsageEntryInit {
  stepIndex: number;
  time?: string | null;
  model?: string | null;
  inputTokens?: number;
  cacheReadTokens?: number;
  cacheWriteTokens?: number;
  outputTokens?: number;
  reasoningTokens?: number;
}

/**
 * One model call's token usage extracted from a `PLANNER_RESPONSE` line in an
 * Antigravity `transcript.jsonl`.
 */
export class WorkerUsageEntry {
  readonly stepIndex: number;
  readonly time: string | null;
  readonly model: string | null;
  readonly inputTokens: number;
  readonly cacheReadTokens: number;
  readonly cacheWriteTokens: number;
  readonly outputTokens: number;
  readonly reasoningTokens: number;

  constructor(init: WorkerUsageEntryInit) {
    this.stepIndex = init.stepIndex;
    this.time = init.time ?? null;
    this.model = init.model ?? null;
    this.inputTokens = init.inputTokens ?? 0;
    this.cacheReadTokens = init.cacheReadTokens ?? 0;
    this.cacheWriteTokens = init.cacheWriteTokens ?? 0;
    this.outputTokens = init.outputTokens ?? 0;
    this.reasoningTokens = init.reasoningTokens ?? 0;
  }

  get totalTokens(): number {
    return (
      this.inputTokens +
      this.cacheReadTokens +
      this.cacheWriteTokens +
      this.outputTokens
    );
  }
}

export interface SwarmWorkerStepInit {
  index: number;
  kind: string;
  title: string;
  detail?: string | null;
  time?: string | null;
  model?: string | null;
  toolName?: string | null;
  path?: string | null;
  target?: string | null;
  range?: string | null;
  isError?: boolean;
  inputTokens?: number;
  cacheReadTokens?: number;
  outputTokens?: number;
}

/** One step from a worker's compact `transcript.jsonl`. */
export class SwarmWorkerStep {
  readonly index: number;
  /** `thought | tool | reply | system | error` */
  readonly kind: string;
  readonly title: string;
  readonly detail: string | null;
  readonly time: string | null;
  readonly model: string | null;
  readonly toolName: string | null;
  readonly path: string | null;
  readonly target: string | null;
  readonly range: string | null;
  readonly isError: boolean;
  readonly inputTokens: number;
  readonly cacheReadTokens: number;
  readonly outputTokens: number;

  constructor(init: SwarmWorkerStepInit) {
    this.index = init.index;
    this.kind = init.kind;
    this.title = init.title;
    this.detail = init.detail ?? null;
    this.time = init.time ?? null;
    this.model = init.model ?? null;
    this.toolName = init.toolName ?? null;
    this.path = init.path ?? null;
    this.target = init.target ?? null;
    this.range = init.range ?? null;
    this.isError = init.isError ?? false;
    this.inputTokens = init.inputTokens ?? 0;
    this.cacheReadTokens = init.cacheReadTokens ?? 0;
    this.outputTokens = init.outputTokens ?? 0;
  }

  toJson(): SwarmWorkerStepJson {
    const out: SwarmWorkerStepJson = {
      index: this.index,
      kind: this.kind,
      title: this.title,
    };
    if (this.detail !== null) out.detail = this.detail;
    if (this.time !== null) out.time = this.time;
    if (this.model !== null) out.model = this.model;
    if (this.toolName !== null) out.toolName = this.toolName;
    if (this.path !== null) out.path = this.path;
    if (this.target !== null) out.target = this.target;
    if (this.range !== null) out.range = this.range;
    if (this.isError) out.isError = true;
    if (this.inputTokens > 0) out.inputTokens = this.inputTokens;
    if (this.cacheReadTokens > 0) out.cacheReadTokens = this.cacheReadTokens;
    if (this.outputTokens > 0) out.outputTokens = this.outputTokens;
    return out;
  }

  toJSON(): SwarmWorkerStepJson {
    return this.toJson();
  }

  static fromJson(json: Record<string, unknown>): SwarmWorkerStep {
    return new SwarmWorkerStep({
      index: toInt(json.index) ?? 0,
      kind: json.kind == null ? "tool" : String(json.kind),
      title: stringifyOrEmpty(json.title),
      detail: asString(json.detail),
      time: asString(json.time),
      model: asString(json.model),
      toolName: asString(json.toolName),
      path: asString(json.path),
      target: asString(json.target),
      range: asString(json.range),
      isError: json.isError === true,
      inputTokens: toInt(json.inputTokens) ?? 0,
      cacheReadTokens: toInt(json.cacheReadTokens) ?? 0,
      outputTokens: toInt(json.outputTokens) ?? 0,
    });
  }
}

export type SwarmStallKind =
  | "memberFailed"
  | "explicitStall"
  | "unansweredMention"
  | "unreadByCoordinator";

export interface SwarmStall {
  readonly kind: SwarmStallKind;
  readonly members: readonly string[];
  readonly refSeq: number | null;
  readonly unreadCount: number;
  readonly isQuota: boolean;
  readonly detail: string | null;
}

export interface SwarmSnapshotInit {
  swarmId: string;
  title: string;
  brainDir?: string | null;
  members?: readonly SwarmMember[];
  messages?: readonly SwarmMessage[];
  channels?: readonly SwarmChannel[];
  edges?: readonly SwarmEdge[];
  plan?: SwarmPlan | null;
  overview?: SwarmOverviewData | null;
  updatedAt?: Date | null;
}

/** Complete live snapshot of an Antigravity native swarm. */
export class SwarmSnapshot {
  readonly swarmId: string;
  readonly title: string;
  /** Root `brain/` directory on disk for loading worker transcripts on demand. */
  readonly brainDir: string | null;
  readonly members: readonly SwarmMember[];
  readonly messages: readonly SwarmMessage[];
  readonly channels: readonly SwarmChannel[];
  readonly edges: readonly SwarmEdge[];
  readonly plan: SwarmPlan | null;
  readonly overview: SwarmOverviewData | null;
  readonly updatedAt: Date | null;

  constructor(init: SwarmSnapshotInit) {
    this.swarmId = init.swarmId;
    this.title = init.title;
    this.brainDir = init.brainDir ?? null;
    this.members = init.members ?? [];
    this.messages = init.messages ?? [];
    this.channels = init.channels ?? [];
    this.edges = init.edges ?? [];
    this.plan = init.plan ?? null;
    this.overview = init.overview ?? null;
    this.updatedAt = init.updatedAt ?? null;
  }

  get headSeq(): number {
    return this.messages.length === 0
      ? 0
      : this.messages[this.messages.length - 1]!.seq;
  }

  /** Non-auxiliary members (coordinator + task workers) for summary counts. */
  get primaryMembers(): SwarmMember[] {
    return this.members.filter((m) => !isAuxiliaryRole(m.role));
  }

  get activeCount(): number {
    return this.primaryMembers.filter((m) => m.status === "working").length;
  }

  get waitingCount(): number {
    return this.primaryMembers.filter((m) => m.status === "waiting").length;
  }

  get killedCount(): number {
    return this.primaryMembers.filter((m) => m.status === "killed").length;
  }

  get hasActiveWorkers(): boolean {
    return this.members.some((m) => m.role !== "coordinator" && m.isWorking);
  }

  get isCompleted(): boolean {
    if (this.messages.length === 0) return false;
    let lastCoord: SwarmMessage | undefined;
    for (let i = this.messages.length - 1; i >= 0; i--) {
      if (this.messages[i]!.agent === "coordinator") {
        lastCoord = this.messages[i]!;
        break;
      }
    }
    const primary = this.primaryMembers;
    return (
      !this.hasActiveWorkers &&
      (lastCoord?.isDone === true ||
        (primary.length > 1 &&
          primary.filter((m) => m.role === "worker").every((m) => m.isKilled)))
    );
  }

  /**
   * Diagnoses whether the swarm has stalled/deadlocked with every live member
   * parked while work remains unresolved.
   */
  get stall(): SwarmStall | null {
    if (this.messages.length === 0 || this.isCompleted) return null;
    const primary = this.primaryMembers;
    const liveWorkers = primary.filter(
      (m) => m.role === "worker" && !m.isKilled,
    );
    if (liveWorkers.length === 0) return null;
    if (this.activeCount > 0 || this.hasActiveWorkers) return null;

    const coordinator =
      primary.find((m) => m.role === "coordinator" && !m.isKilled) ?? null;
    const workerByName = new Map(liveWorkers.map((w) => [w.name, w]));

    const failed = liveWorkers.filter(
      (w) => w.failure !== null && w.failure.trim().length > 0,
    );
    if (failed.length > 0) {
      const target = failed.find((w) => w.failureIsQuota) ?? failed[0]!;
      return {
        kind: "memberFailed",
        members: failed.map((w) => w.name),
        refSeq: target.lastPostSeq,
        unreadCount: 0,
        isQuota: target.failureIsQuota,
        detail: target.failure,
      };
    }

    let lastNonBrief: SwarmMessage | null = null;
    for (let i = this.messages.length - 1; i >= 0; i--) {
      if (!this.messages[i]!.isBrief) {
        lastNonBrief = this.messages[i]!;
        break;
      }
    }
    if (lastNonBrief !== null && lastNonBrief.isStall) {
      return {
        kind: "explicitStall",
        members: lastNonBrief.mentions.filter(
          (name) => name === "coordinator" || workerByName.has(name),
        ),
        refSeq: lastNonBrief.seq,
        unreadCount: 0,
        isQuota: false,
        detail: null,
      };
    }

    const coordRead = coordinator?.lastReadSeq ?? 0;
    const unreadByCoord =
      coordinator === null
        ? 0
        : this.messages.filter((m) => !m.isBrief && m.seq > coordRead).length;

    let resolvedDoneSeq = 0;
    let lastCoordNonBriefSeq = 0;
    for (const msg of this.messages) {
      if (!msg.isBrief && msg.agent === "coordinator") {
        lastCoordNonBriefSeq = msg.seq;
      }
      if (
        coordinator !== null &&
        msg.isDone &&
        msg.agent !== "coordinator" &&
        msg.mentions.includes("coordinator") &&
        coordRead >= msg.seq
      ) {
        resolvedDoneSeq = msg.seq;
      }
    }

    for (let i = this.messages.length - 1; i >= 0; i--) {
      const msg = this.messages[i]!;
      if (msg.seq <= resolvedDoneSeq) break;
      if (lastCoordNonBriefSeq > 0 && msg.seq < lastCoordNonBriefSeq) break;
      if (msg.isDone || msg.isStall) continue;
      const unanswered: string[] = [];
      for (const target of msg.mentions) {
        if (target === msg.agent) continue;
        const worker = workerByName.get(target);
        if (!worker) continue;
        if ((worker.lastPostSeq ?? 0) < msg.seq) {
          unanswered.push(worker.name);
        }
      }
      if (unanswered.length > 0) {
        unanswered.sort((a, b) => {
          const sa = workerByName.get(a)!.lastPostSeq ?? 0;
          const sb = workerByName.get(b)!.lastPostSeq ?? 0;
          return sa !== sb ? sa - sb : compareCodeUnits(a, b);
        });
        return {
          kind: "unansweredMention",
          members: unanswered,
          refSeq: msg.seq,
          unreadCount: unreadByCoord,
          isQuota: false,
          detail: null,
        };
      }
    }

    if (
      coordinator !== null &&
      unreadByCoord > 0 &&
      lastNonBrief !== null
    ) {
      return {
        kind: "unreadByCoordinator",
        members: ["coordinator"],
        refSeq: lastNonBrief.seq,
        unreadCount: unreadByCoord,
        isQuota: false,
        detail: null,
      };
    }

    return null;
  }

  get isStalled(): boolean {
    return this.stall !== null;
  }

  /** System-derived attention items from member errors/quotas/stalls, merged with view. */
  get allAttention(): SwarmAttention[] {
    const items: SwarmAttention[] = [];
    for (const m of this.members) {
      if (m.failure !== null && !m.isKilled) {
        items.push(
          new SwarmAttention({
            id: `sys-${m.name}`,
            kind: m.failureIsQuota ? "quota" : "error",
            severity: "high",
            title: m.failureIsQuota
              ? `${m.name} 额度耗尽，需切换模型`
              : `${m.name} 执行出错`,
            why: m.failure,
            member: m.name,
          }),
        );
      }
    }
    if (this.overview) {
      items.push(...this.overview.attention);
    }
    const currentStall = this.stall;
    if (
      currentStall !== null &&
      currentStall.kind !== "memberFailed" &&
      !items.some((a) => a.kind === "stuck")
    ) {
      const primary = currentStall.members[0] ?? null;
      const title =
        currentStall.kind === "unansweredMention"
          ? `蜂群停滞：@${primary} 未响应 #${currentStall.refSeq}`
          : currentStall.kind === "unreadByCoordinator"
            ? `蜂群停滞：协调者有 ${currentStall.unreadCount} 条未读消息`
            : `蜂群停滞：#${currentStall.refSeq} 报告停滞`;
      items.push(
        new SwarmAttention({
          id: "sys-stall",
          kind: "stuck",
          severity: "high",
          title,
          member: primary,
          refSeq: currentStall.refSeq,
        }),
      );
    }
    return items;
  }

  memberNamed(name: string): SwarmMember | null {
    return this.members.find((m) => m.name === name) ?? null;
  }

  /** Recomputes edges for posts up to `maxSeq` (for interactive graph replay). */
  edgesUpTo(maxSeq: number, options?: { expandAll?: boolean }): SwarmEdge[] {
    return computeSwarmEdges(
      this.messages.filter((m) => m.seq <= maxSeq),
      this.members,
      options,
    );
  }

  toJson(): SwarmSnapshotJson {
    const out: SwarmSnapshotJson = {
      swarmId: this.swarmId,
      title: this.title,
      members: this.members.map((m) => m.toJson()),
      messages: this.messages.map((m) => m.toJson()),
      edges: this.edges.map((e) => e.toJson()),
    };
    if (this.brainDir !== null) out.brainDir = this.brainDir;
    if (this.channels.length > 0) {
      out.channels = this.channels.map((c) => c.toJson());
    }
    if (this.plan !== null) out.plan = this.plan.toJson();
    if (this.overview !== null) out.overview = this.overview.toJson();
    if (this.updatedAt !== null) out.updatedAt = this.updatedAt.getTime();
    return out;
  }

  toJSON(): SwarmSnapshotJson {
    return this.toJson();
  }

  static fromJson(json: Record<string, unknown>): SwarmSnapshot {
    const members: SwarmMember[] = [];
    if (Array.isArray(json.members)) {
      for (const m of json.members) {
        if (isRecord(m)) members.push(SwarmMember.fromJson(m));
      }
    }
    const messages: SwarmMessage[] = [];
    if (Array.isArray(json.messages)) {
      for (const m of json.messages) {
        if (isRecord(m)) messages.push(SwarmMessage.fromJson(m));
      }
    }
    const channels: SwarmChannel[] = [];
    if (Array.isArray(json.channels)) {
      for (const c of json.channels) {
        if (isRecord(c)) channels.push(SwarmChannel.fromJson(c));
      }
    }
    const edges: SwarmEdge[] = [];
    if (Array.isArray(json.edges)) {
      for (const e of json.edges) {
        if (isRecord(e)) edges.push(SwarmEdge.fromJson(e));
      }
    }
    const updatedAtMs = toInt(json.updatedAt);
    return new SwarmSnapshot({
      swarmId: stringifyOrEmpty(json.swarmId),
      title: stringifyOrEmpty(json.title),
      brainDir: asString(json.brainDir),
      members,
      messages,
      channels,
      edges,
      plan: isRecord(json.plan) ? SwarmPlan.fromJson(json.plan) : null,
      overview: isRecord(json.overview)
        ? SwarmOverviewData.fromJson(json.overview)
        : null,
      updatedAt: updatedAtMs !== null ? new Date(updatedAtMs) : null,
    });
  }
}

// --- Pure parsers (used by SwarmWatcher and unit tests) ----------------------

const DART_ISO_DATE_TIME =
  /^([+-]?\d{4,6})-?(\d{2})-?(\d{2})(?:[T ](\d{2})(?::?(\d{2})(?::?(\d{2})(?:[.,](\d+))?)?)?(?:([Zz])|([+-]\d{2})(?::?(\d{2}))?)?)?$/;

/**
 * Parses a board timestamp string using the same ISO-8601 subset and
 * local-vs-UTC semantics as Dart's `DateTime.tryParse(raw.trim().replaceFirst(' ', 'T'))`.
 */
export function parseBoardTime(raw?: string | null): Date | null {
  if (raw == null) return null;
  const trimmed = raw.trim();
  if (trimmed.length === 0) return null;
  const normalized = trimmed.replace(" ", "T");
  const match = DART_ISO_DATE_TIME.exec(normalized);
  if (match === null) return null;

  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = match[4] !== undefined ? Number(match[4]) : 0;
  const minute = match[5] !== undefined ? Number(match[5]) : 0;
  const second = match[6] !== undefined ? Number(match[6]) : 0;
  const fracRaw = match[7] ?? "";
  const ms = fracRaw.length > 0 ? Number(fracRaw.slice(0, 3).padEnd(3, "0")) : 0;
  const hasUtc = match[8] !== undefined;
  const tzHourStr = match[9];
  const tzMinStr = match[10];

  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  if (hour > 24 || minute > 59 || second > 59) return null;

  let date: Date;
  if (hasUtc) {
    date = new Date(Date.UTC(year, month - 1, day, hour, minute, second, ms));
    if (year >= 0 && year < 100) date.setUTCFullYear(year);
  } else if (tzHourStr !== undefined) {
    const tzSign = tzHourStr.startsWith("-") ? -1 : 1;
    const tzHours = Math.abs(Number(tzHourStr));
    const tzMins = tzMinStr !== undefined ? Number(tzMinStr) : 0;
    const offsetMs = tzSign * (tzHours * 60 + tzMins) * 60_000;
    const utcMs =
      Date.UTC(year, month - 1, day, hour, minute, second, ms) - offsetMs;
    date = new Date(utcMs);
    if (year >= 0 && year < 100) date.setUTCFullYear(year);
  } else {
    // Match Dart: ISO-8601 without timezone (including date-only) is local time.
    date = new Date(year, month - 1, day, hour, minute, second, ms);
    if (year >= 0 && year < 100) date.setFullYear(year);
  }

  return Number.isNaN(date.getTime()) ? null : date;
}

const MENTION_PATTERN = /(?:^|[^\w-])@([A-Za-z0-9][A-Za-z0-9_-]{0,23})(?![\w-])/g;
const CHANNEL_MENTION_PATTERN =
  /(?:^|[^\w-])@#([a-z][a-z0-9-]{0,23})(?![\w-])/gi;

export interface ParsedMentions {
  mentions: string[];
  channels: string[];
  isAll: boolean;
}

/**
 * Precomputed lookup tables for extracting `@name` mentions against a fixed
 * roster without rebuilding maps/regexes per message.
 */
export class RosterMentionIndex {
  private readonly lowerToCanonical: Map<string, string>;
  private readonly groups: Map<string, string[]>;

  constructor(rosterNames: Iterable<string>) {
    this.lowerToCanonical = new Map();
    this.groups = new Map();
    for (const name of rosterNames) {
      this.lowerToCanonical.set(name.toLowerCase(), name);
      const match = SHARD_GROUP_PATTERN.exec(name);
      if (match !== null) {
        const key = match[1]!.toLowerCase();
        let list = this.groups.get(key);
        if (!list) {
          list = [];
          this.groups.set(key, list);
        }
        list.push(name);
      }
    }
  }

  parse(text: string): ParsedMentions {
    if (!text.includes("@")) {
      return { mentions: [], channels: [], isAll: false };
    }
    const mentions: string[] = [];
    const seen = new Set<string>();
    let isAll = false;
    for (const match of text.matchAll(MENTION_PATTERN)) {
      const token = match[1]!;
      const lower = token.toLowerCase();
      if (lower === "all") {
        isAll = true;
        continue;
      }
      const canonical = this.lowerToCanonical.get(lower);
      if (canonical !== undefined) {
        if (!seen.has(canonical)) {
          seen.add(canonical);
          mentions.push(canonical);
        }
      } else {
        const shards = this.groups.get(lower);
        if (shards !== undefined) {
          for (const shard of shards) {
            if (!seen.has(shard)) {
              seen.add(shard);
              mentions.push(shard);
            }
          }
        }
      }
    }
    const channels: string[] = [];
    if (text.includes("@#")) {
      const seenChannels = new Set<string>();
      for (const match of text.matchAll(CHANNEL_MENTION_PATTERN)) {
        const ch = match[1]!.toLowerCase();
        if (!seenChannels.has(ch)) {
          seenChannels.add(ch);
          channels.push(ch);
        }
      }
    }
    return { mentions, channels, isAll };
  }
}

/** Extracts `@name`, `@all`, and `@#channel` references from a board message. */
export function parseMentions(
  text: string,
  rosterNames: Iterable<string>,
): ParsedMentions {
  return new RosterMentionIndex(rosterNames).parse(text);
}

/** Computes directed communication edges between non-auxiliary swarm members. */
export function computeSwarmEdges(
  messages: readonly SwarmMessage[],
  members: readonly SwarmMember[],
  options?: { expandAll?: boolean },
): SwarmEdge[] {
  const expandAll = options?.expandAll ?? false;
  const auxNames = new Set<string>();
  const primaryNames: string[] = [];
  for (const m of members) {
    if (isAuxiliaryRole(m.role)) auxNames.add(m.name);
    else primaryNames.push(m.name);
  }

  const direct = new Map<string, number>();
  const viaAll = new Map<string, number>();
  const pairs = new Map<string, [string, string]>();

  const keyOf = (from: string, to: string): string => {
    const key = JSON.stringify([from, to]);
    if (!pairs.has(key)) pairs.set(key, [from, to]);
    return key;
  };

  for (const msg of messages) {
    if (auxNames.has(msg.agent)) continue;
    const directTargets = new Set<string>();
    for (const target of msg.mentions) {
      if (target === msg.agent || auxNames.has(target)) continue;
      if (!directTargets.has(target)) {
        directTargets.add(target);
        const key = keyOf(msg.agent, target);
        direct.set(key, (direct.get(key) ?? 0) + 1);
      }
    }
    if (msg.isAll && expandAll) {
      for (const target of primaryNames) {
        if (target === msg.agent || directTargets.has(target)) continue;
        const key = keyOf(msg.agent, target);
        viaAll.set(key, (viaAll.get(key) ?? 0) + 1);
      }
    }
  }

  const allEntries = [...pairs.entries()].sort(([, a], [, b]) => {
    const c = compareCodeUnits(a[0], b[0]);
    return c !== 0 ? c : compareCodeUnits(a[1], b[1]);
  });

  return allEntries.map(
    ([key, [from, to]]) =>
      new SwarmEdge({
        from,
        to,
        directCount: direct.get(key) ?? 0,
        viaAllCount: viaAll.get(key) ?? 0,
      }),
  );
}

export interface MemberTranscriptSummary {
  readonly stepsCount: number;
  readonly isWorking: boolean;
  readonly hasTranscript: boolean;
  /**
   * True when the transcript file was last written before the current `agy`
   * process started, so the worker cannot still be running in this process.
   */
  readonly stale: boolean;
  readonly currentActivity: string | null;
  readonly failure: string | null;
  readonly failureIsQuota: boolean;
  readonly totalTokens: number;
  readonly steps: readonly SwarmWorkerStep[];
}

export const EMPTY_TRANSCRIPT_SUMMARY: MemberTranscriptSummary = Object.freeze({
  stepsCount: 0,
  isWorking: false,
  hasTranscript: false,
  stale: false,
  currentActivity: null,
  failure: null,
  failureIsQuota: false,
  totalTokens: 0,
  steps: Object.freeze([]),
});

/**
 * Single-pass incremental parser & summarizer for a worker's `transcript.jsonl`.
 *
 * Decodes each JSONL line once, accumulates token totals and planner/step state,
 * and keeps only a bounded recent window of `SwarmWorkerStep` entries so long
 * transcripts do not grow memory without bound.
 */
export class WorkerTranscriptAccumulator {
  static readonly maxRecentSteps = 120;
  private static readonly compactThreshold =
    WorkerTranscriptAccumulator.maxRecentSteps * 2;
  static readonly maxRecentUsage = 256;
  private static readonly usageCompactThreshold =
    WorkerTranscriptAccumulator.maxRecentUsage * 2;

  private readonly steps: SwarmWorkerStep[] = [];
  private readonly pendingTools: number[] = [];
  private readonly usage: WorkerUsageEntry[] = [];
  private usageBase = 0;
  private totalStepsAdded = 0;
  private totalTokens = 0;
  private plannerSteps = 0;

  private hasLastStep = false;
  private lastType = "";
  private lastStatus = "";
  private lastHasToolCalls = false;
  private lastFailure: string | null = null;
  private lastFailureIsQuota = false;

  private hasLastPlanner = false;
  private lastPlannerCalledWait = false;
  private lastPlannerActivity: string | null = null;

  /** Usage entries extracted from committed `PLANNER_RESPONSE` lines in order. */
  get usageEntries(): readonly WorkerUsageEntry[] {
    return this.usage;
  }

  /**
   * Returns usage entries appended at or after monotonic cursor `from`,
   * plus the next cursor to pass on the following poll.
   */
  usageSince(from: number): {
    entries: WorkerUsageEntry[];
    nextCursor: number;
  } {
    const end = this.usageBase + this.usage.length;
    const clampedFrom =
      from > end ? this.usageBase : Math.max(from, this.usageBase);
    const startIdx = clampedFrom - this.usageBase;
    return {
      entries: startIdx < this.usage.length ? this.usage.slice(startIdx) : [],
      nextCursor: end,
    };
  }

  reset(): void {
    this.steps.length = 0;
    this.pendingTools.length = 0;
    this.usage.length = 0;
    this.usageBase = 0;
    this.totalStepsAdded = 0;
    this.totalTokens = 0;
    this.plannerSteps = 0;
    this.hasLastStep = false;
    this.lastType = "";
    this.lastStatus = "";
    this.lastHasToolCalls = false;
    this.lastFailure = null;
    this.lastFailureIsQuota = false;
    this.hasLastPlanner = false;
    this.lastPlannerCalledWait = false;
    this.lastPlannerActivity = null;
  }

  /** Parses and ingests all lines in `content`. */
  addContent(content: string): void {
    if (content.length === 0) return;
    for (const line of splitLines(content)) {
      this.addLine(line);
    }
  }

  /** Parses and ingests a single JSONL line; ignores blank or malformed lines. */
  addLine(line: string): void {
    const trimmed = line.trim();
    if (trimmed.length === 0) return;
    try {
      const decoded: unknown = JSON.parse(trimmed);
      if (!isRecord(decoded)) return;
      this.ingestMap(decoded);
    } catch {
      // Partial trailing line while being written.
    }
  }

  private ingestMap(map: Record<string, unknown>): void {
    const type = stringifyOrEmpty(map.type);
    const status = stringifyOrEmpty(map.status);
    this.hasLastStep = true;
    this.lastType = type;
    this.lastStatus = status;

    const calls = Array.isArray(map.tool_calls) ? map.tool_calls : [];
    this.lastHasToolCalls = calls.length > 0;

    if (type === "ERROR_MESSAGE" || status === "ERROR") {
      const failure = stringifyOrEmpty(map.content ?? map.error ?? "Turn failed");
      this.lastFailure = failure;
      this.lastFailureIsQuota = QUOTA_ERROR_PATTERN.test(failure);
    } else {
      this.lastFailure = null;
      this.lastFailureIsQuota = false;
    }

    if (type === "PLANNER_RESPONSE") {
      this.plannerSteps++;
      this.hasLastPlanner = true;
      this.lastPlannerCalledWait = calls.some(
        (c) => isRecord(c) && c.name === "swarm_wait",
      );
      const lastCall = calls.length > 0 ? calls[calls.length - 1] : undefined;
      this.lastPlannerActivity = isRecord(lastCall)
        ? describeToolCall(lastCall)
        : null;
    }

    const idx = toInt(map.step_index) ?? this.totalStepsAdded;
    const time = asString(map.created_at);
    const model = asString(map.model);
    const inputTokens = toInt(map.input_tokens) ?? 0;
    const cacheReadTokens =
      toInt(map.cache_read_tokens) ??
      toInt(map.cache_read_input_tokens) ??
      0;
    const cacheWriteTokens =
      toInt(map.cache_write_tokens) ??
      toInt(map.cache_creation_input_tokens) ??
      0;
    const outputTokens = toInt(map.output_tokens) ?? 0;
    const reasoningTokens =
      toInt(map.reasoning_tokens) ?? toInt(map.thought_tokens) ?? 0;

    switch (type) {
      case "PLANNER_RESPONSE": {
        this.pendingTools.length = 0;
        const stepTotal =
          inputTokens + cacheReadTokens + cacheWriteTokens + outputTokens;
        this.totalTokens += stepTotal;
        if (status !== "ERROR" && stepTotal > 0) {
          this.usage.push(
            new WorkerUsageEntry({
              stepIndex: idx,
              time,
              model,
              inputTokens,
              cacheReadTokens,
              cacheWriteTokens,
              outputTokens,
              reasoningTokens,
            }),
          );
          if (
            this.usage.length >
            WorkerTranscriptAccumulator.usageCompactThreshold
          ) {
            const drop =
              this.usage.length - WorkerTranscriptAccumulator.maxRecentUsage;
            this.usage.splice(0, drop);
            this.usageBase += drop;
          }
        }
        const thinking = asString(map.thinking)?.trim() ?? "";
        if (thinking.length > 0) {
          this.appendStep(
            new SwarmWorkerStep({
              index: idx,
              kind: "thought",
              title: thinking.split("\n")[0]!,
              detail: thinking,
              time,
              model,
            }),
          );
        }
        for (let i = 0; i < calls.length; i++) {
          const c = calls[i];
          if (!isRecord(c)) continue;
          const step = stepFromToolCall(c, {
            index: idx,
            time,
            model,
            // Attach turn token counts once on the first call of the batch.
            inputTokens: i === 0 ? inputTokens : 0,
            cacheReadTokens: i === 0 ? cacheReadTokens : 0,
            outputTokens: i === 0 ? outputTokens : 0,
          });
          this.pendingTools.push(this.steps.length);
          this.appendStep(step);
        }
        if (typeof map.content === "string" && map.content.trim().length > 0) {
          const trimmedText = map.content.trim();
          this.appendStep(
            new SwarmWorkerStep({
              index: idx,
              kind: "reply",
              title: trimmedText.split("\n")[0]!,
              detail: trimmedText,
              time,
              model,
              inputTokens: calls.length === 0 ? inputTokens : 0,
              cacheReadTokens: calls.length === 0 ? cacheReadTokens : 0,
              outputTokens: calls.length === 0 ? outputTokens : 0,
            }),
          );
        }
        break;
      }
      case "ERROR_MESSAGE":
        this.pendingTools.length = 0;
        this.appendStep(
          new SwarmWorkerStep({
            index: idx,
            kind: "error",
            title: "Execution error",
            detail: stringifyOrEmpty(map.content ?? map.error ?? ""),
            time,
            isError: true,
          }),
        );
        break;
      case "GENERIC": {
        const text = stringifyOrEmpty(map.content).trim();
        let targetIdx = -1;
        if (this.pendingTools.length > 0) {
          targetIdx = this.pendingTools.shift()!;
        } else if (
          this.steps.length > 0 &&
          this.steps[this.steps.length - 1]!.kind === "tool"
        ) {
          targetIdx = this.steps.length - 1;
        }
        if (targetIdx >= 0 && targetIdx < this.steps.length && text.length > 0) {
          this.steps[targetIdx] = applyGenericOutput(
            this.steps[targetIdx]!,
            text,
            status === "ERROR",
          );
        }
        break;
      }
    }
    this.compactIfNeeded();
  }

  private appendStep(step: SwarmWorkerStep): void {
    this.steps.push(step);
    this.totalStepsAdded++;
  }

  private compactIfNeeded(): void {
    if (this.steps.length <= WorkerTranscriptAccumulator.compactThreshold) {
      return;
    }
    let dropCount =
      this.steps.length - WorkerTranscriptAccumulator.maxRecentSteps;
    if (this.pendingTools.length > 0) {
      let minPending = this.pendingTools[0]!;
      for (const p of this.pendingTools) {
        if (p < minPending) minPending = p;
      }
      if (minPending < dropCount) dropCount = minPending;
    }
    if (dropCount <= 0) return;
    this.steps.splice(0, dropCount);
    for (let i = 0; i < this.pendingTools.length; i++) {
      this.pendingTools[i] = this.pendingTools[i]! - dropCount;
    }
  }

  /**
   * Creates a lightweight snapshot copy so an unterminated trailing line or
   * asynchronous background sync can run without mutating committed state.
   */
  clone(): WorkerTranscriptAccumulator {
    const copy = new WorkerTranscriptAccumulator();
    copy.totalStepsAdded = this.totalStepsAdded;
    copy.totalTokens = this.totalTokens;
    copy.plannerSteps = this.plannerSteps;
    copy.hasLastStep = this.hasLastStep;
    copy.lastType = this.lastType;
    copy.lastStatus = this.lastStatus;
    copy.lastHasToolCalls = this.lastHasToolCalls;
    copy.lastFailure = this.lastFailure;
    copy.lastFailureIsQuota = this.lastFailureIsQuota;
    copy.hasLastPlanner = this.hasLastPlanner;
    copy.lastPlannerCalledWait = this.lastPlannerCalledWait;
    copy.lastPlannerActivity = this.lastPlannerActivity;
    copy.steps.push(...this.steps);
    copy.pendingTools.push(...this.pendingTools);
    copy.usage.push(...this.usage);
    copy.usageBase = this.usageBase;
    return copy;
  }

  /**
   * Builds a `MemberTranscriptSummary`, optionally evaluating an uncommitted
   * `trailingLine` (a complete JSON line without a trailing newline yet).
   */
  buildSummary(options?: {
    stale?: boolean;
    trailingLine?: string | null;
  }): MemberTranscriptSummary {
    const stale = options?.stale ?? false;
    const trailingLine = options?.trailingLine ?? null;
    if (trailingLine !== null && trailingLine.trim().length > 0) {
      const copy = this.clone();
      copy.addLine(trailingLine);
      return copy.buildSummary({ stale });
    }
    if (this.steps.length === 0 || !this.hasLastStep) {
      return EMPTY_TRANSCRIPT_SUMMARY;
    }

    let working = !stale;
    if (this.lastFailure !== null) {
      working = false;
    } else if (
      this.lastType === "PLANNER_RESPONSE" &&
      this.lastStatus === "DONE" &&
      !this.lastHasToolCalls
    ) {
      working = false;
    } else if (
      this.hasLastPlanner &&
      this.lastPlannerCalledWait &&
      this.lastStatus === "DONE"
    ) {
      working = false;
    }

    const activity = working ? this.lastPlannerActivity : null;
    const maxRecent = WorkerTranscriptAccumulator.maxRecentSteps;
    const recentSteps =
      this.steps.length > maxRecent
        ? this.steps.slice(this.steps.length - maxRecent)
        : [...this.steps];

    return {
      stepsCount: this.plannerSteps,
      isWorking: working,
      hasTranscript: true,
      stale,
      currentActivity: activity,
      failure: this.lastFailure,
      failureIsQuota: this.lastFailureIsQuota,
      totalTokens: this.totalTokens,
      steps: recentSteps,
    };
  }
}

function applyGenericOutput(
  prev: SwarmWorkerStep,
  text: string,
  isError: boolean,
): SwarmWorkerStep {
  const cleaned = text
    .split("\n")
    .filter(
      (l) => !l.startsWith("Created At: ") && !l.startsWith("Completed At: "),
    )
    .join("\n")
    .trim();
  const preview = cleaned.length > 1200 ? `${cleaned.slice(0, 1200)}…` : cleaned;
  const keepPrevDetail =
    prev.toolName === "post_message" || prev.toolName === "send_message";
  return new SwarmWorkerStep({
    index: prev.index,
    kind: prev.kind,
    title: prev.title,
    detail: keepPrevDetail || preview.length === 0 ? prev.detail : preview,
    time: prev.time,
    model: prev.model,
    toolName: prev.toolName,
    path: prev.path,
    target: prev.target,
    range: prev.range,
    isError,
    inputTokens: prev.inputTokens,
    cacheReadTokens: prev.cacheReadTokens,
    outputTokens: prev.outputTokens,
  });
}

/**
 * Parses a member's `transcript.jsonl` into live status + activity summary.
 * When `stale` is true, the member is never reported as still working.
 */
export function summarizeWorkerTranscript(
  content: string,
  options?: { stale?: boolean },
): MemberTranscriptSummary {
  if (content.length === 0) return EMPTY_TRANSCRIPT_SUMMARY;
  const acc = new WorkerTranscriptAccumulator();
  acc.addContent(content);
  return acc.buildSummary({ stale: options?.stale ?? false });
}

function unquoteArg(v: unknown): string {
  if (v == null) return "";
  const s = String(v).trim();
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
    try {
      const decoded: unknown = JSON.parse(s);
      if (typeof decoded === "string") return decoded;
    } catch {
      // Fall through to simple strip.
    }
    return s.slice(1, s.length - 1);
  }
  return s;
}

function describeToolCall(call: Record<string, unknown>): string {
  const name = stringifyOrEmpty(call.name);
  const args = isRecord(call.args) ? call.args : {};

  if (args.toolSummary != null) {
    const s = unquoteArg(args.toolSummary);
    if (s.length > 0) return s;
  }
  switch (name) {
    case "read_file": {
      const filePath = unquoteArg(args.Path);
      const base = filePath.split("/").at(-1) ?? "";
      return base.length === 0 ? "Reading file" : `Reading ${base}`;
    }
    case "edit_file":
    case "write_file": {
      const filePath = unquoteArg(args.Path);
      const base = filePath.split("/").at(-1) ?? "";
      return base.length === 0 ? "Editing file" : `Editing ${base}`;
    }
    case "run_command": {
      const cmd = unquoteArg(args.CommandLine);
      return cmd.length === 0 ? "Running command" : `Running ${cmd}`;
    }
    case "grep_search": {
      const q = unquoteArg(args.Query);
      return q.length === 0 ? "Searching code" : `Searching ${q}`;
    }
    case "find_by_name": {
      const pat = unquoteArg(args.Pattern);
      return pat.length === 0 ? "Finding files" : `Finding ${pat}`;
    }
    case "list_dir": {
      const dir = unquoteArg(args.DirectoryPath);
      const base = dir.split("/").at(-1) ?? "";
      return base.length === 0 ? "Listing directory" : `Listing ${base}`;
    }
    case "post_message":
      return "Posting to board";
    case "read_board":
      return "Reading board";
    case "swarm_wait":
      return "Waiting on board";
    default:
      return name.length === 0 ? "Working…" : name;
  }
}

function stepFromToolCall(
  call: Record<string, unknown>,
  meta: {
    index: number;
    time: string | null;
    model: string | null;
    inputTokens?: number;
    cacheReadTokens?: number;
    outputTokens?: number;
  },
): SwarmWorkerStep {
  const name = stringifyOrEmpty(call.name);
  const args = isRecord(call.args) ? call.args : {};
  const title = describeToolCall(call);
  let filePath: string | null = null;
  let target: string | null = null;
  let range: string | null = null;
  let detail: string | null = null;

  switch (name) {
    case "read_file": {
      const rawPath = unquoteArg(args.Path);
      if (rawPath.length > 0) {
        filePath = normalizeAcpPath(rawPath);
        target = filePath.split(PATH_SEP_PATTERN).at(-1) ?? "";
      }
      const start = parseStrictInt(unquoteArg(args.StartLine));
      const end = parseStrictInt(unquoteArg(args.EndLine));
      if (start !== null) {
        range = end !== null && end >= start ? `L${start}-${end}` : `L${start}`;
      }
      break;
    }
    case "edit_file":
    case "write_file": {
      const rawPath = unquoteArg(args.Path);
      if (rawPath.length > 0) {
        filePath = normalizeAcpPath(rawPath);
        target = filePath.split(PATH_SEP_PATTERN).at(-1) ?? "";
      }
      break;
    }
    case "run_command": {
      const cmd = unquoteArg(args.CommandLine);
      if (cmd.length > 0) target = cmd;
      break;
    }
    case "grep_search": {
      const q = unquoteArg(args.Query);
      const p = unquoteArg(args.SearchPath);
      if (p.length > 0) filePath = normalizeAcpPath(p);
      target = q.length > 0 ? q : (filePath ?? p);
      break;
    }
    case "find_by_name": {
      const pat = unquoteArg(args.Pattern);
      const dir = unquoteArg(args.SearchDirectory);
      if (dir.length > 0) filePath = normalizeAcpPath(dir);
      target = pat.length > 0 ? pat : (filePath ?? dir);
      break;
    }
    case "list_dir": {
      const dir = unquoteArg(args.DirectoryPath);
      if (dir.length > 0) {
        filePath = normalizeAcpPath(dir);
        target = filePath.split(PATH_SEP_PATTERN).at(-1) ?? "";
      }
      break;
    }
    case "post_message":
    case "send_message": {
      const msg = unquoteArg(args.text ?? args.Message);
      if (msg.length > 0) {
        target = msg.split("\n")[0]!.trim();
        detail = msg;
      }
      break;
    }
  }

  return new SwarmWorkerStep({
    index: meta.index,
    kind: "tool",
    title,
    detail,
    time: meta.time,
    model: meta.model,
    toolName: name.length === 0 ? null : name,
    path: filePath,
    target,
    range,
    inputTokens: meta.inputTokens ?? 0,
    cacheReadTokens: meta.cacheReadTokens ?? 0,
    outputTokens: meta.outputTokens ?? 0,
  });
}

/**
 * Parses a member's `transcript.jsonl` into native UI steps (thoughts,
 * individual tool calls paired with their outputs, replies, and errors).
 */
export function parseWorkerTranscriptSteps(content: string): SwarmWorkerStep[] {
  const result: SwarmWorkerStep[] = [];
  const pendingTools: number[] = [];
  for (const line of splitLines(content)) {
    const trimmed = line.trim();
    if (trimmed.length === 0) continue;
    try {
      const decoded: unknown = JSON.parse(trimmed);
      if (!isRecord(decoded)) continue;
      const idx = toInt(decoded.step_index) ?? result.length;
      const type = stringifyOrEmpty(decoded.type);
      const time = asString(decoded.created_at);
      const model = asString(decoded.model);
      const inputTokens = toInt(decoded.input_tokens) ?? 0;
      const cacheReadTokens =
        toInt(decoded.cache_read_tokens) ??
        toInt(decoded.cache_read_input_tokens) ??
        0;
      const outputTokens = toInt(decoded.output_tokens) ?? 0;

      switch (type) {
        case "PLANNER_RESPONSE": {
          pendingTools.length = 0;
          const thinking = asString(decoded.thinking)?.trim() ?? "";
          if (thinking.length > 0) {
            result.push(
              new SwarmWorkerStep({
                index: idx,
                kind: "thought",
                title: thinking.split("\n")[0]!,
                detail: thinking,
                time,
                model,
              }),
            );
          }
          const calls = Array.isArray(decoded.tool_calls)
            ? decoded.tool_calls
            : [];
          for (let i = 0; i < calls.length; i++) {
            const c = calls[i];
            if (!isRecord(c)) continue;
            const step = stepFromToolCall(c, {
              index: idx,
              time,
              model,
              inputTokens: i === 0 ? inputTokens : 0,
              cacheReadTokens: i === 0 ? cacheReadTokens : 0,
              outputTokens: i === 0 ? outputTokens : 0,
            });
            pendingTools.push(result.length);
            result.push(step);
          }
          if (
            typeof decoded.content === "string" &&
            decoded.content.trim().length > 0
          ) {
            const trimmedText = decoded.content.trim();
            result.push(
              new SwarmWorkerStep({
                index: idx,
                kind: "reply",
                title: trimmedText.split("\n")[0]!,
                detail: trimmedText,
                time,
                model,
                inputTokens: calls.length === 0 ? inputTokens : 0,
                cacheReadTokens: calls.length === 0 ? cacheReadTokens : 0,
                outputTokens: calls.length === 0 ? outputTokens : 0,
              }),
            );
          }
          break;
        }
        case "ERROR_MESSAGE":
          pendingTools.length = 0;
          result.push(
            new SwarmWorkerStep({
              index: idx,
              kind: "error",
              title: "Execution error",
              detail: stringifyOrEmpty(decoded.content ?? decoded.error ?? ""),
              time,
              isError: true,
            }),
          );
          break;
        case "GENERIC": {
          const text = stringifyOrEmpty(decoded.content).trim();
          let targetIdx = -1;
          if (pendingTools.length > 0) {
            targetIdx = pendingTools.shift()!;
          } else if (
            result.length > 0 &&
            result[result.length - 1]!.kind === "tool"
          ) {
            targetIdx = result.length - 1;
          }
          if (targetIdx >= 0 && text.length > 0) {
            result[targetIdx] = applyGenericOutput(
              result[targetIdx]!,
              text,
              decoded.status === "ERROR",
            );
          }
          break;
        }
      }
    } catch {
      // Ignore partial line.
    }
  }
  return result;
}

export interface BoardChannelEntry {
  topic: string | null;
  archived: boolean;
  count: number;
}

/** Incremental parser & state holder for append-only `board.jsonl`. */
export class SwarmBoardAccumulator {
  readonly messages: SwarmMessage[] = [];
  readonly postCount = new Map<string, number>();
  readonly lastPostSeq = new Map<string, number>();
  readonly lastPostTime = new Map<string, string>();
  readonly briefs = new Map<string, string>();
  readonly channelMap = new Map<string, BoardChannelEntry>();

  reset(): void {
    this.messages.length = 0;
    this.postCount.clear();
    this.lastPostSeq.clear();
    this.lastPostTime.clear();
    this.briefs.clear();
    this.channelMap.clear();
  }

  addContent(content: string, mentionIndex: RosterMentionIndex): void {
    if (content.length === 0) return;
    for (const line of splitLines(content)) {
      this.addLine(line, mentionIndex);
    }
  }

  addLine(line: string, mentionIndex: RosterMentionIndex): void {
    this.applyLine(line, mentionIndex, false);
  }

  private applyLine(
    line: string,
    mentionIndex: RosterMentionIndex,
    recordUndo: boolean,
  ): (() => void) | null {
    const trimmed = line.trim();
    if (trimmed.length === 0) return null;
    try {
      const raw: unknown = JSON.parse(trimmed);
      if (!isRecord(raw)) return null;
      const seq = toInt(raw.seq) ?? this.messages.length + 1;
      const agent = stringifyOrEmpty(raw.agent);
      const text = stringifyOrEmpty(raw.text);
      const time = asString(raw.time);
      const kind = asString(raw.kind);
      const channel = raw.channel == null ? "main" : String(raw.channel);
      const refs = mentionIndex.parse(text);
      const msg = new SwarmMessage({
        seq,
        agent,
        text,
        time,
        timestamp: parseBoardTime(time),
        kind,
        channel,
        mentions: refs.mentions,
        channelMentions: refs.channels,
        isAll: refs.isAll,
      });
      const prevPostCount = this.postCount.get(agent);
      const prevLastPostSeq = this.lastPostSeq.get(agent);
      const prevLastPostTime = this.lastPostTime.get(agent);
      const prevChannel = this.channelMap.get(channel);
      const addedBriefs = recordUndo ? [] as string[] : null;

      this.messages.push(msg);
      this.postCount.set(agent, (prevPostCount ?? 0) + 1);
      this.lastPostSeq.set(agent, seq);
      if (time !== null) this.lastPostTime.set(agent, time);
      if (kind === "brief" && refs.mentions.length > 0) {
        for (const target of refs.mentions) {
          if (!this.briefs.has(target)) {
            this.briefs.set(target, text);
            if (addedBriefs !== null) addedBriefs.push(target);
          }
        }
      }
      this.channelMap.set(channel, {
        topic: prevChannel?.topic ?? null,
        archived: prevChannel?.archived ?? false,
        count: (prevChannel?.count ?? 0) + 1,
      });

      if (!recordUndo) return null;
      return () => {
        this.messages.pop();
        if (prevPostCount === undefined) this.postCount.delete(agent);
        else this.postCount.set(agent, prevPostCount);
        if (prevLastPostSeq === undefined) this.lastPostSeq.delete(agent);
        else this.lastPostSeq.set(agent, prevLastPostSeq);
        if (time !== null) {
          if (prevLastPostTime === undefined) this.lastPostTime.delete(agent);
          else this.lastPostTime.set(agent, prevLastPostTime);
        }
        if (addedBriefs !== null) {
          for (const target of addedBriefs) this.briefs.delete(target);
        }
        if (prevChannel === undefined) this.channelMap.delete(channel);
        else this.channelMap.set(channel, prevChannel);
      };
    } catch {
      // Ignore incomplete line.
      return null;
    }
  }

  /**
   * Temporarily applies an unterminated trailing line without cloning
   * `messages` or accumulator maps, invokes `fn` synchronously, and restores
   * committed state before returning.
   */
  withTrailingLine<T>(
    trailingLine: string | null | undefined,
    mentionIndex: RosterMentionIndex,
    fn: (board: SwarmBoardAccumulator) => T,
  ): T {
    if (trailingLine == null || trailingLine.trim().length === 0) {
      return fn(this);
    }
    const undo = this.applyLine(trailingLine, mentionIndex, true);
    try {
      return fn(this);
    } finally {
      undo?.();
    }
  }

  clone(): SwarmBoardAccumulator {
    const copy = new SwarmBoardAccumulator();
    copy.messages.push(...this.messages);
    for (const [k, v] of this.postCount) copy.postCount.set(k, v);
    for (const [k, v] of this.lastPostSeq) copy.lastPostSeq.set(k, v);
    for (const [k, v] of this.lastPostTime) copy.lastPostTime.set(k, v);
    for (const [k, v] of this.briefs) copy.briefs.set(k, v);
    for (const [k, v] of this.channelMap) copy.channelMap.set(k, { ...v });
    return copy;
  }

  cloneWithTrailingLine(
    trailingLine: string | null | undefined,
    mentionIndex: RosterMentionIndex,
  ): SwarmBoardAccumulator {
    if (trailingLine == null || trailingLine.trim().length === 0) return this;
    const copy = this.clone();
    copy.addLine(trailingLine, mentionIndex);
    return copy;
  }

  buildChannels(): SwarmChannel[] {
    const list: SwarmChannel[] = [];
    for (const [key, value] of this.channelMap.entries()) {
      list.push(
        new SwarmChannel({
          name: key,
          topic: value.topic,
          archived: value.archived,
          postCount: value.count,
        }),
      );
    }
    list.sort((a, b) => {
      if (a.name === "main" && b.name !== "main") return -1;
      if (b.name === "main" && a.name !== "main") return 1;
      return compareCodeUnits(a.name, b.name);
    });
    return list;
  }
}

export interface BuildSwarmSnapshotFromParsedOptions {
  swarmId: string;
  title: string;
  rawRoster: Readonly<Record<string, unknown>>;
  board: SwarmBoardAccumulator;
  brainDir?: string | null;
  plan?: SwarmPlan | null;
  overview?: SwarmOverviewData | null;
  transcripts?:
    | ReadonlyMap<string, MemberTranscriptSummary>
    | Readonly<Record<string, MemberTranscriptSummary>>;
  stoppedMembers?: ReadonlySet<string> | Iterable<string>;
  allowUnwrittenWorking?: boolean;
}

function statusRank(s: SwarmMemberStatus): number {
  switch (s) {
    case "working":
      return 0;
    case "waiting":
      return 1;
    case "stopped":
      return 2;
    case "killed":
      return 3;
  }
}

/**
 * Builds a `SwarmSnapshot` from already-parsed components (used by
 * `SwarmWatcher` to avoid re-decoding unchanged files).
 */
export function buildSwarmSnapshotFromParsed(
  options: BuildSwarmSnapshotFromParsedOptions,
): SwarmSnapshot {
  const {
    swarmId,
    title,
    rawRoster,
    board,
    brainDir = null,
    plan = null,
    overview = null,
    transcripts,
    allowUnwrittenWorking = true,
  } = options;
  const stoppedSet: ReadonlySet<string> =
    options.stoppedMembers instanceof Set
      ? options.stoppedMembers
      : new Set(options.stoppedMembers ?? []);

  const messages = [...board.messages];
  const headSeq = messages.length === 0 ? 0 : messages[messages.length - 1]!.seq;

  // Build sorted member list: active first, then waiting, stopped, killed;
  // coordinator first within its state group, primary before auxiliary, then
  // alphabetical (UTF-16 code units).
  const members: SwarmMember[] = [];
  for (const [key, value] of Object.entries(rawRoster)) {
    if (!isRecord(value)) continue;
    const convId = stringifyOrEmpty(value.conversation_id);
    const killed = value.killed === true || value.phase === "KILLED";
    const role = SwarmMemberRole.parse(asString(value.role), key);
    const summary = lookupMapOrRecord(transcripts, convId);
    const stoppedByUser = stoppedSet.has(key);

    let status: SwarmMemberStatus;
    if (killed) {
      status = "killed";
    } else if (stoppedByUser) {
      status = "stopped";
    } else if (summary !== undefined && summary.hasTranscript) {
      status = summary.isWorking
        ? "working"
        : summary.stale
          ? "stopped"
          : "waiting";
    } else {
      const wake = asString(value.wake_mode);
      const phase = asString(value.phase);
      if (allowUnwrittenWorking && wake === "working") {
        status = "working";
      } else if (wake === "mentions" || wake === "any" || wake === "anything") {
        status = "waiting";
      } else if (allowUnwrittenWorking && phase === "RUNNING") {
        status = "working";
      } else {
        status = "stopped";
      }
    }

    const lastRead = toInt(value.last_read_seq) ?? 0;
    const maxUnread = Math.max(0, headSeq);
    const unread = killed
      ? 0
      : Math.min(maxUnread, Math.max(0, headSeq - lastRead));
    const model = asString(
      value.applied_model ?? value.model ?? value.desired_model,
    );
    const channels = Array.isArray(value.channels)
      ? value.channels.map((c) => (c == null ? "null" : String(c)))
      : [];

    members.push(
      new SwarmMember({
        name: key,
        conversationId: convId,
        role,
        status,
        model,
        workspaceMode: asString(value.workspace_mode) ?? "inherit",
        channels,
        wakeMode: asString(value.wake_mode),
        waitSince: toInt(value.wait_since) ?? 0,
        lastReadSeq: lastRead,
        postsCount: board.postCount.get(key) ?? 0,
        unreadCount: unread,
        stepsCount: summary?.stepsCount ?? 0,
        currentActivity:
          status === "working" ? (summary?.currentActivity ?? null) : null,
        lastPostSeq: board.lastPostSeq.get(key) ?? null,
        lastPostTime: board.lastPostTime.get(key) ?? null,
        failure: summary?.failure ?? null,
        failureIsQuota: summary?.failureIsQuota ?? false,
        brief: board.briefs.get(key) ?? null,
        totalTokens: summary?.totalTokens ?? 0,
        steps: summary?.steps ?? [],
      }),
    );
  }

  members.sort((a, b) => {
    const sr = statusRank(a.status) - statusRank(b.status);
    if (sr !== 0) return sr;
    if (a.role === "coordinator" && b.role !== "coordinator") return -1;
    if (b.role === "coordinator" && a.role !== "coordinator") return 1;
    const aAux = isAuxiliaryRole(a.role);
    const bAux = isAuxiliaryRole(b.role);
    if (aAux !== bAux) return aAux ? 1 : -1;
    return compareCodeUnits(a.name, b.name);
  });

  return new SwarmSnapshot({
    swarmId,
    title: title.length === 0 ? (plan?.goalTitle ?? "Swarm") : title,
    brainDir,
    members,
    messages,
    channels: board.buildChannels(),
    edges: computeSwarmEdges(messages, members),
    plan,
    overview,
    updatedAt: new Date(),
  });
}

export interface BuildSwarmSnapshotOptions {
  swarmId: string;
  membersJson: string;
  boardJsonl: string;
  brainDir?: string | null;
  planJson?: string | null;
  viewJson?: string | null;
  transcripts?:
    | ReadonlyMap<string, MemberTranscriptSummary>
    | Readonly<Record<string, MemberTranscriptSummary>>;
  stoppedMembers?: ReadonlySet<string> | Iterable<string>;
  allowUnwrittenWorking?: boolean;
}

/**
 * Builds a `SwarmSnapshot` from raw file strings on disk (`members.json`,
 * `board.jsonl`, optional `plan.json` and `view.json`, plus per-member
 * transcript summaries).
 */
export function buildSwarmSnapshot(
  options: BuildSwarmSnapshotOptions,
): SwarmSnapshot | null {
  let parsedMembers: Record<string, unknown>;
  try {
    const raw: unknown = JSON.parse(options.membersJson);
    if (!isRecord(raw)) return null;
    parsedMembers = raw;
  } catch {
    return null;
  }

  const title = stringifyOrEmpty(parsedMembers.title).trim();
  const rawRoster = isRecord(parsedMembers.members)
    ? parsedMembers.members
    : {};
  const mentionIndex = new RosterMentionIndex(Object.keys(rawRoster));
  const board = new SwarmBoardAccumulator();
  board.addContent(options.boardJsonl, mentionIndex);

  let plan: SwarmPlan | null = null;
  if (options.planJson != null && options.planJson.trim().length > 0) {
    try {
      const p: unknown = JSON.parse(options.planJson);
      if (isRecord(p)) plan = SwarmPlan.fromJson(p);
    } catch {
      // Ignore half-written plan.json.
    }
  }

  let overview: SwarmOverviewData | null = null;
  if (options.viewJson != null && options.viewJson.trim().length > 0) {
    try {
      const v: unknown = JSON.parse(options.viewJson);
      if (isRecord(v)) overview = SwarmOverviewData.fromJson(v);
    } catch {
      // Ignore half-written view.json.
    }
  }

  return buildSwarmSnapshotFromParsed({
    swarmId: options.swarmId,
    title,
    rawRoster,
    board,
    brainDir: options.brainDir ?? null,
    plan,
    overview,
    transcripts: options.transcripts,
    stoppedMembers: options.stoppedMembers,
    allowUnwrittenWorking: options.allowUnwrittenWorking ?? true,
  });
}
