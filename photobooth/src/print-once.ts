// One tap on Print = one job, even when the booth never hears the 201 and asks again.
//
// The booth sends the same `key` with every try of one tap. The job id comes from the key, and a
// small marker (JOBS_R2 print-keys/<key>.json, strongly consistent) is written once the job is
// queued. A repeat finds the marker, or the job still in the queue, and gets the first answer back
// instead of a second strip. No marker and no queued job → the first try never got here: print it.

import type { JobSignal, JobStatus } from "../../worker/src/queue-core";

export const PRINT_KEY_RE = /^[A-Za-z0-9-]{8,64}$/;
export const markerKey = (key: string) => `print-keys/${key}.json`;
export const jobIdFor = (key: string) => `booth-k-${key}`;

export type PrintReply = { id: string; ids: string[]; copies: number; status: "pending"; position: number; repeat?: true };

type Deps = {
  r2: { get(k: string): Promise<{ text(): Promise<string> } | null>; put(k: string, v: string | Uint8Array, o?: object): Promise<unknown> };
  enqueue(sig: JobSignal): Promise<{ depth: number }>;
  status(jobId: string): Promise<JobStatus>;
};

/** `key` null (an older client): always a new job under `freshId`. */
export async function printOnce(d: Deps, key: string | null, freshId: string, copies: number, contentType: string, bin: () => Uint8Array): Promise<PrintReply> {
  const id = key ? jobIdFor(key) : freshId;
  if (key) {
    const m = await d.r2.get(markerKey(key));
    if (m) {
      try { return { ...(JSON.parse(await m.text()) as PrintReply), repeat: true }; } catch { /* unreadable: fall through */ }
    }
    const s = await d.status(id);
    if (s.status !== "completed") return { id, ids: [id], copies, status: "pending", position: s.position, repeat: true };
  }
  const sig: JobSignal = { jobId: id, r2Key: `jobs/${id}.bin`, contentType, createdAt: Date.now() };
  await d.r2.put(sig.r2Key, bin(), { httpMetadata: { contentType } });
  const { depth } = await d.enqueue(sig);
  const reply: PrintReply = { id, ids: [id], copies, status: "pending", position: depth };
  // The strip is queued: a marker that fails to write must not turn this into an error.
  if (key) await d.r2.put(markerKey(key), JSON.stringify(reply)).catch(() => {});
  return reply;
}
