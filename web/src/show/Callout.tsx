import { Callout } from "basalt-ui/page";
import { wordsFor } from "../messages";
import type { CalloutSpec } from "../spec";
import { PART_TONE, useFormat } from "./format";

export function CalloutView({ spec }: { spec: CalloutSpec }) {
  const { locale } = useFormat();
  return (
    <Callout
      tone={PART_TONE[spec.tone]}
      title={wordsFor(locale).tone[spec.tone]}
      className="callout"
    >
      <div className="callout-body">{spec.body}</div>
    </Callout>
  );
}
