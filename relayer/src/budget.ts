// One persistent file per funded signer and chain. Only integer strings and public transaction
// identifiers are stored. No payload, signature or private key is written to the file.
import { DatabaseSync } from "node:sqlite";
import { isHash, type Hex } from "viem";

export type Limits = {
  dailyWei: bigint;
  priceCapWei: bigint;
  warnBps: number;
  stopBps: number;
  maxPending: number;
  confirmations: number;
};
export type Snapshot = {
  height: bigint;
  timestamp: bigint;
  balance: bigint; // at the pinned block
  pending: bigint; // pending RPC view, possibly already excluding some of our holds
  gasPrice: bigint;
  gas: bigint;
};
export type Reservation = { id: Hex; hash: Hex; nonce: number; ceiling: string };
export type BudgetState = "NEW_LEDGER" | "BUDGET" | "FEE" | "FUNDS" | "CAPACITY" | "UNCERTAIN" | "RPC" | "CONFLICT" |
  "NETWORK" | "STALE_HEAD" | "POLICY" | "RELEASE";
export class BudgetError extends Error {
  reason: BudgetState;
  constructor(reason: BudgetState) { super(reason); this.reason = reason; }
}
export function loadLimits(x: Record<string, unknown>): Limits {
  function integral(key: string, max: number) {
    const n = x[key];
    if (typeof n !== "number" || !Number.isSafeInteger(n) || n < 1 || n > max) throw Error("Invalid " + key);
    return n;
  }
  function wei(key: string) {
    const v = x[key];
    if (typeof v !== "string" || !/^[1-9][0-9]{0,77}$/.test(v) || BigInt(v) >= 1n << 256n) throw Error("Invalid " + key);
    return BigInt(v);
  }
  const limits = { dailyWei: wei("dailyWei"), priceCapWei: wei("priceCapWei"), warnBps: integral("warnBps", 10000),
    stopBps: integral("stopBps", 10000), maxPending: integral("maxPending", 128), confirmations: integral("confirmations", 1024) };
  if (limits.warnBps >= limits.stopBps) throw Error("Budget thresholds must be strictly ordered");
  return limits;
}

export class Treasury {
  readonly limits: Limits;
  private db: DatabaseSync;

  constructor(path: string, scope: string, limits: Limits) {
    this.limits = loadLimits({ ...limits, dailyWei: String(limits.dailyWei), priceCapWei: String(limits.priceCapWei) });
    this.db = new DatabaseSync(path);
    this.db.exec(`
      PRAGMA busy_timeout = 2000;
      PRAGMA journal_mode = WAL;
      PRAGMA synchronous = FULL;
      CREATE TABLE IF NOT EXISTS control(
        id INTEGER PRIMARY KEY CHECK(id=1), scope TEXT NOT NULL, pause TEXT NOT NULL, healthy INTEGER NOT NULL,
        lastGood INTEGER NOT NULL, lastAccounted INTEGER NOT NULL, warnedDay INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS jobs(
        id TEXT PRIMARY KEY, hash TEXT NOT NULL UNIQUE, nonce INTEGER NOT NULL UNIQUE,
        ceiling TEXT NOT NULL, cost TEXT, finalDay INTEGER, finalBlock INTEGER
      );
      CREATE INDEX IF NOT EXISTS open_jobs ON jobs(cost) WHERE cost IS NULL;
      CREATE INDEX IF NOT EXISTS spend ON jobs(finalDay);
      CREATE TABLE IF NOT EXISTS replacements(
        original TEXT PRIMARY KEY, mined TEXT UNIQUE NOT NULL, reference TEXT NOT NULL, checkedAt INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS messages(
        seq INTEGER PRIMARY KEY, reason TEXT NOT NULL, created INTEGER NOT NULL, ack INTEGER, reference TEXT
      );`);
    this.transaction(() => {
      const row = this.db.prepare("SELECT scope FROM control").get();
      if (row && row.scope !== scope) throw Error("Ledger scope mismatch");
      if (!row) {
        this.db.prepare("INSERT INTO control VALUES(1,?,'NEW_LEDGER',0,-1,-1,-1)").run(scope);
        this.message("NEW_LEDGER");
      }
    });
  }

  private transaction<T>(work: () => T): T {
    this.db.exec("BEGIN IMMEDIATE");
    try {
      const result = work();
      this.db.exec("COMMIT");
      return result;
    } catch (e) {
      this.db.exec("ROLLBACK");
      throw e;
    }
  }

