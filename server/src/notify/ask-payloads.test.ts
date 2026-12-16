import { describe, expect, it } from "bun:test";
import { sampleAsk } from "../ask/test-support.js";
import { MAX_PAYLOAD_BYTES, buildAskAlert, buildAskClosed } from "./payloads.js";

const TOPIC = "com.example.iris";
const bytes = (value: unknown) => new TextEncoder().encode(JSON.stringify(value)).byteLength;

describe("ask alert payload", () => {
  it("names the sender and the question, offers the options, and collapses on the ask", () => {
    const ask = sampleAsk({ id: "ask-42" });
    expect(buildAskAlert({ topic: TOPIC, ask, badge: 2 })).toEqual({
      headers: { topic: TOPIC, pushType: "alert", priority: 10, collapseId: "ask-42" },
      payload: {
        aps: {
          alert: { title: "builder", body: "Deploy the build to production?" },
          badge: 2,
          sound: "default",
          category: "ASK",
          "thread-id": "asks",
        },
        ask: {
          id: "ask-42",
          options: [
            { id: "deploy", label: "Deploy", destructive: false },
            { id: "wait", label: "Wait", destructive: false },
          ],
          text: "optional",
        },
      },
    });
  });

  it("stays under the push limit at the largest ask the schema allows, and keeps the question whole", () => {
    const wide = "\u{1F600}";
    const question = `${wide.repeat(159)}?`;
    const ask = sampleAsk({
      request: {
        from: wide.repeat(40),
        question,
        text: "required",
        options: [1, 2, 3, 4, 5].map((n) => ({
          id: `${n}`.padEnd(40, "x"),
          label: wide.repeat(40),
          detail: null,
          recommended: false,
          destructive: n === 5,
        })),
      },
    });
    const { payload } = buildAskAlert({ topic: TOPIC, ask, badge: 99 });
    expect(bytes(payload)).toBeLessThan(MAX_PAYLOAD_BYTES);
    expect((payload["aps"] as { alert: { body: string } }).alert.body).toBe(question);
  });
});

describe("ask closed payload", () => {
  it("is a silent background push that names the ask and sets the badge", () => {
    expect(buildAskClosed({ topic: TOPIC, id: "ask-42", badge: 0 })).toEqual({
      headers: { topic: TOPIC, pushType: "background", priority: 5 },
      payload: { aps: { "content-available": 1, badge: 0 }, askClosed: "ask-42" },
    });
  });
});
