import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { IOS_RUNS, MAC_PICTURES, mergeParts } from "./demo-apps";
import { startDemoServer, type DemoServer } from "./demo";
import {
  describeStep,
  readAppShots,
  reportWhenAnswered,
  seedAgents,
  seedMemo,
  seedPictures,
  seedPreviews,
  seedPosts,
  seedTopics,
  STEP_INFO,
  type AppsManifest,
} from "./demo/apps";
import { demoPage } from "./demo/page";

describe("what the apps are walked through", () => {
  test("every step a run expects is described, with its exhibit", () => {
    const steps = [
      ...IOS_RUNS.flatMap((run) => run.steps),
      ...MAC_PICTURES.map((picture) => picture.step),
    ];
    for (const step of steps) {
      expect(STEP_INFO[step]).toBeDefined();
      expect(describeStep(step).exhibit).not.toBe("-");
    }
  });

  test("every iPhone run is in group a or b: the walk and the empty tab in a, the rest in b", () => {
    for (const run of IOS_RUNS) expect(["a", "b"]).toContain(run.group);
    expect(
      IOS_RUNS.filter((run) => run.group === "a").map((run) => `${run.config} ${run.test}`),
    ).toEqual(["de-light testWalk", "de-dark testWalk", "de-large testWalk", "de-light testEmpty"]);
    for (const config of ["de-light", "de-dark"] as const) {
      expect(IOS_RUNS.some((run) => run.config === config && run.group === "b")).toBe(true);
    }
  });

  test("every configuration the UI test knows is run, the walk in each", () => {
    expect(IOS_RUNS.filter((run) => run.test === "testWalk").map((run) => run.config)).toEqual([
      "de-light",
      "de-dark",
      "de-large",
    ]);
    expect(IOS_RUNS.filter((run) => run.test === "testEmpty")).toHaveLength(1);
    expect(IOS_RUNS.filter((run) => run.test === "testPictures").map((run) => run.config)).toEqual([
      "de-light",
      "de-dark",
    ]);
    expect(IOS_RUNS.filter((run) => run.test === "testTopics").map((run) => run.config)).toEqual([
      "de-light",
      "de-dark",
    ]);
    expect(IOS_RUNS.filter((run) => run.test === "testPreviews").map((run) => run.config)).toEqual([
      "de-light",
      "de-dark",
    ]);
    expect(IOS_RUNS.filter((run) => run.test === "testPosts").map((run) => run.config)).toEqual([
      "de-light",
      "de-dark",
    ]);
    expect(IOS_RUNS.filter((run) => run.test === "testCall").map((run) => run.config)).toEqual([
      "de-light",
      "de-dark",
    ]);
    expect(MAC_PICTURES.map((picture) => `${picture.step}-${picture.config}`)).toEqual([
      "window-shell-light",
      "window-shell-dark",
      "window-viewer-light",
      "window-viewer-dark",
      "window-agents-light",
      "window-agents-dark",
      ...["chats", "transcripts", "all", "favorites", "archive"].flatMap((name) => [
        `window-library-${name}-light`,
        `window-library-${name}-dark`,
      ]),
      "window-filter-light",
      "window-filter-dark",
      "window-previews-light",
      "window-previews-dark",
      "window-gallery-light",
      "window-gallery-dark",
      "window-posts-light",
      "window-posts-dark",
    ]);
  });
});

