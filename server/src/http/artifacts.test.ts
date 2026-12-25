import { describe, expect, it } from "bun:test";
import { captureLogs, seedMemo, transition } from "../memo/test-support.js";
import { createReplyAssets } from "../memo/reply-assets.js";
import { fakeAssetStore, fakeDiagramRenderer } from "../ports/fakes.js";
import { call, testApp } from "./test-support.js";

const fence = (info: string, body: string) => `\`\`\`${info}\n${body}\n\`\`\``;
const SPEC = { type: "callout", tone: "info", title: "Note", body: "Hello" };

async function withArtifacts() {
  const assets = fakeAssetStore();
  const h = testApp({ assets });
  const { id } = seedMemo(h.store, "acted");
  const replyText = [
    "Intro",
    fence("iris-show", JSON.stringify(SPEC)),
    fence("iris-show", '{"type":"table","columns":[]}'),
    fence('iris-doc title="Plan" format=markdown', "# Plan"),
    fence("iris-doc format=html", "<h1>Plan</h1>"),
  ].join("\n\n");
  const replies = createReplyAssets({ store: h.store, assets, renderer: fakeDiagramRenderer() });
  const { lines } = await captureLogs(async () => {
    await replies.sync({ memoId: id, replyText });
    h.store.completeStep({ id, step: "act", from: "acted", to: "acted", patch: { replyText } });
    await replies.idle();
  });
  const detail = async () =>
    (await call(h.app, { path: `/v1/memos/${id}` }).then((r) => r.json())) as {
      replyArtifacts?: {
        index: number;
        kind: string;
        title?: string;
        format?: string;
        assetId: string;
        bytes: number;
      }[];
    };
  const get = (assetId: string) => call(h.app, { path: `/v1/memos/${id}/assets/${assetId}` });
  return { id, lines, detail, get };
}

describe("reply artifacts on the wire", () => {
  it("lists exactly the valid artifacts and logs the invalid fence once", async () => {
    const { detail, lines, id } = await withArtifacts();
    const body = await detail();
    expect(body.replyArtifacts?.map((a) => [a.kind, a.index, a.title, a.format])).toEqual([
      ["show", 0, "Note", undefined],
      ["doc", 0, "Plan", "markdown"],
      ["doc", 1, undefined, "html"],
    ]);
    const invalid = lines.filter((l) => l["event"] === "reply.artifact_invalid");
    expect(invalid).toEqual([
      expect.objectContaining({ memo_id: id, kind: "show", index: 1, reason: "bad_spec" }),
    ]);
  });

  it("omits replyArtifacts when a reply has none", async () => {
    const h = testApp();
    const { id } = seedMemo(h.store, "notified");
    const body = (await call(h.app, { path: `/v1/memos/${id}` }).then((r) => r.json())) as object;
    expect("replyArtifacts" in body).toBe(false);
  });

  it("serves each artifact with its content type, and the sandbox CSP on html", async () => {
    const { detail, get } = await withArtifacts();
    const [spec, markdown, html] = (await detail()).replyArtifacts ?? [];

    const show = await get(spec?.assetId ?? "");
    expect([show.status, show.headers.get("content-type")]).toEqual([200, "application/json"]);
    expect(show.headers.get("x-content-type-options")).toBe("nosniff");
    expect(show.headers.get("content-security-policy")).toBeNull();
    expect(await show.json()).toEqual(SPEC);

    const md = await get(markdown?.assetId ?? "");
    expect(md.headers.get("content-type")).toBe("text/markdown; charset=utf-8");
    expect(md.headers.get("content-security-policy")).toBeNull();
    expect(await md.text()).toBe("# Plan");

    const page = await get(html?.assetId ?? "");
    expect(page.headers.get("content-type")).toBe("text/html; charset=utf-8");
    expect(page.headers.get("content-security-policy")).toBe(
      "sandbox; default-src 'none'; style-src 'unsafe-inline'; img-src data:",
    );
    expect(page.headers.get("cache-control")).toContain("immutable");
  });
});

type ArtifactPage = {
  items: {
    memoId: string;
    assetId: string;
    kind: string;
    format: string | null;
    title: string | null;
    threadTitle: string | null;
  }[];
  nextCursor: string | null;
};

