/** Images a document may carry once served, and the bytes of their data: URLs together. */
export const MAX_INLINE_IMAGES = 8;
export const MAX_INLINE_BYTES = 4 * 1024 * 1024;

export type DocFormat = "markdown" | "html";

const REF = "iris-image:";
const ID = "[0-9a-f]{32}";
/** `![alt](iris-image:<id>)`, with an optional title that is kept as written. */
const MARKDOWN = new RegExp(
  `!\\[([^\\]\\n]*)\\]\\(\\s*${REF}(${ID})((?:\\s+(?:"[^"\\n]*"|'[^'\\n]*'))?)\\s*\\)`,
  "g",
);
/** An img tag; a quoted attribute value may hold a `>`. */
const IMG_TAG = /<img\b(?:"[^"]*"|'[^']*'|[^>"'])*>/gi;
const SRC = new RegExp(`\\bsrc\\s*=\\s*(["'])${REF}(${ID})\\1`, "i");
const ALT = /\balt\s*=\s*(?:"([^"]*)"|'([^']*)')/i;

/** Every image id a document text refers to, in both syntaxes. */
export function imageIds(text: string): string[] {
  return [...text.matchAll(new RegExp(`${REF}(${ID})`, "g"))].map((m) => m[1] as string);
}

/** The `data:` URL of an image, or null when it is missing. */
export type LoadImage = (id: string) => Promise<string | null>;

interface Found {
  start: number;
  end: number;
  id: string;
  alt: string;
  /** The text that replaces the match when the image is shown. */
  show: (url: string) => string;
}

const escapeText = (alt: string) => alt.replaceAll("<", "&lt;").replaceAll(">", "&gt;");

function find(text: string, format: DocFormat): Found[] {
  if (format === "markdown") {
    return [...text.matchAll(MARKDOWN)].map((m) => ({
      start: m.index,
      end: m.index + m[0].length,
      id: m[2] as string,
      alt: m[1] as string,
      show: (url) => `![${m[1]}](${url}${m[3]})`,
    }));
  }
  const found: Found[] = [];
  for (const tag of text.matchAll(IMG_TAG)) {
    const src = SRC.exec(tag[0]);
    if (!src) continue;
    const alt = ALT.exec(tag[0]);
    found.push({
      start: tag.index,
      end: tag.index + tag[0].length,
      id: src[2] as string,
      alt: escapeText(alt?.[1] ?? alt?.[2] ?? ""),
      show: (url) => tag[0].replace(SRC, () => `src="${url}"`),
    });
  }
  return found;
}

/**
 * Replaces `iris-image:<id>` references with `data:` URLs: Markdown `![alt](iris-image:<id>)` in a markdown text, `<img src="iris-image:<id>">` in
 * html. An image that is missing, or would take the document past `MAX_INLINE_IMAGES` or `MAX_INLINE_BYTES`, shows its alt text instead.
 * `refs` counts the references found, whatever became of them: a text with none is returned as it was.
 */
export async function inlineImages(params: {
  text: string;
  format: DocFormat;
  load: LoadImage;
}): Promise<{ text: string; refs: number }> {
  const { text, format, load } = params;
  if (!text.includes(REF)) return { text, refs: 0 };
  const found = find(text, format);
  const urls = new Map<string, string | null>();
  let shown = 0;
  let bytes = 0;
  let out = "";
  let at = 0;
  for (const item of found) {
    out += text.slice(at, item.start);
    at = item.end;
    if (!urls.has(item.id)) urls.set(item.id, await load(item.id));
    const url = urls.get(item.id) ?? null;
    if (url === null || shown >= MAX_INLINE_IMAGES || bytes + url.length > MAX_INLINE_BYTES) {
      out += item.alt;
      continue;
    }
    shown++;
    bytes += url.length;
    out += item.show(url);
  }
  return { text: out + text.slice(at), refs: found.length };
}
