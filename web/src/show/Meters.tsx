import { Meter } from "basalt-ui/ui/meter";
import { Table, TableBody, TableCell, TableHead, TableRow } from "basalt-ui/ui/table";
import type { CSSProperties } from "react";
import { wordsFor } from "../messages";
import type { MeterCell, MeterRow, MetersSpec } from "../spec";
import { formatDistance, formatInstant, PART_TONE, toneClass, ToneMark, useFormat } from "./format";

function Value({ cell, row }: { cell: MeterCell; row: MeterRow }) {
  if (!("value" in cell)) return <div className="meters-cell meters-cell-text">{cell.text}</div>;
  return (
    <div className="meters-cell">
      <Meter
        bare
        sentence={row.label}
        value={Math.min(1, Math.max(0, cell.value))}
        max={1}
        tone={row.tone ? PART_TONE[row.tone] : "accent"}
        format={() => cell.text}
      />
      <span className="meter-text">{cell.text}</span>
    </div>
  );
}

/**
 * The name column is as wide as its longest word, so a name never breaks inside one. A word past these lengths would push the meters
 * out of a phone's card, so such a label may break anywhere.
 */
const LONGEST_WHOLE_WORD = 12;

const breaksAnywhere = (text: string) =>
  text.split(/\s+/).some((word) => word.length > LONGEST_WHOLE_WORD);

function Label({ row }: { row: MeterRow }) {
  const { locale } = useFormat();
  return (
    <TableHead
      scope="row"
      className="meters-label"
      data-long={breaksAnywhere(row.label) || undefined}
    >
      <span className="meters-name">
        {row.tone && !row.note ? <ToneMark tone={row.tone} /> : null}
        {row.label}
      </span>
      {row.note ? (
        <span className="meters-note" data-long={breaksAnywhere(row.note) || undefined}>
          {row.tone ? <span className="sr-only">{wordsFor(locale).tone[row.tone]}: </span> : null}
          {row.note}
        </span>
      ) : null}
    </TableHead>
  );
}

function Distance({ instant }: { instant: string | undefined }) {
  const clock = useFormat();
  const text = instant === undefined ? null : formatDistance(instant, clock);
  return (
    <TableCell className="meters-time">
      {instant !== undefined && text !== null ? (
        <time dateTime={instant} title={formatInstant(instant, clock).title}>
          {text}
        </time>
      ) : null}
    </TableCell>
  );
}

/**
 * Rows of meters in one table, so the cells of every row line up. With `columns` a head line names them (the usage form); without,
 * each row is a progress row: its label with a quiet note under it, then the meter. A time is the last column, short ("6 Tg.").
 */
export function MetersView({ spec }: { spec: MetersSpec }) {
  const timed = spec.rows.some((row) => row.time !== undefined);
  return (
    <Table
      className="meters"
      style={{ "--cells": spec.rows[0]?.cells.length ?? 1 } as CSSProperties}
      data-cells={spec.rows[0]?.cells.length}
      data-form={spec.columns ? "columns" : "progress"}
      aria-label={spec.title}
    >
      {spec.columns ? (
        // A plain thead: the part's own header sticks, and nothing in this page may.
        <thead>
          <TableRow>
            <TableHead />
            {spec.columns.map((column, index) => (
              <TableHead
                key={index}
                className={
                  timed && index === (spec.columns?.length ?? 0) - 1 ? "meters-time" : undefined
                }
              >
                {column}
              </TableHead>
            ))}
          </TableRow>
        </thead>
      ) : null}
      <TableBody>
        {spec.rows.map((row, rowIndex) => (
          <TableRow className={toneClass(row.tone)} key={rowIndex}>
            <Label row={row} />
            {row.cells.map((cell, index) => (
              <TableCell key={index}>
                <Value cell={cell} row={row} />
              </TableCell>
            ))}
            {timed ? <Distance instant={row.time} /> : null}
          </TableRow>
        ))}
      </TableBody>
    </Table>
  );
}
