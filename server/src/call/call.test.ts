import { describe, expect, it } from "bun:test";
import type { PinView } from "../pin/pin.js";
import {
  callHeadline,
  callInstructions,
  languageOf,
  messagesContext,
  PIN_CONTEXT_MAX_BYTES,
  cardsInstructions,
  cardsRefresh,
  freshCards,
  plainContent,
  reasonOf,
  resultCommentary,
  sessionInstructions,
  spokenPart,
  taskPreface,
  taskText,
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

describe("languageOf", () => {
  it("is English when the device says so, German otherwise", () => {
    expect(languageOf("en")).toBe("en");
    expect(languageOf("EN-gb")).toBe("en");
    expect(languageOf("de-DE")).toBe("de");
    expect(languageOf("fr")).toBe("de");
    expect(languageOf(undefined)).toBe("de");
  });
});

describe("freshCards", () => {
  it("names each fresh card with the time it was read, newest change first, as plain text", () => {
    const cards = freshCards({
      pins: [
        pin({ key: "a", title: "Alt", updatedAt: "2026-12-19T08:00:00.000Z" }),
        pin({ key: "b", title: "Neu", updatedAt: "2026-12-19T11:00:00.000Z" }),
      ],
      now: NOW,
      language: "de",
    });

    expect(cards.titles).toEqual(["Neu", "Alt"]);
    expect(cards.text.startsWith("### Neu (Stand ")).toBe(true);
    expect(cards.text).toContain("Zwei Termine");
    expect(cards.text).toContain("10:00 Zahnarzt");
    expect(cards.text).not.toContain("**");
    expect(cards.text).not.toContain("# Termine");
  });

  it("leaves out a card that is stale or was checked more than 20 minutes ago", () => {
    const cards = freshCards({
      pins: [
        pin({ key: "stale", title: "Veraltet", stale: true }),
        pin({ key: "old", title: "Zu alt", checkedAt: "2026-12-19T11:39:59.000Z" }),
        pin({ key: "edge", title: "Grenze", checkedAt: "2026-12-19T11:40:00.000Z" }),
      ],
      now: NOW,
      language: "de",
    });

    expect(cards.titles).toEqual(["Grenze"]);
    expect(cards.text).not.toContain("Zu alt");
  });

  it("is empty without a fresh card and never over 6 KB with its heading", () => {
    expect(cardsInstructions(freshCards({ pins: [], now: NOW, language: "en" }), "en")).toBe("");
    const big = Array.from({ length: 15 }, (_, i) =>
      pin({
        key: String(i),
        title: `Pin ${i}`,
        content: { format: "markdown", content: `Zeile ümlaut ${"x".repeat(900)}\n`.repeat(8) },
      }),
    );
    const text = cardsInstructions(freshCards({ pins: big, now: NOW, language: "de" }), "de");

    expect(Buffer.byteLength(text)).toBeLessThanOrEqual(PIN_CONTEXT_MAX_BYTES);
    expect(text).toContain("### Pin");
  });
});

describe("cardsRefresh", () => {
  it("sends nothing while the fresh cards are unchanged", () => {
    const pins = [pin({ key: "a", title: "Heute" })];
    const sent = freshCards({ pins, now: NOW, language: "de" });

    expect(cardsRefresh({ pins, now: NOW, language: "de", sent })).toBeNull();
  });

  it("sends a changed card, and names a card that is no longer fresh", () => {
    const sent = freshCards({
      pins: [pin({ key: "a", title: "Heute" }), pin({ key: "b", title: "Mail" })],
      now: NOW,
      language: "de",
    });
    const update = cardsRefresh({
      pins: [
        pin({
          key: "a",
          title: "Heute",
          content: { format: "markdown", content: "- 14:00 Steuerberater" },
        }),
      ],
      now: NOW,
      language: "de",
      sent,
    });

    expect(update?.message).toContain("14:00 Steuerberater");
    expect(update?.message).toContain("Nicht mehr frisch: Mail.");
    expect(update?.message).not.toContain("Zahnarzt");
  });

  it("before the refresh time names only a card that stopped being fresh", () => {
    const sent = freshCards({
      pins: [pin({ key: "a", title: "Heute" }), pin({ key: "b", title: "Mail" })],
      now: NOW,
      language: "de",
    });
    const changed = cardsRefresh({
      pins: [
        pin({
          key: "a",
          title: "Heute",
          content: { format: "markdown", content: "- 14:00 Steuerberater" },
        }),
        pin({ key: "b", title: "Mail" }),
      ],
      now: NOW,
      language: "de",
      sent,
      withText: false,
    });
    expect(changed).toBeNull();

    const later = new Date("2026-12-19T12:30:00.000Z");
    const gone = cardsRefresh({
      pins: [
        pin({ key: "a", title: "Heute", checkedAt: "2026-12-19T12:25:00.000Z" }),
        pin({ key: "b", title: "Mail" }),
      ],
      now: later,
      language: "de",
      sent,
      withText: false,
    });
    expect(gone?.message).toBe("Nicht mehr frisch: Mail. Fragen dazu delegierst du ab jetzt.");
    expect(gone?.sent.text).toBe(sent.text);
  });

  it("sends nothing empty once a card went stale early and none is fresh", () => {
    const sent = freshCards({
      pins: [pin({ key: "a", title: "Heute" })],
      now: NOW,
      language: "de",
    });
    const later = new Date("2026-12-19T12:30:00.000Z");
    const early = cardsRefresh({
      pins: [pin({ key: "a", title: "Heute" })],
      now: later,
      language: "de",
      sent,
      withText: false,
    });
    expect(early?.message).toBe("Nicht mehr frisch: Heute. Fragen dazu delegierst du ab jetzt.");

    const refresh = cardsRefresh({
      pins: [pin({ key: "a", title: "Heute" })],
      now: later,
      language: "de",
      sent: early?.sent ?? sent,
    });
    expect(refresh).toBeNull();
  });

  it("names a card that went stale even when a fresh card has the same title", () => {
    const pins = [
      pin({ key: "a", title: "Heute", checkedAt: "2026-12-19T11:45:00.000Z" }),
      pin({ key: "b", title: "Heute", checkedAt: "2026-12-19T11:58:00.000Z" }),
    ];
    const sent = freshCards({ pins, now: NOW, language: "de" });
    const later = new Date("2026-12-19T12:06:00.000Z");
    const update = cardsRefresh({ pins, now: later, language: "de", sent, withText: false });

    expect(update?.message).toBe("Nicht mehr frisch: Heute. Fragen dazu delegierst du ab jetzt.");
    expect(update?.sent.keys).toEqual(["b"]);
  });

  it("marks a card the size cap cuts short, so the voice delegates the rest", () => {
    const long = [
      pin({ key: "a", title: "Heute", content: { format: "markdown", content: "x".repeat(6000) } }),
    ];
    const sent = freshCards({ pins: long, now: NOW, language: "de" });

    expect(sent.keys).toEqual(["a"]);
    expect(sent.text).toContain("gekürzt");
  });

  it("names a fresh card that the size cap took off the text, and does not call it stale", () => {
    const small = [
      pin({ key: "a", title: "Heute", updatedAt: "2026-12-19T11:59:00.000Z" }),
      pin({ key: "b", title: "Mail", updatedAt: "2026-12-19T11:00:00.000Z" }),
    ];
    const sent = freshCards({ pins: small, now: NOW, language: "de" });
    const grown = [
      pin({
        key: "a",
        title: "Heute",
        updatedAt: "2026-12-19T11:59:00.000Z",
        content: { format: "markdown", content: "x".repeat(6000) },
      }),
      pin({ key: "b", title: "Mail", updatedAt: "2026-12-19T11:00:00.000Z" }),
    ];
    const update = cardsRefresh({ pins: grown, now: NOW, language: "de", sent });

    expect(update?.message).toContain("Nicht mehr auf den Karten: Mail");
    expect(update?.message).not.toContain("Nicht mehr frisch");
    expect(update?.sent.keys).toEqual(["a"]);
  });

  it("names a card that went stale, and says nothing new about it afterwards", () => {
    const pins = [pin({ key: "a", title: "Heute" })];
    const sent = freshCards({ pins, now: NOW, language: "de" });
    const later = new Date("2026-12-19T12:30:00.000Z");
    const update = cardsRefresh({ pins, now: later, language: "de", sent });

    expect(update?.message).toBe("Nicht mehr frisch: Heute. Fragen dazu delegierst du ab jetzt.");
    expect(update?.sent.text).toBe("");
    expect(
      cardsRefresh({ pins, now: later, language: "de", sent: update?.sent ?? sent }),
    ).toBeNull();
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
