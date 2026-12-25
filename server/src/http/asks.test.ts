import { describe, expect, it } from "bun:test";
import { drainListener } from "basalt-server/lifecycle";
import { until } from "basalt-server/test";
import { ASK_RETENTION_MS } from "../ask/ask.js";
import { call, MAC, PHONE, testApp } from "./test-support.js";

// The test clock starts at 2026-01-01T00:00:00Z.
const LATER = "2026-01-01T06:00:00.000Z";
const AGENT = PHONE; // a token with no registered device: how an agent calls

type Json = Record<string, unknown>;

const QUESTION = {
  key: "deploy-1",
  from: "builder",
  question: "Deploy build 1742 to production?",
  options: [
    { id: "deploy", label: "Deploy now", recommended: true },
    { id: "wait", label: "Wait" },
    { id: "discard", label: "Discard", destructive: true },
  ],
};

/** The test app with the Mac registered as an app device; the phone's token stays an agent's. */
function setup() {
  const t = testApp();
  t.devices.registerDevice({ device: "macbook", name: "Mac", platform: "macos" });
  return t;
}

const post = (
  app: ReturnType<typeof setup>["app"],
  json: unknown,
  headers: Record<string, string> = AGENT,
) => call(app, { method: "POST", path: "/v1/asks", json, headers });

async function create(app: ReturnType<typeof setup>["app"], json: Json = QUESTION) {
  const res = await post(app, json);
  expect(res.status).toBe(201);
  return (await res.json()) as Json & { id: string };
}

const answer = (app: ReturnType<typeof setup>["app"], id: string, json: unknown, headers = MAC) =>
  call(app, { method: "POST", path: `/v1/asks/${id}/answer`, json, headers });

async function refusal(res: Response) {
  expect(res.status).toBe(400);
  const body = (await res.json()) as { error: string; message: string };
  expect(body.error).toBe("bad_request");
  return body.message;
}

describe("a server stop with an open long poll", () => {
  it("answers it at once: an ask 200 open, a result 202", async () => {
    const closing = new AbortController();
    const { app } = testApp({ closing: closing.signal });
    const { id } = await create(app);
    const memoId = crypto.randomUUID();
    await call(app, {
      method: "POST",
      path: "/v1/memos",
      json: { id: memoId, mode: "auto", startedAt: "2026-01-01T00:00:00.000Z" },
      headers: PHONE,
    });
    app.listen({ port: 0, hostname: "127.0.0.1" });
    const { server } = app;
    if (!server) throw new Error("the server is not listening");
    const base = `http://127.0.0.1:${server.port}/v1`;
    const polls = [`/asks/${id}?wait=60`, `/memos/${memoId}/result?wait=60`].map((path) =>
      fetch(base + path, { headers: PHONE }),
    );
    await until(() => (server.pendingRequests === 2 ? true : undefined), "both polls to wait");

    const stopped = Date.now();
    closing.abort();
    await drainListener(server);
    await app.stop(true);
    const [ask, result] = await Promise.all(polls);

    expect(Date.now() - stopped).toBeLessThan(1000);
    expect([ask?.status, result?.status]).toEqual([200, 202]);
    expect(await ask?.json()).toMatchObject({ id, state: "open" });
  });
});

