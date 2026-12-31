import { afterAll, describe, expect, it } from "bun:test";
import { captureLogs } from "../memo/test-support.js";
import { createFactoryArtifacts } from "./factory-artifacts.js";

const TOKEN = "factory-read-token-0123456789abcdef";

interface Seen {
  path: string;
  authorization: string | null;
}
const seen: Seen[] = [];
let respond: (path: string) => Response | Promise<Response> = () =>
  new Response("", { status: 500 });

const server = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  fetch(req) {
    const path = new URL(req.url).pathname;
    seen.push({ path, authorization: req.headers.get("authorization") });
    return respond(path);
  },
});
afterAll(() => server.stop(true));

const answer = (content: string, artifact: Record<string, unknown> = {}) =>
  Response.json({
    artifact: { title: "Report", format: "html", ...artifact },
    revision: 1,
    content,
    imageHosts: [],
  });

function setup(timeoutMs?: number) {
  seen.length = 0;
  return createFactoryArtifacts({
    url: `http://127.0.0.1:${server.port}/`,
    token: TOKEN,
    ...(timeoutMs !== undefined && { timeoutMs }),
  });
}

describe("factory artifacts", () => {
  it.each(["html", "markdown", "view"])(
    "reads the title of a %s artifact with one request on the read token",
    async (format) => {
      const factory = setup();
      respond = () => answer("# x", { format });
      expect(await factory.title("artifact_abc")).toBe("Report");
      expect(seen).toEqual([
        { path: "/v1/artifacts/artifact_abc", authorization: `Bearer ${TOKEN}` },
      ]);
    },
  );

  it("reads the title of an 803 KB document", async () => {
    const factory = setup();
    respond = () => answer("x".repeat(803_161));
    expect(await factory.title("artifact_abc")).toBe("Report");
  });

  it("stops reading a body past the cap and answers null", async () => {
    const factory = setup();
    respond = () => answer("x".repeat(2 * 1024 * 1024 + 64 * 1024));
    const { result, lines } = await captureLogs(() => factory.title("artifact_abc"));
    expect(result).toBeNull();
    expect(lines.map((l) => l["reason"])).toEqual(["too_large"]);
  });

  it.each([401, 403, 404, 500])("answers null on %d", async (status) => {
    const factory = setup();
    respond = () => new Response("nope", { status });
    expect(await factory.title("artifact_abc")).toBeNull();
  });

  it("answers null when the server hangs", async () => {
    const factory = setup(50);
    respond = () => new Promise<Response>(() => {});
    expect(await factory.title("artifact_abc")).toBeNull();
  });

  it("answers null when nothing listens", async () => {
    const factory = createFactoryArtifacts({ url: "http://127.0.0.1:1", token: TOKEN });
    expect(await factory.title("artifact_abc")).toBeNull();
  });

  it("logs a reason for a failure and never the token or the content", async () => {
    const factory = setup();
    const secret = "SECRET-CONTENT-MARKER";
    const { lines } = await captureLogs(async () => {
      respond = () => new Response(secret, { status: 403 });
      await factory.title("artifact_abc");
      respond = () => Response.json({ content: secret });
      await factory.title("artifact_abc");
      respond = () => new Response(secret);
      await factory.title("artifact_abc");
    });
    expect(lines.map((l) => [l["event"], l["reason"]])).toEqual([
      ["factory.artifact_unavailable", 403],
      ["factory.artifact_unavailable", "unexpected_shape"],
      ["factory.artifact_unavailable", "not_json"],
    ]);
    const all = JSON.stringify(lines);
    expect(all).not.toContain(TOKEN);
    expect(all).not.toContain(secret);
  });
});
