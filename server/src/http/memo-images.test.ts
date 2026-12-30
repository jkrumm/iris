import { describe, expect, it } from "bun:test";
import { fakeAudio, captureLogs } from "../memo/test-support.js";
import { PURGE_AFTER_MS } from "../memo/memo.js";
import { createAudioRetention } from "../memo/audio-retention.js";
import { createPurger } from "../memo/purge.js";
import { UNREFERENCED_GRACE_MS, MAX_TURN_IMAGE_BYTES } from "../media/images.js";
import { drawImage } from "../media/test-support.js";
import { createStepHandlers } from "../pipeline/steps.js";
import {
  fakeDestination,
  fakeImageNormalizer,
  fakeNotifier,
  fakeSummarizer,
  fakeTranscriber,
} from "../ports/fakes.js";
import { call, PHONE, testApp } from "./test-support.js";

type Body = Record<string, unknown>;
interface Json {
  id: string;
  ref?: string;
  message?: string;
  transcript?: string;
  images?: unknown[];
  [key: string]: unknown;
}
const json = async (res: Response) => (await res.json()) as Json;

function setup(options: { images?: false; failFirstTurn?: boolean } = {}) {
  const inner = fakeDestination({ sessionPerMemo: true });
  let failing = options.failFirstTurn === true;
  const destination: typeof inner = {
    calls: inner.calls,
    stop: async () => "not_running",
    async deliver(params) {
      if (!failing) return inner.deliver(params);
      failing = false;
      inner.calls.push(params);
      throw new Error("hermes is down");
    },
  };
  const harness: ReturnType<typeof testApp> = testApp({
    ...(options.images === false && { images: false as const }),
    imageNormalizer: fakeImageNormalizer(),
    handlers: (store) =>
      createStepHandlers({
        store,
        audio: fakeAudio(),
        transcriber: fakeTranscriber(),
        destination,
        summarizer: fakeSummarizer(),
        notifier: fakeNotifier(),
        images: { read: (id) => harness.images?.read(id) ?? Promise.resolve(null) },
      }),
  });
  const upload = async (width = 40, height = 30) => {
    const res = await call(harness.app, {
      method: "POST",
      path: "/v1/uploads",
      headers: { ...PHONE, "content-type": "image/png" },
      body: drawImage({ format: "png", width, height }),
    });
    expect(res.status).toBe(200);
    return (await json(res)).ref as string;
  };
  const text = (body: Body) =>
    call(harness.app, {
      method: "POST",
      path: "/v1/memos/text",
      json: {
        id: crypto.randomUUID(),
        mode: "hermes",
        startedAt: "2026-01-01T00:00:00.000Z",
        ...body,
      },
    });
  const settled = async (id: string) => {
    const res = await call(harness.app, { path: `/v1/memos/${id}/result?wait=5` });
    expect(res.status).toBe(200);
    return json(res);
  };
  return { ...harness, destination, upload, text, settled };
}

const idOf = (ref: string) => ref.slice("iris-image:".length);

