import { describe, expect, it } from "bun:test";
import { createReplyAssets } from "../memo/reply-assets.js";
import { seedMemo } from "../memo/test-support.js";
import { UNREFERENCED_GRACE_MS } from "../media/images.js";
import { drawImage, WEBP } from "../media/test-support.js";
import { fakeAssetStore, fakeDiagramRenderer } from "../ports/fakes.js";
import { call, MAC, PHONE, testApp } from "./test-support.js";

type Harness = ReturnType<typeof testApp>;
type Json = Record<string, unknown>;

const upload = (
  app: Harness["app"],
  body: Uint8Array | string,
  type = "image/png",
  headers: Record<string, string> = PHONE,
) =>
  call(app, {
    method: "POST",
    path: "/v1/uploads",
    headers: { ...headers, "content-type": type },
    body: typeof body === "string" ? new TextEncoder().encode(body) : body,
  });

async function uploaded(
  app: Harness["app"],
  bytes = drawImage({ format: "png", width: 40, height: 30 }),
) {
  const res = await upload(app, bytes);
  expect(res.status).toBe(200);
  return (await res.json()) as { ref: string; width: number; height: number };
}

const fence = (info: string, body: string) => `\`\`\`${info}\n${body}\n\`\`\``;

describe("POST /v1/uploads", () => {
  it("takes a PNG, a JPEG and a WebP and answers the ref and the stored size", async () => {
    const { app } = testApp();
    const png = await upload(app, drawImage({ format: "png", width: 40, height: 30 }), "image/png");
    expect(await png.json()).toEqual({
      ref: expect.stringMatching(/^iris-image:[0-9a-f]{32}$/),
      width: 40,
      height: 30,
    });
    const jpeg = await upload(
      app,
      drawImage({ format: "jpg", width: 3200, height: 800 }),
      "image/jpeg",
    );
    expect(await jpeg.json()).toMatchObject({ width: 1600, height: 400 });
    const webp = await upload(app, WEBP, "image/webp");
    expect(await webp.json()).toMatchObject({ width: 1, height: 1 });
  });

  it("reads the type from the bytes: a mislabelled image is taken, a renamed text file is refused", async () => {
    const { app } = testApp();
    expect(
      (await upload(app, drawImage({ format: "jpg", width: 10, height: 10 }), "image/png")).status,
    ).toBe(200);
    expect(
      (
        await upload(
          app,
          drawImage({ format: "png", width: 10, height: 10 }),
          "application/octet-stream",
        )
      ).status,
    ).toBe(200);
    const text = await upload(app, "this is not a picture, whatever its name", "image/png");
    expect(text.status).toBe(400);
    expect(await text.json()).toEqual({
      error: "bad_request",
      message: "the body is not a PNG, JPEG or WebP image",
    });
    expect(
      (await upload(app, "<svg xmlns='http://www.w3.org/2000/svg'/>", "image/png")).status,
    ).toBe(400);
    expect((await upload(app, new Uint8Array(), "image/png")).status).toBe(400);
  });

  it("refuses a content type that is no image", async () => {
    const { app } = testApp();
    const res = await upload(
      app,
      drawImage({ format: "png", width: 10, height: 10 }),
      "image/svg+xml",
    );
    expect(res.status).toBe(400);
    expect(((await res.json()) as Json)["message"]).toContain(
      "image/png, image/jpeg or image/webp",
    );
    const bare = await call(app, {
      method: "POST",
      path: "/v1/uploads",
      body: drawImage({ format: "png", width: 10, height: 10 }),
    });
    expect(bare.status).toBe(400);
  });

  it("refuses an image that does not decode", async () => {
    const { app } = testApp();
    const broken = new Uint8Array([
      0xff, 0xd8, 0xff, 0xe0, 0, 16, 74, 70, 73, 70, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0,
    ]);
    const res = await upload(app, broken, "image/jpeg");
    expect([res.status, ((await res.json()) as Json)["error"]]).toEqual([400, "bad_request"]);
  });

  it("cuts a body over 10 MB", async () => {
    const { app } = testApp();
    const big = new Uint8Array(10 * 1024 * 1024 + 1);
    big.set(drawImage({ format: "png", width: 10, height: 10 }));
    const res = await upload(app, big);
    expect(res.status).toBe(413);
    expect(await res.json()).toMatchObject({ error: "too_large", maxBytes: 10 * 1024 * 1024 });
  });

  it("answers the same ref for the same bytes", async () => {
    const { app } = testApp();
    const bytes = drawImage({ format: "png", width: 40, height: 30 });
    expect(await uploaded(app, bytes)).toEqual(await uploaded(app, bytes));
    expect((await uploaded(app, drawImage({ format: "png", width: 41, height: 30 }))).ref).not.toBe(
      (await uploaded(app, bytes)).ref,
    );
  });

  it("needs a token, and is 503 where uploads are not configured", async () => {
    const { app } = testApp();
    const bytes = drawImage({ format: "png", width: 10, height: 10 });
    expect((await upload(app, bytes, "image/png", {})).status).toBe(401);
    const off = testApp({ images: false });
    expect((await upload(off.app, bytes)).status).toBe(503);
  });
});

