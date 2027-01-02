import AppKit
import IrisCore
import IrisUI
import SwiftUI

/// The menus of the menu bar that carry the app's commands.
enum MacCommandMenu {
  case file, edit, view, chat
}

/// A menu key: the character and its modifiers, and how a tooltip writes it.
struct MacCommandKey: Hashable {
  let character: Character
  var modifiers: EventModifiers = .command

  var shortcut: KeyboardShortcut { KeyboardShortcut(KeyEquivalent(character), modifiers: modifiers) }

  /// As the menu draws it: the modifiers in the system's order, then the key.
  var symbol: String {
    var text = ""
    if modifiers.contains(.control) { text += "⌃" }
    if modifiers.contains(.option) { text += "⌥" }
    if modifiers.contains(.shift) { text += "⇧" }
    if modifiers.contains(.command) { text += "⌘" }
    return text + (character == KeyEquivalent.delete.character ? "⌫" : character.uppercased())
  }

  // The modifiers are not Hashable on their own.
  func hash(into hasher: inout Hasher) {
    hasher.combine(character)
    hasher.combine(modifiers.rawValue)
  }
}

/// What the commands can see of the app: a plain value, so what is enabled is decided in one place and can be tested.
struct MacCommandState: Equatable {
  /// The chat open in the main window's detail column.
  struct Chat: Equatable {
    var canReply = false
    var canSwitchReceiver = false
    var canReadReply = false
    var isReadingReply = false
    var hasRecording = false
    var isPlayingRecording = false
    var canContinue = false
    var hasReply = false
    var hasTranscript = false
    var canSendToFactory = false
    var isFavorite = false
    var isDone = false
    var isArchived = false
    var canDelete = false
    var retrySteps: [MemoStep] = []
    var isRetrying = false
  }

  var isConfigured = false
  var isWindowOpen = false
  var isSearching = false
  var isRecording = false
  /// The server takes calls; without that no call entry is drawn.
  var isCallOffered = false
  /// A call is coming up, running or ending.
  var isCalling = false
  var isRefreshing = false
  /// A text field of the key window has the keyboard: Command-Delete is the field's.
  var isEditingText = false
  /// A narrow window shows a chat in the place of the list.
  var canGoBack = false
  var textStep = MacTextScale.standardStep
  var chat: Chat?
}

/// Every command of the menu bar, in menu order: its menu, title, key and when it can be used. The menus and the tests read this list,
/// and each ``MacMemoControl`` names the command that does the same.
enum MacCommand: CaseIterable {
  case newMemo, askIris, transcribe, callHermes
  case find
  case chats, transcripts, all, agents, refresh
  case backToChats, toggleSidebar
  case biggerText, smallerText, actualTextSize
  case reply, replyByVoice, switchReceiver, callInChat
  case playReply, playRecording, continueRecording
  case copyReply, copyTranscript, sendToFactory
  case favorite, done, archive
  case details, retry, delete

  var menu: MacCommandMenu {
    switch self {
    case .newMemo, .askIris, .transcribe, .callHermes: .file
    case .find: .edit
    case .chats, .transcripts, .all, .agents, .refresh, .backToChats, .toggleSidebar, .biggerText, .smallerText,
      .actualTextSize:
      .view
    default: .chat
    }
  }

  /// The group within its menu; a divider separates two groups.
  var group: Int {
    switch self {
    case .newMemo, .askIris, .transcribe, .callHermes, .find, .chats, .transcripts, .all, .agents, .reply,
      .replyByVoice,
      .switchReceiver, .callInChat:
      0
    case .refresh, .playReply, .playRecording, .continueRecording: 1
    case .copyReply, .copyTranscript, .sendToFactory, .backToChats, .toggleSidebar: 2
    case .favorite, .done, .archive, .biggerText, .smallerText, .actualTextSize: 3
    case .details, .retry, .delete: 4
    }
  }

