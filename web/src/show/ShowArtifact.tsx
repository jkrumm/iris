import { Card } from "basalt-ui/ui/card";
import type { BlockSpec, ShowSpec } from "../spec";
import { CalloutView } from "./Callout";
import { ChartView } from "./Chart";
import { ListView } from "./List";
import { MetersView } from "./Meters";
import { StatView } from "./Stat";
import { TableView } from "./Table";

function Block({ spec }: { spec: BlockSpec }) {
  switch (spec.type) {
    case "table":
      return <TableView spec={spec} />;
    case "chart":
      return <ChartView spec={spec} />;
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

function Body({ spec }: { spec: ShowSpec }) {
  if (spec.type !== "board") return <Block spec={spec} />;
  return (
    <div className="board">
      {spec.blocks.map((block, index) => (
        <section className={`board-block block-${block.type}`} key={index}>
          {block.title ? <h3 className="board-block-title">{block.title}</h3> : null}
          <Block spec={block} />
        </section>
      ))}
    </div>
  );
}

export function ShowArtifact({ spec }: { spec: ShowSpec }) {
  const title = spec.title;
  return (
    <Card fill={false} className={`card show-${spec.type}`} render={<section />}>
      {title ? <h2 className="card-title">{title}</h2> : null}
      <Body spec={spec} />
    </Card>
  );
}
