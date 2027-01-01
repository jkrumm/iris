import { describe, expect, it } from "bun:test";
import {
  createStepTracker,
  labelOf,
  parseToolLabels,
  scrub,
  STEP_DETAIL_MAX,
  STEPS_MAX,
} from "./step-label.js";

/** The start of each kind of token, kept apart from the rest so no test file holds a literal that looks like a real one. */
const PREFIX = {
  github: ["gh", "p_"].join(""),
  jwt: ["ey", "J"].join(""),
  pat: ["github", "_pat_"].join(""),
  slack: ["xo", "xb-"].join(""),
  aws: ["AK", "IA"].join(""),
};

const terminal = (command: string) =>
  labelOf({ raw: "terminal", tool: "terminal", args: { command } });

describe("a terminal command's label", () => {
  // Shapes of real calls, with the programs renamed: the program and its first subcommands, no cd, variables, flag values or paths.
  const shapes: [string, string][] = [
    [
      "cd ~ && FACTORY_CALLER=agent builder read flow --format json 2>&1 | head -c 20000",
      "builder read flow",
    ],
    [
      "cd ~/work/scratch && FACTORY_CALLER=agent builder issue show 7039 2>/dev/null | head -c 2500; echo; echo ---",
      "builder issue show",
    ],
    [
      "cd ~/work/scratch && python3 - <<'EOF'\nimport json\nprint(json.load(open('a.json')))\nEOF",
      "python3",
    ],
    ["home tv status upstairs 2>&1 | head -c 800", "home tv status"],
    ["ls ~/work | head -100; echo ---; builder read flow --format json", "ls"],
    [
      "S=~/work/scratch; mkdir -p $S; cd ~; FACTORY_CALLER=agent builder read flow --format json > $S/flow.json",
      "builder read flow",
    ],
    [
      "for i in 7678 7738 7644; do FACTORY_CALLER=agent builder issue show issue_$i 2>&1 | head -c 300; done",
      "builder issue show",
    ],
    ["timeout 20 /opt/homebrew/bin/tailscale ping --c 2 --timeout 5s peer", "tailscale ping"],
    ['sed -n 66,100p ~/.ssh/config; echo "---ping"', "sed"],
    [
      "cd ~ && npm view some-package versions --json 2>/dev/null | tail -5",
      "npm view some-package",
    ],
    ["reports mail list --unread --format json", "reports mail list"],
    ["git -C ~/repo log --oneline -5", "git"],
    ["gh pr view 12 --json state,title", "gh pr view"],
    [
      '(builder read flow --repo home --format json 2>&1 | head -c 4000); echo "---DONE"',
      "builder read flow",
    ],
    [
      "/usr/local/bin/builder read done --from 2026-12-16T00:00:00 --format json",
      "builder read done",
    ],
    ["cd ~/work", "cd"],
    ["env LANG=C bash -lc 'builder read flow'", "bash"],
  ];
  for (const [command, label] of shapes) {
    it(`names ${JSON.stringify(command.slice(0, 48))} as ${JSON.stringify(label)}`, () => {
      expect(terminal(command)).toEqual({ title: label });
    });
  }

  it("falls back to the tool's name when no command can be named", () => {
    for (const command of ["", "   ", '"$BIN" run', "$(which thing) now", "<<EOF"]) {
      expect(terminal(command)).toEqual({ title: "Terminal" });
    }
  });

  it("reads a call without arguments from Hermes's preview", () => {
    expect(
      labelOf({ raw: "terminal", tool: "terminal", args: null, preview: "reports mail list -n 5" }),
    ).toEqual({
      title: "reports mail list",
    });
  });

  it("never lets a number, an id or a key pass for a subcommand", () => {
    expect(terminal("builder issue show 7039")).toEqual({ title: "builder issue show" });
    expect(terminal("builder show issue_01a26f7e")).toEqual({ title: "builder show" });
    expect(terminal("vault login sk-proj-abcdefghijklmnop")).toEqual({
      title: "vault login [redacted]",
    });
    expect(terminal(`vault login ${PREFIX.github}abcdefghijklmnopqrstuvwxyz0123`)).toEqual({
      title: "vault login",
    });
  });

  it("holds a command with a secret to its program, with nothing of the secret in it", () => {
    for (const command of [
      'curl -H "Authorization: Bearer abcdefghijklmnop" https://api.example.com/v1',
      "API_TOKEN=abcdef1234567890 deploy --token abcdef1234567890",
      'psql "postgres://admin:hunter2@db.example.com/app"',
    ]) {
      const { title, detail } = terminal(command);
      expect(JSON.stringify([title, detail])).not.toMatch(/abcdef|hunter2|Bearer/);
    }
  });
});

