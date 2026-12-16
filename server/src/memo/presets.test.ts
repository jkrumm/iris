import { describe, expect, it } from "bun:test";
import { Env } from "../env.js";
import { createPresets, parsePresets, requestOf } from "./presets.js";
import { TEST_PRESETS_JSON, testPresets } from "./test-support.js";

const preset = (over: Record<string, unknown> = {}) => ({
  id: "standard",
  label: "Standard",
  detail: "Everyday",
  default: true,
  ...over,
});

const problem = (value: unknown) => {
  try {
    parsePresets(typeof value === "string" ? value : JSON.stringify(value));
  } catch (err) {
    return err instanceof Error ? err.message : String(err);
  }
  return null;
};

describe("parsePresets", () => {
  it("is no presets for an unset or blank value", () => {
    expect(parsePresets(undefined)).toBeUndefined();
    expect(parsePresets("  ")).toBeUndefined();
  });

  it("reads the configured list in order", () => {
    expect(parsePresets(TEST_PRESETS_JSON)?.map((p) => p.id)).toEqual([
      "standard",
      "smart",
      "thorough",
    ]);
  });

  it("accepts a single preset that names nothing for Hermes", () => {
    expect(parsePresets(JSON.stringify([preset()]))).toHaveLength(1);
  });

  it.each([
    ["not JSON", "{oops", "is not valid JSON"],
    ["an empty list", [], "IRIS_MODEL_PRESETS is invalid"],
    ["a list that is not an array", { id: "x" }, "IRIS_MODEL_PRESETS is invalid"],
    [
      "six presets",
      Array.from({ length: 6 }, (_, i) => preset({ id: `p${i}`, default: i === 0, model: "m" })),
      "invalid",
    ],
    [
      "no default",
      [preset({ default: undefined })],
      'exactly one preset must set "default": true (found 0)',
    ],
    ["two defaults", [preset({ model: "m" }), preset({ id: "b", model: "m" })], "(found 2)"],
    [
      "a duplicate id",
      [preset({ model: "m" }), preset({ default: false, model: "m" })],
      'duplicate id "standard"',
    ],
    ["an id with capitals", [preset({ id: "Standard" })], "0.id"],
    ["a label over 20 characters", [preset({ label: "x".repeat(21) })], "0.label"],
    ["a detail over 60 characters", [preset({ detail: "x".repeat(61) })], "0.detail"],
    ["an empty label", [preset({ label: "" })], "0.label"],
    ["an unknown effort", [preset({ effort: "ultra" })], "0.effort"],
    ["an unknown key", [preset({ modle: "typo" })], "modle"],
    [
      "a list of several without a model",
      [preset(), preset({ id: "b", default: false, model: "m" })],
      "0.model",
    ],
  ])("refuses %s with a message that names the problem", (_name, value, expected) => {
    expect(problem(value)).toContain(expected);
  });
});

describe("Presets", () => {
  it("lists id, label, detail and default, never the provider, model or effort", () => {
    expect(testPresets().list()).toEqual([
      { id: "standard", label: "Standard", detail: "Fast, for everyday memos", default: true },
      { id: "smart", label: "Smart", detail: "A stronger model", default: false },
      {
        id: "thorough",
        label: "Thorough",
        detail: "The stronger model, thinking longer",
        default: false,
      },
    ]);
  });

  it("resolves a known id, none as the default, and an unknown id as the default with a flag", () => {
    const presets = testPresets();
    expect(presets.resolve("smart")).toMatchObject({ preset: { id: "smart" }, fellBack: false });
    expect(presets.resolve(undefined)).toMatchObject({
      preset: { id: "standard" },
      fellBack: false,
    });
    expect(presets.resolve(null)).toMatchObject({ preset: { id: "standard" }, fellBack: false });
    expect(presets.resolve("gone")).toMatchObject({ preset: { id: "standard" }, fellBack: true });
  });

  it("turns a preset into the request Hermes gets, with only what it names", () => {
    const presets = createPresets(parsePresets(JSON.stringify([preset({ effort: "low" })])) ?? []);
    expect(requestOf(presets.default)).toEqual({ effort: "low" });
    expect(requestOf(testPresets().resolve("smart").preset)).toEqual({
      provider: "gateway",
      model: "large-model",
      effort: "medium",
    });
  });
});

describe("IRIS_MODEL_PRESETS", () => {
  it("is parsed with the environment", () => {
    const result = Env.safeParse({ IRIS_MODEL_PRESETS: TEST_PRESETS_JSON });
    expect(result.data?.IRIS_MODEL_PRESETS?.map((p) => p.id)).toEqual([
      "standard",
      "smart",
      "thorough",
    ]);
  });

  it("is unset when empty, so a server without presets boots as before", () => {
    expect(Env.safeParse({ IRIS_MODEL_PRESETS: "" }).data?.IRIS_MODEL_PRESETS).toBeUndefined();
    expect(Env.safeParse({}).data?.IRIS_MODEL_PRESETS).toBeUndefined();
  });

  it("fails the boot with a clear message when invalid", () => {
    const result = Env.safeParse({
      IRIS_MODEL_PRESETS: JSON.stringify([preset({ default: false })]),
    });
    expect(result.success).toBe(false);
    expect(result.error?.issues[0]?.path).toEqual(["IRIS_MODEL_PRESETS"]);
    expect(result.error?.issues[0]?.message).toContain(
      "IRIS_MODEL_PRESETS is invalid: exactly one preset must set",
    );
    expect(Env.safeParse({ IRIS_MODEL_PRESETS: "{" }).error?.issues[0]?.message).toBe(
      "IRIS_MODEL_PRESETS is not valid JSON",
    );
  });
});
