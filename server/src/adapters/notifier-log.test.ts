import { describe, expect, it } from "bun:test";
import { seedMemo, testStore } from "../memo/test-support.js";
import { sampleAsk } from "../ask/test-support.js";
import { createLogNotifier } from "./notifier-log.js";

describe("log notifier", () => {
  it("logs the memo id, device, headline and detail only", async () => {
    const { store } = testStore();
    const memo = seedMemo(store, "acted", "iphone");
    const lines: { event: string; fields: Record<string, unknown> }[] = [];
    const notifier = createLogNotifier({
      logger: (event, fields) => lines.push({ event, fields: fields ?? {} }),
    });

    await notifier.notify({
      memo: { ...memo, transcript: "secret transcript text" },
      summary: { headline: "Milk", detail: "Buy milk tomorrow", spoken: "Remember the milk." },
    });

    expect(lines).toEqual([
      {
        event: "notify.log",
        fields: {
          memo_id: memo.id,
          device: "iphone",
          headline: "Milk",
          detail: "Buy milk tomorrow",
        },
      },
    ]);
  });

  it("logs a notice without its text and delivers nothing", async () => {
    const lines: { event: string; fields: Record<string, unknown> }[] = [];
    const notifier = createLogNotifier({
      logger: (event, fields) => lines.push({ event, fields: fields ?? {} }),
    });
    expect(await notifier.announce({ title: "secret title", body: "secret body" })).toEqual({
      delivered: 0,
    });
    expect(lines).toEqual([{ event: "notify.notice", fields: {} }]);
  });

  it("logs an ask by its id, badge and reminder flag, never its question", async () => {
    const lines: { event: string; fields: Record<string, unknown> }[] = [];
    const notifier = createLogNotifier({
      logger: (event, fields) => lines.push({ event, fields: fields ?? {} }),
    });
    const ask = sampleAsk({ id: "ask-42", request: { question: "Secret question?" } });
    expect(await notifier.askAlert({ ask, badge: 2, reminder: true })).toEqual({ delivered: 0 });
    expect(await notifier.askClosed({ id: "ask-42", badge: 1 })).toEqual({ delivered: 0 });
    expect(lines).toEqual([
      { event: "notify.ask", fields: { ask_id: "ask-42", badge: 2, reminder: true } },
      { event: "notify.ask_closed", fields: { ask_id: "ask-42", badge: 1 } },
    ]);
  });

  it("logs nothing for a phase change", async () => {
    const { store } = testStore();
    const lines: string[] = [];
    const notifier = createLogNotifier({ logger: (event) => lines.push(event) });
    await notifier.phase({ memo: seedMemo(store, "acted") });
    expect(lines).toEqual([]);
  });
});
