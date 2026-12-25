// Every icon a page or the manifest names exists at the size it claims.
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync, readdirSync } from "node:fs";

const pub = new URL("../public/", import.meta.url);
const size = (p) => { const b = readFileSync(new URL(p, pub)); assert.equal(b.toString("latin1", 1, 4), "PNG", p); return `${b.readUInt32BE(16)}x${b.readUInt32BE(20)}`; };

test("manifest icons exist at their size, with a maskable one of its own", () => {
  const { icons } = JSON.parse(readFileSync(new URL("manifest.webmanifest", pub), "utf8"));
  for (const i of icons) assert.equal(size(i.src), i.sizes, i.src);
  const [plain, mask] = [icons.filter((i) => !i.purpose), icons.filter((i) => i.purpose === "maskable")];
  assert.ok(plain.length >= 2 && mask.length === 1 && !plain.some((i) => i.src === mask[0].src));
});

test("each page's favicon and touch icon exist", () => {
  for (const f of readdirSync(pub).filter((f) => f.endsWith(".html"))) {
    const html = readFileSync(new URL(f, pub), "utf8");
    assert.match(html, /rel="icon"/, f);
    for (const [, href] of html.matchAll(/rel="(?:icon|apple-touch-icon)" href="\.?\/([^"]+)"/g)) assert.ok(existsSync(new URL(href, pub)), `${f}: ${href}`);
  }
  assert.equal(size("icons/icon-180.png"), "180x180");
  assert.equal(readFileSync(new URL("favicon.ico", pub)).readUInt16LE(4), 3);
});
