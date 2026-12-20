import { afterAll, describe, expect, it } from "bun:test";
import { captureLogs } from "../memo/test-support.js";
import type { FactoryDocument } from "../ports/factory-artifacts.js";
import { createFactoryArtifacts } from "./factory-artifacts.js";

const TOKEN = "factory-read-token-0123456789abcdef";
const MAX = 1000;

interface Seen {
  path: string;
  authorization: string | null;
}
const seen: Seen[] = [];
let respond: (path: string) => Response | Promise<Response> = () =>
  new Response("", { status: 500 });

const server = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  fetch(req) {
    const path = new URL(req.url).pathname;
    seen.push({ path, authorization: req.headers.get("authorization") });
    return respond(path);
  },
});
afterAll(() => server.stop(true));

const answer = (content: string, artifact: Record<string, unknown> = {}) =>
  Response.json({
    artifact: { title: "Report", format: "html", ...artifact },
    revision: 1,
    content,
    imageHosts: [],
  });

function setup(timeoutMs?: number) {
  seen.length = 0;
  return createFactoryArtifacts({
    url: `http://127.0.0.1:${server.port}/`,
    token: TOKEN,
    consoleUrl: "https://console.example.com/",
    ...(timeoutMs !== undefined && { timeoutMs }),
  });
}

