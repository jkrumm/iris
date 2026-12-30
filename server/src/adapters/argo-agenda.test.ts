import { describe, expect, it } from "bun:test";
import { chmod, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createArgoAgenda } from "./argo-agenda.js";

const event = (title: string, extra: object = {}) => ({
  title,
  start: "2026-03-10T08:00:00.000Z",
  end: "2026-03-10T09:00:00.000Z",
  isAllDay: false,
  isCancelled: false,
  ...extra,
});

const from = new Date("2026-03-09T00:00:00Z");

describe("argo agenda", () => {
  it("merges both calendars and leaves cancelled and declined ones out", async () => {
    const agenda = createArgoAgenda({
      run: async (args) =>
        JSON.stringify(
          args[0] === "m365"
            ? { data: [event("Work"), event("No", { response: "declined" })] }
            : [event("Private"), event("Gone", { isCancelled: true })],
        ),
    });
    const list = await agenda.read({ from, days: 4 });
    expect(list.map((a) => [a.title, a.calendar])).toEqual([
      ["Private", "personal"],
      ["Work", "work"],
    ]);
  });

  it("runs argo with its own token and none of the server's secrets", async () => {
    const dir = await mkdtemp(join(tmpdir(), "iris-argo-"));
    const fake = join(dir, "argo");
    // Titles the one event with the variables argo saw.
    await writeFile(
      fake,
      `#!/bin/sh
printf '[{"title":"%s|%s","start":"2026-03-10","end":"2026-03-11","isAllDay":true}]' "$ARGO_TOKEN" "$HERMES_TOKEN"
`,
    );
    await chmod(fake, 0o755);
    const saved = {
      PATH: Bun.env["PATH"],
      ARGO_TOKEN: Bun.env["ARGO_TOKEN"],
      HERMES_TOKEN: Bun.env["HERMES_TOKEN"],
    };
    Object.assign(Bun.env, {
      PATH: `${dir}:${saved.PATH}`,
      ARGO_TOKEN: "argo-token",
      HERMES_TOKEN: "server-secret",
    });
    try {
      const list = await createArgoAgenda().read({ from, days: 1 });
      expect(list.map((a) => a.title)).toEqual(["argo-token|", "argo-token|"]);
      await writeFile(fake, "#!/bin/sh\nexit 7\n");
      await expect(createArgoAgenda().read({ from, days: 1 })).rejects.toThrow("argo exited 7");
    } finally {
      for (const [key, value] of Object.entries(saved)) {
        if (value === undefined) delete Bun.env[key];
        else Bun.env[key] = value;
      }
      await rm(dir, { recursive: true, force: true });
    }
  });

  it("fails as a whole when one calendar cannot be read, and quotes none of its output", async () => {
    const agenda = createArgoAgenda({
      run: async (args) => (args[0] === "m365" ? "Secret meeting" : "[]"),
    });
    await expect(agenda.read({ from, days: 4 })).rejects.toThrow(
      "work calendar could not be read: not JSON",
    );
  });
});
