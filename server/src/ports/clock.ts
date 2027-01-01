export interface Clock {
  now(): Date;
}

export const systemClock: Clock = { now: () => new Date() };

export function fixedClock(at: Date | string): Clock {
  const fixed = new Date(at);
  return { now: () => new Date(fixed) };
}

/** Monotonic time and one-shot waits; injected so a test steps a wait by hand instead of racing the host's load. */
export interface Timer {
  /** Milliseconds from an arbitrary start, as `performance.now()`. */
  now(): number;
  /** Runs `fn` once in `ms`; the returned function cancels it. */
  after(ms: number, fn: () => void): () => void;
}

export const systemTimer: Timer = {
  now: () => performance.now(),
  after: (ms, fn) => {
    const timer = setTimeout(fn, ms);
    return () => clearTimeout(timer);
  },
};

/** Waits `ms`; injected so a retry's backoff costs a test no time. */
export type Sleep = (ms: number) => Promise<void>;

export const systemSleep: Sleep = (ms) => Bun.sleep(ms);
