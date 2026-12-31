import AppIntents
import Foundation
import IrisCapture
import IrisCore
import Testing

@testable import Iris

@MainActor
@Suite("A question from Siri or a shortcut")
struct IntentQuestionTests {
  let client = FakeAPIClient(now: { MemoFactory.now })

  private func question(_ rig: OutboxRig, patience: Duration = .seconds(30)) -> IntentQuestion {
    IntentQuestion(api: client, outbox: rig.service, patience: patience, pause: .milliseconds(10))
  }

  /// Asks, and ends the memo on the server once it is there.
  private func answer(
    state: MemoState = .notified, reply: String? = nil, summary: MemoSummary? = nil
  ) async throws -> IntentAnswer {
    let rig = OutboxRig(client: client)
    let id = MemoID()
    let asking = Task { try await question(rig).ask("What is on today?", id: id) }
    await waitForCondition { await exists(id) }
    try await client.advance(id.wireID, to: state, replyText: reply, summary: summary)
    return try await asking.value
  }

  private func exists(_ id: MemoID) async -> Bool { (try? await client.memo(id: id.wireID)) != nil }

  private var sent: Int {
    get async { await client.calls.filter { if case .createTextMemo = $0 { true } else { false } }.count }
  }

  @Test("a fast answer comes back as its spoken form")
  func spokenAnswer() async throws {
    let summary = MemoSummary(headline: "Today", detail: "Two dates", spoken: "You have two dates today.")
    #expect(try await answer(reply: "## Today\n\nTwo dates.", summary: summary) == .answer("You have two dates today."))
  }

  @Test("without a spoken form it is the start of the plain reply")
  func plainAnswer() async throws {
    let long = String(repeating: "a", count: 700)
    #expect(try await answer(reply: "**Yes** \(long)") == .answer("Yes " + String(repeating: "a", count: 596)))
  }

  @Test("a memo that failed or ended without words is an error")
  func noAnswer() async throws {
    await #expect(throws: AskIntentError.noAnswer) { try await answer(state: .failed) }
    await #expect(throws: AskIntentError.noAnswer) { try await answer(state: .notified) }
  }

  @Test("a slow answer gives the waiting sentence and is exactly one memo")
  func slowAnswer() async throws {
    let rig = OutboxRig(client: client)
    let answer = try await question(rig, patience: .milliseconds(300)).ask("Research this")

    #expect(answer == .working)
    #expect(await sent == 1)
    #expect(await rig.service.queuedItems().isEmpty)
  }

  @Test("offline the question stays in the outbox, once")
  func offline() async throws {
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)
    let rig = OutboxRig(client: client)

    #expect(try await question(rig).ask("Later then") == .saved)
    #expect(await rig.service.queuedItems().map(\.title) == ["Later then"])
  }

  @Test("cancelling ends the waiting and keeps the memo")
  func cancelled() async throws {
    let rig = OutboxRig(client: client)
    let id = MemoID()
    let asking = Task { try await question(rig).ask("Never mind", id: id) }
    await waitForCondition { await exists(id) }
    asking.cancel()

    await #expect(throws: CancellationError.self) { try await asking.value }
    #expect(try await client.memo(id: id.wireID).memo.isDeleted == false)
    #expect(await sent == 1)
  }

  @Test("no text and too much text are refused, and nothing is sent")
  func refusedTexts() async {
    let rig = OutboxRig(client: client)
    let limit = CreateTextMemoRequest.maxTextCharacters

    await #expect(throws: AskIntentError.empty) { try await question(rig).ask(" \n ") }
    await #expect(throws: AskIntentError.tooLong) {
      try await question(rig).ask(String(repeating: "a", count: limit + 1))
    }
    #expect(await client.calls.isEmpty)
    #expect(await rig.service.queuedItems().isEmpty)
  }
}

extension CaptureHandlerSuites {
  @MainActor
  @Suite("Ask and Open conversation reach the app")
  struct WordIntentTests {
    private func fakeRoot() async throws -> (CompositionRoot, FakeAPIClient) {
      let root = CompositionRoot(
        arguments: ["-IrisFakeCapture", "-IrisFakeStepMs", "20"], credentials: InMemoryCredentialStore())
      return (root, try #require(root.fakeAPI))
    }

    @Test("both ask for an unlocked device")
    func policies() {
      #expect(AskIrisIntent.authenticationPolicy == .requiresAuthentication)
      #expect(OpenConversationIntent.authenticationPolicy == .requiresAuthentication)
    }

    @Test("Ask hands the answer on as text")
    func ask() async throws {
      let (root, _) = try await fakeRoot()
      let result = try await AskIrisIntent(text: "Anything new?").perform()

      #expect(result.value == "This is the fake answer to your message.")
      #expect(root.router.started == nil, "the screen stays where it was")
    }

    @Test("without a saved connection both say so and nothing is queued")
    func notConfigured() async {
      let root = CompositionRoot(arguments: [], credentials: InMemoryCredentialStore())

      await #expect(throws: AskIntentError.notConfigured) { try await root.ask("Hello") }
      await #expect(throws: ConversationIntentError.notConfigured) { try await root.openConversation(id: "a") }
      await #expect(throws: ConversationIntentError.notConfigured) { try await root.conversations() }
    }

    @Test("the picker offers the 20 newest conversations and finds one by words of its title")
    func picker() async throws {
      let (_, client) = try await fakeRoot()
      for index in 0..<25 {
        await client.seed(
          MemoFactory.detail(MemoFactory.memo("m\(index)", age: Double(index), transcript: "Plan \(index)")))
      }
      await client.seed(MemoFactory.detail(MemoFactory.memo("text", mode: .transcribe, transcript: "Plan spoken")))
      await client.seed(MemoFactory.detail(MemoFactory.memo("old", age: 900, transcript: "The café in Rome")))

      let suggested = try await ConversationQuery().suggestedEntities()
      #expect(suggested.map(\.id) == (0..<20).map { "m\($0)" })
      #expect(try await ConversationQuery().entities(matching: "rome CAFE").map(\.id) == ["old"])
      #expect(try await ConversationQuery().entities(for: ["old", "gone"]).map(\.title) == ["The café in Rome"])
    }

    @Test("Open routes to the conversation")
    func open() async throws {
      let (root, client) = try await fakeRoot()
      await client.seed(MemoFactory.detail(MemoFactory.memo("a")))

      _ = try await OpenConversationIntent(target: ConversationEntity(id: "a", title: "memo a")).perform()

      #expect(root.router.pending?.link == ConversationLink(memoID: "a"))
    }

    @Test("a deleted conversation is an error and opens nothing")
    func openDeleted() async throws {
      let (root, client) = try await fakeRoot()
      await client.seed(MemoFactory.detail(MemoFactory.memo("a")))
      _ = try await client.deleteMemo(id: "a")

      for id in ["a", "never"] {
        await #expect(throws: ConversationIntentError.gone) {
          _ = try await OpenConversationIntent(target: ConversationEntity(id: id, title: "memo")).perform()
        }
      }
      #expect(root.router.pending == nil)
    }
  }
}
