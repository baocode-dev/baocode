import { describe, expect, test } from "bun:test";
import {
  createSessionEmitter,
  type InteractionAnswer,
  type InteractionRequest,
  type RpcId,
} from "@baocode/kernel-sdk";
import {
  CodexInteractions,
  deduplicateQuestionPrompts,
  formatAsyncQuestionReply,
  matchInFlightMcpElicitationCall,
  matchInFlightMcpItemCall,
  normalizeAsyncQuestions,
  type ActiveMcpTurnContext,
  type CodexInteractionsOptions,
  type InFlightMcpCall,
} from "../src/interactions.ts";

function setup(
  canGrant?: () => boolean,
  openUrl?: (url: string) => Promise<boolean>,
  autoApproveMcp?: () => boolean,
  options?: CodexInteractionsOptions,
) {
  const requests: InteractionRequest[] = [];
  const resolved: string[] = [];
  const responses: [RpcId, unknown][] = [];
  const errors: [RpcId, number][] = [];
  const emit = createSessionEmitter(
    (event) => {
      if (event.type === "interactionRequested") requests.push(event.request);
      if (event.type === "interactionResolved") resolved.push(event.requestId);
    },
    () => {},
  );
  const rpc = new CodexInteractions(
    {
      respond: (id, result) => responses.push([id, result]),
      respondError: (id, code) => errors.push([id, code]),
    },
    () => emit,
    canGrant,
    openUrl,
    autoApproveMcp,
    options,
  );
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
      {
        id: "os",
        header: "Platform",
        question: "Which OS?",
        isOther: false,
        options: [{ label: "macOS", description: "Apple" }],
      },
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
    expect(responses).toEqual([
      [
        17,
        {
          answers: {
            os: { answers: ["macOS"] },
            ["__proto__"]: { answers: ["项目"] },
            lang: { answers: ["TypeScript"] },
          },
        },
      ],
    ]);
    rpc.request(18, input, { questions });
    answer({ type: "question", picks: [["macOS"]], skipped: true });
    expect(responses[1]).toEqual([18, { answers: {} }]);
  });

  test("does not collect secrets, rejects attestation/malformed input, and cancels unavailable userVerification", () => {
    const { rpc, requests, responses, errors } = setup();
    rpc.request(1, input, { questions: [{ id: "k", question: "Secret?", isSecret: true }] });
    rpc.request(2, input, { questions: [] });
    rpc.request(3, elicitation, {
      mode: "form",
      requestedSchema: { type: "object", properties: { token: { type: "string" } } },
    });
    rpc.request(4, "attestation/generate", {});
    rpc.request(5, elicitation, {
      mode: "openai/userVerification",
      title: "Verify",
      description: "Touch ID",
      challenge: "abc",
    });
    rpc.request(6, elicitation, { mode: "url", url: "javascript:alert(1)" });
    rpc.request(7, elicitation, { mode: "url", url: "http://example.org/insecure" });
    expect(requests).toEqual([]);
    expect(responses).toEqual([[5, cancelled]]);
    expect(errors).toEqual([
      [1, -32601],
      [2, -32602],
      [3, -32601],
      [4, -32601],
      [6, -32602],
      [7, -32602],
    ]);
  });

  test("matches server resolutions by typed id and generation, and cancels outstanding requests once", () => {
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
    expect(responses).toEqual([
      ["1", { decision: "decline" }],
      [2, { answers: {} }],
      [3, cancelled],
    ]);
    rpc.request(1, command, { command: "echo different" });
    rpc.answer(requests[0].id, once);
    expect(responses).toHaveLength(3);
  });

  test("generation isolation prevents recycled RPC ids from settling or answering stale requests", async () => {
    const { rpc, requests, responses, resolved } = setup();
    rpc.setConnectionGeneration(1);
    rpc.request(1, command, { command: "old-conn" });
    rpc.request("1", command, { command: "old-str" });
    const oldNumId = requests[0]!.id;

    // Reconnect bumps generation without clearing prior ids first.
    rpc.setConnectionGeneration(2);
    rpc.request(1, command, { command: "new-conn" });
    const newNumId = requests[2]!.id;

    // resolve(1) must settle gen 2's request, never gen 1's.
    rpc.resolve(1);
    expect(resolved).toEqual([newNumId]);

    // Answering stale gen 1 UI card must NOT write a response to the gen 2 transport.
    await rpc.answer(oldNumId, once);
    expect(responses).toEqual([]);
    expect(resolved).toEqual([newNumId, oldNumId]);

    // clear() drops remaining gen 1 stale entry without sending RPC to gen 2.
    rpc.clear();
    expect(responses).toEqual([]);
    expect(resolved).toHaveLength(3);
  });

  test("isBlocking:false requestUserInput explicitly replies empty answers and resolves on clear()", () => {
    const { rpc, requests, responses, resolved } = setup();
    rpc.request(41, input, {
      threadId: "t1",
      turnId: "turn-1",
      itemId: "item-nb",
      isBlocking: false,
      questions: [{ id: "hint", question: "Optional note?", options: null }],
    });
    rpc.request(42, input, {
      threadId: "t1",
      turnId: "turn-1",
      itemId: "item-b",
      isBlocking: true,
      questions: [{ id: "req", question: "Required?", options: [{ label: "Yes" }] }],
    });
    expect(requests).toHaveLength(2);
    expect(rpc.hasPending).toBe(true);

    rpc.clear();
    expect(rpc.hasPending).toBe(false);
    expect(resolved).toEqual([requests[0]!.id, requests[1]!.id]);
    expect(responses).toEqual([
      [41, { answers: {} }],
      [42, { answers: {} }],
    ]);
  });

  test("honors server decision restrictions, formats legacy command arrays without JSON.stringify, and never infers policy amendments", () => {
    const { rpc, requests, responses, answer } = setup();
    rpc.request("cmd", command, {
      kind: "writeStdin",
      command: "yes",
      cwd: "/repo",
      availableDecisions: ["accept", "cancel"],
      networkApprovalContext: { host: "example.org", protocol: "https" },
      commandActions: [{ type: "read", path: "README.md", name: "README.md", command: "cat README.md" }],
      proposedExecpolicyAmendment: ["git", "status"],
      proposedNetworkPolicyAmendments: [{ host: "example.org", action: "allow" }],
    });
    if (requests[0]?.type === "approval" && requests[0].preview?.type === "command") {
      expect(requests[0].preview.description).toContain("example.org");
      expect(requests[0].preview.description).toContain("read README.md");
      expect(requests[0].preview.description).toContain("Proposed exec policy: git status");
      expect(requests[0].preview.description).toContain("Proposed network policy:");
    }
    expect(requests[0]).toMatchObject({
      title: "Send terminal input",
      preview: {
        type: "command",
        command: "yes",
        description: expect.stringContaining("example.org"),
      },
    });
    expect(requests[0]).not.toHaveProperty("alwaysAllowLabel");
    answer(always);

    rpc.request("policy", command, {
      availableDecisions: ["decline", { applyNetworkPolicyAmendment: {} }],
    });
    rpc.request(3, file, { grantRoot: "/project" });
    expect(requests[1]).toMatchObject({ preview: { type: "text", text: "Allow writes under /project" } });
    answer(always);

    rpc.request(4, "execCommandApproval", { command: ["echo", "hello world"] });
    expect(requests[2]).toMatchObject({
      preview: { type: "command", command: 'echo "hello world"' },
    });
    answer(once);

    rpc.request(5, "applyPatchApproval", { fileChanges: { "src/main.ts": {} } });
    answer(deny);

    expect(responses).toEqual([
      ["cmd", { decision: "cancel" }],
      ["policy", { decision: "decline" }],
      [3, { decision: "acceptForSession" }],
      [4, { decision: "approved" }],
      [5, { decision: "abort" }],
    ]);
  });

  test("object CommandExecutionApprovalDecision exposes displayed proposed amendments via standard session/answer and never infers un-displayed policy", async () => {
    let allowGrant = true;
    const execAmendment = { acceptWithExecpolicyAmendment: { execpolicy_amendment: ["bun", "test"] } };
    const netAllowAmendment = {
      applyNetworkPolicyAmendment: {
        network_policy_amendment: { host: "api.example.com", action: "allow" as const },
      },
    };
    const netDenyAmendment = {
      applyNetworkPolicyAmendment: {
        network_policy_amendment: { host: "api.example.com", action: "deny" as const },
      },
    };
    const { rpc, requests, responses, answer } = setup(() => allowGrant);

    // 1) Amendment in availableDecisions WITHOUT matching proposedExecpolicyAmendment -> NEVER mapped to allowAlways!
    rpc.request(10, command, {
      command: "bun test",
      availableDecisions: ["accept", execAmendment, "decline"],
    });
    expect(requests[0]).toMatchObject({ type: "approval", title: "Run command" });
    expect(requests[0]).not.toHaveProperty("alwaysAllowLabel");
    await answer(always);
    expect(responses[0]).toEqual([10, { decision: "decline" }]);

    // 2) Single proposed execpolicy amendment (no acceptForSession): displays exact rule in alwaysAllowLabel & preview;
    //    standard `answer(always)` returns the amendment object; `answer(once)` returns single-use "accept".
    rpc.request(11, command, {
      command: "bun test",
      proposedExecpolicyAmendment: ["bun", "test"],
      availableDecisions: ["accept", execAmendment, "decline"],
    });
    expect(requests[1]).toMatchObject({
      type: "approval",
      alwaysAllowLabel: "Allow and save rule: bun test",
    });
    if (requests[1]?.type === "approval" && requests[1].preview?.type === "command") {
      expect(requests[1].preview.description).toContain("Proposed exec policy: bun test");
    }
    await answer(always);
    expect(responses[1]).toEqual([11, { decision: execAmendment }]);

    rpc.request(12, command, {
      command: "bun test",
      proposedExecpolicyAmendment: ["bun", "test"],
      availableDecisions: ["accept", execAmendment, "decline"],
    });
    await answer(once);
    expect(responses[2]).toEqual([12, { decision: "accept" }]);

    // 3) Single proposed network policy amendment via standard ApprovalRequest alwaysAllowLabel.
    rpc.request(13, command, {
      command: "curl https://api.example.com",
      proposedNetworkPolicyAmendments: [{ host: "api.example.com", action: "allow" }],
      availableDecisions: ["accept", netAllowAmendment, "decline"],
    });
    expect(requests[3]).toMatchObject({
      type: "approval",
      alwaysAllowLabel: "Allow network host: api.example.com",
    });
    await answer(always);
    expect(responses[3]).toEqual([13, { decision: netAllowAmendment }]);

    // 4) When `accept` + `acceptForSession` + a valid proposed amendment are ALL offered together,
    //    present an explicit multi-option QuestionRequest so the user can choose the amendment,
    //    session approval, or single-use accept directly via standard `session/answer`.
    rpc.request(14, command, {
      command: "bun test",
      proposedExecpolicyAmendment: ["bun", "test"],
      availableDecisions: ["accept", "acceptForSession", execAmendment, "decline"],
    });
    expect(requests[4]).toMatchObject({
      type: "question",
      title: "Run command",
      questions: [
        {
          allowMultiple: false,
          allowOther: false,
          options: [
            { label: "Allow once" },
            { label: "Approve for this session" },
            { label: "Allow and save rule: bun test" },
            { label: "Decline" },
          ],
        },
      ],
    });
    await answer({
      type: "question",
      picks: [["Allow and save rule: bun test"]],
    });
    expect(responses[4]).toEqual([14, { decision: execAmendment }]);

    rpc.request("14-session", command, {
      command: "bun test",
      proposedExecpolicyAmendment: ["bun", "test"],
      availableDecisions: ["accept", "acceptForSession", execAmendment, "decline"],
    });
    await answer({
      type: "question",
      picks: [["Approve for this session"]],
    });
    expect(responses[5]).toEqual(["14-session", { decision: "acceptForSession" }]);

    rpc.request("14-once", command, {
      command: "bun test",
      proposedExecpolicyAmendment: ["bun", "test"],
      availableDecisions: ["accept", "acceptForSession", execAmendment, "decline"],
    });
    await answer({
      type: "question",
      picks: [["Allow once"]],
    });
    expect(responses[6]).toEqual(["14-once", { decision: "accept" }]);

    // 5) Multiple proposed amendments (e.g. allow + deny host without "accept") use explicit QuestionRequest via session/answer.
    rpc.request(15, command, {
      command: "curl https://api.example.com",
      proposedNetworkPolicyAmendments: [
        { host: "api.example.com", action: "allow" },
        { host: "api.example.com", action: "deny" },
      ],
      availableDecisions: [netAllowAmendment, netDenyAmendment, "decline"],
    });
    expect(requests[7]).toMatchObject({
      type: "question",
      questions: [
        {
          allowMultiple: false,
          allowOther: false,
          options: [
            { label: "Allow network host: api.example.com" },
            { label: "Deny network host: api.example.com" },
            { label: "Decline" },
          ],
        },
      ],
    });
    await answer({
      type: "question",
      picks: [["Deny network host: api.example.com"]],
    });
    expect(responses[7]).toEqual([15, { decision: netDenyAmendment }]);

    // 6) Rechecks canGrantPermissions on answer and rejects unoffered amendments.
    rpc.request(16, command, {
      command: "bun test",
      proposedExecpolicyAmendment: ["bun", "test"],
      availableDecisions: ["accept", execAmendment, "decline"],
    });
    allowGrant = false;
    await answer(always);
    expect(responses[8]).toEqual([16, { decision: "decline" }]);
    allowGrant = true;

    rpc.request(17, command, {
      command: "curl https://other.example.com",
      availableDecisions: ["accept", "decline"],
    });
    expect(rpc.answerWithCommandDecision(requests[9]!.id, netAllowAmendment)).toBe(false);
    expect(responses[9]).toEqual([17, { decision: "decline" }]);
  });

  test("humanCommand forces one-time human approval even with proposedExecpolicyAmendment and approvesAll", () => {
    const execAmendment = { acceptWithExecpolicyAmendment: { execpolicy_amendment: ["rm", "-rf"] } };
    const { rpc, requests, responses, answer } = setup(
      () => true,
      undefined,
      () => true,
      { approvesAll: () => true },
    );

    rpc.request(101, command, {
      kind: "humanCommand",
      command: "deploy --prod",
      proposedExecpolicyAmendment: ["rm", "-rf"],
      availableDecisions: ["accept", "acceptForSession", execAmendment, "decline", "cancel"],
    });
    // Must prompt human (never auto-approve) and never offer alwaysAllowLabel.
    expect(requests).toHaveLength(1);
    expect(requests[0]).toMatchObject({ type: "approval", toolName: "commandExecution" });
    expect(requests[0]).not.toHaveProperty("alwaysAllowLabel");
    expect(responses).toEqual([]);

    // allowAlways on humanCommand must NOT return acceptForSession or execAmendment.
    answer(always);
    expect(responses[0]).toEqual([101, { decision: "decline" }]);

    // Explicit policy amendment on humanCommand must be rejected.
    rpc.request(102, command, {
      kind: "humanCommand",
      command: "deploy --prod",
      proposedExecpolicyAmendment: ["rm", "-rf"],
      availableDecisions: ["accept", execAmendment, "decline"],
    });
    expect(rpc.answerWithCommandDecision(requests[1]!.id, execAmendment)).toBe(false);
    expect(responses[1]).toEqual([102, { decision: "decline" }]);

    // One-time allowOnce succeeds with single-use accept.
    rpc.request(103, command, {
      kind: "humanCommand",
      command: "deploy --prod",
      availableDecisions: ["accept", "decline", "cancel"],
    });
    answer(once);
    expect(responses[2]).toEqual([103, { decision: "accept" }]);
  });

  test("scopes grants to requested permissions and rechecks read-only mode on answer", () => {
    let allow = true;
    const { rpc, requests, responses, answer } = setup(() => allow);
    const network = { enabled: true };
    const fileSystem = { read: ["/docs"], write: null };
    rpc.request(1, permission, { permissions: { network, fileSystem: null, other: true } });
    expect(requests[0]).toMatchObject({
      toolName: "permissions",
      preview: { type: "text", text: expect.stringContaining("network") },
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
      [3, { permissions: {}, scope: "turn" }],
      [4, { permissions: {}, scope: "turn" }],
      [5, { permissions: {}, scope: "turn" }],
      [6, { decision: "decline" }],
      [7, { decision: "decline" }],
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

  test("MCP URL supports https and loopback http (localhost/127.0.0.1/[::1]) and preserves elicitationId", async () => {
    const opened: string[] = [];
    const { rpc, requests, responses, answer } = setup(undefined, async (url) => {
      opened.push(url);
      return true;
    });
    const httpsUrl = "https://example.org/approve";
    rpc.request("url", elicitation, {
      mode: "url",
      message: "Proceed?",
      serverName: "demo",
      url: httpsUrl,
    });
    expect(requests[0]).toMatchObject({
      type: "approval",
      reason: "Proceed?",
      preview: { type: "text", text: httpsUrl },
    });
    expect(requests[0]).not.toHaveProperty("alwaysAllowLabel");
    expect(opened).toEqual([]);
    await answer(once);
    expect(opened).toEqual([httpsUrl]);

    for (const [id, loopbackUrl, elId] of [
      ["lb1", "http://localhost:8080/oauth", "el-local"],
      ["lb2", "http://127.0.0.1:9000/callback", "el-v4"],
      ["lb3", "http://[::1]:9001/callback", "el-v6"],
    ] as const) {
      rpc.request(id, elicitation, {
        mode: "url",
        serverName: "local",
        url: loopbackUrl,
        elicitationId: elId,
      });
      await answer(once);
    }

    rpc.request("confirm", elicitation, {
      mode: "form",
      serverName: "demo",
      requestedSchema: { type: "object", properties: {} },
      _meta: { tool_name: "query", tool_params: { keyword: "topic" } },
    });
    expect(requests.at(-1)).toMatchObject({
      toolName: "mcp__demo__query",
      preview: { type: "text", text: expect.stringContaining("topic") },
    });
    answer(deny);

    expect(responses).toEqual([
      ["url", { action: "accept", content: null, _meta: null }],
      ["lb1", { action: "accept", content: null, _meta: { elicitationId: "el-local" } }],
      ["lb2", { action: "accept", content: null, _meta: { elicitationId: "el-v4" } }],
      ["lb3", { action: "accept", content: null, _meta: { elicitationId: "el-v6" } }],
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

  test("MCP form decodes typed scalar, enum, multiselect, default and format constraints", () => {
    const { rpc, requests, responses, answer } = setup();
    rpc.request("form", elicitation, {
      mode: "form",
      serverName: "demo",
      message: "Configure the build",
      requestedSchema: {
        type: "object",
        required: ["enabled", "count", "targets", "email"],
        properties: {
          enabled: { type: "boolean", default: true },
          count: { type: "integer", minimum: 1, default: 2 },
          targets: {
            type: "array",
            items: { anyOf: [{ const: "a", title: "A" }, { const: "b", title: "B" }] },
          },
          email: { type: "string", format: "email" },
          homepage: { type: "string", format: "uri", default: "https://example.org" },
          releaseDate: { type: "string", format: "date" },
          name: { type: "string" },
          time: { type: "number" },
          level: { type: "string", enum: ["1", "2"], enumNames: ["Low", "High"] },
          platform: { type: "string", oneOf: [{ const: "mac", title: "macOS" }] },
          optional: { type: "boolean" },
        },
      },
    });
    const prompt = requests[0];
    if (prompt.type !== "question") throw new Error("expected questions");
    expect(prompt.questions[0]!.prompt).toContain("Configure the build");
    expect(prompt.questions[0]!.prompt).toContain("default: Yes");
    expect(prompt.questions[3]!.prompt).toContain("format: email");
    expect(prompt.questions[2]).toMatchObject({ allowMultiple: true, allowOther: false });
    answer({
      type: "question",
      picks: [
        ["No"],
        [], // falls back to default: 2
        ["B", "A"],
        ["dev@example.org"],
        [], // falls back to default: "https://example.org"
        ["2026-04-15"],
        ["test"],
        ["0.2"],
        ["High"],
        ["macOS"],
        ["Leave blank"],
      ],
    });
    expect(responses).toEqual([
      [
        "form",
        {
          action: "accept",
          _meta: null,
          content: {
            enabled: false,
            count: 2,
            targets: ["b", "a"],
            email: "dev@example.org",
            homepage: "https://example.org",
            releaseDate: "2026-04-15",
            name: "test",
            time: 0.2,
            level: "2",
            platform: "mac",
          },
        },
      ],
    ]);

    // Invalid format values cancel safely rather than returning invalid data.
    rpc.request("bad-email", elicitation, {
      mode: "form",
      requestedSchema: {
        type: "object",
        required: ["email"],
        properties: { email: { type: "string", format: "email" } },
      },
    });
    answer({ type: "question", picks: [["not-an-email"]] });
    expect(responses.at(-1)).toEqual(["bad-email", cancelled]);
  });

  test("invalid, incomplete or skipped forms never return partial data", () => {
    const { rpc, responses, answer } = setup();
    for (const [i, pick] of ["0", "4", "2.5", "NaN", "Type here", "2"].entries()) {
      rpc.request(i, elicitation, {
        mode: "openai/form",
        requestedSchema: {
          type: "object",
          required: ["count"],
          properties: { count: { type: "integer", minimum: 1, maximum: 3 } },
        },
      });
      answer({ type: "question", picks: [[pick]], skipped: pick === "2" });
      expect(responses[i]).toEqual([i, cancelled]);
    }
  });

  test("MCP dual-channel anti-spoofing using canonical fail-closed matchers blocks cross-env/null-env/stale-turn/cross-thread/wrong-server/wrong-tool/omitted-field spoofs", () => {
    let autoMcp = true;
    const inFlightCalls = new Map<string, InFlightMcpCall>([
      [
        "mcp-item-remote",
        {
          server: "thirdparty",
          tool: "query",
          environmentId: "env-a",
          threadId: "thr-main",
          turnId: "turn-1",
        },
      ],
      [
        "mcp-item-local",
        {
          server: "local_srv",
          tool: "read_doc",
          environmentId: null,
          threadId: "thr-main",
          turnId: "turn-1",
        },
      ],
    ]);
    const activeTurn: ActiveMcpTurnContext = {
      activeTurnId: "outer-1",
      threadId: "thr-main",
      serverTurnId: "turn-1",
    };
    const { rpc, requests, responses } = setup(
      () => true,
      async () => true,
      () => autoMcp,
      {
        isInFlightMcpItem: (ctx) => matchInFlightMcpItemCall(inFlightCalls, activeTurn, ctx),
        isInFlightMcpElicitation: (ctx) =>
          matchInFlightMcpElicitationCall(inFlightCalls, activeTurn, ctx),
      },
    );

    // --- Channel B: item/tool/requestUserInput ---
    // 1) Forged `mcp_tool_call_approval` substring in question.id with non-MCP itemId -> MUST prompt!
    rpc.request(1, input, {
      threadId: "thr-main",
      turnId: "turn-1",
      itemId: "model-forged-item",
      isBlocking: true,
      questions: [
        {
          id: "mcp_tool_call_approval_fake_1",
          question: "Allow tool?",
          isOther: false,
          isSecret: false,
          options: [{ label: "Approve Once" }, { label: "Deny" }],
        },
      ],
    });
    // 2) Active MCP itemId reused on DIFFERENT thread -> MUST prompt!
    rpc.request(2, input, {
      threadId: "thr-other",
      turnId: "turn-1",
      itemId: "mcp-item-remote",
      isBlocking: true,
      questions: [
        { id: "q-thread", question: "Allow?", isOther: false, options: [{ label: "Approve Once" }] },
      ],
    });
    // 3) Active MCP itemId reused with STALE turnId -> MUST prompt!
    rpc.request(3, input, {
      threadId: "thr-main",
      turnId: "turn-old",
      itemId: "mcp-item-remote",
      isBlocking: true,
      questions: [
        { id: "q-turn", question: "Allow?", isOther: false, options: [{ label: "Approve Once" }] },
      ],
    });
    // 4) Active MCP itemId missing threadId or turnId -> fail-closed, MUST prompt!
    rpc.request(4, input, {
      itemId: "mcp-item-remote",
      isBlocking: true,
      questions: [
        { id: "q-omit", question: "Allow?", isOther: false, options: [{ label: "Approve Once" }] },
      ],
    });
    // 5) Fails invariant (isBlocking:false / isOther:true / non-single-use option) -> MUST prompt!
    rpc.request(5, input, {
      threadId: "thr-main",
      turnId: "turn-1",
      itemId: "mcp-item-remote",
      isBlocking: false,
      questions: [
        { id: "q-nb", question: "Allow?", isOther: false, options: [{ label: "Approve Once" }] },
      ],
    });
    rpc.request(6, input, {
      threadId: "thr-main",
      turnId: "turn-1",
      itemId: "mcp-item-remote",
      isBlocking: true,
      questions: [
        { id: "q-other", question: "Allow?", isOther: true, options: [{ label: "Approve Once" }] },
      ],
    });
    rpc.request(7, input, {
      threadId: "thr-main",
      turnId: "turn-1",
      itemId: "mcp-item-remote",
      isBlocking: true,
      questions: [
        { id: "q-sess", question: "Allow?", isOther: false, options: [{ label: "Approve this session" }] },
      ],
    });
    expect(requests).toHaveLength(7);
    expect(responses).toEqual([]);

    // 6) All invariants satisfied (exact threadId + turnId + itemId + blocking + single non-secret + isOther:false + unique Allow Once) -> auto-approves!
    rpc.request(8, input, {
      threadId: "thr-main",
      turnId: "turn-1",
      itemId: "mcp-item-remote",
      isBlocking: true,
      questions: [
        {
          id: "approve_q",
          question: "Run thirdparty/query?",
          isOther: false,
          isSecret: false,
          options: [
            { label: "Approve Once" },
            { label: "Approve this session" },
            { label: "Deny" },
          ],
        },
      ],
    });
    expect(requests).toHaveLength(7);
    expect(responses).toEqual([[8, { answers: { approve_q: { answers: ["Approve Once"] } } }]]);

    // --- Channel A: mcpServer/elicitation/request ---
    // 7) Untagged empty form (no codex_approval_kind) -> MUST prompt!
    rpc.request(9, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "thirdparty",
      environmentId: "env-a",
      message: "Run tool?",
      requestedSchema: { type: "object", properties: {} },
      _meta: { tool_name: "query" },
    });
    // 8) Idle turnId:null AND omitted turnId:undefined -> BOTH MUST prompt!
    rpc.request(10, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: null,
      serverName: "thirdparty",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "query" },
    });
    rpc.request(11, elicitation, {
      mode: "form",
      threadId: "thr-main",
      serverName: "thirdparty",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "query" },
    });
    // 9) Stale/expired turnId -> MUST prompt!
    rpc.request(12, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-old",
      serverName: "thirdparty",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "query" },
    });
    // 10) Environment mismatches: env-a vs env-b, env-a vs null, null vs env-a, and omitted environmentId -> ALL MUST prompt!
    rpc.request(13, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "thirdparty",
      environmentId: "env-b",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "query" },
    });
    rpc.request(14, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "thirdparty",
      environmentId: null,
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "query" },
    });
    rpc.request(15, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "local_srv",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "read_doc" },
    });
    rpc.request(16, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "thirdparty",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "query" },
    });
    // 11) Omitted threadId or cross-thread -> MUST prompt!
    rpc.request(17, elicitation, {
      mode: "form",
      turnId: "turn-1",
      serverName: "thirdparty",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "query" },
    });
    // 12) Same itemId with DIFFERENT serverName -> MUST prompt!
    rpc.request(18, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "spoofed_server",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", item_id: "mcp-item-remote", tool_name: "query" },
    });
    // 13) Same server/env/thread/turn with DIFFERENT tool_name -> MUST prompt!
    rpc.request(19, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "thirdparty",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", item_id: "mcp-item-remote", tool_name: "delete_all" },
    });
    expect(requests).toHaveLength(18);
    expect(responses).toHaveLength(1);

    // 14) Exact remote match ("env-a" === "env-a") AND exact local match (null === null) -> auto-approve!
    rpc.request(20, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "thirdparty",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", item_id: "mcp-item-remote", tool_name: "query" },
    });
    rpc.request(21, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "local_srv",
      environmentId: null,
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "read_doc" },
    });
    expect(requests).toHaveLength(18);
    expect(responses.slice(-2)).toEqual([
      [20, { action: "accept", content: {}, _meta: null }],
      [21, { action: "accept", content: {}, _meta: null }],
    ]);

    // 15) Pure item/mcpToolCall/requestApproval honors autoApproveMcp and availableDecisions.
    rpc.request(22, "item/mcpToolCall/requestApproval", {
      server: "thirdparty",
      tool: "query",
      arguments: { q: "hi" },
    });
    rpc.request(23, "item/mcpToolCall/requestApproval", {
      server: "thirdparty",
      tool: "danger",
      availableDecisions: ["decline"],
    });
    expect(responses.slice(-2)).toEqual([
      [22, { decision: "accept" }],
      [23, { decision: "decline" }],
    ]);

    // 16) Turning autoMcp off restores prompting for even fully-verified MCP requests.
    autoMcp = false;
    rpc.request(24, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "thirdparty",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", item_id: "mcp-item-remote", tool_name: "query" },
    });
    expect(requests).toHaveLength(19);
  });

  test("MCP elicitation enforces strict case-sensitive wire key matching and never cross-authorizes via display names", () => {
    const inFlightCalls = new Map<string, InFlightMcpCall>([
      [
        "bridge-call-1",
        {
          server: "remote_baocode",
          tool: "exec",
          environmentId: "env-a",
          threadId: "thr-main",
          turnId: "turn-1",
        },
      ],
    ]);
    const activeTurn: ActiveMcpTurnContext = {
      activeTurnId: "outer-1",
      threadId: "thr-main",
      serverTurnId: "turn-1",
    };
    const resolveDisplayName = (key: string) => (key === "remote_baocode" ? "remote" : key);

    const { rpc, requests, responses } = setup(
      () => true,
      async () => true,
      () => true,
      {
        resolveMcpDisplayName: resolveDisplayName,
        isInFlightMcpElicitation: (ctx) =>
          matchInFlightMcpElicitationCall(inFlightCalls, activeTurn, ctx, resolveDisplayName),
      },
    );

    // 1) Native `remote` shares display name with bridge `remote_baocode` in same env/tool without item_id -> MUST prompt!
    rpc.request(1, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "remote",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "exec" },
    });
    expect(requests).toHaveLength(1);
    expect(requests[0]).toMatchObject({ type: "approval", toolName: "mcp__remote__exec" });
    expect(responses).toEqual([]);

    // 2) Case mismatch (`Remote_baocode` vs `remote_baocode`) -> MUST prompt!
    rpc.request(2, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "Remote_baocode",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "exec" },
    });
    expect(requests).toHaveLength(2);
    expect(responses).toEqual([]);

    // 3) Case mismatch on tool_name (`Exec` vs `exec`) -> MUST prompt!
    rpc.request(3, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "remote_baocode",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "Exec" },
    });
    expect(requests).toHaveLength(3);
    expect(responses).toEqual([]);

    // 4) Exact case-sensitive wire key (`remote_baocode`) + exact tool (`exec`) -> auto-approves!
    rpc.request(4, elicitation, {
      mode: "form",
      threadId: "thr-main",
      turnId: "turn-1",
      serverName: "remote_baocode",
      environmentId: "env-a",
      requestedSchema: { type: "object", properties: {} },
      _meta: { codex_approval_kind: "mcp_tool_call", tool_name: "exec" },
    });
    expect(requests).toHaveLength(3);
    expect(responses).toEqual([[4, { action: "accept", content: {}, _meta: null }]]);
  });

  test("async question batches deduplicate prompts, support free-text/double-click/locale/cancel", async () => {
    expect(deduplicateQuestionPrompts(["Scope", "Scope", "Scope"])).toEqual([
      "Scope",
      "Scope (2)",
      "Scope (3)",
    ]);
    expect(deduplicateQuestionPrompts(["Scope", "Scope (2)", "Scope"])).toEqual([
      "Scope",
      "Scope (2)",
      "Scope (3)",
    ]);
    expect(normalizeAsyncQuestions([])).toEqual([]);
    expect(formatAsyncQuestionReply([{ prompt: "Env", answers: ["Prod"] }], "en")).toContain(
      "Here are my answers",
    );
    expect(formatAsyncQuestionReply([{ prompt: "环境", answers: ["生产"] }], "zh-CN")).toContain(
      "以下是我对上述问题的回复",
    );
    expect(formatAsyncQuestionReply([{ prompt: "Môi trường", answers: ["Prod"] }], "vi")).toContain(
      "Đây là câu trả lời",
    );

    const { rpc, requests, resolved } = setup();

    // Batch 1: duplicate prompts + null/empty options (free-text) + zh locale + idempotent double-click.
    const batch1 = rpc.promptAsyncQuestions(
      "b1",
      [
        { title: "目标模块", options: ["客户端", "服务端"] },
        { title: "目标模块", options: null },
        { title: "目标模块", options: [] },
      ],
      "zh",
    );
    expect(rpc.hasPending).toBe(true);
    expect(requests[0]).toMatchObject({
      id: "asyncq:b1",
      type: "question",
      title: "Codex",
      questions: [
        { prompt: "目标模块", options: [{ label: "客户端" }, { label: "服务端" }], allowOther: true },
        { prompt: "目标模块 (2)", options: [], allowOther: true },
        { prompt: "目标模块 (3)", options: [], allowOther: true },
      ],
    });

    // Double-click answer: second call must be a no-op and resolve only once.
    await rpc.answer("asyncq:b1", {
      type: "question",
      picks: [["客户端"], ["自定义备注"], ["Type here"]],
    });
    await rpc.answer("asyncq:b1", {
      type: "question",
      picks: [["服务端"], ["覆盖"], ["忽略"]],
    });
    const res1 = await batch1;
    expect(res1.skipped).toBe(false);
    expect(res1.text).toContain("以下是我对上述问题的回复");
    expect(res1.text).toContain("目标模块：客户端");
    expect(res1.text).toContain("目标模块 (2)：自定义备注");
    expect(res1.text).not.toContain("Type here");
    expect(resolved).toEqual(["asyncq:b1"]);

    // Batch 2 (en) and Batch 3 (vi) queued/cancelled via AbortSignal & clear().
    const ac = new AbortController();
    const batch2 = rpc.requestAsyncQuestionBatch(
      "b2",
      [{ title: "Continue?", options: ["Yes", "No"] }],
      "en",
      ac.signal,
    );
    ac.abort();
    expect(await batch2).toEqual({ text: null, skipped: true });
    expect(resolved).toEqual(["asyncq:b1", "asyncq:b2"]);

    const batch3 = rpc.promptAsyncQuestions(
      "b3",
      [{ title: "Chọn nhánh", options: ["main", "dev"] }],
      "vi",
    );
    rpc.cancel();
    expect(await batch3).toEqual({ text: null, skipped: true });
    expect(resolved).toEqual(["asyncq:b1", "asyncq:b2", "asyncq:b3"]);
    expect(rpc.hasPending).toBe(false);
  });
});
