import { RowList } from "basalt-ui/cards";
import type { ListSpec } from "../spec";
import { formatInstant, Time, ToneMark, toneClass, useFormat } from "./format";

type Item = ListSpec["items"][number];

function Row({
  item,
  index,
  marked,
  ordered,
  linked,
}: {
  item: Item;
  index: number;
  marked: boolean;
  ordered: boolean;
  linked: boolean;
}) {
  const body = (
    <>
      {ordered ? (
        <span className="list-index" aria-hidden="true">
          {index + 1}.
        </span>
      ) : null}
      {marked ? (
        <span className="list-mark">{item.tone ? <ToneMark tone={item.tone} /> : null}</span>
      ) : null}
      <span className="list-main">
        <span className="list-text">{item.text}</span>
        {item.detail || item.time ? (
          <span className="list-detail">
            {item.detail}
            {item.detail && item.time ? " · " : null}
            {item.time ? <Time instant={item.time} /> : null}
          </span>
        ) : null}
      </span>
      {item.value ? <span className="list-value">{item.value}</span> : null}
      {linked ? (
        <span className="list-chevron" aria-hidden="true">
          {item.url ? "›" : null}
        </span>
      ) : null}
    </>
  );
  return item.url ? (
    <a className="list-row" href={item.url}>
      {body}
    </a>
  ) : (
    <div className="list-row">{body}</div>
  );
}

/** RowList never wraps the figure at a row's end: a longer one squeezes the name at 320 px. */
const VALUE_FITS = 16;

/**
 * RowList has no number, no dot without a word beside it, no link with a chevron and no wrapping figure: a list that needs one of
 * these keeps our markup.
 */
const isPlain = (spec: ListSpec) =>
  !spec.ordered &&
  spec.items.every((item) => !item.tone && !item.url && (item.value?.length ?? 0) <= VALUE_FITS);

/** basalt-ui's rows: name, second line and figure, each whole. */
function PlainList({ spec }: { spec: ListSpec }) {
  const clock = useFormat();
  return (
    <RowList
      title={spec.title ?? ""}
      bodyRows="fit"
      separator="hairline"
      items={spec.items.map((item, index) => {
        const time = item.time ? formatInstant(item.time, clock).text : undefined;
        const detail = [item.detail, time].filter(Boolean).join(" · ");
        return {
          key: String(index),
          label: item.text,
          ...(detail ? { detail } : {}),
          ...(item.value ? { value: item.value } : {}),
        };
      })}
    />
  );
}

export function ListView({ spec }: { spec: ListSpec }) {
  return isPlain(spec) ? <PlainList spec={spec} /> : <MarkedList spec={spec} />;
}

/** The list with a number, a tone dot or a link. */
function MarkedList({ spec }: { spec: ListSpec }) {
  const Tag = spec.ordered ? "ol" : "ul";
  const ordered = spec.ordered === true;
  const marked = spec.items.some((item) => item.tone);
  // A chevron column exists as soon as one row links, so the values of all rows end at the same edge.
  const linked = spec.items.some((item) => item.url);
  return (
    <Tag className="list" role="list">
      {spec.items.map((item, index) => (
        <li className={`list-item ${toneClass(item.tone)}`} key={index}>
          <Row item={item} index={index} marked={marked} ordered={ordered} linked={linked} />
        </li>
      ))}
    </Tag>
  );
}
