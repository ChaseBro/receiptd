// One tap on Print = one strip: the Worker's key check (src/print-once.ts) and the booth's second try.
import test from "node:test";
import assert from "node:assert/strict";
import { printOnce as serverPrint, jobIdFor, markerKey, PRINT_KEY_RE } from "../src/print-once.ts";
import { newPrintKey, printOnce, printRetryable, PRINT_TIMEOUT_MS } from "../public/print-once.js";
import { appendJobs, ackHead, statusOf } from "../../worker/src/queue-core.ts";

function world() {
  const objs = new Map(); let jobs = [], enqueued = 0;
  const d = {
    r2: { get: async (k) => (objs.has(k) ? { text: async () => objs.get(k) } : null), put: async (k, v) => { objs.set(k, v); } },
    status: async (id) => statusOf(jobs, id),
    enqueue: async (sig) => { enqueued++; jobs = appendJobs(jobs, [sig]).jobs; return { depth: jobs.length }; },
  };
  const go = (key, fresh = "booth-x") => serverPrint(d, key, fresh, 2, "t", () => new Uint8Array([1]));
  return { d, go, objs, ack: () => { jobs = ackHead(jobs, null).jobs; }, get enqueued() { return enqueued; } };
}

test("server: a repeated key is one job, while queued and after it printed", async () => {
  const w = world(), key = newPrintKey();
  assert.match(key, PRINT_KEY_RE);
  const a = await w.go(key), b = await w.go(key);
  assert.equal(b.id, a.id); assert.equal(b.repeat, true); assert.equal(w.enqueued, 1);
  w.ack();   // printed and gone from the queue
  assert.equal((await w.go(key)).id, a.id);
  assert.equal(w.enqueued, 1, "a retry after it printed doesn't print again");
  await w.go(newPrintKey());
  assert.equal(w.enqueued, 2, "the next tap does");
});

test("server: marker lost → the queue still answers; no key → always a new job", async () => {
  const w = world(), key = newPrintKey();
  await w.go(key); w.objs.delete(markerKey(key));
  assert.equal((await w.go(key)).id, jobIdFor(key)); assert.equal(w.enqueued, 1);
  await w.go(null, "a"); await w.go(null, "b"); assert.equal(w.enqueued, 3);
});

test("server: a failed enqueue leaves no marker, so the retry prints", async () => {
  const w = world(), key = newPrintKey(), ok = w.d.enqueue;
  w.d.enqueue = async () => { throw new Error("DO down"); };
  await assert.rejects(w.go(key));
  w.d.enqueue = ok;
  assert.equal((await w.go(key)).repeat, undefined); assert.equal(w.enqueued, 1);
});

test("booth: the 201 is lost → the second try gets the same job, one strip", async () => {
  const w = world(), key = newPrintKey(); let n = 0;
  const job = await printOnce(async () => { const r = await w.go(key); if (++n === 1) throw new TypeError("network"); return r; }, { wait: 0 });
  assert.equal(n, 2); assert.equal(job.id, jobIdFor(key)); assert.equal(w.enqueued, 1);
});

test("booth: a hung request ends; refusals and a wrong PIN aren't repeated", async () => {
  assert.ok(PRINT_TIMEOUT_MS <= 20000);
  let n = 0; const t0 = Date.now();
  await assert.rejects(printOnce((signal) => { n++; return new Promise((_, no) => signal.addEventListener("abort", () => no(signal.reason))); }, { timeout: 20, wait: 0 }));
  assert.equal(n, 2); assert.ok(Date.now() - t0 < 1000);
  for (const [e, again] of [[Object.assign(new Error("x"), { status: 400 }), false], [new Error("locked"), false], [Object.assign(new Error("x"), { status: 503 }), true]])
    assert.equal(printRetryable(e), again);
});
