import type { ListSpec } from "../spec";

export function ListView({ spec }: { spec: ListSpec }) {
  const Tag = spec.ordered ? "ol" : "ul";
  return (
    <Tag className="list">
      {spec.items.map((item, index) => (
        <li key={index}>
          <div>
            {item.text}
            {item.value ? <span className="list-value"> {item.value}</span> : null}
          </div>
          {item.detail ? <div className="list-detail">{item.detail}</div> : null}
          {item.time ? <div className="list-detail">{item.time}</div> : null}
          {item.url ? <div className="list-detail">{item.url}</div> : null}
        </li>
      ))}
    </Tag>
  );
}
