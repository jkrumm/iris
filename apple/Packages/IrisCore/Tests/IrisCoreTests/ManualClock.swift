import Foundation
import Synchronization

/// A clock the test moves. Sleepers wake when `advance(by:)` passes their deadline.
final class ManualClock: Clock, Sendable {
  struct Instant: InstantProtocol {
    var offset = Duration.zero

    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private struct State {
    var now = Instant()
    var sleepers: [UUID: (deadline: Instant, wake: CheckedContinuation<Void, any Error>)] = [:]
    var cancelled: Set<UUID> = []
  }

  private let state = Mutex(State())

  var now: Instant { state.withLock { $0.now } }
  var minimumResolution: Duration { .zero }
  /// The deadlines being waited for, from now.
  var waits: [Duration] { state.withLock { s in s.sleepers.values.map { s.now.duration(to: $0.deadline) }.sorted() } }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
        let ready: Result<Void, any Error>? = state.withLock { s in
          if s.cancelled.remove(id) != nil { return .failure(CancellationError()) }
          if deadline <= s.now { return .success(()) }
          s.sleepers[id] = (deadline, wake)
          return nil
        }
        if let ready { wake.resume(with: ready) }
      }
    } onCancel: {
      let sleeper = state.withLock { s in
        if let found = s.sleepers.removeValue(forKey: id) { return Optional(found.wake) }
        s.cancelled.insert(id)
        return nil
      }
      sleeper?.resume(throwing: CancellationError())
    }
  }

  func advance(by duration: Duration) {
    let due = state.withLock { s in
      s.now = s.now.advanced(by: duration)
      let ids = s.sleepers.filter { $0.value.deadline <= s.now }.map(\.key)
      return ids.compactMap { s.sleepers.removeValue(forKey: $0)?.wake }
    }
    for wake in due { wake.resume() }
  }
}
