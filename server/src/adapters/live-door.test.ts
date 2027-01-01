import { describe, expect, it } from "bun:test";
import {
  LiveDoorError,
  type LiveEvent,
  type LiveFailureKind,
  type LiveSession,
} from "../ports/live.js";
import { createAudioDoorClient } from "./audio-door-client.js";
import { createAudioDoorLive } from "./live-door.js";

const CREATED = {
  id: "live_1",
  transport: { type: "webrtc", sdp: "answer" },
  limits: { max_seconds: 1800, idle_seconds: 180 },
  attach_url: "/v1/live/sessions/live_1/attach",
  run_id: "run_1",
};

/** A WebSocket the test drives: it opens on the next tick unless told not to. */
class FakeSocket extends EventTarget {
  static last: FakeSocket | undefined;
  sent: string[] = [];
  closed = false;
  constructor(
    readonly url: string,
    readonly headers: Record<string, string>,
    open = true,
  ) {
    super();
    FakeSocket.last = this;
    if (open) setTimeout(() => this.dispatchEvent(new Event("open")), 0);
  }
  send(data: string) {
    this.sent.push(data);
  }
  close() {
    this.closed = true;
    this.dispatchEvent(new Event("close"));
  }
  say(event: unknown) {
    this.dispatchEvent(new MessageEvent("message", { data: JSON.stringify(event) }));
  }
}

function setup(
  options: {
    respond?: (url: string, init: RequestInit) => Response;
    open?: boolean;
    loopback?: boolean;
  } = {},
) {
  const requests: { url: string; init: RequestInit }[] = [];
  const client = createAudioDoorClient({
    baseUrl: "http://127.0.0.1:7792/v1/",
    token: "door-token",
    fetch: (async (url: string, init: RequestInit) => {
      requests.push({ url, init });
      return (
        options.respond?.(url, init) ??
        Response.json(CREATED, { status: 201, headers: { "agw-run-id": "run_h" } })
      );
    }) as unknown as typeof fetch,
    connect: (url, headers) =>
      new FakeSocket(url, headers, options.open ?? true) as unknown as WebSocket,
  });
  return {
    requests,
    door: createAudioDoorLive({ client, voice: "flitz", loopback: options.loopback ?? false }),
  };
}

const session: LiveSession = {
  id: "live_1",
  answer: null,
  maxSeconds: 1800,
  idleSeconds: 180,
  attachPath: "/v1/live/sessions/live_1/attach",
  runId: null,
};

describe("create", () => {
  it("posts the transport, the instructions and client delegation with the bearer, and reads the answer", async () => {
    const { requests, door } = setup();
    const created = await door.create({
      transport: { type: "webrtc", sdp: "offer" },
      instructions: "Sei kurz.",
    });

    expect(created).toEqual({
      id: "live_1",
      answer: "answer",
      maxSeconds: 1800,
      idleSeconds: 180,
      attachPath: "/v1/live/sessions/live_1/attach",
      runId: "run_h",
    });
    expect(requests[0]?.url).toBe("http://127.0.0.1:7792/v1/live/sessions");
    const headers = requests[0]?.init.headers as Record<string, string>;
    expect(headers["authorization"]).toBe("Bearer door-token");
    expect(headers["x-agw-live-loopback"]).toBeUndefined();
    expect(JSON.parse(String(requests[0]?.init.body))).toEqual({
      transport: { type: "webrtc", sdp: "offer" },
      instructions: "Sei kurz.",
      delegation: { type: "client", acknowledgement_delay_ms: 800 },
      voice: "flitz",
      speech_eagerness: "low",
    });
  });

  it("asks the door for its recorded replay in loopback mode", async () => {
    const { requests, door } = setup({ loopback: true });
    await door.create({ transport: { type: "websocket" }, instructions: "x" });

    const headers = (requests[0]?.init.headers ?? {}) as Record<string, string>;
    expect(headers["x-agw-live-loopback"]).toBe("1");
  });

  it.each([
    [409, "live_session_active", "busy"],
    [502, "live_sideband_unavailable", "sideband"],
    [400, "invalid_request", "rejected"],
    [502, "upstream_error", "unavailable"],
    [503, "shutting_down", "unavailable"],
  ] as [number, string, LiveFailureKind][])(
    "maps the door's %d %s to %s, naming the status and code only",
    async (status, code, kind) => {
      const { door } = setup({
        respond: () =>
          Response.json({ error: { code, message: "secret text of the caller" } }, { status }),
      });
      const err = await door
        .create({ transport: { type: "websocket" }, instructions: "x" })
        .catch((e: unknown) => e);

      expect(err).toBeInstanceOf(LiveDoorError);
      expect((err as LiveDoorError).kind).toBe(kind);
      expect((err as LiveDoorError).message).toBe(`live session create failed: ${status} ${code}`);
    },
  );

  it("is unavailable when the door cannot be reached or answers nonsense", async () => {
    const down = createAudioDoorLive({
      voice: "flitz",
      client: createAudioDoorClient({
        baseUrl: "http://127.0.0.1:1/v1",
        token: "t",
        fetch: (async () => {
          throw new Error("refused");
        }) as unknown as typeof fetch,
      }),
    });
    expect(
      (
        (await down
          .create({ transport: { type: "websocket" }, instructions: "x" })
          .catch((e) => e)) as LiveDoorError
      ).kind,
    ).toBe("unavailable");
    const odd = setup({ respond: () => Response.json({ nope: true }, { status: 201 }) });
    expect(
      (
        (await odd.door
          .create({ transport: { type: "websocket" }, instructions: "x" })
          .catch((e) => e)) as LiveDoorError
      ).kind,
    ).toBe("unavailable");
  });
});