describe("a typed memo with pictures", () => {
  it("lists them on the memo, hands Hermes the text and the stored copies, and serves each one", async () => {
    const h = setup();
    const [a, b] = [await h.upload(40, 30), await h.upload(50, 20)];
    const res = await h.text({ text: "  what is on these?  ", images: [a, b] });
    expect(res.status).toBe(202);
    const memo = await json(res);
    expect(memo.images).toEqual([
      { index: 0, width: 40, height: 30 },
      { index: 1, width: 50, height: 20 },
    ]);
    await h.settled(memo.id);

    expect(h.destination.calls).toHaveLength(1);
    const sent = h.destination.calls[0];
    expect(sent?.transcript).toBe("what is on these?");
    expect(sent?.images?.map((image) => image.type)).toEqual(["image/png", "image/png"]);
    expect(sent?.images?.[0]?.bytes).toEqual(h.imageStore.files.get(idOf(a))?.bytes);
    expect(sent?.images?.[1]?.bytes).toEqual(h.imageStore.files.get(idOf(b))?.bytes);

    const detail = await json(await call(h.app, { path: `/v1/memos/${memo.id}` }));
    expect(detail.images).toHaveLength(2);
    const second = await call(h.app, { path: `/v1/memos/${memo.id}/images/1` });
    expect(second.status).toBe(200);
    expect(second.headers.get("content-type")).toBe("image/png");
    const stored = h.imageStore.files.get(idOf(b))?.bytes ?? new Uint8Array();
    expect(Buffer.from(await second.arrayBuffer()).equals(stored)).toBe(true);
    const etag = second.headers.get("etag") ?? "";
    const again = await call(h.app, {
      path: `/v1/memos/${memo.id}/images/1`,
      headers: { ...PHONE, "if-none-match": etag },
    });
    expect(again.status).toBe(304);
    expect((await call(h.app, { path: `/v1/memos/${memo.id}/images/2` })).status).toBe(404);
  });

  it("carries no images, and sends Hermes no images, when it came with none", async () => {
    const h = setup();
    const memo = await json(await h.text({ text: "just words" }));
    expect(memo).not.toHaveProperty("images");
    await h.settled(memo.id);
    expect(h.destination.calls[0]).not.toHaveProperty("images");
    expect((await call(h.app, { path: `/v1/memos/${memo.id}/images/0` })).status).toBe(404);
  });

  it("answers 422 naming a reference no upload answers for, and creates nothing", async () => {
    const h = setup();
    const known = await h.upload();
    const unknown = `iris-image:${"b".repeat(32)}`;
    const id = crypto.randomUUID();
    const res = await h.text({ id, text: "look", images: [known, unknown] });
    expect(res.status).toBe(422);
    const body = await json(res);
    expect(body).toMatchObject({ error: "unknown_image", unknown: [unknown] });
    expect(body.message).toContain(unknown);
    expect((await call(h.app, { path: `/v1/memos/${id}` })).status).toBe(404);
  });

  it("is 400 for a reference that is not one, more than six pictures and a mode without Hermes", async () => {
    const h = setup();
    const ref = await h.upload();
    expect((await h.text({ text: "x", images: ["https://example.com/a.png"] })).status).toBe(400);
    expect((await h.text({ text: "x", images: Array(7).fill(ref) })).status).toBe(400);
    const transcribe = await h.text({ text: "x", mode: "transcribe", images: [ref] });
    expect(transcribe.status).toBe(400);
    expect((await json(transcribe)).message).toContain("images");
    expect((await h.text({ text: "x", images: Array(6).fill(ref) })).status).toBe(202);
  });

  it("is 413 when the stored copies together pass what one turn may carry", async () => {
    const h = setup();
    const refs: string[] = [];
    for (const n of [1, 2, 3]) {
      const id = n.toString(16).padStart(32, "0");
      const bytes = new Uint8Array(2.5 * 1024 * 1024);
      bytes.set([
        0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 8, 0,
        0, 0, 8,
      ]);
      await h.imageStore.put({ id, type: "image/png", bytes });
      refs.push(`iris-image:${id}`);
    }
    expect((await h.text({ text: "two fit", images: refs.slice(0, 2) })).status).toBe(202);
    const res = await h.text({ text: "three do not", images: refs });
    expect(res.status).toBe(413);
    expect(await json(res)).toMatchObject({ error: "too_large", maxBytes: MAX_TURN_IMAGE_BYTES });
  });

  it("may be pictures alone: the text is a fixed line in the app's language", async () => {
    const h = setup();
    const ref = await h.upload();
    const german = await json(await h.text({ text: "", images: [ref] }));
    expect(german.transcript).toBe("Schau dir das Bild an.");
    const english = await json(await h.text({ text: "   ", images: [ref], language: "en-GB" }));
    expect(english.transcript).toBe("Take a look at the picture.");
    const other = await json(await h.text({ text: "", images: [ref], language: "fr" }));
    expect(other.transcript).toBe("Schau dir das Bild an.");
    await h.settled(english.id);
    expect(h.destination.calls.find((c) => c.memoId === english.id)?.transcript).toBe(
      "Take a look at the picture.",
    );
    expect((await h.text({ text: "  " })).status).toBe(400);
  });

  it("is idempotent by id: the same pictures return the memo, other ones are a conflict", async () => {
    const h = setup();
    const [a, b] = [await h.upload(10, 10), await h.upload(11, 11)];
    const body = { id: crypto.randomUUID(), text: "same", images: [a] };
    expect((await h.text(body)).status).toBe(202);
    expect((await h.text(body)).status).toBe(202);
    expect((await h.text({ ...body, images: [b] })).status).toBe(409);
    expect((await h.text({ ...body, images: undefined })).status).toBe(409);
  });

  it("sends them again on a retry, and a follow-up turn does not repeat them", async () => {
    const h = setup({ failFirstTurn: true });
    const ref = await h.upload();
    const first = await json(await h.text({ text: "what is this?", images: [ref] }));
    expect(await h.settled(first.id)).toMatchObject({ state: "failed", failedStep: "act" });
    const retried = await call(h.app, {
      method: "POST",
      path: `/v1/memos/${first.id}/retry`,
      json: { from: "act" },
    });
    expect(retried.status).toBe(202);
    await h.settled(first.id);
    expect(h.destination.calls.map((c) => c.images?.length)).toEqual([1, 1]);

    const followUp = await json(await h.text({ text: "and the colours?", threadId: first.id }));
    await h.settled(followUp.id);
    expect(h.destination.calls).toHaveLength(3);
    expect(h.destination.calls[2]).toMatchObject({ threadId: first.id });
    expect(h.destination.calls[2]).not.toHaveProperty("images");
  });

  it("logs the count and the bytes, never a reference", async () => {
    const h = setup();
    const ref = await h.upload();
    const { lines } = await captureLogs(async () => h.text({ text: "x", images: [ref] }));
    const line = lines.find((l) => l["event"] === "memo.images_attached");
    expect(line).toMatchObject({ count: 1, bytes: expect.any(Number) });
    expect(JSON.stringify(lines)).not.toContain(idOf(ref));
  });

  it("is 503 without the uploads subsystem", async () => {
    const h = setup({ images: false });
    expect((await h.text({ text: "x", images: [`iris-image:${"c".repeat(32)}`] })).status).toBe(
      503,
    );
    expect((await h.text({ text: "x" })).status).toBe(202);
  });
});

