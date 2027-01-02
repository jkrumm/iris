import Foundation

/// What the arrow keys walk in the popover, top to bottom: the gear and its options, the takes, a notice's button, the open
/// question's answers, the memos and the foot's commands.
enum MacPanelItem: Hashable {
  case gear, settings, update, quit
  case stop, transcribe, hermes, call
  case setUp, retry
  /// Named with its question: another question with the same options is not the chosen one.
  case answer(ask: String, option: String)
  case cancelAnswer(ask: String)
  case openAgents
  case memo(String)
  case ask, newMemo, openMain
}

/// What the popover shows that decides which items there are.
struct MacPanelContent {
  var isGearOpen = false
  var hasUpdater = false
  var isRecording = false
  /// The server takes calls, or one runs: the phone button is drawn.
  var offersCall = false
  var needsSetUp = false
  var isOffline = false
  var askID: String?
  var answers: [String] = []
  var isConfirming = false
  var memoIDs: [String] = []

  /// The gear's options: what is rarely used. No updater (fake runs), no update line.
  var options: [MacPanelItem] { hasUpdater ? [.settings, .update, .quit] : [.settings, .quit] }

  var items: [MacPanelItem] {
    var items: [MacPanelItem] = [.gear]
    if isGearOpen { items += options }
    items += isRecording ? [.stop] : [.transcribe, .hermes]
    if offersCall { items.append(.call) }
    if let askID {
      items += answers.map { .answer(ask: askID, option: $0) }
      items.append(isConfirming ? .cancelAnswer(ask: askID) : .openAgents)
    }
    if needsSetUp { items.append(.setUp) }
    if isOffline { items.append(.retry) }
    items += memoIDs.map { .memo($0) }
    return items + [.ask, .newMemo, .openMain]
  }
}

/// The keyboard's place in the popover and whether the gear is open. Nothing is chosen until an arrow key is pressed.
struct MacPanelSelection: Equatable {
  var isGearOpen = false
  private(set) var chosen: MacPanelItem?

  /// One step down (`1`) or up (`-1`), around the ends. From nothing, down starts at the top and up at the bottom.
  mutating func move(_ step: Int, over items: [MacPanelItem]) {
    guard !items.isEmpty else {
      chosen = nil
      return
    }
    guard let chosen, let index = items.firstIndex(of: chosen) else {
      self.chosen = step > 0 ? items.first : items.last
      return
    }
    self.chosen = items[(index + step + items.count) % items.count]
  }

  mutating func toggleGear() {
    if isGearOpen { closeGear() } else { isGearOpen = true }
  }

  mutating func closeGear() {
    isGearOpen = false
    if chosen == .settings || chosen == .update || chosen == .quit { chosen = .gear }
  }

  /// Drops a choice whose row left (a memo moved out, a question was answered).
  mutating func keep(_ items: [MacPanelItem]) {
    if let chosen, !items.contains(chosen) { self.chosen = nil }
  }

  /// Escape closes the gear's options first. False when there is nothing left to close but the popover.
  mutating func escape() -> Bool {
    guard isGearOpen else { return false }
    closeGear()
    return true
  }
}

/// The one line at the top of the popover: what is going on, the most pressing first.
enum MacPanelVerdict: Equatable {
  case recording, question, answer, idle

  init(isRecording: Bool, hasQuestion: Bool, unreadChats: Int) {
    self =
      if isRecording { .recording } else if hasQuestion { .question } else if unreadChats > 0 { .answer } else { .idle }
  }

  var title: String {
    switch self {
    case .recording: String(localized: "A take is running", comment: "Menu panel status line while a take records")
    case .question: String(localized: "A question is open", comment: "Menu panel status line while a question waits")
    case .answer: String(localized: "A new answer is in", comment: "Menu panel status line while a post is unread")
    case .idle: String(localized: "Iris", comment: "Menu bar panel title")
    }
  }
}
