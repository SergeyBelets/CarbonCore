import { test } from "node:test";
import { businessRun } from "./business-run.ts";

test("four UTC counters, two annual releases and independent service while four receipts wait",
  { timeout: 240_000 }, t => businessRun(t, "compatibility"));
