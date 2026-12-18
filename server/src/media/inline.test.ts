import { describe, expect, it } from "bun:test";
import {
  imageIds,
  inlineImages,
  MAX_INLINE_BYTES,
  MAX_INLINE_IMAGES,
  type LoadImage,
} from "./inline.js";

const A = "a".repeat(32);
const B = "b".repeat(32);
const GONE = "c".repeat(32);
const load: LoadImage = async (id) =>
  id === GONE ? null : `data:image/png;base64,${id.slice(0, 4)}`;

describe("inlineImages", () => {
  it("replaces a markdown image, keeps its alt and leaves other images and links alone", async () => {
    const text = `![Chart](iris-image:${A}) and ![cdn](https://example.com/x.png) and [link](iris-image:${A})`;
    const out = await inlineImages({ text, format: "markdown", load });
    expect(out).toEqual({
      text:
        "![Chart](data:image/png;base64,aaaa) and ![cdn](https://example.com/x.png) and [link](iris-image:" +
        A +
        ")",
      refs: 1,
    });
  });

  it("keeps the title of a markdown image, so a picture's caption survives inlining", async () => {
    const out = await inlineImages({
      text: `![x]( iris-image:${B} "A title" )`,
      format: "markdown",
      load,
    });
    expect(out.text).toBe('![x](data:image/png;base64,bbbb "A title")');
  });

  it("keeps a markdown title with a quote inside it, in either quote style", async () => {
    const text = `![Barista](iris-image:${A} 'Links "Tampen" rechts') and ![Kaffee](iris-image:${B} "Say 'hi'")`;
    const out = await inlineImages({ text, format: "markdown", load });
    expect(out.text).toBe(
      "![Barista](data:image/png;base64,aaaa 'Links \"Tampen\" rechts') and ![Kaffee](data:image/png;base64,bbbb \"Say 'hi'\")",
    );
  });

  it("inlines an untitled markdown image without adding a title", async () => {
    const out = await inlineImages({
      text: `![Chart](iris-image:${A})`,
      format: "markdown",
      load,
    });
    expect(out.text).toBe("![Chart](data:image/png;base64,aaaa)");
  });

  it("replaces the src of an img tag and keeps its other attributes, in either quote", async () => {
    const text = `<p><img class="wide" src="iris-image:${A}" alt="Chart"> <IMG alt='b' SRC='iris-image:${B}'></p>`;
    const out = await inlineImages({ text, format: "html", load });
    expect(out.text).toBe(
      '<p><img class="wide" src="data:image/png;base64,aaaa" alt="Chart"> <IMG alt=\'b\' src="data:image/png;base64,bbbb"></p>',
    );
    expect(out.refs).toBe(2);
  });

  it("shows the alt text of an image that is missing, in markdown and in html", async () => {
    expect(
      await inlineImages({
        text: `See ![the graph](iris-image:${GONE}).`,
        format: "markdown",
        load,
      }),
    ).toEqual({
      text: "See the graph.",
      refs: 1,
    });
    expect(
      await inlineImages({
        text: `<img src="iris-image:${GONE}" alt="a <b> & c">`,
        format: "html",
        load,
      }),
    ).toEqual({ text: "a &lt;b&gt; & c", refs: 1 });
    expect(
      (await inlineImages({ text: `<img src="iris-image:${GONE}">`, format: "html", load })).text,
    ).toBe("");
  });

  it("does not read markdown syntax in html or the reverse, and returns a text without references as it is", async () => {
    const md = `![x](iris-image:${A})`;
    expect((await inlineImages({ text: md, format: "html", load })).refs).toBe(0);
    const plain = "no images here";
    expect(await inlineImages({ text: plain, format: "markdown", load })).toEqual({
      text: plain,
      refs: 0,
    });
  });

  it("loads an image once however often it is used", async () => {
    const seen: string[] = [];
    const counting: LoadImage = async (id) => {
      seen.push(id);
      return "data:image/png;base64,xx";
    };
    await inlineImages({
      text: `![](iris-image:${A}) ![](iris-image:${A})`,
      format: "markdown",
      load: counting,
    });
    expect(seen).toEqual([A]);
  });

  it("shows at most eight images; the rest show their alt text", async () => {
    const text = Array.from(
      { length: MAX_INLINE_IMAGES + 2 },
      (_, i) => `![n${i}](iris-image:${A})`,
    ).join(" ");
    const out = await inlineImages({ text, format: "markdown", load });
    expect(out.text.match(/data:image/g)).toHaveLength(MAX_INLINE_IMAGES);
    expect(out.text.endsWith(" n8 n9")).toBe(true);
    expect(out.refs).toBe(MAX_INLINE_IMAGES + 2);
  });

  it("stops at 4 MB of data URLs: an image that would pass it shows its alt text, a smaller one after it still fits", async () => {
    const big = "data:image/png;base64," + "A".repeat(MAX_INLINE_BYTES / 2 - 100);
    const loader: LoadImage = async (id) =>
      id === A ? big : id === B ? "data:image/png;base64,tiny" : null;
    const text = `![one](iris-image:${A}) ![two](iris-image:${A}) ![three](iris-image:${A}) ![four](iris-image:${B})`;
    const out = await inlineImages({ text, format: "markdown", load: loader });
    expect(out.text).toContain("![one](data:image/png;base64,AAA");
    expect(out.text).toContain("![two](data:image/png;base64,AAA");
    expect(out.text).toContain(" three ");
    expect(out.text.endsWith("![four](data:image/png;base64,tiny)")).toBe(true);
  });
});

describe("imageIds", () => {
  it("lists every id in either syntax", () => {
    expect(imageIds(`![x](iris-image:${A}) <img src="iris-image:${B}"> iris-image:short`)).toEqual([
      A,
      B,
    ]);
  });
});
