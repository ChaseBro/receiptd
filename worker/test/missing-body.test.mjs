// A queued job whose file is gone must not stop the printer for good. (Needs `npm install`: hono.)
import test from "node:test";
import assert from "node:assert/strict";
import { memKV, memR2, queueNamespace } from "./workers-shim.mjs";
const app = (await import("../src/index.ts")).default;

test("a job without its file is dropped, with a log line, and the next one prints", async (t) => {
  const log = t.mock.method(console, "error", () => {});
  const env = { JOBS_KV: memKV({ "printer:p:secret": "s".repeat(16) }), JOBS_R2: memR2(), MQTT_ENABLED: "off" };
  env.PRINTER_QUEUE = await queueNamespace(env);
  const q = env.PRINTER_QUEUE.get("p"), job = (id) => ({ jobId: id, r2Key: `jobs/${id}.bin`, contentType: "t", createdAt: 1 });
  await env.JOBS_R2.put("jobs/good.bin", new Uint8Array([7]));
  await q.enqueue("p", [job("lost"), job("good")]);
  const get = () => app.fetch(new Request("https://c.test/cprnt/p", { headers: { Authorization: "Basic " + btoa("p:" + "s".repeat(16)) } }), env, { waitUntil() {}, passThroughOnException() {} });
  assert.equal((await get()).status, 410);
  assert.deepEqual(log.mock.calls.map((c) => c.arguments), [["job-binary-missing", "p", "lost"]]);
  assert.equal((await get()).status, 200);
});
