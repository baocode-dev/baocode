import { afterEach, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { KernelHostContext } from "@baocode/kernel-sdk";
import { prepareCodexMcpConfig } from "../src/mcp.ts";

const cleanups: Array<() => void | Promise<void>> = [];
afterEach(async () => {
  while (cleanups.length) await cleanups.pop()!();
});

test("empty MCP configuration has no injected server URLs", () => {
  const config = prepareCodexMcpConfig({ instanceId: "empty" });
  cleanups.push(() => config.close());
  expect(config.serverUrls).toEqual(new Map());
});

test("native collisions do not create injected server URL bindings", () => {
  const dir = mkdtempSync(join(tmpdir(), "baocode-mcp-urls-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, "config.toml"), '[mcp_servers.docs]\ncommand = "native-docs"\n');
  const config = prepareCodexMcpConfig(
    {
      instanceId: "native-only",
      mcpServers: [{ name: "docs", type: "http", url: "http://127.0.0.1:41001/mcp" }],
    },
    { codexHome: dir },
  );
  cleanups.push(() => config.close());
  expect(config.args).toEqual([]);
  expect(config.serverKeys.size).toBe(0);
  expect(config.serverUrls).toEqual(new Map());
});

test("injected URL bindings use final Codex aliases and token-hiding relay endpoints", () => {
  const dir = mkdtempSync(join(tmpdir(), "baocode-mcp-urls-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(
    join(dir, "config.toml"),
    '[mcp_servers.remote]\ncommand = "native-remote"\n[mcp_servers.docs]\ncommand = "native-docs"\n',
  );
  const token = "test-only-bridge-token";
  const logs: string[] = [];
  const config = prepareCodexMcpConfig(
    {
      instanceId: "injected",
      host: {
        log(_level: string, message: string) {
          logs.push(message);
        },
      } as KernelHostContext,
      mcpServers: [
        { name: "docs", type: "http", url: "http://127.0.0.1:41001/mcp" },
        { name: "remote", type: "http", url: "http://127.0.0.1:41002/mcp" },
        { name: "a-b", type: "http", url: "http://127.0.0.1:41003/mcp?mode=full" },
        { name: "a_b", type: "http", url: "http://127.0.0.1:41004/mcp" },
        {
          name: "plugin:x:y",
          type: "http",
          url: `http://127.0.0.1:41005/mcp/${token}/plugin%3Ax%3Ay`,
          headers: { Authorization: `Bearer ${token}` },
        },
      ],
    },
    { codexHome: dir },
  );
  cleanups.push(() => config.close());
  const inlineConfig = config.args.filter((_, index) => index % 2 === 1).join("\n");
  const injected = (Bun.TOML.parse(inlineConfig) as {
    mcp_servers: Record<string, { url: string }>;
  }).mcp_servers;
  expect(config.serverUrls).toEqual(
    new Map(Object.entries(injected).map(([key, row]) => [key, row.url])),
  );
  expect(config.serverUrls.size).toBe(4);
  expect(config.serverUrls.has("docs")).toBe(false);
  expect(config.serverUrls.get("remote_baocode")).toBe("http://127.0.0.1:41002/mcp");
  expect(config.serverUrls.get("a_b")).toBe("http://127.0.0.1:41004/mcp");
  expect(config.serverUrls.get("a_b_2")).toBe("http://127.0.0.1:41003/mcp?mode=full");
  expect(config.nameMap.toDisplayName("plugin_x_y")).toBe("plugin:x:y");
  const relayUrl = config.serverUrls.get("plugin_x_y")!;
  expect(relayUrl).toMatch(/^http:\/\/127\.0\.0\.1:\d+\/mcp\/\d+\/plugin_x_y$/);
  expect(relayUrl).not.toContain(token);
  expect(logs.join("\n")).not.toContain(token);
  for (const url of config.serverUrls.values()) expect(logs.join("\n")).not.toContain(url);
});
