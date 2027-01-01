import Foundation
import IrisCore
import Security
import Testing

@testable import Iris

@MainActor
@Suite("AskNotificationAnswerer")
struct AskNotificationAnswererTests {
  private final class Notices {
    var posted: [AskNotice] = []
  }

  private func make(
    unlocked: Bool = true, connected: Bool = true, ask: Ask = AskSamples.twoOptions, saveError: (any Error)? = nil
  ) async -> (
    // swiftlint:disable:previous large_tuple - a test rig handed out in one piece
    answerer: AskNotificationAnswerer, fake: FakeAPIClient, store: InMemoryPendingAskAnswerStore, notices: Notices
  ) {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    await fake.seed(ask)
    let store = InMemoryPendingAskAnswerStore(saveError: saveError)
    let notices = Notices()
    let answerer = AskNotificationAnswerer(
      client: { () -> (any APIClient)? in connected ? fake : nil }, store: store, isUnlocked: { unlocked },
      notify: { notice, _ in notices.posted.append(notice) })
    return (answerer, fake, store, notices)
  }

  @Test("an unreadable Keychain is not a missing server: its own notice, and the answer is not stored")
  func unreadable() async {
    let store = InMemoryPendingAskAnswerStore()
    let notices = Notices()
    let answerer = AskNotificationAnswerer(
      client: { throw KeychainError(status: errSecInteractionNotAllowed) }, store: store, isUnlocked: { true },
      notify: { notice, _ in notices.posted.append(notice) })
    let result = await answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy"), destructive: false)
    #expect(result == .unreadable)
    #expect(notices.posted == [.unreadable])
    #expect(await store.all().isEmpty)
  }

  @Test("an option is posted, settles the store and says nothing")
  func posts() async throws {
    let (answerer, fake, store, notices) = await make()
    let result = await answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy"), destructive: false)
    #expect(result == .sent)
    #expect(try await fake.ask(id: "ask-two").answer?.option == "deploy")
    #expect(await store.all().isEmpty)
    #expect(notices.posted.isEmpty)
  }

  @Test("typed text is posted as the answer")
  func postsText() async throws {
    let (answerer, fake, _, _) = await make()
    let result = await answerer.answer(askID: "ask-two", choice: AskChoice(text: "tomorrow"), destructive: false)
    #expect(result == .sent)
    #expect(try await fake.ask(id: "ask-two").answer?.text == "tomorrow")
  }

  @Test(
    "a failed post keeps the answer and a notice says it was not sent yet",
    arguments: [APIError.transport(.notConnectedToInternet), .unexpectedStatus(403)])
  func failedPost(failure: APIError) async throws {
    let (answerer, fake, store, notices) = await make()
    await fake.enqueueFailure(failure, for: .answerAsk)
    let result = await answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy"), destructive: false)
    #expect(result == .kept)
    #expect(await store.all().map(\.askID) == ["ask-two"])
    #expect(await store.all().first?.choice == AskChoice(option: "deploy"))
    #expect(notices.posted == [.notSent])
    // The kept answer goes out with the next flush (the stream is back, the Agents tab loads).
    let outcomes = await AskAnswerDelivery.flush(api: fake, store: store)
    #expect(outcomes["ask-two"] != .kept)
    #expect(try await fake.ask(id: "ask-two").answer?.option == "deploy")
    #expect(await store.all().isEmpty)
  }

  @Test("an answer that cannot be saved is posted all the same; only when both fail a notice says so")
  func unsaved() async throws {
    let (answerer, fake, _, notices) = await make(saveError: CocoaError(.fileWriteOutOfSpace))
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .answerAsk)
    #expect(
      await answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy"), destructive: false) == .notSaved)
    #expect(notices.posted == [.notSaved])
    #expect(await answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy"), destructive: false) == .sent)
    #expect(try await fake.ask(id: "ask-two").answer?.option == "deploy")
    #expect(notices.posted == [.notSaved])
  }

  @Test("an ask answered first is not answered again, and a notice says so")
  func alreadyAnswered() async throws {
    let (answerer, fake, store, notices) = await make()
    _ = try await fake.answerAsk(id: "ask-two", request: AnswerAskRequest(option: "wait"))
    let result = await answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy"), destructive: false)
    #expect(result == .alreadyAnswered)
    #expect(try await fake.ask(id: "ask-two").answer?.option == "wait")
    #expect(await store.all().isEmpty)
    #expect(notices.posted == [.alreadyAnswered])
  }

  @Test("a refused answer is dropped and a notice says so")
  func refused() async {
    let (answerer, _, store, notices) = await make()
    let result = await answerer.answer(askID: "ask-two", choice: AskChoice(option: "nope"), destructive: false)
    #expect(result == .refused)
    #expect(await store.all().isEmpty)
    #expect(notices.posted == [.notAccepted])
  }

  @Test("a destructive option on a locked phone sends nothing and keeps nothing")
  func destructiveLocked() async throws {
    let (answerer, fake, store, notices) = await make(unlocked: false, ask: AskSamples.fiveOptions)
    let result = await answerer.answer(askID: "ask-five", choice: AskChoice(option: "discard"), destructive: true)
    #expect(result == .needsUnlock)
    #expect(try await fake.ask(id: "ask-five").state == .open)
    #expect(await store.all().isEmpty)
    #expect(notices.posted.isEmpty)
  }

  @Test("a destructive option on an unlocked phone is posted; a plain one posts on a locked phone")
  func destructiveUnlocked() async throws {
    let unlocked = await make(unlocked: true, ask: AskSamples.fiveOptions)
    #expect(
      await unlocked.answerer.answer(askID: "ask-five", choice: AskChoice(option: "discard"), destructive: true)
        == .sent)
    let locked = await make(unlocked: false)
    #expect(
      await locked.answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy"), destructive: false) == .sent)
  }

  @Test("without a server nothing is sent or kept and a notice says so")
  func notConnected() async {
    let (answerer, _, store, notices) = await make(connected: false)
    let result = await answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy"), destructive: false)
    #expect(result == .notConnected)
    #expect(await store.all().isEmpty)
    #expect(notices.posted == [.notConnected])
  }
}
