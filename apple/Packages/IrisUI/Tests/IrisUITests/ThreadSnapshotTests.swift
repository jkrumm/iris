#if os(iOS)
  import CoreGraphics
  import IrisCore
  import SnapshotTesting
  import SwiftUI
  import Testing

  @testable import IrisUI

  /// The thread's building blocks on fixtures that hold every block type, light and dark.
  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct ThreadSnapshotTests {
    static let reply = """
      ## Retry model

      The runner retries **transient** failures twice, after *2 s* and *8 s*, and then marks the step `failed`. The \
      [design doc](https://example.com/tdd) has the full rules.

      1. Run the step handler
      2. On a `TransientError`, wait and run it again
      3. After the second retry, fail the step

      - Bookkeeping errors are not step failures
      - A retry from `act` types the transcript again

      ```mermaid
      graph LR
        A --> B
      ```

      | State | Meaning | Retried automatically |
      |-|-|-|
      | received | All segments are stored on the server | yes, twice |
      | failed | A step ran out of retries and needs `POST /retry` | no |

      ```swift
      func run(_ step: Step) async throws {
        try await step.run()
      }
      ```

      > A step that already started is never cut off.
      """

    static let asset = MermaidAsset(
      light: ReplyAssetRef(memoID: "m", assetID: "light"), dark: ReplyAssetRef(memoID: "m", assetID: "dark"),
      width: 320, height: 140)

    /// A store that already holds both appearances of the diagram, so the snapshot does not wait for a download.
    static func store() -> ReplyImageStore {
      struct Never: ReplyAssetLoader {
        func data(for ref: ReplyAssetRef) async throws -> Data { throw CancellationError() }
      }
      let store = ReplyImageStore(loader: Never())
      store.seed(diagram(dark: false), for: asset.light)
      store.seed(diagram(dark: true), for: asset.dark)
      return store
    }

    static func diagram(dark: Bool) -> CGImage {
      let context = CGContext(
        data: nil, width: 640, height: 280, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        // swiftlint:disable:next force_unwrapping - a fixed bitmap the system always makes
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.setStrokeColor(dark ? CGColor(gray: 0.9, alpha: 1) : CGColor(gray: 0.1, alpha: 1))
      context.setLineWidth(3)
      for x in [20.0, 240, 460] {
        context.stroke(CGRect(x: x, y: 100, width: 160, height: 80))
      }
      context.move(to: CGPoint(x: 180, y: 140))
      context.addLine(to: CGPoint(x: 240, y: 140))
      context.move(to: CGPoint(x: 400, y: 140))
      context.addLine(to: CGPoint(x: 460, y: 140))
      context.strokePath()
      // swiftlint:disable:next force_unwrapping - a fixed bitmap the system always makes
      return context.makeImage()!
    }

    /// English whatever the simulator's language is: the catalog has German, and the references are English.
    private static func assert<Content: View>(
      _ view: Content, width: CGFloat, height: CGFloat, fileID: StaticString = #fileID,
      file: StaticString = #filePath, testName: String = #function, line: UInt = #line, column: UInt = #column
    ) {
      SnapshotSupport.assertLightAndDark(
        view.environment(\.locale, Locale(identifier: "en")), width: width, height: height, fileID: fileID,
        file: file, testName: testName, line: line, column: column)
    }

    private static func askTurns(_ ask: Ask, style: ConversationTurnList.Style, next: [ConversationTurn] = [])
      -> some View
    {
      let card = AskCardModel(ask: ask, api: FakeAPIClient())
      let reply = "The build is ready.\n\n```iris-ask\n{}\n```"
      let turns = [
        ConversationTurn(id: "a.user", memoID: "a", date: nil, content: .user("Is the new build ready?")),
        ConversationTurn(id: "a.reply", memoID: "a", date: nil, content: .assistant(reply, mermaid: [:])),
      ]
      return VStack(alignment: .leading, spacing: style.rowSpacing) {
        ConversationTurnList(
          turns: turns + next, style: style, dayTitle: { _ in "Today" },
          asks: AskControls(slot: { $0 == "a" ? .card(card) : nil }, onOwnAnswer: {}))
      }
      .padding(Theme.Spacing.lg)
    }

    @Test("a reply's open question at the end of the answer, without a sender line", .tags(.snapshot))
    func openQuestion() {
      Self.assert(Self.askTurns(AskSamples.reply, style: .phone), width: 390, height: 640)
    }

    @Test("the same question at the Mac's size", .tags(.snapshot))
    func openQuestionMac() {
      Self.assert(Self.askTurns(AskSamples.reply, style: .mac), width: 560, height: 560)
    }

    @Test("an answered question folds to its label, the answer queued as the next turn", .tags(.snapshot))
    func answeredQuestion() {
      var ask = AskSamples.reply
      ask.state = .answered
      ask.answer = AskAnswer(option: "deploy", device: "iphone", at: AskSamples.now)
      // Written out: `ConversationTurn.turns(of:)` words its caption in the simulator's language, not the view's.
      let next = [
        ConversationTurn(id: "next.user", memoID: nil, date: nil, content: .user("Deploy now")),
        ConversationTurn(
          id: "next.pending", memoID: nil, date: nil,
          content: .pending(StepProgress(completed: 0, total: 0), caption: "Sends when the server is reachable")),
      ]
      Self.assert(Self.askTurns(ask, style: .phone, next: next), width: 390, height: 520)
    }

    @Test("a conversation: the question, then the answer with every block type", .tags(.snapshot))
    func conversation() {
      let view = ScrollView {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
          UserTurnView(text: "Explain how the step runner retries a failed step.", time: "9:41 AM")
          AssistantTurnView(markdown: Self.reply, time: "9:41 AM", mermaid: [0: Self.asset])
        }
        .padding(Theme.Spacing.lg)
      }
      .environment(\.replyImageStore, Self.store())
      Self.assert(view, width: 390, height: 960)
    }

    /// Textual tokenizes code blocks off the main path (Prism in JavaScriptCore), which a snapshot never waits for, so the
    /// theme is pinned as a legend of its token colors on the block surface; the live highlighting is in the UI-test renders.
    private static let legend: [(String, String, Color)] = [
      ("keyword", "func @MainActor let", CodeColors.keyword), ("string", "\"retry\"", CodeColors.string),
      ("number", "42 0.5", CodeColors.number), ("comment", "// backoff", CodeColors.comment),
      ("doc comment", "/// Retries a step", CodeColors.docComment), ("function", "run(step)", CodeColors.function),
      ("type", "StepError", CodeColors.type), ("constant / property", ".exhausted", CodeColors.constant),
      ("tag", "<step>", CodeColors.tag), ("attribute", "@available", CodeColors.attribute),
      ("link", "https://example.com", CodeColors.link), ("plain", "attempt + 1", CodeColors.plain),
    ]

    @Test("the code theme: block surface and token colors, light and dark", .tags(.snapshot))
    func codeThemes() {
      let view = VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
        ForEach(Array(Self.legend.enumerated()), id: \.offset) { _, row in
          HStack {
            Text(verbatim: row.0).foregroundStyle(CodeColors.label)
            Spacer()
            Text(verbatim: row.1).foregroundStyle(row.2)
          }
          .font(.system(size: 13, design: .monospaced))
        }
      }
      .padding(Theme.Spacing.md)
      .background(CodeColors.background, in: .rect(cornerRadius: Theme.Radius.card))
      .padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 380)
    }

    @Test("a fenced block: language header on the editor surface", .tags(.snapshot))
    func codeBlock() {
      let view = MessageContentView(markdown: "```swift\nlet retries = 2\n```").padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 140)
    }

    @Test("a code block that runs past the edge fades out on the trailing side", .tags(.snapshot))
    func codeBlockOverflow() {
      let code =
        "```swift\ncatch let error as StepError where error.isTransient && attempt < maxAttempts { retry(step) }\n```"
      let view = MessageContentView(markdown: code).padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 140)
    }

    @Test("an ordered and a bullet list share one indent, a number keeps its unit", .tags(.snapshot))
    func lists() {
      let markdown =
        "Steps:\n\n1. Upload the segments\n2. Complete after *2 s* of silence\n\nThen:\n\n- Transcribe\n- Route"
      let view = MessageContentView(markdown: markdown).padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 260)
    }

    /// A thread of two exchanges as the iPhone lays it out: the tight turn gap, the compact bubbles, the inline reply player idle
    /// under the first answer and playing under the second.
    @Test("a multi-turn thread: tight spacing, an idle and a playing inline reply player", .tags(.snapshot))
    func compactThread() {
      let turns = [
        ConversationTurn(
          id: "a.user", memoID: "a", date: nil, content: .user("Explain how the step runner retries a failed step.")),
        ConversationTurn(
          id: "a.reply", memoID: "a", date: nil,
          content: .assistant("It retries a **transient** failure twice, then fails the step.", mermaid: [:])),
        ConversationTurn(
          id: "b.user", memoID: "b", date: nil, content: .user("And a hang guard, is that retried too?")),
        ConversationTurn(
          id: "b.reply", memoID: "b", date: nil,
          content: .assistant(
            "No. A hang guard fails the step at once; only transient errors are retried.", mermaid: [:])),
      ]
      let playing = ReplyPlayback(
        isActive: true, isPlaying: true, isLoading: false, position: 12, duration: 38, choice: .summary)
      let controls = ReplyControls(
        playback: { $0 == "b" ? playing : .idle }, canPlay: { _ in true }, onToggle: { _ in }, onPlay: { _, _ in },
        onSeek: { _, _ in })
      let view = VStack(alignment: .leading, spacing: Theme.Spacing.turnGap) {
        ConversationTurnList(turns: turns, style: .phone, dayTitle: { _ in "Today" }, reply: controls)
      }
      .padding(.horizontal, Theme.Spacing.screenMargin)
      .padding(.vertical, Theme.Spacing.inset)
      Self.assert(view, width: 390, height: 520)
    }

    @Test("a long unbroken line and a wide table stay inside a user-width bubble", .tags(.snapshot))
    func bubbleWidth() {
      let table = "| State | Meaning | Retried automatically |\n|-|-|-|\n| received | All segments stored | yes |"
      let view = VStack(alignment: .leading, spacing: Theme.Spacing.inset) {
        UserTurnView(
          text: "https://example.com/a/very/long/path/that/never/breaks/anywhere/at/all/in/the/line", time: "9:41 AM")
        AssistantTurnView(markdown: table, time: "9:41 AM")
      }
      .padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 360)
    }

    @Test("a post names its chat in a line under the sender", .tags(.snapshot))
    func postWithChat() {
      let view = AssistantTurnView(
        markdown: "The weekly run is done.", time: "9:41 AM", sender: "Reports",
        chat: MemoChat(
          number: 7, message: 5, title: "Weekly consumption report", url: "https://example.com/chats/7")
      )
      .padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 180)
    }

    @Test("a second exchange opens with a divider", .tags(.snapshot))
    func exchanges() {
      let view = VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
        UserTurnView(text: "Explain how the step runner retries a failed step.", time: "9:41 AM")
        AssistantTurnView(markdown: "It retries a **transient** failure twice, then fails the step.", time: "9:41 AM")
        ExchangeDivider(title: "Today")
        UserTurnView(text: "And a hang guard, is that retried too?", time: "9:44 AM")
        PendingTurnView(progress: StepProgress(completed: 2, total: 5), caption: "Asking Hermes…")
      }
      .padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 520)
    }

    @Test("the turn list with a Retry under a failed turn, and no button under an answer", .tags(.snapshot))
    func turnListRetry() {
      let turns = [
        ConversationTurn(
          id: "a.user", memoID: "a", date: nil, content: .user("Explain how the step runner retries a failed step.")),
        ConversationTurn(
          id: "a.reply", memoID: "a", date: nil,
          content: .assistant("It retries a **transient** failure twice, then fails the step.", mermaid: [:])),
        ConversationTurn(id: "b.user", memoID: "b", date: nil, content: .user("And a hang guard?")),
        ConversationTurn(
          id: "b.failed", memoID: "b", date: nil, content: .failed("hermes request failed: upstream 503")),
        ConversationTurn(id: "local.user", memoID: nil, date: nil, content: .user("Held on this device.")),
      ]
      let view = VStack(alignment: .leading, spacing: ConversationTurnList.Style.phone.rowSpacing) {
        ConversationTurnList(
          turns: turns, style: .phone, dayTitle: { _ in "Today" }, onDetails: { _ in }, onRetry: { _ in })
      }
      .padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 560)
    }

    static let dictation = """
      So, um, I was thinking about the retry thing again, like, when a step fails the second time and the runner waits \
      eight seconds, does the memo still show as running in the history list or does it flip to failed right away, \
      because yesterday I saw it sit there for almost a minute and I could not tell whether it was working or stuck. \
      Also the notification came in before the reply was there, which is odd. Anyway, can you check both and tell me \
      what actually happens, and if it is the history list, fix it, and if it is the runner, just write down what you \
      find and do not change anything yet. Thanks.
      """

    static let dictationGist =
      "Asks whether a memo stays running while a step retries and why the notification came before the reply."

    /// One folded user turn as the iPhone and the Mac draw it: the gist, the first lines, or the expanded text.
    private static func longTurn(gist: String?, expanded: Bool, mac: Bool) -> some View {
      UserTurnView(
        text: dictation, time: "9:41 AM", textRole: mac ? .footnote : .subheadline, gist: gist,
        collapsedLineLimit: ConversationTurnList.userLineLimit, startsExpanded: expanded
      )
      .padding(Theme.Spacing.lg)
    }

    @Test("a long dictated turn is folded to its gist behind Show full message", .tags(.snapshot))
    func longTurnGist() {
      Self.assert(Self.longTurn(gist: Self.dictationGist, expanded: false, mac: false), width: 390, height: 220)
    }

    @Test("a long dictated turn without a gist is cut after its first lines", .tags(.snapshot))
    func longTurnClamped() {
      Self.assert(Self.longTurn(gist: nil, expanded: false, mac: false), width: 390, height: 260)
    }

    @Test("an expanded long turn shows the whole message and Show less", .tags(.snapshot))
    func longTurnExpanded() {
      Self.assert(Self.longTurn(gist: Self.dictationGist, expanded: true, mac: false), width: 390, height: 420)
    }

    @Test("the Mac's long turn: gist, first lines and expanded", .tags(.snapshot))
    func longTurnMac() {
      let view = VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
        Self.longTurn(gist: Self.dictationGist, expanded: false, mac: true)
        Self.longTurn(gist: nil, expanded: false, mac: true)
        Self.longTurn(gist: Self.dictationGist, expanded: true, mac: true)
      }
      Self.assert(view, width: 480, height: 1000)
    }

    /// A continued transcript as the iPhone and the Mac draw it: one bubble per recording, oldest first, the later part still
    /// transcribing under them.
    private static func twoPartTranscript(mac: Bool) -> some View {
      VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
        UserTurnView(
          text: "Für das Wochenende brauche ich Tomaten, Mozzarella und frisches Basilikum.", time: "11:20 AM",
          textRole: mac ? .footnote : .subheadline)
        UserTurnView(
          text: "Außerdem noch Hafermilch und Brot mitbringen.", time: "3:42 PM",
          textRole: mac ? .footnote : .subheadline)
        PendingTurnView(progress: StepProgress(completed: 1, total: 2), caption: "Transcribing…")
      }
      .padding(Theme.Spacing.lg)
    }

    @Test("a transcript continued with a second recording reads as two bubbles in order", .tags(.snapshot))
    func twoPartTranscript() {
      Self.assert(Self.twoPartTranscript(mac: false), width: 390, height: 300)
    }

    @Test("the Mac's two-part transcript", .tags(.snapshot))
    func twoPartTranscriptMac() {
      Self.assert(Self.twoPartTranscript(mac: true), width: 480, height: 300)
    }

    /// Turns with shared material as the iPhone and the Mac draw them: own words over a PDF, material alone, no quote, and a
    /// folded one whose first lines run from the words into the quote.
    private static func quotedTurns(mac: Bool) -> some View {
      let role: Theme.TextRole = mac ? .footnote : .subheadline
      let document =
        "> File timetable.pdf, 1 page\n>\n> Departure 9:14, platform 3\n> Arrival 11:02, change at the main station"
      return VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
        UserTurnView(text: "When do I have to leave?\n\n" + document, time: "9:41 AM", textRole: role)
        UserTurnView(text: document + "\n>\n> https://example.com/timetable", time: "9:42 AM", textRole: role)
        UserTurnView(text: "And is there a later train?", time: "9:43 AM", textRole: role)
        UserTurnView(
          text: "Sum this up.\n\n" + document + "\n>\n> " + dictation, time: "9:44 AM", textRole: role,
          collapsedLineLimit: ConversationTurnList.userLineLimit)
      }
      .padding(Theme.Spacing.lg)
    }

    @Test("shared material stands as a quote without its marks", .tags(.snapshot))
    func quotedTurns() {
      Self.assert(Self.quotedTurns(mac: false), width: 390, height: 640)
    }

    @Test("the Mac's turns with shared material", .tags(.snapshot))
    func quotedTurnsMac() {
      Self.assert(Self.quotedTurns(mac: true), width: 480, height: 640)
    }

    @Test("a short turn and a typed one look as before, with or without a gist", .tags(.snapshot))
    func shortTurnUnfolded() {
      let view = VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
        UserTurnView(
          text: "And a hang guard, is that retried too?", time: "9:44 AM", gist: "Not shown: the text fits.",
          collapsedLineLimit: ConversationTurnList.userLineLimit)
      }
      .padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 120)
    }

    @Test("an answer that has not arrived shows the step dashes", .tags(.snapshot))
    func pending() {
      let view = VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
        UserTurnView(text: "Show me the migration for it.", time: "9:42 AM")
        PendingTurnView(progress: StepProgress(completed: 2, total: 5), caption: "Asking Hermes…")
      }
      .padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 260)
    }

    @Test("a wide table is a grid, a narrow one turns into cards", .tags(.snapshot))
    func tables() {
      let table = MarkdownTable(
        headers: ["State", "Meaning", "Retried"],
        rows: [["received", "All segments are stored", "yes"], ["failed", "Out of retries", "no"]])
      let view = VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
        MarkdownTableView(table: table)
        MarkdownTableView(table: table).frame(width: 200)
      }
      .padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 520)
    }

    @Test(
      "a table wider than the screen scrolls sideways: a long cell wraps, columns follow their alignment",
      .tags(.snapshot))
    func tablesScroll() {
      let table = MarkdownTable(
        headers: ["Step", "What it does", "Attempts", "Median", "p95"],
        rows: [
          [
            "transcribe", "Turns the segments into text and keeps the words the speaker stressed for the next step",
            "2",
            "1.8 s", "6.2 s",
          ],
          ["act", "Types the transcript again", "1", "0.4 s", "1.1 s"],
        ],
        alignments: [.leading, .leading, .center, .trailing, .trailing])
      let view = MarkdownTableView(table: table).padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 260)
    }

    @Test("inline and block LaTeX render as formulas, a price next to them stays text", .tags(.snapshot))
    func math() {
      let markdown = """
        The energy is $E = mc^2$ and a coffee costs $5 or $6.

        $$\\int_0^1 x^2\\,dx = \\frac{1}{3}$$
        """
      let view = MessageContentView(markdown: markdown).padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 200)
    }

    @Test("every code block has a copy button, with or without a language", .tags(.snapshot))
    func codeCopy() {
      let markdown = """
        ```swift
        let delay = backoff(attempt)
        ```

        ```
        plain text, no language
        ```
        """
      let view = MessageContentView(markdown: markdown).padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 220)
    }

    @Test("a diagram that failed to load can be retried", .tags(.snapshot))
    func diagramFailed() {
      let view = MermaidImageView(asset: Self.asset, onOpen: { _ in }).padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 260)
    }

    @Test("a message that is sending, one that was not sent, and the line of a failed load", .tags(.snapshot))
    func deliveryAndFailedLoad() {
      var waiting = ConversationTurn(id: "w", memoID: "w", date: nil, content: .user("Move the standup to Friday."))
      waiting.delivery = .waiting
      var refused = ConversationTurn(id: "r", memoID: "r", date: nil, content: .user("And tell the others."))
      refused.delivery = .notSent("no thread")
      let view = VStack(spacing: Theme.Spacing.turnGap) {
        ConversationTurnList(turns: [waiting, refused], style: .phone, dayTitle: { _ in "" }, onResend: { _ in })
        ThreadLoadNotice(text: "Offline. As of 09:21", retryTitle: "Retry", onRetry: {})
      }
      .padding(Theme.Spacing.lg)
      Self.assert(view, width: 390, height: 320)
    }
  }
#endif
