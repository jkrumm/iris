// Decides whether a failed run of `apple.yml` or `demo-apps.yml` failed only because GitHub lost its hosted machines, and if so
// starts the failed jobs again (`.github/workflows/rerun-lost.yml`, at most twice). A red or timed-out job leaves the run alone:
// a retry would hide a flaky test.
//
//   bun scripts/rerun-lost.ts --run <id> [--attempt <n>] [--dry-run]
//
// Env: GITHUB_TOKEN, GITHUB_REPOSITORY (owner/name), GITHUB_STEP_SUMMARY (optional).
import { appendFileSync } from "node:fs";
import { parseArgs } from "node:util";

export interface Job {
  name: string;
  conclusion: string | null;
  steps?: { name: string; conclusion: string | null }[];
  /** Messages of the job's check-run annotations. */
  annotations: string[];
}

export interface Decision {
  rerun: boolean;
  reason: string;
}

/** The first attempt plus two reruns. */
const MAX_ATTEMPTS = 3;
const LOST = /was not acquired by Runner of type|runner lost communication with the server/;
const TIMED_OUT = /timed out|exceeded the maximum execution time/;
/** `demo-apps` `page`: its last step is red whenever a `render` part is. Any other red step is its own failure. */
const PAGE = { job: "page", step: "Every part came back green" };

const redSteps = (job: Job): string[] =>
  (job.steps ?? [])
    .filter((step) => step.conclusion === "failure" || step.conclusion === "timed_out")
    .map((step) => step.name);

const isLost = (job: Job): boolean =>
  (job.conclusion === "cancelled" || job.conclusion === "failure") &&
  job.annotations.some((message) => LOST.test(message)) &&
  !job.annotations.some((message) => TIMED_OUT.test(message)) &&
  redSteps(job).length === 0;

const followsLost = (job: Job): boolean =>
  job.name === PAGE.job && job.conclusion === "failure" && redSteps(job).join() === PAGE.step;

export function decide(jobs: Job[], attempt: number): Decision {
  const failed = jobs.filter((job) => !["success", "skipped"].includes(job.conclusion ?? ""));
  const lost = failed.filter(isLost);
  const red = failed.filter((job) => !isLost(job) && !(lost.length > 0 && followsLost(job)));
  const names = (list: Job[]) => list.map((job) => job.name).join(", ");

  if (red.length > 0)
    return {
      rerun: false,
      reason: `left alone, not lost by GitHub: ${names(red)}`,
    };
  if (lost.length === 0) return { rerun: false, reason: "left alone, no job was lost" };
  if (attempt >= MAX_ATTEMPTS)
    return {
      rerun: false,
      reason: `left alone, attempt ${attempt} lost again: ${names(lost)}`,
    };
  return {
    rerun: true,
    reason: `run again, only lost by GitHub: ${names(failed)}`,
  };
}

async function api<T>(path: string, method = "GET"): Promise<T> {
  const url = `https://api.github.com/repos/${process.env["GITHUB_REPOSITORY"]}/${path}`;
  const response = await fetch(url, {
    method,
    headers: {
      Accept: "application/vnd.github+json",
      Authorization: `Bearer ${process.env["GITHUB_TOKEN"]}`,
      "User-Agent": "rerun-lost",
    },
    signal: AbortSignal.timeout(30_000),
  });
  if (!response.ok) throw new Error(`${method} ${path}: ${response.status}`);
  return (await response.json()) as T;
}

export interface Run {
  id: number;
  workflow_id: number;
  path: string;
  event: string;
  status: string;
  head_branch: string;
  run_number: number;
  run_attempt: number;
}

/**
 * A rerun joins the run's concurrency group: on a pull request it would cancel the run of a newer head, and on `demo-apps` or a master
 * push of `apple` it would replace a newer run that waits. A master push that already runs is safe: the rerun queues behind it. The
 * nightly and a dispatch have a group of their own.
 */
export function newerRun(run: Run, others: Run[]): number | undefined {
  const demo = run.path.endsWith("demo-apps.yml");
  if (run.event !== "pull_request" && run.event !== "push" && !demo) return undefined;
  return others.find((other) => {
    if (other.run_number <= run.run_number) return false;
    if (run.event === "pull_request") return true;
    if (demo) return other.status !== "completed";
    return other.event === "push" && !["completed", "in_progress"].includes(other.status);
  })?.id;
}

async function supersededBy(run: Run): Promise<number | undefined> {
  const { workflow_runs } = await api<{ workflow_runs: Run[] }>(
    `actions/workflows/${run.workflow_id}/runs?branch=${encodeURIComponent(run.head_branch)}&per_page=20`,
  );
  return newerRun(run, workflow_runs);
}

async function main(): Promise<void> {
  const { values } = parseArgs({
    options: {
      run: { type: "string" },
      attempt: { type: "string" },
      "dry-run": { type: "boolean" },
    },
  });
  if (!values.run) throw new Error("usage: rerun-lost.ts --run <id> [--attempt <n>] [--dry-run]");

  const run = await api<Run>(`actions/runs/${values.run}`);
  const attempt = values.attempt ? Number(values.attempt) : run.run_attempt;
  const listed = await api<{
    jobs: (Omit<Job, "annotations"> & { id: number })[];
  }>(`actions/runs/${run.id}/attempts/${attempt}/jobs?per_page=100`);
  const jobs = await Promise.all(
    listed.jobs.map(async (job) => ({
      ...job,
      annotations: ["success", "skipped"].includes(job.conclusion ?? "")
        ? []
        : (await api<{ message: string }[]>(`check-runs/${job.id}/annotations`)).map(
            (annotation) => annotation.message,
          ),
    })),
  );

  let { rerun, reason } = decide(jobs, attempt);
  const newer = rerun ? await supersededBy(run) : undefined;
  if (newer) [rerun, reason] = [false, `left alone, run ${newer} is newer on this branch`];
  if (rerun && !values["dry-run"]) await api(`actions/runs/${run.id}/rerun-failed-jobs`, "POST");

  const line = `${values["dry-run"] ? "dry run, " : ""}run ${run.id} attempt ${attempt}: ${reason}`;
  console.log(line);
  if (process.env["GITHUB_STEP_SUMMARY"])
    appendFileSync(process.env["GITHUB_STEP_SUMMARY"], `${line}\n`);
}

if (import.meta.main) await main();
