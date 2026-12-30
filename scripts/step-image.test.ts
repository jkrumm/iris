import { describe, expect, it } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const read = (path: string) => readFileSync(join(import.meta.dir, "..", path), "utf8");
const image = read("docker/step/Dockerfile");
const arg = (name: string) => image.match(new RegExp(`^ARG ${name}=(\\S+)$`, "m"))?.[1];

describe("step image", () => {
  it("has the bun of packageManager", () => {
    const { packageManager } = JSON.parse(read("package.json")) as { packageManager: string };
    expect(`bun@${arg("BUN_VERSION")}`).toBe(packageManager);
  });

  it("has the ffmpeg that CI installs", () => {
    const ci = read(".github/workflows/check.yml");
    expect(ci).toContain(`/releases/download/${arg("FFMPEG_TAG")}\n`);
    expect(ci).toContain(`ARCHIVE=${arg("FFMPEG_ARCHIVE")}\n`);
  });
});
