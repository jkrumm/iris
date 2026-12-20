// The live voice door: a session at the agent-workflows audio door (`docs/audio-door.md` §Live sessions). The door owns the
// provider socket, the caps and the price; Iris keeps the sideband for the life of a call (`src/call/`).

/** One event of the provider's live protocol, as the door relays it verbatim: a `type` and its fields. */
export interface LiveEvent {
  type: string;
  [key: string]: unknown;
}

/** WebRTC carries the phone's audio straight to the provider; a websocket session has no media path (smoke runs and tests). */
export type LiveTransport = { type: "webrtc"; sdp: string } | { type: "websocket" };

export interface LiveSession {
  id: string;
  /** The SDP answer of a WebRTC session; null for a websocket one. */
  answer: string | null;
  /** The door's caps, in seconds: the session's length and the silence it tolerates. */
  maxSeconds: number;
  idleSeconds: number;
  /** The path the door attaches the sideband under; null when the door did not name one. */
  attachPath: string | null;
  /** `agw-run-id`: the run that records the session and its cost. */
  runId: string | null;
}

/** What the door answers when it closes a session. A field it cannot tell is null. */
export interface LiveClosed {
  /** The door's reason: `client`, `max_duration`, `idle`, `provider`, `client-gone`, `shutdown` or `error`. */
  reason: string;
  seconds: number | null;
  costUsd: number | null;
}

export interface Sideband {
  send(event: LiveEvent): void;
  close(): void;
}

export interface SidebandHandlers {
  onEvent(event: LiveEvent): void;
  /** The socket is gone (either side closed it, or it failed): the call has no sideband any more. */
  onClose(): void;
}

/** `busy`: the door already holds a session. `sideband`: it cannot open the provider's sideband. `unavailable`: unreachable or failing. `rejected`: it refused the request. */
export type LiveFailureKind = "busy" | "sideband" | "unavailable" | "rejected";

export class LiveDoorError extends Error {
  constructor(
    readonly kind: LiveFailureKind,
    message: string,
    options?: ErrorOptions,
  ) {
    super(message, options);
    this.name = "LiveDoorError";
  }
}

export interface LiveDoor {
  /** Creates a session; its instructions are fixed for its life. Throws `LiveDoorError`. */
  create(params: { transport: LiveTransport; instructions: string }): Promise<LiveSession>;
  /** Attaches the sideband: resolves once it is open. Throws `LiveDoorError`. */
  attach(session: LiveSession, handlers: SidebandHandlers): Promise<Sideband>;
  /** Asks the door to close the session and waits for its record; a session the door no longer knows is closed with reason `gone`. */
  close(id: string): Promise<LiveClosed>;
}
