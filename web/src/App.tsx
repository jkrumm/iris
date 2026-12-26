import { Component, type ReactNode } from "react";
import { DocArtifact } from "./DocArtifact";
import { messages } from "./messages";
import type { Payload } from "./payload";
import { FormatContext } from "./show/format";
import { ShowArtifact } from "./show/ShowArtifact";
import { parseSpec } from "./spec";

function Notice() {
  return (
    <p className="notice" role="status">
      {messages.unavailable}
    </p>
  );
}

class Boundary extends Component<{ children: ReactNode }, { failed: boolean }> {
  state = { failed: false };
  static getDerivedStateFromError() {
    return { failed: true };
  }
  render() {
    return this.state.failed ? <Notice /> : this.props.children;
  }
}

function Content({ payload }: { payload: Payload }) {
  const { artifact } = payload;
  if (artifact.kind === "doc") return <DocArtifact artifact={artifact} />;
  const spec = parseSpec(artifact.spec);
  return spec ? <ShowArtifact spec={spec} /> : <Notice />;
}

/** `payload` is `null` when the host sent no valid one: the notice. */
export function App({ payload, generation }: { payload: Payload | null; generation: number }) {
  // A new payload remounts the tree through the key: the boundary resets and the charts read the new theme.
  return (
    <Boundary key={generation}>
      {payload ? (
        <FormatContext value={{ locale: payload.locale, now: payload.now }}>
          <Content payload={payload} />
        </FormatContext>
      ) : (
        <Notice />
      )}
    </Boundary>
  );
}
