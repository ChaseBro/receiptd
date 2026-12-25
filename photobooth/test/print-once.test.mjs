// The booth's side of one tap = one strip: the second try and the time limit (public/print-once.js).
// The Worker's side, with the real queue: print-worker.test.mjs.
import test from "node:test";
import assert from "node:assert/strict";
import { newPrintKey, printOnce, printRetryable, stallLimitMs } from "../public/print-once.js";
import { PRINT_KEY_RE } from "../src/print-once.ts";

test("booth: no answer → asks once more", async () => {
  let n = 0;
  const job = await printOnce(async () => { if (++n === 1) throw new TypeError("network"); return { id: "a" }; }, { wait: 0 });
  assert.equal(n, 2); assert.equal(job.id, "a");
  assert.match(newPrintKey(), PRINT_KEY_RE);
});

test("booth: a slow upload that keeps moving is left alone, however long", async () => {
  let n = 0;
  const job = await printOnce(async (signal, alive) => {
    n++;
    for (let i = 0; i < 12; i++) { await new Promise((r, no) => { setTimeout(r, 25); signal.addEventListener("abort", () => no(new Error("cut off"))); }); alive?.(); }
    return { id: "a" };
  }, { stall: 100, timeout: 100, wait: 0 });   // timeout: what the limit used to be, for the whole send
  assert.equal(job.id, "a"); assert.equal(n, 1);
  assert.equal(stallLimitMs(0), 15000);
  assert.ok(stallLimitMs(1_100_000) > 25000, "six copies get longer to drain");
});

test("booth: a hung request ends; refusals and a wrong PIN aren't repeated", async () => {
  let n = 0; const t0 = Date.now();
  await assert.rejects(printOnce((signal) => { n++; return new Promise((_, no) => signal.addEventListener("abort", () => no(signal.reason))); }, { stall: 20, wait: 0 }));
  assert.equal(n, 2); assert.ok(Date.now() - t0 < 1000);
  for (const [e, again] of [[Object.assign(new Error("x"), { status: 400 }), false], [new Error("locked"), false], [Object.assign(new Error("x"), { status: 503 }), true]])
    assert.equal(printRetryable(e), again);
});