describe("a recorded memo with pictures", () => {
  const record = async (h: ReturnType<typeof setup>, mode = "hermes") => {
    const id = crypto.randomUUID();
    await call(h.app, {
      method: "POST",
      path: "/v1/memos",
      json: { id, mode, startedAt: "2026-01-01T00:00:00.000Z" },
    });
    await call(h.app, {
      method: "PUT",
      path: `/v1/memos/${id}/segments/0`,
      headers: { ...PHONE, "content-type": "audio/mp4" },
      body: new Uint8Array(8).fill(3),
    });
    return id;
  };
  const complete = (h: ReturnType<typeof setup>, id: string, body: Body) =>
    call(h.app, {
      method: "POST",
      path: `/v1/memos/${id}/complete`,
      json: { segmentCount: 1, ...body },
    });

  it("takes them at complete, the last list wins, and a replay changes nothing", async () => {
    const h = setup();
    const [a, b] = [await h.upload(10, 10), await h.upload(11, 11)];
    const id = await record(h);
    const done = await complete(h, id, { images: [a, b] });
    expect(done.status).toBe(202);
    expect((await json(done)).images).toHaveLength(2);
    await h.settled(id);
    expect(h.destination.calls[0]?.images).toHaveLength(2);
    const replay = await complete(h, id, { images: [a] });
    expect(replay.status).toBe(202);
    expect((await json(replay)).images).toHaveLength(2);

    const other = await record(h);
    expect((await complete(h, other, { images: [a] })).status).toBe(202);
    expect((await complete(h, other, { images: [b] })).status).toBe(202);
  });

  it("is 422 for an unknown reference and leaves the memo receiving, then completes without it", async () => {
    const h = setup();
    const id = await record(h);
    const unknown = `iris-image:${"d".repeat(32)}`;
    const res = await complete(h, id, { images: [unknown] });
    expect(res.status).toBe(422);
    expect(await json(res)).toMatchObject({ error: "unknown_image", unknown: [unknown] });
    expect((await complete(h, id, {})).status).toBe(202);
  });

  it("is 400 in a mode that never reaches Hermes", async () => {
    const h = setup();
    const ref = await h.upload();
    const id = await record(h, "transcribe");
    expect((await complete(h, id, { images: [ref] })).status).toBe(400);
  });
});

describe("the stored copies of a memo's pictures", () => {
  it("live as long as the memo and go with it", async () => {
    const h = setup();
    const ref = await h.upload();
    const memo = await json(await h.text({ text: "keep me", images: [ref] }));
    await h.settled(memo.id);
    const purger = createPurger({
      store: h.store,
      audio: h.audio,
      speechCache: h.speechCache,
      assets: h.assets,
      retention: createAudioRetention({ store: h.store, audio: h.audio, clock: h.clock }),
      images: h.images,
      clock: h.clock,
    });
    h.clock.advance(UNREFERENCED_GRACE_MS * 3);
    expect(await purger.sweep()).toEqual([]);
    expect(h.imageStore.files.has(idOf(ref))).toBe(true);

    expect((await call(h.app, { method: "DELETE", path: `/v1/memos/${memo.id}` })).status).toBe(
      200,
    );
    // still restorable, so the pictures stay
    await purger.sweep();
    expect(h.imageStore.files.has(idOf(ref))).toBe(true);
    h.clock.advance(PURGE_AFTER_MS + 1000);
    expect(await purger.sweep()).toEqual([memo.id]);
    expect(h.imageStore.files.has(idOf(ref))).toBe(false);
    expect((await call(h.app, { path: `/v1/memos/${memo.id}` })).status).toBe(404);
  });
});
