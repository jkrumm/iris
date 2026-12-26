import { describe, expect, it } from "bun:test";
import { MemoError } from "../memo/errors.js";
import { captureLogs } from "../memo/test-support.js";
import { manualClock } from "basalt-server/test";
import { fakeImageNormalizer, fakeImageStore } from "../ports/fakes.js";
import { createImages, MAX_TURN_IMAGE_BYTES, UNREFERENCED_GRACE_MS } from "./images.js";
import { drawImage } from "./test-support.js";

function setup(documents: string[] = []) {
  const clock = manualClock("2026-01-01T00:00:00.000Z");
  const store = fakeImageStore(clock);
  const normalizer = fakeImageNormalizer();
  const docs = { texts: documents };
  const images = createImages({ store, normalizer, clock, referrers: async () => docs.texts });
  return { clock, store, normalizer, images, docs };
}

const png = (width = 20, height = 10) => drawImage({ format: "png", width, height });
const idOf = (ref: string) => ref.slice("iris-image:".length);

describe("upload", () => {
  it("stores the normalised copy and answers its ref and size", async () => {
    const { images, store } = setup();
    const result = await images.upload(png(20, 10));
    expect(result).toEqual({
      ref: expect.stringMatching(/^iris-image:[0-9a-f]{32}$/),
      width: 20,
      height: 10,
    });
    expect(store.files.get(idOf(result.ref))?.type).toBe("image/png");
  });

  it("answers the same ref for the same bytes without normalising twice, and restarts the grace period", async () => {
    const { images, normalizer, clock, store } = setup();
    const bytes = png();
    const first = await images.upload(bytes);
    clock.advance(UNREFERENCED_GRACE_MS - 1000);
    const second = await images.upload(bytes);
    expect(second).toEqual(first);
    expect(normalizer.calls).toHaveLength(1);
    expect(store.files.get(idOf(first.ref))?.storedAt).toBe(clock.now().getTime());
    expect(await images.upload(png(21, 10))).not.toEqual(first);
  });

  it("refuses bytes that are not a PNG, JPEG or WebP, whatever they are called", async () => {
    const { images, normalizer } = setup();
    for (const body of ["just some text, renamed to cat.png", "<svg/>", ""]) {
      const refused = images.upload(new TextEncoder().encode(body));
      await expect(refused).rejects.toBeInstanceOf(MemoError);
      await expect(refused).rejects.toMatchObject({ code: "bad_request" });
    }
    expect(normalizer.calls).toHaveLength(0);
  });

  it("passes a normaliser's refusal on and stores nothing", async () => {
    const clock = manualClock("2026-01-01T00:00:00.000Z");
    const store = fakeImageStore(clock);
    const images = createImages({
      store,
      normalizer: fakeImageNormalizer({ failWith: new MemoError("bad_request", "not readable") }),
      clock,
      referrers: async () => [],
    });
    await expect(images.upload(png())).rejects.toMatchObject({ message: "not readable" });
    expect(store.files.size).toBe(0);
  });
});

describe("inline", () => {
  it("serves an uploaded image as a data: URL", async () => {
    const { images } = setup();
    const { ref } = await images.upload(png());
    const out = await images.inline({ text: `![Chart](${ref})`, format: "markdown" });
    expect(out.text).toMatch(/^!\[Chart\]\(data:image\/png;base64,[A-Za-z0-9+/=]+\)$/);
  });

  it("shows the alt text once the image is gone", async () => {
    const { images, store } = setup();
    const { ref } = await images.upload(png());
    store.files.clear();
    expect((await images.inline({ text: `![Chart](${ref})`, format: "markdown" })).text).toBe(
      "Chart",
    );
  });
});

