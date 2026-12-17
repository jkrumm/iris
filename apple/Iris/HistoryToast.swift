import Foundation

/// The banner at the bottom of History: the undo of a delete, the reason an action was rolled back, or a note.
struct HistoryToast: Identifiable, Hashable {
  enum Kind: Hashable {
    case undoDelete(memoID: String)
    case error
    /// Plain information, no action: a memo was queued instead of sent.
    case info
    /// A transcript finished while the list shows Chats: the action switches to Transcripts.
    case newTranscript
  }

  let id = UUID()
  let kind: Kind
  let message: String
}

extension HistoryToast.Kind {
  var isUndo: Bool {
    if case .undoDelete = self { true } else { false }
  }

  var isNewTranscript: Bool {
    if case .newTranscript = self { true } else { false }
  }

  /// The toast's button, if it has one.
  var actionTitle: String? {
    switch self {
    case .undoDelete: String(localized: "Undo", comment: "Undoes a delete")
    case .newTranscript: String(localized: "Show", comment: "Toast action: opens the Transcripts list")
    case .error, .info: nil
    }
  }
}