  var key: MacCommandKey? {
    switch self {
    case .newMemo: MacCommandKey(character: "n")
    case .transcribe: MacCommandKey(character: "t", modifiers: [.command, .shift])
    case .callHermes: MacCommandKey(character: "n", modifiers: [.command, .shift])
    case .callInChat: MacCommandKey(character: "l", modifiers: [.command, .shift])
    case .find: MacCommandKey(character: "f")
    case .chats: MacCommandKey(character: "1")
    case .transcripts: MacCommandKey(character: "2")
    case .all: MacCommandKey(character: "3")
    case .agents: MacCommandKey(character: "4")
    case .refresh: MacCommandKey(character: "r")
    case .backToChats: MacCommandKey(character: "[")
    case .toggleSidebar: MacCommandKey(character: "s", modifiers: [.command, .control])
    case .reply: MacCommandKey(character: "l")
    case .replyByVoice: MacCommandKey(character: "r", modifiers: [.command, .shift])
    case .switchReceiver: MacCommandKey(character: "h", modifiers: [.command, .shift])
    case .playReply: MacCommandKey(character: "p", modifiers: [.command, .option])
    case .copyReply: MacCommandKey(character: "c", modifiers: [.command, .shift])
    case .favorite: MacCommandKey(character: "d")
    case .archive: MacCommandKey(character: "a", modifiers: [.command, .control])
    case .delete: MacCommandKey(character: KeyEquivalent.delete.character)
    case .biggerText: MacCommandKey(character: "+")
    case .smallerText: MacCommandKey(character: "-")
    case .actualTextSize: MacCommandKey(character: "0")
    // Ask Iris shows the recorded global key (`MacCompositionRoot.menuShortcut(for:)`).
    case .askIris, .playRecording, .continueRecording, .copyTranscript, .sendToFactory, .done, .details, .retry: nil
    }
  }

  /// A call entry is not drawn while the server offers no calls.
  func isHidden(in state: MacCommandState) -> Bool {
    switch self {
    case .callHermes: !state.isCallOffered && !state.isCalling
    case .callInChat: !state.isCallOffered
    default: false
    }
  }

