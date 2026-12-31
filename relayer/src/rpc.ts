// One limiter per relayer RPC endpoint. The hosted indexer has an independent upstream.
// Idle shares are available to every class. No second upstream call is created by a timeout.
import { AsyncLocalStorage } from "node:async_hooks";
import { Busy } from "./admission.ts";

export type Lane = "read" | "finish" | "start" | "sync";
const current = new AsyncLocalStorage<Lane>();
export const inLane = <T>(lane: Lane, run: () => T) => current.run(lane, run);
const names: Lane[] = ["read", "finish", "start", "sync"];
type Job = { start: () => void; expire: () => void; deadline: number };

export class RpcQueue {
  private live = 0;
  private index = 0;
  private cycle: Lane[] = [];
  private seats: number;
  private bound: number;
  private waitMs: number;
  private queues: Record<Lane, Set<Job>> = { read: new Set(), finish: new Set(), start: new Set(), sync: new Set() };
  private counts: Record<Lane, number> = { read: 0, finish: 0, start: 0, sync: 0 };
  private maxPerSecond: number;
  private times: number[] = [];
  private timer?: ReturnType<typeof setTimeout>;

  constructor(seats: number, bound: number, waitMs: number, weights: readonly number[], maxPerSecond = 0) {
    if (weights.length !== 4 || weights.reduce((s, w) => s + w, 0) > 100 ||
        [...weights, seats, waitMs, bound, maxPerSecond + 1].some(v => !Number.isSafeInteger(v) || v < 1)) {
      throw Error("Invalid RPC scheduling policy");
    }
    this.seats = seats;
    this.bound = bound;
    this.waitMs = waitMs;
    this.maxPerSecond = maxPerSecond;
    // Smooth weighted round-robin, e.g. 4 / 2 / 3 / 1 while all queues have work.
    const n = weights.reduce((s, w) => s + w, 0);
    const credit = names.map(() => 0);
    for (let k = 0; k < n; k++) {
      weights.forEach((w, j) => { credit[j] += w; });
      const j = credit.indexOf(Math.max(...credit));
      credit[j] -= n;
      this.cycle.push(names[j]!);
    }
  }

  get counters() { return { ...this.counts }; }

  async run<T>(lane: Lane, work: () => Promise<T>, signal?: AbortSignal): Promise<T> {
    signal?.throwIfAborted();
    if (this.queues[lane].size >= this.bound) throw new Busy("RPC queue is full");
    await new Promise<void>((resolve, reject) => {
      const q = this.queues[lane];
      const cleanup = () => {
        q.delete(job);
        clearTimeout(timer);
        signal?.removeEventListener("abort", expire);
      };
      const expire = () => { cleanup(); reject(new Busy("RPC queue deadline elapsed")); };
      const timer = setTimeout(expire, this.waitMs);
      const job: Job = { deadline: performance.now() + this.waitMs, expire, start() { cleanup(); resolve(); } };
      signal?.addEventListener("abort", expire, { once: true });
      q.add(job);
      this.drain();
    });
    try { signal?.throwIfAborted(); return await work(); }
    finally { this.live--; this.drain(); }
  }

  private drain() {
    while (this.live < this.seats && names.some(k => this.queues[k].size)) {
      const now = performance.now();
      if (this.maxPerSecond) {
        while (this.times.length && now - this.times[0]! >= 1000) this.times.shift();
        if (this.times.length >= this.maxPerSecond) {
          this.timer ??= setTimeout(() => { this.timer = undefined; this.drain(); }, Math.ceil(1000 + this.times[0]! - now));
          return;
        }
      }
      const lane = this.cycle[this.index]!;
      this.index = (this.index + 1) % this.cycle.length;
      const job = this.queues[lane].values().next().value;
      if (!job) continue;
      if (job.deadline <= now) { job.expire(); continue; }
      if (this.maxPerSecond) this.times.push(now);
      this.live++;
      this.counts[lane]++;
      job.start();
    }
  }

  fetch: typeof fetch = (input, init) => this.run(current.getStore() ?? "start",
    () => fetch(input, init), init?.signal ?? (input instanceof Request ? input.signal : undefined));
}
