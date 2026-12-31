import { describe, expect, test } from "bun:test";
import { decide, newerRun, type Job, type Run } from "./rerun-lost.ts";

// Recorded from apple.yml and demo-apps.yml runs of this repo (GitHub's jobs and check-run annotation answers, trimmed).
const NOT_ACQUIRED =
  "The job was not acquired by Runner of type hosted even after multiple attempts";
const LOST_COMMUNICATION =
  "The hosted runner lost communication with the server. Anything in your workflow that terminates the runner process, starves it for CPU/Memory, or blocks its network access can cause this error.";

const passed: Job = {
  name: "snapshots",
  conclusion: "success",
  steps: [],
  annotations: [],
};
const notAcquired: Job = {
  name: "uitest (2)",
  conclusion: "cancelled",
  steps: [],
  annotations: [NOT_ACQUIRED],
};
const lostMidway: Job = {
  name: "render (de-dark-b)",
  conclusion: "failure",
  steps: [
    { name: "Set up job", conclusion: "success" },
    { name: "The app against the demo server", conclusion: null },
  ],
  annotations: [LOST_COMMUNICATION],
};
const redTest: Job = {
  name: "render (mac)",
  conclusion: "failure",
  steps: [{ name: "The app against the demo server", conclusion: "failure" }],
  annotations: ["Process completed with exit code 2."],
};
const timedOut: Job = {
  name: "uitest (1)",
  conclusion: "cancelled",
  steps: [{ name: "UI tests", conclusion: "cancelled" }],
  annotations: ["The job has exceeded the maximum execution time of 1h30m0s"],
};
const page: Job = {
  name: "page",
  conclusion: "failure",
  steps: [
    { name: "The page", conclusion: "success" },
    { name: "Every part came back green", conclusion: "failure" },
  ],
  annotations: ["Process completed with exit code 1."],
};

describe("decide", () => {
  test("only lost jobs: run again", () => {
    expect(decide([passed, notAcquired, lostMidway], 1).rerun).toBe(true);
    expect(decide([notAcquired], 2).rerun).toBe(true);
  });

  test("lost beside red: left alone", () => {
    expect(decide([notAcquired, redTest], 1).rerun).toBe(false);
    expect(decide([notAcquired, timedOut], 1).rerun).toBe(false);
    const redThenLost: Job = { ...redTest, annotations: [LOST_COMMUNICATION] };
    expect(decide([redThenLost], 1).rerun).toBe(false);
  });

  test("red alone: left alone", () => {
    expect(decide([passed, redTest], 1).rerun).toBe(false);
    expect(decide([redTest, page], 1).rerun).toBe(false);
  });

  test("third attempt: left alone", () => {
    expect(decide([notAcquired], 3).rerun).toBe(false);
  });

  test("page red only because a part was lost counts with it", () => {
    expect(decide([notAcquired, page], 1).rerun).toBe(true);
    expect(decide([page], 1).rerun).toBe(false);
    expect(decide([notAcquired, redTest, page], 1).rerun).toBe(false);
    const broken: Job = {
      ...page,
      steps: [{ name: "The page", conclusion: "failure" }],
    };
    expect(decide([notAcquired, broken], 1).rerun).toBe(false);
  });

  test("cancelled by a person, or nothing failed: left alone", () => {
    const cancelled: Job = {
      ...notAcquired,
      annotations: ["The operation was canceled."],
    };
    expect(decide([cancelled], 1).rerun).toBe(false);
    expect(decide([passed], 1).rerun).toBe(false);
  });
});

describe("newerRun", () => {
  const run = (over: Partial<Run>): Run => ({
    id: 1,
    workflow_id: 1,
    path: ".github/workflows/apple.yml",
    event: "push",
    status: "completed",
    head_branch: "master",
    run_number: 1,
    run_attempt: 1,
    ...over,
  });
  const newer = (status: string, over: Partial<Run> = {}) =>
    run({ id: 2, run_number: 2, status, ...over });

  test("a master push is left alone only while a newer push waits", () => {
    expect(newerRun(run({}), [newer("pending")])).toBe(2);
    expect(newerRun(run({}), [newer("queued")])).toBe(2);
    expect(newerRun(run({}), [newer("in_progress")])).toBeUndefined();
    expect(newerRun(run({}), [newer("completed")])).toBeUndefined();
    expect(newerRun(run({}), [newer("pending", { event: "schedule" })])).toBeUndefined();
  });

  test("a pull request gives way to any newer run, a dispatch to none", () => {
    expect(newerRun(run({ event: "pull_request" }), [newer("completed")])).toBe(2);
    expect(newerRun(run({ event: "workflow_dispatch" }), [newer("pending")])).toBeUndefined();
  });
});
