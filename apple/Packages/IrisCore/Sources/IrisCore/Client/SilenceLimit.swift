import Foundation
import Synchronization

/// Runs `read` and fails it with `APIError.transport(.timedOut)` once `limit` passes without a `touch()`. A connection that
/// went half open (a Mac that slept) says nothing and never errors by itself; the clock keeps running through sleep, so it
/// fails at once after a wake.
func withSilenceLimit<C: Clock>(
  _ limit: Duration, clock: C,
  read: @escaping @Sendable (_ touch: @escaping @Sendable () -> Void) async throws -> Void
) async throws where C.Duration == Duration {
  let seen = LastSeen(clock.now)
  try await withThrowingTaskGroup(of: Void.self) { group in
    group.addTask { try await read { seen.instant.withLock { $0 = clock.now } } }
    group.addTask {
      while true {
        let deadline = seen.instant.withLock { $0 }.advanced(by: limit)
        guard clock.now < deadline else { throw APIError.transport(.timedOut) }
        try await clock.sleep(until: deadline, tolerance: nil)
      }
    }
    try await group.next()
    group.cancelAll()
  }
}

private final class LastSeen<Instant: Sendable>: Sendable {
  let instant: Mutex<Instant>

  init(_ instant: Instant) {
    self.instant = Mutex(instant)
  }
}
