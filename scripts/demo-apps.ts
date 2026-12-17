#!/usr/bin/env bun
/**
 * `make demo-apple`: the real iPhone app (in the simulator) and the real Mac app, each against an iris-server this script starts
 * (scripts/demo.ts `startDemoServer`), walked through the Agents scenarios with a picture at each step:
 *
 *   iPhone  de light (the walk), de dark (the walk), de at an accessibility text size (the walk), de light (the empty tab)
 *   Mac     de light and dark (the three columns on a conversation with a question, a table and a report)
 *
 * The iPhone walk is the XCUITest class `AgentsDemoUITests` (it taps, this script is the sender: it seeds the questions and pins and
 * reports the outcome of the answered one); the Mac draws its own windows (`-IrisMacDemo`, MacSnapshotRun). Each iPhone run gets a fresh
 * server, so every configuration starts from the same state. The pictures and a manifest go to `--out`; `bun scripts/demo.ts --apps <dir>`
 * adds them to the demo page. The script exits non-zero when any run or step broke, after writing what it has (a failed run leaves the
 * picture of where it stopped).
 *
 * Hosted CI renders, not the mini: the app builds are the Makefile target's (`make demo-apple` builds first), and it refuses outside CI.
 */
import { mkdir, mkdtemp, readFile, readdir, rm, writeFile, copyFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { parseArgs } from "node:util";
import { startDemoServer } from "./demo";
import {
  describeStep,
  reportWhenAnswered,
  seedAgents,
  seedMemo,
  seedPins,
  seedPictures,
  type AppShot,
  type AppsManifest,
  type Responder,
} from "./demo/apps";

const ROOT = dirname(import.meta.dir);
const MAC_DEADLINE_MS = 240_000;
const TAIL_LINES = 40;

interface IosRun {
  test: "testWalk" | "testEmpty" | "testPictures";
  config: "de-light" | "de-dark" | "de-large";
  /** What the server holds before the app starts. */
  seed: "agents" | "pictures" | "none";
  /** The steps the test attaches when it passes. */
  steps: string[];
}

const WALK = ["agents-open", "pins", "answered", "outcome", "report"];

export const IOS_RUNS: IosRun[] = [
  { test: "testWalk", config: "de-light", seed: "agents", steps: WALK },
  { test: "testWalk", config: "de-dark", seed: "agents", steps: WALK },
  { test: "testWalk", config: "de-large", seed: "agents", steps: WALK },
  { test: "testEmpty", config: "de-light", seed: "none", steps: ["empty"] },
  { test: "testPictures", config: "de-light", seed: "pictures", steps: ["pictures"] },
  { test: "testPictures", config: "de-dark", seed: "pictures", steps: ["pictures"] },
];

export const MAC_PICTURES = [
  { name: "window-shell", step: "window-shell", config: "light" },
  { name: "window-shell-dark", step: "window-shell", config: "dark" },
  { name: "window-agents", step: "window-agents", config: "light" },
  { name: "window-agents-dark", step: "window-agents", config: "dark" },
] as const;

interface Options {
  out: string;
  destination: string;
  derivedData: string;
  retry?: string;
  only?: "ios" | "mac";
}

interface Collected {
  shots: AppShot[];
  problems: string[];
}

const tail = (text: string) => text.split("\n").slice(-TAIL_LINES).join("\n");

async function run(command: string[], env: Record<string, string>) {
  const proc = Bun.spawn(command, {
    cwd: ROOT,
    env: { ...process.env, ...env },
    stdout: "pipe",
    stderr: "pipe",
  });
  const [stdout, stderr] = await Promise.all([
    new Response(proc.stdout).text(),
    new Response(proc.stderr).text(),
  ]);
  return { code: await proc.exited, output: `${stdout}${stderr}` };
}

/** The attachments of a result bundle named `demo-<step>-<config>`, as files under `<out>/iphone/<config>`. */
async function exportShots(bundle: string, iosRun: IosRun, out: string): Promise<AppShot[]> {
  const raw = await mkdtemp(join(tmpdir(), "iris-demo-xcresult-"));
  try {
    const exported = await run(
      ["xcrun", "xcresulttool", "export", "attachments", "--path", bundle, "--output-path", raw],
      {},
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

async function stopResponders(responders: Responder[]) {
  for (const responder of responders) responder.stop();
  await Promise.race([Promise.all(responders.map((r) => r.done)), Bun.sleep(8_000)]);
}

async function runIos(iosRun: IosRun, options: Options, collected: Collected) {
  const label = `iPhone ${iosRun.config} (${iosRun.test})`;
  const demo = await startDemoServer();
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
      options.destination,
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
    const result = await run(command, {
      TEST_RUNNER_IRIS_DEMO_SERVER: demo.base,
      TEST_RUNNER_IRIS_DEMO_TOKEN: demo.tokens.phone,
      TEST_RUNNER_IRIS_DEMO_CONFIG: iosRun.config,
    });
    await mkdir(join(options.out, "logs"), { recursive: true });
    await writeFile(join(options.out, "logs", `${name}.log`), result.output);

    let shots: AppShot[] = [];
    try {
      shots = await exportShots(bundle, iosRun, options.out);
    } catch (err) {
      collected.problems.push(
        `${label}: no pictures could be read from the result bundle: ${String(err)}`,
      );
    }
    collected.shots.push(...shots);
    if (result.code !== 0) {
      collected.problems.push(`${label}: xcodebuild exited ${result.code}`);
      process.stderr.write(
        `demo-apps: ${label} failed; the end of its log:\n${tail(result.output)}\n`,
      );
      return;
    }
    for (const step of iosRun.steps) {
      if (!shots.some((shot) => shot.step === step))
        collected.problems.push(`${label}: no picture for step "${step}"`);
    }
  } catch (err) {
    collected.problems.push(`${label}: ${err instanceof Error ? err.message : String(err)}`);
    process.stderr.write(`demo-apps: server output:\n${demo.tail()}\n`);
  } finally {
    await stopResponders(responders);
    await demo.stop();
  }
}

async function runMac(options: Options, collected: Collected) {
  const label = "Mac";
  const binary = join(
    options.derivedData,
    "Build/Products/Debug/IrisMac.app/Contents/MacOS/IrisMac",
  );
  if (!(await Bun.file(binary).exists())) {
    collected.problems.push(`${label}: no build at ${binary}`);
    return;
  }
  const demo = await startDemoServer();
  const raw = join(options.out, "mac-raw");
  await rm(raw, { recursive: true, force: true });
  await mkdir(raw, { recursive: true });
  try {
    const memoId = await seedMemo(demo.clients);
    await seedPins(demo.clients);
    process.stdout.write(`demo-apps: ${label} against ${demo.base}\n`);
    const proc = Bun.spawn(
      [
        binary,
        "-IrisDemoServer",
        demo.base,
        "-IrisDemoToken",
        demo.tokens.phone,
        "-IrisDemoMemo",
        memoId,
        "-IrisMacDemo",
        raw,
        "-AppleLanguages",
        "(de)",
        "-AppleLocale",
        "de_DE",
      ],
      { cwd: ROOT, stdout: "pipe", stderr: "pipe" },
    );
    const killer = setTimeout(() => proc.kill(), MAC_DEADLINE_MS);
    const [stdout, stderr] = await Promise.all([
      new Response(proc.stdout).text(),
      new Response(proc.stderr).text(),
    ]);
    const code = await proc.exited;
    clearTimeout(killer);
    await mkdir(join(options.out, "logs"), { recursive: true });
    await writeFile(join(options.out, "logs", "mac.log"), `${stdout}${stderr}`);

    const written = new Set(await readdir(raw));
    if (written.has("FAILED.txt")) {
      collected.problems.push(
        `${label}: ${(await readFile(join(raw, "FAILED.txt"), "utf8")).trim()}`,
      );
    }
    for (const picture of MAC_PICTURES) {
      const info = describeStep(picture.step);
      const file = `${picture.name}.png`;
      if (!written.has(file)) {
        collected.problems.push(`${label}: no ${file} (the app exited ${code})`);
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
    collected.problems.push(`${label}: ${err instanceof Error ? err.message : String(err)}`);
    process.stderr.write(`demo-apps: server output:\n${demo.tail()}\n`);
  } finally {
    await demo.stop();
  }
}

async function demoApps(options: Options): Promise<Collected> {
  await rm(options.out, { recursive: true, force: true });
  await mkdir(options.out, { recursive: true });
  const collected: Collected = { shots: [], problems: [] };
  if (options.only !== "mac") {
    for (const iosRun of IOS_RUNS) await runIos(iosRun, options, collected);
    await run(["xcrun", "simctl", "shutdown", "all"], {});
  }
  if (options.only !== "ios") await runMac(options, collected);
  const manifest: AppsManifest = { shots: collected.shots, problems: collected.problems };
  await writeFile(join(options.out, "manifest.json"), `${JSON.stringify(manifest, null, 2)}\n`);
  return collected;
}

if (import.meta.main) {
  const { values } = parseArgs({
    options: {
      out: { type: "string" },
      destination: { type: "string" },
      "derived-data": { type: "string" },
      retry: { type: "string" },
      only: { type: "string" },
    },
  });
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
  });
  for (const problem of collected.problems) process.stderr.write(`demo-apps: ${problem}\n`);
  process.stdout.write(
    `demo-apps: ${collected.shots.length} pictures, ${collected.problems.length} problems\n`,
  );
  process.exit(collected.problems.length > 0 ? 1 : 0);
}
