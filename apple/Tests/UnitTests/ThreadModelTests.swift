import Foundation
import IrisCapture
import IrisCore
import IrisUI
import Testing

@testable import Iris

/// Remembers the read marks it was asked for.
@MainActor
private final class MarkingFactory: FactoryAPI {
  private(set) var marks: [[Int]] = []

  func chats() async throws(FactoryError) -> FactoryChats { FactoryChats(threads: [], on: []) }
  func send(_ text: String, id: String, to target: FactoryTarget) async throws(FactoryError) -> Int { 1 }
  func markRead(chat: Int, upTo message: Int) async throws(FactoryError) { marks.append([chat, message]) }
}

/// A typed reply that waits in the outbox.
@MainActor
func queuedReply(_ text: String, threadID: String = "t") -> TypedReplyResult {
  .queued(
    .outgoingText(
      TextSubmission(id: UUID(), mode: .hermes, text: text, threadId: threadID, startedAt: MemoFactory.now)))
}

@MainActor
@Suite("ThreadModel")
struct ThreadModelTests {
  let client = FakeAPIClient(now: { MemoFactory.now })
  let threadID = "t"

  /// A memo of the thread `t`, or (`inThread: false`) one before `act`, which has no thread id yet.
  private func memo(
    _ id: String, age: TimeInterval, state: MemoState = .notified, reply: String? = nil, blocks: [ReplyBlock] = [],
    error: String? = nil, inThread: Bool = true
  ) -> Memo {
    let created = MemoFactory.now.addingTimeInterval(-age)
    return Memo(
      id: id, mode: .hermes, device: "iphone", startedAt: created, state: state, error: error,
      transcript: "question \(id)", replyText: reply, replyBlocks: blocks, threadId: inThread ? threadID : nil,
      isTyped: true, createdAt: created, updatedAt: created.addingTimeInterval(5))
  }

  private func detail(_ memos: [Memo]) -> ThreadDetail {
    var messages: [ThreadMessage] = []
    for memo in memos {
      messages.append(
        ThreadMessage(memoId: memo.id, role: .user, content: memo.transcript ?? "", createdAt: memo.createdAt))
      if let reply = memo.replyText {
        messages.append(ThreadMessage(memoId: memo.id, role: .assistant, content: reply, createdAt: memo.updatedAt))
      }
    }
    return ThreadDetail(
      thread: MemoThread(
        id: threadID, kind: "hermes", title: "Title", createdAt: memos[0].createdAt,
        updatedAt: memos[memos.count - 1].updatedAt,
        lastMemoId: memos.last?.id),
      memos: memos, messages: messages)
  }

  /// What the typed path was asked to send, and how it answers.
  final class Sends {
    var sent: [String] = []
    /// `nil`: the reply waits in the outbox.
    var result: TypedReplyResult?

    func send(_ text: String, _ threadID: String) async -> TypedReplyResult {
      sent.append("\(threadID):\(text)")
      return result ?? queuedReply(text, threadID: threadID)
    }
  }

  private func model(
    anchor: Memo, sends: Sends = Sends(), voice: any VoiceReplyCapture = UnavailableVoiceReplyCapture(),
    now: @escaping () -> Date = { MemoFactory.now },
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) -> ThreadModel {
    ThreadModel(
      memo: anchor, client: client, voice: voice, sendText: { text, id, _, _ in await sends.send(text, id) }, now: now,
      sleep: sleep)
  }

  /// A thread whose first memo `a` the screen is opened on.
  private func openedOn(_ memos: [Memo], sends: Sends = Sends()) async -> ThreadModel {
    await client.seed(detail(memos))
    return model(anchor: memos[0], sends: sends)
  }

  @Test("Copy on a bubble puts the text on the pasteboard and counts for the haptic")
  func copyPutsTheTextOnThePasteboard() {
    let pasteboard = FakePasteboard()
    let model = ThreadModel(
      memo: memo("a", age: 60), client: client, voice: UnavailableVoiceReplyCapture(),
      sendText: { text, _, _, _ in queuedReply(text) }, pasteboard: pasteboard)

    model.copy("plain words")

    #expect(pasteboard.copied == ["plain words"])
    #expect(model.copyCount == 1)
  }

  // MARK: Posts

  @Test("a conversation with unread posts sets the read mark once, for every device, and holds nothing unread after")
  func marksPostsRead() async {
    var first = memo("a", age: 120, reply: "Report")
    first.from = "Reports"
    var posted = detail([first])
    posted.thread.unread = 1
    await client.seed(posted)
    let thread = model(anchor: first)
    var told: [Int] = []
    thread.onRead = { _, unread in told.append(unread) }
    await thread.load()
    #expect(thread.unread == 1)

    await thread.markRead()
    await thread.markRead()

    #expect(thread.unread == 0 && told == [0])
    #expect(await client.calls.filter { $0 == .markThreadRead(id: threadID) }.count == 1)
  }

  @Test("a post's bubble is named by its sender; Hermes' own answers carry none")
  func postTurnsAreNamed() async {
    var first = memo("a", age: 120, reply: "Report")
    first.from = "Reports"
    let answer = memo("b", age: 60, reply: "Because.")
    let thread = await openedOn([first, answer])
    await thread.load()

    #expect(thread.turns.compactMap(\.sender) == ["Reports"])
  }

  @Test("the posts' chat is marked read up to its highest message after the delay, with nothing unread, once per value")
  func marksChatRead() async {
    var first = memo("a", age: 120, reply: "Report")
    first.chat = MemoChat(number: 7, message: 3, title: "Chat", url: "https://example.com/chats/7")
    var second = memo("b", age: 60, reply: "More")
    second.chat = MemoChat(number: 7, message: 5, title: "Chat", url: "https://example.com/chats/7")
    await client.seed(detail([first, second]))
    let fake = MarkingFactory()
    let factory = FactorySends(address: { URL(string: "https://example.com") }, client: { _ in fake })
    let (delay, elapse) = AsyncStream.makeStream(of: Void.self)
    let thread = ThreadModel(
      memo: first, client: client, voice: UnavailableVoiceReplyCapture(),
      sendText: { text, _, _, _ in queuedReply(text) },
      now: { MemoFactory.now },
      sleep: { _ in
        for await _ in delay { return }
        throw CancellationError()
      }, factory: factory)
    await thread.load()
    #expect(thread.unread == 0)

    let reading = Task { await thread.read(after: .seconds(1)) }
    for _ in 0..<20 { await Task.yield() }
    #expect(fake.marks.isEmpty)
    elapse.yield()
    await reading.value
    elapse.yield()
    await thread.read(after: .seconds(1))

    #expect(fake.marks == [[7, 5]])
  }

