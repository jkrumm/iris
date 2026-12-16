import { describe, expect, test } from "bun:test";
import { runDemo } from "./demo";
import { demoPage, type ScenarioResult } from "./demo/page";
import { png, timelinePng } from "./demo/png";
import { scenarios } from "./demo/scenarios";

const QUICK = scenarios.filter((scenario) => !scenario.slow).map((scenario) => scenario.id);

const quiet = { log: () => undefined };

describe("scenarios", () => {
  test("ids are unique and every scenario says what it proves", () => {
    const ids = scenarios.map((scenario) => scenario.id);
    expect(new Set(ids).size).toBe(ids.length);
    for (const scenario of scenarios) {
      expect(scenario.title).not.toBe("");
      expect(scenario.summary.endsWith(".")).toBe(true);
    }
  });

  test("only the pin that has to go stale is slow", () => {
    expect(scenarios.filter((scenario) => scenario.slow).map((scenario) => scenario.id)).toEqual([
      "pin-lifecycle",
    ]);
  });
});

describe("make demo against a fake-booted server", () => {
  test("every quick scenario passes with each step asserted", async () => {
    const run = await runDemo({ only: QUICK, render: false, ...quiet });
    expect(run.results.map((result) => result.id).sort()).toEqual([...QUICK].sort());
    for (const result of run.results) {
      expect(result.failure).toBeUndefined();
      expect(result.steps.length).toBeGreaterThan(0);
      expect(result.steps.every((step) => step.ok)).toBe(true);
    }
  }, 60_000);

  test("fails when the answer is withheld", async () => {
    const run = runDemo({
      only: ["ask-roundtrip"],
      render: false,
      withholdAnswers: true,
      pollSeconds: 1,
      ...quiet,
    });
    await expect(run).rejects.toThrow(
      /ask-roundtrip: step "the sender's long poll returns the answer"/,
    );
  }, 30_000);

  test("names an unknown scenario", async () => {
    await expect(runDemo({ only: ["nope"], render: false, ...quiet })).rejects.toThrow(
      "unknown scenario: nope",
    );
  });
});

describe("the page", () => {
  const results: ScenarioResult[] = [
    {
      id: "one",
      title: "A <b>title</b> & more",
      summary: "What it proves.",
      steps: [
        { label: "does a thing", ok: true, ms: 12 },
        { label: 'breaks "here"', ok: false, ms: 3 },
      ],
      shown: [
        {
          title: "Table",
          kind: "show",
          pictures: [
            { width: 390, scheme: "light", png: "AAAA" },
            { width: 390, scheme: "dark", png: "BBBB" },
            { width: 900, scheme: null, png: "CCCC" },
          ],
        },
      ],
      failure: 'step "breaks": boom <script>',
    },
  ];
  const page = demoPage({ results, seconds: 7 });

  test("opens without a network: no script, no link out, every image inline", () => {
    expect(page).not.toMatch(/<script/i);
    expect(page).not.toMatch(/(?:src|href)=["']https?:/i);
    expect(page).not.toMatch(/url\(/i);
    for (const match of page.matchAll(/<img [^>]*src="([^"]+)"/g)) {
      expect(match[1]?.startsWith("data:image/png;base64,")).toBe(true);
    }
  });

  test("groups a scenario's log beside its pictures and escapes what it was given", () => {
    expect(page).toContain('<section id="one">');
    expect(page).toContain("A &lt;b&gt;title&lt;/b&gt; &amp; more");
    expect(page).toContain("breaks &quot;here&quot;");
    expect(page).toContain("boom &lt;script&gt;");
    expect(page).toContain("390 px, light");
    expect(page).toContain("900 px, own styling");
    expect(page).toContain("1 scenarios, 2 steps asserted, 7 s");
  });
});

describe("the demo picture", () => {
  test("is a PNG of the size it says", () => {
    const bytes = png(3, 2, () => [255, 0, 0]);
    expect([...bytes.subarray(0, 8)]).toEqual([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
    const view = new DataView(bytes.buffer, bytes.byteOffset);
    expect([view.getUint32(16), view.getUint32(20)]).toEqual([3, 2]);
    expect(timelinePng().byteLength).toBeGreaterThan(1000);
  });
});
