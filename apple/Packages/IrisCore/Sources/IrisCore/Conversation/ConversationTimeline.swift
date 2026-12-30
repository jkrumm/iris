import Foundation

extension Memo {
  /// A Hermes memo is a conversation as soon as it exists, before `act` too; a transcript-only memo and a deleted one are
  /// documents. Both platforms open the chat layout on this one rule.
  public var isConversation: Bool { !isDeleted && mode == .hermes }

  /// A recording that continues a transcript: a `transcribe` memo whose thread is another memo's (the first part's) id. It is a
  /// part of that transcript, never a History row of its own. The first part's own `threadId` is its id, or `nil` while nothing
  /// continued it yet.
  public var isTranscriptPart: Bool {
    !isDeleted && mode == .transcribe && threadId.map { $0 != id } ?? false
  }

  /// The id a recording continues this transcript with: the first part's id. For a continuation part its thread's id, for a
  /// first part its own. `nil` for a Hermes memo, a deleted memo and a transcript that has none to read yet (no transcript text:
  /// the server answers 409 `bad_state` until the first part has one).
  public var transcriptThreadID: String? {
    guard !isDeleted, mode == .transcribe else { return nil }
    return threadId ?? id
  }
}

/// The whole text of a transcript: its parts' transcripts in order, one paragraph each. The server keeps the parts as separate
/// memos and leaves the joining to the client; Copy puts this on the pasteboard and the screens show it.
public enum TranscriptText {
  /// The blank line between two parts.
  public static let separator = "\n\n"

  /// The trimmed transcripts of `memos` (oldest first) joined; parts with no text are skipped, `nil` when nothing is left.
  public static func whole(of memos: [Memo]) -> String? {
    let texts = memos.filter { !$0.isDeleted }.compactMap { memo -> String? in
      let text = memo.transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
      return text?.isEmpty == false ? text : nil
    }
    return texts.isEmpty ? nil : texts.joined(separator: separator)
  }

  /// The parts of the transcript `memo` belongs to, oldest first: the loaded thread's, else the memo alone. `memo` is always the
  /// freshest copy of itself.
  public static func parts(of memo: Memo, in thread: ThreadDetail?) -> [Memo] {
    guard let thread, thread.thread.kind == "transcript" else { return [memo] }
    var parts = thread.memos.filter { !$0.isDeleted && $0.id != memo.id }
    parts.append(memo)
    return parts.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
  }

  /// The thread a Continue recording take belongs to (the first part's id); `nil` while `memo` is no transcript or has none to
  /// continue yet, since the server refuses a continuation until the first part has a transcript.
  public static func continuationTarget(of memo: Memo, in thread: ThreadDetail?) -> String? {
    guard let target = memo.transcriptThreadID else { return nil }
    let head = parts(of: memo, in: thread).first { $0.id == target } ?? memo
    return whole(of: [head]) == nil ? nil : target
  }
}

/// One block of a conversation, in the order it is read: what was said, the answer, an answer still on its way, a turn that failed.
/// The ids are stable between a single memo's entries and the loaded thread's, so the thread replaces them in place.
public struct ConversationEntry: Identifiable, Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case user(String)
    /// The answer, markdown.
    case reply(String)
    case pending
    /// The memo's error, when it has one.
    case failed(String?)
  }

  /// `<memoId>.user`, `.reply`, `.pending` or `.failed`; a call's later messages count on (`<memoId>.user.2`).
  public let id: String
  /// The memo this entry belongs to.
  public let memo: Memo
  public let date: Date?
  public let kind: Kind

  public init(id: String, memo: Memo, date: Date?, kind: Kind) {
    self.id = id
    self.memo = memo
    self.date = date
    self.kind = kind
  }
}

