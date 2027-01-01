import { describe, expect, it } from "bun:test";
import type { PinView } from "../pin/pin.js";
import {
  callHeadline,
  callInstructions,
  languageOf,
  messagesContext,
  PIN_CONTEXT_MAX_BYTES,
  pinsContext,
  plainContent,
  reasonOf,
  resultCommentary,
  sessionInstructions,
  spokenPart,
  taskPreface,
  taskText,
  onlyFillers,
  unfinished,
} from "./call.js";

const NOW = new Date("2026-12-19T12:00:00.000Z");

const pin = (
  over: Partial<PinView> & { title?: string; content?: PinView["request"]["content"] } = {},
): PinView => ({
  key: over.key ?? "k",
  request: {
    title: over.title ?? "Heute",
    from: "script",
    summary: "Zwei Termine",
    tone: null,
    content: over.content ?? { format: "markdown", content: "# Termine\n- **10:00** Zahnarzt" },
    staleAfter: null,
  },
  createdAt: "2026-12-19T11:00:00.000Z",
  updatedAt: over.updatedAt ?? "2026-12-19T11:00:00.000Z",
  checkedAt: over.checkedAt ?? "2026-12-19T11:55:00.000Z",
  stale: over.stale ?? false,
});

describe("unfinished", () => {
  it("holds a task that ends on a word that asks for more, also without punctuation", () => {
    expect(unfinished("Schau erst mal bitte jetzt in die Software Factory, was")).toBe(true);
    expect(unfinished("Schau in die Fabrik, was denn")).toBe(true);
    expect(unfinished("Schau in die Fabrik und")).toBe(true);
  });

  it("does not hold a whole question that has no question mark", () => {
    expect(unfinished("Was steht heute in meinem Kalender")).toBe(false);
    expect(unfinished("Was steht heute an")).toBe(false);
  });
});

describe("onlyFillers", () => {
  it("is a turn of sounds and connectives, whatever punctuation it carries", () => {
    for (const turn of ["Ähm", "Und, ähm …", "also dann", "um, and"]) {
      expect(onlyFillers(turn)).toBe(true);
    }
    for (const turn of ["Ja", "Und die Mails?", "ähm nein", ""]) {
      expect(onlyFillers(turn)).toBe(false);
    }
    expect(unfinished("Schau in die Fabrik, ähm.")).toBe(true);
  });
});

describe("languageOf", () => {
  it("is English when the device says so, German otherwise", () => {
    expect(languageOf("en")).toBe("en");
    expect(languageOf("EN-gb")).toBe("en");
    expect(languageOf("de-DE")).toBe("de");
    expect(languageOf("fr")).toBe("de");
    expect(languageOf(undefined)).toBe("de");
  });
});

describe("pinsContext", () => {
  it("names each pin with its age as plain text, newest change first", () => {
    const text = pinsContext({
      pins: [
        pin({ key: "a", title: "Alt", updatedAt: "2026-12-19T08:00:00.000Z" }),
        pin({ key: "b", title: "Neu", updatedAt: "2026-12-19T11:00:00.000Z", stale: true }),
      ],
      now: NOW,
      language: "de",
    });

    expect(text.indexOf("### Neu (vor 5 Min., veraltet)")).toBeGreaterThan(0);
    expect(text.indexOf("### Neu")).toBeLessThan(text.indexOf("### Alt"));
    expect(text).toContain("Zwei Termine");
    expect(text).toContain("10:00 Zahnarzt");
    expect(text).not.toContain("**");
    expect(text).not.toContain("# Termine");
  });

  it("is empty without pins and never over 6 KB", () => {
    expect(pinsContext({ pins: [], now: NOW, language: "en" })).toBe("");
    const big = Array.from({ length: 15 }, (_, i) =>
      pin({
        key: String(i),
        title: `Pin ${i}`,
        content: { format: "markdown", content: `Zeile ümlaut ${"x".repeat(900)}\n`.repeat(8) },
      }),
    );
    const text = pinsContext({ pins: big, now: NOW, language: "de" });

    expect(Buffer.byteLength(text)).toBeLessThanOrEqual(PIN_CONTEXT_MAX_BYTES);
    expect(text).toContain("### Pin");
  });
});

