import { describe, expect, it, setSystemTime } from "bun:test";
import { generateKeyPairSync } from "node:crypto";
import { livePorts, setWhatToTest, type Ports } from "./testflight-notes";

type Call = { method: string; path: string; body?: unknown };

function fake(answers: (call: Call) => unknown) {
  const calls: Call[] = [];
  const ports: Ports = {
    async request(method, path, body) {
      const call = { method, path, ...(body ? { body } : {}) };
      calls.push(call);
      return answers(call) as Record<string, unknown>;
    },
    sleep: async () => {},
  };
  return { ports, calls };
}

const app = { data: [{ id: "app1" }] };
const build = (state: string) => ({ data: [{ id: "b1", attributes: { processingState: state } }] });
const args = {
  version: "0.3.0",
  build: "1052.5",
  whatsNew: "Added\n• A.",
  waitMs: 90_000,
  pollMs: 30_000,
};

describe("setWhatToTest", () => {
  it("waits for processing, then creates the en-US text", async () => {
    const states = ["PROCESSING", "VALID"];
    const { ports, calls } = fake((call) => {
      if (call.path.startsWith("/v1/apps")) return app;
      if (call.path.startsWith("/v1/builds?")) return build(states.shift() ?? "VALID");
      return { data: [] };
    });
    expect(await setWhatToTest({ ports, ...args })).toBe("created");
    const post = calls.at(-1);
    expect(post?.method).toBe("POST");
    expect(post?.path).toBe("/v1/betaBuildLocalizations");
    expect(JSON.stringify(post?.body)).toContain('"whatsNew":"Added\\n• A."');
    expect(JSON.stringify(post?.body)).toContain('"id":"b1"');
    expect(calls[1]?.path).toContain("filter[version]=1052.5");
    expect(calls[1]?.path).toContain("filter[preReleaseVersion.version]=0.3.0");
  });

  it("updates the en-US text a build already has", async () => {
    const { ports, calls } = fake((call) => {
      if (call.path.startsWith("/v1/apps")) return app;
      if (call.path.startsWith("/v1/builds?")) return build("VALID");
      return { data: [{ id: "loc1", attributes: { locale: "en-US" } }] };
    });
    expect(await setWhatToTest({ ports, ...args })).toBe("updated");
    expect(calls.at(-1)?.method).toBe("PATCH");
    expect(calls.at(-1)?.path).toBe("/v1/betaBuildLocalizations/loc1");
  });

  it("throws when the build is not processed in time, and when the app is unknown", async () => {
    const stuck = fake((call) => (call.path.startsWith("/v1/apps") ? app : build("PROCESSING")));
    await expect(setWhatToTest({ ports: stuck.ports, ...args })).rejects.toThrow(
      /PROCESSING after/,
    );
    const none = fake(() => ({ data: [] }));
    await expect(setWhatToTest({ ports: none.ports, ...args })).rejects.toThrow(/no app/);
  });
});

describe("livePorts", () => {
  it("sends an unexpired token after a wait longer than one token's lifetime", async () => {
    const expiries: number[] = [];
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      fetch(request) {
        const payload = request.headers.get("authorization")?.split(".")[1] ?? "";
        expiries.push(JSON.parse(Buffer.from(payload, "base64url").toString()).exp);
        return Response.json({ data: [] });
      },
    });
    const { privateKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
    const keyPem = privateKey.export({ type: "pkcs8", format: "pem" }) as string;
    const start = new Date("2026-01-01T00:00:00Z");
    const later = new Date(start.getTime() + 15 * 60_000);
    try {
      setSystemTime(start);
      const ports = livePorts({ keyId: "k", issuerId: "i", keyPem }, server.url.origin);
      await ports.request("GET", "/v1/builds");
      setSystemTime(later);
      await ports.request("GET", "/v1/builds");
      expect(expiries[1]).toBeGreaterThan(later.getTime() / 1000);
    } finally {
      setSystemTime();
      await server.stop(true);
    }
  });
});