  func title(in state: MacCommandState) -> String {
    // swiftlint:disable:previous function_body_length - one sequence, a split for the number alone hides it
    let chat = state.chat
    return switch self {
    case .newMemo: String(localized: "New Memo", comment: "Menu bar: opens the New memo page")
    case .askIris: String(localized: "Ask Iris", comment: "Menu bar and Settings: the ask panel")
    case .transcribe:
      state.isRecording
        // swiftlint:disable:next void_function_in_ternary - the ternary gives a value, the rule misreads an implicit return
        ? String(localized: "Stop", comment: "Stops the take")
        : String(localized: "Transcribe", comment: "Starts a transcript-only take from the main window's toolbar")
    case .callHermes:
      state.isCalling
        // swiftlint:disable:next void_function_in_ternary - the ternary gives a value, the rule misreads an implicit return
        ? String(localized: "End call", comment: "Menu bar: hangs up the running call")
        : String(localized: "Call Hermes", comment: "Menu bar: starts a call")
    case .callInChat:
      String(localized: "Call About This Chat", comment: "Menu bar: a call that continues the open conversation")
    case .find: String(localized: "Find", comment: "Menu bar: puts the keyboard into the list's search")
    case .chats: HistoryScope.chats.title
    case .transcripts: HistoryScope.transcripts.title
    case .all: HistoryScope.all.title
    case .agents: String(localized: "Agents", comment: "Sidebar item: questions and pinned cards from agents")
    case .refresh: String(localized: "Refresh", comment: "The refresh button")
    case .backToChats:
      String(localized: "Back to Chats", comment: "Menu bar and toolbar: from a chat to the list in a narrow window")
    case .toggleSidebar:
      String(localized: "Toggle Sidebar", comment: "Menu bar and toolbar: shows or hides the sidebar")
    case .biggerText: String(localized: "Bigger", comment: "Menu bar: larger text")
    case .smallerText: String(localized: "Smaller", comment: "Menu bar: smaller text")
    case .actualTextSize: String(localized: "Actual Size", comment: "Menu bar: the text size as the system gives it")
    case .reply: String(localized: "Reply", comment: "Menu bar: puts the keyboard into the reply field")
    case .replyByVoice:
      String(localized: "Reply by Voice", comment: "Menu bar: records a spoken reply in the conversation")
    case .switchReceiver:
      String(localized: "Switch Recipient", comment: "Menu bar: the reply goes to the chat or to Hermes")
    case .playReply:
      chat?.isReadingReply == true
        // swiftlint:disable:next void_function_in_ternary - the ternary gives a value, the rule misreads an implicit return
        ? String(localized: "Stop Reply", comment: "Menu bar: stops the spoken reply")
        : String(localized: "Play Reply", comment: "Menu bar: speaks the reply")
    case .playRecording:
      chat?.isPlayingRecording == true
        // swiftlint:disable:next void_function_in_ternary - the ternary gives a value, the rule misreads an implicit return
        ? String(localized: "Stop Recording", comment: "Menu bar: stops the user's recording")
        : String(localized: "Play Recording", comment: "Menu bar: plays what the user said")
    case .continueRecording:
      String(localized: "Continue Recording", comment: "Menu bar: records another part of this transcript")
    case .copyReply: String(localized: "Copy Reply", comment: "Menu bar: copies the reply")
    case .copyTranscript: String(localized: "Copy Transcript", comment: "Menu bar: copies the transcript")
    case .sendToFactory: FactoryWords.send
    case .favorite:
      chat?.isFavorite == true
        // swiftlint:disable:next void_function_in_ternary - the ternary gives a value, the rule misreads an implicit return
        ? String(localized: "Unfavorite", comment: "Context menu")
        : String(localized: "Favorite", comment: "Context menu")
    case .done:
      chat?.isDone == true
        // swiftlint:disable:next void_function_in_ternary - the ternary gives a value, the rule misreads an implicit return
        ? String(localized: "Not done", comment: "Context menu") : String(localized: "Done", comment: "Context menu")
    case .archive:
      chat?.isArchived == true
        // swiftlint:disable:next void_function_in_ternary - the ternary gives a value, the rule misreads an implicit return
        ? String(localized: "Unarchive", comment: "Context menu")
        : String(localized: "Archive", comment: "Context menu")
    case .details: String(localized: "Details", comment: "Detail toolbar: opens the memo's details")
    case .retry: String(localized: "Retry", comment: "Detail toolbar: retries a failed step")
    case .delete: String(localized: "Delete", comment: "Context menu")
    }
  }

  func isEnabled(in state: MacCommandState) -> Bool {
    switch self {
    case .newMemo, .askIris, .transcribe: return true
    case .callHermes: return state.isCallOffered || state.isCalling
    case .find, .agents: return state.isConfigured && state.isWindowOpen
    case .chats, .transcripts, .all: return state.isConfigured && state.isWindowOpen && !state.isSearching
    case .refresh: return state.isConfigured && state.isWindowOpen && !state.isRefreshing
    case .backToChats: return state.isWindowOpen && state.canGoBack
    case .toggleSidebar: return state.isWindowOpen
    case .biggerText: return state.isWindowOpen && state.textStep < MacTextScale.steps.count - 1
    case .smallerText: return state.isWindowOpen && state.textStep > 0
    case .actualTextSize: return state.isWindowOpen && state.textStep != MacTextScale.standardStep
    default: break
    }
    guard state.isConfigured, state.isWindowOpen, let chat = state.chat else { return false }
    return switch self {
    case .reply, .replyByVoice: chat.canReply
    case .switchReceiver: chat.canSwitchReceiver
    case .callInChat: state.isCallOffered && !state.isCalling && chat.canReply
    case .playReply: chat.canReadReply
    case .playRecording: chat.hasRecording
    case .continueRecording: chat.canContinue && !state.isRecording
    case .copyReply: chat.hasReply
    case .copyTranscript: chat.hasTranscript
    case .sendToFactory: chat.canSendToFactory
    case .retry: !chat.retrySteps.isEmpty && !chat.isRetrying
    case .delete: chat.canDelete && !state.isEditingText
    default: true
    }
  }
}

