import { afterAll, describe, expect, it } from "bun:test";
import { mkdtemp, rm } from "node:fs/promises";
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
});
