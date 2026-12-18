import { useLayoutEffect, useRef } from "react";
import { messages, wordsFor } from "../messages";
import { splitStatus, type Cell, type TableSpec } from "../spec";
import { formatNumber, Time, ToneMark, toneClass, useFormat } from "./format";

/** A column narrower than this reads as a squeezed one: below it the rows become records. */
const MIN_COLUMN_PX = 96;

/**
 * Lays the table out as a table when its columns fit the width (no word broken, no column under MIN_COLUMN_PX), else as
 * stacked records. The choice is the `data-layout` attribute, set before paint and on every width change; React never
 * renders that attribute, so it never overwrites it. The island has no inner scroll, so overflow is not an option.
 */
function useFit(columns: number) {
  const wrap = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    const element = wrap.current;
    const table = element?.firstElementChild;
    if (!element || !table) return undefined;
    const fit = () => {
      element.dataset.layout = "table";
      const available = element.clientWidth;
      const fits =
        table.getBoundingClientRect().width <= available + 0.5 &&
        columns * MIN_COLUMN_PX <= available;
      element.dataset.layout = fits ? "table" : "records";
    };
    fit();
    const observer = new ResizeObserver(fit);
    observer.observe(element);
    return () => observer.disconnect();
  }, [columns]);
  return wrap;
}

function Value({
  cell,
  kind,
  numeric,
}: {
  cell: Cell;
  kind: string | undefined;
  numeric: boolean;
}) {
  const { locale } = useFormat();
  if (cell === null) return messages.emptyCell;
  if (kind === "status") {
    const status = splitStatus(cell);
    if (status) {
      return (
        <span className={`cell-status ${toneClass(status.tone)}`}>
          <ToneMark tone={status.tone} />
          {status.label}
        </span>
      );
    }
  }
  if (kind === "time" && typeof cell === "string") return <Time instant={cell} />;
  if (typeof cell === "boolean") return cell ? wordsFor(locale).yes : wordsFor(locale).no;
  // A number reads in the reader's language (1.840,5 in German, not 1840.5); "min2" leaves a four-digit figure such as a year alone.
  if (numeric && typeof cell === "number") {
    return formatNumber(cell, locale);
  }
  return String(cell);
}

export function TableView({ spec }: { spec: TableSpec }) {
  const kinds = spec.columnKinds;
  const wrap = useFit(spec.columns.length);
  const numeric = spec.columns.map((_, index) =>
    kinds
      ? kinds[index] === "number"
      : spec.rows.every((row) => row[index] === null || typeof row[index] === "number"),
  );
  return (
    <div className="table-wrap" ref={wrap}>
      <table className="table">
        <thead>
          <tr>
            {spec.columns.map((column, index) => (
              <th key={index} className={numeric[index] ? "num" : undefined}>
                {column}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {spec.rows.map((row, rowIndex) => (
            <tr key={rowIndex}>
              {row.map((cell, index) => (
                <td
                  key={index}
                  className={[numeric[index] ? "num" : "", cell === null ? "empty" : ""]
                    .filter(Boolean)
                    .join(" ")}
                >
                  <span className="cell-label">{spec.columns[index]}</span>
                  <span className="cell-value">
                    <Value cell={cell} kind={kinds?.[index]} numeric={numeric[index] === true} />
                  </span>
                </td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
