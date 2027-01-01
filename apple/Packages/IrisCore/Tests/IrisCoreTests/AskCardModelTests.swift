import Foundation
import Testing

@testable import IrisCore

@MainActor
@Suite("AskCardModel")
struct AskCardModelTests {
  private let clock = AskSamples.now

  private func make(
    _ ask: Ask, device: String = "iphone", store: InMemoryPendingAskAnswerStore = InMemoryPendingAskAnswerStore()
  ) async -> (model: AskCardModel, fake: FakeAPIClient, store: InMemoryPendingAskAnswerStore) {
    let fake = FakeAPIClient(deviceID: device, now: { AskSamples.now })
    await fake.seed(ask)
    let model = AskCardModel(ask: ask, api: fake, store: store, now: { AskSamples.now })
    return (model, fake, store)
  }

  @Test("a plain option sends at once and folds the card to the answer")
  func plainOption() async throws {
    let (model, fake, store) = await make(AskSamples.twoOptions)
    #expect(model.phase == .open)

    await model.choose("deploy")

    #expect(model.phase == .answered)
    #expect(model.ask.answer?.option == "deploy")
    #expect(model.ask.answer?.device == "iphone")
    #expect(await fake.calls.last == .answerAsk(id: "ask-two", request: AnswerAskRequest(option: "deploy")))
    #expect(await store.all().isEmpty)
  }

  @Test("a destructive option asks once more in place; the second tap sends")
  func destructiveConfirmation() async {
    let (model, fake, _) = await make(AskSamples.destructive)

    await model.choose("discard")
    #expect(model.phase == .confirming(option: "discard"))
    #expect(await fake.calls.isEmpty)

    await model.choose("discard")
    #expect(model.phase == .answered)
    #expect(model.ask.answer?.option == "discard")
  }

  @Test("backing out of the confirmation reopens the card without a call")
  func cancelConfirmation() async {
    let (model, fake, _) = await make(AskSamples.destructive)
    await model.choose("discard")
    model.cancelConfirmation()
    #expect(model.phase == .open)
    #expect(await fake.calls.isEmpty)
  }

  @Test("tapping another option while confirming moves on without sending")
  func confirmingThenOther() async {
    let (model, fake, _) = await make(AskSamples.destructive)
    await model.choose("discard")
    await model.choose("deploy")
    #expect(model.ask.answer?.option == "deploy")
    #expect(await fake.calls.count == 1)
  }

  @Test("free text sends without an option; empty text sends nothing")
  func freeText() async {
    let (model, fake, _) = await make(AskSamples.noOptions)

    await model.send(text: "   ")
    #expect(model.phase == .open)
    #expect(await fake.calls.isEmpty)

    await model.send(text: "  The upload failures.  ")
    #expect(model.phase == .answered)
    #expect(model.ask.answer?.text == "The upload failures.")
    #expect(model.ask.answer?.option == nil)
  }

  @Test("an option with text sends both")
  func optionAndText() async {
    let (model, _, _) = await make(AskSamples.twoOptions)
    await model.send(text: "After the standup.", option: "wait")
    #expect(model.ask.answer == AskAnswer(option: "wait", text: "After the standup.", device: "iphone", at: clock))
  }

  // MARK: Offline

  @Test("offline the answer is kept and shown as waiting, and goes out once the server is back")
  func offlineThenResend() async {
    let (model, fake, store) = await make(AskSamples.twoOptions)
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .answerAsk)

    await model.choose("deploy")

    #expect(model.phase == .queued(AskChoice(option: "deploy")))
    #expect(model.ask.state == .open)
    #expect(await store.all().map(\.askID) == ["ask-two"])

    await model.resend()