describe("the other tools", () => {
  it("web search: the query is the detail", () => {
    expect(
      labelOf({ raw: "web_search", tool: "web_search", args: { query: "swift 6.4 release date" } }),
    ).toEqual({
      title: "Web search",
      detail: "swift 6.4 release date",
    });
  });

  it("a page: its host, without credentials, path or query", () => {
    expect(
      labelOf({
        raw: "web_extract",
        tool: "web_extract",
        args: {
          urls: [
            "https://user:pw@docs.example.com/a/b?token=abc#c",
            "docs.example.com/x",
            "https://example.org",
          ],
        },
      }),
    ).toEqual({ title: "Read page", detail: "docs.example.com, example.org" });
    expect(
      labelOf({ raw: "web_extract", tool: "web_extract", args: { urls: "not a url" } }),
    ).toEqual({
      title: "Read page",
    });
  });

  it("a skill: its name, never the file", () => {
    expect(
      labelOf({
        raw: "skill_view",
        tool: "capture",
        args: { name: "capture", file_path: "/secret/path.md" },
      }),
    ).toEqual({ title: "Read skill", detail: "capture" });
  });

  it("anything else: the tool's name in words", () => {
    expect(
      labelOf({ raw: "execute_code", tool: "execute_code", args: { code: "print(1)" } }),
    ).toEqual({
      title: "Execute code",
    });
    expect(
      labelOf({ raw: "search_files", tool: "search_files", args: { path: "/a/b", pattern: "x" } }),
    ).toEqual({
      title: "Search files",
    });
    expect(labelOf({ raw: "x", tool: "browser-exec.run" })).toEqual({ title: "Browser exec run" });
  });

  it("cuts a detail to 80 characters", () => {
    const { detail } = labelOf({
      raw: "web_search",
      tool: "web_search",
      args: { query: "word ".repeat(60) },
    });
    expect(Array.from(detail ?? "")).toHaveLength(STEP_DETAIL_MAX);
    expect(detail?.endsWith("…")).toBe(true);
  });
});

describe("configured labels", () => {
  const rules = parseToolLabels(
    JSON.stringify([
      { tool: "terminal", match: "reports mail", title: "Liest deine Mails" },
      { tool: "terminal", match: "reports", title: "Fragt die Berichte ab" },
      { tool: "web_search", title: "Sucht im Web" },
      { tool: "execute_code", title: "Rechnet" },
    ]),
  );
  const call = (command: string) =>
    labelOf({ raw: "terminal", tool: "terminal", args: { command } }, rules);

  it("takes the first rule that matches, word-wise, and keeps the command as detail", () => {
    expect(call("reports mail list")).toEqual({
      title: "Liest deine Mails",
      detail: "reports mail list",
    });
    expect(call("reports mail")).toEqual({ title: "Liest deine Mails", detail: "reports mail" });
    expect(call("reports calendar today")).toEqual({
      title: "Fragt die Berichte ab",
      detail: "reports calendar today",
    });
    // "reportsx" is another program, not "reports" with more letters.
    expect(call("reportsx mail list")).toEqual({ title: "reportsx mail list" });
  });

  it("a rule without match takes every call of its tool and keeps the detail it had", () => {
    expect(
      labelOf({ raw: "web_search", tool: "web_search", args: { query: "weather" } }, rules),
    ).toEqual({
      title: "Sucht im Web",
      detail: "weather",
    });
    expect(labelOf({ raw: "execute_code", tool: "execute_code" }, rules)).toEqual({
      title: "Rechnet",
    });
  });

  it("a rule with match needs a call with a subject", () => {
    expect(labelOf({ raw: "terminal", tool: "terminal", args: {} }, rules)).toEqual({
      title: "Terminal",
    });
  });

  it("is optional, and a bad value is named", () => {
    expect(parseToolLabels(undefined)).toEqual([]);
    expect(parseToolLabels("  ")).toEqual([]);
    expect(() => parseToolLabels("{")).toThrow("IRIS_TOOL_LABELS is not JSON");
    expect(() => parseToolLabels('[{"tool":"terminal"}]')).toThrow(/IRIS_TOOL_LABELS: 0\.title/);
    expect(() => parseToolLabels('{"tool":"terminal","title":"x"}')).toThrow(/IRIS_TOOL_LABELS/);
  });
});

describe("IRIS_TOOL_LABELS", () => {
  it("is parsed with the environment, and unset or empty is no rules", async () => {
    const { Env } = await import("../env.js");
    const json = JSON.stringify([
      { tool: "terminal", match: "reports mail", title: "Liest deine Mails" },
    ]);
    expect(Env.safeParse({ IRIS_TOOL_LABELS: json }).data?.IRIS_TOOL_LABELS).toEqual([
      { tool: "terminal", match: "reports mail", title: "Liest deine Mails" },
    ]);
    expect(Env.safeParse({ IRIS_TOOL_LABELS: "" }).data?.IRIS_TOOL_LABELS).toEqual([]);
    expect(Env.safeParse({}).data?.IRIS_TOOL_LABELS).toEqual([]);
  });

  it("a bad value fails the boot and says why", async () => {
    const { Env } = await import("../env.js");
    const result = Env.safeParse({ IRIS_TOOL_LABELS: '[{"tool":"terminal"}]' });
    expect(result.success).toBe(false);
    expect(JSON.stringify(result.error?.issues)).toContain("IRIS_TOOL_LABELS: 0.title");
  });
});

