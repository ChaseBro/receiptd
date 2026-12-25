// The web booth's icons from the app's icon (ios/tools/icon.svg): Home Screen, manifest, favicon.
//
//   node scripts/web-icons.mjs
//
// Writes public/icons/icon-{180,192,512}.png, maskable-512.png (the icon at 84 % on its own pink,
// still running off the top edge, so a round Android mask keeps both faces and the torn end), favicon-32.png and public/favicon.ico (16, 32, 48).
import { chromium } from "playwright";
import { readFileSync, writeFileSync } from "node:fs";

const svg = readFileSync(new URL("../ios/tools/icon.svg", import.meta.url), "utf8");
const bg = svg.match(/<rect width="1024" height="1024" fill="(#[0-9a-f]{6})"/i)[1];
const src = `data:image/svg+xml;base64,${Buffer.from(svg).toString("base64")}`;
const out = (p) => new URL("../public/" + p, import.meta.url);

const browser = await chromium.launch();
const page = await browser.newPage();
async function png(size, scale = 1) {
  await page.setViewportSize({ width: size, height: size });
  await page.setContent(`<body style="margin:0;background:${bg};display:grid;place-items:start center;height:${size}px"><img src="${src}" width="${size * scale}" height="${size * scale}">`);
  await page.evaluate(() => document.querySelector("img").decode());
  return page.screenshot({ type: "png" });
}
for (const s of [180, 192, 512]) writeFileSync(out(`icons/icon-${s}.png`), await png(s));
writeFileSync(out("icons/maskable-512.png"), await png(512, 0.84));
const small = [[16, await png(16)], [32, await png(32)], [48, await png(48)]];
writeFileSync(out("icons/favicon-32.png"), small[1][1]);
// ICO: a directory of PNGs.
let at = 6 + 16 * small.length;
const head = Buffer.alloc(at); head.writeUInt16LE(1, 2); head.writeUInt16LE(small.length, 4);
small.forEach(([s, b], i) => {
  const o = 6 + 16 * i;
  head[o] = s; head[o + 1] = s; head.writeUInt16LE(1, o + 4); head.writeUInt16LE(32, o + 6);
  head.writeUInt32LE(b.length, o + 8); head.writeUInt32LE(at, o + 12); at += b.length;
});
writeFileSync(out("favicon.ico"), Buffer.concat([head, ...small.map((x) => x[1])]));
await browser.close();
