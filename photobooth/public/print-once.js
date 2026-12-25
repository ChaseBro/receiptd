// Sending one tap's strip: a key per tap, a time limit, and one quiet second try.
// The Worker prints a key once (src/print-once.ts), so asking again after a lost answer is safe.
// Pure logic (node --test). iOS: BoothCore/PrintOnce.swift (same numbers).

/** Give up on one try after this long: a hung request must not leave the printing screen up for good. */
export const PRINT_TIMEOUT_MS = 15000;
export const PRINT_TRIES = 2;
export const PRINT_RETRY_WAIT_MS = 1000;

export const newPrintKey = () => [...crypto.getRandomValues(new Uint8Array(12))].map((b) => b.toString(16).padStart(2, "0")).join("");

/** Worth asking again: no answer at all (network, time limit) or the server's own trouble. */
export const printRetryable = (e) => e?.message !== "locked" && (e?.status === undefined || e.status >= 500);

/** `send(signal)` → the job; a second try only when the first got no usable answer. */
export async function printOnce(send, { tries = PRINT_TRIES, timeout = PRINT_TIMEOUT_MS, wait = PRINT_RETRY_WAIT_MS } = {}) {
  for (let i = 1; ; i++) {
    const ac = new AbortController(), t = setTimeout(() => ac.abort(), timeout);
    try { return await send(ac.signal); }
    catch (e) { if (i >= tries || !printRetryable(e)) throw e; }
    finally { clearTimeout(t); }
    await new Promise((r) => setTimeout(r, wait));
  }
}
