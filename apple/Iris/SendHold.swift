import Foundation
import IrisCapture
import IrisCore

/// Time the system grants an app that leaves the screen: begun once, ended once. `BackgroundAssertion` in production.
@MainActor
protocol BackgroundTime: AnyObject {
  func begin(name: String, onExpiry: @escaping @MainActor @Sendable () -> Void)
  func end()
}

#if canImport(UIKit)
  extension BackgroundAssertion: BackgroundTime {}
#endif

/// Where a take's stop gets its background time, and how it waits out the limit.
struct SendHolds {
  /// A new one for each hold: a second `begin` on one would leak the first.
  var time: @MainActor () -> any BackgroundTime
  /// Returns after the duration; throws when cancelled.
  var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

  #if canImport(UIKit)
    static var system: SendHolds { SendHolds(time: { BackgroundAssertion() }) }
  #endif

  /// Begins at once, so a caller has the time before its first `await`.
  @MainActor
  func hold() -> SendHold { SendHold(time: time(), sleep: sleep) }
}

/// Stop, then the pocket: the app is kept running until the take's last seconds have left the outbox, for at most
/// `limit` or until the system takes the time back.
@MainActor
final class SendHold {
  /// Under the about 30 s iOS grants.
  static let limit = Duration.seconds(25)

  private let time: any BackgroundTime
  private var ended = false
  private var deadline: Task<Void, Never>?
  private var watching: Task<Void, Never>?

  init(time: any BackgroundTime, sleep: @escaping @Sendable (Duration) async throws -> Void) {
    self.time = time
    time.begin(name: "iris.take.send") { [weak self] in self?.end() }
    deadline = Task {
      do { try await sleep(Self.limit) } catch { return }
      end()
    }
  }

  func end() {
    guard !ended else { return }
    ended = true
    deadline?.cancel()
    watching?.cancel()
    time.end()
  }

  /// Ends once the outbox has nothing left to try for `memoID`: the memo (or a discarded one's `DELETE`) left the queue, or
  /// stalled. Returns at once; the limit and the system's expiry still apply.
  func end(whenSent memoID: MemoID, by stack: CaptureStack) {
    guard !ended else { return }
    watching = Task {
      guard let outbox = try? await stack.outbox() else { return end() }
      // Subscribed before the first look, so a change between the two is not missed.
      let changes = await outbox.changes()
      if await Self.isOver(memoID, in: outbox) { return end() }
      for await _ in changes {
        // swiftlint:disable:next for_where - `where` cannot await
        if await Self.isOver(memoID, in: outbox) { return end() }
      }
    }
  }

  private static func isOver(_ memoID: MemoID, in outbox: Outbox) async -> Bool {
    await outbox.queue().filter { $0.id == memoID }.allSatisfy {
      // No retry date: stalled, it moves only when the user says so.
      if case .failed(nil, _) = $0.status { true } else { false }
    }
  }
}
