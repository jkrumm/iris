#!/usr/bin/env bun
/**
 * `make demo-apple`: the real iPhone app (in the simulator) and the real Mac app, each against an iris-server this script starts
 * (scripts/demo.ts `startDemoServer`), walked through the Agents scenarios with a picture at each step:
 *
 *   iPhone  de light (the walk), de dark (the walk), de at an accessibility text size (the walk), de light (the empty tab)
 *   Mac     de light and dark (the three columns on a conversation with a question, a table, a chart and a report; the viewer on
 *           the chart; the Agents view), each a window picture with nothing laid over it that fails when a web view is one colour
 *
 * Every scene has its own time limit and the manifest is rewritten after each one, so a scene that hangs costs its picture and a runner that
 * stops the script (the step's time limit) still leaves the manifest, with the scene it stopped in and the scenes it never reached named
 * as problems. Each scene logs how long it took.
 *
 * The iPhone walk is the XCUITest class `AgentsDemoUITests` (it taps, this script is the sender: it seeds the questions and pins and
 * reports the outcome of the answered one); the Mac draws its own windows (`-IrisMacDemo`, MacSnapshotRun). Each iPhone run gets a fresh
 * server, so every configuration starts from the same state. The pictures and a manifest go to `--out`; `bun scripts/demo.ts --apps <dir>`
 * adds them to the demo page. The script exits non-zero when any run or step broke, after writing what it has (a failed run leaves the
 * picture of where it stopped).
 *
 * In CI the walk runs as one matrix job per part (`--scene de-light --group a|b`, `--scene de-dark --group a|b`, `--scene de-large`, `--only mac --group a|b`), each on its own
 * runner, and `merge` puts the parts together for the page.
 *
 * Hosted CI renders, not the mini: the app builds are the Makefile target's (`make demo-apple` builds first), and it refuses outside CI.
 */