  private message(reason: string) {
    this.db.prepare("INSERT INTO messages(reason,created) VALUES(?,?)").run(reason, Date.now());
  }

  private pause(reason: BudgetState) {
    // An availability problem must not hide an unresolved broadcast.
    if (reason !== "UNCERTAIN" && this.db.prepare("SELECT 1 FROM control WHERE pause='UNCERTAIN'").get() &&
        this.db.prepare("SELECT 1 FROM jobs WHERE cost IS NULL LIMIT 1").get()) {
      this.db.exec("UPDATE control SET healthy=0,lastGood=-1");
      return;
    }
    const change = this.db.prepare("UPDATE control SET pause=?, healthy=0, lastGood=-1 WHERE pause<>? OR healthy>0").run(reason, reason);
    if (change.changes) this.message(reason);
  }

  freeze(reason: BudgetState) {
    this.transaction(() => { this.pause(reason); });
  }

  outstanding(): Reservation[] {
    return this.db.prepare("SELECT id,hash,nonce,ceiling FROM jobs WHERE cost IS NULL ORDER BY nonce")
      .all() as unknown as Reservation[];
  }

  status() {
    // Read one SQLite snapshot, even if a different process acknowledges an alert.
    this.db.exec("BEGIN");
    try {
      const pending = this.outstanding();
      const state = this.db.prepare("SELECT * FROM control").get()!;
      const recovery = !state.pause ? "OPEN"
        : state.pause === "UNCERTAIN" && pending.length ? "RECONCILE"
        : Number(state.healthy) < 2 ? "OBSERVE" : "OPERATOR";
      // Always include the current stop, even if there is a backlog of old signals.
      const current = state.pause
        ? this.db.prepare("SELECT max(seq) AS seq FROM messages WHERE reason=? AND ack IS NULL").get(state.pause)?.seq
        : null;
      const snapshot = {
        heldWei: pending.reduce((total,j) => total + BigInt(j.ceiling), 0n).toString(),
        state, recovery, current, pending,
        reconciled: this.db.prepare("SELECT original,mined,reference,checkedAt FROM replacements ORDER BY checkedAt DESC LIMIT 20").all(),
        signals: this.db.prepare("SELECT seq,reason,created FROM messages WHERE ack IS NULL ORDER BY seq DESC LIMIT 100").all().reverse(),
      };
      this.db.exec("COMMIT");
      return snapshot;
    } catch (error) {
      this.db.exec("ROLLBACK");
      throw error;
    }
  }

  /** Operator command, local file only. Reading /ready cannot acknowledge an incident. */
  acknowledge(seq: number, ref: string, reopen = false) {
    if (!/^[a-zA-Z0-9][a-zA-Z0-9_.-]{1,63}$/.test(ref)) throw Error("Supply an opaque incident reference");
    this.transaction(() => {
      const row = this.db.prepare("SELECT * FROM control").get()!;
      const signal = this.db.prepare("SELECT * FROM messages WHERE seq=? AND ack IS NULL").get(seq);
      if (!signal) throw Error("Unknown or acknowledged signal");
      if (reopen) {
        const last = this.db.prepare("SELECT max(seq) AS seq FROM messages WHERE reason=?").get(row.pause!);
        if (row.pause === "UNCERTAIN" && this.outstanding().length) throw Error("Resolve outstanding broadcasts first");
        if (!row.pause || row.pause !== signal.reason || last?.seq !== seq || Number(row.healthy) < 2) {
          throw Error("Two healthy head observations and the current incident are required");
        }
        this.db.exec("UPDATE control SET pause='',healthy=0,lastGood=-1");
        this.message("RESTORED");
      } else if (row.pause && signal.reason === row.pause &&
                 seq === this.db.prepare("SELECT max(seq) AS seq FROM messages WHERE reason=?").get(row.pause)?.seq) {
        throw Error("Current stop requires an explicit reopen");
      }
      this.db.prepare("UPDATE messages SET ack=?,reference=? WHERE seq=?").run(Date.now(), ref, seq);
    });
  }

  spent(day: bigint): bigint {
    let n = 0n;
    for (const row of this.db.prepare("SELECT cost FROM jobs WHERE finalDay=?").iterate(day)) n += BigInt(String(row.cost));
    return n;
  }

