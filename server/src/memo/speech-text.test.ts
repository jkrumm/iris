import { describe, expect, it } from "bun:test";
import {
  detectLanguage,
  isShortReply,
  markdownToSpeech,
  SPEECH_FULL_MAX_CHARS,
  SPEECH_MAX_CHARS,
  SPEECH_SHORT_CHARS,
  speechText,
  speechVariant,
  splitForSpeech,
} from "./speech-text.js";

describe("detectLanguage", () => {
  it("recognises German and English, and defaults to German without signal", () => {
    expect(detectLanguage("Das ist nicht der richtige Weg für die Migration.")).toBe("de");
    expect(detectLanguage("This is not the right way to run the migration.")).toBe("en");
    expect(detectLanguage("```ts\nconst x = 1\n```")).toBe("de");
  });
});

describe("markdownToSpeech", () => {
  it("reads the question and the labels of an iris-ask fence, only the question for a free answer", () => {
    const ask = (body: object) => "```iris-ask\n" + JSON.stringify(body) + "\n```";
    const options = [
      { id: "a", label: "Ja" },
      { id: "b", label: "Nein" },
      { id: "c", label: "Später" },
    ];
    expect(
      markdownToSpeech(`Das ist der Stand.\n\n${ask({ question: "Soll ich starten?", options })}`),
    ).toBe("Das ist der Stand.\n\nSoll ich starten? Zur Wahl: Ja, Nein oder Später.");
    expect(
      markdownToSpeech(
        `This is not the way.\n\n${ask({ question: "Shall I start?", options: options.slice(0, 2) })}`,
      ),
    ).toBe("This is not the way.\n\nShall I start? Choose from: Ja or Nein.");
    expect(
      markdownToSpeech(`Das ist es.\n\n${ask({ question: "Was nun?", text: "required" })}`),
    ).toBe("Das ist es.\n\nWas nun?");
  });

  it("says a code block for an invalid iris-ask fence and for every one after the first", () => {
    const valid =
      '```iris-ask\n{"question":"Starten?","options":[{"id":"a","label":"Ja"},{"id":"b","label":"Nein"}]}\n```';
    expect(markdownToSpeech("Das ist es.\n\n```iris-ask\n{ nope\n```")).toBe(
      "Das ist es.\n\nein Codeblock",
    );
    expect(markdownToSpeech(`Das ist es.\n\n${valid}\n\n${valid}`)).toBe(
      "Das ist es.\n\nStarten? Zur Wahl: Ja oder Nein.\n\nein Codeblock",
    );
  });

  it("summarizes a fenced code block in the reply's language", () => {
    const de = "Das ist der Fix für den Fehler:\n\n```ts\nconst a = 1;\n```\n\nDanach läuft es.";
    expect(markdownToSpeech(de)).toBe(
      "Das ist der Fix für den Fehler:\n\nein Codeblock\n\nDanach läuft es.",
    );
    const en = "This is the fix for the error:\n\n```ts\nconst a = 1;\n```\n\nThen it works.";
    expect(markdownToSpeech(en)).toBe(
      "This is the fix for the error:\n\na code block\n\nThen it works.",
    );
  });

  it("says the title of an iris-show or iris-doc artifact instead of reading it, a generic phrase without one", () => {
    const spec =
      '```iris-show\n{"type":"table","title":"Open tasks","columns":["a"],"rows":[]}\n```';
    const doc = '```iris-doc title="Q3 plan" format=html\n<p>secret body</p>\n```';
    expect(markdownToSpeech(`This is the data and the plan:\n${spec}\n${doc}`)).toBe(
      "This is the data and the plan:\n\na visual: Open tasks\n\na document: Q3 plan",
    );
    expect(markdownToSpeech(`Das ist der Stand:\n${spec}\n\n${doc}\n\nFertig und gut.`)).toContain(
      "eine Darstellung: Open tasks\n\nein Dokument: Q3 plan",
    );

    const bare = '```iris-show\n{"type":"list","items":[{"text":"x"}]}\n```\n```iris-doc\n# d\n```';
    expect(markdownToSpeech(`This is the data and the plan:\n${bare}`)).toBe(
      "This is the data and the plan:\n\na visual\n\na document",
    );
  });

  it("says a code block for an invalid artifact fence, as the screen shows one", () => {
    expect(markdownToSpeech(`Das ist es:\n\`\`\`iris-show\nnot json\n\`\`\``)).toContain(
      "ein Codeblock",
    );
    const badSpec = '```iris-show\n{"type":"table","title":"Week","columns":[],"rows":[]}\n```';
    const spoken = markdownToSpeech(`This is the data and the plan:\n${badSpec}`);
    expect(spoken).toContain("a code block");
    expect(spoken).not.toContain("Week");
    expect(markdownToSpeech("Das ist es:\n```iris-doc color=red\nbody\n```")).toContain(
      "ein Codeblock",
    );
  });

  it("summarizes mermaid and other diagram fences as a diagram", () => {
    expect(
      markdownToSpeech("Here it is and the flow:\n```mermaid\ngraph TD; A-->B\n```"),
    ).toContain("a diagram");
    expect(markdownToSpeech("Der Ablauf ist:\n~~~plantuml\n@startuml\n~~~")).toContain(
      "ein Diagramm",
    );
  });

  it("treats a longer closing fence and an unclosed fence correctly", () => {
    expect(
      markdownToSpeech("The code is:\n````md\n```\ninner\n```\n````\nDone, and it is fine."),
    ).toBe("The code is:\n\na code block\n\nDone, and it is fine.");
    expect(markdownToSpeech("The code is:\n```\nnever closed\nstill code")).toBe(
      "The code is:\n\na code block",
    );
  });

  it("recognises a fence nested under a list item, however deep the indentation", () => {
    const de =
      "Das sind die Schritte:\n\n1. Installiere es\n\n    ```sh\n    bun i\n    ```\n\n2. Danach läuft es.";
    expect(markdownToSpeech(de)).toBe(
      "Das sind die Schritte:\n\nInstalliere es.\n\nein Codeblock\n\nDanach läuft es.",
    );
    const en =
      "These are the steps:\n\n- Install it\n\n        ```mermaid\n        graph TD; A-->B\n        ```\n\n- Then it runs.";
    expect(markdownToSpeech(en)).toBe(
      "These are the steps:\n\nInstall it.\n\na diagram\n\nThen it runs.",
    );
  });

  it("does not open a fence on a one-line triple-backtick span", () => {
    expect(markdownToSpeech("```foo``` is the answer.\n\nAnd the rest is still spoken.")).toBe(
      "foo is the answer.\n\nAnd the rest is still spoken.",
    );
    expect(markdownToSpeech("Das ist ```foo``` die Antwort, und der Rest wird gelesen.")).toBe(
      "Das ist foo die Antwort, und der Rest wird gelesen.",
    );
    // a tilde fence may carry backticks in its info string
    expect(markdownToSpeech("The code is:\n~~~ a`b\nx\n~~~\nDone, and it is fine.")).toContain(
      "a code block",
    );
  });

  it("summarizes a one-column table but not a horizontal rule", () => {
    expect(markdownToSpeech("The names are:\n\n| name |\n| --- |\n| a |\n| b |")).toBe(
      "The names are:\n\nname: a. name: b.",
    );
    expect(markdownToSpeech("Erster Teil ist da.\n\n---\n\nZweiter Teil ist da.")).toBe(
      "Erster Teil ist da.\n\nZweiter Teil ist da.",
    );
  });

  const table = (count: number) =>
    `| name | value |\n|-|-|\n${Array.from({ length: count }, (_, i) => `| item${i + 1} | ${i + 10} |`).join("\n")}`;

  it("reads a table of up to five rows row by row with its values", () => {
    expect(markdownToSpeech(`The results are:\n\n${table(4)}\n\nThat is all.`)).toBe(
      "The results are:\n\nname: item1, value: 10. name: item2, value: 11. name: item3, value: 12. name: item4, value: 13.\n\nThat is all.",
    );
  });

  it("names a larger table with its row count, and reads none when asked not to", () => {
    expect(markdownToSpeech(`The results are:\n\n${table(20)}`)).toBe(
      "The results are:\n\na table with 20 rows",
    );
    expect(
      markdownToSpeech(`Das ist die Liste:\n\n${table(2)}`, "de", { readsTables: false }),
    ).toBe("Das ist die Liste:\n\neine Tabelle mit 2 Zeilen");
  });

  it("cleans the cells of a small table, once", () => {
    const md = "The list:\n\n| a | b |\n|-|-|\n| **bold** | `x*y*z` |\n| p \\| q |  |";
    expect(markdownToSpeech(md)).toBe("The list:\n\na: bold, b: x*y*z. a: p | q.");
  });

  it("reads a small iris-show table row by row, a large one by its title", () => {
    const show = (rows: unknown[][]) =>
      `\`\`\`iris-show\n${JSON.stringify({
        type: "table",
        title: "Open tasks",
        columns: ["task", "state", "hours", "done"],
        columnKinds: ["text", "status", "number", "text"],
        rows,
      })}\n\`\`\``;
    expect(markdownToSpeech(show([["Build", "success:Passed", 1.5, false]]), "de")).toBe(
      "Open tasks. task: Build, state: Passed, hours: 1,5, done: nein.",
    );
    expect(
      markdownToSpeech(
        show(Array.from({ length: 6 }, () => ["Build", "info:Open", 1, null])),
        "en",
      ),
    ).toBe("a visual: Open tasks");
  });

  it("keeps link text and drops urls, bare and autolinked", () => {
    expect(markdownToSpeech("Read [the docs](https://example.com/a?b=1) for the details.")).toBe(
      "Read the docs for the details.",
    );
    expect(markdownToSpeech("Das steht auf https://example.com/path und ist gut.")).toBe(
      "Das steht auf und ist gut.",
    );
    expect(markdownToSpeech("See the page at https://example.com/path.")).toBe("See the page at.");
    expect(markdownToSpeech("It is here <https://example.com> and www.example.com/x too.")).toBe(
      "It is here and too.",
    );
    expect(markdownToSpeech("![a chart](https://example.com/c.png) is the chart.")).toBe(
      "a chart is the chart.",
    );
  });

  it("removes headings, emphasis, list markers, quotes and inline code ticks", () => {
    const md = [
      "# Ergebnis",
      "",
      "Das ist **wichtig** und _betont_ und ~~falsch~~.",
      "",
      "- erster Punkt",
      "* zweiter `code` Punkt",
      "1. dritter Punkt.",
      "- [x] erledigt",
      "",
      "> Zitat vom Chef",
      "",
      "---",
    ].join("\n");
    expect(markdownToSpeech(md)).toBe(
      "Ergebnis.\n\nDas ist wichtig und betont und falsch.\n\nerster Punkt. zweiter code Punkt. dritter Punkt. erledigt.\n\nZitat vom Chef",
    );
  });

  it("leaves snake_case identifiers and math-like asterisks alone and unescapes", () => {
    expect(markdownToSpeech("The my_var_name is set and 2 * 3 is six.")).toBe(
      "The my_var_name is set and 2 * 3 is six.",
    );
    expect(markdownToSpeech("Das ist \\*kein\\* Stern und `a_b*c` bleibt.")).toBe(
      "Das ist *kein* Stern und a_b*c bleibt.",
    );
  });

  it("keeps the space before a dot that starts a word", () => {
    expect(markdownToSpeech("Open the .env file, then run ./setup.")).toBe(
      "Open the .env file, then run ./setup.",
    );
    expect(markdownToSpeech("- Anlegen\n- .env")).toBe("Anlegen. .env.");
    expect(markdownToSpeech("Anlegen.\n\n.env anpassen.")).toBe("Anlegen.\n\n.env anpassen.");
  });

  it("reads an escape inside inline code literally", () => {
    expect(markdownToSpeech("Das Muster `a\\.b` und \\*das\\* bleibt.")).toBe(
      "Das Muster a\\.b und *das* bleibt.",
    );
    expect(markdownToSpeech("Ein \\` Zeichen und `x\\` danach.")).toBe(
      "Ein ` Zeichen und x\\ danach.",
    );
  });

  it("drops reference link definitions and html tags", () => {
    expect(markdownToSpeech("See [the spec][1] for it.\n\n[1]: https://example.com/spec\n")).toBe(
      "See the spec for it.",
    );
    expect(markdownToSpeech("Das ist <b>fett</b><br> und gut.")).toBe("Das ist fett und gut.");
  });

  it("is idempotent on already plain text and empty on empty input", () => {
    const plain = "Das ist ein normaler Satz. Und noch einer.";
    expect(markdownToSpeech(plain)).toBe(plain);
    expect(markdownToSpeech("")).toBe("");
    expect(markdownToSpeech("\n\n  \n")).toBe("");
  });

  it("never leaves markdown syntax in a mixed reply", () => {
    const md =
      "## Plan\n\n1. **Install** `bun`\n2. Run [setup](https://example.com)\n\n```sh\nbun i\n```\n\n| a | b |\n|-|-|\n| 1 | 2 |";
    const out = markdownToSpeech(md, "en");
    expect(out).not.toMatch(/[#*`|\]]|https?:|\(\)/);
    expect(out).toContain("a code block");
    expect(out).toContain("a: 1, b: 2.");
  });
});

describe("isShortReply", () => {
  it("is true for a reply whose cleaned text fits, and false for none, a long one or one with nothing left to say", () => {
    expect(isShortReply("Erledigt, die Milch steht auf der Liste.")).toBe(true);
    expect(isShortReply(null)).toBe(false);
    expect(isShortReply("  ")).toBe(false);
    expect(isShortReply("Ein Satz. ".repeat(80))).toBe(false);
    // Only a link: speechVariant falls back to triage's spoken line, so triage must stay on the path.
    expect(markdownToSpeech("https://example.com/path")).toBe("");
    expect(isShortReply("https://example.com/path")).toBe(false);
  });
});

describe("speechVariant", () => {
  const sentence = "Das ist ein langer Satz über die Migration. ";
  const reply = (chars: number) => sentence.repeat(Math.ceil(chars / sentence.length)).trim();
  const details = " Details auf dem Bildschirm.";

  it("speaks a short reply cleaned, not the summary", () => {
    expect(speechVariant({ reply: "Das ist **gut**.", spoken: "Gut." })).toBe("Das ist gut.");
  });

  it("speaks the summary alone when there is no reply, or nothing of it is left", () => {
    expect(speechVariant({ reply: null, spoken: "Saved to your journal." })).toBe(
      "Saved to your journal.",
    );
    expect(speechVariant({ reply: "  ", spoken: "Erledigt." })).toBe("Erledigt.");
    expect(speechVariant({ reply: "https://example.com/x", spoken: "Erledigt." })).toBe(
      "Erledigt.",
    );
    expect(speechVariant({ reply: null, spoken: null })).toBe("");
  });

  it("speaks replies of 700 and 2,000 characters whole", () => {
    for (const text of [reply(700), reply(2000)]) {
      expect(speechVariant({ reply: text, spoken: "Fertig." })).toBe(text);
    }
  });

  it("reads a reply of 4,000 characters from its start, ending on a sentence and the phrase", () => {
    const text = reply(4000);
    const out = speechVariant({ reply: text, spoken: "Fertig." });
    expect(out.length).toBeLessThanOrEqual(SPEECH_MAX_CHARS);
    expect(out.length).toBeGreaterThan(SPEECH_MAX_CHARS - sentence.length - details.length);
    expect(out.endsWith(`Migration.${details}`)).toBe(true);
    expect(text.startsWith(out.slice(0, -details.length))).toBe(true);
    const en = "This is a long sentence about the migration. ".repeat(80);
    expect(
      speechVariant({ reply: en, spoken: null }).endsWith("migration. Details on screen."),
    ).toBe(true);
  });

  it("measures the limit on the cleaned text: a huge code block does not push a short reply over", () => {
    const text = `Das ist der Fix:\n\n\`\`\`ts\n${"const a = 1;\n".repeat(400)}\`\`\``;
    expect(speechVariant({ reply: text, spoken: "Fix." })).toBe(
      "Das ist der Fix:\n\nein Codeblock",
    );
  });

  it("clips at a sentence that ends exactly at the cut", () => {
    const room = SPEECH_MAX_CHARS - details.trim().length - 1;
    const first = `${"x".repeat(room - 1)}.`;
    expect(speechVariant({ reply: `${first} ${reply(1000)}`, spoken: null })).toBe(
      `${first}${details}`,
    );
  });

  it("caps an oversized summary spoken without a reply", () => {
    const spoken = reply(4000);
    expect(speechVariant({ reply: null, spoken }).length).toBeLessThanOrEqual(SPEECH_MAX_CHARS);
  });

  it("is deterministic: the same inputs give the same text (the cache key)", () => {
    const params = { reply: reply(4000), spoken: "Fertig." };
    expect(speechVariant(params)).toBe(speechVariant({ ...params }));
  });
});

describe("speechText variants", () => {
  const sentence = "Das ist ein langer Satz über die Migration. ";
  const long = sentence.repeat(45).trim(); // about 2000 characters

  it("summary speaks the spoken line alone, full speaks the whole short reply", () => {
    const params = { reply: "Das ist **gut** und fertig.", spoken: "Gut." };
    expect(speechText(params, "summary")).toBe("Gut.");
    expect(speechText(params, "full")).toBe("Das ist gut und fertig.");
    expect(speechText(params, undefined)).toBe(speechVariant(params));
  });

  it("a 2000 character reply: summary is the spoken line without the suffix, full is every sentence", () => {
    expect(long.length).toBeGreaterThan(1900);
    const params = { reply: long, spoken: "Die Migration ist fertig." };
    expect(speechText(params, "summary")).toBe("Die Migration ist fertig.");
    expect(speechText(params, "full")).toBe(long);
    expect(speechText(params, undefined)).toBe(long);
  });

  it("a memo without a spoken line: summary is the first sentences of the reply, no suffix", () => {
    const out = speechText({ reply: long, spoken: null }, "summary");
    expect(out.length).toBeLessThanOrEqual(SPEECH_SHORT_CHARS);
    expect(out.endsWith("Migration.")).toBe(true);
    expect(out).not.toContain("Bildschirm");
    expect(long.startsWith(out)).toBe(true);
  });

  it("speaks the spoken line for both variants when there is no reply", () => {
    expect(speechText({ reply: null, spoken: "Erledigt." }, "summary")).toBe("Erledigt.");
    expect(speechText({ reply: null, spoken: "Erledigt." }, "full")).toBe("Erledigt.");
    expect(speechText({ reply: null, spoken: null }, "full")).toBe("");
  });

  it("full cuts a reply beyond the upper bound at a sentence", () => {
    const out = speechText({ reply: sentence.repeat(500), spoken: null }, "full");
    expect(out.length).toBeLessThanOrEqual(SPEECH_FULL_MAX_CHARS);
    expect(out.length).toBeGreaterThan(SPEECH_FULL_MAX_CHARS - sentence.length);
    expect(out.endsWith("Migration.")).toBe(true);
  });
});

describe("splitForSpeech", () => {
  const sentence = "Das ist ein langer Satz über die Migration. ";

  it("keeps a short text whole", () => {
    expect(splitForSpeech("Kurz.")).toEqual(["Kurz."]);
  });

  it("splits at sentence ends under the limit and loses no word", () => {
    const text = sentence.repeat(300).trim();
    const chunks = splitForSpeech(text, 1000);
    expect(chunks.length).toBeGreaterThan(8);
    for (const chunk of chunks) {
      expect(chunk.length).toBeLessThanOrEqual(1000);
      expect(chunk.endsWith("Migration.")).toBe(true);
    }
    expect(chunks.join(" ")).toBe(text);
  });

  it("packs paragraphs and cuts a sentence-less run at a word", () => {
    expect(splitForSpeech("Eins.\n\nZwei.\n\nDrei.", 100)).toEqual(["Eins.\n\nZwei.\n\nDrei."]);
    const words = splitForSpeech("wort ".repeat(100).trim(), 50);
    for (const chunk of words) expect(chunk.length).toBeLessThanOrEqual(50);
    expect(words.join(" ")).toBe("wort ".repeat(100).trim());
    expect(splitForSpeech("x".repeat(25), 10).map((c) => c.length)).toEqual([10, 10, 5]);
  });
});
