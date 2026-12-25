import Foundation
import IrisCore
import Synchronization

/// Counts connection changes. A request that started under one count and finishes under another belongs to a server the Mac
/// is no longer connected to.
nonisolated final class ConnectionEpoch: Sendable {
  private let count = Mutex(0)

  var current: Int { count.withLock { $0 } }

  func advance() { count.withLock { $0 += 1 } }
}

/// The outbox's client: forwards to `base`, but a create that the old server answers after the connection moved to another
/// server fails as a transport error (a retry, which the new connection then sends) instead of returning a memo. The memo
/// would otherwise be recorded as created and inserted into the new server's History, where it does not exist.
/// Everything else is forwarded as it is.
nonisolated struct ConnectionBoundClient: ForwardingAPIClient {
  let base: any APIClient
  let epoch: ConnectionEpoch

  func forwardingTarget() -> any APIClient { base }

  func createMemo(_ request: CreateMemoRequest) async throws -> Memo {
    let started = epoch.current
    return try stillCurrent(since: started, memo: try await base.createMemo(request))
  }

  func createTextMemo(_ request: CreateTextMemoRequest) async throws -> Memo {
    let started = epoch.current
    return try stillCurrent(since: started, memo: try await base.createTextMemo(request))
  }

  private func stillCurrent(since started: Int, memo: Memo) throws -> Memo {
    guard epoch.current == started else { throw APIError.transport(.cancelled) }
    return memo
  }
}
