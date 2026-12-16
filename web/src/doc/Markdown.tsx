import ReactMarkdown, {
  defaultUrlTransform,
  type Components,
  type UrlTransform,
} from "react-markdown";
import rehypeHighlight from "rehype-highlight";
import rehypeKatex from "rehype-katex";
import remarkGfm from "remark-gfm";
import remarkMath from "remark-math";
import { languages } from "./languages";

const isDataImage = (url: string) => /^data:image\//i.test(url);

/** The default transform drops `data:` URLs; images may use them (nothing else loads: CSP, no network). */
const urlTransform: UrlTransform = (url, key, node) =>
  key === "src" && node.tagName === "img" && isDataImage(url) ? url : defaultUrlTransform(url);

const components: Components = {
  img({ src, alt }) {
    if (typeof src === "string" && isDataImage(src)) return <img src={src} alt={alt ?? ""} />;
    return alt ? <span className="img-alt">{alt}</span> : null;
  },
  /** A picture alone in its paragraph and with a title (`![alt](src "Caption")`) is a figure with a caption. */
  p({ node, children }) {
    const content = node?.children.filter((child) => child.type !== "text" || child.value.trim());
    const only = content?.length === 1 ? content[0] : undefined;
    if (only?.type === "element" && only.tagName === "img") {
      const { src, alt, title } = only.properties;
      if (typeof src === "string" && isDataImage(src) && typeof title === "string" && title) {
        return (
          <figure>
            <img src={src} alt={typeof alt === "string" ? alt : ""} />
            <figcaption>{title}</figcaption>
          </figure>
        );
      }
    }
    return <p>{children}</p>;
  },
};

/** The part of a hast node the cell labels read. */
interface HastNode {
  type: string;
  tagName?: string;
  value?: string;
  properties?: Record<string, unknown>;
  children?: HastNode[];
}

const textOf = (node: HastNode): string =>
  node.type === "text" ? (node.value ?? "") : (node.children ?? []).map(textOf).join("");

const elements = (node: HastNode, tagName: string): HastNode[] =>
  (node.children ?? []).filter((child) => child.tagName === tagName);

/** Every body cell carries its column's header as `data-label`: the phone layout shows it beside the value. */
function labelCells(node: HastNode): void {
  if (node.tagName === "table") {
    const head = elements(node, "thead")[0];
    const headRow = head ? elements(head, "tr")[0] : undefined;
    const labels = headRow ? elements(headRow, "th").map((cell) => textOf(cell).trim()) : [];
    for (const body of elements(node, "tbody")) {
      for (const row of elements(body, "tr")) {
        elements(row, "td").forEach((cell, index) => {
          const label = labels[index];
          if (label) cell.properties = { ...cell.properties, dataLabel: label };
        });
      }
    }
  }
  for (const child of node.children ?? []) labelCells(child);
}

const rehypeCellLabels = () => labelCells;

const remarkPlugins = [remarkGfm, remarkMath];
const rehypePlugins: NonNullable<Parameters<typeof ReactMarkdown>[0]["rehypePlugins"]> = [
  rehypeCellLabels,
  rehypeKatex,
  [rehypeHighlight, { languages, detect: false }],
];

/** Raw HTML in the source is never passed through (react-markdown default, no rehype-raw). */
export function MarkdownView({ content }: { content: string }) {
  return (
    <div className="markdown">
      <ReactMarkdown
        remarkPlugins={remarkPlugins}
        rehypePlugins={rehypePlugins}
        components={components}
        urlTransform={urlTransform}
      >
        {content}
      </ReactMarkdown>
    </div>
  );
}
