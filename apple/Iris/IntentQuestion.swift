import Foundation
import IrisCapture
import IrisCore

/// A question asked from Siri or a shortcut: sent once through a composer of its own, so no draft on the screen changes, then waited
/// for with the server's long poll. Not by event: the event stream runs only while the app's root view does, and Siri may start the
/// app without it.
struct IntentQuestion {
  /// The whole time a shortcut waits, the send included.
  static let patience: Duration = .seconds(20)
  /// How much of a reply without a spoken form is given back.
  static let answerLength = 600

  let api: any APIClient
  let outbox: OutboxService
  var patience = Self.patience
  /// Between two polls: the server ends one early when it restarts, and a dropped connection fails at once.
  var pause: Duration = .milliseconds(500)

  /// Cancelling ends the waiting; the memo is in the outbox by then and goes its way.
  func ask(_ text: String, id: MemoID = MemoID()) async throws -> IntentAnswer {
    let deadline = ContinuousClock.now + patience
    let composer = ComposerModel(request: ComposerRequest(), outbox: outbox, makeID: { id })
    composer.text = text
    guard composer.characterCount > 0 else { throw AskIntentError.empty }
    guard !composer.isOverLimit else { throw AskIntentError.tooLong }
    try Task.checkCancellation()
    let outcome = await composer.send()
    try Task.checkCancellation()
    switch outcome {
    case .sent(let memo):
      guard let finished = try await Self.finished(memo.id, api: api, until: deadline, pause: pause) else {
        return .working
      }
      return .answer(try Self.shortAnswer(of: finished))
    case .queued: return .saved
    case .delivered: return .working
    case .refused, .stalled, nil: throw AskIntentError.notSent
    }
  }

  private static func shortAnswer(of memo: Memo) throws -> String {
    guard !memo.isDeleted, memo.state != .failed else { throw AskIntentError.noAnswer }
    if let spoken = memo.summary?.spoken.trimmingCharacters(in: .whitespacesAndNewlines), !spoken.isEmpty {
      return spoken
    }
    guard let reply = memo.plainReply else { throw AskIntentError.noAnswer }
    return String(reply.prefix(answerLength))
  }

  /// The memo once the server is done with it, `nil` when the time is up first.
  private nonisolated static func finished(
    _ id: String, api: any APIClient, until deadline: ContinuousClock.Instant, pause: Duration
  ) async throws -> Memo? {
    try await withThrowingTaskGroup(of: Memo?.self) { group in
      group.addTask { try await poll(id, api: api, until: deadline, pause: pause) }
      // The client's own timeout outlasts the server's wait, so a hung connection is cut off here.
      group.addTask {
        try await Task.sleep(until: deadline, clock: .continuous)
        return nil
      }
      let first = try await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }

  private nonisolated static func poll(
    _ id: String, api: any APIClient, until deadline: ContinuousClock.Instant, pause: Duration
  ) async throws -> Memo? {
    while true {
      let left = deadline - ContinuousClock.now
      guard left > .zero else { return nil }
      do {
        let result = try await api.result(id: id, query: MemoResultQuery(wait: left / .seconds(1)))
        if case .ready(let memo) = result { return memo }
      } catch let error as APIError {
        // Deleted meanwhile: no answer will come. Anything else may pass, and the memo is on the server either way.
        if error.isNotFound { throw AskIntentError.noAnswer }
      }
      try await Task.sleep(for: pause)
    }
  }
}

nonisolated extension APIError {
  var isNotFound: Bool {
    if case .server(status: 404, _) = self { return true }
    return false
  }
}
