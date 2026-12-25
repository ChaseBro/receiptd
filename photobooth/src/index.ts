// receiptd photo booth — serverless edition.
//
// No Fly, no laptop: the browser composes and dithers the strip to a 1-bit
// 576px raster, this Worker wraps it in StarPRNT (the same bytes cputil emits
// for an `[image]` + `[cut]` job) and drops it on the printer's existing
// CloudPRNT queue (PrinterQueue Durable Object, bodies in R2). The
// receiptd-cprnt Worker owns the DO class and serves it on the printer's next
// poll over WiFi.

import { enqueueMany, enqueueOnce, jobStatus, type QueueNamespace } from "../../worker/src/queue";
import { triggerPrinterPoll, type MqttEnv } from "../../worker/src/mqtt";
import { printerHealth } from "./printer-status";
import { buildStarPRNT, RASTER_WIDTH_PX } from "./starprnt";
import { handleArchive } from "./archive-api";
import { handleAlbum, handleEvents } from "./events-api";
import { PRINT_KEY_RE, printOnce } from "./print-once";
import { handleSessionShare, handleSessionShareCreate } from "./session-share";

interface Env extends MqttEnv {
  ASSETS: Fetcher;
  CF_VERSION_METADATA?: { id: string };
  PRINTER_QUEUE: QueueNamespace;
  JOBS_R2: R2Bucket;
  JOBS_KV: KVNamespace;   // read-only here: printer status snapshots from receiptd-cprnt
  PRINTER_ID: string;
  PRINTER_MAC?: string;
  BOOTH_PIN: string;
  /** Private photo archive (receiptd-photos). Never served publicly. */
  PHOTOS?: R2Bucket;
  /** Key prefix inside PHOTOS: "" in prod, "staging/" in staging. */
  ARCHIVE_PREFIX?: string;
}

const STARPRNT_MEDIA = "application/vnd.star.starprnt";
const MAX_HEIGHT_PX = 4000; // ~50cm of paper
const MAX_BODY = 4 * 1024 * 1024; // up to 6 per-copy bitmaps
const MAX_COPIES = 6; // keep in sync with public/copies.js

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}

async function pinOK(req: Request, env: Env): Promise<boolean> {
  // Exact match (case and inner spaces count: a word / phrase PIN works as typed). Only the
  // ends are trimmed, on both sides: HTTP drops header whitespace anyway, and a secret pasted
  // with a trailing newline would otherwise lock every booth out.
  const want = (env.BOOTH_PIN ?? "").trim();
  if (!want) return false;
  const got = (req.headers.get("x-booth-pin") ?? "").trim();
  const enc = new TextEncoder();
  const [a, b] = await Promise.all([
    crypto.subtle.digest("SHA-256", enc.encode(got)),
    crypto.subtle.digest("SHA-256", enc.encode(want)),
  ]);
  return crypto.subtle.timingSafeEqual(a, b);
}

