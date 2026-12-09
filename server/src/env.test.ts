import { describe, expect, it } from "bun:test";
import { Env } from "./env.js";

describe.each(["AUDIO_DOOR_URL", "AGW_URL", "FACTORY_URL"] as const)("%s", (name) => {
  const parse = (value: string) => Env.safeParse({ [name]: value });

  it.each([
    "http://127.0.0.1:7792/v1",
    "http://localhost:7792/v1",
    "http://[::1]:7792/v1",
    "https://door.example.com/v1",
  ])("accepts %s", (url) => {
    const result = parse(url);
    expect(result.success).toBe(true);
    expect(result.data?.[name]).toBe(url);
  });

  it.each([
    "http://door.example.com/v1",
    "http://192.0.2.10:7792/v1",
    "http://127.0.0.1.example.com/v1",
  ])("refuses plain http to %s with a clear message", (url) => {
    const result = parse(url);
    expect(result.success).toBe(false);
    expect(result.error?.issues[0]?.message).toContain(`${name} must be https or a loopback host`);
  });

  it("refuses a value that is not a URL", () => {
    expect(parse("not a url").success).toBe(false);
  });

  it("treats an empty value as unset", () => {
    const result = parse("");
    expect(result.success).toBe(true);
    expect(result.data?.[name]).toBeUndefined();
  });
});

describe("FACTORY_CONSOLE_URL", () => {
  const parse = (value: string) => Env.safeParse({ FACTORY_CONSOLE_URL: value });

  it.each(["https://console.example.com", "http://127.0.0.1:7795"])("accepts %s", (url) => {
    expect(parse(url).data?.FACTORY_CONSOLE_URL).toBe(url);
  });

  it("refuses plain http to another host and a value that is not a URL", () => {
    const refused = parse("http://console.example.com");
    expect(refused.success).toBe(false);
    expect(refused.error?.issues[0]?.message).toContain("FACTORY_CONSOLE_URL must be https");
    expect(parse("not a url").success).toBe(false);
  });

  it("treats an empty value as unset", () => {
    expect(parse("").data?.FACTORY_CONSOLE_URL).toBeUndefined();
  });
});
