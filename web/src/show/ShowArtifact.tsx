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

/** A block that stays readable in half a wide board. A chart, a table and three figures keep the whole width. */
function isShort(block: BlockSpec): boolean {
  switch (block.type) {
    case "stat":
      return block.items.length <= 2;
    case "list":
      return block.items.length <= 4;
    case "meters":
      return block.rows.length <= 3 && (block.rows[0]?.cells.length ?? 0) === 1;
    case "callout":
      return block.body.length <= 120;
    default:
      return false;
  }
}

/** The blocks that share a row: two short ones in sequence, so a block never stands beside a gap. */
function halves(blocks: BlockSpec[]): Set<number> {
  const paired = new Set<number>();
  for (let index = 0; index + 1 < blocks.length; index += 1) {
    const [left, right] = [blocks[index], blocks[index + 1]];
    if (!left || !right || !isShort(left) || !isShort(right)) continue;
    paired.add(index).add(index + 1);
    index += 1;
  }
  return paired;
}

function Body({ spec }: { spec: ShowSpec }) {
  if (spec.type !== "board") return <Block spec={spec} />;
  const half = halves(spec.blocks);
  return (
    <div className="board">
      {spec.blocks.map((block, index) => (
        <section
          className={`board-block block-${block.type}${half.has(index) ? " half" : ""}`}
          key={index}
        >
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