function b64decode(s: string): Uint8Array {
  const bin = atob(s);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(req.url);
    // Public album pages: /a/<token> and /a/<token>/<session id> (from a strip's QR).
    if (/^\/a\/[a-z0-9]+(\/[0-9a-z-]+)?\/?$/.test(url.pathname)) {
      const page = await env.ASSETS.fetch(new Request(new URL("/album", url), req));
      const h = new Headers(page.headers);
      h.set("x-robots-tag", "noindex"); h.set("referrer-policy", "no-referrer");
      return new Response(page.body, { status: page.status, headers: h });
    }
    // Public "your photos" page for one session: /s/<token> (on-screen QR, links sent phone to phone).
    if (/^\/s\/[a-z0-9]+\/?$/.test(url.pathname)) {
      const page = await env.ASSETS.fetch(new Request(new URL("/mine", url), req));
      const h = new Headers(page.headers);
      h.set("x-robots-tag", "noindex"); h.set("referrer-policy", "no-referrer");
      return new Response(page.body, { status: page.status, headers: h });
    }
    if (!url.pathname.startsWith("/api/")) return env.ASSETS.fetch(req);
    // Public, no PIN: client crash reports → Workers logs (wrangler tail).
    if (url.pathname === "/api/log" && req.method === "POST") {
      const text = (await req.text()).slice(0, 4000);
      console.log("client-error", text);
      return new Response(null, { status: 204 });
    }
    // Public, no PIN: lets idle kiosks notice a new deploy and reload.
    if (url.pathname === "/api/version") return json(200, { id: env.CF_VERSION_METADATA?.id ?? "dev" });
    // Public, token-gated: guest photo albums (QR on strips / the party sign).
    const album = await handleAlbum(req, url, env);
    if (album) return album;
    // Public, token-gated, expiring: one session's photos (/s/<token>).
    const mine = await handleSessionShare(req, url, env);
    if (mine) return mine;
    if (!(await pinOK(req, env))) return json(401, { error: "bad_pin" });

    if (url.pathname === "/api/unlock" && req.method === "POST") {
      return json(200, { ok: true });
    }

    // POST /api/print { width: 576, height, bits: base64, copies?: 1..6 } —
    // 1 bit/px, MSB first, 1 = black, rows packed to width/8 bytes. Returns
    // { id, ids } — one job per copy, in print order. `key` (one per tap): a repeat of
    // a key already queued or printed gets the same answer, not a second strip.
    if (url.pathname === "/api/print" && req.method === "POST") {
      if (Number(req.headers.get("content-length") ?? "0") > MAX_BODY) {
        return json(413, { error: "too_large" });
      }
      let body: { width?: unknown; height?: unknown; bits?: unknown; bitsList?: unknown; density?: unknown; speed?: unknown; copies?: unknown; key?: unknown };
      try {
        body = await req.json();
      } catch {
        return json(400, { error: "invalid_body" });
      }
      const { width, height, bits } = body;
      if (
        width !== RASTER_WIDTH_PX ||
        typeof height !== "number" || !Number.isInteger(height) ||
        height < 1 || height > MAX_HEIGHT_PX ||
        typeof bits !== "string"
      ) {
        return json(400, { error: "invalid_raster" });
      }
      let raster: Uint8Array;
      try {
        raster = b64decode(bits);
      } catch {
        return json(400, { error: "invalid_base64" });
      }
      if (raster.length !== (RASTER_WIDTH_PX / 8) * height) {
        return json(400, { error: "raster_size_mismatch" });
      }

      const intIn = (v: unknown, lo: number, hi: number) =>
        typeof v === "number" && Number.isInteger(v) && v >= lo && v <= hi ? v : undefined;
      const settings = { density: intIn(body.density, 0, 6), speed: intIn(body.speed, 0, 2) };

      const copies = body.copies === undefined ? 1 : intIn(body.copies, 1, MAX_COPIES);
      if (copies === undefined) return json(400, { error: "invalid_copies" });

      if (body.key !== undefined && !(typeof body.key === "string" && PRINT_KEY_RE.test(body.key))) return json(400, { error: "invalid_key" });

      // One R2 object per copy: receiptd-cprnt deletes a job's r2Key when the
      // printer acks it, so a shared key would vanish after the first copy.
      const base = `booth-${Date.now().toString(36)}-${crypto.randomUUID().slice(0, 8)}`;
      // Optional per-copy bitmaps (later copies are thinned for a hotter head).
      let rasters: Uint8Array[] = [raster];
      if (body.bitsList !== undefined) {
        if (!Array.isArray(body.bitsList) || body.bitsList.length !== copies || !body.bitsList.every((b) => typeof b === "string")) {
          return json(400, { error: "invalid_bits_list" });
        }
        try {
          rasters = (body.bitsList as string[]).map(b64decode);
        } catch {
          return json(400, { error: "invalid_base64" });
        }
        if (rasters.some((r) => r.length !== raster.length)) return json(400, { error: "raster_size_mismatch" });
      }
      // All copies go out as ONE job: each copy is a complete StarPRNT stream
      // (init … raster … feed + cut) concatenated, so the printer runs them
      // back to back instead of poll → fetch → ack → wait between copies.
      const bins = rasters.map((r) => buildStarPRNT(r, height, settings));
      const parts = Array.from({ length: copies }, (_, i) => bins[Math.min(i, bins.length - 1)]!);
      const bin = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
      parts.reduce((o, p) => (bin.set(p, o), o + p.length), 0);
      const evict = <T extends { evicted: { r2Key: string }[] }>(res: T) => {
        for (const ev of res.evicted) ctx.waitUntil(env.JOBS_R2.delete(ev.r2Key).catch(() => {}));
        return res;
      };
      const reply = await printOnce({
        r2: env.JOBS_R2,
        enqueue: async (sig) => evict(await enqueueMany(env.PRINTER_QUEUE, env.PRINTER_ID, [sig])),
        enqueueOnce: async (sig) => evict(await enqueueOnce(env.PRINTER_QUEUE, env.PRINTER_ID, sig)),
      }, (body.key as string | undefined) ?? null, base, copies, STARPRNT_MEDIA, bin);
      // Wake the printer now via MQTT (no-op unless configured; never throws).
      ctx.waitUntil(triggerPrinterPoll(env, env.PRINTER_MAC).then((r) => console.log("mqtt-trigger", JSON.stringify(r))));
      return json(201, reply);
    }

    // POST /api/sessions/:id/share → a 24 h "your photos" link for one session.
    const shared = await handleSessionShareCreate(req, url, env);
    if (shared) return shared;

    // Events / parties: /api/events…
    const events = await handleEvents(req, url, env);
    if (events) return events;

    // Photo archive: POST /api/archive, GET /api/photos{,/days,/file}.
    const archived = await handleArchive(req, url, env);
    if (archived) return archived;

    // GET /api/jobs/:id — "completed" once the printer has acked (popped it).
    const m = url.pathname.match(/^\/api\/jobs\/([A-Za-z0-9_-]+)$/);
    if (m && req.method === "GET") {
      const [s, raw] = await Promise.all([
        jobStatus(env.PRINTER_QUEUE, env.PRINTER_ID, m[1]!),
        env.JOBS_KV.get(`printer:${env.PRINTER_ID}:status`),
      ]);
      return json(200, { id: m[1], ...s, printer: printerHealth(raw) });
    }

    // POST /api/nudge — re-send the MQTT "poll now" (the booth calls this if a
    // job hasn't printed after a few seconds, so a lost trigger never waits
    // for the long fallback poll).
    if (url.pathname === "/api/nudge" && req.method === "POST") {
      const r = await triggerPrinterPoll(env, env.PRINTER_MAC);
      console.log("mqtt-nudge", JSON.stringify(r));
      return json(200, r);
    }

    // GET /api/printer — paper / cover / online, for the kid-facing 🧻 sticker.
    if (url.pathname === "/api/printer" && req.method === "GET") {
      return json(200, printerHealth(await env.JOBS_KV.get(`printer:${env.PRINTER_ID}:status`)));
    }

    return json(404, { error: "not_found" });
  },
} satisfies ExportedHandler<Env>;
