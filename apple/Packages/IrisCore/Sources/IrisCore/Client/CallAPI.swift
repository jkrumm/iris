import Foundation

/// The call routes (`/v1/calls`), a port of their own so the app's call model needs nothing else of the client.
public protocol CallAPI: Sendable {
  /// `GET /v1/capabilities`: whether a call can be offered. A server older than the route answers 404.
  func capabilities() async throws -> Capabilities
  /// `POST /v1/calls`: starts the one live call of the server. 409 `conflict` when one runs already, 503 when calls are not
  /// configured or the voice provider could not open the session, 404 for a conversation that is gone.
  func startCall(_ request: StartCallRequest) async throws -> StartCallResponse
  /// `POST /v1/calls/:id/end`: the call, ended; a repeat answers the stored record.
  func endCall(id: String) async throws -> VoiceCall
  /// `GET /v1/calls/:id`: the call and its own speech.
  func call(id: String) async throws -> CallDetail
  /// The client of the server calls go to now, for a caller that has to stay with that server.
  func pinned() -> any CallAPI
}

extension CallAPI {
  public func pinned() -> any CallAPI { self }
}
