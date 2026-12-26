import { MarkdownView } from "./doc/Markdown";
import type { Artifact } from "./payload";

export function DocArtifact({ artifact }: { artifact: Extract<Artifact, { kind: "doc" }> }) {
  return (
    <article className="doc card">
      {artifact.title ? <h2 className="doc-title">{artifact.title}</h2> : null}
      <MarkdownView content={artifact.content} />
    </article>
  );
}
