import { describe, expect, it } from "bun:test";
import { seedMemo } from "../memo/test-support.js";
import { call, testApp } from "./test-support.js";

type Ctx = ReturnType<typeof testApp>;
interface Page {
  items: { id: string }[];
  nextCursor: string | null;
}

const list = async (app: Ctx["app"], query: string): Promise<Page> => {
  const res = await call(app, { path: `/v1/memos${query}` });
  expect(res.status).toBe(200);
  return (await res.json()) as Page;
};

function transcript(store: Ctx["store"]) {
  const id = crypto.randomUUID();
  store.createMemo({
    id,
    mode: "transcribe",
    device: "iphone",
    startedAt: "2026-01-01T00:00:00.000Z",
  });
  return id;
}

describe("GET /v1/memos?transcripts", () => {
  it("splits transcripts from everything else and pages each side on its own", async () => {
    const { app, store } = testApp();
    const note = seedMemo(store, "receiving").id;
    const first = transcript(store);
    const second = transcript(store);
    const chat = seedMemo(store, "receiving").id;

    const only = await list(app, "?transcripts=only");
    expect(only.items.map((item) => item.id).toSorted()).toEqual([first, second].toSorted());
    const rest = await list(app, "?transcripts=exclude");
    expect(rest.items.map((item) => item.id).toSorted()).toEqual([note, chat].toSorted());
    expect((await list(app, "")).items).toHaveLength(4);

    const paged = await list(app, "?transcripts=only&limit=1");
    expect(paged.items).toHaveLength(1);
    expect(paged.nextCursor).not.toBeNull();
    const next = await list(app, `?transcripts=only&limit=1&cursor=${paged.nextCursor}`);
    expect(next.items).toHaveLength(1);
    expect(next.nextCursor).toBeNull();
  });

  it("composes with collapse=thread and refuses an unknown value", async () => {
    const { app, store } = testApp();
    const id = transcript(store);
    expect(
      (await list(app, "?collapse=thread&transcripts=only")).items.map((item) => item.id),
    ).toEqual([id]);
    expect((await list(app, "?collapse=thread&transcripts=exclude")).items).toEqual([]);
    const bad = await call(app, { path: "/v1/memos?transcripts=all" });
    expect(bad.status).toBe(400);
  });
});
