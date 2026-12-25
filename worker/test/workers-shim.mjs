// Runs the Workers code under plain Node: a stand-in for `cloudflare:workers`, extensionless .ts imports,
// and the real PrinterQueue class on node:sqlite behind a namespace like the runtime's.
import { registerHooks } from "node:module";
import { existsSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import { timingSafeEqual } from "node:crypto";

registerHooks({
  resolve(spec, ctx, next) {
    if (spec === "cloudflare:workers") return { url: "data:text/javascript,export class DurableObject { constructor(ctx, env) { this.ctx = ctx; this.env = env; } }", shortCircuit: true };
    if (spec.startsWith(".") && ctx.parentURL) {
      const u = new URL(spec + ".ts", ctx.parentURL);
      if (u.protocol === "file:" && existsSync(u)) return next(u.href, ctx);
    }
    return next(spec, ctx);
  },
});
crypto.subtle.timingSafeEqual ??= (a, b) => timingSafeEqual(Buffer.from(a), Buffer.from(b));

const tick = () => new Promise((r) => setImmediate(r));

/** R2 in memory; every call yields, as over the network. */
export function memR2() {
  const objs = new Map();
  return {
    objs,
    async put(k, v) { await tick(); objs.set(k, typeof v === "string" ? new TextEncoder().encode(v) : new Uint8Array(v)); return {}; },
    async get(k) { await tick(); const d = objs.get(k); return d ? { size: d.length, body: d, text: async () => new TextDecoder().decode(d) } : null; },
    async delete(k) { await tick(); objs.delete(k); },
  };
}
export const memKV = (o = {}) => { const m = new Map(Object.entries(o)); return { get: async (k) => m.get(k) ?? null, put: async (k, v) => { m.set(k, v); }, delete: async (k) => { m.delete(k); } }; };

/** env.PRINTER_QUEUE over the real class. */
export async function queueNamespace(env) {
  const { PrinterQueue } = await import("../src/queue.ts");
  const made = new Map();
  return {
    idFromName: (n) => n,
    get(n) {
      if (!made.has(n)) {
        const db = new DatabaseSync(":memory:");
        const exec = (q, ...a) => { const s = db.prepare(q); const rows = /^\s*select/i.test(q) ? s.all(...a) : (s.run(...a), []); return { toArray: () => rows }; };
        const o = new PrinterQueue({ storage: { sql: { exec }, transactionSync: (f) => f() }, blockConcurrencyWhile: (f) => f() }, env);
        // An RPC takes a turn of the event loop each way.
        made.set(n, new Proxy(o, { get: (t, p) => (typeof t[p] === "function" ? async (...a) => { await tick(); const r = await t[p](...a); await tick(); return r; } : t[p]) }));
      }
      return made.get(n);
    },
  };
}
