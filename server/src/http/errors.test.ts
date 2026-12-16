import { describe, expect, it } from "bun:test";
import { Elysia, status } from "elysia";
import { MemoError } from "../memo/errors.js";
import { captureLogs } from "../memo/test-support.js";
import { httpErrors } from "./errors.js";

const app = new Elysia()
  .use(httpErrors(() => true))
  .get("/boom/:id", () => {
    throw new TypeError("secret detail");
  })
  .get("/denied", () => {
    throw status(401, "Unauthorized");
  })
  .get("/missing", () => {
    throw new MemoError("not_found", "no such memo");
  });

const get = (path: string) => app.handle(new Request(`http://iris.test${path}`));

describe("httpErrors unmapped errors", () => {
  it("answers Elysia's 500 and logs one http.error with class and route", async () => {
    const { result, lines } = await captureLogs(() => get("/boom/7"));
    expect(result.status).toBe(500);
    const errors = lines.filter((line) => line["event"] === "http.error");
    expect(errors).toHaveLength(1);
    expect(errors[0]).toMatchObject({
      error_type: "TypeError",
      route: "/boom/:id",
      aborted: false,
    });
    expect(JSON.stringify(errors[0])).not.toContain("secret detail");
  });

  it("logs nothing for the guard's 401 and keeps its answer", async () => {
    const { result, lines } = await captureLogs(() => get("/denied"));
    expect(result.status).toBe(401);
    expect(await result.text()).toBe("Unauthorized");
    expect(lines.filter((line) => line["event"] === "http.error")).toHaveLength(0);
  });

  it("logs nothing for a mapped MemoError and keeps its body", async () => {
    const { result, lines } = await captureLogs(() => get("/missing"));
    expect(result.status).toBe(404);
    expect(await result.json()).toEqual({ error: "not_found", message: "no such memo" });
    expect(lines.filter((line) => line["event"] === "http.error")).toHaveLength(0);
  });
});
