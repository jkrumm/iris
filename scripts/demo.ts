#!/usr/bin/env bun
/**
 * `make demo`: boots iris-server like scripts/e2e.ts (free port, IRIS_FAKES=1, a temp data dir) and drives it through public HTTP only,
 * as outside agents and as a device would (scripts/demo/scenarios.ts). Every step asserts its result. The artifacts the scenarios name are
 * rendered through the built web/ page with Playwright at 390 px and 900 px, light and dark, into one self-contained page:
 * .artifacts/demo/index.html, grouped by scenario, with the step log beside the pictures.
 *
 *   make demo                      # every scenario (about 65 s warm: a pin has to wait out its 60 s stale floor)
 *   bun scripts/demo.ts --only ask-roundtrip,ask-lapse [--no-render] [--out <dir>] [--apps <dir>]
 */
import { mkdir, mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { parseArgs } from "node:util";
import { readAppShots } from "./demo/apps";
import { demoPage, type ScenarioResult, type Shown } from "./demo/page";
import { openRenderer, type Renderer } from "./demo/render";
import {
  client,
  scenarios,
  type Client,
  type Artifact,
  type Scenario,
  type ScenarioContext,
  type Step,
} from "./demo/scenarios";

const ROOT = dirname(import.meta.dir);
const HEALTH_DEADLINE_MS = 20_000;
const TAIL_LINES = 60;
const DEFAULT_POLL_SECONDS = 20;

export interface DemoOptions {
  /** Scenario ids to run; every scenario when empty. */
  only?: string[];
  /** Render the artifacts into the page. Off: the server round trips only. */
  render?: boolean;
  /** The phone never answers, so every ask that needs an answer must fail the run (the test of the harness itself). */
  withholdAnswers?: boolean;
  /** Seconds a sender long-polls for an answer. */
  pollSeconds?: number;
  /** Where the page goes; none written when unset. */
  outDir?: string;
  /** The pictures `make demo-apple` took (scripts/demo-apps.ts `--out`): added to the page when set. */
  appsDir?: string;
  log?: (line: string) => void;
}

export interface DemoRun {
  results: ScenarioResult[];
  seconds: number;
}

export interface DemoServer {
  base: string;
  /** The bearer tokens of the three callers. The phone is registered as a device. */
  tokens: Record<"builder" | "reports" | "phone", string>;
  clients: { builder: Client; reports: Client; phone: Client };
  /** The last lines of the server's own output, for a failure report. */
  tail(): string;
  stop(): Promise<void>;
}

function freePort(): number {
  const listener = Bun.serve({ port: 0, fetch: () => new Response() });
  const port = listener.port;
  void listener.stop(true);
  if (port === undefined) throw new Error("no free port");
  return port;
}

async function waitHealthy(base: string, server: Bun.Subprocess, deadlineMs: number) {
  const deadline = Date.now() + deadlineMs;
  while (Date.now() < deadline) {
    if (server.exitCode !== null) throw new Error(`server exited ${server.exitCode} during boot`);
    const res = await fetch(`${base}/health`).catch(() => null);
    if (res?.ok) return;
    await Bun.sleep(200);
  }
  throw new Error(`server not healthy within ${deadlineMs / 1000}s`);
}

/**
 * Boots iris-server like scripts/e2e.ts does (free port, IRIS_FAKES=1, a temp data dir) and registers the phone. Shared by `make demo`
 * and `make demo-apple` (scripts/demo-apps.ts), where the apps are the phone.
 */
export async function startDemoServer(
  options: { healthDeadlineMs?: number } = {},
): Promise<DemoServer> {
  const dataDir = await mkdtemp(join(tmpdir(), "iris-demo-"));
  const port = freePort();
  const base = `http://127.0.0.1:${port}`;
  const tokens = Object.fromEntries(
    ["builder", "reports", "phone"].map((name) => [name, `${name}-${crypto.randomUUID()}`]),
  ) as DemoServer["tokens"];
  const output: string[] = [];
  const capture = async (stream: ReadableStream<Uint8Array>) => {
    for await (const chunk of stream) output.push(new TextDecoder().decode(chunk));
  };

  const server = Bun.spawn(["bun", "server/src/index.ts"], {
    cwd: ROOT,
    stdout: "pipe",
    stderr: "pipe",
    env: {
      ...process.env,
      IRIS_FAKES: "1",
      HOST: "127.0.0.1",
      PORT: String(port),
      IRIS_DATA: dataDir,
      IRIS_DEVICE_TOKENS: Object.entries(tokens)
        .map(([name, token]) => `${token}=${name}`)
        .join(","),
      OTEL_EXPORTER_OTLP_ENDPOINT: "",
    },
  });
  void capture(server.stdout as ReadableStream<Uint8Array>);
  void capture(server.stderr as ReadableStream<Uint8Array>);
  const stop = async () => {
    server.kill();
    // A server stuck in disk wait does not answer the signal: it is given up on, the run goes on.
    await Promise.race([server.exited, Bun.sleep(15_000)]);
    await rm(dataDir, { recursive: true, force: true });
  };

  try {
    await waitHealthy(base, server, options.healthDeadlineMs ?? HEALTH_DEADLINE_MS);
    const phone = client(base, tokens.phone);
    const registered = await phone.post("/devices/register", {
      name: "demo phone",
      platform: "ios",
    });
    if (registered.status !== 200)
      throw new Error(`the phone could not register (${registered.status})`);
    return {
      base,
      tokens,
      clients: {
        builder: client(base, tokens.builder),
        reports: client(base, tokens.reports),
        phone,
      },
      tail: () => output.join("").split("\n").slice(-TAIL_LINES).join("\n"),
      stop,
    };
  } catch (err) {
    process.stderr.write(`${output.join("").split("\n").slice(-TAIL_LINES).join("\n")}\n`);
    await stop();
    throw err;
  }
}

async function runScenario(
  scenario: Scenario,
  base: ScenarioContext,
  renderer: Renderer | undefined,
  pending: Promise<unknown>[],
): Promise<ScenarioResult> {
  const steps: Step[] = [];
  const shown: Shown[] = [];
  const ctx: ScenarioContext = {
    ...base,
    async step(label, fn) {
      const started = performance.now();
      const entry: Step = { label, ok: false, ms: 0 };
      steps.push(entry);
      try {
        const value = await fn();
        entry.ok = true;
        return value;
      } finally {
        entry.ms = Math.round(performance.now() - started);
      }
    },
    show(title: string, artifact: Artifact) {
      const entry: Shown = { title, kind: artifact.kind, pictures: [] };
      shown.push(entry);
      if (!renderer) return;
      pending.push(
        renderer.render(artifact, scenario.locale ?? "en").then((pictures) => {
          entry.pictures = pictures;
        }),
      );
    },
  };
  const result: ScenarioResult = {
    id: scenario.id,
    title: scenario.title,
    summary: scenario.summary,
    steps,
    shown,
  };
  try {
    await scenario.run(ctx);
  } catch (err) {
    const failed = steps.findLast((step) => !step.ok);
    result.failure = `${failed ? `step "${failed.label}": ` : ""}${err instanceof Error ? err.message : String(err)}`;
  }
  return result;
}

/** Boots the server, runs the scenarios, renders their artifacts, writes the page. Throws when any scenario failed (after writing it). */
export async function runDemo(options: DemoOptions = {}): Promise<DemoRun> {
  const started = performance.now();
  const log = options.log ?? ((line: string) => process.stdout.write(`${line}\n`));
  const selected = scenarios.filter((s) => !options.only?.length || options.only.includes(s.id));
  const unknown = (options.only ?? []).filter((id) => !scenarios.some((s) => s.id === id));
  if (unknown.length > 0) throw new Error(`unknown scenario: ${unknown.join(", ")}`);

  const demo = await startDemoServer();
  let renderer: Renderer | undefined;
  try {
    renderer = options.render === false ? undefined : await openRenderer();
    log(`demo: server on ${demo.base}, ${selected.length} scenarios`);

    const { builder, reports, phone } = demo.clients;
    const pollSeconds = options.pollSeconds ?? DEFAULT_POLL_SECONDS;
    const context = {
      builder,
      reports,
      phone,
      pollSeconds,
      phoneAnswers: async (askId: string, body: { option?: string; text?: string }) =>
        options.withholdAnswers ? undefined : phone.post(`/asks/${askId}/answer`, body),
    } as ScenarioContext;

    const pending: Promise<unknown>[] = [];
    const results = await Promise.all(
      selected.map(async (scenario) => {
        const result = await runScenario(scenario, context, renderer, pending);
        log(
          `  ${result.failure ? "FAIL" : "ok  "} ${scenario.id} (${result.steps.length} steps, ${result.shown.length} artifacts)`,
        );
        return result;
      }),
    );
    await Promise.all(pending);

    const seconds = Math.round((performance.now() - started) / 1000);
    if (options.outDir) {
      await mkdir(options.outDir, { recursive: true });
      const path = join(options.outDir, "index.html");
      const apps = options.appsDir ? await readAppShots(options.appsDir) : undefined;
      await Bun.write(path, demoPage({ results, seconds, ...(apps ? { apps } : {}) }));
      log(`demo: wrote ${path}`);
    }
    const failed = results.filter((result) => result.failure);
    if (failed.length > 0) {
      throw new Error(failed.map((result) => `${result.id}: ${result.failure}`).join("\n"));
    }
    log(`demo: ${results.length} scenarios passed in ${seconds} s`);
    return { results, seconds };
  } catch (err) {
    log(`demo: failed; the last ${TAIL_LINES} lines of the server's output:`);
    log(demo.tail());
    throw err;
  } finally {
    await renderer?.close().catch(() => undefined);
    await demo.stop();
  }
}

if (import.meta.main) {
  const { values } = parseArgs({
    options: {
      only: { type: "string" },
      "no-render": { type: "boolean" },
      out: { type: "string" },
      apps: { type: "string" },
    },
  });
  const only = values.only?.split(",").filter(Boolean);
  await runDemo({
    ...(only ? { only } : {}),
    render: values["no-render"] !== true,
    outDir: values.out ?? join(ROOT, ".artifacts", "demo"),
    ...(values.apps ? { appsDir: values.apps } : {}),
  }).catch((err: unknown) => {
    process.stderr.write(`demo: ${err instanceof Error ? err.message : String(err)}\n`);
    process.exit(1);
  });
}