describe("attach", () => {
  it("opens the door's attach path as a WebSocket with the bearer, relays events both ways and reports the end once", async () => {
    const { door } = setup();
    const events: LiveEvent[] = [];
    let closes = 0;
    const sideband = await door.attach(session, {
      onEvent: (event) => events.push(event),
      onClose: () => {
        closes += 1;
      },
    });
    const socket = FakeSocket.last as FakeSocket;

    expect(socket.url).toBe("ws://127.0.0.1:7792/v1/live/sessions/live_1/attach");
    expect(socket.headers).toEqual({ authorization: "Bearer door-token" });
    socket.say({ type: "session.started" });
    socket.dispatchEvent(new MessageEvent("message", { data: "not json" }));
    socket.dispatchEvent(new MessageEvent("message", { data: JSON.stringify([1]) }));
    socket.dispatchEvent(new MessageEvent("message", { data: JSON.stringify({ no: "type" }) }));
    sideband.send({ type: "session.commentary.append", content: "Hallo" });
    socket.close();
    socket.dispatchEvent(new Event("error"));

    expect(events).toEqual([{ type: "session.started" }]);
    expect(socket.sent).toEqual([
      JSON.stringify({ type: "session.commentary.append", content: "Hallo" }),
    ]);
    expect(closes).toBe(1);
  });

  it("falls back to the fixed attach path and fails when the socket closes before it opens", async () => {
    const { door } = setup({ open: false });
    const pending = door.attach(
      { ...session, attachPath: null },
      { onEvent: () => {}, onClose: () => {} },
    );
    const socket = FakeSocket.last as FakeSocket;
    expect(socket.url).toBe("ws://127.0.0.1:7792/v1/live/sessions/live_1/attach");
    socket.close();

    const err = (await pending.catch((e: unknown) => e)) as LiveDoorError;
    expect(err).toBeInstanceOf(LiveDoorError);
    expect(err.kind).toBe("sideband");
  });
});

describe("close", () => {
  it("answers the door's record", async () => {
    const { requests, door } = setup({
      respond: () =>
        Response.json({
          id: "live_1",
          status: "closed",
          reason: "max_duration",
          usage: { seconds: 1800, active_seconds: 1700, standby_seconds: 100 },
          cost_usd: 1.4,
          complete: true,
        }),
    });

    expect(await door.close("live_1")).toEqual({
      reason: "max_duration",
      seconds: 1800,
      costUsd: 1.4,
    });
    expect(requests[0]?.url).toBe("http://127.0.0.1:7792/v1/live/sessions/live_1/close");
  });

  it("treats a session the door no longer holds as closed, and a failing door as unavailable", async () => {
    const gone = setup({ respond: () => new Response("", { status: 404 }) });
    expect(await gone.door.close("live_1")).toEqual({
      reason: "gone",
      seconds: null,
      costUsd: null,
    });
    const broken = setup({ respond: () => new Response("", { status: 500 }) });
    expect(((await broken.door.close("live_1").catch((e) => e)) as LiveDoorError).kind).toBe(
      "unavailable",
    );
  });
});
