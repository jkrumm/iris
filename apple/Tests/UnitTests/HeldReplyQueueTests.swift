import Foundation
import IrisCapture
import IrisCore
import Testing

@testable import Iris

@MainActor
@Suite("HeldReplyQueue")
struct HeldReplyQueueTests {
  let client = FakeAPIClient(now: { MemoFactory.now })
  let timers = ToastTimers()
  let sends = Sends()
  let sent = SentMemos()
  /// Kept by the suite: the queue holds a screen weakly.
  let screen = Screen()
  let url = FileManager.default.temporaryDirectory.appending(path: "held-\(UUID().uuidString)/held-replies.json")

  /// What the queue was asked to send, and how it answers.
  final class Sends {
    var requests: [HeldReplyQueue.Reply] = []
    /// `nil`: the reply waits in the outbox.
    var result: TypedReplyResult?
    /// Requests from this one on (0: the first) get no answer, as when the app is killed during the send.
    var hangsFrom = Int.max

    var sent: [String] { requests.map { "\($0.threadID ?? "-"):\($0.text)" } }

    func send(_ reply: HeldReplyQueue.Reply) async -> TypedReplyResult {
      requests.append(reply)
      if requests.count > hangsFrom { try? await Task.sleep(for: .seconds(3600)) }
      return result ?? queuedReply(reply.text)
    }
  }

  final class SentMemos {
    var ids: [String] = []
  }

  /// A conversation on screen.
  final class Screen {
    var results: [TypedReplyResult] = []
  }

  private func queue(server: @escaping () -> String? = { "a" }) -> HeldReplyQueue {
    let queue = HeldReplyQueue(
      client: client, url: url, serverKey: server, sendReply: { [sends] reply, _ in await sends.send(reply) },
      now: { MemoFactory.now }, sleep: { [timers] in try await timers.sleep($0) })
    queue.onSent = { [sent] in sent.ids.append($0.id) }
    return queue
  }

  private func thread(_ anchor: Memo, on queue: HeldReplyQueue, drafts: DraftStore? = nil) -> ThreadModel {
    ThreadModel(
      memo: anchor, client: client, voice: UnavailableVoiceReplyCapture(), sendText: { _, _, _, _ in .failed },
      now: { MemoFactory.now }, heldReplies: queue, drafts: drafts)
  }

  /// The first memo before `act`: no thread yet.
  private func preAct() async -> Memo {
    let anchor = MemoFactory.memo("p", state: .transcribed, typed: true)
    await client.seed(MemoDetail(memo: anchor, steps: []))
    return anchor
  }

  private func giveThread() async {
    await client.seed(MemoDetail(memo: MemoFactory.memo("p", state: .notified, typed: true, threadId: "t"), steps: []))
  }

  private func memoPolls() async -> Int {
    await client.calls.filter { $0 == .memo(id: "p") }.count
  }

  private func failed(_ queue: HeldReplyQueue, anchorID: String = "p", threadID: String? = nil) -> String? {
    let failed = queue.failed(anchorID: anchorID, threadID: threadID)
    queue.drop(failed: failed)
    return failed.first?.text
  }

  // MARK: Following

  @Test("a held reply is sent once, as soon as the memo has a thread, and told to History")
  func sentWhenTheThreadAppears() async {
    let queue = queue()
    _ = await preAct()
    sends.result = .sent(MemoFactory.memo("q", state: .transcribed, typed: true, threadId: "t"))

    queue.hold("hello", anchorID: "p", preset: "smart")
    await timers.waitForSleeps(1)
    timers.fire(0)
    await waitForCondition { await memoPolls() == 1 }
    await timers.waitForSleeps(2)
    #expect(sends.sent.isEmpty, "the memo has no thread yet, so the follower keeps polling")

    await giveThread()
    timers.fire(1)
    await waitForCondition { !sent.ids.isEmpty }

    #expect(sends.sent == ["t:hello"] && sends.requests.first?.preset == "smart")
    #expect(sent.ids == ["q"])
    #expect(queue.pending(anchorID: "p").isEmpty)
    #expect(self.queue().pending(anchorID: "p").isEmpty, "gone from the file too")
  }

  @Test("the poll backs off from two seconds, doubling to thirty")
  func backoff() async {
    let queue = queue()
    _ = await preAct()
    queue.hold("hello", anchorID: "p")
    for index in 0..<7 {
      await timers.waitForSleeps(index + 1)
      timers.fire(index)
    }
    await timers.waitForSleeps(8)
    let seconds: [Int64] = [2, 4, 8, 16, 30, 30, 30]
    #expect(Array(timers.durations.prefix(7)) == seconds.map { Duration.seconds($0) })
  }

