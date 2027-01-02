/**
 * A tap between the call smoke's server and the audio door: it forwards the door's routes, keeps every sideband event with its time and
 * plays the caller, since a websocket session's audio travels on the sideband the server holds. It answers nothing: what the voice model
 * is told comes from the server alone.
 */

/** 24 kHz, 16-bit mono PCM: what a websocket session and the door's `pcm` speech both use. */
const CHUNK_MS = 100;
const CHUNK_BYTES = 24_000 * 2 * (CHUNK_MS / 1000);
const SPEECH_TIMEOUT_MS = 60_000;
/** Output audio with no sample above this is silence. */
const AUDIBLE = 350;

export interface Tapped {
  at: number;
  /** `in` came from the provider, `out` went to it. */
  dir: "in" | "out";
  type: string;
  delta: string;
  content: string;
  /** The delegation the event names. */
  delegation: string | null;
  /** Where the event lies on the session's clock (`start_ms`, or a delegation's `offset_ms`). */
  clock: number | null;
}

export interface Span {
  from: number;
  to: number;
}

export interface CallTap {
  /** The door base the server is given, with `/v1`. */
  url: string;
  events: readonly Tapped[];
  /** The bodies of the session creates the server sent, as they went to the door. */
  creates: readonly Record<string, unknown>[];
  /** When the voice could be heard, as a player would play its audio: the provider sends it faster than it sounds. */
  voice: readonly Span[];
  /** Replaces the content of every later commentary the server sends, so a made-up result reaches the session. */
  replaceResult(content: string | undefined): void;
  /** The sentence as the caller's audio, synthesized by the door. */
  synthesize(text: string): Promise<Uint8Array>;
  /** Plays audio into the call and resolves with the time its last part was sent. The microphone sends silence otherwise. */
  say(audio: Uint8Array): Promise<number>;
  stop(): void;
}

interface Relay {
  path: string;
  upstream?: WebSocket;
  /** What the server sent before the door's socket opened. */
  backlog: string[];
}

