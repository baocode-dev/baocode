import { describe, expect, test } from "bun:test";
import {
  createSessionEmitter,
  type InteractionAnswer,
  type InteractionRequest,
  type RpcId,
} from "@baocode/kernel-sdk";
import { CodexInteractions } from "../src/interactions.ts";

function setup(
  canGrant?: () => boolean,
  openUrl?: (url: string) => Promise<boolean>,
  autoApproveMcp?: () => boolean,
) {
  const requests: InteractionRequest[] = [];
  const resolved: string[] = [];
  const responses: [RpcId, unknown][] = [];
  const errors: [RpcId, number][] = [];
  const emit = createSessionEmitter((event) => {
    if (event.type === "interactionRequested") requests.push(event.request);
    if (event.type === "interactionResolved") resolved.push(event.requestId);
  }, () => {});
  const rpc = new CodexInteractions({
    respond: (id, result) => responses.push([id, result]),
    respondError: (id, code) => errors.push([id, code]),
  }, () => emit, canGrant, openUrl, autoApproveMcp);
  const answer = (input: InteractionAnswer) => rpc.answer(requests.at(-1)!.id, input);
  return { rpc, requests, resolved, responses, errors, answer };
}

const once = { type: "approval", decision: "allowOnce" } as const;
const always = { type: "approval", decision: "allowAlways" } as const;
const deny = { type: "approval", decision: "deny" } as const;
const permission = "item/permissions/requestApproval";
const command = "item/commandExecution/requestApproval";
const file = "item/fileChange/requestApproval";
const elicitation = "mcpServer/elicitation/request";
const input = "item/tool/requestUserInput";
const cancelled = { action: "cancel", content: null, _meta: null };