  // MARK: Questions

  @Test("text typed while the newest reply asks something is its answer, not a new reply")
  func typedAnswer() async {
    var asking = memo("a", age: 100, reply: "Ready.")
    asking.replyAsk = ReplyAskRef(askId: AskSamples.reply.id)
    await client.seed(AskSamples.reply)
    let sends = Sends()
    let thread = await openedOn([asking], sends: sends)
    await thread.load()
    thread.replyBar.draft = "Tomorrow"
    await thread.sendDraft()
    #expect(sends.sent.isEmpty)
    let request = AnswerAskRequest(option: nil, text: "Tomorrow")
    #expect(await client.calls.contains(.answerAsk(id: AskSamples.reply.id, request: request)))
  }

  // MARK: Model preset

  @Test(
    "the reply bar shows what the server runs the next reply on: the newest memo's preset, then the thread's, and a pick wins"
  )
  func conversationPreset() async {
    let standard = ModelPreset(id: "standard", label: "Standard", detail: "Everyday", isDefault: true)
    let thorough = ModelPreset(id: "thorough", label: "Thorough", detail: "Thinking longer")
    var first = memo("a", age: 100, reply: "x")
    first.preset = "standard"
    var newest = memo("b", age: 10, state: .acted, reply: "y")
    newest.preset = "thorough"
    var thread = detail([first, newest])
    thread.thread.preset = "standard"
    await client.seed(thread)
    let store = PresetStore(
      client: client, cache: InMemoryPresetCache(PresetCatalog(items: [standard, thorough])))
    let sends = Sends()
    let model = ThreadModel(
      memo: first, client: client, voice: UnavailableVoiceReplyCapture(),
      sendText: { text, id, _, _ in await sends.send(text, id) }, presets: store, now: { MemoFactory.now })
    await model.load()

    #expect(model.shownPreset == thorough && model.showsPresetAlways, "a turn still running counts")
    model.choosePreset("standard")
    #expect(model.shownPreset == standard && !model.showsPresetAlways)
  }

  // MARK: Turns

  @Test("the anchor's own turns are on screen before the thread loads, and the loaded thread takes over in place")
  func answeredTurns() async {
    let first = memo("a", age: 100, reply: "**Hi**")
    let thread = await openedOn([first])
    #expect(thread.title == first.rowHeadline)
    #expect(thread.turns.map(\.id) == ["a.user", "a.reply"])
    #expect(thread.turns[1].content == .assistant("**Hi**", mermaid: [:]))

    await thread.load()
    #expect(thread.title == "Title")
    #expect(thread.turns.map(\.id) == ["a.user", "a.reply"])
    #expect(thread.turns.allSatisfy { $0.memoID == "a" })
  }

  @Test("a title repeats the text only as a whole word or a clipped start")
  func titleRepeats() {
    #expect(Memo.title("Plan für Freitag", repeats: "Plan für Freitag"))
    #expect(Memo.title("Plan für", repeats: "Plan für Freitag, Rechnung"), "ends where a word ends")
    #expect(Memo.title("Plan für Freitag", repeats: "Plan für Freitag, Rechnung"), "punctuation ends a word too")
    #expect(Memo.title("Planung für Frei…", repeats: "Planung für Freitag, Rechnung"), "a clip may cut a word")
    #expect(!Memo.title("Plan", repeats: "Planung für Freitag"), "a fragment of a word is a title of its own")
    #expect(!Memo.title("Rechnung", repeats: "Plan für Freitag, Rechnung"))
  }

  @Test("the title is Hermes' headline of the first turn, and New chat while that turn has none")
  func titleOfTheConversation() async {
    let running = memo("a", age: 10, state: .transcribed, inThread: false)
    #expect(model(anchor: running).title == "New chat")

    var answered = memo("a", age: 100, reply: "Hi")
    answered.summary = MemoSummary(headline: "Weekly plan", detail: "", spoken: "")
    let follow = memo("b", age: 10, state: .transcribed)
    let thread = await openedOn([answered, follow])
    await thread.load()
    #expect(thread.title == "Weekly plan")
  }

  @Test("a recording is a message before its transcript, under the id the transcript takes")
  func recordingBeforeItsTranscript() {
    let id = MemoID()
    let thread = model(anchor: .outgoingTake(id, startedAt: MemoFactory.now))
    #expect(thread.turns.map(\.id) == ["\(id.wireID).user"])
    #expect(thread.turns.first?.content == .user("Voice message"))
    #expect(thread.turns.first?.delivery == .waiting)
    #expect(thread.canType)
  }

  @Test("a message sent while a reply is written says it waits for that reply")
  func waitsForTheCurrentReply() async {
    let first = memo("a", age: 100, state: .transcribed)
    let second = memo("b", age: 10, state: .transcribed)
    let thread = await openedOn([first, second])
    await thread.load()
    let captions = thread.turns.compactMap { turn in
      if case .pending(_, let caption) = turn.content { caption } else { nil }
    }
    #expect(captions == [first.pendingCaption, "Waiting for the current reply"])
  }

  @Test(
    "a memo with a thread id loads its thread; one without refreshes the memo first and loads the thread once it has one"
  )
  func loadsTheThread() async {
    let first = memo("a", age: 100, reply: "x")
    let thread = await openedOn([first])
    await thread.load()
    #expect(await client.calls.contains(.thread(id: threadID)))
    #expect(await !client.calls.contains(.memo(id: "a")))

    let preAct = memo("p", age: 10, state: .transcribed, inThread: false)
    await client.seed(MemoDetail(memo: preAct, steps: []))
    let waiting = model(anchor: preAct)
    await waiting.load()
    #expect(await client.calls.contains(.memo(id: "p")))
    #expect(waiting.threadID == nil && waiting.detail == nil)
    #expect(waiting.turns.map(\.id) == ["p.user", "p.pending"])

    await client.seed(MemoDetail(memo: memo("p", age: 10, state: .notified, reply: "done"), steps: []))
    await client.seed(detail([memo("p", age: 10, state: .notified, reply: "done")]))
    await waiting.load()
    #expect(waiting.threadID == threadID && waiting.detail != nil)
    #expect(waiting.turns.map(\.id) == ["p.user", "p.reply"])
  }

