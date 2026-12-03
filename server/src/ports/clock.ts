export interface Clock {
  now(): Date;
}

export const systemClock: Clock = { now: () => new Date() };

export function fixedClock(at: Date | string): Clock {
  const fixed = new Date(at);
  return { now: () => new Date(fixed) };
}

/** Waits `ms`; injected so a retry's backoff costs a test no time. */
export type Sleep = (ms: number) => Promise<void>;

export const systemSleep: Sleep = (ms) => Bun.sleep(ms);
