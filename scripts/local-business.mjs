import test from "node:test";
import { businessRun } from "../relayer/test/business-run.ts";

const mode = process.argv[2] ?? "smoke";
if (!["inventory", "smoke", "pilot"].includes(mode)) throw Error("Select inventory, smoke or pilot");
test("strict business fixture " + mode, { timeout: 1800000 }, t => businessRun(t, mode));
