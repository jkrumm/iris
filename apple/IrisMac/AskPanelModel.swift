import Foundation
import IrisCore
import IrisUI
import Observation

/// What the ask panel (`AskPanelController`) shows and does: a question typed over any app, sent to Hermes as a new chat or into the
/// last one, and its answer. It holds no text and no answer of its own: they are the root's quick-ask composer and quick answer, which
/// outlive the panel.
@MainActor
@Observable
final class AskPanelModel {
  enum State: Equatable {
    case empty
    /// The question is on its way, or Hermes works on it.
    case busy
    case answered
    /// The question was refused (the text stays), or the answer failed.
    case failed
    /// The server is out of reach: the outbox sends the question later.
    case queued
    /// No connection to send over: nothing saved, or the Keychain cannot be read.
    case notSetUp
  }

  /// The chat a question can continue.
  struct Chat: Equatable {
    let threadID: String
    let title: String
    /// What opens it in the main window.
    let memoID: String
  }

  let root: MacCompositionRoot
  /// The chat the next question goes to; nil starts a new one.
  private(set) var continues: Chat?
  /// The answer was just copied; the button says so for a moment.
  private(set) var isCopied = false
  /// Closes the panel (set by its controller).
  @ObservationIgnored var onClose: () -> Void = {}
  @ObservationIgnored private var copiedTimer: Task<Void, Never>?
  private let isSetUp: () -> Bool

  /// - Parameter isSetUp: replaces the root's own answer (the snapshot run shows the panel without a connection).
  init(root: MacCompositionRoot, isSetUp: (() -> Bool)? = nil) {
    self.root = root
    self.isSetUp = isSetUp ?? { root.isConfigured }
  }

  /// The composer of the current choice. Both keep one draft, because the text moves with the choice.
  var composer: ComposerModel {
    continues.map { root.quickAskComposer(continuing: $0.threadID) } ?? root.quickAskComposer
  }

  var answer: MacMemoDetailModel? { root.quickAnswer }

  var state: State {
    guard isSetUp() else { return .notSetUp }
    let composer = composer
    if composer.isSending { return .busy }
    if composer.failure != nil { return .failed }
    if isQueued { return .queued }
    guard let answer else { return .empty }
    switch answer.turnsSinceQuestion.last?.content {
    case .assistant: return .answered
    case .failed: return .failed
    case .user, .pending, .working, .streaming, nil: return .busy
    }
  }

  /// The note of a queued question outlives a refusal that follows it, and would contradict its red line.
  var isQueued: Bool { composer.failure == nil && root.queuedNote == ObjectIdentifier(composer) }

  /// The chat the panel offers to continue: the one chosen, else the newest one Hermes can go on with.
  var recentChat: Chat? {
    if let continues { return continues }
    let newest = root.history.listedMemos.first {
      $0.mode == .hermes && !$0.isDeleted && !$0.archived && $0.threadId != nil
    }
    guard let newest, let threadID = newest.threadId else { return nil }
    return Chat(threadID: threadID, title: newest.listHeadline, memoID: newest.rowID)
  }

  // MARK: Intents

  /// Puts another app's text under what the field holds, every line quoted ("> "): it is material, never the user's order. An
  /// empty unmarked line above it takes the question. Nothing is cut (over the limit, Send is off) and nothing is sent.
  /// Returns where that empty line is, in UTF-16 units as a text view counts; nil for a blank text, which changes nothing.
  @discardableResult
  func addMaterial(_ material: String) -> Int? {
    let lines = material.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    let isWritten = { (line: Substring) in !line.allSatisfy(\.isWhitespace) }
    guard let first = lines.firstIndex(where: isWritten), let last = lines.lastIndex(where: isWritten) else {
      return nil
    }
    // Before the text is in: an empty field starts a new chat, so another app's text never lands in a chat chosen long ago.
    willOpen()
    let composer = composer
    var head = composer.text
    while head.last?.isNewline == true { head.removeLast() }
    if !head.isEmpty { head += "\n" }
    composer.text = head + "\n" + MaterialQuote.quoted(Array(lines[first...last]))
    return head.utf16.count
  }

  /// The panel opens. An empty field starts a new chat, so a question never lands in a chat chosen long ago.
  func willOpen() {
    if composer.trimmedText.isEmpty, composer.tray.isEmpty { startNewChat() }
  }

  /// Tab: the question goes to the last chat, or to a new one again.
  func switchChat() {
    guard canMoveText, let chat = recentChat else { return }
    move(to: continues == nil ? chat : nil)
  }

  /// Back to a new chat. A text that is on its way stays with the composer that sends it.
  func startNewChat() {
    guard continues != nil else { return }
    if canMoveText { move(to: nil) } else { continues = nil }
  }

  private var canMoveText: Bool { !composer.isSending && composer.tray.preparing == 0 }

  /// The text and the pictures go along. The old field is emptied first: both share one draft, and the new one must be the last to
  /// write it.
  private func move(to chat: Chat?) {
    let old = composer
    let text = old.text
    let pictures = old.tray.take()
    old.text = ""
    continues = chat
    let new = composer
    // What already waits in that composer stays, in front of what comes along.
    if !text.isEmpty { new.text = [new.text, text].filter { !$0.isEmpty }.joined(separator: "\n") }
    new.tray.restore(pictures)
  }

  /// Return. The field empties once the server or the outbox has the question; a refusal leaves it.
  func send() async {
    let sender = composer
    guard isSetUp(), sender.canSend else { return }
    guard await root.sendTyped(sender, mode: .hermes) else { return }
    // The question waits in the outbox: the answer to an earlier one must not look like its own.
    if root.queuedNote == ObjectIdentifier(sender) { root.dismissQuickAnswer() }
  }

  /// The microphone: the panel makes room for the recording panel, and the take goes where the text would have gone.
  func talk() {
    guard !root.recording.isVisible else { return }
    close()
    root.recording.toggle(mode: .hermes, threadID: continues?.threadID)
  }

  func close() { onClose() }

  /// The newest answer that is complete.
  var copyText: String? {
    guard state == .answered, case .assistant(let markdown, _, _, _)? = answer?.turnsSinceQuestion.last?.content else {
      return nil
    }
    return PlainMarkdown.text(from: markdown)
  }

  func copy() {
    guard let copyText else { return }
    answer?.copyTurn(copyText)
    isCopied = true
    copiedTimer?.cancel()
    copiedTimer = Task { [weak self] in
      guard (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
      self?.isCopied = false
    }
  }

  var canOpenInWindow: Bool { answer != nil || continues != nil }

  /// Command-O: the chat of the answer, else the one the question would continue, in the main window.
  func openInWindow() {
    guard canOpenInWindow else { return }
    close()
    if answer != nil {
      root.openQuickAnswerInWindow()
    } else if let continues {
      root.show(continues.memoID, source: "ask")
    }
  }

  func setUp() {
    close()
    root.showOnboarding(source: "ask")
  }
}
