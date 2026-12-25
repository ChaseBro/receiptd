// Sending one tap's strip: a key per tap, a limit on time without progress, and one quiet second try.
// The Worker prints a key once (src/print-once.ts), so asking again after a lost answer is safe.
// Pure logic (node --test) but for postWatched. iOS: BoothCore/PrintOnce.swift (same numbers).

export const PRINT_TRIES = 2;
export const PRINT_RETRY_WAIT_MS = 1000;

/**
 * Give up on one try after this long with nothing moving: a hung request must not leave the printing
 * screen up for good, but six copies on slow Wi-Fi are a megabyte and may take a minute. "Sent" only
 * means handed to the phone's network buffers, so a bigger body gets longer (100 KB/s) to drain.
 */
export const stallLimitMs = (bytes) => 15000 + bytes / 100;

export const newPrintKey = () => [...crypto.getRandomValues(new Uint8Array(12))].map((b) => b.toString(16).padStart(2, "0")).join("");

/** Worth asking again: no answer at all (network, time limit) or the server's own trouble. */
export const printRetryable = (e) => e?.message !== "locked" && (e?.status === undefined || e.status >= 500);

/** `send(signal, alive)` → the job; call `alive()` whenever bytes move. A second try only when the first got no usable answer. */
export async function printOnce(send, { tries = PRINT_TRIES, stall = stallLimitMs(0), wait = PRINT_RETRY_WAIT_MS } = {}) {
  for (let i = 1; ; i++) {
    const ac = new AbortController();
    let t;
    const alive = () => { clearTimeout(t); t = setTimeout(() => ac.abort(), stall); };
    alive();
    try { return await send(ac.signal, alive); }
    catch (e) { if (i >= tries || !printRetryable(e)) throw e; }
    finally { clearTimeout(t); }
    await new Promise((r) => setTimeout(r, wait));
  }
}

/** POST with upload progress (fetch has none) → { status, body }. */
export function postWatched(url, headers, text, signal, alive) {
  return new Promise((resolve, reject) => {
    const x = new XMLHttpRequest();
    x.open("POST", url);
    for (const [k, v] of Object.entries(headers)) x.setRequestHeader(k, v);
    x.upload.onprogress = x.upload.onload = x.onprogress = alive;
    x.onload = () => { let body = {}; try { body = JSON.parse(x.responseText); } catch {} resolve({ status: x.status, body }); };
    x.onerror = () => reject(new TypeError("network"));
    x.onabort = () => reject(new Error("timed out"));
    signal.addEventListener("abort", () => x.abort());
    x.send(text);
  });
}
