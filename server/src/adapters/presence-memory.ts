import type { Clock } from "../ports/clock.js";
import { PRESENCE_TTL_MS, type MacPresence } from "../ports/presence.js";

/** Presence held in memory; a report older than `PRESENCE_TTL_MS` or past its own `activeUntil` no longer counts. */
export function createMemoryPresence(params: { clock: Clock }): MacPresence {
  const { clock } = params;
  const until = new Map<string, number>();
  return {
    set({ device, activeUntil }) {
      const now = clock.now().getTime();
      const ends =
        activeUntil === null ? 0 : Math.min(activeUntil.getTime(), now + PRESENCE_TTL_MS);
      if (ends <= now) until.delete(device);
      else until.set(device, ends);
    },
    activeDevices() {
      const now = clock.now().getTime();
      const active: string[] = [];
      for (const [device, ends] of until) {
        if (ends > now) active.push(device);
        else until.delete(device);
      }
      return active;
    },
  };
}
