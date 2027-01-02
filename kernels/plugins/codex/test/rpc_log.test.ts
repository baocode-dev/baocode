import { expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createRpcLog } from "./harness.ts";

test("fake RPC logs publish complete histories across concurrent writers", async () => {
  const dir = mkdtempSync(join(tmpdir(), "bao-codex-rpc-log-"));
  const log = createRpcLog<{ writer: number; sequence: number; payload: string }>(dir);
  const children: Bun.Subprocess[] = [];
  try {
    // An interrupted write must not replace a previously published history.
    writeFileSync(join(dir, "rpc-log", "interrupted.json.tmp"), '{"incomplete":');
    for (const writer of [1, 2]) {
      children.push(Bun.spawn([process.execPath, "-e", `${log.script}
for (let sequence = 0; sequence < 40; sequence++) {
  recordRpc({ writer: ${writer}, sequence, payload: "x".repeat(5000) });
}`], { stdout: "ignore", stderr: "inherit" }));
    }
    let finished = false;
    const exited = Promise.all(children.map((child) => child.exited));
    void exited.then(() => { finished = true; });
    while (!finished) {
      for (const row of log.read()) {
        expect(row.payload).toHaveLength(5000);
      }
      await Bun.sleep(0);
    }
    expect(await exited).toEqual([0, 0]);
    const rows = log.read();
    for (const writer of [1, 2]) {
      expect(rows.filter((row) => row.writer === writer).map((row) => row.sequence))
        .toEqual(Array.from({ length: 40 }, (_, index) => index));
    }
    // Published corruption must still fail rather than silently lose evidence.
    writeFileSync(join(dir, "rpc-log", "corrupt.json"), '{"incomplete":');
    expect(() => log.read()).toThrow();
  } finally {
    for (const child of children) {
      if (child.exitCode === null) child.kill();
      await child.exited;
    }
    rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  }
});