  @Test("the give-up time ends the polling, not the reply: the next resume polls again")
  func giveUpKeepsTheReply() async {
    let queue = HeldReplyQueue(
      client: client, sendReply: { [sends] reply, _ in await sends.send(reply) },
      sleep: { [timers] in try await timers.sleep($0) }, giveUpAfter: .seconds(2))
    await giveThread()
    queue.hold("hello", anchorID: "p")
    await timers.waitForSleeps(1)
    timers.fire(0)
    await timers.settle()
    #expect(sends.sent.isEmpty)
    #expect(queue.pending(anchorID: "p").map(\.text) == ["hello"])

    queue.resume()
    await timers.waitForSleeps(2)
  }

  @Test("an open screen stops the follower; closing it starts one")
  func screenStopsTheFollower() async {
    let queue = queue()
    _ = await preAct()
    queue.hold("hello", anchorID: "p")
    await timers.waitForSleeps(1)
    queue.open(anchorID: "p", by: screen) { screen.results.append($0) }
    await timers.settle()
    #expect(queue.pending(anchorID: "p").map(\.text) == ["hello"])

    queue.resume()
    await timers.settle()
    #expect(timers.durations.count == 1, "the screen's own loads deliver")
    #expect(await memoPolls() == 0)

    queue.close(anchorID: "p", by: Screen())
    await timers.settle()
    #expect(timers.durations.count == 1, "another screen's close is not this one's")
    queue.close(anchorID: "p", by: screen)
    await timers.waitForSleeps(2)
  }

  // MARK: A kill

  @Test("a second queue on the same file sends the reply once the memo has a thread")
  func survivesAKill() async {
    let first = queue()
    first.open(anchorID: "p", by: screen) { _ in }
    first.hold("hello", anchorID: "p", preset: "smart")

    let second = queue()
    await giveThread()
    second.resume()
    await timers.waitForSleeps(1)
    timers.fire(0)
    await waitForCondition { !sends.sent.isEmpty }

    #expect(sends.sent == ["t:hello"] && sends.requests.first?.preset == "smart")
  }

  @Test("a kill during the send repeats the same request, whatever was picked or typed since")
  func repeatedAfterAKill() async throws {
    sends.hangsFrom = 0
    let first = queue()
    first.open(anchorID: "p", by: screen) { _ in }
    first.hold("hello", anchorID: "p")
    first.choose(preset: "smart", anchorID: "p")
    Task { await first.deliver(anchorID: "p", threadID: "t") }
    await waitForCondition { sends.requests.count == 1 }
    first.choose(preset: "fast", anchorID: "p")
    first.hold("and more", anchorID: "p")

    sends.hangsFrom = Int.max
    let second = queue()
    second.resume()
    await waitForCondition { sends.requests.count == 3 }

    try #require(sends.requests.count == 3)
    let (before, after, added) = (sends.requests[0], sends.requests[1], sends.requests[2])
    #expect(after == before)
    #expect(before.preset == "smart" && before.startedAt == MemoFactory.now)
    #expect(added.text == "and more" && added.id != before.id)
    await waitForCondition { second.pending(anchorID: "p").isEmpty }
  }

  @Test("the repeated request is one memo on the server")
  func repeatedRequestIsOneMemo() async {
    let rig = OutboxRig(client: client)
    let send = CompositionRoot.heldReplySender(outbox: rig.service)
    let anchor = MemoFactory.memo("p", state: .notified, typed: true, threadId: "t")
    await client.seed(
      ThreadDetail(
        thread: MemoThread(
          id: "t", kind: "hermes", title: "Title", createdAt: anchor.createdAt, updatedAt: anchor.updatedAt,
          lastMemoId: "p"),
        memos: [anchor], messages: []))
    let reply = HeldReplyQueue.Reply(
      id: MemoID(), server: "a", anchorID: "p", text: "hello", startedAt: MemoFactory.now, state: .sending,
      threadID: "t")

    let first = await send(reply, "t")
    // The outbox of the next start knows nothing of the first request.
    let again = await CompositionRoot.heldReplySender(outbox: OutboxRig(client: client).service)(reply, "t")

    guard case .sent(let memo) = first, case .sent(let repeated) = again else {
      Issue.record("not sent: \(first), \(again)")
      return
    }
    #expect(memo.id == reply.id.wireID && repeated.id == memo.id)
    #expect(memo.startedAt == MemoFactory.now)
  }

  @Test("two texts still waiting are one reply; the last pick wins")
  func waitingTextsJoin() {
    let queue = queue()
    queue.open(anchorID: "p", by: screen) { _ in }
    queue.hold("hello", anchorID: "p", preset: "smart")
    queue.hold("again", anchorID: "p")
    #expect(queue.pending(anchorID: "p").map(\.text) == ["hello\nagain"])
    #expect(queue.pending(anchorID: "p").map(\.preset) == ["smart"])
  }

