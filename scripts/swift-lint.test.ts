import { describe, expect, it } from "bun:test";

import { type Breach, fresh } from "./swift-lint";

const breach = (rule: string, text: string, file = "apple/A.swift"): Breach => ({
  rule,
  file,
  text,
});

describe("fresh", () => {
  it("lets a file that was too long change, and reports one that becomes too long", () => {
    const baseline = [breach("file_length", "}")];
    expect(fresh([breach("file_length", "// other last line")], baseline)).toEqual([]);
    const other = breach("file_length", "}", "apple/B.swift");
    expect(fresh([other], baseline)).toEqual([other]);
  });

  it("reports every alike line once there are more of them than the baseline holds", () => {
    const line = breach("silent_write", "  try? data.write(to: url)");
    expect(fresh([line], [line])).toEqual([]);
    expect(fresh([line, line], [line])).toEqual([line, line]);
  });
});
