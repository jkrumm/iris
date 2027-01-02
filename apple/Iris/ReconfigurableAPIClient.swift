import Foundation
import IrisCapture
import IrisCore
import Synchronization

/// The `APIClient` every model holds in production: it forwards to the `URLSessionAPIClient` for the saved
/// connection, and swaps it when the connection changes, so no model has to be rebuilt. With no connection it throws
/// `APIError.unauthorized` (no token), which the app avoids by not loading until the connection exists.
///
/// A call made for the outbox carries the server its item belongs to (`OutboxTransfer.serverKey`); the client compares it with
/// the connection it holds at the moment it picks its target, in the same step the swap takes, and throws
/// `WrongServerError` instead of sending to another server.
nonisolated final class ReconfigurableAPIClient: ForwardingAPIClient {
  private struct Target {
    let key: String
    let client: any APIClient
  }

  private let target = Mutex<Target?>(nil)
  private let makeClient: @Sendable (ConnectionCredentials) -> any APIClient

  init(
    credentials: ConnectionCredentials?,
    makeClient: @escaping @Sendable (ConnectionCredentials) -> any APIClient = {
      URLSessionAPIClient(baseURL: $0.serverURL, bearerToken: $0.token)
    }
  ) {
    self.makeClient = makeClient
    reconfigure(credentials)
  }

  func reconfigure(_ credentials: ConnectionCredentials?) {
    let next = credentials.map { Target(key: $0.serverKey, client: makeClient($0)) }
    target.withLock { $0 = next }
  }

  /// The key of the server calls go to now (``ConnectionCredentials/serverKey``); `nil` without a connection.
  var serverKey: String? { target.withLock { $0?.key } }

  func forwardingTarget() throws -> any APIClient {
    let held = target.withLock { $0 }
    if let expected = OutboxTransfer.serverKey, held?.key != expected { throw WrongServerError() }
    guard let held else { throw APIError.unauthorized }
    return held.client
  }
}

/// The call routes follow the saved connection as every other call does; a client that has none is no connection.
nonisolated extension ReconfigurableAPIClient: CallAPI {
  private func callClient() throws -> any CallAPI {
    guard let client = try forwardingTarget() as? any CallAPI else { throw APIError.unauthorized }
    return client
  }

  /// Without a connection it is this client, which refuses.
  func pinned() -> any CallAPI {
    target.withLock { $0?.client as? any CallAPI } ?? self
  }

  func capabilities() async throws -> Capabilities { try await callClient().capabilities() }

  func startCall(_ request: StartCallRequest) async throws -> StartCallResponse {
    try await callClient().startCall(request)
  }

  func endCall(id: String) async throws -> VoiceCall { try await callClient().endCall(id: id) }
  func call(id: String) async throws -> CallDetail { try await callClient().call(id: id) }
}