describe("factory artifacts", () => {
  it("reads an html artifact with the read token", async () => {
    const factory = setup();
    respond = () => answer("<h1>Hi</h1>");
    const doc = (await factory.read("artifact_abc", { maxBytes: MAX })) as FactoryDocument;
    expect(doc.title).toBe("Report");
    expect(doc.format).toBe("html");
    expect(new TextDecoder().decode(doc.bytes)).toBe("<h1>Hi</h1>");
    expect(seen).toEqual([
      { path: "/v1/artifacts/artifact_abc", authorization: `Bearer ${TOKEN}` },
    ]);
  });

  it("reads markdown and counts the content in UTF-8 bytes", async () => {
    const factory = setup();
    respond = () => answer("é".repeat(MAX / 2), { format: "markdown" });
    const doc = await factory.read("artifact_abc", { maxBytes: MAX });
    expect(doc).toMatchObject({ format: "markdown", title: "Report" });
    respond = () => answer("é".repeat(MAX / 2 + 1), { format: "markdown" });
    expect(await factory.read("artifact_abc", { maxBytes: MAX })).toEqual({
      tooLarge: true,
      title: "Report",
      bytes: MAX + 2,
    });
  });

  it("answers tooLarge with the title and size when the content is over the cap", async () => {
    const factory = setup();
    respond = () => answer("x".repeat(MAX + 1));
    expect(await factory.read("artifact_abc", { maxBytes: MAX })).toEqual({
      tooLarge: true,
      title: "Report",
      bytes: MAX + 1,
    });
  });

  it("reads content under the cap whose JSON escaping outgrows the cap plus the envelope", async () => {
    const factory = setup();
    // Every newline travels as two bytes: 100,000 of them are about 200 KB on the wire, past 100,000 + 64 KiB.
    const max = 100_000;
    respond = () => answer("\n".repeat(max));
    const doc = (await factory.read("artifact_abc", { maxBytes: max })) as FactoryDocument;
    expect(doc.bytes.byteLength).toBe(max);
  });

  it("stops reading a body that outgrows twice the cap plus the envelope and answers tooLarge without a title", async () => {
    const factory = setup();
    respond = () => answer("x".repeat(2 * MAX + 64 * 1024 + 10));
    const doc = await factory.read("artifact_abc", { maxBytes: MAX });
    expect(doc).toMatchObject({ tooLarge: true, title: "" });
    expect((doc as { bytes: number }).bytes).toBeGreaterThan(2 * MAX + 64 * 1024);
  });

  it("carries a long title whole: capping it is the caller's", async () => {
    const factory = setup();
    const title = "T".repeat(250);
    respond = () => answer("# x", { title, format: "markdown" });
    const doc = (await factory.read("artifact_abc", { maxBytes: MAX })) as FactoryDocument;
    expect(doc.title).toBe(title);
  });

  it.each([401, 403, 404, 500])("answers null on %d", async (status) => {
    const factory = setup();
    respond = () => new Response("nope", { status });
    expect(await factory.read("artifact_abc", { maxBytes: MAX })).toBeNull();
  });

  it("answers null for a format Iris does not serve, a missing content and a body that is not JSON", async () => {
    const factory = setup();
    respond = () => answer("<svg/>", { format: "svg" });
    expect(await factory.read("artifact_abc", { maxBytes: MAX })).toBeNull();
    respond = () => Response.json({ artifact: { title: "t", format: "html" }, content: null });
    expect(await factory.read("artifact_abc", { maxBytes: MAX })).toBeNull();
    respond = () => new Response("<html>");
    expect(await factory.read("artifact_abc", { maxBytes: MAX })).toBeNull();
  });

  describe("a view", () => {
    const VIEW = {
      artifact: "artifact_abc",
      revision: 2,
      version: 1,
      title: "Where we stand",
      resolvedAt: "2026-12-20T10:00:00Z",
      blocks: [
        {
          block: "Headline",
          title: "Now",
          status: "ok",
          bindings: [{ label: "Alpha plan", read: "plans", path: "a", status: "ok", value: 1 }],
          text: "Alpha plan is on row 3.",
        },
        { block: "ChainView", status: "ok", bindings: [], chain: { nodes: [] } },
      ],
    };
    const route = (view: () => Response) => (path: string) =>
      path.endsWith("/view") ? view() : answer("{spec}", { title: "Standing", format: "view" });

    it("reads the figures with a second request on the read token", async () => {
      const factory = setup();
      respond = route(() => Response.json(VIEW));
      expect(await factory.read("artifact_abc", { maxBytes: MAX })).toEqual({
        title: "Standing",
        view: {
          title: "Where we stand",
          blocks: [
            {
              block: "Headline",
              title: "Now",
              status: "ok",
              bindings: [{ label: "Alpha plan", status: "ok" }],
              text: "Alpha plan is on row 3.",
            },
            { block: "ChainView", status: "ok", bindings: [] },
          ],
        },
      });
      expect(seen).toEqual([
        { path: "/v1/artifacts/artifact_abc", authorization: `Bearer ${TOKEN}` },
        { path: "/v1/artifacts/artifact_abc/view", authorization: `Bearer ${TOKEN}` },
      ]);
    });

    it("does not count the spec against the cap", async () => {
      const factory = setup();
      respond = (path) =>
        path.endsWith("/view")
          ? Response.json(VIEW)
          : answer("x".repeat(MAX + 1), { format: "view" });
      expect(await factory.read("artifact_abc", { maxBytes: MAX })).toMatchObject({
        view: { title: "Where we stand" },
      });
    });

    it.each([
      ["a failing request", () => new Response("nope", { status: 500 })],
      ["a body that is not JSON", () => new Response("<html>")],
      ["a body of another shape", () => Response.json({ title: "t", blocks: [{ block: "Nope" }] })],
      [
        "a body past the cap",
        () => Response.json({ ...VIEW, pad: "x".repeat(2 * MAX + 64 * 1024) }),
      ],
    ])("answers null for %s and logs the reason, never a body", async (_name, view) => {
      const factory = setup();
      respond = route(view);
      const { result, lines } = await captureLogs(() =>
        factory.read("artifact_abc", { maxBytes: MAX }),
      );
      expect(result).toBeNull();
      expect(lines.find((l) => l["event"] === "factory.artifact_unavailable")).toBeDefined();
      expect(JSON.stringify(lines)).not.toContain(TOKEN);
    });
  });

  it("answers null when the server hangs", async () => {
    const factory = setup(50);
    respond = () => new Promise<Response>(() => {});
    expect(await factory.read("artifact_abc", { maxBytes: MAX })).toBeNull();
  });

  it("answers null when nothing listens", async () => {
    const factory = createFactoryArtifacts({
      url: "http://127.0.0.1:1",
      token: TOKEN,
      consoleUrl: "https://console.example.com",
    });
    expect(await factory.read("artifact_abc", { maxBytes: MAX })).toBeNull();
  });

  it("logs a reason for a failure and never the token or the content", async () => {
    const factory = setup();
    const secret = "SECRET-CONTENT-MARKER";
    const { lines } = await captureLogs(async () => {
      respond = () => new Response(secret, { status: 403 });
      await factory.read("artifact_abc", { maxBytes: MAX });
      respond = () => answer(secret, { format: "svg" });
      await factory.read("artifact_abc", { maxBytes: MAX });
      respond = () => answer(secret);
      await factory.read("artifact_abc", { maxBytes: MAX });
    });
    expect(lines.map((l) => [l["event"], l["reason"]])).toEqual([
      ["factory.artifact_unavailable", 403],
      ["factory.artifact_unavailable", "unexpected_shape"],
    ]);
    const all = JSON.stringify(lines);
    expect(all).not.toContain(TOKEN);
    expect(all).not.toContain(secret);
  });

  it("builds the Console link from the base and the id", () => {
    expect(setup().consoleUrl("artifact_abc")).toBe(
      "https://console.example.com/artifacts/artifact_abc",
    );
  });
});
