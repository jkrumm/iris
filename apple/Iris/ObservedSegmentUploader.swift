import Foundation
import IrisCapture
import IrisTelemetry
import Synchronization

/// The outbox's uploader with its calls on the device log: `outbox.segment.upload` per attempt, `outbox.create.sent`,
/// `outbox.image.upload`, `outbox.complete.sent` and `outbox.delete.sent`.
/// A segment that closed (`capture.segment.closed`) and has no upload line is the data-loss alarm, visible while the take is
/// still running. Decorates the real uploader, so the outbox and the API adapter stay as they are.
nonisolated final class ObservedSegmentUploader: SegmentUploader {
  private let base: any SegmentUploader
  private let log: DeviceLog
  private let attempts = Mutex<[String: Int]>([:])

  init(_ base: any SegmentUploader, log: DeviceLog = .shared) {
    self.base = base
    self.log = log
  }

  func create(_ item: OutboxItem) async throws {
    let started = ContinuousClock.now
    do {
      try await base.create(item)
      report("outbox.create.sent", item.memoID, started, [:])
    } catch {
      report("outbox.create.sent", item.memoID, started, [:], error)
      throw error
    }
  }

  func upload(_ segment: ClosedSegment) async throws {
    let attempt = attempts.withLock { counts -> Int in
      let key = "\(segment.memoID)-\(segment.index)"
      counts[key, default: 0] += 1
      return counts[key] ?? 1
    }
    let started = ContinuousClock.now
    do {
      try await base.upload(segment)
      report(
        "outbox.segment.upload", segment.memoID, started, ["index": .int(segment.index), "attempt": .int(attempt)])
    } catch {
      report(
        "outbox.segment.upload", segment.memoID, started, ["index": .int(segment.index), "attempt": .int(attempt)],
        error)
      throw error
    }
  }

  func uploadImage(_ image: OutboxImage) async throws -> String {
    let started = ContinuousClock.now
    do {
      let ref = try await base.uploadImage(image)
      report(
        "outbox.image.upload", image.memoID, started, ["index": .int(image.index), "bytes": .int(image.byteCount)])
      return ref
    } catch {
      report(
        "outbox.image.upload", image.memoID, started, ["index": .int(image.index), "bytes": .int(image.byteCount)],
        error)
      throw error
    }
  }

  func complete(memoID: MemoID, segmentCount: Int) async throws {
    try await complete(memoID: memoID, segmentCount: segmentCount, preset: nil, images: [])
  }

  func complete(memoID: MemoID, segmentCount: Int, preset: String?) async throws {
    try await complete(memoID: memoID, segmentCount: segmentCount, preset: preset, images: [])
  }

  func complete(memoID: MemoID, segmentCount: Int, preset: String?, images: [String]) async throws {
    let started = ContinuousClock.now
    do {
      try await base.complete(memoID: memoID, segmentCount: segmentCount, preset: preset, images: images)
      report("outbox.complete.sent", memoID, started, ["segment_count": .int(segmentCount)])
    } catch {
      report("outbox.complete.sent", memoID, started, ["segment_count": .int(segmentCount)], error)
      throw error
    }
  }

  func delete(memoID: MemoID) async throws {
    let started = ContinuousClock.now
    do {
      try await base.delete(memoID: memoID)
      report("outbox.delete.sent", memoID, started, [:])
    } catch {
      report("outbox.delete.sent", memoID, started, [:], error)
      throw error
    }
  }

  private func report(
    _ name: String, _ memoID: MemoID, _ started: ContinuousClock.Instant, _ attributes: [String: AttributeValue],
    _ error: (any Error)? = nil
  ) {
    var all = attributes
    let elapsed = ContinuousClock.now - started
    all["ms"] = .int(
      Int(elapsed.components.seconds) * 1000 + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
    guard let error else {
      all["status"] = "ok"
      log.event(name, memoID: memoID, all)
      return
    }
    let (status, message) = Self.describe(error)
    all["status"] = .string(status)
    all["error"] = .string(message)
    // What answered: the HTTP status and the server's error code (never its message).
    if let http = Self.answer(of: error) {
      if let httpStatus = http.status { all["http_status"] = .int(httpStatus) }
      if let code = http.code { all["error.code"] = .string(code) }
    }
    log.event(name, memoID: memoID, severity: .warn, all)
  }

  /// The HTTP status and the server's error code the failure carries, when it came from an answer.
  static func answer(of error: any Error) -> (status: Int?, code: String?)? {
    switch error {
    case let permanent as PermanentTransferError: (permanent.httpStatus, permanent.code)
    case let transient as TransientTransferError: (transient.httpStatus, transient.code)
    default: nil
    }
  }

  /// `permanent` (stalls), `transient` (retried without counting) or `error` (retried, counts), and the error's type: never its
  /// message, which can be a server's own words.
  static func describe(_ error: any Error) -> (status: String, message: String) {
    let type = String(describing: Swift.type(of: error))
    switch error {
    case is PermanentTransferError: return ("permanent", type)
    case is TransientTransferError: return ("transient", type)
    case is RefusedTokenError: return ("error", type)
    default: return ("error", type)
    }
  }
}
