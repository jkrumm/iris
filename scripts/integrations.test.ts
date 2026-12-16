import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdtemp, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { png } from "./demo/png";

/**
 * docs/integrations.md is the page an agent reads to call Iris. Its curl blocks run in order against a fake-booted server;
 * the owner's answer is posted as the phone before the block that waits for it. Every route and field the page names is
 * checked against contracts/manifest.json and contracts/schema.
 *
 *   bun test scripts/integrations.test.ts
 */

const ROOT = dirname(import.meta.dir);
const PAGE = join(ROOT, "docs/integrations.md");
const CONTRACTS = join(ROOT, "contracts");
const BOOT_DEADLINE_MS = 20_000;
const METHODS = "GET|POST|PUT|PATCH|DELETE";

interface Route {
  method: string;
  path: string;
  request?: { schema?: string };
}

const page = await Bun.file(PAGE).text();
const manifest = JSON.parse(await Bun.file(join(CONTRACTS, "manifest.json")).text()) as {
  routes: Route[];
};
const fence = /```(\w*)\n([\s\S]*?)```/g;
const blocks = [...page.matchAll(fence)].map((match) => ({
  lang: match[1] ?? "",
  body: match[2] ?? "",
}));
const curlBlocks = blocks.filter((block) => block.lang === "sh" && block.body.includes("curl"));
const jsonBlocks = blocks.filter((block) => block.lang === "json");
const prose = page.replace(fence, "");

interface Call {
  method: string;
  path: string;
  body: unknown;
  waits: boolean;
}

