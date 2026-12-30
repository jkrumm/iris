import { describe, expect, it } from "bun:test";
import { createApnsNotifier } from "../adapters/notifier-apns.js";
import { createSqliteDeviceStore } from "../adapters/sqlite-devices.js";
import { testStore } from "../memo/test-support.js";
import { createStepHandlers } from "../pipeline/steps.js";
import { fixedClock } from "../ports/clock.js";
import type { Delivery, Destination } from "../ports/destination.js";
import { fakeApnsTransport } from "../ports/fakes.js";
import { call, testApp } from "./test-support.js";

const ID = "0f8fad5b-d9cb-469f-a165-70867728950e";

/** A Hermes whose one turn runs until it is stopped. */
function stoppableHermes() {
  let finish: ((delivery: Delivery) => void) | undefined;
  const destination: Destination = {
    deliver: () => new Promise<Delivery>((resolve) => void (finish = resolve)),
    async stop() {
      if (!finish) return "not_running";
      finish({ ref: ID, replyText: "Half a", stopped: true });
      finish = undefined;
      return "stopping";
    },
  };
  return { destination, running: () => finish !== undefined };
}

describe("POST /v1/memos/:id/stop", () => {
  it("answers 202 while the turn runs and 409 after; the memo ends done, stopped and unannounced", async () => {
    const hermes = stoppableHermes();
    const { db, clock } = testStore();
    const devices = createSqliteDeviceStore({ db, clock });
    devices.registerDevice({
      device: "iphone",
      name: "Phone",
      platform: "ios",
      apnsToken: "a".repeat(64),
      apnsEnv: "production",
    });
    const transport = fakeApnsTransport();
    const notifier = createApnsNotifier({
      transport,
      devices,
      topic: "com.example.iris",
      clock: fixedClock("2026-01-01T12:00:00.000Z"),
    });
    const { app } = testApp({
      stopTurn: hermes.destination.stop,
      handlers: (store) =>
        createStepHandlers({
          store,
          audio: undefined as never,
          destination: hermes.destination,
          notifier,
        }),
    });
    const stop = (id = ID) => call(app, { method: "POST", path: `/v1/memos/${id}/stop` });

    await call(app, {
      method: "POST",
      path: "/v1/memos/text",
      json: { id: ID, mode: "auto", startedAt: "2026-01-01T12:00:00.000Z", text: "buy milk" },
    });
    while (!hermes.running()) await Bun.sleep(1);

    const stopped = await stop();
    expect(stopped.status).toBe(202);
    const result = await call(app, { path: `/v1/memos/${ID}/result?wait=5` });
    expect(await result.json()).toMatchObject({
      state: "notified",
      replyText: "Half a",
      stopped: true,
    });
    expect(transport.calls).toHaveLength(0);

    const again = await stop();
    expect(again.status).toBe(409);
    expect(await again.json()).toMatchObject({ error: "not_running" });
    expect((await stop("1f8fad5b-d9cb-469f-a165-70867728950e")).status).toBe(404);
  });
});
