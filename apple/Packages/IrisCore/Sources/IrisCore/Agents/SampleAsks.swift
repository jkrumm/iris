import Foundation

/// Sample asks for previews, snapshot tests and the fake composition. Senders are "builder" and "reports"; every URL is example.com.
public enum AskSamples {
  /// The instant the samples are written against: "now".
  public static let now = Date(timeIntervalSince1970: 1_797_430_200)
  private static let created = Date(timeIntervalSince1970: 1_797_429_720)
  private static let fallbackAt = Date(timeIntervalSince1970: 1_797_444_000)
  private static let lapsedAt = Date(timeIntervalSince1970: 1_797_429_900)

  public static let deploy = AskOption(
    id: "deploy", label: "Deploy now", detail: "Starts the rollout; it takes about four minutes.", recommended: true)
  public static let wait = AskOption(id: "wait", label: "Wait until tomorrow", detail: "Keeps the current build live.")
  public static let discard = AskOption(id: "discard", label: "Discard the build", destructive: true)

  public static let releaseNotes = InlineArtifact.document(
    format: .markdown, title: "Release notes",
    content: "## Build 1742\n\n- Upload retry waits longer on a weak network.\n- Two new strings in the settings.")

  /// Two options, the first recommended, with context and the fallback line.
  public static let twoOptions = Ask(
    id: "ask-two", from: "builder", question: "Deploy build 1742 to production?",
    context: "All checks are green. The release changes the **upload retry** and adds two strings.",
    options: [deploy, wait], text: .allowed, fallback: AskFallback(option: "wait", at: fallbackAt),
    createdAt: created)

  /// Five options, one destructive, an attachment and a context that runs past four lines.
  public static let fiveOptions = Ask(
    id: "ask-five", from: "builder", question: "Which build goes to production?",
    context: """
      Three builds passed the checks today.

      - **1742** changes the upload retry and adds two strings.
      - **1741** is the build that is live now.
      - **1739** is the last one with the old sync.

      Pick one, or keep what is live and decide tomorrow.
      """,
    attachment: releaseNotes,
    options: [
      deploy, AskOption(id: "b1741", label: "Keep 1741", detail: "The live build stays."),
      AskOption(id: "b1739", label: "Roll back to 1739", detail: "Restores the old sync."), wait, discard,
    ], text: .allowed, fallback: AskFallback(option: "b1741", at: fallbackAt), createdAt: created)

  /// No options: the answer is text.
  public static let noOptions = Ask(
    id: "ask-none", from: "reports", question: "What should next week's report focus on?", text: .required,
    createdAt: created)

  /// Long German labels and details, to see wrapping.
  public static let longGerman = Ask(
    id: "ask-de", from: "builder",
    question: "Soll die Datenbankmigration jetzt auf dem Produktivsystem ausgeführt werden?",
    context: "Die Migration verändert **drei Tabellen** und dauert voraussichtlich *zwölf Minuten*.",
    options: [
      AskOption(
        id: "now", label: "Migration jetzt ausführen und anschließend alle Dienste neu starten",
        detail: "Das System ist währenddessen etwa zwölf Minuten nicht erreichbar.", recommended: true),
      AskOption(
        id: "night", label: "In der Nacht zum Donnerstag ausführen",
        detail: "Wartungsfenster um zwei Uhr, die Benachrichtigung geht vorher raus."),
      AskOption(id: "drop", label: "Migration verwerfen", destructive: true),
    ], text: .allowed, fallback: AskFallback(option: "night", at: fallbackAt), createdAt: created)

  /// A destructive option among two plain ones.
  public static let destructive = Ask(
    id: "ask-destructive", from: "builder", question: "What happens to build 1742?",
    options: [deploy, discard], text: .off, createdAt: created)

  /// Answered from this phone, with the sender's outcome.
  public static let answered = Ask(
    id: "ask-answered", from: "builder", question: "Deploy build 1742 to production?", options: [deploy, wait],
    text: .allowed, state: .answered, createdAt: created, closedAt: Date(timeIntervalSince1970: 1_797_429_780),
    answer: AskAnswer(option: "deploy", device: "iphone", at: Date(timeIntervalSince1970: 1_797_429_780)),
    outcome: AskOutcome(
      text: "Deployed; the rollout finished in four minutes.", tone: .success,
      at: Date(timeIntervalSince1970: 1_797_430_080)))

  /// A question a reply held (`origin == .reply`): the card in a conversation.
  public static let reply = Ask(
    id: "ask-reply", origin: .reply, memoId: "a", threadId: "a", from: "builder",
    question: "Should I start the rollout now?", context: "The checks are green. It takes about **four minutes**.",
    options: [deploy, wait], text: .allowed, createdAt: created)

  /// Nobody answered; the fallback ran.
  public static let lapsed = Ask(
    id: "ask-lapsed", from: "builder", question: "Deploy build 1742 to production?", options: [deploy, wait],
    text: .allowed, fallback: AskFallback(option: "wait", at: lapsedAt), state: .lapsed, createdAt: created,
    closedAt: lapsedAt,
    outcome: AskOutcome(text: "Kept the current build; asking again tomorrow.", tone: .neutral, at: lapsedAt))
}

/// Sample pins: a fresh show pin, a stale document and a quiet one.
public enum PinSamples {
  private static let created = Date(timeIntervalSince1970: 1_797_426_000)
  private static let checkedFresh = Date(timeIntervalSince1970: 1_797_429_960)

  public static let fresh = Pin(
    key: "agents", title: "Agents", from: "builder", summary: "3 running, 1 waiting", tone: .info, kind: .show,
    staleAfter: 3600, createdAt: created, updatedAt: checkedFresh, checkedAt: checkedFresh,
    content: .show(
      .stat(
        ShowSpec.Stat(
          title: "Agents",
          items: [
            ShowSpec.Stat.Item(label: "Running", value: .number(3), tone: .info),
            ShowSpec.Stat.Item(label: "Waiting", value: .number(1), tone: .warning, meter: 0.25),
          ]))))

  public static let stale = Pin(
    key: "quota", title: "Quota", from: "reports", summary: "412 of 400 runs", tone: .warning, kind: .markdown,
    staleAfter: 3600, stale: true, createdAt: created, updatedAt: created, checkedAt: created,
    content: .document(
      format: .markdown, title: nil, content: "## Quota\n\n- Used: 412 of 400 runs\n- Resets on Friday"))
}