describe("POST /v1/asks", () => {
  it("creates an open ask with every field normalised", async () => {
    const { app } = setup();
    const ask = await create(app, {
      ...QUESTION,
      context: "All checks are **green**.",
      attachment: { format: "markdown", title: "Notes", content: "- one" },
      fallback: { option: "wait", at: "2026-01-01T07:00:00+01:00" },
      expiresAt: "2026-01-02T00:00:00Z",
      url: "https://example.com/builds/1742",
    });
    expect(ask).toMatchObject({
      from: "builder",
      state: "open",
      text: "optional",
      context: "All checks are **green**.",
      fallback: { option: "wait", at: LATER },
      expiresAt: "2026-01-02T00:00:00.000Z",
      closedAt: null,
      answer: null,
      outcome: null,
    });
    expect((ask["options"] as Json[])[1]).toEqual({
      id: "wait",
      label: "Wait",
      detail: null,
      recommended: false,
      destructive: false,
    });
  });

  it("takes a show spec as attachment and refuses an invalid one by its path", async () => {
    const { app } = setup();
    const spec = { type: "callout", tone: "warning", title: "Quota", body: "Over by 12 runs." };
    expect((await create(app, { ...QUESTION, attachment: spec }))["attachment"]).toEqual(spec);
    const pie = {
      type: "chart",
      kind: "pie",
      x: ["a"],
      series: [
        { name: "one", values: [1] },
        { name: "two", values: [2] },
      ],
    };
    expect(await refusal(await post(app, { ...QUESTION, key: "k2", attachment: pie }))).toContain(
      "attachment.series",
    );
    expect(
      (
        await post(app, {
          ...QUESTION,
          key: "k3",
          attachment: { type: "callout", tone: "nope", body: "x" },
        })
      ).status,
    ).toBe(400);
  });

  it("refuses every malformed question with a message that says how to fix it", async () => {
    const { app } = setup();
    const opts = (...ids: string[]) => ids.map((id) => ({ id, label: `Label ${id}` }));
    const cases: Array<[Json, string]> = [
      [{ question: "Deploy build 1742 to production" }, 'must end with "?"'],
      [{ options: opts("a") }, "one option is no choice"],
      [{ options: [] }, 'set text to "required"'],
      [{ options: [], text: "none" }, 'set text to "required"'],
      [{ options: undefined, text: "optional" }, 'set text to "required"'],
      [
        {
          options: [
            { id: "a", label: "A", recommended: true },
            { id: "b", label: "B", recommended: true },
          ],
        },
        "mark at most one option recommended",
      ],
      [{ options: [...opts("a"), { id: "a", label: "Other" }] }, 'option id "a" is used twice'],
      [
        {
          options: [
            { id: "a", label: "Ja" },
            { id: "b", label: " ja " },
          ],
        },
        "is used twice",
      ],
      [{ fallback: { option: "nope", at: LATER } }, 'fallback.option "nope" names no option'],
      [{ fallback: { option: "discard", at: LATER } }, "is destructive"],
      [
        { options: [], text: "required", fallback: { option: "a", at: LATER } },
        "fallback needs an option",
      ],
      [
        { fallback: { option: "wait", at: "2025-12-31T23:00:00Z" } },
        "fallback.at 2025-12-31T23:00:00.000Z is in the past",
      ],
      [{ expiresAt: "2025-12-31T23:59:59Z" }, "expiresAt 2025-12-31T23:59:59.000Z is in the past"],
    ];
    for (const [patch, message] of cases) {
      const res = await post(app, { ...QUESTION, ...patch });
      expect([JSON.stringify(patch), await refusal(res)]).toEqual([
        JSON.stringify(patch),
        expect.stringContaining(message),
      ]);
    }
    for (const json of [
      { ...QUESTION, colour: "red" },
      { ...QUESTION, url: "ftp://example.com/x" },
      { ...QUESTION, question: `${"x".repeat(160)}?` },
      { ...QUESTION, from: "" },
      { ...QUESTION, key: "" },
      { ...QUESTION, options: [...opts("a", "b", "c", "d", "e", "f")] },
      { ...QUESTION, context: "x".repeat(4001) },
      { ...QUESTION, expiresAt: "tomorrow" },
    ]) {
      expect((await post(app, json)).status).toBe(400);
    }
    expect((await call(app, { path: "/v1/asks" }).then((r) => r.json())) as Json).toEqual({
      items: [],
    });
  });

  it("is idempotent per caller and key: 200 for the same body, 409 for another, a new ask for another caller", async () => {
    const { app, clock } = setup();
    const first = await create(app);
    const reordered = {
      options: QUESTION.options,
      question: QUESTION.question,
      from: "builder",
      key: "deploy-1",
    };
    const replay = await post(app, reordered);
    expect(replay.status).toBe(200);
    expect(((await replay.json()) as Json)["id"]).toBe(first.id);

    const other = await post(app, { ...QUESTION, question: "Deploy build 1743 to production?" });
    expect(other.status).toBe(409);
    expect(((await other.json()) as Json)["error"]).toBe("conflict");

    const fromMac = await post(app, QUESTION, MAC);
    expect(fromMac.status).toBe(201);
    expect(((await fromMac.json()) as Json)["id"]).not.toBe(first.id);

    // A replay after its time passed still finds the original instead of a "past time" refusal.
    const timed = { ...QUESTION, key: "timed", expiresAt: LATER };
    await create(app, timed);
    clock.advance(7 * 3600_000);
    const late = await post(app, timed);
    expect(late.status).toBe(200);
    expect(((await late.json()) as Json)["state"]).toBe("lapsed");
  });

  it("401 without a token", async () => {
    const { app } = setup();
    expect((await post(app, QUESTION, {})).status).toBe(401);
  });
});