describe("scrub", () => {
  it("replaces what looks like a token, key, password or Authorization value", () => {
    for (const text of [
      "Authorization: Bearer abcdefgh12345678",
      `bearer ${PREFIX.jwt}hbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.sig`,
      "token=abc123",
      "API_KEY: abc123",
      "password = hunter2",
      "sk-proj-abcdefghijklmnop",
      `${PREFIX.github}abcdefghijklmnopqrstuvwxyz0123456789`,
      `${PREFIX.pat}11ABCDEFG0abcdefghijklmnop`,
      `${PREFIX.slack}123456789012-abcdef`,
      `${PREFIX.aws}ABCDEFGHIJKLMNOP`,
      "op://vault/item/field",
      "https://user:pw@host.example.com/x",
      "https://host.example.com/x?api_key=abc&y=1",
      "0123456789abcdef0123456789abcdef0123",
      "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3",
    ]) {
      expect(scrub(`see ${text} now`)).toContain("[redacted]");
    }
  });

  it("redacts after Basic only what looks like a credential", () => {
    expect(scrub("see Basic dXNlcjpwYXNz now")).toBe("see [redacted] now");
    for (const word of ["abcdefgh1234", "abcdefgh+ijk", "abcd/efghijk", "abcdefghij=="]) {
      expect(scrub(`BASIC ${word}`)).toBe("[redacted]");
    }
  });

  it("keeps the word after an Authorization header's credential", () => {
    expect(scrub("Authorization: Basic dXNlcjpwYXNz then restart")).toBe("[redacted] then restart");
  });

  it("redacts a scheme's value when the scheme is not the first word", () => {
    for (const scheme of ["Basic", "Bearer"]) {
      for (const text of [
        `authorization === "${scheme} dXNlcjpwYXNz")`,
        `authorization == "${scheme} dXNlcjpwYXNz")`,
        `Authorization: use ${scheme} dXNlcjpwYXNz`,
      ]) {
        expect(scrub(`if ${text}`)).toBe("if [redacted]");
      }
    }
  });

  it("redacts a long Basic value whole", () => {
    expect(scrub("Basic Ab.abcdefghijklmnopqrstuvwx12 now")).toBe("[redacted] now");
  });

  it("leaves ordinary words alone", () => {
    for (const text of [
      "Basic authentication with nginx",
      "basic configuration",
      "builder read flow",
      "how does api key rotation work",
      "swift 6.4 release date",
      "docs.example.com",
      "a-very-long-hyphenated-slug-without-any-digits-in-it",
    ]) {
      expect(scrub(text)).toBe(text);
    }
  });
});

describe("the step tracker", () => {
  const call = (tool: string, command = "builder read flow") => ({
    raw: tool,
    call: { raw: tool, tool, args: { command } },
  });
  const clock = () => {
    let t = 0;
    return { now: () => t, advance: (ms: number) => (t += ms) };
  };

  it("times a step from its start to its end and numbers steps from 1", () => {
    const c = clock();
    const tracker = createStepTracker({ now: c.now });
    expect(tracker.start(call("terminal"))).toEqual({
      step: 1,
      tool: "terminal",
      state: "started",
      title: "builder read flow",
    });
    c.advance(250);
    expect(tracker.end({ raw: "terminal", failed: false })).toEqual({
      step: 1,
      tool: "terminal",
      state: "done",
      title: "builder read flow",
      ms: 250,
    });
    expect(tracker.start(call("terminal"))?.step).toBe(2);
  });

  it("an end with no open step is nothing, and the ghost of a skipped start takes its own end", () => {
    const tracker = createStepTracker();
    expect(tracker.end({ raw: "terminal", failed: false })).toBeNull();
    expect(tracker.start({ raw: "skill_view", call: null })).toBeNull();
    tracker.start({
      raw: "skill_view",
      call: { raw: "skill_view", tool: "capture", args: { name: "capture" } },
    });
    expect(tracker.end({ raw: "skill_view", failed: false })).toBeNull();
    expect(tracker.end({ raw: "skill_view", failed: false })).toMatchObject({
      step: 1,
      tool: "capture",
      state: "done",
    });
  });

  it("returns copies: a step handed out does not change later", () => {
    const tracker = createStepTracker();
    const first = tracker.start(call("terminal"));
    tracker.end({ raw: "terminal", failed: true });
    expect(first?.state).toBe("started");
    expect(tracker.steps()[0]?.state).toBe("failed");
  });

  it("stores the first ${STEPS_MAX} steps", () => {
    const tracker = createStepTracker();
    for (let i = 0; i < STEPS_MAX + 15; i++) tracker.comment(`line ${i}`);
    const steps = tracker.steps();
    expect(steps).toHaveLength(STEPS_MAX);
    expect(steps.at(-1)?.step).toBe(STEPS_MAX);
  });

  it("a blank line is no step", () => {
    const tracker = createStepTracker();
    expect(tracker.comment(" \n ")).toBeNull();
    expect(tracker.steps()).toEqual([]);
  });
});
