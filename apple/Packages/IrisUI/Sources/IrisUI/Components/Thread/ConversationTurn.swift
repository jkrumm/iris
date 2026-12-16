import Foundation
import IrisCore

/// One line of the working list; the index is its identity, so a repeated tool is a new row.
public struct ActivityLine: Equatable, Sendable, Identifiable {
  public let id: Int
  public let label: String

  public init(id: Int, label: String) {
    self.id = id
    self.label = label
  }
}

/// One block of a conversation as the screens draw it: what was said, the answer, an answer still on its way, a turn that failed.
/// The app derives these from the conversation's entries; ``ConversationTurnList`` renders them.
public struct ConversationTurn: Identifiable, Equatable, Sendable {
  public enum Content: Equatable, Sendable {
    /// What the user said; `gist` is the memo's short gist of a long transcript, `nil` until the server wrote one.
    case user(String, gist: String? = nil)
    /// The finished answer with its memo's Mermaid renders (by fence index) and artifacts (by kind and index).
    case assistant(String, mermaid: [Int: MermaidAsset], artifacts: [ArtifactAsset.Key: ArtifactAsset] = [:])
    case pending(StepProgress, caption: String)
    case failed(String)
    /// The answer is being worked on: one line per tool started, the last one is current.
    case working([ActivityLine])
    /// The answer as it streams; `activity` is the current tool's line, if any.
    case streaming(markdown: String, activity: String?)
  }

  public let id: String
  /// The memo the turn belongs to; `nil` for a reply held on this device, which is not a memo yet.
  public let memoID: String?
  public let date: Date?
  public let content: Content

  public init(id: String, memoID: String?, date: Date?, content: Content) {
    self.id = id
    self.memoID = memoID
    self.date = date
    self.content = content
  }

  /// The turns an answer to a question makes before the server holds them: what was answered, and Iris at work on it.
  public static func turns(of answer: PendingReplyAnswer) -> [ConversationTurn] {
    let caption =
      answer.isQueued
      ? String(
        localized: "Sends when the server is reachable", bundle: #bundle,
        comment: "Pending turn after an answer that could not be sent yet")
      : String(localized: "Asking Hermes…", bundle: #bundle, comment: "Pending answer after an answered question")
    return [
      ConversationTurn(id: "ask.\(answer.askID).user", memoID: nil, date: nil, content: .user(answer.text)),
      ConversationTurn(
        id: "ask.\(answer.askID).pending", memoID: nil, date: nil,
        content: .pending(StepProgress(completed: 0, total: 0), caption: caption)),
    ]
  }
}