  @Test("a memo still in the pipeline is a question with a pending answer that carries its progress")
  func pendingTurn() async {
    let thread = await openedOn([memo("a", age: 100, reply: "done"), memo("b", age: 10, state: .routed)])
    await thread.load()

    #expect(thread.turns.map(\.id) == ["a.user", "a.reply", "b.user", "b.pending"])
    guard case .pending(let progress, let caption) = thread.turns[3].content else {
      Issue.record("expected a pending turn")
      return
    }
    #expect(progress == StepProgress(completed: 1, total: 3))
    #expect(!caption.isEmpty)
  }

  @Test("when the reply lands the pending turn becomes the answer")
  func reveal() async {
    let thread = await openedOn([memo("a", age: 10, state: .routed)])
    await thread.load()
    #expect(thread.turns.map(\.id) == ["a.user", "a.pending"])

    await client.seed(detail([memo("a", age: 10, state: .acted, reply: "the answer")]))
    await thread.load()
    #expect(thread.turns.map(\.id) == ["a.user", "a.reply"])
    #expect(thread.turns[1].content == .assistant("the answer", mermaid: [:]))
  }

  @Test("a failed memo is a failed turn with the server's words")
  func failedTurn() async {
    let thread = await openedOn([memo("a", age: 10, state: .failed, error: "act failed: 503")])
    await thread.load()
    #expect(thread.turns.last?.content == .failed("act failed: 503"))
  }

  @Test("an answer carries the memo's Mermaid PNGs by fence index, as the memo's own assets")
  func mermaidAssets() async {
    let block = ReplyBlock(
      index: 1, width: 320, height: 140, svg: SchemeAssets(light: "s-l", dark: "s-d"),
      png: SchemeAssets(light: "p-l", dark: "p-d"))
    let thread = await openedOn([memo("a", age: 10, reply: "x", blocks: [block])])
    await thread.load()

    let expected = MermaidAsset(
      light: ReplyAssetRef(memoID: "a", assetID: "p-l"), dark: ReplyAssetRef(memoID: "a", assetID: "p-d"),
      width: 320, height: 140)
    #expect(thread.turns.last?.content == .assistant("x", mermaid: [1: expected]))
  }

  // MARK: Live

  private func delta(_ seq: Int, _ text: String, attempt: Int = 1, id: String = "a") -> ServerEvent {
    .memoDelta(MemoDelta(id: id, attempt: attempt, seq: seq, text: text))
  }

  private func activity(_ tool: String, attempt: Int = 1, id: String = "a") -> ServerEvent {
    .memoActivity(MemoActivity(id: id, attempt: attempt, tool: tool))
  }

  private func working(_ thread: ThreadModel) -> [String]? {
    guard case .working(let live)? = thread.turns.last?.content else { return nil }
    return live.steps.map(\.title)
  }

  /// The streamed text of the last turn and the titles of the steps above it.
  private func streaming(_ thread: ThreadModel) -> (text: String, steps: [String])? {
    guard case .streaming(let text, let live)? = thread.turns.last?.content else { return nil }
    return (text, live?.steps.map(\.title) ?? [])
  }

  @Test("the tools and the streamed reply of a running memo show live, and the final reply replaces them in place")
  func liveTurn() async {
    let running = memo("a", age: 10, state: .transcribed)
    let thread = await openedOn([running])
    await client.seed(MemoDetail(memo: running, steps: []))
    await thread.load()
    guard case .pending = thread.turns.last?.content else {
      Issue.record("expected the dashes")
      return
    }

    await thread.apply(activity("terminal"))
    #expect(working(thread) == [ToolActivityText.label(for: "terminal")])
    #expect(thread.turns.last?.id == "a.pending")
    await thread.apply(activity("web"))
    #expect(working(thread)?.count == 2)

    await thread.apply(delta(1, "Hello"))
    #expect(thread.turns.last?.id == "a.reply")
    let titles = ["terminal", "web"].map(ToolActivityText.label(for:))
    #expect(streaming(thread)?.text == "Hello" && streaming(thread)?.steps == titles)
    await thread.apply(delta(2, " world"))
    #expect(streaming(thread)?.text == "Hello world" && streaming(thread)?.steps == titles)
    await thread.apply(delta(2, " world"))
    #expect(streaming(thread)?.text == "Hello world")

    // A new attempt starts over: the tool list again.
    await thread.apply(activity("terminal", attempt: 2))
    #expect(working(thread) == [ToolActivityText.label(for: "terminal")])

    // The reply lands: the same id, now the answer.
    await thread.apply(delta(1, "Hello", attempt: 2))
    let done = memo("a", age: 10, state: .acted, reply: "Hello world")
    await client.seed(detail([done]))
    await client.seed(MemoDetail(memo: done, steps: []))
    await thread.load()
    #expect(thread.turns.map(\.id) == ["a.user", "a.reply"])
    #expect(thread.turns.last?.content == .assistant("Hello world", mermaid: [:]))
  }

  @Test("events of a memo outside the conversation are ignored")
  func foreignEvents() async {
    let running = memo("a", age: 10, state: .transcribed)
    let thread = await openedOn([running])
    await thread.load()
    await thread.apply(activity("terminal", id: "other"))
    await thread.apply(delta(1, "x", id: "other"))
    guard case .pending = thread.turns.last?.content else {
      Issue.record("expected the dashes")
      return
    }
  }

  @Test("a screen that opens mid-turn shows the memo's partial reply, and the deltas that follow append")
  func openedMidTurn() async {
    let running = memo("a", age: 10, state: .transcribed)
    let thread = await openedOn([running])
    await client.seed(
      MemoDetail(memo: running, steps: [], partialReply: PartialReply(attempt: 3, seq: 4, text: "So far")))
    await thread.load()
    #expect(streaming(thread)?.text == "So far" && streaming(thread)?.steps == [])

    await thread.apply(delta(4, "old", attempt: 3))
    await thread.apply(delta(5, " more", attempt: 3))
    #expect(streaming(thread)?.text == "So far more" && streaming(thread)?.steps == [])
  }

