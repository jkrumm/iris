import { describe, expect, test } from "bun:test";
import type { DeliveryProgress } from "./destination.js";
import { fakeDestination, scriptedDestination } from "./fakes.js";

const FENCE =
  '```iris-ask\n{"question":"Send it?","options":[{"id":"y","label":"Yes"},{"id":"n","label":"No"}]}\n```';

describe("scriptedDestination", () => {
  const make = () => {
    const inner = fakeDestination({ sessionPerMemo: true, result: { replyText: "inner reply" } });
    return { inner, destination: scriptedDestination(inner) };
  };

  test("an ordinary transcript goes to the inner destination untouched", async () => {
    const { inner, destination } = make();
    const delivery = await destination.deliver({
      memoId: "m1",
      transcript: "hello",
      mode: "hermes",
    });
    expect(delivery.replyText).toBe("inner reply");
    expect(inner.calls).toHaveLength(1);
  });

  test("a transcript that opens with an iris-ask fence is answered with that fence", async () => {
    const { destination } = make();
    const progress: DeliveryProgress[] = [];
    const delivery = await destination.deliver({
      memoId: "m1",
      transcript: FENCE,
      mode: "hermes",
      onProgress: (p) => progress.push(p),
    });
    expect(delivery.replyText).toContain(FENCE);
    expect(delivery.ref).toBe("m1");
    expect(progress).toEqual([{ type: "text", delta: delivery.replyText }]);
  });

  test("the turn that continues a scripted conversation confirms what it was told", async () => {
    const { destination } = make();
    await destination.deliver({ memoId: "m1", transcript: FENCE, mode: "hermes" });
    const next = await destination.deliver({
      memoId: "m2",
      transcript: "Yes\nWith Anna in copy.",
      mode: "hermes",
      threadId: "m1",
    });
    expect(next.replyText).toContain("Understood: Yes \u2014 With Anna in copy.");
  });

  test("a continuation of any other conversation is not scripted", async () => {
    const { destination } = make();
    const next = await destination.deliver({
      memoId: "m2",
      transcript: "Yes",
      mode: "hermes",
      threadId: "other",
    });
    expect(next.replyText).toBe("inner reply");
  });
});