/// Derives the entries of a conversation. The iPhone's chat and the Mac's detail pane read the same rules.
public enum ConversationTimeline {
  /// The entries of a loaded thread: every message in the server's order (a memo is one message a side, a call one per spoken
  /// run, with the memos made during it in between). A memo without a reply has its failure or its pending answer after its last
  /// message, or in its own place among the memos while it has none.
  public static func entries(of thread: ThreadDetail) -> [ConversationEntry] {
    let places = Dictionary(thread.memos.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    let answered = Set(thread.messages.filter { $0.role != .user }.map(\.memoId))
    var left: [String: Int] = [:]
    for message in thread.messages { left[message.memoId, default: 0] += 1 }
    let silent = Set(places.keys).subtracting(left.keys)

    var entries: [ConversationEntry] = []
    var counts: [String: Int] = [:]
    var next = 0
    func appendSilent(before end: Int) {
      while next < end {
        let memo = thread.memos[next]
        if silent.contains(memo.id), let outcome = outcome(of: memo) { entries.append(outcome) }
        next += 1
      }
    }
    for message in thread.messages {
      guard let place = places[message.memoId] else { continue }
      appendSilent(before: place)
      let memo = thread.memos[place]
      let isUser = message.role == .user
      let id = "\(memo.id).\(isUser ? "user" : "reply")"
      counts[id, default: 0] += 1
      let count = counts[id, default: 1]
      entries.append(
        ConversationEntry(
          id: count == 1 ? id : "\(id).\(count)", memo: memo, date: message.createdAt,
          kind: isUser ? .user(message.content) : .reply(message.content)))
      left[memo.id, default: 1] -= 1
      if left[memo.id] == 0, !answered.contains(memo.id), let outcome = outcome(of: memo) { entries.append(outcome) }
    }
    appendSilent(before: thread.memos.count)
    return entries
  }

  /// The entries one memo makes on its own (what a list holds): its transcript, then its reply, failure or pending answer.
  /// Used before the thread has loaded and when it cannot be read; the ids match ``entries(of:)-(ThreadDetail)``.
  public static func entries(of memo: Memo) -> [ConversationEntry] {
    var entries: [ConversationEntry] = []
    if let transcript = memo.transcript, !transcript.isEmpty {
      entries.append(
        ConversationEntry(id: "\(memo.id).user", memo: memo, date: memo.createdAt, kind: .user(transcript)))
    }
    if let reply = memo.replyText, !reply.isEmpty {
      entries.append(
        ConversationEntry(id: "\(memo.id).reply", memo: memo, date: memo.updatedAt, kind: .reply(reply)))
    } else if let outcome = outcome(of: memo) {
      entries.append(outcome)
    }
    return entries
  }

  /// A memo without a reply is failed, stopped or still running; a finished one (a transcript only) has nothing to add.
  private static func outcome(of memo: Memo) -> ConversationEntry? {
    if memo.state == .failed {
      return ConversationEntry(id: "\(memo.id).failed", memo: memo, date: memo.updatedAt, kind: .failed(memo.error))
    }
    // A turn stopped before any text has no reply message, and still says that it was stopped.
    if memo.stopped, memo.state.isResultReady {
      return ConversationEntry(id: "\(memo.id).reply", memo: memo, date: memo.updatedAt, kind: .reply(""))
    }
    guard !memo.state.isResultReady else { return nil }
    return ConversationEntry(id: "\(memo.id).pending", memo: memo, date: nil, kind: .pending)
  }
}

extension ThreadDetail {
  /// The thread with a memo this device just created in it: the memo and, when it has one, its transcript as the user message,
  /// so it shows at once before the next fetch brings the server's version. `nil` when the memo is already in the thread.
  public func appending(sent memo: Memo) -> ThreadDetail? {
    guard !memos.contains(where: { $0.id == memo.id }) else { return nil }
    var next = self
    next.memos.append(memo)
    if let transcript = memo.transcript {
      next.messages.append(
        ThreadMessage(memoId: memo.id, role: .user, content: transcript, createdAt: memo.createdAt))
    }
    return next
  }
}
