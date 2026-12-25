/**
 * The fake server that `make e2e` and `make demo` boot: iris-server on a free port with IRIS_FAKES=1 and a temp data dir. One copy,
 * so the two cannot drift; each caller adds its device tokens and any environment it needs.
 */
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";

const ROOT = dirname(import.meta.dir);
const HEALTH_DEADLINE_MS = 20_000;
const TAIL_LINES = 60;

export interface FakeServer {
  base: string;
  /** The last lines the server printed: what a failed run shows. */
  tail(): string;
  /** Kills the server and deletes its data. */
  stop(): Promise<void>;
}

function freePort(): number {
  const listener = Bun.serve({ port: 0, fetch: () => new Response() });
  const port = listener.port;
  void listener.stop(true);
  if (port === undefined) throw new Error("no free port");
  return port;
}

async function waitHealthy(base: string, server: Bun.Subprocess, deadlineMs: number) {
  const deadline = Date.now() + deadlineMs;
  while (Date.now() < deadline) {
    if (server.exitCode !== null) throw new Error(`server exited ${server.exitCode} during boot`);
    const res = await fetch(`${base}/health`).catch(() => null);
    if (res?.ok) return;
    await Bun.sleep(200);
  }
  throw new Error(`server not healthy within ${deadlineMs / 1000}s`);
}

/**
 * Boots iris-server with the given device tokens (each named for its device) and waits until /health answers. `env` adds to the
 * server's environment. A server that does not come up is stopped and its output printed before the error is thrown.
 */
export async function bootFakeServer(options: {
  tokens: Record<string, string>;
  env?: Record<string, string>;
  healthDeadlineMs?: number | undefined;
}): Promise<FakeServer> {
  const dataDir = await mkdtemp(join(tmpdir(), "iris-fake-"));
  const port = freePort();
  const base = `http://127.0.0.1:${port}`;
  const output: string[] = [];
  const capture = async (stream: ReadableStream<Uint8Array>) => {
    for await (const chunk of stream) output.push(new TextDecoder().decode(chunk));
  };
  const tail = () => output.join("").split("\n").slice(-TAIL_LINES).join("\n");
  const server = Bun.spawn(["bun", "server/src/index.ts"], {
    cwd: ROOT,
    stdout: "pipe",
    stderr: "pipe",
    env: {
      ...process.env,
      IRIS_FAKES: "1",
      ...options.env,
      HOST: "127.0.0.1",
      PORT: String(port),
      IRIS_DATA: dataDir,
      IRIS_DEVICE_TOKENS: Object.entries(options.tokens)
        .map(([name, token]) => `${token}=${name}`)
        .join(","),
      OTEL_EXPORTER_OTLP_ENDPOINT: "",
    },
  });
  void capture(server.stdout as ReadableStream<Uint8Array>);
  void capture(server.stderr as ReadableStream<Uint8Array>);
  const stop = async () => {
    server.kill();
    // A server stuck in disk wait does not answer the signal: it is given up on, the run goes on.
    let giveUp: ReturnType<typeof setTimeout> | undefined;
    const stuck = new Promise<void>((resolve) => {
      giveUp = setTimeout(resolve, 15_000);
    });
    await Promise.race([server.exited, stuck]);
    clearTimeout(giveUp);
    await rm(dataDir, { recursive: true, force: true });
  };
  try {
    await waitHealthy(base, server, options.healthDeadlineMs ?? HEALTH_DEADLINE_MS);
  } catch (err) {
    process.stderr.write(`${tail()}\n`);
    await stop();
    throw err;
  }
  return { base, tail, stop };
}
