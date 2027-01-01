import Foundation

/// The scripted speech model of `-IrisFakeData`, the pictures and the tests: nothing is downloaded. A download waits for
/// `finish(failure:)`.
actor FakeSpeechModelStatus: SpeechModelStatus {
  struct Failure: LocalizedError {
    let errorDescription: String?
  }

  private(set) var current: SpeechModelState
  private(set) var downloads = 0
  private var waiting: CheckedContinuation<Void, any Error>?
  private var report: (@Sendable (Double) -> Void)?

  init(_ state: SpeechModelState = .missing) { current = state }

  var isWaiting: Bool { waiting != nil }

  func set(_ state: SpeechModelState) { current = state }

  func state(for locale: Locale) -> SpeechModelState { current }

  func download(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
    downloads += 1
    report = progress
    try await withCheckedThrowingContinuation { waiting = $0 }
  }

  func advance(to fraction: Double) { report?(fraction) }

  /// Ends the running download: installed, or failed with `failure` as the reason.
  func finish(failure: String? = nil) {
    if let failure {
      waiting?.resume(throwing: Failure(errorDescription: failure))
    } else {
      current = .installed
      waiting?.resume()
    }
    waiting = nil
    report = nil
  }
}
