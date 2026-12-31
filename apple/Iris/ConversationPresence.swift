import Observation

/// The conversation on screen right now, for the foreground notification decision (a banner for the conversation you are
/// reading is noise) and, later, for the voice reply. The thread screen sets it on appear and clears it on disappear.
@MainActor
@Observable
final class ConversationPresence {
  struct Current: Equatable, Sendable {
    let anchorID: String
    let threadID: String?
    let memoIDs: Set<String>
    /// The app opened it at its start and the owner has not touched it: a take started now is a new memo, not its reply.
    var isUntouched = false
  }

  /// `nil` while no conversation is shown.
  private(set) var current: Current?
  /// The memo the app opened by itself, until the owner touches its screen or leaves it.
  private(set) var restoredID: String?

  /// The app is about to open `memoID` as the last run left it.
  func restore(_ memoID: String) {
    restoredID = memoID
  }

  /// The owner touched the screen, left it, or asked for a conversation: it counts as opened by him.
  func touch() {
    restoredID = nil
    current?.isUntouched = false
  }

  /// Shown, or its thread/memos changed (a follow-up joined the conversation).
  func show(anchorID: String, threadID: String?, memoIDs: [String]) {
    current = Current(
      anchorID: anchorID, threadID: threadID, memoIDs: Set(memoIDs + [anchorID]), isUntouched: anchorID == restoredID)
  }

  func hide(anchorID: String) {
    guard current?.anchorID == anchorID else { return }
    current = nil
  }
}