    #expect(model.phase == .answered)
    #expect(model.ask.answer?.option == "deploy")
    #expect(await store.all().isEmpty)
  }

  @Test("an answer that is neither sent nor saved opens the card again and is not shown as given")
  func unsavedOffline() async {
    let store = InMemoryPendingAskAnswerStore(saveError: CocoaError(.fileWriteOutOfSpace))
    let (model, fake, _) = await make(AskSamples.twoOptions, store: store)
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .answerAsk)

    await model.choose("deploy")

    #expect(model.phase == .open && model.wasUnsaved)
    #expect(model.submitted == nil && !model.answeredThisVisit)

    await model.choose("deploy")
    #expect(model.phase == .answered && !model.wasUnsaved)
    #expect(model.submitted == AskChoice(option: "deploy"))
  }

  @Test("an answer that cannot be saved is sent all the same")
  func unsavedOnline() async {
    let store = InMemoryPendingAskAnswerStore(saveError: CocoaError(.fileWriteOutOfSpace))
    let (model, _, _) = await make(AskSamples.twoOptions, store: store)
    await model.choose("deploy")
    #expect(model.phase == .answered && !model.wasUnsaved)
  }

  @Test("the stream coming back (ready) sends the kept answer")
  func readySendsKept() async {
    let (model, fake, _) = await make(AskSamples.twoOptions)
    await fake.enqueueFailure(.transport(.timedOut), for: .answerAsk)
    await model.choose("wait")

    await model.handle(.ready)

    #expect(model.phase == .answered)
    #expect(model.ask.answer?.option == "wait")
  }

  @Test("a server error keeps the answer too; a proxy page (502) as well")
  func serverErrorKeeps() async {
    for failure: APIError in [
      .server(status: 503, body: ErrorBody(error: .unavailable, message: "down")), .unexpectedStatus(502),
    ] {
      let (model, fake, store) = await make(AskSamples.twoOptions)
      await fake.enqueueFailure(failure, for: .answerAsk)
      await model.choose("deploy")
      #expect(model.phase == .queued(AskChoice(option: "deploy")))
      #expect(await store.all().count == 1)
    }
  }

  @Test(
    "an answer that is not the server's keeps the answer, and the next flush delivers it",
    arguments: [APIError.unexpectedStatus(403), .unexpectedStatus(404), .decoding("<html>")])
  func foreignAnswerKeeps(failure: APIError) async {
    let (model, fake, store) = await make(AskSamples.twoOptions)
    await fake.enqueueFailure(failure, for: .answerAsk)
    await model.choose("deploy")
    #expect(model.phase == .queued(AskChoice(option: "deploy")))
    #expect(await store.all().count == 1)

    let outcomes = await AskAnswerDelivery.flush(api: fake, store: store)

    if case .answered = outcomes["ask-two"] {} else { Issue.record("expected answered") }
    #expect(await store.all().isEmpty)
  }

  @Test("a kept answer survives a relaunch: a new model shows it as waiting")
  func relaunch() async {
    let store = InMemoryPendingAskAnswerStore([
      PendingAskAnswer(askID: "ask-two", choice: AskChoice(option: "deploy"), createdAt: clock)
    ])
    let (model, _, _) = await make(AskSamples.twoOptions, store: store)
    #expect(model.phase == .open)

    await model.load()

    #expect(model.phase == .queued(AskChoice(option: "deploy")))
    await model.resend()
    #expect(model.phase == .answered)
  }

  @Test("the file store keeps answers across instances")
  func fileStore() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "iris-pending-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let answer = PendingAskAnswer(askID: "a1", choice: AskChoice(option: "x", text: "t"), createdAt: clock)

    try await FilePendingAskAnswerStore(url: url).save(answer)
    let reopened = FilePendingAskAnswerStore(url: url)
    #expect(try await reopened.all() == [answer])

    await reopened.remove(askID: "a1")
    #expect(try await FilePendingAskAnswerStore(url: url).all().isEmpty)
  }

  @Test("flush sends every kept answer and leaves the ones that still fail")
  func flush() async {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    await fake.seed(AskSamples.twoOptions)
    await fake.seed(AskSamples.destructive)
    let store = InMemoryPendingAskAnswerStore([
      PendingAskAnswer(askID: "ask-two", choice: AskChoice(option: "deploy"), createdAt: clock),
      PendingAskAnswer(
        askID: "ask-destructive", choice: AskChoice(option: "deploy"), createdAt: clock.addingTimeInterval(1)),
    ])
    await fake.enqueueFailure(.transport(.networkConnectionLost), for: .answerAsk)

    let first = await AskAnswerDelivery.flush(api: fake, store: store)
    #expect(first["ask-two"] == .kept)
    if case .answered = first["ask-destructive"] {
    } else {
      Issue.record("expected answered, got \(String(describing: first["ask-destructive"]))")
    }
    #expect(await store.all().map(\.askID) == ["ask-two"])

    let second = await AskAnswerDelivery.flush(api: fake, store: store)
    if case .answered = second["ask-two"] {} else { Issue.record("expected answered") }
    #expect(await store.all().isEmpty)
  }

  // MARK: 409 and refusals

  @Test("another device was first: the card shows the answer that stands")
  func conflictShowsStandingAnswer() async {
    let (model, fake, store) = await make(AskSamples.twoOptions)
    let other = AskAnswer(option: "wait", device: "macbook", at: clock)
    try? await fake.close(askID: "ask-two", as: .answered, answer: other)

    await model.choose("deploy")

    #expect(model.phase == .answered)
    #expect(model.ask.answer == other)
    #expect(model.lostRace)
    #expect(await store.all().isEmpty)
  }

  @Test("a resend of an answer the server already holds is a 200, not a lost race (the first reply was lost)")
  func conflictWithOwnAnswer() async {
    let (model, fake, _) = await make(AskSamples.twoOptions)
    await fake.enqueueFailure(.transport(.networkConnectionLost), for: .answerAsk)
    await model.choose("deploy")
    // The first request had reached the server after all.
    _ = try? await fake.answerAsk(id: "ask-two", request: AnswerAskRequest(option: "deploy"))

    await model.resend()

    #expect(model.phase == .answered)
    #expect(!model.lostRace)
  }

  @Test("an answer from another device removes the answer kept on this one")
  func answeredElsewhereDropsKept() async {
    let (model, fake, store) = await make(AskSamples.twoOptions)
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .answerAsk)
    await model.choose("deploy")
    #expect(await store.all().count == 1)
    try? await fake.close(
      askID: "ask-two", as: .answered, answer: AskAnswer(option: "wait", device: "macbook", at: clock))

    await model.handle(.askUpdated(AskEvent(id: "ask-two", state: .answered)))

    #expect(model.phase == .answered)
    #expect(model.lostRace)
    #expect(await store.all().isEmpty)
  }

  @Test("a send that fails after another device settled the card leaves the settled card alone")
  func keptAfterSettled() async {
    let (model, fake, store) = await make(AskSamples.twoOptions)
    await fake.enqueueFailure(.transport(.timedOut), for: .answerAsk)
    let gate = await fake.hold(.answerAsk)
    let sending = Task { await model.choose("deploy") }
    await gate.waitUntilHeld()
    try? await fake.close(
      askID: "ask-two", as: .answered, answer: AskAnswer(option: "wait", device: "macbook", at: clock))
    await model.handle(.askUpdated(AskEvent(id: "ask-two", state: .answered)))
    gate.release()
    await sending.value

    #expect(model.phase == .answered)
    #expect(model.ask.answer?.device == "macbook")
    #expect(await store.all().isEmpty)
  }

  @Test("an ask that lapsed while the answer was kept shows the lapse")
  func lapsedWhileKept() async {
    let (model, fake, _) = await make(AskSamples.twoOptions)
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .answerAsk)
    await model.choose("deploy")
    try? await fake.close(askID: "ask-two", as: .lapsed)

    await model.resend()

    #expect(model.phase == .lapsed)
    #expect(model.lostRace)
  }

  @Test("a refused answer (400) reopens the card and is dropped")
  func refused() async {
    let (model, fake, store) = await make(AskSamples.twoOptions)
    await fake.enqueueFailure(
      .server(status: 400, body: ErrorBody(error: .badRequest, message: "no")), for: .answerAsk)

    await model.choose("deploy")

    #expect(model.phase == .open)
    #expect(model.wasRefused)
    #expect(await store.all().isEmpty)
  }

  @Test("the fake refuses what the server refuses: an unknown option, text on a text-less ask")
  func fakeValidates() async {
    let fake = FakeAPIClient()
    await fake.seed(AskSamples.destructive)
    await #expect(throws: APIError.self) {
      try await fake.answerAsk(id: "ask-destructive", request: AnswerAskRequest(option: "nope"))
    }
    await #expect(throws: APIError.self) {
      try await fake.answerAsk(id: "ask-destructive", request: AnswerAskRequest(option: "deploy", text: "why"))
    }
  }

  // MARK: Events

  @Test("ask.updated brings the sender's outcome")
  func outcomeArrives() async throws {
    let (model, fake, _) = await make(AskSamples.twoOptions)
    await model.choose("deploy")
    #expect(model.ask.outcome == nil)

    let outcome = AskOutcome(text: "Deployed.", tone: .success, at: clock)
    try await fake.report(outcome: outcome, forAskID: "ask-two")
    await model.handle(.askUpdated(AskEvent(id: "ask-two", state: .answered)))

    #expect(model.ask.outcome == outcome)
    #expect(model.phase == .answered)
  }

  @Test("ask.updated of another ask changes nothing")
  func otherAsk() async {
    let (model, fake, _) = await make(AskSamples.twoOptions)
    await model.handle(.askUpdated(AskEvent(id: "elsewhere", state: .answered)))
    #expect(await fake.calls.isEmpty)
    #expect(model.phase == .open)
  }

  @Test("an answer from another device closes an open card")
  func answeredElsewhere() async throws {
    let (model, fake, _) = await make(AskSamples.twoOptions)
    try await fake.close(
      askID: "ask-two", as: .answered, answer: AskAnswer(option: "wait", device: "macbook", at: clock))

    await model.handle(.askUpdated(AskEvent(id: "ask-two", state: .answered)))

    #expect(model.phase == .answered)
    #expect(model.ask.answer?.device == "macbook")
  }

  @Test("a withdrawn ask is gone for the card")
  func withdrawn() async throws {
    let (model, fake, _) = await make(AskSamples.twoOptions)
    try await fake.close(askID: "ask-two", as: .withdrawn)
    await model.handle(.askUpdated(AskEvent(id: "ask-two", state: .withdrawn)))
    #expect(model.phase == .withdrawn)
  }
}