describe("POST /v1/asks/:id/answer", () => {
  it("is 403 for a token without a registered app device", async () => {
    const { app } = setup();
    const { id } = await create(app);
    const res = await answer(app, id, { option: "deploy" }, AGENT);
    expect(res.status).toBe(403);
    expect(((await res.json()) as Json)["error"]).toBe("forbidden");
    expect(
      ((await call(app, { path: `/v1/asks/${id}` }).then((r) => r.json())) as Json)["state"],
    ).toBe("open");
  });

  it("first answer wins when two devices answer at once; a repeat is 200, another answer 409 with the one that stands", async () => {
    const { app, devices } = setup();
    devices.registerDevice({ device: "iphone", name: "iPhone", platform: "ios" });
    const { id } = await create(app);
    const [a, b] = await Promise.all([
      answer(app, id, { option: "deploy" }, MAC),
      answer(app, id, { option: "wait" }, PHONE),
    ]);
    const statuses = [a.status, b.status].toSorted((x, y) => x - y);
    expect(statuses).toEqual([200, 409]);
    const winner = (await (a.status === 200 ? a : b).json()) as Json;
    const loser = (await (a.status === 200 ? b : a).json()) as Json;
    expect(winner["state"]).toBe("answered");
    expect(loser).toMatchObject({ error: "conflict", ask: { answer: winner["answer"] } });

    const standing = (winner["answer"] as Json)["option"];
    const repeat = await answer(app, id, { option: standing });
    expect(repeat.status).toBe(200);
    expect(((await repeat.json()) as Json)["answer"]).toEqual(winner["answer"]);
  });

  it("checks the answer against the options and the text mode", async () => {
    const { app } = setup();
    const { id } = await create(app);
    expect(await refusal(await answer(app, id, { option: "maybe" }))).toContain(
      'use one of "deploy"',
    );
    expect(await refusal(await answer(app, id, {}))).toContain("needs an option or a text");
    expect(await refusal(await answer(app, id, { text: "   " }))).toContain(
      "needs an option or a text",
    );
    expect((await answer(app, id, { option: "deploy", extra: 1 })).status).toBe(400);

    const none = await create(app, { ...QUESTION, key: "none", text: "none" });
    expect(await refusal(await answer(app, none.id, { option: "wait", text: "later" }))).toContain(
      "takes no text",
    );

    const free = await create(app, { ...QUESTION, key: "free", options: [], text: "required" });
    expect(await refusal(await answer(app, free.id, { option: "deploy" }))).toContain(
      "has no options",
    );
    const res = await answer(app, free.id, { text: "  The upload failures.  " });
    expect(res.status).toBe(200);
    expect(((await res.json()) as Json)["answer"]).toMatchObject({
      option: null,
      text: "The upload failures.",
      device: "macbook",
    });
    expect((await answer(app, crypto.randomUUID(), { option: "deploy" })).status).toBe(404);
  });
});

describe("GET /v1/asks/:id?wait", () => {
  it("wakes on an answer", async () => {
    const { app } = setup();
    const { id } = await create(app);
    const waiting = call(app, { path: `/v1/asks/${id}?wait=30` });
    await Bun.sleep(20);
    expect((await answer(app, id, { option: "deploy" })).status).toBe(200);
    const res = await waiting;
    expect(res.status).toBe(200);
    expect(((await res.json()) as Json)["state"]).toBe("answered");
  });

  it("wakes on a withdraw", async () => {
    const { app } = setup();
    const { id } = await create(app);
    const waiting = call(app, { path: `/v1/asks/${id}?wait=30` });
    await Bun.sleep(20);
    expect((await call(app, { method: "DELETE", path: `/v1/asks/${id}` })).status).toBe(200);
    expect(((await (await waiting).json()) as Json)["state"]).toBe("withdrawn");
  });

  it("wakes when the sweep lapses it, and answers an open ask at once without a wait", async () => {
    const { app, clock, asks } = setup();
    const { id } = await create(app, { ...QUESTION, expiresAt: LATER });
    expect(((await (await call(app, { path: `/v1/asks/${id}` })).json()) as Json)["state"]).toBe(
      "open",
    );
    const waiting = call(app, { path: `/v1/asks/${id}?wait=30` });
    await Bun.sleep(20);
    clock.advance(6 * 3600_000);
    expect(asks.sweep().lapsed).toBe(1);
    expect(((await (await waiting).json()) as Json)["state"]).toBe("lapsed");
  });

  it("404 for an unknown ask", async () => {
    const { app } = setup();
    expect((await call(app, { path: `/v1/asks/${crypto.randomUUID()}` })).status).toBe(404);
  });
});