  @Test("a delta that skips ahead stays hidden until the partial reply is fetched again")
  func gapHidesUntilSeeded() async {
    let running = memo("a", age: 10, state: .transcribed)
    let thread = await openedOn([running])
    await client.seed(MemoDetail(memo: running, steps: []))
    await thread.load()
    await thread.apply(delta(5, "tail"))
    guard case .pending = thread.turns.last?.content else {
      Issue.record("a gap must not show text")
      return
    }
    await client.seed(
      MemoDetail(memo: running, steps: [], partialReply: PartialReply(attempt: 1, seq: 6, text: "whole base")))
    await thread.apply(.ready)
    #expect(streaming(thread)?.text == "whole base")
  }

  @Test("opening a running conversation asks for its memo once and its thread once, whatever happened before")
  func opensWithOneFetch() async {
    let history = HistoryModel(client: client)
    let running = memo("a", age: 10, state: .transcribed)
    let earlier = memo("b", age: 100, reply: "x")
    await client.seed(detail([earlier, running]))
    await client.seed(
      MemoDetail(memo: running, steps: [], partialReply: PartialReply(attempt: 1, seq: 2, text: "So far")))
    await client.seed(MemoDetail(memo: earlier, steps: []))
    await history.load()
    for id in ["a", "b"] {
      await history.handle(.memoUpdated(MemoEvent(id: id, state: .transcribed, at: MemoFactory.now)))
    }
    // The first turn has no thread yet as far as this screen knows.
    let thread = model(anchor: memo("a", age: 10, state: .transcribed, inThread: false))
    func token() -> Int {
      history.conversationRevision(thread: thread.threadID, anchor: thread.anchor.id, memos: thread.revisions)
    }
    let start = await client.calls.count
    let opened = token()
    await thread.load(counts: history.revisions)

    #expect(await Array(client.calls.dropFirst(start)) == [.memo(id: "a"), .thread(id: threadID)])
    #expect(token() == opened, "the load does not start itself again")
    #expect(streaming(thread)?.text == "So far")

    await history.handle(.memoUpdated(MemoEvent(id: "b", state: .notified, at: MemoFactory.now)))
    #expect(token() != opened, "a later event of any of its memos reloads it")
  }

  @Test("ready forgets the live turns and fetches the partial reply again")
  func readyResets() async {
    let running = memo("a", age: 10, state: .transcribed)
    let thread = await openedOn([running])
    await client.seed(MemoDetail(memo: running, steps: []))
    await thread.load()
    await thread.apply(activity("terminal"))
    #expect(working(thread) != nil)

    await thread.apply(.ready)
    guard case .pending = thread.turns.last?.content else {
      Issue.record("expected the dashes after a reconnect")
      return
    }
    await client.seed(
      MemoDetail(memo: running, steps: [], partialReply: PartialReply(attempt: 1, seq: 2, text: "Again")))
    await thread.apply(.ready)
    #expect(streaming(thread)?.text == "Again")
    let fetches = await client.calls.count { $0 == .memo(id: "a") }
    #expect(fetches >= 3)
  }

  @Test("a reply that landed while the stream was down shows at ready, with no memo event")
  func readyShowsReplyThatLandedWhileDown() async {
    let thread = await openedOn([memo("a", age: 10, state: .routed)])
    await thread.load()
    guard case .pending = thread.turns.last?.content else {
      Issue.record("expected the memo to be in progress")
      return
    }

    await client.seed(detail([memo("a", age: 10, state: .acted, reply: "the answer")]))
    await thread.apply(.ready)
    #expect(thread.turns.map(\.id) == ["a.user", "a.reply"])
    #expect(thread.turns[1].content == .assistant("the answer", mermaid: [:]))
  }

  @Test("a reconnect in mid-turn shows the steps taken so far, from when act began, and the next event carries on")
  func reconnectKeepsSteps() async {
    var running = memo("a", age: 10, state: .transcribed)
    running.activity = [
      AgentStep(step: 1, tool: "terminal", state: "done", title: "build check", detail: "read flow", ms: 900),
      AgentStep(step: 2, tool: "web", state: "started", title: "Searching the web"),
    ]
    let began = MemoFactory.now.addingTimeInterval(-42)
    let act = StepEntry(step: .act, status: .running, startedAt: began)
    let thread = await openedOn([running])
    await client.seed(MemoDetail(memo: running, steps: [act]))
    await thread.load()
    await thread.apply(.ready)
    guard case .working(let live)? = thread.turns.last?.content else {
      Issue.record("expected the steps list")
      return
    }
    #expect(live.steps.map(\.title) == ["build check", "Searching the web"])
    #expect(live.steps.map(\.state) == [.done, .running])
    #expect(live.startedAt == began)
    #expect(live.steps.first?.seconds == 0.9 && live.steps.first?.detail == "read flow")

    await thread.apply(
      .memoActivity(
        MemoActivity(id: "a", attempt: 4, tool: "web", step: 2, state: "done", title: "Searching the web", ms: 2_100)))
    guard case .working(let next)? = thread.turns.last?.content else {
      Issue.record("expected the steps list")
      return
    }
    #expect(next.steps.map(\.state) == [.done, .done] && next.startedAt == began)
  }

  @Test("a finished reply carries its steps as the quiet line; an old one only its tool names")
  func recapOfAFinishedReply() async {
    var done = memo("a", age: 10, reply: "Done.")
    done.activity = [
      AgentStep(step: 1, tool: "terminal", state: "done", title: "build check", ms: 1_500),
      AgentStep(step: 2, tool: "commentary", state: "done", title: "Looks fine."),
      AgentStep(step: 3, tool: "web", state: "started", title: "Searching the web", ms: 500),
    ]
    var old = memo("b", age: 5, reply: "Also done.")
    old.actions = ["terminal", "web"]
    let plain = memo("c", age: 2, reply: "No tools.")
    let thread = await openedOn([done, old, plain])
    await thread.load()
    let recaps = thread.turns.compactMap { turn -> ActivityRecap? in
      if case .assistant(_, _, _, let recap) = turn.content { recap } else { nil }
    }
    #expect(recaps.count == 2, "a reply that took no step has no line")
    #expect(recaps[0].stepCount == 2 && recaps[0].seconds == 2.0 && recaps[0].canOpen)
    #expect(recaps[0].steps.map(\.state) == [.done, .done, .done], "nothing runs in a finished reply")
    #expect(recaps[1].toolNames == ["terminal", "web"] && !recaps[1].canOpen)
  }

  // MARK: Loading

