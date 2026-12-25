import Foundation

/// How often the memos of an open conversation changed since it held them: the number its screen reloads on.
///
/// A list counts the events of every memo since the app started. A conversation learns its memos from the load that opens it, so
/// a sum of those counts would jump when the load ends and start the same load again. Each memo is therefore counted from what
/// its count was when the load that brought it began: an event during the load still moves the number, an older one does not.
public struct ConversationRevisions: Equatable, Sendable {
  private var baselines: [String: Int]

  /// `anchor` is the memo the screen opened on.
  public init(anchor: String) {
    baselines = [anchor: 0]
  }

  /// Memos the conversation holds now, with the list's counts from before the request that brought them. A memo it holds already
  /// keeps its baseline.
  public mutating func join(_ ids: [String], at revisions: [String: Int]) {
    for id in ids where baselines[id] == nil { baselines[id] = revisions[id, default: 0] }
  }

  /// The events of the conversation's memos since each joined.
  public func changes(in revisions: [String: Int]) -> Int {
    baselines.reduce(0) { $0 + revisions[$1.key, default: 0] - $1.value }
  }
}
