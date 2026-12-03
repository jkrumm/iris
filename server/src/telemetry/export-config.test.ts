import { describe, expect, it } from "bun:test";
import { exportConfig } from "./export-config.js";

const ENDPOINT = "https://collector.example.com";

describe("exportConfig", () => {
  it("never exports under NODE_ENV=test, even with an endpoint in the environment", () => {
    const env = { NODE_ENV: "test", OTEL_EXPORTER_OTLP_ENDPOINT: ENDPOINT };
    expect(exportConfig(env).endpoint).toBeUndefined();
    expect(exportConfig({ ...env, NODE_ENV: "production" }).endpoint).toBe(ENDPOINT);
  });

  it("adds the authorization header, with its scheme when one is set", () => {
    const env = {
      OTEL_EXPORTER_OTLP_HEADERS: "x-team=iris",
      OTEL_EXPORTER_OTLP_AUTHORIZATION: "key",
    };
    expect(exportConfig(env).headers).toEqual({ "x-team": "iris", authorization: "key" });
    expect(exportConfig({ ...env, OTEL_EXPORTER_OTLP_AUTH_SCHEME: "Bearer" }).headers).toEqual({
      "x-team": "iris",
      authorization: "Bearer key",
    });
  });

  it("is empty without any of the variables", () => {
    expect(exportConfig({})).toEqual({ endpoint: undefined, headers: {} });
  });
});