describe("plainContent", () => {
  it("reads a spec as its words and figures, and html without markup", () => {
    expect(
      plainContent({
        type: "stat",
        tone: "success",
        items: [
          { label: "Offen", value: 3 },
          { label: "Fertig", value: "12" },
        ],
      }),
    ).toBe("Offen: 3\nFertig: 12");
    expect(
      plainContent({
        type: "table",
        columns: ["A", "B"],
        rows: [
          ["x", 1],
          ["y", 2],
        ],
      }),
    ).toBe("A | B\nx | 1\ny | 2");
    expect(
      plainContent({ format: "html", content: "<style>p{}</style><h1>Hallo</h1><p>Welt</p>" }),
    ).toBe("Hallo Welt");
  });
});

describe("messagesContext and taskPreface", () => {
  it("keeps the last ten messages with who said them, and the last six exchanges of a call", () => {
    const messages = Array.from({ length: 12 }, (_, i) => ({
      memoId: "m",
      role: i % 2 === 0 ? ("user" as const) : ("assistant" as const),
      content: `Nachricht ${i}`,
      createdAt: "2026-12-19T10:00:00.000Z",
    }));
    const text = messagesContext(messages, "de");

    expect(text).not.toContain("Nachricht 1\n");
    expect(text).toContain("Er: Nachricht 2");
    expect(text).toContain("Hermes: Nachricht 11");
    expect(
      text.split("\n").filter((line) => line.startsWith("Er:") || line.startsWith("Hermes:")),
    ).toHaveLength(10);
    expect(messagesContext([], "de")).toBe("");

    const exchanges = Array.from({ length: 8 }, (_, i) => ({
      role: i % 2 === 0 ? ("owner" as const) : ("voice" as const),
      content: `Satz ${i}`,
    }));
    const preface = taskPreface(exchanges, "en") ?? "";
    expect(preface).toContain("## The phone call so far");
    expect(preface).not.toContain("Satz 1\n");
    expect(preface).toContain("He: Satz 2");
    expect(preface).toContain("You: Satz 7");
    expect(preface.endsWith("## The task")).toBe(true);
    expect(taskPreface([], "de")).toBeNull();
  });

  it("puts the instructions first and leaves out what is empty", () => {
    expect(sessionInstructions({ language: "de", pins: "", messages: "" })).toBe(
      callInstructions("de"),
    );
    expect(sessionInstructions({ language: "en", pins: "PINS", messages: "MSGS" })).toBe(
      `${callInstructions("en")}\n\nPINS\n\nMSGS`,
    );
  });
});

describe("spokenPart and resultCommentary", () => {
  const fence = '```iris-show\n{"type":"stat","items":[]}\n```';

  it("takes what comes before the first fence and notes that more is in the conversation", () => {
    expect(spokenPart(`Zwölf fertig.\n\n${fence}`)).toEqual({
      spoken: "Zwölf fertig.",
      more: true,
    });
    expect(spokenPart("Nur Text.\nZweite Zeile.")).toEqual({
      spoken: "Nur Text. Zweite Zeile.",
      more: false,
    });
    expect(spokenPart(fence)).toEqual({ spoken: "", more: true });
    expect(resultCommentary(`Zwölf fertig.\n\n${fence}`, "de")).toContain(
      "Zwölf fertig. Mehr steht jetzt im Gespräch",
    );
    expect(resultCommentary(fence, "en")).toBe(
      "More is now in the conversation. Mention it briefly and do not read it out.",
    );
    expect(resultCommentary("", "de")).toBe("Erledigt.");
    expect(resultCommentary("x".repeat(5000), "de").length).toBeLessThanOrEqual(1200);
  });
});

describe("callHeadline, taskText and reasonOf", () => {
  it("says the length as minutes and seconds, and that a call runs", () => {
    expect(callHeadline("de", null)).toBe("Anruf läuft");
    expect(callHeadline("de", 135)).toBe("Anruf, 2:15 Min.");
    expect(callHeadline("en", 59.6)).toBe("Call, 1:00");
    expect(callHeadline("en", null)).toBe("Call in progress");
  });

  it("cuts a task and maps the door's reasons", () => {
    expect(taskText("  a   b \n c ")).toBe("a b c");
    expect(taskText("x".repeat(3000)).length).toBeLessThanOrEqual(2000);
    const long = `${"word ".repeat(500)}last words`;
    expect(taskText(long)).toMatch(/^… word (word )*last words$/);
    expect(taskText(long).length).toBeLessThanOrEqual(2000);
    expect(reasonOf("idle")).toBe("idle");
    expect(reasonOf("client-gone")).toBe("sideband_lost");
    expect(reasonOf("new-reason")).toBe("error");
    expect(reasonOf(undefined)).toBe("error");
  });
});
