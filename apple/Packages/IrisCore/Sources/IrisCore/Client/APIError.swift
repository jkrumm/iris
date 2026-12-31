import Foundation

/// Every failure `APIClient` methods throw. Cancellation is the one exception: it surfaces as
/// `CancellationError` so callers can treat it like any other cancelled task.
public enum APIError: Error, Hashable, Sendable {
  /// 401: the bearer token is missing or wrong. The body is plain text (`Unauthorized`), not JSON.
  case unauthorized
  /// A JSON error body (`error.json`) with its HTTP status.
  case server(status: Int, body: ErrorBody)
  /// 422 from `complete`: these segment indices are missing.
  case missingSegments(message: String, missing: [Int])
  /// 422 from a typed memo or `complete`: the server has no upload for these picture references (they expired, or were
  /// never uploaded). The pictures are uploaded again.
  case unknownImages(message: String, unknown: [String])
  /// 413 from the segment upload.
  case tooLarge(message: String, maxBytes: Int)
  /// A non-2xx response whose body is not a contract error body (a proxy page, for instance).
  case unexpectedStatus(Int)
  /// 409 from an ask's answer or withdraw: the ask is no longer open. `ask` is the ask as it stands (the answer that won).
  case askClosed(message: String, ask: Ask)
  /// The response did not decode as its contract type.
  case decoding(String)
  /// A 2xx to a create or `complete` whose body names the memo but does not decode (a state this build does not know): the
  /// server has it.
  case unreadableMemo(String)
  /// The request never produced an HTTP response.
  case transport(URLError.Code)
  /// A test double has nothing scripted for this call.
  case notScripted(String)
}

extension APIError {
  /// Maps a non-2xx response to the most specific case.
  static func from(status: Int, body: Data) -> APIError {
    if status == 401 { return .unauthorized }
    let decoder = IrisJSON.makeDecoder()
    guard let error = try? decoder.decode(ErrorBody.self, from: body) else { return .unexpectedStatus(status) }
    switch error.error {
    case .missingSegments:
      if let detail = try? decoder.decode(MissingSegmentsBody.self, from: body) {
        return .missingSegments(message: detail.message, missing: detail.missing ?? [])
      }
    case .unknownImage:
      if let detail = try? decoder.decode(MissingSegmentsBody.self, from: body) {
        return .unknownImages(message: detail.message, unknown: detail.unknown ?? [])
      }
    case .tooLarge:
      if let detail = try? decoder.decode(TooLargeBody.self, from: body) {
        return .tooLarge(message: detail.message, maxBytes: detail.maxBytes)
      }
    case .conflict, .badState:
      // An answer to an ask that is no longer open: 409 `conflict` (answered differently) or `bad_state` (lapsed, withdrawn), with the ask.
      if status == 409, let closed = try? decoder.decode(AskClosedBody.self, from: body) {
        return .askClosed(message: closed.message, ask: closed.ask)
      }
    default:
      break
    }
    return .server(status: status, body: error)
  }
}
