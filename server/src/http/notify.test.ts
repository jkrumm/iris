import { describe, expect, it } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { createApp } from "../app.js";
import { fakeNotifier } from "../ports/fakes.js";
import { parseDeviceTokens } from "./auth.js";
import { call, PHONE, TOKENS, testApp } from "./test-support.js";

const FIXTURES = join(import.meta.dir, "../../../contracts/fixtures");
const fixture = (name: string) => JSON.parse(readFileSync(join(FIXTURES, name), "utf8"));

/** A fake notifier that reports one delivery, as the response fixture does. */
function oneDelivery() {
  const fake = fakeNotifier();
  return Object.assign(fake, {
    async announce(params: Parameters<typeof fake.announce>[0]) {
      fake.announceCalls.push(params);
      return { delivered: 1 };
    },
  });
}

/** The test app's memos and a notifier; `testApp` does not wire one. */
function appWithNotifier(notifier: ReturnType<typeof fakeNotifier> | undefined) {
  const { memos } = testApp();
  return createApp({ deviceTokens: parseDeviceTokens(TOKENS), memos, notifier });
}
const post = (
  app: ReturnType<typeof testApp>["app"],
  json: unknown,
  headers: Record<string, string> = PHONE,
) => call(app, { method: "POST", path: "/v1/notify", json, headers });

describe("POST /v1/notify", () => {
  it("announces the fixture request and answers the fixture response", async () => {
    const notifier = oneDelivery();
    const res = await post(appWithNotifier(notifier), fixture("notify.request.json"));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual(fixture("notify.response.json"));
    expect(notifier.announceCalls).toEqual([fixture("notify.request.json")]);
  });

  it("passes no key when the body has none", async () => {
    const notifier = fakeNotifier();
    await post(appWithNotifier(notifier), { title: "Done", body: "Build finished" });
    expect(notifier.announceCalls).toEqual([{ title: "Done", body: "Build finished" }]);
  });

  it("401s without a valid token and announces nothing", async () => {
    const notifier = fakeNotifier();
    const app = appWithNotifier(notifier);
    expect(
      (await call(app, { method: "POST", path: "/v1/notify", json: {}, headers: {} })).status,
    ).toBe(401);
    expect(
      (await post(app, { title: "a", body: "b" }, { authorization: "Bearer nope" })).status,
    ).toBe(401);
    expect(notifier.announceCalls).toEqual([]);
  });

  it("400s an empty body, an empty or too long text and a bad key; nothing is announced", async () => {
    const notifier = fakeNotifier();
    const app = appWithNotifier(notifier);
    for (const json of [
      {},
      { title: "", body: "b" },
      { title: "a", body: "" },
      { title: "x".repeat(101), body: "b" },
      { title: "a", body: "x".repeat(201) },
      { title: "a", body: "b", key: "" },
      { title: "a", body: "b", key: "x".repeat(65) },
      { title: "a", body: "b", key: "has space" },
    ]) {
      const res = await post(app, json);
      expect(res.status).toBe(400);
      expect(((await res.json()) as { error: string }).error).toBe("bad_request");
    }
    expect(notifier.announceCalls).toEqual([]);
  });

  it("accepts the length caps", async () => {
    const res = await post(appWithNotifier(fakeNotifier()), {
      title: "x".repeat(100),
      body: "y".repeat(200),
      key: "k".repeat(64),
    });
    expect(res.status).toBe(200);
  });

  it("503s without a notifier", async () => {
    const res = await post(appWithNotifier(undefined), { title: "a", body: "b" });
    expect(res.status).toBe(503);
    expect(((await res.json()) as { error: string }).error).toBe("unavailable");
  });
});
