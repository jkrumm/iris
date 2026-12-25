import { afterAll, describe, expect, it } from "bun:test";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { freePort, until } from "basalt-server/test";
import { PHONE_TOKEN } from "./http/test-support.js";

// The one test of the entry file: boot the real process with fake downstreams, then drain it with a signal.

const dataDir = await mkdtemp(join(tmpdir(), "iris-boot-"));
afterAll(() => rm(dataDir, { recursive: true, force: true }));

describe("the server process", () => {
  it("answers the lifecycle body, ends an open event stream on SIGTERM and exits 0", async () => {
    const port = await freePort();
    const base = `http://127.0.0.1:${port}`;
    const server = Bun.spawn([process.execPath, "run", "src/index.ts"], {
      cwd: join(import.meta.dir, ".."),
      env: {
        PATH: process.env["PATH"] ?? "",
        NODE_ENV: "test",
        PORT: String(port),
        IRIS_DATA: dataDir,
        IRIS_FAKES: "1",
        IRIS_DEVICE_TOKENS: `${PHONE_TOKEN}=boot`,
        GIT_SHA: "0123456789abcdef",
      },
      stdout: "pipe",
      stderr: "pipe",
    });
    try {
      const health = await until(
        () => fetch(`${base}/health`).catch(() => undefined),
        "the server to listen",
        20_000,
      );
      expect(await health.json()).toMatchObject({
        status: "degraded",
        version: "0123456789abcdef",
      });
      const stream = await fetch(`${base}/v1/events`, {
        headers: { authorization: `Bearer ${PHONE_TOKEN}` },
      });
      server.kill("SIGTERM");
      expect(await stream.text()).toContain("event: ready");
      expect(await server.exited).toBe(0);
      const output = await new Response(server.stdout).text();
      expect(output).toContain("SIGTERM: draining");
      expect(output).toContain("drained in");
    } finally {
      server.kill("SIGKILL");
    }
  }, 40_000);

  it("sends boot.failed to the collector when a step after telemetry fails", async () => {
    const bodies: string[] = [];
    const collector = Bun.serve({
      port: 0,
      hostname: "127.0.0.1",
      async fetch(request) {
        const bytes = new Uint8Array(await request.arrayBuffer());
        const gzipped = request.headers.get("content-encoding") === "gzip";
        bodies.push(new TextDecoder().decode(gzipped ? Bun.gunzipSync(bytes) : bytes));
        return new Response();
      },
    });
    const notADirectory = join(dataDir, "not-a-directory");
    await writeFile(notADirectory, "");
    const server = Bun.spawn([process.execPath, "run", "src/index.ts"], {
      cwd: join(import.meta.dir, ".."),
      env: {
        PATH: process.env["PATH"] ?? "",
        // A test process exports nothing (telemetry/export-config.ts).
        NODE_ENV: "development",
        OTEL_EXPORTER_OTLP_ENDPOINT: `http://127.0.0.1:${collector.port}`,
        IRIS_DATA: notADirectory,
        IRIS_FAKES: "1",
        GIT_SHA: "0123456789abcdef",
      },
      stdout: "ignore",
      stderr: "ignore",
    });
    try {
      expect(await server.exited).not.toBe(0);
      expect(bodies.join("")).toContain("boot.failed");
    } finally {
      server.kill("SIGKILL");
      await collector.stop(true);
    }
  }, 40_000);
});
