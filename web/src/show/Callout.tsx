import { wordsFor } from "../messages";
import type { CalloutSpec } from "../spec";
import { useFormat } from "./format";

export function CalloutView({ spec }: { spec: CalloutSpec }) {
  const { locale } = useFormat();
  return (
    <div className={`callout tone-${spec.tone}`}>
      <div className="callout-tone">{wordsFor(locale).tone[spec.tone]}</div>
      <div className="callout-body">{spec.body}</div>
    </div>
  );
}