import { cp, mkdir, mkdtemp, readFile, readdir, rm, writeFile, copyFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import { parseArgs } from "node:util";
import { startDemoServer } from "./demo";
import {
  describeStep,
  reportWhenAnswered,
  seedAgents,
  seedMacLibrary,
  seedMemo,
  seedPins,
  seedPictures,
  seedPosts,
  seedPreviews,
  seedTopics,
  type AppShot,
  type AppsManifest,
  type Responder,
} from "./demo/apps";

const ROOT = dirname(import.meta.dir);
const MAC_DEADLINE_MS = 240_000;
/** One iPhone scene: the whole xcodebuild, simulator boot, the walk and the one retry of a stalled runner. */
const IOS_DEADLINE_MS = 20 * 60_000;
/** After the stop signal a scene's process gets this long to leave, then it is killed. */
const KILL_GRACE_MS = 20_000;
/** After a process has exited, a child that kept its pipes open is not waited for longer than this. */
const PIPE_GRACE_MS = 5_000;
/** A booted simulator keeps the hosted runner's few cores busy for a while: the server's start then takes far longer than the 20 s of a quiet host. */
const SERVER_HEALTH_DEADLINE_MS = 300_000;
/** The simulator's first boot on a hosted runner took 1.5 to 11 min (it is slimmed on that boot); every scene after the first restarts it. */
const BOOT_DEADLINE_MS = 12 * 60_000;
/**
 * The simulator's first boot with scripts/sim-slim: it boots the device, disables the services no scene touches and shuts it down, so the
 * boot after it starts a fraction of the ~200 processes. On the 3-core, 7 GB hosted runner the stock simulator kept every core busy for the
 * whole job: an accessibility query took 6 min, the iris-server of a scene needed 300 s to answer and a second xcodebuild never started its test.
 */
const SLIM_DEADLINE_MS = 15 * 60_000;
/** Reading the pictures out of a result bundle: a bundle that a stopped run left half written must not hold the scene. */
const EXPORT_DEADLINE_MS = 3 * 60_000;
/** An iPhone scene whose xcodebuild has not started its test after this long is stuck in the runner (boot, runner install): it is started again. */
const START_STALL_MS = 8 * 60_000;
const TAIL_LINES = 40;

interface IosRun {
  test:
    | "testWalk"
    | "testEmpty"
    | "testPictures"
    | "testTopics"
    | "testPreviews"
    | "testPosts"
    | "testTake"
    | "testCall";
  config: "de-light" | "de-dark" | "de-large";
  /** What the server holds before the app starts. */
  seed: "agents" | "pictures" | "topics" | "previews" | "posts" | "none";
  /** The part of its configuration this run is in: `a` (the walk and the empty tab) or `b` (the rest), one job each. */
  group: "a" | "b";
  /** The steps the test attaches when it passes. */
  steps: string[];
}

const WALK = ["agents-open", "pins", "answered", "outcome", "report"];
const PICTURE_STEPS = ["verlauf", "pictures", "details"];
const POSTS_STEPS = ["posts-chats", "posts-thread"];
const TAKE_STEPS = ["take-sent", "take-streaming", "take-done"];
const CALL_STEPS = ["call-row-off", "call-row-on", "call-idle", "call-working", "call-minimized"];
const PREVIEW_STEPS = ["previews-thread", "previews-row", "previews-clipped", "previews-gallery"];

export const IOS_RUNS: IosRun[] = [
  { test: "testWalk", config: "de-light", seed: "agents", group: "a", steps: WALK },
  { test: "testWalk", config: "de-dark", seed: "agents", group: "a", steps: WALK },
  { test: "testWalk", config: "de-large", seed: "agents", group: "a", steps: WALK },
  { test: "testEmpty", config: "de-light", seed: "none", group: "a", steps: ["empty"] },
  { test: "testPictures", config: "de-light", seed: "pictures", group: "b", steps: PICTURE_STEPS },
  { test: "testPictures", config: "de-dark", seed: "pictures", group: "b", steps: PICTURE_STEPS },
  {
    test: "testTopics",
    config: "de-light",
    seed: "topics",
    group: "b",
    steps: ["topics-chips", "topic-open"],
  },
  {
    test: "testTopics",
    config: "de-dark",
    seed: "topics",
    group: "b",
    steps: ["topics-chips", "topic-open"],
  },
  { test: "testPreviews", config: "de-light", seed: "previews", group: "b", steps: PREVIEW_STEPS },
  { test: "testPreviews", config: "de-dark", seed: "previews", group: "b", steps: PREVIEW_STEPS },
  { test: "testPosts", config: "de-light", seed: "posts", group: "b", steps: POSTS_STEPS },
  { test: "testPosts", config: "de-dark", seed: "posts", group: "b", steps: POSTS_STEPS },
  { test: "testTake", config: "de-light", seed: "none", group: "b", steps: TAKE_STEPS },
  { test: "testTake", config: "de-dark", seed: "none", group: "b", steps: TAKE_STEPS },
  { test: "testCall", config: "de-light", seed: "none", group: "b", steps: CALL_STEPS },
  { test: "testCall", config: "de-dark", seed: "none", group: "b", steps: CALL_STEPS },
];

export const MAC_PICTURES = [
  { name: "window-shell", step: "window-shell", config: "light", part: "a" },
  { name: "window-shell-dark", step: "window-shell", config: "dark", part: "a" },
  { name: "window-viewer", step: "window-viewer", config: "light", part: "a" },
  { name: "window-viewer-dark", step: "window-viewer", config: "dark", part: "a" },
  { name: "window-agents", step: "window-agents", config: "light", part: "b" },
  { name: "window-agents-dark", step: "window-agents", config: "dark", part: "b" },
  { name: "window-library-chats", step: "window-library-chats", config: "light", part: "a" },
  { name: "window-library-chats-dark", step: "window-library-chats", config: "dark", part: "a" },
  {
    name: "window-library-transcripts",
    step: "window-library-transcripts",
    config: "light",
    part: "a",
  },
  {
    name: "window-library-transcripts-dark",
    step: "window-library-transcripts",
    config: "dark",
    part: "a",
  },
  { name: "window-library-all", step: "window-library-all", config: "light", part: "a" },
  { name: "window-library-all-dark", step: "window-library-all", config: "dark", part: "a" },
  {
    name: "window-library-favorites",
    step: "window-library-favorites",
    config: "light",
    part: "a",
  },
  {
    name: "window-library-favorites-dark",
    step: "window-library-favorites",
    config: "dark",
    part: "a",
  },
  { name: "window-library-archive", step: "window-library-archive", config: "light", part: "a" },
  {
    name: "window-library-archive-dark",
    step: "window-library-archive",
    config: "dark",
    part: "a",
  },
  { name: "window-filter", step: "window-filter", config: "light", part: "a" },
  { name: "window-filter-dark", step: "window-filter", config: "dark", part: "a" },
  { name: "window-previews", step: "window-previews", config: "light", part: "b" },
  { name: "window-previews-dark", step: "window-previews", config: "dark", part: "b" },
  { name: "window-gallery", step: "window-gallery", config: "light", part: "b" },
  { name: "window-gallery-dark", step: "window-gallery", config: "dark", part: "b" },
  { name: "window-posts", step: "window-posts", config: "light", part: "b" },
  { name: "window-posts-dark", step: "window-posts", config: "dark", part: "b" },
] as const;

interface Options {
  out: string;
  destination: string;
  derivedData: string;
  retry?: string;
  only?: "ios" | "mac";
  /** Run only the iPhone scenes whose label contains this (`testEmpty`, `de-dark`); with it the Mac does not run. */
  scene?: string;
  /** Run only the iPhone scenes of this group (`a` or `b`, see IosRun). */
  group?: string;
  /** Set once the simulator is booted: the destination that points at it. */
  booted?: string;
  /** The simulator's id, looked up once: a wedged CoreSimulator no longer lists its devices. */
  udid?: string;
  /** True from a boot until a scene starts on it: the next scene then needs no restart. */
  fresh?: boolean;
  /** The services of the simulator are disabled already (scripts/sim-slim ran). */
  slimmed?: boolean;
}

interface Collected {
  shots: AppShot[];
  problems: string[];
  /** The scene that is running, for a stop that comes from outside. */
  current?: string | undefined;
  /** The scenes not started yet. */
  waiting: string[];
}

const tail = (text: string) => text.split("\n").slice(-TAIL_LINES).join("\n");

const sceneLabel = (iosRun: IosRun) => `iPhone ${iosRun.config} (${iosRun.test})`;
const MAC_LABEL = "Mac";
// The Mac walk's label, with its part when the walk runs in two (`--group a|b`).
const macLabel = (group?: string) => (group ? `${MAC_LABEL} ${group}` : MAC_LABEL);

async function drain(stream: ReadableStream<Uint8Array>, sink: { text: string }) {
  const decoder = new TextDecoder();
  try {
    for await (const chunk of stream) sink.text += decoder.decode(chunk, { stream: true });
  } catch {
    // The stream ended with its process.
  }
}

/**
 * Runs a command to its end, or to `deadlineMs`: then it gets SIGINT (xcodebuild closes its result bundle on it), and SIGKILL after
 * `KILL_GRACE_MS`. A child that keeps the pipes open after the command is gone does not hold the script.
 */
async function run(
  command: string[],
  env: Record<string, string>,
  deadlineMs?: number,
  stall?: { afterMs: number; marker: RegExp },
) {
  const proc = Bun.spawn(command, {
    cwd: ROOT,
    env: { ...process.env, ...env },
    stdout: "pipe",
    stderr: "pipe",
  });
  const out = { text: "" };
  const err = { text: "" };
  const reading = Promise.all([drain(proc.stdout, out), drain(proc.stderr, err)]);
  let timedOut = false;
  let stalled = false;
  let hardKill: ReturnType<typeof setTimeout> | undefined;
  const stop = () => {
    proc.kill("SIGINT");
    hardKill = setTimeout(() => proc.kill("SIGKILL"), KILL_GRACE_MS);
  };
  const limit =
    deadlineMs === undefined
      ? undefined
      : setTimeout(() => {
          timedOut = true;
          stop();
        }, deadlineMs);
  // A run that has not got as far as its marker (the test started) after `afterMs` is stuck in the runner, not in the walk.
  const watchdog =
    stall === undefined
      ? undefined
      : setTimeout(() => {
          if (stall.marker.test(out.text) || timedOut) return;
          stalled = true;
          timedOut = true;
          stop();
        }, stall.afterMs);
  // A process in an uninterruptible state survives SIGKILL; after the grace it is given up on, not waited for.
  const gaveUp = new Promise<number>((resolve) => {
    if (deadlineMs !== undefined)
      setTimeout(() => resolve(-1), deadlineMs + KILL_GRACE_MS + PIPE_GRACE_MS).unref();
  });
  const code = await Promise.race([proc.exited, gaveUp]);
  clearTimeout(limit);
  clearTimeout(watchdog);
  clearTimeout(hardKill);
  await Promise.race([reading, Bun.sleep(PIPE_GRACE_MS)]);
  return { code, output: `${out.text}${err.text}`, timedOut, stalled };
}

const took = (started: number) => `${Math.round((performance.now() - started) / 1000)} s`;

async function writeManifest(out: string, collected: Collected) {
  const manifest: AppsManifest = { shots: collected.shots, problems: collected.problems };
  await mkdir(out, { recursive: true });
  await writeFile(join(out, "manifest.json"), `${JSON.stringify(manifest, null, 2)}\n`);
}

/** Every scene is run through here: its time, its manifest, and the problem a throw becomes. */
async function scene(
  label: string,
  options: Options,
  collected: Collected,
  body: () => Promise<void>,
) {
  const started = performance.now();
  collected.current = label;
  collected.waiting = collected.waiting.filter((waiting) => waiting !== label);
  try {
    await body();
  } catch (err) {
    collected.problems.push(`${label}: ${err instanceof Error ? err.message : String(err)}`);
  } finally {
    collected.current = undefined;
    process.stdout.write(`demo-apps: ${label} took ${took(started)}\n`);
    await writeManifest(options.out, collected);
  }
}

/** The attachments of a result bundle named `demo-<step>-<config>`, as files under `<out>/iphone/<config>`. */
async function exportShots(bundle: string, iosRun: IosRun, out: string): Promise<AppShot[]> {
  const raw = await mkdtemp(join(tmpdir(), "iris-demo-xcresult-"));
  try {
    const exported = await run(
      ["xcrun", "xcresulttool", "export", "attachments", "--path", bundle, "--output-path", raw],
      {},
      EXPORT_DEADLINE_MS,
    );
    if (exported.code !== 0) throw new Error(`xcresulttool failed: ${tail(exported.output)}`);
    const manifest = JSON.parse(await readFile(join(raw, "manifest.json"), "utf8")) as {
      attachments?: { exportedFileName: string; suggestedHumanReadableName: string }[];
    }[];
    const shots: AppShot[] = [];
    const folder = join(out, "iphone", iosRun.config);
    await mkdir(folder, { recursive: true });
    for (const entry of manifest) {
      for (const attachment of entry.attachments ?? []) {
        const name = attachment.suggestedHumanReadableName.replace(/_\d.*$/, "");
        if (!name.startsWith("demo-")) continue;
        const step = name.slice("demo-".length).replace(new RegExp(`-${iosRun.config}$`), "");
        const failed = step === "FAILED";
        const fileName = failed ? `FAILED-${iosRun.test}.png` : `${step}.png`;
        await copyFile(join(raw, attachment.exportedFileName), join(folder, fileName));
        const info = describeStep(step);
        shots.push({
          device: "iPhone",
          config: iosRun.config,
          step,
          title: info.title,
          exhibit: info.exhibit,
          file: join("iphone", iosRun.config, fileName),
          ...(failed ? { failed } : {}),
        });
      }
    }
    return shots;
  } finally {
    await rm(raw, { recursive: true, force: true });
  }
}

async function findSimulator(name: string | undefined, os: string | undefined) {
  const listed = await run(["xcrun", "simctl", "list", "devices", "available", "-j"], {}, 60_000);
  try {
    const devices = (
      JSON.parse(listed.output) as { devices: Record<string, { name: string; udid: string }[]> }
    ).devices;
    const runtime = Object.keys(devices).find((key) =>
      key.endsWith(`iOS-${os?.replaceAll(".", "-")}`),
    );
    return runtime ? devices[runtime]?.find((device) => device.name === name)?.udid : undefined;
  } catch {
    return undefined;
  }
}

/** CI only (the mini slims through apple-slot): a slim that fails is a line in the log, the simulator then boots stock. */
async function slimSimulator(options: Options, name: string | undefined, os: string | undefined) {
  if (options.slimmed || !process.env["CI"] || !name || !os) return;
  options.slimmed = true;
  const started = performance.now();
  const slim = await run(
    ["scripts/sim-slim"],
    { SIM_NAME: name, SIM_OS: os, SIM_SLIM_WAIT: "600" },
    SLIM_DEADLINE_MS,
  );
  process.stdout.write(
    `demo-apps: simulator slimmed (exit ${slim.code}${slim.timedOut ? ", time limit" : ""}) in ${took(started)}\n${slim.code === 0 ? "" : `${tail(slim.output)}\n`}`,
  );
  if (slim.code !== 0) await run(["xcrun", "simctl", "shutdown", "all"], {}, KILL_GRACE_MS);
}

/**
 * Boots the simulator the destination names and returns a destination that points at it. The first boot slims it (CI) and pays the
 * 1.5 to 11 min of a first boot once; every later boot is a restart (`freshSimulator`). A boot that fails is a problem, not the end: the
 * scenes then run on the destination as given.
 */
async function bootSimulator(options: Options, collected: Collected): Promise<string> {
  const started = performance.now();
  const name = /name=([^,]+)/.exec(options.destination)?.[1];
  const os = /OS=([^,]+)/.exec(options.destination)?.[1];
  const udid = options.udid ?? (await findSimulator(name, os));
  if (!udid) {
    collected.problems.push(
      `iPhone simulator: no ${name} on iOS ${os} to boot, the scenes boot their own`,
    );
    return options.destination;
  }
  options.udid = udid;
  await slimSimulator(options, name, os);
  await run(["xcrun", "simctl", "boot", udid], {}, 60_000);
  const status = await run(["xcrun", "simctl", "bootstatus", udid, "-b"], {}, BOOT_DEADLINE_MS);
  process.stdout.write(
    `demo-apps: simulator ${name} iOS ${os} ${status.code === 0 ? "booted" : "NOT booted"} in ${took(started)}\n`,
  );
  if (status.code !== 0) {
    collected.problems.push(
      `iPhone simulator: boot ended with ${status.code}${status.timedOut ? " (time limit)" : ""}`,
    );
    return options.destination;
  }
  options.fresh = true;
  return `platform=iOS Simulator,id=${udid}`;
}

/**
 * Stops whatever a scene left (its runner, its app, a hung xcodebuild), shuts the simulator down and boots it again: the next scene starts
 * on a quiet device, not on the leftovers of the one before (a second xcodebuild on the same booted simulator never started its test).
 */
async function freshSimulator(options: Options, collected: Collected) {
  await killStragglers();
  await run(["xcrun", "simctl", "shutdown", "all"], {}, KILL_GRACE_MS);
  options.booted = await bootSimulator(options, collected);
}

/** What a stopped scene leaves behind (the test runner, its app) would load the next one, and a hung xcodebuild keeps its pipes. CI only: the runner is ours. */
async function killStragglers() {
  if (!process.env["CI"]) return;
  for (const name of ["xcodebuild", "xctest", "IrisUITests-Runner", "IrisMac"])
    await run(["pkill", "-KILL", "-x", name], {}, 10_000);
}

async function stopResponders(responders: Responder[]) {
  for (const responder of responders) responder.stop();
  await Promise.race([Promise.all(responders.map((r) => r.done)), Bun.sleep(8_000)]);
}

/** One start of a scene's xcodebuild. `true`: it never got as far as its test (stuck in the runner), and the caller may start it again. */
async function startScene(
  iosRun: IosRun,
  options: Options,
  collected: Collected,
  last: boolean,
): Promise<boolean> {
  const label = sceneLabel(iosRun);
  {
    options.fresh = false;
    const serverStarted = performance.now();
    const demo = await startDemoServer({ healthDeadlineMs: SERVER_HEALTH_DEADLINE_MS });
    process.stdout.write(`demo-apps: ${label} server up in ${took(serverStarted)}\n`);
    const responders: Responder[] = [];
    try {
      if (iosRun.seed === "agents") {
        const { deployAskId } = await seedAgents(demo.clients);
        responders.push(
          reportWhenAnswered(demo.clients.builder, deployAskId, {
            text: "Ausgerollt; der Rollout war nach vier Minuten fertig.",
            tone: "success",
          }),
        );
      }
      if (iosRun.seed === "pictures") await seedPictures(demo.clients);
      if (iosRun.seed === "topics") await seedTopics(demo.clients);
      if (iosRun.seed === "previews") await seedPreviews(demo.clients);
      if (iosRun.seed === "posts") {
        // The read conversation first: the posted one is newer and sits above it.
        await seedMemo(demo.clients);
        await seedPosts(demo.clients);
      }
      const name = `${iosRun.test}-${iosRun.config}`;
      const bundle = join(options.out, "xcresult", `${name}.xcresult`);
      await rm(bundle, { recursive: true, force: true });
      // A retry runs the same command: xcodebuild refuses a result bundle that exists, so the command removes it first.
      const command = [
        ...(options.retry
          ? [options.retry, "sh", "-c", 'rm -rf "$1"; shift; exec "$@"', "sh", bundle]
          : []),
        "xcodebuild",
        "-project",
        "apple/Iris.xcodeproj",
        "-scheme",
        "Iris",
        "-destination",
        options.booted ?? options.destination,
        "-derivedDataPath",
        options.derivedData,
        "CODE_SIGNING_ALLOWED=NO",
        "-parallel-testing-enabled",
        "NO",
        "-maximum-parallel-testing-workers",
        "1",
        "-resultBundlePath",
        bundle,
        `-only-testing:IrisUITests/AgentsDemoUITests/${iosRun.test}`,
        "test-without-building",
      ];
      process.stdout.write(`demo-apps: ${label} against ${demo.base}\n`);
      const result = await run(
        command,
        {
          TEST_RUNNER_IRIS_DEMO_SERVER: demo.base,
          TEST_RUNNER_IRIS_DEMO_TOKEN: demo.tokens.phone,
          TEST_RUNNER_IRIS_DEMO_CONFIG: iosRun.config,
        },
        IOS_DEADLINE_MS,
        { afterMs: START_STALL_MS, marker: /Test [Cc]ase '.*' started/ },
      );
      await mkdir(join(options.out, "logs"), { recursive: true });
      await writeFile(join(options.out, "logs", `${name}.log`), result.output);
      // The walk can pass while xcodebuild hangs on its teardown until the deadline: the log's own verdict decides.
      const succeeded = /\*\* TEST EXECUTE SUCCEEDED \*\*/.test(result.output);
      if (result.stalled && !last) return true;

      let shots: AppShot[] = [];
      try {
        shots = await exportShots(bundle, iosRun, options.out);
      } catch (err) {
        // A stopped run leaves a bundle without its Info.plist: the timeout below says it, one line is enough.
        if (!result.timedOut || succeeded)
          collected.problems.push(
            `${label}: no pictures could be read from the result bundle: ${String(err).split("\n")[0]}`,
          );
      }
      collected.shots.push(...shots);
      if (result.timedOut && succeeded) {
        process.stdout.write(
          `demo-apps: ${label} passed; xcodebuild did not exit by its deadline\n`,
        );
        await freshSimulator(options, collected);
      }
      if (result.timedOut && !succeeded) {
        // Whatever the stopped run left on the simulator must not hold the next scene: start it over.
        await freshSimulator(options, collected);
        collected.problems.push(
          result.stalled
            ? `${label}: its test did not start in ${START_STALL_MS / 60_000} min, twice (logs/${name}.log)`
            : `${label}: no end after ${IOS_DEADLINE_MS / 60_000} min, stopped (logs/${name}.log)`,
        );
        process.stderr.write(
          `demo-apps: ${label} timed out; the end of its log:\n${tail(result.output)}\n`,
        );
        return false;
      }
      if (result.code !== 0 && !(succeeded && result.timedOut)) {
        collected.problems.push(`${label}: xcodebuild exited ${result.code}`);
        process.stderr.write(
          `demo-apps: ${label} failed; the end of its log:\n${tail(result.output)}\n`,
        );
        return false;
      }
      for (const step of iosRun.steps) {
        if (!shots.some((shot) => shot.step === step))
          collected.problems.push(`${label}: no picture for step "${step}"`);
      }
    } catch (err) {
      process.stderr.write(`demo-apps: server output:\n${demo.tail()}\n`);
      throw err;
    } finally {
      await stopResponders(responders);
      await demo.stop();
    }
  }
  return false;
}

async function runIos(iosRun: IosRun, options: Options, collected: Collected) {
  const label = sceneLabel(iosRun);
  await scene(label, options, collected, async () => {
    if (!(await startScene(iosRun, options, collected, false))) return;
    process.stdout.write(`demo-apps: ${label} did not start its test, starting it again\n`);
    await freshSimulator(options, collected);
    await startScene(iosRun, options, collected, true);
  });
}

async function runMac(options: Options, collected: Collected) {
  const label = macLabel(options.group);
  await scene(label, options, collected, async () => {
    const binary = join(
      options.derivedData,
      "Build/Products/Debug/IrisMac.app/Contents/MacOS/IrisMac",
    );
    if (!(await Bun.file(binary).exists())) {
      collected.problems.push(`${label}: no build at ${binary}`);
      return;
    }
    const demo = await startDemoServer({ healthDeadlineMs: SERVER_HEALTH_DEADLINE_MS });
    const raw = join(options.out, "mac-raw");
    await rm(raw, { recursive: true, force: true });
    await mkdir(raw, { recursive: true });
    try {
      const memoId = await seedMemo(demo.clients);
      await seedPins(demo.clients);
      await seedMacLibrary(demo.clients, memoId);
      const previewsMemoId = await seedPreviews(demo.clients);
      const postsMemoId = await seedPosts(demo.clients);
      process.stdout.write(`demo-apps: ${label} against ${demo.base}\n`);
      const result = await run(
        [
          binary,
          "-IrisDemoServer",
          demo.base,
          "-IrisDemoToken",
          demo.tokens.phone,
          "-IrisDemoMemo",
          memoId,
          "-IrisDemoPreviewsMemo",
          previewsMemoId,
          "-IrisDemoPostsMemo",
          postsMemoId,
          "-IrisMacDemo",
          raw,
          ...(options.group ? ["-IrisMacDemoPart", options.group] : []),
          "-AppleLanguages",
          "(de)",
          "-AppleLocale",
          "de_DE",
        ],
        {},
        MAC_DEADLINE_MS,
      );
      await mkdir(join(options.out, "logs"), { recursive: true });
      await writeFile(join(options.out, "logs", "mac.log"), result.output);

      const written = new Set(await readdir(raw));
      // What each island reported and what its page held, next to the pictures (`diagnostics-<picture>.txt`).
      for (const file of written) {
        if (file.startsWith("diagnostics-")) {
          await copyFile(join(raw, file), join(options.out, "logs", `mac-${file}`));
        }
      }
      if (written.has("FAILED.txt")) {
        collected.problems.push(
          `${label}: ${(await readFile(join(raw, "FAILED.txt"), "utf8")).trim()}`,
        );
      }
      if (result.timedOut)
        collected.problems.push(`${label}: no end after ${MAC_DEADLINE_MS / 60_000} min, stopped`);
      for (const picture of MAC_PICTURES.filter(
        (p) => !options.group || p.part === options.group,
      )) {
        const info = describeStep(picture.step);
        const file = `${picture.name}.png`;
        if (!written.has(file)) {
          collected.problems.push(`${label}: no ${file} (the app exited ${result.code})`);
          continue;
        }
        const shotFile = join("mac", `${picture.step}-${picture.config}.png`);
        const target = join(options.out, shotFile);
        await mkdir(dirname(target), { recursive: true });
        await copyFile(join(raw, file), target);
        collected.shots.push({
          device: "Mac",
          config: picture.config,
          step: picture.step,
          title: info.title,
          exhibit: info.exhibit,
          file: shotFile,
        });
      }
    } catch (err) {
      process.stderr.write(`demo-apps: server output:\n${demo.tail()}\n`);
      throw err;
    } finally {
      await demo.stop();
    }
  });
}

/** The runner stops the script (the step's time limit, a cancel): the manifest says in which scene and which ones never started. */
function writeOnStop(options: Options, collected: Collected) {
  const stop = (signal: string) => {
    const where = collected.current ? `while it ran ${collected.current}` : "between two scenes";
    collected.problems.push(`stopped by the runner (${signal}) ${where}`);
    for (const waiting of collected.waiting) collected.problems.push(`${waiting}: not run`);
    void writeManifest(options.out, collected).finally(() => process.exit(1));
  };
  process.once("SIGTERM", () => stop("SIGTERM"));
  process.once("SIGINT", () => stop("SIGINT"));
}

export async function demoApps(options: Options): Promise<Collected> {
  await rm(options.out, { recursive: true, force: true });
  await mkdir(options.out, { recursive: true });
  const { scene: wanted, group } = options;
  const iosRuns =
    options.only === "mac"
      ? []
      : IOS_RUNS.filter(
          (iosRun) =>
            (!wanted || sceneLabel(iosRun).includes(wanted)) && (!group || iosRun.group === group),
        );
  const withMac = options.only !== "ios" && !wanted;
  const collected: Collected = {
    shots: [],
    problems: [],
    waiting: [...iosRuns.map(sceneLabel), ...(withMac ? [macLabel(options.group)] : [])],
  };
  await writeManifest(options.out, collected);
  writeOnStop(options, collected);
  // The hosted runner is slow and shares its disk with the simulator's runtime image: when it wedges the job's log is lost, so what it
  // was doing is printed every minute while the log still streams.
  setInterval(() => {
    const ps = Bun.spawn(
      [
        "sh",
        "-c",
        "date -u +%T; sysctl -n vm.loadavg; memory_pressure -Q | tail -1; ps -Ao pid,pcpu,rss,etime,stat,comm -r | head -6 | awk '{n = split($6, p, \"/\"); print $1, $2, $3, $4, $5, p[n]}'",
      ],
      { stdout: "inherit", stderr: "inherit" },
    );
    ps.exited.catch(() => undefined);
  }, 60_000).unref();
  if (iosRuns.length > 0) options.booted = await bootSimulator(options, collected);
  for (const iosRun of iosRuns) {
    // Every scene starts on a device that has only been booted, not on the one the scene before walked.
    if (options.booted && !options.fresh) await freshSimulator(options, collected);
    await runIos(iosRun, options, collected);
  }
  if (iosRuns.length > 0) await run(["xcrun", "simctl", "shutdown", "all"], {}, KILL_GRACE_MS);
  if (withMac) await runMac(options, collected);
  await writeManifest(options.out, collected);
  return collected;
}

/**
 * `bun scripts/demo-apps.ts merge --out <dir> [--expect a,b] <part dir>...`: the parts of the matrix jobs (each the `--out` of one
 * `make demo-apple-walk`, named `demo-apps-<part>`) become one directory with one manifest. A part in `expect` with no directory is a
 * problem of its own: its job never produced anything.
 */
export async function mergeParts(options: { out: string; parts: string[]; expect: string[] }) {
  await rm(options.out, { recursive: true, force: true });
  await mkdir(options.out, { recursive: true });
  const merged: AppsManifest = { shots: [], problems: [] };
  const seen = new Set<string>();
  for (const dir of options.parts) {
    const part = basename(dir).replace(/^demo-apps-/, "");
    let manifest: AppsManifest;
    try {
      manifest = JSON.parse(await readFile(join(dir, "manifest.json"), "utf8")) as AppsManifest;
    } catch {
      merged.problems.push(`${part}: its job left no manifest`);
      continue;
    }
    seen.add(part);
    for (const shot of manifest.shots) {
      await mkdir(dirname(join(options.out, shot.file)), { recursive: true });
      await copyFile(join(dir, shot.file), join(options.out, shot.file)).catch(() => {
        merged.problems.push(`${part}: the picture ${shot.file} is missing`);
      });
      merged.shots.push(shot);
    }
    merged.problems.push(...manifest.problems);
    await cp(join(dir, "logs"), join(options.out, "logs", part), { recursive: true }).catch(
      () => undefined,
    );
  }
  for (const part of options.expect) {
    if (!seen.has(part) && !merged.problems.some((problem) => problem.startsWith(`${part}: `)))
      merged.problems.push(`${part}: no pictures, its job did not come back`);
  }
  await writeManifest(options.out, { ...merged, waiting: [] });
  return merged;
}

if (import.meta.main && process.argv[2] === "merge") {
  const { values, positionals } = parseArgs({
    args: process.argv.slice(3),
    options: { out: { type: "string" }, expect: { type: "string" } },
    allowPositionals: true,
  });
  const merged = await mergeParts({
    out: values.out ?? join(ROOT, ".artifacts", "demo-apps"),
    parts: positionals,
    expect: (values.expect ?? "").split(",").filter(Boolean),
  });
  for (const problem of merged.problems) process.stderr.write(`demo-apps: ${problem}\n`);
  process.stdout.write(
    `demo-apps: ${merged.shots.length} pictures from ${positionals.length} parts, ${merged.problems.length} problems\n`,
  );
  process.exit(0);
}

if (import.meta.main) {
  const { values } = parseArgs({
    options: {
      out: { type: "string" },
      destination: { type: "string" },
      "derived-data": { type: "string" },
      retry: { type: "string" },
      only: { type: "string" },
      scene: { type: "string" },
      group: { type: "string" },
    },
  });
  if (values.group !== undefined && values.group !== "a" && values.group !== "b") {
    process.stderr.write("demo-apps: --group is a or b\n");
    process.exit(2);
  }
  if (values.only !== undefined && values.only !== "ios" && values.only !== "mac") {
    process.stderr.write("demo-apps: --only is ios or mac\n");
    process.exit(2);
  }
  const collected = await demoApps({
    out: values.out ?? join(ROOT, ".artifacts", "demo-apps"),
    destination:
      values.destination ??
      `platform=iOS Simulator,name=${process.env["SIM_NAME"] ?? "iPhone 17"},OS=${process.env["SIM_OS"] ?? "27.0"}`,
    derivedData: values["derived-data"] ?? join(ROOT, "apple", ".dd.noindex"),
    ...(values.retry ? { retry: values.retry } : {}),
    ...(values.only ? { only: values.only } : {}),
    ...(values.scene ? { scene: values.scene } : {}),
    ...(values.group ? { group: values.group } : {}),
  });
  for (const problem of collected.problems) process.stderr.write(`demo-apps: ${problem}\n`);
  process.stdout.write(
    `demo-apps: ${collected.shots.length} pictures, ${collected.problems.length} problems\n`,
  );
  process.exit(collected.problems.length > 0 ? 1 : 0);
}