// MARK: - What the commands do

extension MacCompositionRoot {
  /// The conversation the Chat menu acts on: the memo open in the detail column, and the list's row of it, which the flags and Delete
  /// read and act on (as the toolbar does).
  private var openChat: (model: MacMemoDetailModel, memo: Memo, row: Memo)? {
    guard isWindowOpen, scope != .agents, let id = selectedMemoID else { return nil }
    let model = detailModel(for: id)
    guard let memo = windowHistory.memos.first(where: { $0.id == id }) ?? model.memo else { return nil }
    return (model, memo, model.memo.flatMap { windowHistory.row(for: $0) } ?? memo)
  }

  var commandState: MacCommandState {
    var state = MacCommandState(
      isConfigured: isConfigured, isWindowOpen: isWindowOpen, isSearching: windowHistory.filters.isSearching,
      isRecording: recording.isRecording, isCallOffered: call.isOffered, isCalling: call.isActive,
      isRefreshing: isRefreshing, isEditingText: focus.isEditingText,
      canGoBack: canGoBackToChats, textStep: textSize.step)
    guard let (model, memo, row) = openChat else { return state }
    let canReply = model.isChat && model.replyThreadID != nil
    let target = replyTarget(for: model)
    state.chat = MacCommandState.Chat(
      canReply: canReply,
      canSwitchReceiver: canReply && target.isOffered && target.canSwitch,
      canReadReply: mediaSource.speech(for: memo, variant: .summary) != nil,
      isReadingReply: windowPlayer.isReplyCurrent(memo.id),
      hasRecording: mediaSource.audio(for: memo) != nil,
      isPlayingRecording: windowPlayer.isCurrent(memo.id, .recording),
      canContinue: model.continuationTarget != nil,
      hasReply: model.copyTargets.contains(.reply),
      hasTranscript: model.copyTargets.contains(.transcript),
      canSendToFactory: factory.base != nil && memo.plainTranscript != nil && memo.to == nil
        && factory.send(of: memo.id) == nil,
      isFavorite: row.favorite, isDone: row.done, isArchived: row.archived,
      canDelete: row.state.isDeletable && !deletingIDs.contains(row.id),
      retrySteps: model.retrySteps, isRetrying: model.isRetrying)
    return state
  }

  /// Runs a command of the menu bar; one that is off does nothing.
  func perform(_ command: MacCommand) {
    guard command.isEnabled(in: commandState) else { return }
    switch command {
    case .newMemo: newMemo()
    case .askIris: askPanel.open()
    case .transcribe:
      if !isWindowOpen { showMainWindow(source: "command") }
      toggleTranscribe()
    case .callHermes: toggleCall()
    case .find:
      leaveAgents()
      columns.showList()
      focus.ask(.search)
    case .chats: show(listed: .chats)
    case .transcripts: show(listed: .transcripts)
    case .all: show(listed: .all)
    case .agents: scope = .agents
    case .refresh: Task { await refresh() }
    case .backToChats: backToChats()
    case .toggleSidebar: toggleSidebar()
    case .biggerText: textSize.set(textSize.step + 1)
    case .smallerText: textSize.set(textSize.step - 1)
    case .actualTextSize: textSize.set(MacTextScale.standardStep)
    case .reply, .replyByVoice, .switchReceiver, .callInChat, .playReply, .playRecording, .continueRecording,
      .copyReply,
      .copyTranscript, .sendToFactory, .favorite, .done, .archive, .details, .retry, .delete:
      performOnChat(command)
    }
  }

