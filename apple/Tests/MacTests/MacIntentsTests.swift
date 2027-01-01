import AppIntents
import Foundation
import IrisCore
import Testing

@testable import IrisMac

/// The Shortcuts and Spotlight intents on the fake composition. The handler is one global, so the tests run one at a time.
@MainActor
@Suite("Mac intents", .serialized)
struct MacIntentsTests {
  private let engine = FakeTakeEngine()

  private func loadedRoot() async -> MacCompositionRoot {
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster(), takeEngine: engine, permission: FakeMicrophonePermission(),
      hotkey: FakeTakeHotkey(), askHotkey: FakeTakeHotkey(), drafts: DraftStore())
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    MacIntents.handler = root
    return root
  }

  private func sentMemos(_ root: MacCompositionRoot) async -> Bool {
    await root.fakeAPI?.calls.contains { if case .createTextMemo = $0 { true } else { false } } ?? true
  }

  @Test("Ask fills the panel and sends nothing, and a draft stays above the new text")
  func ask() async throws {
    let root = await loadedRoot()
    _ = try await AskIrisMacIntent(text: "First question").perform()
    #expect(root.askPanel.isVisible)
    #expect(root.askPanel.model.composer.text == "\n> First question")
    _ = try await AskIrisMacIntent(text: "Second question").perform()
    #expect(root.askPanel.model.composer.text == "\n> First question\n\n> Second question")
    #expect(await sentMemos(root) == false)
    root.askPanel.close()
  }

  @Test("Start Memo begins one Hermes take, and a second run leaves it alone")
  func startMemo() async throws {
    let root = await loadedRoot()
    #expect(try await root.startMemoFromIntent() == .started)
    _ = try await StartMemoMacIntent().perform()
    #expect(try await root.startMemoFromIntent() == .alreadyRunning)
    await root.recording.settled()
    #expect(root.recording.isRecording && root.recording.mode == .hermes)
    #expect(engine.calls == ["start"])
  }

  @Test("Open Chat selects the chat, and the picker suggests loaded conversations")
  func openChat() async throws {
    let root = await loadedRoot()
    root.router.ready()
    let suggested = try await ChatQuery().suggestedEntities()
    let chat = try #require(suggested.first)
    #expect(suggested.count <= ChatQuery.suggestionLimit)
    let found = try await ChatQuery().entities(matching: chat.title)
    #expect(found.contains { $0.id == chat.id })
    #expect(try await ChatQuery().entities(for: [chat.id]).map(\.id) == [chat.id])
    _ = try await OpenChatMacIntent(target: chat).perform()
    #expect(root.selectedMemoID == chat.id)
  }

  @Test("a chat the server does not have is an error, and nothing is selected")
  func unknownChat() async {
    let root = await loadedRoot()
    root.router.ready()
    await #expect(throws: MacIntentError.gone) {
      _ = try await OpenChatMacIntent(target: ChatEntity(id: "unknown", title: "gone")).perform()
    }
    #expect(root.selectedMemoID == nil)
  }

  @Test("without a connection the intent says so and onboarding opens")
  func notSetUp() async {
    let root = MacCompositionRoot(
      arguments: [], credentials: InMemoryCredentialStore(), poster: RecordingNotificationPoster(), takeEngine: engine,
      permission: FakeMicrophonePermission(), hotkey: FakeTakeHotkey(), askHotkey: FakeTakeHotkey(),
      drafts: DraftStore())
    MacIntents.handler = root
    let before = root.onboardingRequest
    await #expect(throws: MacIntentError.notConfigured) { _ = try await AskIrisMacIntent(text: "Hello").perform() }
    #expect(root.onboardingRequest == before + 1)
    #expect(engine.calls.isEmpty)
  }

  @Test("without a handler each intent ends with an error after the wait")
  func noHandler() async {
    MacIntents.handler = nil
    await #expect(throws: MacIntentError.appNotReady) { _ = try await AskIrisMacIntent(text: "Hello").perform() }
    await #expect(throws: MacIntentError.appNotReady) { _ = try await StartMemoMacIntent().perform() }
    await #expect(throws: MacIntentError.appNotReady) {
      _ = try await OpenChatMacIntent(target: ChatEntity(id: "a", title: "a")).perform()
    }
  }

  @Test("the provider lists three shortcuts")
  func shortcuts() {
    #expect(MacShortcuts.appShortcuts.count == 3)
  }
}
