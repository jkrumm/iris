import { describe, expect, it } from "bun:test";
import { SeverityNumber, SpanStatusCode } from "basalt-server/telemetry";
import { lifecycleConsole, log } from "./log.js";
import { recorded } from "./test-support.js";
import {
  getActiveSpan,
  recordSpan,
  spanWindow,
  traceIdFromMemoId,
  withRootSpan,
  withSpan,
} from "./trace.js";

const MEMO = "0189d4f1-2a3b-4c5d-8e9f-a0b1c2d3e4f5";

describe("traceIdFromMemoId", () => {
  it("returns the dash-stripped UUID as 32 lowercase hex", () => {
    expect(traceIdFromMemoId(MEMO.toUpperCase())).toBe("0189d4f12a3b4c5d8e9fa0b1c2d3e4f5");
  });

  it("falls back to a fresh random trace id for a non-UUID id", () => {
    const a = traceIdFromMemoId("-");
    expect(a).toMatch(/^[0-9a-f]{32}$/);
    expect(traceIdFromMemoId("-")).not.toBe(a);
  });
});

describe("spans", () => {
  it("parents concurrent children to the root on the memo's trace id", async () => {
    const { spans } = await recorded(() =>
      withRootSpan({ traceId: traceIdFromMemoId(MEMO), name: "memo" }, () =>
        Promise.all([
          withSpan("memo.a", {}, async () => {}),
          withSpan("memo.b", {}, async () => {}),
        ]),
      ),
    );
    const root = spans.find((s) => s.name === "memo");
    expect(root?.parentSpanId).toBeUndefined();
    expect(spans.map((s) => s.traceId)).toEqual(Array(3).fill(traceIdFromMemoId(MEMO)));
    expect(spans.filter((s) => s.parentSpanId === root?.spanId)).toHaveLength(2);
  });

  it("drops null and undefined attributes, on the span and through getActiveSpan", async () => {
    const { spans } = await recorded(() =>
      withSpan("job", { a: 1, b: null, c: undefined }, async () => {
        getActiveSpan().setAttributes({ d: "x", e: null });
      }),
    );
    expect(spans[0]?.attributes).toEqual({ a: 1, d: "x" });
    expect(spans[0]?.status.code).toBe(SpanStatusCode.UNSET);
  });

  it("marks a throw errored, records the exception and re-throws", async () => {
    const { spans } = await recorded(async () => {
      await expect(
        withSpan("boom", {}, async () => {
          throw new Error("kaboom");
        }),
      ).rejects.toThrow("kaboom");
    });
    expect(spans[0]?.status).toEqual({ code: SpanStatusCode.ERROR });
    expect(spans[0]?.attributes["error.type"]).toBe("Error");
    expect(spans[0]?.events[0]?.attributes["exception.message"]).toBe("kaboom");
  });

  it("gives the memo root span its status, with the message of a throw", async () => {
    const root = (fn: () => Promise<void>) =>
      withRootSpan({ traceId: traceIdFromMemoId(MEMO), name: "memo" }, fn);
    const { spans } = await recorded(async () => {
      await root(async () => {});
      await expect(
        root(async () => {
          throw new Error("kaboom");
        }),
      ).rejects.toThrow("kaboom");
    });
    expect(spans.map((s) => s.status)).toEqual([
      { code: SpanStatusCode.OK },
      { code: SpanStatusCode.ERROR, message: "kaboom" },
    ]);
  });

  it("records an ended span with its status", async () => {
    const { spans } = await recorded(async () => {
      recordSpan({ name: "GET /health", durationMs: 5, error: "HTTP 503" });
    });
    expect(spans[0]?.status).toEqual({ code: SpanStatusCode.ERROR, message: "HTTP 503" });
  });

  it("starts an ended span its duration before now, never after it", () => {
    expect(spanWindow(30, 1000)).toEqual({ startTime: 970, endTime: 1000 });
    expect(spanWindow(-5, 1000)).toEqual({ startTime: 1000, endTime: 1000 });
  });
});

describe("log", () => {
  it("emits the event as the body with its severity, inside the active span", async () => {
    const { spans, logs } = await recorded(async () => {
      await withSpan("job", {}, async () => log("worker.failed", { error: "x" }));
      log("worker.done");
    });
    const [inside, outside] = logs;
    expect(inside).toMatchObject({
      body: "worker.failed",
      severityNumber: SeverityNumber.ERROR,
      attributes: { error: "x" },
      traceId: spans[0]?.traceId,
      spanId: spans[0]?.spanId,
    });
    expect(outside?.traceId).toBeUndefined();
  });

  it("keeps the crash event names for what the lifecycle writes", async () => {
    const { logs } = await recorded(async () => {
      lifecycleConsole.error("uncaughtException: boom");
      lifecycleConsole.error("unhandledRejection: boom");
      lifecycleConsole.error('drain: step "work" failed: boom');
      lifecycleConsole.error('boot failed at "listener": boom');
      lifecycleConsole.log("SIGTERM: draining");
    });
    expect(logs.map((l) => [l.body, l.severityText])).toEqual([
      ["process.uncaughtException", "ERROR"],
      ["process.unhandledRejection", "ERROR"],
      ["shutdown.failed", "ERROR"],
      ["lifecycle.failed", "ERROR"],
      ["process.lifecycle", "INFO"],
    ]);
  });
});