@Suite("Asks and pins on the wire")
struct AskWireTests {
  @Test("ask.updated and pin.updated decode as typed events")
  func events() throws {
    let ask = try ServerEvent.decode(
      SSEEvent(
        event: "ask.updated",
        data: try #require(String(bytes: try Contracts.fixtureData("events.ask-updated"), encoding: .utf8)))
    )
    #expect(ask == .askUpdated(AskEvent(id: "5f0c2a9e-8d3b-4f61-a2c7-1e9b4d6f3a20", state: .answered)))
    let pin = try ServerEvent.decode(
      SSEEvent(
        event: "pin.updated",
        data: try #require(String(bytes: try Contracts.fixtureData("events.pin-updated"), encoding: .utf8)))
    )
    #expect(pin == .pinUpdated(PinEvent(key: "agents")))
  }

  @Test("a reply ask carries its memo and thread; an agent's ask does not")
  func origin() throws {
    let decoder = IrisJSON.makeDecoder()
    let reply = try decoder.decode(Ask.self, from: Contracts.fixtureData("asks.detail.response.reply"))
    #expect(reply.origin == .reply && reply.memoId != nil && reply.threadId != nil)
    let agent = try decoder.decode(Ask.self, from: Contracts.fixtureData("asks.detail.response"))
    #expect(agent.origin == .api && agent.memoId == nil)
    #expect(agent.attachment == AskSamples.releaseNotes)
  }

  @Test("a pin list item has no content, a detail has")
  func pinContent() throws {
    let decoder = IrisJSON.makeDecoder()
    let list = try decoder.decode(PinList.self, from: Contracts.fixtureData("pins.list.response"))
    #expect(list.items.allSatisfy { $0.content == nil })
    #expect(list.items.map(\.stale) == [false, true])
    let doc = try decoder.decode(Pin.self, from: Contracts.fixtureData("pins.detail.response.doc"))
    #expect(
      doc.content
        == .document(format: .markdown, title: nil, content: "## Quota\n\n- Used: 412 of 400 runs\n- Resets on Friday"))
  }
}
