import CoreGraphics

/// Where a conversation stands when it opens.
public enum ConversationOpening: Equatable, Sendable {
  case bottom
  /// The turn with this id, its first line at the top.
  case turn(String)

  /// How many turns a conversation shows at first, and how many "Earlier messages" adds.
  public static let pageSize = 40

  /// The first unread turn; else the newest answer, when it is the last turn and taller than the screen; else the bottom.
  /// `unread` counts the posts after the read mark, and a post's answer is the turn with a sender.
  public static func choose(
    turns: [ConversationTurn], unread: Int, newestAnswerHeight: CGFloat?, viewportHeight: CGFloat
  ) -> ConversationOpening {
    if let index = firstUnreadIndex(in: turns, unread: unread) { return .turn(turns[index].id) }
    guard let last = turns.last, last.isAnswer, let height = newestAnswerHeight, viewportHeight > 0,
      height > viewportHeight
    else { return .bottom }
    return .turn(last.id)
  }

  /// How many of the oldest turns stay behind "Earlier messages" on opening: all but the newest page, and fewer when the
  /// first unread turn is older than that.
  public static func hiddenCount(turns: [ConversationTurn], unread: Int) -> Int {
    let page = max(0, turns.count - pageSize)
    return min(page, firstUnreadIndex(in: turns, unread: unread) ?? page)
  }

  private static func firstUnreadIndex(in turns: [ConversationTurn], unread: Int) -> Int? {
    guard unread > 0 else { return nil }
    let posts = turns.indices.filter { turns[$0].sender != nil }
    return posts.suffix(unread).first
  }
}

extension ConversationTurn {
  fileprivate var isAnswer: Bool {
    switch content {
    case .assistant, .streaming: true
    case .user, .pending, .failed, .working: false
    }
  }

  var isQuestion: Bool {
    if case .user = content { return true }
    return false
  }
}
