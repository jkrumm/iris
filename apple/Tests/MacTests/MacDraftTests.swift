import AppKit
import Foundation
import IrisCore
import Testing

@testable import IrisMac

@MainActor
@Suite("Mac drafts")
struct MacDraftTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: "mac-drafts-\(UUID().uuidString)")

  private var file: URL { folder.appending(path: "drafts.json") }

  /// A fake root that keeps its drafts in this test's folder, as a fresh start of the app does.
  private func root(
    _ credentials: InMemoryCredentialStore = InMemoryCredentialStore(), updateEngine: ScriptedUpdateEngine? = nil,
    delay: Duration = .milliseconds(500)
  ) -> MacCompositionRoot {
    MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument, "-IrisFakeStepMs", "40"], credentials: credentials,
      poster: RecordingNotificationPoster(), updateEngine: updateEngine,
      drafts: DraftStore(url: file, delay: delay))
  }

  private func connected() throws -> InMemoryCredentialStore {
    let credentials = InMemoryCredentialStore()
    try credentials.save(try #require(ConnectionCredentials(urlText: "https://a.example.com", token: "one")))
    return credentials
  }

  private func save(_ root: MacCompositionRoot, url: String = "https://a.example.com", token: String) {
    root.connectionForm.urlText = url
    root.connectionForm.tokenText = token
    root.connectionForm.save()
  }

  /// What AppKit posts as the app ends.
  private func quit() {
    NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApp)
  }

  private func kept(_ credentials: InMemoryCredentialStore) -> String? {
    root(credentials).composer(for: nil).text
  }

  @Test("a conversation's and the quick ask's text come back after a quit")
  func overARestart() {
    let first = root(delay: .seconds(60))
    first.composer(for: SampleData.hermesThreadID).text = "in the conversation"
    first.quickAskComposer.text = "in the popover"
    quit()

    let second = root()
    #expect(second.composer(for: SampleData.hermesThreadID).text == "in the conversation")
    #expect(second.quickAskComposer.text == "in the popover")
    #expect(second.composer(for: nil).text.isEmpty, "the quick ask is a place of its own")
  }

  @Test("an update writes the drafts before it relaunches the app")
  func beforeARelaunch() {
    let engine = ScriptedUpdateEngine()
    let first = root(updateEngine: engine, delay: .seconds(60))
    first.composer(for: nil).text = "before the update"
    engine.onWillRelaunch?()

    #expect(root().composer(for: nil).text == "before the update")
  }

  @Test("saving the same connection with a new token keeps the draft")
  func newToken() throws {
    let credentials = try connected()
    let app = root(credentials)
    app.composer(for: nil).text = "half a sentence"
    save(app, token: "two")

    #expect(app.composer(for: nil).text == "half a sentence")
  }

  @Test("another server shows none of the drafts; the way back shows them again")
  func switchedServer() throws {
    let credentials = try connected()
    let app = root(credentials)
    app.composer(for: nil).text = "for server a"
    app.quickAskComposer.text = "asked of a"
    save(app, url: "https://b.example.com", token: "one")
    #expect(app.composer(for: nil).text.isEmpty && app.quickAskComposer.text.isEmpty)

    save(app, token: "one")
    #expect(app.composer(for: nil).text == "for server a")
    #expect(app.quickAskComposer.text == "asked of a")
  }

  @Test("a deleted conversation's draft goes with it", .timeLimit(.minutes(1)))
  func deletedConversation() async throws {
    // No delayed write runs in this test: after the delete only the store's own flush reaches the file.
    let app = root(delay: .seconds(600))
    let fake = try #require(app.fakeAPI)
    let start = Date()
    for (index, id) in ["conv-first", "conv-second"].enumerated() {
      let at = start.addingTimeInterval(Double(index + 1) * 60)
      let memo = Memo(
        id: id, mode: .hermes, device: "iphone", startedAt: at, state: .notified, transcript: id, threadId: "conv",
        createdAt: at, updatedAt: at)
      await fake.seed(MemoDetail(memo: memo, steps: []))
    }
    app.begin()
    #expect(
      await eventually {
        await app.windowHistory.load()
        return app.windowHistory.memos.contains { $0.conversation != nil }
      })
    app.composer(for: "conv").text = "never sent"
    quit()
    #expect(root().composer(for: "conv").text == "never sent")

    let row = try #require(app.windowHistory.memos.first { $0.conversation != nil })
    await app.windowHistory.delete(row)

    #expect(root().composer(for: "conv").text.isEmpty)
  }

  @Test("a sent memo's draft is gone, also when the connection is saved during the send", .timeLimit(.minutes(1)))
  func sent() async throws {
    let credentials = try connected()
    let app = root(credentials, delay: .milliseconds(1))
    let fake = try #require(app.fakeAPI)
    let composer = app.composer(for: nil)
    composer.text = "Send me once"
    let held = await fake.hold(.createTextMemo)
    let sending = Task { await app.sendTyped(composer, mode: .hermes) }
    await held.waitUntilHeld()
    save(app, token: "two")
    held.release()
    _ = await sending.value
    quit()

    #expect(app.composer(for: nil).text.isEmpty)
    #expect(kept(credentials) == "")
  }

  /// A conversation whose newest reply asks a question, so typed text is looked up as its answer first.
  private func askingConversation(_ fake: FakeAPIClient) async -> MacMemoDetailModel {
    var ask = AskSamples.reply
    ask.text = .off
    await fake.seed(ask)
    let memo = Memo(
      id: "a", mode: .hermes, device: "iphone", startedAt: AskSamples.now, state: .notified,
      replyAsk: ReplyAskRef(askId: ask.id), createdAt: AskSamples.now, updatedAt: AskSamples.now)
    return MacMemoDetailModel(memoID: memo.id, memo: memo, client: fake, pasteboard: MacPasteboard())
  }

  @Test("a kill after a send does not bring the sent text back", .timeLimit(.minutes(1)))
  func killAfterTheSend() async throws {
    let credentials = try connected()
    let app = root(credentials, delay: .seconds(600))
    let fake = try #require(app.fakeAPI)
    let composer = app.composer(for: nil)
    composer.text = "Hello"
    quit()
    let gate = await fake.hold(.createTextMemo)
    let sending = Task { await app.sendTyped(composer, mode: .hermes) }
    await gate.waitUntilHeld()
    composer.text = "Hello world"
    quit()
    gate.release()
    #expect(await sending.value)

    #expect(kept(credentials) == " world")
  }

  @Test("a kill while the question is looked up keeps the text, and what was typed meanwhile", .timeLimit(.minutes(1)))
  func killDuringTheLookup() async throws {
    let credentials = try connected()
    // No delayed write runs in this test: what the next start finds was written at once.
    let app = root(credentials, delay: .seconds(600))
    let fake = try #require(app.fakeAPI)
    let conversation = await askingConversation(fake)
    let composer = app.composer(for: SampleData.hermesThreadID)
    composer.text = "Question"
    let lookup = await fake.hold(.ask)
    let sending = Task { await app.send(composer, through: conversation) }
    await lookup.waitUntilHeld()
    #expect(composer.text.isEmpty)
    #expect(root(credentials).composer(for: SampleData.hermesThreadID).text == "Question")

    composer.text = "next"
    await app.send(composer, through: conversation)
    #expect(composer.text == "next")
    quit()
    #expect(root(credentials).composer(for: SampleData.hermesThreadID).text == "Question\nnext")
    lookup.release()
    await sending.value
  }
}
