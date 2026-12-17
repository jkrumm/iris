import type { Scheme } from "../payload";
import type { BlockSpec, ShowSpec } from "../spec";
import { CalloutView } from "./Callout";
import { ChartView } from "./Chart";
import { ListView } from "./List";
import { MetersView } from "./Meters";
import { StatView } from "./Stat";
import { TableView } from "./Table";

function Block({ spec, scheme }: { spec: BlockSpec; scheme: Scheme }) {
  switch (spec.type) {
    case "table":
      return <TableView spec={spec} />;
    case "chart":
      return <ChartView spec={spec} scheme={scheme} />;
    case "stat":
      return <StatView spec={spec} />;
    case "list":
      return <ListView spec={spec} />;
    case "callout":
      return <CalloutView spec={spec} />;
    case "meters":
      return <MetersView spec={spec} />;
    default:
      return null;
  }
}

function Body({ spec, scheme }: { spec: ShowSpec; scheme: Scheme }) {
  if (spec.type !== "board") return <Block spec={spec} scheme={scheme} />;
  return (
    <div className="board">
      {spec.blocks.map((block, index) => (
        <section className={`board-block block-${block.type}`} key={index}>
          {block.title ? <h3 className="board-block-title">{block.title}</h3> : null}
          <Block spec={block} scheme={scheme} />
        </section>
      ))}
    </div>
  );
}

export function ShowArtifact({ spec, scheme }: { spec: ShowSpec; scheme: Scheme }) {
  const title = spec.title;
  return (
    <section
      className={`card show-${spec.type}${spec.type === "callout" ? ` tone-${spec.tone}` : ""}`}
    >
      {title ? <h2 className="card-title">{title}</h2> : null}
      <Body spec={spec} scheme={scheme} />
    </section>
  );
}