describe("documents that show uploaded images", () => {
  const DATA = /data:image\/(?:png|jpeg);base64,[A-Za-z0-9+/=]+/;

  async function memoDoc(h: Harness, assets: ReturnType<typeof fakeAssetStore>, docs: string[]) {
    const { id } = seedMemo(h.store, "acted");
    const replyText = docs.join("\n\n");
    const replies = createReplyAssets({ store: h.store, assets, renderer: fakeDiagramRenderer() });
    await replies.sync({ memoId: id, replyText });
    h.store.completeStep({ id, step: "act", from: "acted", to: "acted", patch: { replyText } });
    await replies.idle();
    const detail = (await call(h.app, { path: `/v1/memos/${id}` }).then((r) => r.json())) as {
      replyArtifacts: { assetId: string }[];
    };
    const path = (n: number) => `/v1/memos/${id}/assets/${detail.replyArtifacts[n]?.assetId}`;
    return {
      id,
      path,
      get: (n: number, headers: Record<string, string> = PHONE) =>
        call(h.app, { path: path(n), headers }),
    };
  }

  it("serves a reply's markdown and html with the images inlined, revalidated by ETag", async () => {
    const assets = fakeAssetStore();
    const h = testApp({ assets });
    const { ref } = await uploaded(h.app);
    const { get, path } = await memoDoc(h, assets, [
      fence("iris-doc title=Report", `# Report\n\n![Chart](${ref})`),
      fence("iris-doc format=html", `<h1>Report</h1><img src="${ref}" alt="Chart">`),
      fence("iris-doc title=Plain", "# No images"),
    ]);

    const md = await get(0);
    const mdText = await md.text();
    expect(mdText).toMatch(new RegExp(`^# Report\\n\\n!\\[Chart\\]\\(${DATA.source}\\)$`));
    expect(md.headers.get("cache-control")).toBe("private, no-cache");
    const etag = md.headers.get("etag") ?? "";
    expect(etag).toMatch(/^"[0-9a-f]{32}"$/);

    const html = await (await get(1)).text();
    expect(html).toMatch(new RegExp(`<img src="${DATA.source}" alt="Chart">`));

    const again = await call(h.app, {
      path: path(0),
      headers: { ...PHONE, "if-none-match": etag },
    });
    expect([again.status, again.headers.get("etag"), await again.text()]).toEqual([304, etag, ""]);

    const plain = await get(2);
    expect(plain.headers.get("cache-control")).toContain("immutable");
    expect(plain.headers.get("etag")).toMatch(/^"[0-9a-f]{32}"$/);
    expect(await plain.text()).toBe("# No images");
  });

  it("shows the alt text and a new ETag once the image is gone", async () => {
    const assets = fakeAssetStore();
    const h = testApp({ assets });
    const { ref } = await uploaded(h.app);
    const { get } = await memoDoc(h, assets, [fence("iris-doc", `![Chart](${ref})`)]);
    const before = await get(0);
    h.imageStore.files.clear();
    const after = await get(0);
    expect(await after.text()).toBe("Chart");
    expect(after.headers.get("etag")).not.toBe(before.headers.get("etag"));
  });

  it("serves the references as they are where uploads are not configured", async () => {
    const assets = fakeAssetStore();
    const h = testApp({ assets, images: false });
    const ref = `iris-image:${"0".repeat(32)}`;
    const { get } = await memoDoc(h, assets, [fence("iris-doc", `![Chart](${ref})`)]);
    expect(await (await get(0)).text()).toBe(`![Chart](${ref})`);
  });

  it("inlines an ask's context and document attachment on reads, and answers a write with the references", async () => {
    const h = testApp();
    h.devices.registerDevice({ device: "macbook", name: "Mac", platform: "macos" });
    const { ref } = await uploaded(h.app);
    const created = await call(h.app, {
      method: "POST",
      path: "/v1/asks",
      json: {
        key: "k1",
        from: "builder",
        question: "Ship it?",
        options: [
          { id: "yes", label: "Yes" },
          { id: "no", label: "No" },
        ],
        context: `See ![Chart](${ref})`,
        attachment: { format: "html", title: "Report", content: `<img src="${ref}" alt="Chart">` },
      },
    });
    const ask = (await created.json()) as {
      id: string;
      context: string;
      attachment: { content: string };
    };
    expect(ask.context).toBe(`See ![Chart](${ref})`);
    expect(ask.attachment.content).toBe(`<img src="${ref}" alt="Chart">`);

    const detail = (await (await call(h.app, { path: `/v1/asks/${ask.id}` })).json()) as typeof ask;
    expect(detail.context).toMatch(new RegExp(`^See !\\[Chart\\]\\(${DATA.source}\\)$`));
    expect(detail.attachment.content).toMatch(
      new RegExp(`^<img src="${DATA.source}" alt="Chart">$`),
    );
    const list = (await (await call(h.app, { path: "/v1/asks" })).json()) as {
      items: (typeof ask)[];
    };
    expect(list.items[0]?.context).toMatch(DATA);

    const answered = (await (
      await call(h.app, {
        method: "POST",
        path: `/v1/asks/${ask.id}/answer`,
        headers: MAC,
        json: { option: "yes" },
      })
    ).json()) as typeof ask;
    expect(answered.context).toBe(`See ![Chart](${ref})`);
  });

  it("inlines a pin's document on GET, and leaves a show spec and a PUT answer alone", async () => {
    const h = testApp();
    const { ref } = await uploaded(h.app);
    const put = await call(h.app, {
      method: "PUT",
      path: "/v1/pins/report",
      json: {
        title: "Report",
        from: "builder",
        content: { format: "markdown", content: `![Chart](${ref})` },
      },
    });
    expect(((await put.json()) as { content: { content: string } }).content.content).toBe(
      `![Chart](${ref})`,
    );
    const got = (await (await call(h.app, { path: "/v1/pins/report" })).json()) as {
      content: { content: string };
    };
    expect(got.content.content).toMatch(new RegExp(`^!\\[Chart\\]\\(${DATA.source}\\)$`));

    await call(h.app, {
      method: "PUT",
      path: "/v1/pins/agents",
      json: {
        title: "Agents",
        from: "builder",
        content: { type: "stat", items: [{ label: "Running", value: 3 }] },
      },
    });
    const spec = (await (await call(h.app, { path: "/v1/pins/agents" })).json()) as {
      content: Json;
    };
    expect(spec.content).toEqual({ type: "stat", items: [{ label: "Running", value: 3 }] });
  });

  it("keeps an image while any ask, pin or reply document refers to it, and deletes it with the last one", async () => {
    const assets = fakeAssetStore();
    const h = testApp({ assets });
    const { ref } = await uploaded(h.app);
    const orphan = await uploaded(h.app, drawImage({ format: "png", width: 12, height: 12 }));
    const { id } = await memoDoc(h, assets, [fence("iris-doc", `![a](${ref})`)]);
    await call(h.app, {
      method: "PUT",
      path: "/v1/pins/report",
      json: {
        title: "Report",
        from: "builder",
        content: { format: "markdown", content: `![b](${ref})` },
      },
    });
    h.devices.registerDevice({ device: "macbook", name: "Mac", platform: "macos" });
    const ask = (await call(h.app, {
      method: "POST",
      path: "/v1/asks",
      json: {
        key: "k1",
        from: "builder",
        question: "Ship it?",
        options: [
          { id: "yes", label: "Yes" },
          { id: "no", label: "No" },
        ],
        context: `![c](${ref})`,
      },
    }).then((r) => r.json())) as { id: string };

    h.clock.advance(UNREFERENCED_GRACE_MS + 1000);
    expect(await h.images?.sweep()).toEqual({ removed: 1, kept: 1 });
    expect(h.imageStore.files.has(orphan.ref.slice("iris-image:".length))).toBe(false);

    await call(h.app, { method: "DELETE", path: "/v1/pins/report" });
    expect((await h.images?.sweep())?.removed).toBe(0);
    await assets.removeAll(id);
    expect((await h.images?.sweep())?.removed).toBe(0);
    // The ask goes 30 days after it closed.
    await call(h.app, { method: "DELETE", path: `/v1/asks/${ask.id}` });
    expect((await h.images?.sweep())?.removed).toBe(0);
    h.clock.advance(31 * 24 * 60 * 60 * 1000);
    expect(h.asks.sweep().purged).toBe(1);
    expect(await h.images?.sweep()).toEqual({ removed: 1, kept: 0 });
    expect(h.imageStore.files.size).toBe(0);
  });
});
