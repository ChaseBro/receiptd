// The booth on bad party Wi-Fi, with no Worker and no port: every request is answered here, from
// public/ on disk and a stand-in API (the queue rules of worker/src/queue-core.ts). Chromium's fake camera.
//
//   node e2e/party-wifi.e2e.mjs            # PUBLIC=<dir> runs another checkout's page (a baseline)
import { chromium } from "playwright";
import { readFile } from "node:fs/promises";
import { extname } from "node:path";
import { fileURLToPath } from "node:url";
import { printOnce } from "../src/print-once.ts";
import { appendOnce } from "../../worker/src/queue-core.ts";

const PUBLIC = process.env.PUBLIC ?? fileURLToPath(new URL("../public", import.meta.url));
const TYPES = { ".html": "text/html", ".js": "text/javascript", ".mjs": "text/javascript", ".wasm": "application/wasm", ".png": "image/png", ".svg": "image/svg+xml", ".woff2": "font/woff2", ".webmanifest": "application/manifest+json" };
const browser = await chromium.launch({ args: ["--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream"] });
const fails = [];
const check = (name, ok, more = "") => { console.log(ok ? "ok  " : "FAIL", name, more); if (!ok) fails.push(name); };

async function booth(onPrint) {
  const ctx = await browser.newContext({ viewport: { width: 820, height: 1180 }, permissions: ["camera"] });
  await ctx.addInitScript(() => { localStorage.setItem("booth.pin", '"1234"'); localStorage.setItem("booth.sound", "false"); });
  const jobs = []; let taken = [];
  const deps = {
    r2: { put: async () => {}, delete: async () => {} },
    enqueue: async (s) => { jobs.push(s.jobId); return { depth: 1 }; },
    enqueueOnce: async (s) => { const r = appendOnce([], taken, s, Date.now()); taken = r.taken; if (!r.repeat) jobs.push(s.jobId); return { depth: 1, repeat: r.repeat }; },
  };
  let n = 0;
  await ctx.route("**/*", async (route) => {
    const url = new URL(route.request().url());
    if (url.protocol === "blob:" || url.protocol === "data:") return route.fallback();
    const json = (status, body) => route.fulfill({ status, contentType: "application/json", body: JSON.stringify(body) });
    if (url.pathname === "/api/print") {
      const b = route.request().postDataJSON();
      return onPrint(++n, { route, queue: async () => printOnce(deps, b.key ?? null, `old-${n}`, b.copies, "t", new Uint8Array()), json });
    }
    if (url.pathname === "/api/archive") return json(201, { ok: true });
    if (url.pathname === "/api/printer") return json(200, { code: 200, online: true, lastSeenSec: 1 });
    if (url.pathname.startsWith("/api/jobs/")) return json(200, { status: "completed" });
    if (url.pathname === "/api/events/active") return json(200, { event: null });
    if (url.pathname === "/api/version") return json(200, { id: "x" });
    if (url.pathname.startsWith("/api/")) return json(200, { ok: true });
    try {
      const p = url.pathname === "/" ? "/index.html" : url.pathname;
      await route.fulfill({ contentType: TYPES[extname(p)] ?? "application/octet-stream", body: await readFile(PUBLIC + p) });
    } catch { await route.fulfill({ status: 404 }).catch(() => {}); }
  });
  const page = await ctx.newPage();
  await page.goto("https://booth.test/");
  await page.waitForFunction(() => document.getElementById("video").videoWidth > 0);
  return { ctx, page, jobs };
}
const shoot = async (page) => { await page.locator("#cam.on").waitFor(); await page.click("#shutter"); await page.locator("#review.on").waitFor({ timeout: 20000 }); };
const isOn = (page, id) => page.evaluate((i) => document.getElementById(i).classList.contains("on"), id);

{ // The strip is queued but the answer is lost. A kid gets one strip, whether the booth or the kid asks again.
  const b = await booth(async (n, { route, queue, json }) => { const r = await queue(); return n === 1 ? route.abort() : json(201, r); });
  await shoot(b.page); await b.page.click("#printBtn");
  await b.page.waitForFunction(() => document.getElementById("printErr").classList.contains("on") || document.getElementById("cam").classList.contains("on"), null, { timeout: 30000 });
  if (await isOn(b.page, "printErr")) await b.page.click("#printRetry");
  await b.page.locator("#cam.on").waitFor({ timeout: 30000 });
  check("a lost answer prints one strip", b.jobs.length === 1, `(${b.jobs.length} queued)`);
  await b.page.locator("#shutter:not([disabled])").waitFor({ timeout: 20000 });
  await shoot(b.page); await b.page.click("#printBtn"); await b.page.locator("#cam.on").waitFor({ timeout: 30000 });
  check("the next photo prints too", b.jobs.length === 2, `(${b.jobs.length} queued)`);
  await b.ctx.close();
}
{ // The request hangs. The printing screen must offer a way out.
  const b = await booth(() => {});
  await shoot(b.page); const t0 = Date.now(); await b.page.click("#printBtn");
  const ok = await b.page.locator("#printErr.on").waitFor({ timeout: 50000 }).then(() => true, () => false);
  check("a hung request ends in 'try again'", ok, `(${((Date.now() - t0) / 1000).toFixed(0)} s)`);
  await b.ctx.close();
}
{ // iOS took the camera away: the next tap on the shutter brings it back, and the one after takes a photo.
  const b = await booth(async (_, { queue, json }) => json(201, await queue()));
  await b.page.locator("#cam.on").waitFor();
  const live = () => b.page.evaluate(() => document.getElementById("video").srcObject.getVideoTracks()[0].readyState === "live");
  await b.page.evaluate(() => { const t = document.getElementById("video").srcObject.getVideoTracks()[0]; t.stop(); t.dispatchEvent(new Event("ended")); });
  await b.page.waitForTimeout(1500);
  check("a camera that ends starts again by itself", await live());
  await b.page.evaluate(() => document.getElementById("video").srcObject.getVideoTracks()[0].stop());
  await b.page.click("#shutter"); await b.page.waitForTimeout(1500);
  check("a tap on a dead camera revives it", await live() && await isOn(b.page, "cam"));
  await b.ctx.close();
}
await browser.close();
console.log(fails.length ? `${fails.length} failed` : "party Wi-Fi e2e OK");
process.exit(fails.length ? 1 : 0);
