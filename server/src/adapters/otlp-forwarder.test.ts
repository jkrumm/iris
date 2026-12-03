import { describe, expect, it } from "bun:test";
import { createOtlpForwarder, MAX_IN_FLIGHT } from "./otlp-forwarder.js";

const endpoint = "https://collector.example.com/";

describe("createOtlpForwarder", () => {
  it("posts the payload as JSON to the signal's path with the configured headers", async () => {
    const calls: Array<{ url: string; init: RequestInit }> = [];
    const forwarder = createOtlpForwarder({
      endpoint,
      headers: { authorization: "key", "content-type": "text/plain" },
      fetch: async (url, init) => {
        calls.push({ url, init });
        return new Response("{}");
      },
    });
    await forwarder.send("logs", { a: 1 });
    expect(calls.map((c) => c.url)).toEqual(["https://collector.example.com/v1/logs"]);
    expect(calls[0]?.init.headers).toEqual({
      authorization: "key",
      "content-type": "application/json",
    });
    expect(calls[0]?.init.body).toBe('{"a":1}');
  });

  it("sends nothing without an endpoint", async () => {
    let calls = 0;
    const forwarder = createOtlpForwarder({
      endpoint: undefined,
      fetch: async () => {
        calls++;
        return new Response("{}");
      },
    });
    await forwarder.send("traces", {});
    expect(calls).toBe(0);
  });

  it("rejects when the collector refuses the batch or is unreachable", async () => {
    const refused = createOtlpForwarder({
      endpoint,
      fetch: async () => new Response("no", { status: 503 }),
    });
    await expect(refused.send("traces", {})).rejects.toThrow("traces batch: 503");
    const down = createOtlpForwarder({
      endpoint,
      fetch: async () => {
        throw new Error("unreachable");
      },
    });
    await expect(down.send("traces", {})).rejects.toThrow("unreachable");
  });

  it("rejects without a request once the cap is outstanding, and recovers when they settle", async () => {
    const held: Array<(res: Response) => void> = [];
    const forwarder = createOtlpForwarder({
      endpoint,
      fetch: () => new Promise<Response>((resolve) => held.push(resolve)),
    });
    const posts = Array.from({ length: MAX_IN_FLIGHT }, () => forwarder.send("traces", {}));
    await expect(forwarder.send("traces", {})).rejects.toThrow("posts already in flight");
    expect(held).toHaveLength(MAX_IN_FLIGHT);
    for (const resolve of held) resolve(new Response("{}"));
    await Promise.all(posts);
    const after = forwarder.send("traces", {});
    expect(held).toHaveLength(MAX_IN_FLIGHT + 1);
    held.at(-1)?.(new Response("{}"));
    await after;
  });
});
