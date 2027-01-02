import AppKit
import IrisCore
import SwiftUI
import Testing

@testable import IrisMac

@MainActor
@Suite("Mac menu commands")
struct MacCommandsTests {
  private var chatCommands: [MacCommand] { MacCommand.allCases.filter { $0.menu == .chat } }

  /// The fake app with its main window open and the window's list loaded.
  private func openRoot() async -> MacCompositionRoot {
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster())
    root.begin()
    // `begin` seeds the sample conversations in a task of its own; a test opens one at once.
    if let api = root.fakeAPI { await SampleData.seed(api) }
    root.windowDidAppear()
    await root.windowHistory.load()
    return root
  }

  /// Selects \(id) and loads its detail, as the pane does.
  private func open(_ id: String, in root: MacCompositionRoot) async -> MacMemoDetailModel {
    root.selectedMemoID = id
    let model = root.detailModel(for: id)
    await model.load()
    return model
  }

  private func calls(_ root: MacCompositionRoot, where matches: (FakeAPIClient.Call) -> Bool) async -> Int {
    await root.fakeAPI?.calls.filter(matches).count ?? 0
  }

  private func flagWrites(_ root: MacCompositionRoot) async -> Int {
    await calls(root) { if case .setFlags = $0 { true } else { false } }
  }

  @Test("every memo control names an entry of the Chat menu, and shows that entry's key")
  func controlsHaveCommands() {
    for control in MacMemoControl.allCases {
      #expect(control.command.menu == .chat, "\(control)")
      #expect(control.shortcut == control.command.key?.symbol, "\(control)")
    }
  }

  @Test("no key is bound twice, and the symbols are written as the menu draws them")
  func keysAreUnique() {
    let keys = MacCommand.allCases.compactMap(\.key)
    #expect(Set(keys).count == keys.count)
    #expect(MacCommand.delete.key?.symbol == "⌘⌫")
    #expect(MacCommand.archive.key?.symbol == "⌃⌘A")
    #expect(MacCommand.playReply.key?.symbol == "⌥⌘P")
  }

  @Test("Ask Iris carries the recorded global key and no second one, and opens the panel")
  func askCommand() async {
    let hotkey = FakeTakeHotkey(shortcut: "⌃⌥J")
    hotkey.menuShortcut = KeyboardShortcut("j", modifiers: [.control, .option])
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster(), askHotkey: hotkey)
    #expect(MacCommand.askIris.key == nil && MacCommand.askIris.menu == .file)
    #expect(root.menuShortcut(for: .askIris) == hotkey.menuShortcut && root.askKeyDescription == "⌃⌥J")
    hotkey.menuShortcut = nil
    root.keysChanged()
    #expect(root.menuShortcut(for: .askIris) == nil)
    root.perform(.askIris)
    #expect(root.askPanel.isVisible)
    root.askPanel.close()
  }

  @Test("without an open chat every Chat entry is off; New Memo and Transcribe stay on without a window")
  func disabledWithoutAChat() async {
    let root = await openRoot()
    #expect(root.commandState.chat == nil)
    #expect(chatCommands.allSatisfy { !$0.isEnabled(in: root.commandState) })

    root.windowDidDisappear()
    await root.call.refreshOffer()
    let closed = root.commandState
    #expect(MacCommand.allCases.filter { $0.isEnabled(in: closed) } == [.newMemo, .askIris, .transcribe, .callHermes])
  }

  @Test("a search locks the list's scopes, and a text field keeps Command-Delete")
  func disabledByState() {
    var state = MacCommandState(isConfigured: true, isWindowOpen: true, chat: .init(canDelete: true))
    #expect(MacCommand.chats.isEnabled(in: state) && MacCommand.delete.isEnabled(in: state))
    state.isSearching = true
    state.isEditingText = true
    #expect(!MacCommand.chats.isEnabled(in: state) && !MacCommand.transcripts.isEnabled(in: state))
    #expect(!MacCommand.all.isEnabled(in: state) && !MacCommand.delete.isEnabled(in: state))
  }

  @Test("only an editable text counts as typing")
  func textFocus() {
    let focus = MacFocus()
    let text = NSTextView()
    focus.keyboardMoved(to: text)
    #expect(focus.isEditingText)
    text.isEditable = false
    focus.keyboardMoved(to: text)
    #expect(!focus.isEditingText)
  }

  @Test("File, Edit and View entries act on the window")
  func windowCommands() async throws {
    let root = await openRoot()
    root.perform(.agents)
    #expect(root.scope == .agents)
    root.perform(.find)
    #expect(root.scope == .chats && root.focus.isAsked(.search))
    for (command, scope) in [(MacCommand.transcripts, HistoryScope.transcripts), (.all, .all), (.chats, .chats)] {
      root.scope = .agents
      root.perform(command)
      #expect(root.scope == .chats && root.windowHistory.filters.scope == scope)
    }

    root.selectedMemoID = SampleData.chatThreadID
    root.perform(.newMemo)
    #expect(root.selectedMemoID == nil && root.focus.isAsked(.composer))

    let lists: (FakeAPIClient.Call) -> Bool = { if case .listMemos = $0 { true } else { false } }
    let listed = await calls(root, where: lists)
    root.perform(.refresh)
    #expect(await eventually { await calls(root, where: lists) > listed })

    let engine = try #require(root.fakeTake)
    root.perform(.transcribe)
    await root.recording.settled()
    #expect(root.recording.isRecording && engine.startedModes == [.transcribe])
    root.perform(.transcribe)
    await root.recording.settled()
    #expect(!root.recording.isRecording && engine.startedModes == [.transcribe])
  }

  @Test("Reply, Reply by Voice, Play, Copy and Details act on the open chat")
  func chatCommandsAct() async throws {
    let root = await openRoot()
    let id = SampleData.chatThreadID
    let model = await open(id, in: root)

    root.perform(.reply)
    #expect(root.focus.isAsked(.composer, memoID: id))
    root.perform(.details)
    #expect(model.isShowingDetails)
    root.perform(.copyReply)
    #expect(model.copied == .reply)
    root.perform(.copyTranscript)
    #expect(model.copied == .transcript)
    root.perform(.playReply)
    #expect(root.windowPlayer.isReplyCurrent(id))
    root.perform(.playReply)
    #expect(!root.windowPlayer.isReplyCurrent(id))
    root.perform(.playRecording)
    #expect(root.windowPlayer.isCurrent(id, .recording))
    root.windowPlayer.stop()

    let engine = try #require(root.fakeTake)
    root.perform(.replyByVoice)
    await root.recording.settled()
    #expect(engine.startedModes == [.hermes] && engine.startedThreadIDs == [model.replyThreadID])
    root.recording.cancel()
    await root.recording.settled()
  }

  @Test("Continue Recording records into the open transcript")
  func continueRecording() async throws {
    let root = await openRoot()
    _ = await open(SampleData.transcriptPartID, in: root)
    let engine = try #require(root.fakeTake)
    root.perform(.continueRecording)
    await root.recording.settled()
    #expect(engine.startedThreadIDs == [SampleData.transcriptThreadID])
    root.recording.cancel()
    await root.recording.settled()
  }

  @Test("Favorite, Done and Archive each send one request")
  func flags() async {
    for command in [MacCommand.favorite, .done, .archive] {
      let root = await openRoot()
      _ = await open(SampleData.chatThreadID, in: root)
      root.perform(command)
      #expect(await eventually { await flagWrites(root) == 1 }, "\(command)")
    }
  }

  @Test("Delete asks first, Send to a chat asks for the chat and Retry sends one request")
  func deleteFactoryAndRetry() async throws {
    let root = await openRoot()
    let api = try #require(root.fakeAPI)
    await api.setFactory("https://factory.example.com")
    await root.factory.refreshAddress()
    let failed = "9e2c4b70-1a58-4d36-8f07-5b3a6d1c8e24"
    _ = await open(failed, in: root)

    root.perform(.sendToFactory)
    #expect(root.factoryRequest?.id == failed)
    root.perform(.delete)
    #expect(root.deleteRequest?.memo.id == failed)

    root.perform(.retry)
    let retries: (FakeAPIClient.Call) -> Bool = { if case .retryMemo = $0 { true } else { false } }
    #expect(await eventually { await calls(root, where: retries) == 1 })
  }
}
