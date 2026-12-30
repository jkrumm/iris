import Foundation
import Testing

@testable import IrisCore

@MainActor
@Suite("ConversationAsks")
struct ConversationAsksTests {
  private let asking = Self.memo("a", replyAsk: ReplyAskRef(askId: "ask-reply"))

  private static func memo(_ id: String, replyAsk: ReplyAskRef? = nil) -> Memo {
    Memo(
      id: id, mode: .hermes, device: "iphone", startedAt: AskSamples.now, state: .notified, replyAsk: replyAsk,
      createdAt: AskSamples.now, updatedAt: AskSamples.now)
  }

  private func make(_ ask: Ask = AskSamples.reply) async -> (ConversationAsks, FakeAPIClient) {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    await fake.seed(ask)
    let asks = ConversationAsks(api: fake, now: { AskSamples.now })
    await asks.load([asking])
    return (asks, fake)
  }

  private func card(_ asks: ConversationAsks) throws -> AskCardModel {
    guard case .card(let card) = asks.slot(for: asking) else { throw Failure.noCard }
    return card
  }

  private enum Failure: Error { case noCard }

  @Test("a memo's ask becomes its card; a memo without one has no slot")
  func slots() async throws {
    let (asks, _) = await make()
    #expect(try card(asks).phase == .open)
    #expect(asks.slot(for: Self.memo("b")) == nil)
    #expect(asks.pendingAnswer(in: [asking]) == nil)
  }

  @Test("an ask a fetch did not reach stays loading and is read on ready")
  func unreached() async throws {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    await fake.seed(AskSamples.reply)
    await fake.enqueueFailure(.transport(.timedOut), for: .ask)
    let asks = ConversationAsks(api: fake, now: { AskSamples.now })
    await asks.load([asking])
    guard case .loading = asks.slot(for: asking) else { throw Failure.noCard }
    _ = await asks.handle(.ready)
    #expect(try card(asks).ask.id == "ask-reply")
  }

  @Test(
    "an answer that is not the server's leaves the ask loading, and ready brings the card",
    arguments: [APIError.unexpectedStatus(404), .decoding("<html>")])
  func foreignRead(failure: APIError) async throws {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    await fake.seed(AskSamples.reply)
    await fake.enqueueFailure(failure, for: .ask)
    let asks = ConversationAsks(api: fake, now: { AskSamples.now })
    await asks.load([asking])
    guard case .loading = asks.slot(for: asking) else { throw Failure.noCard }
    _ = await asks.handle(.ready)
    #expect(try card(asks).ask.id == "ask-reply")
  }

