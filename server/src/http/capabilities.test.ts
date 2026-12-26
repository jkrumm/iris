import { describe, expect, it } from "bun:test";
import { Env } from "../env.js";
import { fakeLiveDoor } from "../ports/fakes.js";
import { call, PHONE, testApp } from "./test-support.js";

const capabilities = async (app: ReturnType<typeof testApp>["app"]) =>
  (await call(app, { path: "/v1/capabilities", headers: PHONE })).json();

describe("IRIS_CALLS", () => {
  it("is off unless it says on", () => {
    expect(Env.parse({}).IRIS_CALLS).toBe("off");
    expect(Env.parse({ IRIS_CALLS: "" }).IRIS_CALLS).toBe("off");
    expect(Env.parse({ IRIS_CALLS: "on" }).IRIS_CALLS).toBe("on");
    expect(Env.safeParse({ IRIS_CALLS: "yes" }).success).toBe(false);
  });
});

describe("GET /v1/capabilities", () => {
  it("offers no call while the switch is off or the door is unconfigured", async () => {
    expect(await capabilities(testApp({ callsOn: false }).app)).toEqual({ calls: false });
    expect(await capabilities(testApp({ live: false }).app)).toEqual({ calls: false });
  });

  it("offers a call with the switch on and the door configured", async () => {
    expect(await capabilities(testApp().app)).toEqual({ calls: true });
  });

  it("says the Console's address when one is configured", async () => {
    const { app } = testApp({ factoryConsoleUrl: "https://factory.example.com" });
    expect(await capabilities(app)).toEqual({
      calls: true,
      factory: "https://factory.example.com",
    });
  });

  it("refuses POST /v1/calls with 503 while off, without asking the door", async () => {
    const door = fakeLiveDoor();
    const { app } = testApp({ live: door, callsOn: false });
    const res = await call(app, {
      method: "POST",
      path: "/v1/calls",
      headers: PHONE,
      json: { offer: "v=0" },
    });
    expect(res.status).toBe(503);
    expect(await res.json()).toMatchObject({ error: "unavailable" });
    expect(door.created).toEqual([]);
  });
});
