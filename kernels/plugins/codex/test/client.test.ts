import { afterEach, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { findExecutable } from "@baocode/kernel-sdk";
import {
  CodexClient,
  CodexRpcError,
  resolveCodexSpawnCommand,
  type CodexClientOptions,
} from "../src/client.ts";

const servers: Array<{ dir: string; client: CodexClient }> = [];

afterEach(async () => {
  for (const { dir, client } of servers.splice(0)) {
    await client.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

// "bun app-server --stdio" runs app-server.ts in the child's working directory.
// Exercise real pipes without a shell, network, installed CLI or account.
function server(body: string, options: Partial<CodexClientOptions> = {}): CodexClient {
  const dir = mkdtempSync(join(tmpdir(), "baocode-codex-rpc-"));
  writeFileSync(join(dir, "app-server.ts"), `
    import { createInterface } from "node:readline";
    import { writeSync } from "node:fs";
    const send = (obj) => writeSync(1, JSON.stringify(obj) + "\\r\\n");
    let pending;
    for await (const line of createInterface({ input: process.stdin })) {
      const msg = JSON.parse(line);
      const { method, id, params } = msg;
      ${body}
    }
  `);
  const client = new CodexClient({
    executable: process.execPath,
    cwd: dir,
    requestTimeoutMs: 2_000,
    ...options,
  });
  servers.push({ dir, client });
  return client;
}

describe("Codex app-server transport", () => {
  test("drains a split UTF-8 response and stderr without final newlines before reporting exit", async () => {
    const events: string[] = [];
    const client = server(`
      if (method === "wait") continue;
      const frame = Buffer.from(JSON.stringify({ id, result: "完毕🌍" }));
      writeSync(1, frame.subarray(0, -4));
      await Bun.sleep(10);
      writeSync(1, frame.subarray(-4));
      writeSync(2, "final diagnostic");
      process.exit(7);
    `, {
      onExit(code, tail) {
        events.push(`${code} ${tail}`);
        throw new Error("exit observer failed");
      },
    });
    const [waiting, final] = await Promise.allSettled([
      client.request("wait"),
      client.request("last"),
    ]);
    expect(final).toEqual({ status: "fulfilled", value: "完毕🌍" });
    expect(waiting.status).toBe("rejected");
    if (waiting.status === "rejected") {
      expect(waiting.reason.message).toContain("code 7");
      expect(waiting.reason.message).not.toContain("final diagnostic");
    }
    expect(client.isClosed).toBe(true);
    await client.close();
    expect(events).toEqual(["7 final diagnostic"]);
  });

  test("isolates corrupt lines, rejected observers and failed request handlers", async () => {
    const seen: string[] = [];
    const client = server(`
      if (method === "trigger") {
        pending = id;
        writeSync(1, "banner\\n{invalid\\n");
        send({ method: "first" });
        send({ method: "second" });
        send({ method: "approval", id: "server" });
      } else if (id === "server") {
        send({ jsonrpc: "2.0", id: pending, result: msg.error.code });
      }
    `, {
      onLog() { throw new Error("log observer failed"); },
      async onNotification(method) {
        seen.push(method);
        if (method === "first") throw new Error("notify failed");
      },
      onRequest() { throw new Error("request failed"); },
    });
    expect(await client.request("trigger")).toBe(-32603);
    expect(seen).toEqual(["first", "second"]);
    expect(client.stderrTail).toContain("banner\n{invalid");
    expect(client.stderrTail).toContain("notify failed");
    expect(client.stderrTail).toContain("request failed");
  });

  test("answers unsupported server requests instead of leaving them pending", async () => {
    const client = server(`
      if (method) {
        pending = id;
        send({ id: 0, method: "tool" });
      } else {
        send({ id: pending, result: msg.error.code });
      }
    `);
    expect(await client.request("trigger")).toBe(-32601);
  });

  test("correlates out-of-order replies and ignores stale replies after a timeout", async () => {
    const client = server(`
      if (method === "delayed") {
        pending = id;
      } else {
        if (pending) send({ id: pending, result: "late" });
        setTimeout(() => send({ id, result: params.value }), params.wait);
      }
    `);
    await expect(client.request("delayed", {}, 20)).rejects.toThrow("timed out: delayed");
    const results = await Promise.all([
      client.request("echo", { value: "slow", wait: 20 }),
      client.request("echo", { value: "fast", wait: 1 }),
    ]);
    expect(results).toEqual(["slow", "fast"]);
  });

  test("local serialization and remote protocol failures only reject their own requests", async () => {
    const client = server(`
      if (method === "unknown") send({ id, error: { code: -32601, message: "missing", data: 42 } });
      else if (method === "invalid") send({ id });
      else send({ id, result: params });
    `);
    const cyclic: Record<string, unknown> = {};
    cyclic.self = cyclic;
    await expect(client.request("cycle", cyclic)).rejects.toThrow("serialization failed");
    await expect(client.request("invalid")).rejects.toThrow("Malformed");
    const failure = await client.request("unknown").catch((error) => error);
    expect(failure).toBeInstanceOf(CodexRpcError);
    expect(failure).toMatchObject({ code: -32601, message: "missing", data: 42 });
    expect(await client.request("echo", { value: "ok" })).toEqual({ value: "ok" });
  });

  test("bounds retained diagnostics even for unterminated stderr", async () => {
    const client = server(`
      for (let i = 0; i < 250; i++) writeSync(2, "line-" + i + "\\n");
      writeSync(2, "a".repeat(65536) + "end");
      process.exit(1);
    `);
    await expect(client.request("noisy")).rejects.toThrow("exited");
    expect(client.stderrTail).toEndWith("end");
    expect(client.stderrTail.length).toBeLessThanOrEqual(32 * 1024);
  });

  test("rejects an already aborted signal before attempting to spawn", () => {
    const controller = new AbortController();
    controller.abort();
    expect(() => new CodexClient({
      executable: "does-not-exist",
      signal: controller.signal,
    })).toThrow("aborted");
  });

  test("abort rejects all pending requests and intentional shutdown is idempotent", async () => {
    const controller = new AbortController();
    let unexpectedExit = false;
    const client = server(`
      if (method === "ready") send({ id, result: true });
    `, { signal: controller.signal, onExit() { unexpectedExit = true; } });
    await client.request("ready");
    const pending = Promise.allSettled([client.request("one"), client.request("two")]);
    controller.abort();
    expect(client.isClosed).toBe(true);
    const results = await pending;
    for (const result of results) {
      expect(result.status).toBe("rejected");
      if (result.status === "rejected") expect(result.reason.name).toBe("AbortError");
    }
    await expect(client.request("late")).rejects.toThrow("closed");
    await Promise.all([client.close(), client.close()]);
    expect(unexpectedExit).toBe(false);
  });

  test.skipIf(process.platform === "win32")("reaps a process ignoring SIGTERM and EOF", async () => {
    const client = server(`
      process.on("SIGTERM", () => {});
      setInterval(() => {}, 1000);
      send({ id, result: process.pid });
    `);
    const pid = await client.request<number>("pid");
    await client.close();
    expect(() => process.kill(pid, 0)).toThrow();
  });

  test("unwraps Windows codex.cmd shim directly to native codex.exe or node + codex.js", () => {
    const dir = mkdtempSync(join(tmpdir(), "baocode-codex-win-"));
    try {
      const binDir = join(dir, "npm");
      const codexPkg = join(binDir, "node_modules", "@openai", "codex");
      const codexJs = join(codexPkg, "bin", "codex.js");
      const nativeExe = join(
        binDir,
        "node_modules",
        "@openai",
        "codex-win32-x64",
        "vendor",
        "x86_64-pc-windows-msvc",
        "bin",
        "codex.exe",
      );
      const nodeExe = join(binDir, "node.exe");
      const posixShim = join(binDir, "codex");
      const cmdShim = join(binDir, "codex.cmd");

      mkdirSync(join(codexPkg, "bin"), { recursive: true });
      mkdirSync(join(binDir, "node_modules", "@openai", "codex-win32-x64", "vendor", "x86_64-pc-windows-msvc", "bin"), {
        recursive: true,
      });
      writeFileSync(codexJs, "// codex launcher\n");
      writeFileSync(nodeExe, "");
      writeFileSync(posixShim, "#!/bin/sh\n");
      writeFileSync(
        cmdShim,
        '@ECHO off\r\n"%_prog%"  "%dp0%\\node_modules\\@openai\\codex\\bin\\codex.js" %*\r\n',
      );
      writeFileSync(join(binDir, "codex.ps1"), "# ps1\r\n");

      const args = [
        "app-server",
        "--stdio",
        "-c",
        'mcp_servers.baocode={url = "http://127.0.0.1:54354/mcp/0/baocode", enabled = true, required = false, bearer_token_env_var = "BAOCODE_MCP_TOKEN_BAOCODE"}',
      ];

      // Global npm installs place an extensionless `codex` POSIX shim beside `codex.cmd`.
      // Lookup must pick `codex.cmd` rather than the extensionless shim.
      const discovered = findExecutable("codex", {
        platform: "win32",
        env: { PATH: binDir, PATHEXT: ".COM;.EXE;.BAT;.CMD" },
        homeDir: dir,
      });
      expect(discovered).toBe(cmdShim);

      // Without native codex.exe present, falls back to [node.exe, codex.js, ...args].
      const viaNode = resolveCodexSpawnCommand(discovered!, args, {
        platform: "win32",
        arch: "x64",
        env: { PATH: "" },
      });
      expect(viaNode.command).toBe(nodeExe);
      expect(viaNode.args).toEqual([codexJs, ...args]);

      // With packaged native codex.exe present, bypasses both cmd.exe and node.exe—
      // even if a caller passes the extensionless shim path directly.
      writeFileSync(nativeExe, "");
      for (const entry of [discovered!, posixShim]) {
        const viaNative = resolveCodexSpawnCommand(entry, args, {
          platform: "win32",
          arch: "x64",
          env: { PATH: "" },
        });
        expect(viaNative.command).toBe(nativeExe);
        expect(viaNative.args).toEqual(args);
        expect(viaNative.env).toEqual({ CODEX_MANAGED_PACKAGE_ROOT: codexPkg });
      }
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
