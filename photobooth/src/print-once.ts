// One tap on Print = one job, even when the booth never hears the 201 and asks again.
//
// The booth sends the same `key` with every try of one tap. The job id comes from the key, and the
// PrinterQueue Durable Object takes an id once (enqueueOnce): check and enqueue are one step there, so
// tries that overlap, or come after the strip printed, get the first answer instead of a second strip.
// Every try writes its own file: the printer's ack deletes the first one's, never one another try needs.

import type { JobSignal } from "../../worker/src/queue-core";

export const PRINT_KEY_RE = /^[A-Za-z0-9-]{8,64}$/;
export const jobIdFor = (key: string) => `booth-k-${key}`;

export type PrintReply = { id: string; ids: string[]; copies: number; status: "pending"; position: number; repeat?: true };

type Deps = {
  r2: { put(k: string, v: Uint8Array, o?: object): Promise<unknown>; delete(k: string): Promise<unknown> };
  enqueue(sig: JobSignal): Promise<{ depth: number }>;
  enqueueOnce(sig: JobSignal): Promise<{ depth: number; repeat: boolean }>;
};

/** `key` null (an older client): always a new job. `freshId` names this try, and its file. */
export async function printOnce(d: Deps, key: string | null, freshId: string, copies: number, contentType: string, bin: Uint8Array): Promise<PrintReply> {
  const id = key ? jobIdFor(key) : freshId;
  const sig: JobSignal = { jobId: id, r2Key: `jobs/${freshId}.bin`, contentType, createdAt: Date.now() };
  await d.r2.put(sig.r2Key, bin, { httpMetadata: { contentType } });
  // If this throws the job may still be queued (a lost reply), so its file stays.
  const r = key ? await d.enqueueOnce(sig) : { ...(await d.enqueue(sig)), repeat: false };
  if (r.repeat) await d.r2.delete(sig.r2Key).catch(() => {});
  return { id, ids: [id], copies, status: "pending", position: r.depth, ...(r.repeat ? { repeat: true as const } : {}) };
}
