import type { CSSProperties } from "react";
import { wordsFor } from "../messages";
import type { MeterCell, MeterRow, MetersSpec } from "../spec";
import { ToneMark, formatDistance, formatInstant, toneClass, useFormat } from "./format";

function Cell({ cell, label }: { cell: MeterCell; label: string }) {
  if (!("value" in cell)) return <div className="meters-cell meters-cell-text">{cell.text}</div>;
  const fraction = Math.min(1, Math.max(0, cell.value));
  return (
    <div className="meters-cell">
      <div
        className="meter-track"
        role="meter"
        aria-label={label}
        aria-valuemin={0}
        aria-valuemax={1}
        aria-valuenow={fraction}
        aria-valuetext={cell.text}
      >
        <div className="meter-fill" style={{ width: `${fraction * 100}%` }} />
      </div>
      <span className="meter-text">{cell.text}</span>
    </div>
  );
}

function Label({ row }: { row: MeterRow }) {
  const { locale } = useFormat();
  return (
    <div className="meters-label" role="rowheader">
      <span className="meters-name">
        {row.tone && !row.note ? <ToneMark tone={row.tone} /> : null}
        {row.label}
      </span>
      {row.note ? (
        <span className="meters-note">
          {row.tone ? <span className="sr-only">{wordsFor(locale).tone[row.tone]}: </span> : null}
          {row.note}
        </span>
      ) : null}
    </div>
  );
}

function Distance({ instant }: { instant: string | undefined }) {
  const clock = useFormat();
  const text = instant === undefined ? null : formatDistance(instant, clock);
  return (
    <div className="meters-cell meters-time" role="cell">
      {instant !== undefined && text !== null ? (
        <time dateTime={instant} title={formatInstant(instant, clock).title}>
          {text}
        </time>
      ) : null}
    </div>
  );
}

/**
 * Rows of meters on one grid, so the cells of every row line up. With `columns` a head line names them (the usage form); without,
 * each row is a progress row: its label with a quiet note under it, then the meter. A time is the last column, short ("6 Tg.").
 */
export function MetersView({ spec }: { spec: MetersSpec }) {
  const cells = spec.rows[0]?.cells.length ?? 1;
  const timed = spec.rows.some((row) => row.time !== undefined);
  const style = { "--cells": cells } as CSSProperties;
  return (
    <div
      className="meters"
      data-form={spec.columns ? "columns" : "progress"}
      data-timed={timed ? "" : undefined}
      style={style}
      role="table"
      aria-label={spec.title}
    >
      {spec.columns ? (
        <div className="meters-row meters-head" role="row">
          <div />
          {spec.columns.map((column, index) => (
            <div
              key={index}
              role="columnheader"
              className={
                timed && index === (spec.columns?.length ?? 0) - 1 ? "meters-time" : undefined
              }
            >
              {column}
            </div>
          ))}
        </div>
      ) : null}
      {spec.rows.map((row, rowIndex) => (
        <div className={`meters-row ${toneClass(row.tone)}`} role="row" key={rowIndex}>
          <Label row={row} />
          {row.cells.map((cell, index) => (
            <Cell cell={cell} label={row.label} key={index} />
          ))}
          {timed ? <Distance instant={row.time} /> : null}
        </div>
      ))}
    </div>
  );
}