  @Test("a failed load says so over the anchor's turns, and the next good load takes it back")
  func failedLoad() async {
    let first = memo("a", age: 10, reply: "x")
    let thread = await openedOn([first])
    await client.enqueueFailure(.unexpectedStatus(500), for: .thread)
    await thread.load()
    #expect(thread.loadFailed && thread.detail == nil && thread.turns.count == 2)
    #expect(thread.loadNotice == "Could not load the conversation")

    await thread.load()
    #expect(!thread.loadFailed && thread.detail != nil && thread.loadNotice == nil)

    await client.enqueueFailure(.unexpectedStatus(500), for: .thread)
    await thread.load()
    #expect(thread.loadFailed && thread.turns.count == 2)
    #expect(thread.loadNotice?.hasPrefix("Offline. As of ") == true)
  }

  // MARK: Messages still in the outbox

  private func userTurns(_ thread: ThreadModel) -> [ConversationTurn] {
    thread.turns.filter { if case .user = $0.content { true } else { false } }
  }

  /// A conversation `t` with one answered memo, whose replies go through the app's own senders into `rig`'s outbox.
  private func outboxThread(_ rig: OutboxRig, clock: Clock = Clock(MemoFactory.now)) async -> ThreadModel {
    let first = memo("a", age: 100, reply: "x")
    await client.seed(detail([first]))
    let thread = ThreadModel(
      memo: first, client: client, voice: rig.voice(seconds: 3),
      sendText: CompositionRoot.typedReplySender(outbox: rig.service), now: { clock.now },
      sendPictures: CompositionRoot.pictureReplySender(outbox: rig.service), outbox: rig.service)
    await thread.load()
    return thread
  }

  /// The server's thread with the reply `id` in it.
  private func land(_ id: String) async {
    await client.seed(detail([memo("a", age: 100, reply: "x"), memo(id, age: 1, state: .transcribed)]))
  }

  @Test("a queued text reply stays as one message that says it is sending, and stays one once the server holds it")
  func queuedText() async throws {
    let rig = OutboxRig(client: client)
    let thread = await outboxThread(rig)
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)

    thread.replyBar.draft = "later"
    await thread.sendDraft()

    #expect(userTurns(thread).map(\.content) == [.user("question a"), .user("later")])
    #expect(userTurns(thread).last?.delivery == .waiting)
    #expect(!thread.turns.contains { $0.id.hasSuffix("pending") })
    let id = try #require(userTurns(thread).last?.memoID)

    await thread.load()
    #expect(userTurns(thread).count == 2, "a load without it keeps it")

