import AppKit
import Foundation
import IrisCore
import KeyboardShortcuts
import Testing

@testable import IrisMac

/// The ask panel on the fake composition: the real panel and controller, the fake server and pipeline.
@MainActor
@Suite("Ask panel")
struct AskPanelTests {
  private let poster = RecordingNotificationPoster()
  private let hotkey = FakeTakeHotkey(shortcut: "⌃⌥I")
  private let engine = FakeTakeEngine()

  /// `stepMs`: how long the fake pipeline takes per stage.
  private func loadedRoot(stepMs: Int = 60) async -> MacCompositionRoot {
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument, "-IrisFakeStepMs", String(stepMs)],
      credentials: InMemoryCredentialStore(), poster: poster, takeEngine: engine,
      permission: FakeMicrophonePermission(), hotkey: FakeTakeHotkey(), askHotkey: hotkey)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    return root
  }

  private func sent(by root: MacCompositionRoot) async -> [CreateTextMemoRequest] {
    await root.fakeAPI?.calls.compactMap { (call) -> CreateTextMemoRequest? in
      guard case .createTextMemo(let request) = call else { return nil }
      return request
    } ?? []
  }

  private func banners(for id: String) async -> Int {
    await poster.posted.filter { $0.memoID == id }.count
  }

  @Test("the key opens the panel and closes it, and Iris does not come to the front")
  func keyToggles() async {
    let root = await loadedRoot()
    root.installHotkey()
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    hotkey.press()
    #expect(await eventually { root.askPanel.isVisible })
    #expect(root.askPanel.panel is NonActivatingPanel)
    #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
    #expect(root.recording.phase == .idle, "the other key's take is not touched")
    hotkey.press()
    #expect(await eventually { !root.askPanel.isVisible })
  }

  @Test("two Returns send one memo, which starts a new chat and leaves the window's selection alone")
  func returnSendsOnce() async throws {
    let root = await loadedRoot()
    let model = root.askPanel.model
    #expect(model.state == .empty)
    model.composer.text = "Where do we stand?"
    async let first: Void = model.send()
    async let second: Void = model.send()
    _ = await (first, second)

    let requests = await sent(by: root)
    #expect(requests.map(\.text) == ["Where do we stand?"])
    #expect(requests.first?.threadId == nil && requests.first?.mode == .hermes)
    #expect(model.composer.text.isEmpty && root.selectedMemoID == nil)
    let answer = try #require(model.answer)
    #expect(answer.memoID == requests.first?.id)
    #expect(
      await eventually {
        await answer.load()
        return model.state == .answered
      })
    #expect(model.copyText?.isEmpty == false)
  }

  @Test("the answer streams into the panel, from a composer with a draft of its own")
  func streamsTheAnswer() async throws {
    let root = await loadedRoot()
    let model = root.askPanel.model
    #expect(model.composer !== root.composer(for: nil), "the panel's draft is its own")
    model.composer.text = "Where do we stand?"
    await model.send()

    let answer = try #require(model.answer)
    #expect(answer.turns.first?.content == .user("Where do we stand?"))
    // The fake streams the answer in pieces: the first streaming turn holds a prefix, so wait for the whole text.
    let full = "This is the fake answer to your message."
    #expect(
      await eventually {
        answer.turns.contains { turn in
          switch turn.content {
          case .streaming(let markdown, _): markdown == full
          case .assistant(let markdown, _, _, _): markdown == full
          default: false
          }
        }
      })
  }

  @Test("the popover's line closes the popover and opens the panel")
  func popoverLine() async {
    let root = await loadedRoot()
    let popover = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless], backing: .buffered,
      defer: false)
    popover.isReleasedWhenClosed = false
    popover.orderFrontRegardless()
    root.askFromMenu(closing: popover)
    #expect(root.askPanel.isVisible && !popover.isVisible)
    root.askPanel.close()
  }

  @Test("a draft kept from the popover's former question line shows in the panel")
  func keptDraftShows() async {
    let drafts = DraftStore()
    drafts.save(.init(text: "Typed before the update"), server: nil, place: .conversation("quick-ask"))
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(), poster: poster,
      drafts: drafts)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    root.askPanel.open()
    #expect(root.askPanel.model.composer.text == "Typed before the update")
    root.askPanel.close()
  }

  @Test("the two global keys cannot be the same combination")
  func sameKeyIsRefused() {
    let voice = KeyboardShortcuts.Shortcut(.m, modifiers: [.control, .option])
    let ask = KeyboardShortcuts.Shortcut(.i, modifiers: [.control, .option])
    #expect(MacKeyConflict.voiceKey.refusal(of: voice, other: voice) == "This key already starts a recording.")
    #expect(MacKeyConflict.askKey.refusal(of: ask, other: ask) == "This key already opens the Ask panel.")
    #expect(MacKeyConflict.voiceKey.refusal(of: ask, other: voice) == nil)
    #expect(MacKeyConflict.askKey.refusal(of: voice, other: nil) == nil)
    #expect(MacKeyConflict.voiceKey.validate(voice, other: voice) != .allow)
  }

  @Test("Tab sends the typed text into the last chat, and a second Tab takes it back to a new one")
  func tabContinues() async throws {
    let root = await loadedRoot()
    let model = root.askPanel.model
    let chat = try #require(model.recentChat)
    root.composer(for: chat.threadID).text = "the chat's own draft"
    model.composer.text = "And the second one?"
    model.switchChat()
    #expect(model.continues == chat && model.composer.text == "And the second one?")
    model.switchChat()
    #expect(model.continues == nil && root.quickAskComposer.text == "And the second one?")
    model.switchChat()
    #expect(root.quickAskComposer.text.isEmpty, "the text is in one place")
    await model.send()

    let requests = await sent(by: root)
    #expect(requests.map(\.threadId) == [chat.threadID] && requests.first?.text == "And the second one?")
    #expect(model.answer?.memoID == requests.first?.id, "the answer shows in the panel")
    #expect(root.composer(for: chat.threadID).text == "the chat's own draft")
  }

  @Test("the text survives the switch in the kept draft too")
  func switchKeepsTheDraft() async throws {
    let drafts = DraftStore()
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(), poster: poster,
      drafts: drafts)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    let model = root.askPanel.model
    model.composer.text = "Half a question"
    for _ in 0..<3 {
      model.switchChat()
      #expect(drafts.draft(server: nil, places: [.conversation("quick-ask")])?.text == "Half a question")
    }
  }

  @Test("what already waits for a new chat is never wiped by a text that comes along")
  func keepsTheWaitingText() async {
    let root = await loadedRoot()
    let ask = root.askPanel
    ask.model.switchChat()
    #expect(ask.model.continues != nil)
    root.quickAskComposer.text = "already waiting"
    ask.open()
    #expect(ask.model.continues == nil && ask.model.composer.text == "already waiting")

    ask.model.switchChat()
    root.quickAskComposer.text = "and again"
    ask.model.switchChat()
    #expect(ask.model.composer.text == "and again\nalready waiting")
    ask.close()
  }

  @Test("closing keeps the text; an empty field opens on a new chat again")
  func closingKeepsTheText() async {
    let root = await loadedRoot()
    let ask = root.askPanel
    ask.open()
    ask.model.composer.text = "Not finished"
    ask.model.switchChat()
    // What Escape and the Close button call.
    ask.model.close()
    #expect(!ask.isVisible)
    ask.open()
    #expect(ask.isVisible && ask.model.composer.text == "Not finished" && ask.model.continues != nil)
    ask.model.composer.text = ""
    ask.close()
    ask.open()
    #expect(ask.model.continues == nil)
    ask.close()
  }

  @Test("Command-O closes the panel and selects the chat in the window")
  func openInWindow() async throws {
    let root = await loadedRoot()
    let ask = root.askPanel
    ask.open()
    ask.model.composer.text = "Continue this in the window"
    await ask.model.send()
    let id = try #require(ask.model.answer?.memoID)
    let before = root.windowRequest
    ask.model.openInWindow()
    #expect(root.selectedMemoID == id && root.windowRequest == before + 1 && !ask.isVisible)
    #expect(root.quickAnswer == nil, "the answer has moved to the window")

    ask.open()
    ask.model.switchChat()
    let chat = try #require(ask.model.continues)
    ask.model.openInWindow()
    #expect(root.selectedMemoID == chat.memoID, "without an answer it is the chat the question would continue")
  }

  @Test("closing while Hermes works keeps the answer running and posts one banner")
  func closingWhileBusy() async throws {
    let root = await loadedRoot(stepMs: 200)
    let ask = root.askPanel
    ask.open()
    ask.model.composer.text = "Take your time"
    await ask.model.send()
    let answer = try #require(ask.model.answer)
    #expect(ask.model.state == .busy)
    ask.close()
    #expect(await eventually { await banners(for: answer.memoID) == 1 })
    // The panel's own reload can overtake one of these, which then changes nothing.
    #expect(
      await eventually {
        await answer.load()
        return ask.model.state == .answered
      })
    await root.notifier.memoDone(id: answer.memoID)
    #expect(await banners(for: answer.memoID) == 1)
  }

  @Test("an answer that shows in the open panel posts no banner")
  func openPanelNeedsNoBanner() async throws {
    let root = await loadedRoot()
    let ask = root.askPanel
    ask.open()
    ask.model.composer.text = "Short one"
    await ask.model.send()
    let answer = try #require(ask.model.answer)
    #expect(
      await eventually {
        await answer.load()
        return ask.model.state == .answered
      })
    await root.notifier.memoDone(id: answer.memoID)
    #expect(await banners(for: answer.memoID) == 0)
    ask.close()
  }

  @Test("a refusal keeps the text and says why")
  func failureKeepsTheText() async {
    let root = await loadedRoot()
    let model = root.askPanel.model
    await root.fakeAPI?.enqueueFailure(
      .server(status: 400, body: ErrorBody(error: .badRequest, message: "text is not acceptable")),
      for: .createTextMemo)
    model.composer.text = "Refuse me"
    await model.send()
    #expect(model.state == .failed && model.composer.text == "Refuse me" && model.composer.failure != nil)
  }

  @Test("without the server the question is queued, and an older answer goes")
  func offlineQueues() async {
    let root = await loadedRoot()
    root.queuedNoteDuration = .seconds(60)
    let model = root.askPanel.model
    model.composer.text = "First"
    await model.send()
    #expect(model.answer != nil)
    await root.fakeAPI?.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)
    model.composer.text = "Second"
    await model.send()
    #expect(model.state == .queued && model.composer.text.isEmpty && model.answer == nil)

    await root.fakeAPI?.enqueueFailure(
      .server(status: 400, body: ErrorBody(error: .badRequest, message: "text is not acceptable")),
      for: .createTextMemo)
    model.composer.text = "Third"
    await model.send()
    #expect(model.state == .failed && !model.isQueued, "a refusal does not stand beside the note of the last question")
  }

  @Test("without a connection the panel offers the setup and sends nothing")
  func notSetUp() async {
    let root = MacCompositionRoot(
      arguments: [], credentials: InMemoryCredentialStore(), poster: poster, takeEngine: engine,
      permission: FakeMicrophonePermission(), hotkey: FakeTakeHotkey(), askHotkey: hotkey, drafts: DraftStore())
    let model = root.askPanel.model
    #expect(model.state == .notSetUp)
    model.composer.text = "Anybody there?"
    await model.send()
    #expect(model.composer.text == "Anybody there?" && !model.composer.isSending)
    let before = root.onboardingRequest
    model.setUp()
    #expect(root.onboardingRequest == before + 1)
  }

  @Test("the microphone closes the panel and records into the chosen chat; the panel stays below the recording")
  func microphone() async throws {
    let root = await loadedRoot()
    let ask = root.askPanel
    ask.open()
    let chat = try #require(ask.model.recentChat)
    ask.model.switchChat()
    ask.model.talk()
    #expect(!ask.isVisible)
    await root.recording.settled()
    #expect(root.recording.isRecording && engine.startedThreadIDs == [chat.threadID])

    ask.open()
    if !NSScreen.screens.isEmpty {
      let recording = try #require(root.recordingPanel.panel)
      let panel = try #require(ask.panel)
      #expect(panel.frame.maxY <= recording.frame.minY)
    }
    ask.model.talk()
    await root.recording.settled()
    #expect(root.recording.isRecording, "the panel's microphone never ends a take that runs")
    ask.close()
    root.recording.cancel()
    await root.recording.settled()
  }
}