  @Test("while an answer is on its way, further text waits instead of withdrawing the question")
  func waiting() async throws {
    let (asks, fake) = await make()
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .answerAsk)
    #expect(await asks.answer("Tomorrow", in: [asking]) == .answered)
    #expect(await asks.answer("And one more thing", in: [asking]) == .waiting)
  }

  @Test("text that is neither sent nor saved is rejected, so the reply bar keeps it, and it can be sent again")
  func unsaved() async throws {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    await fake.seed(AskSamples.reply)
    let store = InMemoryPendingAskAnswerStore(saveError: CocoaError(.fileWriteOutOfSpace))
    let asks = ConversationAsks(api: fake, store: store, now: { AskSamples.now })
    await asks.load([asking])
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .answerAsk)

    #expect(await asks.answer("Tomorrow", in: [asking]) == .rejected)
    #expect(asks.couldNotSave(in: [asking]))
    #expect(try card(asks).phase == .open && asks.pendingAnswer(in: [asking]) == nil)

    #expect(await asks.answer("Tomorrow", in: [asking]) == .answered)
    #expect(!asks.couldNotSave(in: [asking]))
  }

  @Test("text for a question that was not reached is held once, then answers it if it can be read")
  func unreachedAnswer() async {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    await fake.seed(AskSamples.reply)
    await fake.enqueueFailure(.transport(.timedOut), for: .ask)
    let asks = ConversationAsks(api: fake, now: { AskSamples.now })
    #expect(await asks.answer("Tomorrow", in: [asking]) == .unreached)
    #expect(await asks.answer("Tomorrow", in: [asking]) == .answered)
  }

  @Test("a kept answer holds further text even when its question cannot be read")
  func keptAnswerUnread() async {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .ask)
    let kept = PendingAskAnswer(askID: "ask-reply", choice: AskChoice(option: "deploy"), createdAt: AskSamples.now)
    let asks = ConversationAsks(api: fake, store: InMemoryPendingAskAnswerStore([kept]), now: { AskSamples.now })
    #expect(await asks.answer("Hello", in: [asking]) == .waiting)
  }

  @Test("a kept answer belongs to the server it was given to")
  func serverBound() async throws {
    let base = InMemoryPendingAskAnswerStore()
    let answer = PendingAskAnswer(askID: "ask-reply", choice: AskChoice(option: "deploy"), createdAt: AskSamples.now)
    try await ServerBoundAskAnswerStore(base, serverKey: { "a.example.com" }).save(answer)
    #expect(try await ServerBoundAskAnswerStore(base, serverKey: { "b.example.com" }).all().isEmpty)
    let own = try await ServerBoundAskAnswerStore(base, serverKey: { "a.example.com" }).all()
    #expect(own.map(\.askID) == ["ask-reply"])
  }

  @Test("a question that keeps failing to load never blocks the conversation")
  func keepsFailing() async {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    await fake.enqueueFailure(.unexpectedStatus(500), for: .ask)
    await fake.enqueueFailure(.unexpectedStatus(500), for: .ask)
    let asks = ConversationAsks(api: fake, now: { AskSamples.now })
    #expect(await asks.answer("Hello", in: [asking]) == .unreached)
    #expect(await asks.answer("Hello", in: [asking]) == .notAnAnswer)
  }

  @Test("an ask that cannot be read has no slot until a later load reads it")
  func unreadable() async throws {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    let asks = ConversationAsks(api: fake, now: { AskSamples.now })
    await asks.load([asking])
    #expect(asks.slot(for: asking) == nil)
    await fake.seed(AskSamples.reply)
    await asks.load([asking])
    #expect(try card(asks).ask.id == "ask-reply")
  }

  @Test("a tapped option folds the card and shows as the next turn until the server's memo follows")
  func optimisticTurn() async throws {
    let (asks, _) = await make()
    let card = try card(asks)
    await card.choose("deploy")
    #expect(card.phase == .answered)
    #expect(
      asks.pendingAnswer(in: [asking]) == PendingReplyAnswer(askID: "ask-reply", text: "Deploy now", isQueued: false))
    #expect(asks.pendingAnswer(in: [asking, Self.memo("b")]) == nil)
  }

  @Test("an answer the server cannot be reached for stays as a queued turn and goes out on ready")
  func failedSend() async throws {
    let (asks, fake) = await make()
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .answerAsk)
    let outcome = await asks.answer("Tomorrow, please", in: [asking])
    #expect(outcome == .answered)
    #expect(
      asks.pendingAnswer(in: [asking])
        == PendingReplyAnswer(askID: "ask-reply", text: "Tomorrow, please", isQueued: true))
    _ = await asks.handle(.ready)
    #expect(try card(asks).phase == .answered)
    #expect(asks.pendingAnswer(in: [asking])?.isQueued == false)
  }

  @Test("a refused answer reopens the card, shows no turn and gives the text back")
  func refused() async throws {
    let (asks, fake) = await make()
    await fake.enqueueFailure(
      .server(status: 400, body: ErrorBody(error: .badRequest, message: "no")), for: .answerAsk)
    let outcome = await asks.answer("Later", in: [asking])
    #expect(outcome == .rejected)
    #expect(try card(asks).phase == .open)
    #expect(asks.pendingAnswer(in: [asking]) == nil)
  }

  @Test("an ask another device answered first shows no turn of this one")
  func lostRace() async throws {
    let (asks, fake) = await make()
    try await fake.close(
      askID: "ask-reply", as: .answered, answer: AskAnswer(option: "wait", device: "macbook", at: AskSamples.now))
    let outcome = await asks.answer("Now", in: [asking])
    #expect(outcome == .rejected)
    #expect(try card(asks).phase == .answered)
    #expect(asks.pendingAnswer(in: [asking]) == nil)
  }

  @Test("a new turn withdraws the question: the event folds the card")
  func newTurn() async throws {
    let (asks, fake) = await make()
    try await fake.close(askID: "ask-reply", as: .withdrawn)
    let concerns = await asks.handle(.askUpdated(AskEvent(id: "ask-reply", state: .withdrawn)))
    #expect(concerns)
    #expect(try card(asks).phase == .withdrawn)
  }

  @Test("text is an ordinary reply without an open question that takes it")
  func notAnAnswer() async throws {
    let (asks, _) = await make()
    #expect(await asks.answer("Hello", in: [asking, Self.memo("b")]) == .notAnAnswer)
    #expect(await asks.answer(String(repeating: "x", count: 2001), in: [asking]) == .notAnAnswer)
    var optionsOnly = AskSamples.reply
    optionsOnly.text = .off
    let (closed, _) = await make(optionsOnly)
    #expect(await closed.answer("Hello", in: [asking]) == .notAnAnswer)
  }
}
