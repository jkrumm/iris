import { describe, expect, it } from "bun:test";
import { severityFor } from "./log-format.js";

describe("severityFor", () => {
  it("maps .error and .failed events and the process-level handlers to error", () => {
    expect(severityFor("http.error")).toBe("error");
    expect(severityFor("shutdown.failed", { error: "boom" })).toBe("error");
    expect(severityFor("process.uncaughtException")).toBe("error");
    expect(severityFor("process.unhandledRejection")).toBe("error");
  });

  it("maps a truthy error field to warn, and everything else to info", () => {
    expect(severityFor("reply.store_failed", { error: "disk full" })).toBe("warn");
    expect(severityFor("reply.store_failed", { error: "" })).toBe("info");
    expect(severityFor("reply.sweep", { removed: 0 })).toBe("info");
  });
});
