import { describe, expect, it } from "bun:test";
import { TransientError } from "../ports/transient.js";
import { createFactoryChat } from "./factory-chat.js";

const answering = (status: number, body: unknown) => {
  const seen: { url: string; body: unknown; authorization: string | null }[] = [];
  const chat = createFactoryChat({
    url: "http://127.0.0.1:7793/",
    token: "caller-token",
    fetch: (async (url: string, init: RequestInit) => {
      seen.push({
        url,
        body: JSON.parse(init.body as string),
        authorization: new Headers(init.headers).get("authorization"),
      });
      return new Response(typeof body === "string" ? body : JSON.stringify(body), { status });
    }) as unknown as typeof fetch,
  });
  return { chat, seen };
};

const SAID = { thread: 7, title: "Names", n: 3, id: 40, url: "https://console.example/chats/7" };

describe("createFactoryChat", () => {
  it("names the memo and the chat, never its words", async () => {
    const { chat, seen } = answering(200, SAID);
    expect(await chat.say({ memoId: "m1", to: { chat: 7 } })).toEqual({
      number: 7,
      message: 3,
      title: "Names",
      url: SAID.url,
    });
    await chat.say({ memoId: "m2", to: { product: "iris" } });
    expect(seen).toEqual([
      {
        url: "http://127.0.0.1:7793/v1/threads/say",
        body: { to: { thread: 7 }, memo: "m1" },
        authorization: "Bearer caller-token",
      },
      {
        url: "http://127.0.0.1:7793/v1/threads/say",
        body: { to: { product: "iris", new: true }, memo: "m2" },
        authorization: "Bearer caller-token",
      },
    ]);
  });

  it("reads an answer without an address", async () => {
    const { chat } = answering(200, { thread: 7, title: "Names", n: 3 });
    expect(await chat.say({ memoId: "m1", to: { chat: 7 } })).not.toHaveProperty("url");
  });

  it.each([401, 403, 404, 409, 422])(
    "fails for good with the factory's words on %d",
    async (status) => {
      const { chat } = answering(status, { message: "the memo is older than a day" });
      const error = await chat.say({ memoId: "m1", to: { chat: 7 } }).catch((err: unknown) => err);
      expect(error).not.toBeInstanceOf(TransientError);
      expect(String(error)).toContain(`factory ${status}: the memo is older than a day`);
    },
  );

  it.each([
    [503, { message: "busy" }],
    [502, "<html>"],
    [200, "<html>"],
  ])("is worth another try on %d", async (status, body) => {
    const { chat } = answering(status, body);
    await expect(chat.say({ memoId: "m1", to: { chat: 7 } })).rejects.toBeInstanceOf(
      TransientError,
    );
  });

  it("is worth another try when the factory does not answer", async () => {
    const chat = createFactoryChat({
      url: "http://127.0.0.1:7793",
      token: "caller-token",
      fetch: (async () => {
        throw Object.assign(new Error("refused"), { code: "ECONNREFUSED" });
      }) as unknown as typeof fetch,
    });
    await expect(chat.say({ memoId: "m1", to: { chat: 7 } })).rejects.toBeInstanceOf(
      TransientError,
    );
  });
});
