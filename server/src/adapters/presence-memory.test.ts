import { describe, expect, it } from "bun:test";
import { PRESENCE_TTL_MS } from "../ports/presence.js";
import { createMemoryPresence } from "./presence-memory.js";

function setup() {
  let now = Date.parse("2026-01-01T12:00:00.000Z");
  const presence = createMemoryPresence({ clock: { now: () => new Date(now) } });
  return {
    presence,
    at: (ms: number) => new Date(now + ms),
    advance: (ms: number) => {
      now += ms;
    },
  };
}

describe("memory presence", () => {
  it("is active until the reported time, then not", () => {
    const { presence, at, advance } = setup();
    presence.set({ device: "macbook", activeUntil: at(4 * 60_000) });
    expect(presence.activeDevices()).toEqual(["macbook"]);
    advance(4 * 60_000);
    expect(presence.activeDevices()).toEqual([]);
  });

  it("caps a report at five minutes, whatever time it names", () => {
    const { presence, at, advance } = setup();
    presence.set({ device: "macbook", activeUntil: at(60 * 60_000) });
    advance(PRESENCE_TTL_MS - 1);
    expect(presence.activeDevices()).toEqual(["macbook"]);
    advance(1);
    expect(presence.activeDevices()).toEqual([]);
  });

  it("clears on null or a time already past", () => {
    const { presence, at } = setup();
    presence.set({ device: "macbook", activeUntil: at(60_000) });
    presence.set({ device: "macbook", activeUntil: null });
    expect(presence.activeDevices()).toEqual([]);
    presence.set({ device: "macbook", activeUntil: at(60_000) });
    presence.set({ device: "macbook", activeUntil: at(-1) });
    expect(presence.activeDevices()).toEqual([]);
  });
});