export function createCallTap(opts: { door: string; token: string }): CallTap {
  const origin = new URL(opts.door).origin;
  const auth = { authorization: `Bearer ${opts.token}` };
  const events: Tapped[] = [];
  const creates: Record<string, unknown>[] = [];
  let speaking:
    | { audio: Uint8Array; offset: number; done: (at: number) => void; fail: (err: Error) => void }
    | undefined;
  let upstream: WebSocket | undefined;
  const voice: Span[] = [];
  let playedUntil = 0;
  let result: string | undefined;

  const play = (delta: string) => {
    const pcm = Buffer.from(delta, "base64");
    const from = Math.max(playedUntil, Date.now());
    playedUntil = from + pcm.length / ((24_000 * 2) / 1000);
    for (let i = 0; i + 1 < pcm.length; i += 2) {
      if (Math.abs(pcm.readInt16LE(i)) > AUDIBLE) {
        voice.push({ from, to: playedUntil });
        return;
      }
    }
  };

  const replaced = (data: string) => {
    if (result === undefined) return data;
    const event = JSON.parse(data) as { type?: unknown };
    return event.type === "session.commentary.append"
      ? JSON.stringify({ ...event, content: result })
      : data;
  };

  const record = (dir: Tapped["dir"], data: string) => {
    const event = JSON.parse(data) as {
      type?: unknown;
      delta?: unknown;
      content?: unknown;
      error?: unknown;
      delegation?: { id?: unknown };
      delegation_id?: unknown;
      start_ms?: unknown;
      offset_ms?: unknown;
    };
    const delegation = event.delegation?.id ?? event.delegation_id;
    const clock = event.start_ms ?? event.offset_ms;
    const type = String(event.type);
    // The audio itself is not kept, only when it was audible.
    if (type === "session.output_audio.delta") {
      if (typeof event.delta === "string") play(event.delta);
      return;
    }
    events.push({
      at: Date.now(),
      dir,
      type,
      delta: typeof event.delta === "string" ? event.delta : "",
      content:
        typeof event.content === "string"
          ? event.content
          : event.error === undefined
            ? ""
            : JSON.stringify(event.error),
      delegation: typeof delegation === "string" ? delegation : null,
      clock: typeof clock === "number" ? clock : null,
    });
  };

  const server = Bun.serve<Relay, never>({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(req, self) {
      const { pathname } = new URL(req.url);
      if (req.headers.get("upgrade") === "websocket") {
        const ok = self.upgrade(req, { data: { path: pathname, backlog: [] } });
        return ok ? undefined : new Response("upgrade failed", { status: 400 });
      }
      const body = await req.arrayBuffer();
      if (pathname.endsWith("/live/sessions")) {
        creates.push(JSON.parse(new TextDecoder().decode(body)) as Record<string, unknown>);
      }
      const res = await fetch(`${origin}${pathname}`, {
        method: req.method,
        headers: { ...auth, "content-type": req.headers.get("content-type") ?? "application/json" },
        body,
      });
      const headers = new Headers();
      for (const name of ["content-type", "agw-run-id"]) {
        const value = res.headers.get(name);
        if (value) headers.set(name, value);
      }
      return new Response(await res.arrayBuffer(), { status: res.status, headers });
    },
    websocket: {
      open(ws) {
        const socket = new WebSocket(`${origin.replace(/^http/, "ws")}${ws.data.path}`, {
          headers: auth,
        });
        ws.data.upstream = socket;
        socket.addEventListener("open", () => {
          for (const data of ws.data.backlog.splice(0)) socket.send(data);
          upstream = socket;
        });
        socket.addEventListener("message", (message: MessageEvent) => {
          const data = String(message.data);
          record("in", data);
          ws.send(data);
        });
        socket.addEventListener("close", () => ws.close());
      },
      message(ws, message) {
        const data = replaced(String(message));
        record("out", data);
        if (ws.data.upstream?.readyState === WebSocket.OPEN) ws.data.upstream.send(data);
        else ws.data.backlog.push(data);
      },
      close(ws) {
        upstream = undefined;
        // The microphone is gone with the session: a sentence still being said would never finish.
        speaking?.fail(new Error("the session ended while the caller was speaking"));
        speaking = undefined;
        ws.data.upstream?.close();
      },
    },
  });

  const silence = new Uint8Array(CHUNK_BYTES);
  const microphone = setInterval(() => {
    if (upstream?.readyState !== WebSocket.OPEN) return;
    let chunk: Uint8Array = silence;
    let finished: ((at: number) => void) | undefined;
    if (speaking) {
      chunk = speaking.audio.subarray(speaking.offset, speaking.offset + CHUNK_BYTES);
      speaking.offset += CHUNK_BYTES;
      if (speaking.offset >= speaking.audio.length) {
        finished = speaking.done;
        speaking = undefined;
      }
    }
    const audio = Buffer.from(chunk).toString("base64");
    upstream.send(JSON.stringify({ type: "session.input_audio.append", audio }));
    finished?.(Date.now());
  }, CHUNK_MS);

  return {
    url: `http://127.0.0.1:${server.port}/v1`,
    events,
    creates,
    voice,
    replaceResult(content) {
      result = content;
    },
    async synthesize(text) {
      const res = await fetch(`${origin}/v1/audio/speech`, {
        method: "POST",
        headers: { ...auth, "content-type": "application/json" },
        body: JSON.stringify({ input: text, response_format: "pcm" }),
        signal: AbortSignal.timeout(SPEECH_TIMEOUT_MS),
      });
      if (!res.ok) throw new Error(`speech synthesis answered ${res.status}`);
      return new Uint8Array(await res.arrayBuffer());
    },
    say(audio) {
      return new Promise((done, fail) => {
        if (upstream?.readyState !== WebSocket.OPEN) {
          fail(new Error("there is no session to speak into"));
          return;
        }
        speaking = { audio, offset: 0, done, fail };
      });
    },
    stop() {
      clearInterval(microphone);
      void server.stop(true);
    },
  };
}
