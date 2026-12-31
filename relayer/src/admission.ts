// Single signer, bounded verification and per-organisation round robin after authentication.
// A job which has left the queue can never be dispatched by a late timer.
export class Busy extends Error {}

type Waiter = {
  run: () => void;
  cancel: () => void;
  deadline: number;
  timer: ReturnType<typeof setTimeout>;
};

export class Admission {
  private verifying = 0;
  private active = new Set<string>();
  private groups = new Map<string, number>();
  private waiting = new Map<string, Set<Waiter>>();
  private depth = 0;
  private sending = false;
  private previous: string | null = null;
  private readonly capacity: number;
  private readonly waitMs: number;

  constructor(capacity: number, waitMs: number) {
    if (!Number.isSafeInteger(capacity) || capacity < 1 || !Number.isSafeInteger(waitMs) || waitMs < 1) {
      throw new Error("Relay capacity and wait time must be positive integers");
    }
    this.capacity = capacity;
    this.waitMs = waitMs;
  }

  get hasCapacity(): boolean {
    return this.verifying < this.capacity && this.active.size < this.capacity * 2 && this.depth < this.capacity;
  }

  async verify<T>(work: () => Promise<T>): Promise<T> {
    if (this.verifying >= this.capacity) throw new Busy("Verification capacity reached");
    this.verifying++;
    try { return await work(); }
    finally { this.verifying--; }
  }

  async admit<T>(signer: string, profile: bigint, work: () => Promise<T>, group?: string, groupLimit = this.capacity): Promise<T> {
    const keys = ["s:" + signer.toLowerCase(), "p:" + profile.toString()];
    const count = group ? this.groups.get(group) ?? 0 : 0;
    if (this.active.size >= 2 * this.capacity || keys.some((key) => this.active.has(key)) || count >= groupLimit) {
      throw new Busy("Signer, profile or relay is busy");
    }
    keys.forEach((key) => this.active.add(key));
    if (group) this.groups.set(group, count + 1);
    try { return await work(); }
    finally {
      keys.forEach((key) => this.active.delete(key));
      if (group) {
        const remaining = this.groups.get(group)! - 1;
        if (remaining === 0) this.groups.delete(group);
        else this.groups.set(group, remaining);
      }
    }
  }

  private take(group: string): Promise<void> {
    if (!this.sending) {
      this.sending = true;
      this.previous = group;
      return Promise.resolve();
    }
    if (this.depth >= this.capacity) throw new Busy("Signing queue full");
    return new Promise<void>((resolve, reject) => {
      const bucket = this.waiting.get(group) ?? new Set<Waiter>();
      const cancel = () => reject(new Busy("Signing queue deadline elapsed"));
      const job: Waiter = {
        run: resolve, cancel, deadline: performance.now() + this.waitMs,
        timer: setTimeout(() => {
          if (!bucket.delete(job)) return;
          this.depth--;
          if (!bucket.size) this.waiting.delete(group);
          cancel();
        }, this.waitMs),
      };
      bucket.add(job);
      this.depth++;
      this.waiting.set(group, bucket);
    });
  }

  private release() {
    while (this.depth > 0) {
      const [group, bucket] = this.waiting.entries().next().value!;
      this.waiting.delete(group);
      if (group === this.previous && this.waiting.size) {
        this.waiting.set(group, bucket);
        continue;
      }
      const job = bucket.values().next().value!;
      bucket.delete(job);
      this.depth--;
      clearTimeout(job.timer);
      if (bucket.size) this.waiting.set(group, bucket);
      if (job.deadline <= performance.now()) { job.cancel(); continue; }
      this.previous = group;
      job.run();
      return;
    }
    this.sending = false;
  }

  async submit<T>(work: () => Promise<T>, group = "default"): Promise<T> {
    await this.take(group);
    try { return await work(); }
    finally { this.release(); }
  }
}
