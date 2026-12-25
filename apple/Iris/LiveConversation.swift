import Foundation
import IrisCore
import IrisUI

/// How a conversation's entries become turns while a reply is still running, for the iPhone's `ThreadModel` and the Mac's
/// `MacMemoDetailModel`: a pending entry with live events is the steps list, then the streaming answer with the steps above it.
enum LiveConversation {
  /// The turns of `entries`. A memo that ended (result-ready or failed) loses its live turn; a pending entry with one becomes
  /// the streaming reply once there is a complete base, else the steps list. The streaming turn takes the id of the final reply
  /// (`<memo>.reply`), so the stored answer replaces it in place.
  static func turns(of entries: [ConversationEntry], live: inout LiveTurns) -> [ConversationTurn] {
    for entry in entries where entry.memo.state.isResultReady || entry.memo.state == .failed {
      live.drop(memoID: entry.memo.id)
    }
    return entries.map { liveTurn(for: $0, live: live) ?? ConversationTurn($0) }
  }

  private static func liveTurn(for entry: ConversationEntry, live: LiveTurns) -> ConversationTurn? {
    guard case .pending = entry.kind, let turn = live.turn(for: entry.memo.id) else { return nil }
    let isStreaming = !turn.shownText.isEmpty
    // The streamed text carries the lines the agent said between tools, so beside it the list leaves them out.
    let steps = turn.steps.filter { !isStreaming || !$0.isCommentary }
      .map { ActivityStep($0, label: ToolActivityText.label(for:)) }
    let activity = ActivityLive(steps: steps, startedAt: turn.startedAt)
    if isStreaming {
      return ConversationTurn(
        id: "\(entry.memo.id).reply", memoID: entry.memo.id, date: nil,
        content: .streaming(markdown: turn.shownText, live: steps.isEmpty ? nil : activity))
    }
    guard !steps.isEmpty else { return nil }
    return ConversationTurn(id: entry.id, memoID: entry.memo.id, date: nil, content: .working(activity))
  }
}

extension LiveTurns {
  /// Seeds the live turn of a memo from its detail; a memo that is not running has none.
  mutating func seed(_ detail: MemoDetail) {
    guard !detail.memo.state.isResultReady, detail.memo.state != .failed else { return }
    seed(
      memoID: detail.memo.id, partial: detail.partialReply, steps: detail.memo.activity,
      startedAt: detail.actStartedAt)
  }
}

extension MemoDetail {
  /// The start of the turn: when `act` began, for a live turn that is seeded after a (re)connect.
  var actStartedAt: Date? { steps.first { $0.step == .act }?.startedAt }
}