describe("the artifact list", () => {
  async function library() {
    const assets = fakeAssetStore();
    const h = testApp({ assets });
    const replies = createReplyAssets({ store: h.store, assets, renderer: fakeDiagramRenderer() });
    const answer = async (headline: string, replyText: string) => {
      const { id } = seedMemo(h.store, "acted");
      await replies.sync({ memoId: id, replyText });
      h.store.completeStep({
        id,
        step: "act",
        from: "acted",
        to: "acted",
        patch: { replyText, summary: { headline, detail: "", spoken: "" } },
      });
      await replies.idle();
      transition(h.store, { id, from: "acted", to: "summarized" });
      transition(h.store, { id, from: "summarized", to: "notified" });
      return id;
    };
    const older = await answer(
      "Wochenplan",
      [
        fence("iris-show", JSON.stringify(SPEC)),
        fence("iris-doc format=html", "<h1>Plan</h1>"),
      ].join("\n\n"),
    );
    const newer = await answer(
      "Budget",
      fence('iris-doc title="Budget" format=markdown', "# Budget"),
    );
    const list = async (query: string) => {
      const res = await call(h.app, { path: "/v1/artifacts" + query });
      return { status: res.status, body: (await res.json()) as ArtifactPage };
    };
    return { h, older, newer, list, answer };
  }

  it("pages newest memo first, each artifact once, and a cursor resumes inside a memo", async () => {
    const { list, older, newer } = await library();
    const first = await list("?limit=2");
    expect(first.body.items.map((a) => a.memoId)).toEqual([newer, older]);
    const second = await list("?limit=2&cursor=" + encodeURIComponent(first.body.nextCursor ?? ""));
    expect(second.body.items.map((a) => a.memoId)).toEqual([older]);
    expect(second.body.nextCursor).toBeNull();
    expect(new Set([...first.body.items, ...second.body.items].map((a) => a.assetId)).size).toBe(3);
  });

  it("q matches the title or the headline, ignoring case", async () => {
    const { list, older, newer } = await library();
    expect((await list("?q=BUDGET")).body.items.map((a) => a.memoId)).toEqual([newer]);
    expect((await list("?q=wochen")).body.items.map((a) => a.memoId)).toEqual([older, older]);
  });

  it("q finds a capital umlaut in a title and in a headline", async () => {
    const { answer, list } = await library();
    const titled = await answer(
      "Ölstand",
      fence('iris-doc title="Ärger im Büro" format=markdown', "# x"),
    );
    const untitled = await answer("Übersicht", fence("iris-doc format=markdown", "# y"));
    const found = async (q: string) =>
      (await list("?q=" + encodeURIComponent(q))).body.items.map((a) => a.memoId);
    expect(await found("ärger")).toEqual([titled]);
    expect(await found("öl")).toEqual([titled]);
    expect(await found("ÜBERSICHT")).toEqual([untitled]);
  });

  it("q keeps its limits: a deleted memo stays absent and a cursor still advances", async () => {
    const { h, list, older } = await library();
    const first = await list("?q=wochen&limit=1");
    expect(first.body.items.map((a) => a.memoId)).toEqual([older]);
    const second = await list(
      "?q=wochen&limit=1&cursor=" + encodeURIComponent(first.body.nextCursor ?? ""),
    );
    expect(second.body.items.map((a) => a.assetId)).not.toEqual(
      first.body.items.map((a) => a.assetId),
    );
    expect(second.body.nextCursor).toBeNull();
    await call(h.app, { method: "DELETE", path: "/v1/memos/" + older });
    expect((await list("?q=wochen")).body.items).toEqual([]);
  });

  it("falls back to the memo headline for a title, and drops a deleted memo's artifacts", async () => {
    const { h, list, older, newer } = await library();
    const plan = (await list("")).body.items.find((a) => a.memoId === older && a.kind === "doc");
    expect([plan?.title, plan?.format]).toEqual(["Wochenplan", "html"]);
    await call(h.app, { method: "DELETE", path: "/v1/memos/" + older });
    expect((await list("")).body.items.map((a) => a.memoId)).toEqual([newer]);
  });

  it("names the conversation of each artifact: its thread's title, null without a thread", async () => {
    const { h, list, older, newer } = await library();
    expect(h.store.startTranscriptThread({ id: older, title: "Wochenmarkt" })).toBe(true);
    const items = (await list("")).body.items;
    expect(items.filter((a) => a.memoId === older).map((a) => a.threadTitle)).toEqual([
      "Wochenmarkt",
      "Wochenmarkt",
    ]);
    expect(items.find((a) => a.memoId === newer)?.threadTitle).toBeNull();
  });

  it("answers 400 to a malformed cursor", async () => {
    const { list } = await library();
    expect((await list("?cursor=nope")).status).toBe(400);
  });
});