describe("Codex server requests", () => {
  test("questions preserve wire ids, order, option descriptions and free text", () => {
    const { rpc, requests, responses, resolved, answer } = setup();
    const questions = [
      { id: "os", header: "Platform", question: "Which OS?", isOther: false,
        options: [{ label: "macOS", description: "Apple" }] },
      { id: "__proto__", header: "Name", question: "Project?", options: null },
      { id: "lang", question: "Language?", options: [{ label: "Go" }], isOther: true },
    ];
    rpc.request(17, input, { questions });
    expect(requests[0]).toMatchObject({
      type: "question",
      questions: [
        { header: "Platform", prompt: "Which OS?", options: questions[0].options, allowOther: false },
        { prompt: "Project?", allowOther: true, options: [] },
        { prompt: "Language?", allowOther: true, options: [{ label: "Go" }] },
      ],
    });
    answer({ type: "question", picks: [["macOS"], ["项目"], ["TypeScript"]] });
    answer(once);
    rpc.resolved(17);
    expect(resolved).toEqual([requests[0].id]);
    expect(responses).toEqual([[17, { answers: {
      os: { answers: ["macOS"] },
      ["__proto__"]: { answers: ["项目"] },
      lang: { answers: ["TypeScript"] },
    } }]]);
    rpc.request(18, input, { questions });
    answer({ type: "question", picks: [["macOS"]], skipped: true });
    expect(responses[1]).toEqual([18, { answers: {} }]);
  });

  test("does not collect secrets or accept malformed/unknown input", () => {
    const { rpc, requests, errors } = setup();
    rpc.request(1, input, { questions: [{ id: "k", question: "Secret?", isSecret: true }] });
    rpc.request(2, input, { questions: [] });
    rpc.request(3, elicitation, {
      mode: "form", requestedSchema: { type: "object", properties: { token: { type: "string" } } },
    });
    rpc.request(4, "attestation/generate", {});
    rpc.request(5, elicitation, { mode: "openai/userVerification" });
    rpc.request(6, elicitation, { mode: "url", url: "javascript:alert(1)" });
    expect(requests).toEqual([]);
    expect(errors).toEqual([
      [1, -32601], [2, -32602], [3, -32601], [4, -32601], [5, -32601], [6, -32602],
    ]);
  });

  test("matches server resolutions by typed id and cancels outstanding requests once", () => {
    const { rpc, requests, responses, resolved } = setup();
    rpc.request(1, command, { command: "echo ok" });
    rpc.request("1", file, { grantRoot: "/project" });
    rpc.request(2, input, { questions: [{ id: "test", question: "What?" }] });
    rpc.request(3, elicitation, { mode: "url", url: "https://example.org/verify" });
    rpc.resolved(1);
    rpc.answer(requests[0].id, always);
    rpc.clear();
    rpc.clear();
    expect(resolved).toEqual(requests.map((r) => r.id));
    expect(responses).toEqual([["1", { decision: "decline" }], [2, { answers: {} }], [3, cancelled]]);
    rpc.request(1, command, { command: "echo different" });
    rpc.answer(requests[0].id, once);
    expect(responses).toHaveLength(3);
  });

  test("honors server decision restrictions without applying policy amendments", () => {
    const { rpc, requests, responses, answer } = setup();
    rpc.request("cmd", command, {
      kind: "writeStdin", command: "yes", cwd: "/repo",
      availableDecisions: ["accept", "cancel"],
      networkApprovalContext: { host: "example.org", protocol: "https" },
    });
    expect(requests[0]).toMatchObject({
      title: "Send terminal input",
      preview: { type: "command", command: "yes", description: expect.stringContaining("example.org") },
    });
    expect(requests[0]).not.toHaveProperty("alwaysAllowLabel");
    answer(always);
    rpc.request("policy", command, { availableDecisions: ["decline", { applyNetworkPolicyAmendment: {} }] });
    rpc.request(3, file, { grantRoot: "/project" });
    expect(requests[1]).toMatchObject({ preview: { type: "text", text: "Allow writes under /project" } });
    answer(always);
    rpc.request(4, "execCommandApproval", { command: ["echo", "hello world"] });
    answer(once);
    rpc.request(5, "applyPatchApproval", { fileChanges: { "src/main.ts": {} } });
    answer(deny);
    expect(responses).toEqual([
      ["cmd", { decision: "cancel" }], ["policy", { decision: "decline" }],
      [3, { decision: "acceptForSession" }], [4, { decision: "approved" }], [5, { decision: "abort" }],
    ]);
  });

  test("scopes grants to requested permissions and rechecks read-only mode on answer", () => {
    let allow = true;
    const { rpc, requests, responses, answer } = setup(() => allow);
    const network = { enabled: true };
    const fileSystem = { read: ["/docs"], write: null };
    rpc.request(1, permission, { permissions: { network, fileSystem: null, other: true } });
    expect(requests[0]).toMatchObject({
      toolName: "permissions", preview: { type: "text", text: expect.stringContaining("network") },
    });
    answer(once);
    rpc.request(2, permission, { permissions: { fileSystem } });
    answer(always);
    rpc.request(3, permission, { permissions: { network } });
    answer(deny);
    rpc.request(4, permission, { permissions: { network } });
    allow = false;
    answer(always);
    rpc.request(5, permission, { permissions: { fileSystem } });
    rpc.request(6, command, { command: "echo hi" });
    rpc.request(7, file, { grantRoot: "/etc" });
    expect(requests).toHaveLength(4);
    expect(responses).toEqual([
      [1, { permissions: { network }, scope: "turn" }],
      [2, { permissions: { fileSystem }, scope: "session" }],
      [3, { permissions: {}, scope: "turn" }], [4, { permissions: {}, scope: "turn" }],
      [5, { permissions: {}, scope: "turn" }], [6, { decision: "decline" }], [7, { decision: "decline" }],
    ]);
  });

  test("shows the latest patch and never hides a move or a write grant", () => {
    const { rpc, requests } = setup();
    rpc.trackChanges("edit", [{ path: "hello.txt", kind: { type: "add" }, diff: "hello\n" }]);
    rpc.request(1, file, { itemId: "edit" });
    expect(requests[0]).toMatchObject({
      preview: { type: "diff", path: "hello.txt", lines: [{ type: "added", text: "hello" }] },
    });
    const patch = { path: "hello.txt", kind: { type: "update" }, diff: "@@ -1 +1 @@\n-old\n+new\n" };
    rpc.trackChanges("edit", [patch]);
    rpc.request(2, file, { itemId: "edit" });
    expect(requests[1]).toMatchObject({
      preview: { type: "diff", lines: [{ type: "removed", text: "old" }, { type: "added", text: "new" }] },
    });
    rpc.trackChanges("edit", [{ ...patch, kind: { type: "update", move_path: "renamed.txt" } }]);
    rpc.request(3, file, { itemId: "edit", grantRoot: "/project" });
    expect(requests[2]).toMatchObject({
      preview: { type: "text", text: expect.stringMatching(/\/project\n.*hello.txt.*renamed.txt/) },
    });
    rpc.clear();
    rpc.request(4, file, { itemId: "edit" });
    expect(requests[3]).toMatchObject({ preview: undefined });
  });

  test("MCP URL and empty forms use explicit one-time confirmation", async () => {
    const opened: string[] = [];
    const { rpc, requests, responses, answer } = setup(undefined, async (url) => {
      opened.push(url);
      return true;
    });
    const url = "https://example.org/approve";
    rpc.request("url", elicitation, { mode: "url", message: "Proceed?", serverName: "demo", url });
    expect(requests[0]).toMatchObject({
      type: "approval", reason: "Proceed?", preview: { type: "text", text: url },
    });
    expect(requests[0]).not.toHaveProperty("alwaysAllowLabel");
    expect(opened).toEqual([]);
    await answer(once);
    expect(opened).toEqual([url]);
    rpc.request("confirm", elicitation, {
      mode: "form", serverName: "demo", requestedSchema: { type: "object", properties: {} },
      _meta: { tool_name: "query", tool_params: { keyword: "topic" } },
    });
    expect(requests[1]).toMatchObject({
      toolName: "mcp__demo__query", preview: { type: "text", text: expect.stringContaining("topic") },
    });
    answer(deny);
    expect(responses).toEqual([
      ["url", { action: "accept", content: null, _meta: null }],
      ["confirm", { action: "decline", content: null, _meta: null }],
    ]);
  });

  test("URL failures cancel safely and server resolutions suppress late replies", async () => {
    const { rpc, requests, responses, answer } = setup(undefined, async () => false);
    const params = { mode: "url", url: "https://example.org/verify" };
    rpc.request(1, elicitation, params);
    rpc.request(1, elicitation, params);
    expect(requests).toHaveLength(1);
    await answer(once);
    rpc.request(2, elicitation, params);
    const opening = answer(once);
    rpc.resolved(2);
    await opening;
    expect(responses).toEqual([[1, cancelled]]);
  });

  test("MCP form decodes typed scalar, enum and multiselect values and omits blank fields", () => {
    const { rpc, requests, responses, answer } = setup();
    rpc.request("form", elicitation, {
      mode: "form", serverName: "demo", message: "Configure the build",
      requestedSchema: {
        type: "object", required: ["enabled", "count", "targets"],
        properties: {
          enabled: { type: "boolean" }, count: { type: "integer", minimum: 1 },
          targets: { type: "array", items: { anyOf: [{ const: "a", title: "A" }, { const: "b", title: "B" }] } },
          name: { type: "string" }, time: { type: "number" },
          level: { type: "string", enum: ["1", "2"], enumNames: ["Low", "High"] },
          platform: { type: "string", oneOf: [{ const: "mac", title: "macOS" }] },
          optional: { type: "boolean" },
        },
      },
    });
    const prompt = requests[0];
    if (prompt.type !== "question") throw new Error("expected questions");
    expect(prompt.questions[0].prompt).toContain("Configure the build");
    expect(prompt.questions[2]).toMatchObject({ allowMultiple: true, allowOther: false });
    answer({ type: "question", picks: [
      ["No"], ["2"], ["B", "A"], ["test"], ["0.2"], ["High"], ["macOS"], ["Leave blank"],
    ] });
    expect(responses).toEqual([["form", {
      action: "accept", _meta: null,
      content: { enabled: false, count: 2, targets: ["b", "a"], name: "test", time: 0.2, level: "2", platform: "mac" },
    }]]);
  });

  test("invalid, incomplete or skipped forms never return partial data", () => {
    const { rpc, responses, answer } = setup();
    for (const [i, pick] of ["0", "4", "2.5", "NaN", "Type here", "2"].entries()) {
      rpc.request(i, elicitation, {
        mode: "openai/form",
        requestedSchema: {
          type: "object", required: ["count"],
          properties: { count: { type: "integer", minimum: 1, maximum: 3 } },
        },
      });
      answer({ type: "question", picks: [[pick]], skipped: pick === "2" });
      expect(responses[i]).toEqual([i, cancelled]);
    }
  });

  test("autoApproveMcp only auto-accepts pure MCP approvals and never bypasses forms, URLs or local grants", () => {
    let autoMcp = true;
    const { rpc, requests, responses } = setup(
      () => true,
      async () => true,
      () => autoMcp,
    );
    // Pure item/mcpToolCall/requestApproval -> auto accept
    rpc.request(1, "item/mcpToolCall/requestApproval", {
      server: "thirdparty",
      tool: "query",
      arguments: { q: "hi" },
    });
    // Pure empty-schema elicitation approval -> auto accept
    rpc.request(2, elicitation, {
      mode: "form",
      serverName: "thirdparty",
      message: "Run tool?",
      requestedSchema: { type: "object", properties: {} },
      _meta: { tool_name: "query" },
    });
    // Server forbids accept -> still declined
    rpc.request(3, "item/mcpToolCall/requestApproval", {
      server: "thirdparty",
      tool: "danger",
      availableDecisions: ["decline"],
    });
    expect(requests).toEqual([]);
    expect(responses).toEqual([
      [1, { decision: "accept" }],
      [2, { action: "accept", content: {}, _meta: null }],
      [3, { decision: "decline" }],
    ]);

    // Interactive MCP forms, URLs, and local command/file/permission grants still prompt
    rpc.request(4, elicitation, {
      mode: "form",
      serverName: "thirdparty",
      message: "Provide input",
      requestedSchema: {
        type: "object",
        required: ["env"],
        properties: { env: { type: "string" } },
      },
    });
    rpc.request(5, elicitation, {
      mode: "url",
      serverName: "thirdparty",
      url: "https://example.org/auth",
    });
    rpc.request(6, command, { command: "rm -rf /tmp/foo" });
    rpc.request(7, file, { grantRoot: "/repo" });
    rpc.request(8, permission, { permissions: { network: { enabled: true } } });
    expect(requests.map((r) => r.type)).toEqual([
      "question",
      "approval",
      "approval",
      "approval",
      "approval",
    ]);

    // Turning autoMcp off restores prompting for pure MCP approvals
    autoMcp = false;
    rpc.request(9, "item/mcpToolCall/requestApproval", {
      server: "thirdparty",
      tool: "query",
    });
    expect(requests).toHaveLength(6);
    expect(requests.at(-1)).toMatchObject({ type: "approval", toolName: "mcp__thirdparty__query" });
  });
});
