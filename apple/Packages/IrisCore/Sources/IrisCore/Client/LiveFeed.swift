import Foundation
import Observation

/// Keeps one event stream up and says whether it is: a drop is retried after `retryDelay`, a silent stream (the client's
/// watchdog, `APIError.transport(.timedOut)`) and a call of ``reconnect()`` at once. ``pollWhileDown(every:isVisible:poll:)`` is
/// the net under it.
@MainActor
@Observable
public final class LiveFeed {
  /// The current stream has delivered an event (the server's first one is `ready`).
  public private(set) var isLive = false
  /// Since when no stream has delivered, after one ended, failed or was replaced. Nil while live and before the first
  /// outcome, so a launch that is still connecting does not read as down.
  public private(set) var downSince: Date?
  /// When a stream last delivered an event. Not when its drop was noticed, which a Mac that slept learns hours later.
  public private(set) var heardAt: Date?

  private enum Phase {
    case idle, connecting, live, waiting
  }

  @ObservationIgnored private var phase = Phase.idle
  @ObservationIgnored private var restarting = false
  @ObservationIgnored private var cancelAttempt: (() -> Void)?
  /// The newest `run`: an older one that is still unwinding leaves the state alone.
  @ObservationIgnored private var runs = 0
  private let retryDelay: Duration
  private let clock: any Clock<Duration>

  public init(retryDelay: Duration = .seconds(3), clock: any Clock<Duration> = ContinuousClock()) {
    self.retryDelay = retryDelay
    self.clock = clock
  }

  /// Wake, a network change, the app coming to the front: a waiting retry is cut short and a live stream is replaced (it may
  /// be dead without knowing). Nothing while an attempt is already connecting, so triggers that arrive together share it.
  public func reconnect() {
    guard phase == .live || phase == .waiting else { return }
    phase = .connecting
    restarting = true
    drop()
    cancelAttempt?()
  }

  /// Follows the streams `events` opens until the calling task is cancelled. `onDrop` hears a stream that ended on its own
  /// (`nil` error: the server closed it), never one that was cancelled or replaced.
  public func run(
    events: @escaping @MainActor () -> AsyncThrowingStream<ServerEvent, any Error>,
    onEvent: @escaping @MainActor (ServerEvent) async -> Void,
    onDrop: @escaping @MainActor (_ error: (any Error)?, _ wasLive: Bool) -> Void
  ) async {
    runs += 1
    let run = runs
    while !Task.isCancelled, run == runs {
      phase = .connecting
      restarting = false
      let wentSilent = await attempt { [weak self] in
        var wasLive = false
        do {
          for try await event in events() {
            if Task.isCancelled { break }
            if !wasLive {
              wasLive = true
              self?.open()
            }
            self?.heardAt = Date()
            await onEvent(event)
          }
          guard !Task.isCancelled else { return false }
          self?.drop()
          onDrop(nil, wasLive)
          return false
        } catch {
          guard !Task.isCancelled else { return false }
          self?.drop()
          onDrop(error, wasLive)
          return (error as? APIError) == .transport(.timedOut)
        }
      }
      if Task.isCancelled { break }
      if restarting || wentSilent { continue }
      phase = .waiting
      _ = await attempt { [clock, retryDelay] in
        try? await clock.sleep(for: retryDelay)
        return false
      }
    }
    guard run == runs else { return }
    phase = .idle
    isLive = false
  }

  /// Every `interval` while no stream is live and `isVisible` says someone looks, `poll`.
  public func pollWhileDown(
    every interval: Duration = .seconds(5), isVisible: () -> Bool, poll: () async -> Void
  ) async {
    while !Task.isCancelled {
      guard (try? await clock.sleep(for: interval)) != nil else { return }
      if !isLive, isVisible() { await poll() }
    }
  }

  private func open() {
    phase = .live
    isLive = true
    downSince = nil
  }

  private func drop() {
    isLive = false
    if downSince == nil { downSince = Date() }
  }

  /// One cancellable step of `run`: cancelled with it, or alone by `reconnect()`.
  private func attempt(_ step: @escaping @MainActor () async -> Bool) async -> Bool {
    let task = Task { await step() }
    cancelAttempt = { task.cancel() }
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }
}