  /** Check prospective admission or reserve a transaction in the same SQLite write lock.
   * A lost reply leaves a hold, also across midnight. An observer never allocates a hold.
   */
  check(s: Snapshot, job?: Omit<Reservation, "ceiling">, monitor = false): bigint {
    if (job && (!isHash(job.id) || !isHash(job.hash) || !Number.isSafeInteger(job.nonce) || job.nonce < 0)) throw Error("Invalid transaction");
    const result = this.transaction((): bigint | BudgetState => {
      const state = this.db.prepare("SELECT * FROM control").get()!;
      const list = this.outstanding();
      const reserved = list.reduce((t, j) => t + BigInt(j.ceiling), 0n);
      const day = s.timestamp / 86400n;
      const ceiling = s.gas * this.limits.priceCapWei;
      const projected = this.spent(day) + reserved + ceiling;
      let reason: BudgetState | undefined;
      if (s.height < BigInt(Number(state.lastAccounted)) || s.timestamp <= 0n || s.gas <= 0n || s.gasPrice <= 0n) reason = "RPC";
      else if (s.gasPrice > this.limits.priceCapWei) reason = "FEE";
      else if (list.length >= this.limits.maxPending) reason = "CAPACITY";
      else if (s.balance < reserved + ceiling || s.pending < ceiling) reason = "FUNDS";
      else if (projected * 10000n >= this.limits.dailyWei * BigInt(this.limits.stopBps)) reason = "BUDGET";
      if (reason) {
        // Capacity clears naturally. Never acknowledge or free an unresolved send because it aged.
        if (reason !== "CAPACITY") this.pause(reason);
        else this.db.exec("UPDATE control SET healthy=0,lastGood=-1 WHERE healthy>0");
        return reason;
      }
      if (state.pause) {
        if (state.pause === "UNCERTAIN" && list.length) return "UNCERTAIN";
        if (monitor && s.height > BigInt(Number(state.lastGood))) {
          this.db.prepare("UPDATE control SET healthy=min(2,healthy+1), lastGood=?").run(s.height);
        }
        return state.pause as BudgetState;
      }
      if (job) {
        const inserted = this.db.prepare("INSERT OR IGNORE INTO jobs(id,hash,nonce,ceiling) VALUES(?,?,?,?)")
          .run(job.id, job.hash, job.nonce, String(ceiling));
        if (!inserted.changes) return "CONFLICT";
        if (projected * 10000n >= this.limits.dailyWei * BigInt(this.limits.warnBps) && Number(state.warnedDay) !== Number(day)) {
          this.message("WARN");
          this.db.prepare("UPDATE control SET warnedDay=?").run(day);
        }
      }
      return ceiling;
    });
    if (typeof result === "string") throw new BudgetError(result);
    return result;
  }

  /** Charge the network fee, including a mined revert. No profile quota is changed here. */
  settle(hash: Hex, height: bigint, timestamp: bigint, cost: bigint, replacement?: { mined: Hex; reference: string }) {
    this.transaction(() => {
      const row = this.db.prepare("SELECT ceiling,cost,finalBlock,finalDay FROM jobs WHERE hash=?").get(hash);
      if (!row || cost < 0n || cost > BigInt(String(row.ceiling)) || height < 1n || timestamp <= 0n) throw Error("Invalid fee evidence");
      if (replacement) {
        if (!isHash(replacement.mined) || !/^[a-zA-Z0-9][a-zA-Z0-9_.-]{1,63}$/.test(replacement.reference) ||
            row.cost !== null || this.db.prepare("SELECT 1 FROM jobs WHERE hash=?").get(replacement.mined) ||
            this.db.prepare("SELECT pause FROM control").get()?.pause !== "UNCERTAIN") throw Error("Invalid replacement evidence");
        this.db.prepare("INSERT INTO replacements VALUES(?,?,?,?)")
          .run(hash, replacement.mined, replacement.reference, Date.now());
      }
      if (row.cost !== null) {
        if (BigInt(String(row.cost)) !== cost || BigInt(Number(row.finalBlock)) !== height || BigInt(Number(row.finalDay)) !== timestamp / 86400n) throw Error("Conflicting fee evidence");
        return;
      }
      this.db.prepare("UPDATE jobs SET cost=?, finalDay=?, finalBlock=? WHERE hash=?")
        .run(String(cost), timestamp / 86400n, height, hash);
      this.db.prepare("UPDATE control SET lastAccounted=max(lastAccounted,?)").run(height);
    });
  }

  close() { this.db.close(); }
}
