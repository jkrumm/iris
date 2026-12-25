import Foundation
import IrisCore

/// The Mac's answer path. The server takes an answer only from a registered app device, and a Mac that has not registered yet
/// has none until a look of its connection has registered it, and that can fail. An answer the server refuses with 403
/// registers this Mac (platform macos, no token) and is sent once more; a second refusal is thrown as it is, and a registration that cannot reach the server keeps the answer. Only the Mac's own clients wrap this (the iPhone's answers never register as macos). Everything else is forwarded.
nonisolated struct MacRegisteringClient: ForwardingAPIClient {
  let base: any APIClient
  nonisolated static let deviceName = "Mac"

  func forwardingTarget() -> any APIClient { base }

  func answerAsk(id: String, request: AnswerAskRequest) async throws -> Ask {
    do {
      return try await base.answerAsk(id: id, request: request)
    } catch let error where Self.isForbidden(error) {
      _ = try await base.registerDevice(RegisterDeviceRequest(name: Self.deviceName, platform: .macos))
      return try await base.answerAsk(id: id, request: request)
    }
  }

  private static func isForbidden(_ error: any Error) -> Bool {
    switch error {
    case APIError.unexpectedStatus(let status): status == 403
    case APIError.server(let status, _): status == 403
    default: false
    }
  }
}