describe("the pictures the apps took", () => {
  let dir = "";
  beforeAll(async () => {
    dir = await mkdtemp(join(tmpdir(), "iris-demo-apps-test-"));
  });
  afterAll(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  test("a directory without a manifest is a problem, not a crash", async () => {
    const report = await readAppShots(join(dir, "nothing"));
    expect(report.shots).toEqual([]);
    expect(report.problems).toHaveLength(1);
  });

  test("the page shows them by step with their exhibit, a broken run in red, and stays offline", async () => {
    await mkdir(join(dir, "iphone"), { recursive: true });
    await writeFile(join(dir, "iphone", "a.png"), Buffer.from("AAAA"));
    await writeFile(join(dir, "iphone", "b.png"), Buffer.from("BBBB"));
    const manifest: AppsManifest = {
      shots: [
        {
          device: "iPhone",
          config: "de-light",
          step: "agents-open",
          title: "The Agents tab",
          exhibit: "A",
          file: "iphone/a.png",
        },
        {
          device: "iPhone",
          config: "de-dark",
          step: "FAILED",
          title: "Where the run stopped",
          exhibit: "-",
          file: "iphone/b.png",
          failed: true,
        },
      ],
      problems: ['iPhone de-dark (testWalk): xcodebuild exited 65 <and> "more"'],
    };
    await writeFile(join(dir, "manifest.json"), JSON.stringify(manifest));
    const apps = await readAppShots(dir);
    const page = demoPage({ results: [], seconds: 1, apps });
    expect(page).toContain('<section id="apps">');
    expect(page).toContain('href="#apps"');
    expect(page).toContain("The Agents tab, exhibit A");
    expect(page).toContain("iPhone, de light");
    expect(page).toContain('class="pic iPhone failed"');
    expect(page).toContain("xcodebuild exited 65 &lt;and&gt; &quot;more&quot;");
    expect(page).toContain(Buffer.from("AAAA").toString("base64"));
    expect(page).not.toMatch(/<script/i);
    expect(page).not.toMatch(/(?:src|href)=["']https?:/i);
  });
});

describe("the parts of the matrix jobs", () => {
  let dir = "";
  beforeAll(async () => {
    dir = await mkdtemp(join(tmpdir(), "iris-demo-parts-test-"));
  });
  afterAll(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  const shot = (device: "iPhone" | "Mac", config: string, file: string) => ({
    device,
    config,
    step: "agents-open",
    title: "t",
    exhibit: "A" as const,
    file,
  });

  async function part(name: string, manifest: AppsManifest | null, files: string[]) {
    const root = join(dir, `demo-apps-${name}`);
    await mkdir(join(root, "logs"), { recursive: true });
    await writeFile(join(root, "logs", "x.log"), name);
    for (const file of files) {
      await mkdir(join(root, file, ".."), { recursive: true });
      await writeFile(join(root, file), name);
    }
    if (manifest) await writeFile(join(root, "manifest.json"), JSON.stringify(manifest));
    return root;
  }

  test("pictures and problems of every part land in one manifest, a missing part is named", async () => {
    const light = await part(
      "de-light",
      { shots: [shot("iPhone", "de-light", "iphone/de-light/a.png")], problems: [] },
      ["iphone/de-light/a.png"],
    );
    const dark = await part(
      "de-dark",
      { shots: [], problems: ["iPhone de-dark (testWalk): no end after 12 min, stopped"] },
      [],
    );
    const out = join(dir, "merged");
    const merged = await mergeParts({
      out,
      parts: [light, dark, join(dir, "demo-apps-nothing")],
      expect: ["de-light", "de-dark", "de-large", "mac", "mac-b"],
    });
    expect(merged.shots.map((s) => s.file)).toEqual(["iphone/de-light/a.png"]);
    expect(merged.problems).toEqual([
      "iPhone de-dark (testWalk): no end after 12 min, stopped",
      "nothing: its job left no manifest",
      "de-large: no pictures, its job did not come back",
      "mac: no pictures, its job did not come back",
      "mac-b: no pictures, its job did not come back",
    ]);
    const apps = await readAppShots(out);
    expect(apps.shots).toHaveLength(1);
    expect(apps.problems).toHaveLength(5);
  });
});

describe("what the demo server holds for the apps", () => {
  let demo: DemoServer;
  // Longer than the server's own health deadline (20 s): a cold start on a busy runner passes bun's 5 s hook default.
  beforeAll(async () => {
    demo = await startDemoServer();
  }, 30_000);
  afterAll(async () => {
    await demo.stop();
  });

  test("the Agents tab: two open questions, two pins; the answered one gets its outcome from the sender", async () => {
    const { deployAskId, reportAskId } = await seedAgents(demo.clients);
    const open = (await demo.clients.phone.get("/asks?state=open")).json<{
      items: { id: string }[];
    }>();
    expect(open.items.map((item) => item.id).toSorted()).toEqual(
      [deployAskId, reportAskId].toSorted(),
    );
    const pins = (await demo.clients.phone.get("/pins")).json<{ items: { key: string }[] }>();
    expect(pins.items.map((pin) => pin.key).toSorted()).toEqual(["factory", "usage"]);

    const responder = reportWhenAnswered(demo.clients.builder, deployAskId, {
      text: "Ausgerollt.",
      tone: "success",
    });
    const answered = await demo.clients.phone.post(`/asks/${deployAskId}/answer`, {
      option: "deploy",
    });
    expect(answered.status).toBe(200);
    await responder.done;
    const view = (await demo.clients.phone.get(`/asks/${deployAskId}`)).json<{
      state: string;
      outcome: { text: string } | null;
    }>();
    expect(view.state).toBe("answered");
    expect(view.outcome?.text).toBe("Ausgerollt.");
  }, 30_000);

  test("the pictures: one notified memo that lists its three pictures, each served", async () => {
    const id = await seedPictures(demo.clients);
    const memo = (await demo.clients.phone.get(`/memos/${id}`)).json<{
      state: string;
      images?: { index: number }[];
    }>();
    expect(memo.state).toBe("notified");
    expect(memo.images?.map((image) => image.index)).toEqual([0, 1, 2]);
    for (const index of [0, 1, 2]) {
      expect((await demo.clients.phone.get(`/memos/${id}/images/${index}`)).status).toBe(200);
    }
  }, 40_000);

  test("the topics: two chats in Japan, one in Haus, the topic list counts them", async () => {
    const topics = await seedTopics(demo.clients);
    const list = (await demo.clients.phone.get("/topics")).json<{
      items: { id: string; name: string; count: number }[];
    }>();
    expect(Object.fromEntries(list.items.map((topic) => [topic.name, topic.count]))).toEqual({
      Japan: 2,
      Haus: 1,
      Garten: 0,
    });
    const filed = (await demo.clients.phone.get(`/memos?topic=${topics["Japan"]}`)).json<{
      items: unknown[];
    }>();
    expect(filed.items).toHaveLength(2);
  }, 60_000);

  test("the previews: one conversation of three posts, the table cut by rows, one post with three artifacts", async () => {
    const row = await seedPreviews(demo.clients);
    const memo = (await demo.clients.phone.get(`/memos/${row}`)).json<{
      state: string;
      threadId: string;
      replyArtifacts?: { kind: string }[];
    }>();
    expect(memo.state).toBe("notified");
    expect(memo.replyArtifacts?.map((artifact) => artifact.kind).toSorted()).toEqual([
      "doc",
      "show",
      "show",
    ]);
    const thread = (await demo.clients.phone.get(`/threads/${memo.threadId}`)).json<{
      memos: { replyArtifacts?: { kind: string }[] }[];
    }>();
    expect(thread.memos.map((entry) => entry.replyArtifacts?.length ?? 0)).toEqual([1, 3, 1]);
  }, 40_000);

  test("the posts: a quiet conversation of two posts and an answer, unread until a device opens it", async () => {
    const first = await seedPosts(demo.clients);
    const thread = (await demo.clients.phone.get(`/threads/${first}`)).json<{
      thread: { unread: number };
      memos: { state: string }[];
    }>();
    expect(thread.thread.unread).toBe(2);
    expect(thread.memos.map((entry) => entry.state)).toEqual(["notified", "notified", "notified"]);
    const read = await demo.clients.phone.post(`/threads/${first}/read`, {});
    expect(read.json<{ unread: number }>().unread).toBe(0);
  }, 40_000);

  test("the Mac: one notified conversation whose reply carries a question, a table, a chart and a report", async () => {
    const id = await seedMemo(demo.clients);
    const memo = (await demo.clients.phone.get(`/memos/${id}`)).json<{
      state: string;
      replyAsk?: { askId: string };
      replyArtifacts?: { kind: string }[];
    }>();
    expect(memo.state).toBe("notified");
    expect(memo.replyAsk?.askId).toBeDefined();
    expect(memo.replyArtifacts?.map((artifact) => artifact.kind).toSorted()).toEqual([
      "doc",
      "show",
      "show",
    ]);
  }, 40_000);
});

test("the Mac walk is two parts: each picture in one of them, and the agents, previews, gallery and posts in b", () => {
  const steps = (part: string) =>
    MAC_PICTURES.filter((picture) => picture.part === part).map((picture) => picture.step);
  expect(steps("a").length + steps("b").length).toBe(MAC_PICTURES.length);
  expect([...new Set(steps("b"))]).toEqual([
    "window-agents",
    "window-previews",
    "window-gallery",
    "window-posts",
  ]);
});
