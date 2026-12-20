import { RUN_ID_ATTR } from "../telemetry/run-id.js";

export { RUN_ID_ATTR };

/** The response header naming the agent-workflows run that recorded the call. */
const RUN_ID_HEADER = "agw-run-id";

export interface AudioDoorClientOptions {
  /** The door base including the version segment: `http://127.0.0.1:7792/v1`. */
  baseUrl: string;
  /** The `iris` line of the door's caller-token file. */
  token: string;
  fetch?: typeof fetch;
  /** Opens a WebSocket with request headers (Bun's constructor option); tests pass a fake. */
  connect?: (url: string, headers: Record<string, string>) => WebSocket;
}

export interface AudioDoorRequest {
  /** Path under the base, e.g. `/audio/speech`. */
  path: string;
  body: string | FormData;
  headers?: Record<string, string>;
  /** The hang guard of this call, not a budget. */
  timeoutMs: number;
}

export interface AudioDoorResponse {
  res: Response;
  /** `agw-run-id`: the run that records the call and its cost; null when the header is absent. */
  runId: string | null;
}

export interface AudioDoorClient {
  post(request: AudioDoorRequest): Promise<AudioDoorResponse>;
  /**
   * Opens the WebSocket of `path` with the bearer: a path that starts with `/` is taken from the door's origin (the `attach_url` the
   * door answers is one), any other under the base. The caller waits for `open` and owns the socket.
   */
  connect(path: string): WebSocket;
}

/**
 * The one way iris calls the agent-workflows audio door: URL normalisation, the bearer header, a hang
 * guard and the `agw-run-id` of the answer. A redirect is an error, so the bearer never follows one to
 * another host. Transport errors reach the caller untouched; each adapter classifies them.
 */
export function createAudioDoorClient(opts: AudioDoorClientOptions): AudioDoorClient {
  const doFetch = opts.fetch ?? fetch;
  const base = opts.baseUrl.replace(/\/+$/, "");
  const doConnect =
    opts.connect ?? ((url, headers) => new WebSocket(url, { headers }) as unknown as WebSocket);

  return {
    async post({ path, body, headers, timeoutMs }) {
      const res = await doFetch(`${base}${path}`, {
        method: "POST",
        headers: { ...headers, authorization: `Bearer ${opts.token}` },
        body,
        redirect: "error",
        signal: AbortSignal.timeout(timeoutMs),
      });
      return { res, runId: res.headers.get(RUN_ID_HEADER) };
    },
    connect(path) {
      const url = new URL(path.startsWith("/") ? path : `${base}/${path}`, base);
      url.protocol = url.protocol === "https:" ? "wss:" : "ws:";
      return doConnect(url.toString(), { authorization: `Bearer ${opts.token}` });
    },
  };
}