    await land(id)
    await thread.load()
    #expect(userTurns(thread).count == 2)
    #expect(userTurns(thread).last?.delivery == nil)
  }

  @Test("pictures sent offline stand as a message named by their count")
  func queuedPictures() async throws {
    let rig = OutboxRig(client: client)
    let thread = await outboxThread(rig)
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .uploadImage)

    thread.replyBar.tray.restore([PreparedPicture(jpeg: Data([1, 2, 3]), width: 30, height: 20, thumbnail: Data([1]))])
    await thread.sendDraft()

    #expect(userTurns(thread).count == 2)
    #expect(userTurns(thread).last?.content == .user(OutboxService.picturesTitle(1)))
    #expect(userTurns(thread).last?.delivery == .waiting)
  }

  @Test("a voice reply recorded offline stands as one message, and stays one once the server holds it")
  func queuedVoice() async throws {
    let rig = OutboxRig(client: client)
    let clock = Clock(MemoFactory.now)
    let thread = await outboxThread(rig, clock: clock)
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .createMemo)

    thread.beginVoice()
    #expect(await waitForCondition { thread.replyBar.recordingStartedAt != nil })
    clock.now = MemoFactory.now.addingTimeInterval(3)
    await thread.endVoice(cancelled: false)

    #expect(userTurns(thread).map(\.content) == [.user("question a"), .user("Voice message")])
    #expect(userTurns(thread).last?.delivery == .waiting)
    let id = try #require(userTurns(thread).last?.memoID)

    await land(id)
    await thread.load()
    #expect(userTurns(thread).count == 2)
  }

  @Test("a conversation opened again shows what waits in the outbox, and drops it once it is discarded")
  func reopened() async throws {
    let rig = OutboxRig(client: client)
    let first = await outboxThread(rig)
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)
    first.replyBar.draft = "later"
    await first.sendDraft()

    let again = ThreadModel(
      memo: memo("a", age: 100, reply: "x"), client: client, voice: UnavailableVoiceReplyCapture(),
      sendText: { _, _, _, _ in .failed }, outbox: rig.service)
    await again.load()
    #expect(userTurns(again).map(\.content) == [.user("question a"), .user("later")])
    #expect(userTurns(again).last?.delivery == .waiting)

    let id = try #require(userTurns(again).last?.memoID.flatMap(UUID.init(uuidString:)))
    await rig.service.discard(id)
    await again.syncOutbox()
    #expect(userTurns(again).map(\.content) == [.user("question a")])
  }

  @Test("a refused voice reply says it was not sent, and Retry sends it")
  func refusedVoice() async throws {
    let rig = OutboxRig(client: client)
    let clock = Clock(MemoFactory.now)
    let thread = await outboxThread(rig, clock: clock)
    await client.enqueueFailure(
      .server(status: 404, body: ErrorBody(error: .notFound, message: "no thread")), for: .createMemo)

    thread.beginVoice()
    #expect(await waitForCondition { thread.replyBar.recordingStartedAt != nil })
    clock.now = MemoFactory.now.addingTimeInterval(3)
    await thread.endVoice(cancelled: false)
    let turn = try #require(userTurns(thread).last)
    guard case .notSent = turn.delivery else {
      Issue.record("expected the reply to say it was not sent")
      return
    }

    await thread.resend(memoID: try #require(turn.memoID))
    #expect(await rig.drain())
    await thread.syncOutbox()
    #expect(userTurns(thread).count == 2)
    #expect(userTurns(thread).last?.delivery != turn.delivery)
  }

  @Test("a memo sent from this screen shows at once as a question with its pending answer, once")
  func didSend() async {
    let thread = await openedOn([memo("a", age: 100, reply: "x")])
    await thread.load()
    let sent = memo("b", age: 1, state: .transcribed)
    thread.didSend(sent)
    thread.didSend(sent)
    #expect(thread.turns.map(\.id) == ["a.user", "a.reply", "b.user", "b.pending"])
    #expect(thread.memoIDs == ["a", "b"])
  }

  @Test("a fetch that was in flight when a memo was sent does not drop that memo when it lands")
  func staleLoad() async {
    let thread = await openedOn([memo("a", age: 100, reply: "x")])
    await thread.load()

    let gate = await client.hold(.thread)
    let loading = Task { await thread.load() }
    #expect(await waitUntilHeld(gate))
    thread.didSend(memo("b", age: 1, state: .transcribed))
    gate.release()
    await loading.value

    #expect(thread.memoIDs == ["a", "b"])
  }

  // MARK: Details and retry

  @Test("the memos of the conversation, oldest first, are what the Details sheet steps through")
  func memosOldestFirst() async {
    let thread = await openedOn([memo("a", age: 100, reply: "x"), memo("b", age: 10, reply: "y")])
    #expect(thread.memos.map(\.id) == ["a"], "the anchor alone until the thread loads")
    await thread.load()
    #expect(thread.memos.map(\.id) == ["a", "b"])
  }

  @Test("Retry under a failed turn restarts the failed step and reloads the conversation")
  func retryFromTheConversation() async {
    let failed = Memo(
      id: "f", mode: .hermes, device: "iphone", startedAt: MemoFactory.now, state: .failed, failedStep: .act,
      error: "boom", transcript: "question f", threadId: threadID, isTyped: true, createdAt: MemoFactory.now,
      updatedAt: MemoFactory.now)
    let thread = await openedOn([memo("a", age: 100, reply: "x"), failed])
    await thread.load()
    #expect(thread.turns.map(\.id).contains("f.failed"))

    await client.seed(MemoFactory.detail(failed, steps: []))
    let detail = MemoDetailModel(
      memo: failed, client: client, media: FakeMediaSource(), speech: SpeechPlayer(), pasteboard: FakePasteboard())
    await thread.retry(detail)
    #expect(await client.calls.contains(.retryMemo(id: "f", request: RetryMemoRequest(from: .act))))
    #expect(thread.failure == nil)
  }

  // MARK: Stop

  @Test("Stop on a running answer calls the server, and the turn reads stopped above the text it had")
  func stopRunningTurn() async {
    let running = memo("a", age: 10, state: .transcribed)
    let thread = await openedOn([running])
    await client.seed(MemoDetail(memo: running, steps: []))
    await thread.load()
    await thread.apply(activity("terminal"))
    #expect(working(thread) != nil)

    await thread.stop(memoID: "a")

    #expect(await client.calls.contains(.stopMemo(id: "a")))
    #expect(thread.memo(id: "a")?.stopped == true)
    #expect(thread.failure == nil && thread.stopping.isEmpty)
  }

  @Test("a turn stopped before any text is the line alone, not a pending answer")
  func stoppedWithoutText() async {
    var stopped = memo("a", age: 10)
    stopped.stopped = true
    let thread = await openedOn([stopped])
    await thread.load()
    #expect(thread.turns.map(\.id) == ["a.user", "a.reply"])
    #expect(thread.turns.last?.isStopped == true)
    #expect(thread.turns.last?.content == .assistant("", mermaid: [:]))
  }

  @Test("Stop with nothing left to stop reads the conversation again, without a toast")
  func stopWhenNotRunning() async {
    let done = memo("a", age: 10, reply: "x")
    let thread = await openedOn([done])
    await client.seed(MemoDetail(memo: done, steps: []))
    await thread.load()

    await thread.stop(memoID: "a")

    #expect(thread.failure == nil && thread.stopping.isEmpty)
    #expect(await client.calls.filter { $0 == .thread(id: threadID) }.count == 2)
  }

  @Test("Stop that does not reach the server says so and can be tapped again")
  func stopFails() async {
    let thread = await openedOn([memo("a", age: 10, state: .transcribed)])
    await client.enqueueFailure(.unexpectedStatus(503), for: .stopMemo)

    await thread.stop(memoID: "a")

    #expect(thread.failure != nil && thread.stopping.isEmpty)
  }

  // MARK: Typed reply

  @Test(
    "who can type: a conversation with a thread, or a first memo still on its way; not a deleted or an ended one without a thread"
  )
  func canType() {
    #expect(model(anchor: memo("a", age: 10)).canType)
    #expect(model(anchor: memo("b", age: 10, state: .received, inThread: false)).canType)
    #expect(!model(anchor: memo("c", age: 10, state: .failed, error: "x", inThread: false)).canType)
    var gone = memo("d", age: 10)
    gone.deletedAt = MemoFactory.now
    #expect(!model(anchor: gone).canType)
  }

  @Test("a typed reply goes into the thread and appears in place with its pending answer; History is told")
  func typedSendInPlace() async {
    let sends = Sends()
    let thread = await openedOn([memo("a", age: 100, reply: "x")], sends: sends)
    await thread.load()
    var told: [String] = []
    thread.onSent = { told.append($0.id) }
    sends.result = .sent(memo("b", age: 1, state: .transcribed))

    thread.replyBar.draft = "  and then?  "
    await thread.sendDraft()

    #expect(sends.sent == ["t:and then?"])
    #expect(thread.replyBar.draft.isEmpty)
    #expect(thread.turns.map(\.id) == ["a.user", "a.reply", "b.user", "b.pending"])
    #expect(told == ["b"])
  }

  @Test("a queued reply says so; a reply that could not go out comes back into the field with a toast")
  func queuedAndFailed() async {
    let sends = Sends()
    let thread = await openedOn([memo("a", age: 100, reply: "x")], sends: sends)
    await thread.load()

    sends.result = nil
    thread.replyBar.draft = "one"
    await thread.sendDraft()
    #expect(thread.failure != nil && thread.replyBar.draft.isEmpty)
    thread.dismissFailure()

    sends.result = .failed
    thread.replyBar.draft = "two"
    await thread.sendDraft()
    #expect(thread.replyBar.draft == "two" && thread.failure != nil)
  }

  @Test("a blank draft sends nothing")
  func blankDraft() async {
    let sends = Sends()
    let thread = await openedOn([memo("a", age: 100, reply: "x")], sends: sends)
    thread.replyBar.draft = "   "
    await thread.sendDraft()
    #expect(sends.sent.isEmpty)
  }

  // MARK: Held reply

  private func preAct(_ state: MemoState = .transcribed, error: String? = nil) async -> Memo {
    let anchor = memo("p", age: 10, state: state, error: error, inThread: false)
    await client.seed(MemoDetail(memo: anchor, steps: []))
    return anchor
  }

  @Test("before act a reply is held on the device, shown as a turn that waits, and sent once the memo has a thread")
  func heldThenSent() async {
    let sends = Sends()
    let anchor = await preAct()
    let thread = model(anchor: anchor, sends: sends)
    await thread.load()

    thread.replyBar.draft = "hello"
    await thread.sendDraft()
    #expect(sends.sent.isEmpty && thread.replyBar.draft.isEmpty)
    #expect(thread.turns.suffix(2).map(\.id) == ["held.user", "held.pending"])
    #expect(thread.turns.suffix(2).allSatisfy { $0.memoID == nil })
    #expect(thread.turns.suffix(2).first?.content == .user("hello"))

    // A second reply while one is held joins it.
    thread.replyBar.draft = "again"
    await thread.sendDraft()
    #expect(thread.turns.filter { $0.id == "held.user" }.map(\.content) == [.user("hello\nagain")])

    let acted = memo("p", age: 10, state: .notified, reply: "done")
    await client.seed(MemoDetail(memo: acted, steps: []))
    await client.seed(detail([acted]))
    sends.result = .sent(memo("q", age: 1, state: .transcribed))
    await thread.load()

    #expect(sends.sent == ["t:hello\nagain"])
    #expect(thread.turns.map(\.id) == ["p.user", "p.reply", "q.user", "q.pending"])
    #expect(thread.failure == nil)
  }

  @Test("a held reply is on disk before the screen goes away")
  func heldIsOnDisk() async {
    let url = FileManager.default.temporaryDirectory.appending(path: "held-\(UUID().uuidString)/held-replies.json")
    let queue = HeldReplyQueue(client: client, url: url, sendReply: { reply, _ in queuedReply(reply.text) })
    let thread = ThreadModel(
      memo: await preAct(), client: client, voice: UnavailableVoiceReplyCapture(),
      sendText: { text, _, _, _ in queuedReply(text) },
      now: { MemoFactory.now }, heldReplies: queue)
    thread.replyBar.draft = "hello"
    await thread.sendDraft()

    let relaunched = HeldReplyQueue(client: client, url: url, sendReply: { reply, _ in queuedReply(reply.text) })
    #expect(relaunched.pending(anchorID: "p").map(\.text) == ["hello"])
  }

  @Test("a first memo that ends without a thread gives the held reply back with a toast")
  func heldRestored() async {
    let sends = Sends()
    let anchor = await preAct()
    let thread = model(anchor: anchor, sends: sends)
    thread.replyBar.draft = "hello"
    await thread.sendDraft()
    #expect(thread.turns.contains { $0.id == "held.user" })

    await client.seed(
      MemoDetail(memo: memo("p", age: 10, state: .failed, error: "act failed", inThread: false), steps: []))
    await thread.load()

    #expect(sends.sent.isEmpty)
    #expect(thread.replyBar.draft == "hello")
    #expect(!thread.turns.contains { $0.id.hasPrefix("held.") })
    #expect(thread.failure != nil)
    #expect(!thread.canType)
  }

  // MARK: Receiver

  /// A conversation whose answered memo `a` came from the chat 12, on a server that takes `to`.
  private func chatThread(
    _ rig: OutboxRig, timers: ToastTimers, voice: OutboxVoiceReplyCapture? = nil, clock: Clock = Clock(MemoFactory.now)
  ) async -> ThreadModel {
    var first = memo("a", age: 100, reply: "x")
    first.chat = MemoChat(number: 12, message: 1, title: "Ship", url: "https://example.com/chats/12")
    await client.seed(detail([first]))
    let thread = ThreadModel(
      memo: first, client: client, voice: voice ?? rig.voice(),
      sendText: CompositionRoot.typedReplySender(outbox: rig.service), now: { clock.now },
      sleep: { try await timers.sleep($0) },
      factory: FactorySends(address: { nil }, offersChats: { true }), outbox: rig.service)
    await thread.load()
    return thread
  }

  /// A take of three seconds, released with the app on screen unless `sendsAtOnce`.
  private func speak(_ thread: ThreadModel, clock: Clock, sendsAtOnce: Bool = false) async {
    thread.beginVoice()
    #expect(await waitForCondition { thread.replyBar.recordingStartedAt != nil })
    clock.now = clock.now.addingTimeInterval(3)
    await thread.endVoice(cancelled: false, sendsAtOnce: sendsAtOnce)
  }

  private func sentReceivers() async -> [MemoReceiver?] {
    await client.calls.compactMap {
      switch $0 {
      case .createTextMemo(let request): .some(request.to)
      case .createMemo(let request): .some(request.to)
      default: nil
      }
    }
  }

  private func completions() async -> Int {
    await client.calls.count { if case .completeMemo = $0 { true } else { false } }
  }

  @Test("a reply in a chat's conversation is created with to the chat; switched to Hermes, without")
  func replyNamesItsReceiver() async {
    let rig = OutboxRig(client: client)
    let thread = await chatThread(rig, timers: ToastTimers())
    #expect(thread.offersReceiver && thread.receiverChat?.title == "Ship")

    thread.replyBar.draft = "to the chat"
    await thread.sendDraft()
    thread.switchReceiver()
    #expect(thread.receiverChat == nil)
    thread.replyBar.draft = "to Hermes"
    await thread.sendDraft()

    #expect(await rig.drain())
    #expect(await sentReceivers() == [.chat(12), nil])
  }

  @Test("a spoken reply to a chat waits on its card and goes out when the clock runs out")
  func spokenReplyWaits() async {
    let rig = OutboxRig(client: client)
    let timers = ToastTimers()
    let clock = Clock(MemoFactory.now)
    let thread = await chatThread(rig, timers: timers, clock: clock)

    await speak(thread, clock: clock)
    #expect(thread.replyBar.held?.receiver == "Ship")
    await timers.waitForSleeps(1)
    await (try? await rig.stack.outbox())?.settled()
    #expect(await completions() == 0)

    #expect(timers.durations == [.seconds(3)])
    timers.fire(0)
    #expect(await waitForCondition { await completions() == 1 })
    #expect(thread.replyBar.held == nil)
    #expect(await sentReceivers() == [.chat(12)])
  }

  @Test("Edit stops the clock, puts the device's words in the field and drops the take")
  func editStopsTheClock() async {
    let rig = OutboxRig(client: client)
    let timers = ToastTimers()
    let clock = Clock(MemoFactory.now)
    let voice = rig.voice(words: "ship it on Friday")
    let thread = await chatThread(rig, timers: timers, voice: voice, clock: clock)

    thread.beginVoice()
    #expect(await waitForCondition { thread.replyBar.recordingStartedAt != nil })
    #expect(await waitForCondition { voice.preview?.finalized.isEmpty == false })
    clock.now = clock.now.addingTimeInterval(3)
    await thread.endVoice(cancelled: false)
    #expect(thread.replyBar.held?.words == "ship it on Friday")
    await timers.waitForSleeps(1)
    await thread.replyBar.editHeld()
    timers.fire(0)
    await timers.settle()

    #expect(thread.replyBar.held == nil)
    #expect(thread.replyBar.draft == "ship it on Friday")
    #expect(await rig.drain())
    #expect(await completions() == 0)
  }

  @Test("backgrounded, a spoken reply to a chat sends at once")
  func backgroundedSendsAtOnce() async {
    let rig = OutboxRig(client: client)
    let clock = Clock(MemoFactory.now)
    let thread = await chatThread(rig, timers: ToastTimers(), clock: clock)

    // Released while the app is away: no card.
    await speak(thread, clock: clock, sendsAtOnce: true)
    #expect(thread.replyBar.held == nil)
    #expect(await rig.drain())
    #expect(await completions() == 1)

    // The app goes away while the card counts down.
    await speak(thread, clock: clock)
    #expect(thread.replyBar.held != nil)
    await thread.replyBar.sendHeld()
    #expect(await rig.drain())
    #expect(await completions() == 2)
  }

  // MARK: Voice

  /// The real voice capture over the fake stack: a take is a fake recorder, the outbox and the fake API.
  private func fakeVoice(seconds: Double = 3) -> OutboxVoiceReplyCapture {
    OutboxRig(client: client).voice(seconds: seconds)
  }

  @Test("voice waits for a thread id: the control is off and a hold does nothing before act")
  func voiceNeedsAThread() async {
    let anchor = await preAct()
    let thread = model(anchor: anchor, voice: fakeVoice())
    #expect(!thread.canRecordVoice)
    thread.beginVoice()
    #expect(thread.replyBar.voiceStartedAt == nil)

    let withThread = model(anchor: memo("a", age: 10, reply: "x"), voice: fakeVoice())
    #expect(withThread.canRecordVoice)
  }

  @Test("without capture the control is unavailable")
  func voiceUnavailable() {
    let thread = model(anchor: memo("a", age: 10, reply: "x"))
    #expect(!thread.canRecordVoice)
  }

  @Test("a voice reply from the first turn is bound to the thread; the take becomes a memo that joins it and History")
  func voiceReply() async throws {
    let first = memo("a", age: 100, reply: "x")
    await client.seed(detail([first]))
    let voice = fakeVoice()
    let clock = Clock(MemoFactory.now)
    let thread = model(anchor: first, voice: voice, now: { clock.now })
    var told: [String] = []
    thread.onSent = { told.append($0.id) }
    await thread.load()

    thread.beginVoice()
    // The release comes after the microphone has started, as in the app: the take's clock starts there.
    #expect(await waitForCondition { thread.replyBar.recordingStartedAt != nil })
    #expect(thread.replyBar.voiceStartedAt == MemoFactory.now)
    clock.now = MemoFactory.now.addingTimeInterval(3)
    await thread.endVoice(cancelled: false)

    #expect(voice.requests == [VoiceReplyRequest(threadId: threadID, mode: .hermes)])
    let sent = try #require(thread.detail?.memos.last)
    #expect(sent.id != "a" && sent.threadId == threadID && sent.mode == .hermes)
    #expect(told == [sent.id])
    #expect(thread.replyBar.voiceStartedAt == nil)
    #expect(thread.turns.last?.memoID == sent.id)
  }

  // MARK: Toast

  @Test("every notice of the reply bar becomes a toast in its own words")
  func noticesBecomeToasts() {
    let thread = model(anchor: memo("a", age: 10, reply: "x"))
    let notices: [ReplyBarModel.Notice] = [
      .couldNotStartRecording, .tooShort, .recordingFailed, .voiceFailed, .queued, .cutShort, .pictureMissing,
      .notSent("no thread"), .several([.cutShort, .notSent("no thread")]),
    ]
    var messages: [String] = []
    for notice in notices {
      thread.replyBar.onNotice(notice)
      messages.append(thread.failure?.message ?? "")
    }
    #expect(messages.allSatisfy { !$0.isEmpty })
    #expect(Set(messages).count == notices.count)
    // Said together with "not sent", the cut-short part does not claim the recording was sent.
    #expect(messages.last == "The recording stopped early. Not sent: no thread. It waits in Settings.")
  }

  @Test("a newer toast is not hidden by the timer of the toast it replaced, even with the same words")
  func newerToastKeepsItsOwnTimer() async {
    let timers = ToastTimers()
    let thread = model(anchor: memo("a", age: 10, reply: "x"), sleep: { try await timers.sleep($0) })

    thread.replyBar.onNotice(.tooShort)
    let first = thread.failure
    thread.replyBar.onNotice(.tooShort)
    let second = thread.failure
    #expect(first != nil && second != nil && first?.message == second?.message && first?.id != second?.id)
    await timers.waitForSleeps(2)

    timers.fire(0)
    await timers.settle()
    #expect(thread.failure == second, "the first toast's timer was cancelled with the toast")

    timers.fire(1)
    #expect(await timers.until { thread.failure == nil })
  }

  @Test("dismissing a toast cancels its timer, so it cannot hide the next one")
  func dismissCancelsTheTimer() async {
    let timers = ToastTimers()
    let thread = model(anchor: memo("a", age: 10, reply: "x"), sleep: { try await timers.sleep($0) })

    thread.replyBar.onNotice(.tooShort)
    await timers.waitForSleeps(1)
    thread.dismissFailure()
    #expect(thread.failure == nil)

    thread.replyBar.onNotice(.tooShort)
    let next = thread.failure
    await timers.waitForSleeps(2)
    timers.fire(0)
    await timers.settle()
    #expect(thread.failure == next)

    timers.fire(1)
    #expect(await timers.until { thread.failure == nil })
  }
}

/// A clock the test moves by hand.
private final class Clock {
  var now: Date
  init(_ now: Date) { self.now = now }
}