function parseCall(script: string): Call {
  const url = /\$IRIS_URL(\/v1\/[^"\s?]+)/.exec(script)?.[1];
  if (!url) throw new Error(`curl block without a $IRIS_URL/v1 path:\n${script}`);
  const method = /-X (\w+)/.exec(script)?.[1] ?? (/--data|<</.test(script) ? "POST" : "GET");
  const heredoc = /<<JSON\n([\s\S]*?)\nJSON/.exec(script)?.[1];
  // Variables stand for values the reader fills in; a quoted "x" keeps the JSON valid for the field check.
  const body = heredoc === undefined ? undefined : JSON.parse(heredoc.replace(/\$[A-Z_]+/g, "x"));
  return { method, path: url, body, waits: script.includes("wait=") };
}

const calls = curlBlocks.map((block) => parseCall(block.body));

function routeFor(method: string, path: string): Route | undefined {
  const concrete = path.replace(/\$[A-Z_]+/g, "x");
  return manifest.routes.find(
    (route) =>
      route.method === method &&
      new RegExp(`^${route.path.replace(/:\w+/g, "[^/]+")}$`).test(concrete),
  );
}

/** Every property name in one contract schema, at any depth. */
async function schemaKeys(name: string): Promise<Set<string>> {
  const json: unknown = JSON.parse(
    await Bun.file(join(CONTRACTS, "schema", `${name}.json`)).text(),
  );
  const keys = new Set<string>();
  const walk = (node: unknown): void => {
    if (Array.isArray(node)) return node.forEach(walk);
    if (!node || typeof node !== "object") return;
    for (const [key, value] of Object.entries(node)) {
      if (key === "properties" && value && typeof value === "object") {
        for (const name of Object.keys(value)) keys.add(name);
      }
      walk(value);
    }
  };
  walk(json);
  return keys;
}

function keysOf(value: unknown, out: string[] = []): string[] {
  if (Array.isArray(value)) value.forEach((item) => keysOf(item, out));
  else if (value && typeof value === "object") {
    for (const [key, item] of Object.entries(value)) {
      out.push(key);
      keysOf(item, out);
    }
  }
  return out;
}

async function everySchemaKey(): Promise<Set<string>> {
  const all = new Set<string>();
  for (const file of await readdir(join(CONTRACTS, "schema"))) {
    for (const key of await schemaKeys(file.replace(/\.json$/, ""))) all.add(key);
  }
  return all;
}

describe("the page against the contract", () => {
  test("every route the page names is in contracts/manifest.json", () => {
    const named = [
      ...calls.map((call) => `${call.method} ${call.path}`),
      ...[...prose.matchAll(new RegExp(`\`(${METHODS}) (/v1/[^\`\\s]+)\``, "g"))].map(
        (match) => `${match[1]} ${match[2]}`,
      ),
    ];
    expect(named.length).toBeGreaterThan(0);
    const missing = named.filter((line) => {
      const [method = "", path = ""] = line.split(" ");
      return routeFor(method, path) === undefined;
    });
    expect(missing).toEqual([]);
  });

  test("every field in a request body is in that route's request schema", async () => {
    const problems: string[] = [];
    for (const call of calls) {
      if (call.body === undefined) continue;
      const route = routeFor(call.method, call.path);
      if (!route?.request?.schema) continue;
      const allowed = await schemaKeys(route.request.schema);
      for (const key of keysOf(call.body)) {
        if (!allowed.has(key)) problems.push(`${call.method} ${call.path}: ${key}`);
      }
    }
    expect(problems).toEqual([]);
  });

  test("the JSON examples use only fields of the ask request", async () => {
    const allowed = await schemaKeys("asks.create.request");
    const unknown = jsonBlocks.flatMap((block) =>
      keysOf(JSON.parse(block.body)).filter((key) => !allowed.has(key)),
    );
    expect(unknown).toEqual([]);
  });

  test("every camelCase field named in the prose is in some contract schema", async () => {
    const all = await everySchemaKey();
    // Inline code only. A span is checked when it is camelCase or a dotted path; a lowercase word is not, as it may be prose.
    const spans = [...prose.matchAll(/`([A-Za-z][A-Za-z0-9]*(?:\.[A-Za-z][A-Za-z0-9]*)*)`/g)]
      .map((match) => match[1] ?? "")
      .filter((span) => /[a-z]/.test(span) && (/[A-Z]/.test(span) || span.includes(".")))
      .flatMap((span) => span.split("."));
    expect(spans.filter((name) => !all.has(name))).toEqual([]);
  });

  test("every relative link resolves", async () => {
    const targets = [...prose.matchAll(/\]\((?!https?:)([^)\s#]+)/g)].map(
      (match) => match[1] ?? "",
    );
    const missing: string[] = [];
    for (const target of targets) {
      if (!(await Bun.file(join(dirname(PAGE), target)).exists())) missing.push(target);
    }
    expect(missing).toEqual([]);
  });
});

describe("the examples run against a fake-booted server", () => {
  let server: Bun.Subprocess | undefined;
  let base = "";
  let dataDir = "";
  let workDir = "";
  const tokens = {
    builder: `builder-${crypto.randomUUID()}`,
    phone: `phone-${crypto.randomUUID()}`,
  };

  const api = (token: string, method: string, path: string, body?: unknown) =>
    fetch(`${base}/v1${path}`, {
      method,
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });

  beforeAll(async () => {
    dataDir = await mkdtemp(join(tmpdir(), "iris-integrations-"));
    workDir = await mkdtemp(join(tmpdir(), "iris-integrations-work-"));
    await writeFile(
      join(workDir, "status.png"),
      png(8, 8, () => [40, 160, 90]),
    );
    const listener = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch: () => new Response() });
    const port = listener.port ?? 0;
    void listener.stop(true);
    base = `http://127.0.0.1:${port}`;
    server = Bun.spawn(["bun", "server/src/index.ts"], {
      cwd: ROOT,
      stdout: "ignore",
      stderr: "ignore",
      env: {
        ...process.env,
        IRIS_FAKES: "1",
        HOST: "127.0.0.1",
        PORT: String(port),
        IRIS_DATA: dataDir,
        IRIS_DEVICE_TOKENS: Object.entries(tokens)
          .map(([name, token]) => `${token}=${name}`)
          .join(","),
        OTEL_EXPORTER_OTLP_ENDPOINT: "",
      },
    });
    const deadline = Date.now() + BOOT_DEADLINE_MS;
    for (;;) {
      const health = await fetch(`${base}/health`).catch(() => null);
      if (health?.ok) {
        const body = (await health.json()) as { degraded: string[] };
        expect(body.degraded).toContain("fakes");
        break;
      }
      if (Date.now() > deadline) throw new Error("server not healthy in time");
      await Bun.sleep(200);
    }
    const registered = await api(tokens.phone, "POST", "/devices/register", {
      name: "integrations test phone",
      platform: "ios",
    });
    expect(registered.status).toBe(200);
  }, BOOT_DEADLINE_MS + 5_000);

  afterAll(async () => {
    server?.kill();
    await server?.exited;
    await rm(dataDir, { recursive: true, force: true });
    await rm(workDir, { recursive: true, force: true });
  });

  test("every curl block of the page runs in order and the ask ends answered with its outcome", async () => {
    const vars: Record<string, string> = {
      IRIS_URL: base,
      IRIS_TOKEN: tokens.builder,
      DEADLINE: new Date(Date.now() + 3_600_000).toISOString().replace(/\.\d{3}Z$/, ".000Z"),
    };
    for (const [index, block] of curlBlocks.entries()) {
      const call = calls[index];
      if (!call) throw new Error("curl block without a parsed call");
      if (call.waits) {
        // The owner answers on the phone before the reader waits for it.
        const answered = await api(tokens.phone, "POST", `/asks/${vars["ASK_ID"]}/answer`, {
          option: "deploy",
        });
        expect(answered.status).toBe(200);
      }
      const proc = Bun.spawn(["sh", "-c", block.body], {
        cwd: workDir,
        env: { ...process.env, ...vars },
        stdout: "pipe",
        stderr: "pipe",
      });
      const [stdout, stderr, exitCode] = await Promise.all([
        new Response(proc.stdout).text(),
        new Response(proc.stderr).text(),
        proc.exited,
      ]);
      expect(exitCode, `${call.method} ${call.path} failed: ${stderr}`).toBe(0);
      if (call.method === "POST" && call.path === "/v1/asks")
        vars["ASK_ID"] = (JSON.parse(stdout) as { id: string }).id;
      if (call.path === "/v1/uploads")
        vars["IMAGE_REF"] = (JSON.parse(stdout) as { ref: string }).ref;
    }

    const reply = await api(tokens.builder, "GET", `/asks/${vars["ASK_ID"]}`);
    const ask = (await reply.json()) as { state?: string; outcome?: { tone: string } | null };
    expect(JSON.stringify({ status: reply.status, ask })).toContain('"state":"answered"');
    expect(ask.outcome?.tone).toBe("success");

    const pin = (await (await api(tokens.builder, "GET", "/pins/deploy-status")).json()) as {
      content: { content: string };
    };
    expect(pin.content.content).toContain("data:image/");
  }, 60_000);
});