describe("lapse, withdraw, outcome and the list", () => {
  it("lapses by clock at the earlier of fallback and expiry; a lapsed ask takes no answer", async () => {
    const { app, clock } = setup();
    const { id } = await create(app, {
      ...QUESTION,
      fallback: { option: "wait", at: LATER },
      expiresAt: "2026-01-02T00:00:00Z",
    });
    clock.advance(6 * 3600_000 - 1);
    expect(((await (await call(app, { path: `/v1/asks/${id}` })).json()) as Json)["state"]).toBe(
      "open",
    );
    clock.advance(1);
    const lapsed = (await (await call(app, { path: `/v1/asks/${id}` })).json()) as Json;
    expect(lapsed).toMatchObject({ state: "lapsed", closedAt: LATER, answer: null });
    const late = await answer(app, id, { option: "deploy" });
    expect(late.status).toBe(409);
    expect(await late.json()).toMatchObject({ error: "bad_state", ask: { state: "lapsed" } });
  });

  it("withdraws an open ask once; a repeat is 200, an answered ask is 409 with its answer", async () => {
    const { app } = setup();
    const { id } = await create(app);
    const del = () => call(app, { method: "DELETE", path: `/v1/asks/${id}` });
    expect(((await (await del()).json()) as Json)["state"]).toBe("withdrawn");
    expect((await del()).status).toBe(200);
    expect((await answer(app, id, { option: "deploy" })).status).toBe(409);

    const other = await create(app, { ...QUESTION, key: "other" });
    await answer(app, other.id, { option: "wait" });
    const res = await call(app, { method: "DELETE", path: `/v1/asks/${other.id}` });
    expect(res.status).toBe(409);
    expect(await res.json()).toMatchObject({
      error: "bad_state",
      ask: { answer: { option: "wait" } },
    });
  });

  it("takes an outcome once the ask is closed, not while it is open", async () => {
    const { app } = setup();
    const { id } = await create(app);
    const outcome = (json: unknown) =>
      call(app, { method: "POST", path: `/v1/asks/${id}/outcome`, json });
    const early = await outcome({ text: "Deployed.", tone: "success" });
    expect(early.status).toBe(409);
    expect(((await early.json()) as Json)["error"]).toBe("bad_state");

    await answer(app, id, { option: "deploy" });
    const res = await outcome({ text: "Deployed in four minutes.", tone: "success" });
    expect(res.status).toBe(200);
    expect(((await res.json()) as Json)["outcome"]).toEqual({
      text: "Deployed in four minutes.",
      tone: "success",
      at: "2026-01-01T00:00:00.000Z",
    });
    for (const json of [
      { text: "x", tone: "loud" },
      { text: "", tone: "info" },
      { text: "x".repeat(201), tone: "info" },
      { text: "x" },
    ]) {
      expect((await outcome(json)).status).toBe(400);
    }
  });

  it("lists open asks first by due time, then the rest oldest first; filters by state", async () => {
    const { app, clock } = setup();
    const noTime = await create(app, { ...QUESTION, key: "no-time" });
    clock.advance(1000);
    const late = await create(app, { ...QUESTION, key: "late", expiresAt: "2026-01-03T00:00:00Z" });
    clock.advance(1000);
    const soon = await create(app, {
      ...QUESTION,
      key: "soon",
      fallback: { option: "wait", at: LATER },
    });
    clock.advance(1000);
    const done = await create(app, { ...QUESTION, key: "done" });
    await answer(app, done.id, { option: "deploy" });
    const ids = async (query = "") =>
      (
        (await (await call(app, { path: `/v1/asks${query}` })).json()) as { items: Json[] }
      ).items.map((a) => a["id"]);
    expect(await ids()).toEqual([soon.id, late.id, noTime.id, done.id]);
    expect(await ids("?state=answered")).toEqual([done.id]);
    expect(await ids("?state=open")).toEqual([soon.id, late.id, noTime.id]);
    expect((await call(app, { path: "/v1/asks?state=gone" })).status).toBe(400);
  });

  it("deletes closed asks 30 days after they closed and keeps open ones", async () => {
    const { app, clock, asks } = setup();
    const open = await create(app);
    const closed = await create(app, { ...QUESTION, key: "closed" });
    await answer(app, closed.id, { option: "deploy" });
    clock.advance(ASK_RETENTION_MS - 1);
    expect(asks.sweep().purged).toBe(0);
    clock.advance(2);
    expect(asks.sweep().purged).toBe(1);
    expect((await call(app, { path: `/v1/asks/${closed.id}` })).status).toBe(404);
    expect((await call(app, { path: `/v1/asks/${open.id}` })).status).toBe(200);
  });
});