  @Test("a reply of another server waits until that server is configured again")
  func otherServer() async {
    final class Connection { var key = "a" }
    let connection = Connection()
    let queue = queue(server: { connection.key })
    queue.open(anchorID: "p", by: screen) { [screen] in screen.results.append($0) }
    queue.hold("hello", anchorID: "p")

    connection.key = "b"
    #expect(queue.pending(anchorID: "p").isEmpty)
    await queue.deliver(anchorID: "p", threadID: "t")
    #expect(sends.sent.isEmpty)

    connection.key = "a"
    await queue.deliver(anchorID: "p", threadID: "t")
    #expect(sends.sent == ["t:hello"])
    guard case .queued(let memo) = screen.results.first, screen.results.count == 1 else {
      Issue.record("expected the reply to be queued")
      return
    }
    #expect(memo.transcript == "hello")
    #expect(sent.ids.isEmpty, "History lists only what the server holds")
  }

  // MARK: Failed

  @Test("a first memo that fails before act leaves a failed reply, which a new screen shows in the field with a toast")
  func failedAnchor() async {
    let queue = queue()
    let anchor = await preAct()
    queue.hold("hello", anchorID: "p", preset: "smart")
    await timers.waitForSleeps(1)
    await client.seed(MemoDetail(memo: MemoFactory.memo("p", state: .failed, error: "boom", typed: true), steps: []))
    timers.fire(0)
    await waitForCondition { queue.hasFailed(anchor) }

    let relaunched = self.queue()
    relaunched.resume()
    #expect(relaunched.hasFailed(anchor), "History's row says so after a kill too")
    #expect(!relaunched.hasFailed(MemoFactory.memo("other", state: .notified, typed: true)))

    let drafts = DraftStore()
    let thread = thread(anchor, on: relaunched, drafts: drafts)
    #expect(sends.sent.isEmpty)
    #expect(thread.replyBar.draft == "hello" && thread.replyBar.chosenPreset == "smart")
    #expect(thread.failure != nil)
    #expect(!thread.turns.contains { $0.id.hasPrefix("held.") })
    await thread.load()
    #expect(!thread.canType && relaunched.hasFailed(anchor), "the field is off, so the mark stays")

    let again = self.thread(anchor, on: relaunched, drafts: drafts)
    #expect(again.replyBar.draft == "hello" && again.failure != nil, "back once, not twice")
    _ = await preAct()
    await again.load()
    #expect(again.canType && again.replyBar.draft == "hello")
    #expect(!relaunched.hasFailed(anchor), "retried: the field can send it")
  }

  @Test("a reply that is refused stays as failed, found by its thread, and its next send is a new memo")
  func failedSend() async throws {
    let queue = queue()
    sends.result = .failed
    await giveThread()
    queue.hold("hello", anchorID: "p")
    await timers.waitForSleeps(1)
    timers.fire(0)
    let newest = MemoFactory.memo("z", state: .notified, typed: true, threadId: "t")
    await waitForCondition { queue.hasFailed(newest) }

    #expect(sent.ids.isEmpty && queue.pending(anchorID: "p").isEmpty)
    #expect(failed(queue, anchorID: "z", threadID: "t") == "hello")
    #expect(failed(queue) == nil)

    queue.open(anchorID: "p", by: screen) { _ in }
    queue.hold("hello", anchorID: "p")
    await queue.deliver(anchorID: "p", threadID: "t")
    try #require(sends.requests.count == 2)
    #expect(sends.requests[0].id != sends.requests[1].id)
  }

  @Test("a deleted conversation takes its held reply with it")
  func deletedConversation() async {
    let queue = queue()
    queue.open(anchorID: "p", by: screen) { _ in }
    queue.hold("hello", anchorID: "p")
    let anchor = await preAct()
    queue.remove(deleted: MemoFactory.memo("other", state: .notified, typed: true), scope: .thread)
    #expect(queue.pending(anchorID: "p").count == 1)
    queue.remove(deleted: anchor, scope: .thread)
    #expect(queue.pending(anchorID: "p").isEmpty && self.queue().pending(anchorID: "p").isEmpty)
  }

  // MARK: The conversation screen

  @Test("a held reply shows on the screen that wrote it and on the next one, and is sent by neither twice")
  func screensShowTheReply() async {
    let queue = queue()
    let anchor = await preAct()
    let first = thread(anchor, on: queue)
    first.replyBar.draft = "hello"
    await first.sendDraft()
    #expect(first.turns.contains { $0.id == "held.user" })

    first.handOver()
    await timers.waitForSleeps(1)

    let second = thread(anchor, on: queue)
    #expect(second.turns.suffix(2).map(\.id) == ["held.user", "held.pending"])
    #expect(second.failure == nil)
  }
}
