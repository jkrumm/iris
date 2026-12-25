import { afterEach, describe, expect, it } from "bun:test";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { formatSummary, listSegments, parseCliArgs, UsageError, type MemoWire } from "./send-memo";

const cleanup: string[] = [];

afterEach(async () => {
  await Promise.all(cleanup.splice(0).map((dir) => rm(dir, { recursive: true, force: true })));
});

async function tempDir() {
  const dir = await mkdtemp(join(tmpdir(), "send-memo-test-"));
  cleanup.push(dir);
  return dir;
}

describe("parseCliArgs", () => {
  it("applies defaults and reads the token from the env", () => {
    expect(parseCliArgs(["a.m4a"], { IRIS_TOKEN: "t" })).toEqual({
      source: { kind: "file", path: "a.m4a" },
      url: "http://127.0.0.1:7730",
      token: "t",
      mode: "hermes",
      waitSeconds: 300,
    });
  });

  it("prefers flags over env and trims the trailing slash", () => {
    const options = parseCliArgs(
      [
        "a.m4a",
        "--url",
        "https://iris.example.com/",
        "--token",
        "flag",
        "--mode",
        "tab",
        "--wait=12",
      ],
      { IRIS_TOKEN: "env", IRIS_URL: "http://other" },
    );
    expect(options).toMatchObject({
      url: "https://iris.example.com",
      token: "flag",
      mode: "tab",
      waitSeconds: 12,
    });
  });

  it("takes --text instead of a file, and not both", () => {
    expect(parseCliArgs(["--text", "kauf Milch", "--mode", "hermes"], { IRIS_TOKEN: "t" })).toEqual(
      {
        source: { kind: "text", text: "kauf Milch" },
        url: "http://127.0.0.1:7730",
        token: "t",
        mode: "hermes",
        waitSeconds: 300,
      },
    );
    expect(() => parseCliArgs(["a.m4a", "--text", "x"], { IRIS_TOKEN: "t" })).toThrow(UsageError);
    expect(() => parseCliArgs(["--text", "  "], { IRIS_TOKEN: "t" })).toThrow(UsageError);
  });

  it("accepts --mode chat", () => {
    expect(parseCliArgs(["--text", "hi", "--mode", "chat"], { IRIS_TOKEN: "t" })).toMatchObject({
      mode: "chat",
    });
  });

  it("accepts every wire mode", () => {
    for (const mode of ["hermes", "transcribe", "auto", "chat", "journal", "tab"]) {
      expect(parseCliArgs(["a.m4a", "--mode", mode], { IRIS_TOKEN: "t" })).toMatchObject({ mode });
    }
  });

  it("accepts --mode transcribe", () => {
    expect(parseCliArgs(["a.m4a", "--mode", "transcribe"], { IRIS_TOKEN: "t" })).toMatchObject({
      mode: "transcribe",
    });
  });

  it("rejects bad usage", () => {
    expect(() => parseCliArgs(["a.m4a"], {})).toThrow(UsageError);
    expect(() => parseCliArgs([], { IRIS_TOKEN: "t" })).toThrow(UsageError);
    expect(() => parseCliArgs(["a", "b"], { IRIS_TOKEN: "t" })).toThrow(UsageError);
    expect(() => parseCliArgs(["a", "--mode", "nope"], { IRIS_TOKEN: "t" })).toThrow(UsageError);
    expect(() => parseCliArgs(["a", "--wait", "0"], { IRIS_TOKEN: "t" })).toThrow(UsageError);
    expect(() => parseCliArgs(["a", "--bogus"], { IRIS_TOKEN: "t" })).toThrow(UsageError);
  });
});

describe("listSegments", () => {
  it("sorts numerically and ignores other files", async () => {
    const dir = await tempDir();
    for (const name of ["seg00010.m4a", "seg00002.m4a", "seg00001.m4a", "notes.txt"]) {
      await writeFile(join(dir, name), "x");
    }
    const names = (await listSegments(dir)).map((path) => path.split("/").pop());
    expect(names).toEqual(["seg00001.m4a", "seg00002.m4a", "seg00010.m4a"]);
  });
});

describe("formatSummary", () => {
  const memo: MemoWire = {
    id: "0190aaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
    state: "notified",
    failedStep: null,
    error: null,
    audioSeconds: 24.5,
    transcript: "x".repeat(300),
    replyText: "hello\nworld",
    summary: { headline: "Head", detail: "Detail" },
    kind: "task",
    actions: ["todo_add", "calendar_search"],
    steps: [
      {
        step: "transcribe",
        status: "done",
        startedAt: "2026-01-01T00:00:00.000Z",
        finishedAt: "2026-01-01T00:00:01.500Z",
        error: null,
        costUsd: 0.001,
      },
      {
        step: "act",
        status: "done",
        startedAt: "2026-01-01T00:00:02.000Z",
        finishedAt: "2026-01-01T00:00:03.000Z",
        error: null,
        costUsd: 0.0005,
      },
      {
        step: "notify",
        status: "done",
        startedAt: null,
        finishedAt: null,
        error: null,
        costUsd: null,
      },
    ],
  };

  it("prints ids, clipped text, timings and summed cost", () => {
    const text = formatSummary(memo);
    expect(text).toContain("trace       0190aaaabbbb4ccc8dddeeeeeeeeeeee");
    expect(text).toContain(`transcript  ${"x".repeat(200)}...`);
    expect(text).toContain("reply       hello world");
    expect(text).toContain("kind        task");
    expect(text).toContain("actions     todo_add, calendar_search");
    expect(text).toContain("transcribe:done 1.5s  act:done 1.0s  notify:done");
    expect(text).toContain("costUsd     $0.0015");
  });

  it("shows the failed step and tolerates missing fields", () => {
    const text = formatSummary({ id: "a-b", state: "failed", failedStep: "act", error: "boom" });
    expect(text).toContain("failed      act: boom");
    expect(text).toContain("costUsd     -");
    expect(text).toContain("kind        -");
    expect(text).toContain("actions     -");
  });
});