  private func leaveAgents() {
    if scope == .agents { scope = .chats }
  }

  private func show(listed: HistoryScope) {
    leaveAgents()
    columns.showList()
    windowHistory.select(scope: listed)
  }

  private func performOnChat(_ command: MacCommand) {
    guard let (model, memo, row) = openChat else { return }
    let actions = MacMemoActions(root: self, model: windowHistory)
    switch command {
    case .reply: focusComposer()
    case .replyByVoice: talk(in: model.replyThreadID)
    case .switchReceiver: model.choseHermes.toggle()
    case .callInChat: startCall(conversationID: model.replyThreadID)
    case .playReply:
      if windowPlayer.isReplyCurrent(memo.id) {
        windowPlayer.stop()
      } else {
        windowPlayer.toggle(memo.id, .reply(.summary), request: mediaSource.speech(for: memo, variant: .summary))
      }
    case .playRecording: windowPlayer.toggle(memo.id, .recording, request: mediaSource.audio(for: memo))
    case .continueRecording:
      if let target = model.continuationTarget { recording.toggle(mode: .transcribe, threadID: target) }
    case .copyReply: model.copy(.reply)
    case .copyTranscript: model.copy(.transcript)
    case .sendToFactory: factoryRequest = memo
    case .favorite: actions.toggleFavorite(row)
    case .done: actions.toggleDone(row)
    case .archive: actions.toggleArchived(row)
    case .details:
      columns.showDetail()
      model.isShowingDetails.toggle()
    case .retry:
      // As a plain tap on the iPhone: from the step that failed.
      if let step = model.retrySteps.last { Task { await model.retry(from: step) } }
    case .delete: actions.requestDelete(row)
    case .newMemo, .askIris, .transcribe, .callHermes, .find, .chats, .transcripts, .all, .agents, .refresh,
      .backToChats,
      .toggleSidebar, .biggerText, .smallerText, .actualTextSize:
      break
    }
  }

  /// One of several steps a failed memo can restart from (the Retry submenu).
  func retryOpenChat(from step: MemoStep) {
    guard let model = openChat?.model else { return }
    Task { await model.retry(from: step) }
  }
}

// MARK: - The menus

struct MacCommands: Commands {
  let root: MacCompositionRoot

  var body: some Commands {
    CommandGroup(replacing: .newItem) { MacCommandItems(root: root, menu: .file) }
    CommandGroup(after: .pasteboard) {
      Divider()
      MacCommandItems(root: root, menu: .edit)
    }
    CommandGroup(before: .sidebar) {
      MacCommandItems(root: root, menu: .view)
      Divider()
    }
    CommandMenu(String(localized: "Chat", comment: "Menu bar: the menu of the open conversation")) {
      MacCommandItems(root: root, menu: .chat)
    }
  }
}

/// The entries of one menu. A view of its own, so the menu follows what it reads of the root.
private struct MacCommandItems: View {
  let root: MacCompositionRoot
  let menu: MacCommandMenu

  var body: some View {
    let state = root.commandState
    let commands = MacCommand.allCases.filter { $0.menu == menu && !$0.isHidden(in: state) }
    ForEach(commands, id: \.self) { command in
      if let previous = commands.prefix(while: { $0 != command }).last, previous.group != command.group {
        Divider()
      }
      item(command, state)
    }
  }

  @ViewBuilder private func item(_ command: MacCommand, _ state: MacCommandState) -> some View {
    let steps = state.chat?.retrySteps ?? []
    if command == .retry, steps.count > 1 {
      Menu(command.title(in: state)) {
        MacRetryStepButtons(steps: steps) { root.retryOpenChat(from: $0) }
      }
      .disabled(!command.isEnabled(in: state))
    } else {
      Button(command.title(in: state)) { root.perform(command) }
        .keyboardShortcut(root.menuShortcut(for: command))
        .disabled(!command.isEnabled(in: state))
    }
  }
}
