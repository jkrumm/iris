import Foundation
import IrisCore

/// One block of a conversation as the screens draw it: what was said, the answer, an answer still on its way, a turn that failed.
/// The app derives these from the conversation's entries; ``ConversationTurnList`` renders them.
public struct ConversationTurn: Identifiable, Equatable, Sendable {
  public enum Content: Equatable, Sendable {
    /// What the user said; `gist` is the memo's short gist of a long transcript, `nil` until the server wrote one.
    case user(String, gist: String? = nil)
    /// The finished answer with its memo's Mermaid renders (by fence index) and artifacts (by kind and index), and the quiet line
    /// about the steps it took.
    case assistant(
      String, mermaid: [Int: MermaidAsset], artifacts: [ArtifactAsset.Key: ArtifactAsset] = [:],
      recap: ActivityRecap? = nil)
    case pending(StepProgress, caption: String)
    case failed(String)
    /// The answer is being worked on: its steps and the time it has been at it.
    case working(ActivityLive)
    /// The answer as it streams, with the steps of the turn that still works above it, if any.
    case streaming(markdown: String, live: ActivityLive?)
  }

  public let id: String
  /// The memo the turn belongs to; `nil` for a reply held on this device, which is not a memo yet.
  public let memoID: String?
  public let date: Date?
  public let content: Content
  /// The pictures a user turn was sent with, shown above its text; `nil` for any other turn and for a memo without pictures.
  public let pictures: MemoPictures?
  /// The sender of an agent's post (`POST /v1/posts`): its answer bubble is named; `nil` for Hermes' own turns.
  public let sender: String?
  /// The chat a post came from: its answer bubble carries a line that opens it.
  public let chat: MemoChat?
  /// The owner stopped this answer: the bubble says so above what had been written.
  public let isStopped: Bool
  /// A user turn the server does not have yet: how it stands; `nil` once it is there.
  public var delivery: Delivery?

  /// Where a message stands that has not reached the server: the outbox sends it, or gave up until the user retries.
  public enum Delivery: Equatable, Sendable {
    case waiting
    /// The server refused it, with this reason.
    case notSent(String)
  }

  public init(
    id: String, memoID: String?, date: Date?, content: Content, pictures: MemoPictures? = nil, sender: String? = nil,
    chat: MemoChat? = nil, isStopped: Bool = false, delivery: Delivery? = nil
  ) {
    self.delivery = delivery
    self.isStopped = isStopped
    self.chat = chat
    self.sender = sender
    self.id = id
    self.memoID = memoID
    self.date = date
    self.content = content
    self.pictures = pictures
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