describe("sweep", () => {
  it("keeps an image nobody refers to for 24 hours, then deletes it", async () => {
    const { images, store, clock } = setup();
    await images.upload(png());
    clock.advance(UNREFERENCED_GRACE_MS - 1);
    expect(await images.sweep()).toEqual({ removed: 0, kept: 1 });
    clock.advance(1);
    expect(await images.sweep()).toEqual({ removed: 1, kept: 0 });
    expect(store.files.size).toBe(0);
  });

  it("keeps a referenced image past 24 hours and deletes it with its last referrer, not before", async () => {
    const { images, store, clock, docs } = setup();
    const { ref } = await images.upload(png());
    docs.texts = [`![a](${ref})`, `<img src="${ref}" alt="b">`, "no image"];
    clock.advance(UNREFERENCED_GRACE_MS * 3);
    expect(await images.sweep()).toEqual({ removed: 0, kept: 1 });
    docs.texts = [`<img src="${ref}" alt="b">`];
    expect((await images.sweep()).removed).toBe(0);
    docs.texts = [];
    const { lines } = await captureLogs(() => images.sweep());
    expect(store.files.size).toBe(0);
    expect(lines.find((l) => l["event"] === "image.removed")).toMatchObject({
      was_referenced: true,
    });
  });

  it("deletes a young image once its last referrer is gone, and gives a re-upload a new grace period", async () => {
    const { images, store, clock, docs } = setup();
    const bytes = png();
    const { ref } = await images.upload(bytes);
    docs.texts = [`![a](${ref})`];
    await images.sweep();
    clock.advance(60_000);
    await images.upload(bytes);
    docs.texts = [];
    expect((await images.sweep()).removed).toBe(0);
    expect(store.files.size).toBe(1);
    docs.texts = [`![a](${ref})`];
    await images.sweep();
    docs.texts = [];
    expect((await images.sweep()).removed).toBe(1);
  });

  it("keeps a picture attached again while the sweep reads the documents", async () => {
    const clock = manualClock("2026-01-01T00:00:00.000Z");
    const store = fakeImageStore(clock);
    let onRead = async () => {};
    const images = createImages({
      store,
      normalizer: fakeImageNormalizer(),
      clock,
      referrers: async () => {
        await onRead();
        return [];
      },
    });
    const { ref } = await images.upload(png());
    clock.advance(UNREFERENCED_GRACE_MS);
    onRead = async () => void (await images.attach([ref]));
    expect(await images.sweep()).toEqual({ removed: 0, kept: 1 });
    expect(store.files.has(idOf(ref))).toBe(true);
  });

  it("does nothing, and reads no document, when there are no images", async () => {
    let read = 0;
    const clock = manualClock("2026-01-01T00:00:00.000Z");
    const images = createImages({
      store: fakeImageStore(clock),
      normalizer: fakeImageNormalizer(),
      clock,
      referrers: async () => {
        read++;
        return [];
      },
    });
    expect(await images.sweep()).toEqual({ removed: 0, kept: 0 });
    expect(read).toBe(0);
  });
});

describe("attach", () => {
  it("resolves references to their stored size, once each and in order, and restarts the grace period", async () => {
    const { images, store, clock } = setup();
    const a = await images.upload(png(20, 10));
    const b = await images.upload(png(30, 15));
    clock.advance(UNREFERENCED_GRACE_MS - 1000);
    const found = await images.attach([b.ref, a.ref, b.ref]);
    expect(found).toEqual([
      { id: idOf(b.ref), width: 30, height: 15, bytes: expect.any(Number) },
      { id: idOf(a.ref), width: 20, height: 10, bytes: expect.any(Number) },
    ]);
    expect(store.files.get(idOf(a.ref))?.storedAt).toBe(clock.now().getTime());
  });

  it("names every reference no upload answers for", async () => {
    const { images } = setup();
    const known = await images.upload(png());
    const gone = `iris-image:${"a".repeat(32)}`;
    const odd = "https://example.com/cat.png";
    const refused = images.attach([known.ref, gone, odd]);
    await expect(refused).rejects.toMatchObject({
      code: "unknown_image",
      payload: { unknown: [gone, odd] },
    });
    await expect(refused).rejects.toThrow(gone);
  });

  it("refuses pictures whose data URLs together pass the turn's cap", async () => {
    const { images, store } = setup();
    const fake = (n: number) => {
      const bytes = new Uint8Array(2.5 * 1024 * 1024);
      bytes.set([
        0x89,
        0x50,
        0x4e,
        0x47,
        0x0d,
        0x0a,
        0x1a,
        0x0a,
        0,
        0,
        0,
        13,
        73,
        72,
        68,
        82,
        0,
        0,
        0,
        n,
        0,
        0,
        0,
        9,
      ]);
      return bytes;
    };
    const refs: string[] = [];
    for (const n of [1, 2, 3]) {
      const id = n.toString(16).padStart(32, "0");
      await store.put({ id, type: "image/png", bytes: fake(n) });
      refs.push(`iris-image:${id}`);
    }
    expect((await images.attach(refs.slice(0, 2))).length).toBe(2);
    await expect(images.attach(refs)).rejects.toMatchObject({
      code: "too_large",
      payload: { maxBytes: MAX_TURN_IMAGE_BYTES },
    });
  });

  it("reads the stored copy back", async () => {
    const { images } = setup();
    const { ref } = await images.upload(png());
    expect((await images.read(idOf(ref)))?.type).toBe("image/png");
    expect(await images.read("f".repeat(32))).toBeNull();
  });
});
