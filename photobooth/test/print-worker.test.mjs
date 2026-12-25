// The whole print path, booth Worker → PrinterQueue → printer, with the real code of all three:
// one tap is one strip whatever is lost, and nothing a retry does can block the queue.
import test from "node:test";
import assert from "node:assert/strict";
import { memKV, memR2, queueNamespace } from "../../worker/test/workers-shim.mjs";
import { newPrintKey } from "../public/print-once.js";
const booth = (await import("../src/index.ts")).default;

async function world() {
  const env = { BOOTH_PIN: "1234", PRINTER_ID: "p", JOBS_KV: memKV(), JOBS_R2: memR2(), MQTT_ENABLED: "off" };
  env.PRINTER_QUEUE = await queueNamespace(env);
  const later = [], ctx = { waitUntil: (p) => later.push(p) }, q = env.PRINTER_QUEUE.get("p");
  const bits = Buffer.alloc(72 * 8).toString("base64");
  return {
    env, q,
    async print(key) {
      const body = JSON.stringify({ width: 576, height: 8, bits, copies: 1, key });
      const r = await booth.fetch(new Request("https://b.test/api/print", { method: "POST", body, headers: { "x-booth-pin": "1234" } }), env, ctx);
      return { ...(await r.json()), code: r.status };
    },
    /** The printer: fetch and ack the head until the queue is empty. → strips printed. */
    async printer() {
      await Promise.all(later);
      let n = 0;
      for (let head; (head = await q.peek("p")); n++) {
        assert.ok(await env.JOBS_R2.get(head.r2Key), "the head job has its file (else the printer gets a 410 and the queue stops)");
        await q.ackPop("p", head.jobId); await env.JOBS_R2.delete(head.r2Key);
      }
      return n;
    },
  };
}

test("two overlapping tries of one tap print one strip", async () => {
  const w = await world(), key = newPrintKey();
  const [a, b] = await Promise.all([w.print(key), w.print(key)]);
  assert.equal(a.code, 201); assert.equal(b.code, 201); assert.equal(a.id, b.id);
  assert.equal(await w.printer(), 1);
});

test("a late second try, after the strip printed and whatever R2 has lost, prints nothing", async () => {
  const w = await world(), key = newPrintKey();
  await w.print(key);
  assert.equal(await w.printer(), 1);
  w.env.JOBS_R2.objs.clear();
  assert.equal((await w.print(key)).code, 201);
  assert.equal(await w.printer(), 0);
});

test("the second try can't take the file from under the first, or leave one behind", async () => {
  for (let i = 0; i < 20; i++) {   // the printer acks between the two tries' steps, at a different point each time
    const w = await world(), key = newPrintKey();
    await w.print(key);
    const again = w.print(key);
    for (let k = 0; k < i; k++) await new Promise((r) => setImmediate(r));
    let n = await w.printer();
    await again;
    n += await w.printer();
    assert.equal(n, 1, `ack after ${i} turns`);
    await new Promise((r) => setTimeout(r, 2));
    assert.deepEqual([...w.env.JOBS_R2.objs.keys()].filter((k) => k.startsWith("jobs/")), []);
  }
});

test("a try whose enqueue failed prints on the next; new taps and keyless clients always print", async () => {
  const w = await world(), key = newPrintKey(), ns = w.env.PRINTER_QUEUE;
  w.env.PRINTER_QUEUE = { ...ns, get: () => { throw new Error("queue down"); } };
  await assert.rejects(w.print(key));
  w.env.PRINTER_QUEUE = ns;
  await w.print(key); await w.print(newPrintKey()); await w.print(undefined); await w.print(undefined);
  assert.equal(await w.printer(), 4);
});

test("a job pushed out of a full queue may be tried again", async () => {
  const w = await world(), key = newPrintKey();
  await w.print(key);
  for (let i = 0; i < 50; i++) await w.print(newPrintKey());
  const { id } = await w.print(key);
  assert.notEqual((await w.q.status("p", id)).status, "completed", "it is in line again, not taken for printed");
  assert.equal(await w.printer(), 50);
});
