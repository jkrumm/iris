import Foundation
import IrisCore
import Synchronization
import Testing

@testable import IrisMac

/// The system's three facts, set by the test.
private final class ScriptedPresenceSystem: PresenceSystem {
  private struct State {
    var idle: TimeInterval = 5
    var locked = false
    var canNotify = true
    /// Idle time that moves with a clock, in place of the fixed one.
    var idleNow: (@Sendable () -> TimeInterval)?
  }
  private let state = Mutex(State())

  func set(idle: TimeInterval? = nil, locked: Bool? = nil, canNotify: Bool? = nil) {
    state.withLock {
      if let idle { $0.idle = idle }
      if let locked { $0.locked = locked }
      if let canNotify { $0.canNotify = canNotify }
    }
  }

  func type(_ idleNow: @escaping @Sendable () -> TimeInterval) { state.withLock { $0.idleNow = idleNow } }

  func secondsSinceLastInput() -> TimeInterval { state.withLock { $0.idleNow?() ?? $0.idle } }
  func isScreenLocked() -> Bool { state.withLock { $0.locked } }
  func mayShowNotifications() async -> Bool { state.withLock { $0.canNotify } }
}

private final class TestClock {
  var at: Date
  init(_ at: Date) { self.at = at }
}

/// A clock the test moves, counting the sleeps asked of it.
private final class SleepClock: Clock {
  struct Instant: InstantProtocol {
    var offset = Duration.zero

    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private struct State {
    var now = Instant()
    var asked = 0
    var sleepers: [UUID: (deadline: Instant, wake: CheckedContinuation<Void, any Error>)] = [:]
    var cancelled: Set<UUID> = []
    var watchers: [CheckedContinuation<Void, Never>] = []
  }

  private let state = Mutex(State())

  var now: Instant { state.withLock { $0.now } }
  var minimumResolution: Duration { .zero }
  var asked: Int { state.withLock { $0.asked } }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
        let watchers = state.withLock { state -> [CheckedContinuation<Void, Never>] in
          if state.cancelled.remove(id) != nil {
            wake.resume(throwing: CancellationError())
            return []
          }
          state.asked += 1
          state.sleepers[id] = (deadline, wake)
          defer { state.watchers = [] }
          return state.watchers
        }
        for watcher in watchers { watcher.resume() }
      }
    } onCancel: {
      let sleeper = state.withLock { state in
        if let found = state.sleepers.removeValue(forKey: id) { return Optional(found.wake) }
        state.cancelled.insert(id)
        return nil
      }
      sleeper?.resume(throwing: CancellationError())
    }
  }

  /// Waits for a sleeper and moves the time to its deadline; returns how far that was.
  @discardableResult
  func wakeNext() async -> Duration {
    await withCheckedContinuation { (parked: CheckedContinuation<Void, Never>) in
      let isParked = state.withLock { state in
        if !state.sleepers.isEmpty { return true }
        state.watchers.append(parked)
        return false
      }
      if isParked { parked.resume() }
    }
    let (wait, wake) = state.withLock { state -> (Duration, [CheckedContinuation<Void, any Error>]) in
      guard let next = state.sleepers.values.map(\.deadline).min() else { return (.zero, []) }
      let wait = state.now.duration(to: next)
      state.now = next
      let due = state.sleepers.filter { $0.value.deadline <= next }.map(\.key)
      return (wait, due.compactMap { state.sleepers.removeValue(forKey: $0)?.wake })
    }
    for sleeper in wake { sleeper.resume() }
    return wait
  }
}

@MainActor
@Suite("Mac presence reporter")
struct MacPresenceReporterTests {
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  private func make(enabled: Bool = true) -> (MacPresenceReporter, ScriptedPresenceSystem, FakeAPIClient, TestClock) {
    // swiftlint:disable:previous large_tuple - a test rig handed out in one piece
    let system = ScriptedPresenceSystem()
    let api = FakeAPIClient()
    let clock = TestClock(start)
    let reporter = MacPresenceReporter(
      system: system, client: { api }, isEnabled: { enabled }, now: { clock.at })
    return (reporter, system, api, clock)
  }

  /// What the reporter logged: `report ok`, `clear ok`, `report transport -1001`.
  private final class Records {
    var all: [String] = []
  }

  // swiftlint:disable:next large_tuple - a test rig handed out in one piece
  private func running(enabled: Bool = true) -> (MacPresenceReporter, ScriptedPresenceSystem, FakeAPIClient, SleepClock)
  {
    let system = ScriptedPresenceSystem()
    let api = FakeAPIClient()
    let clock = SleepClock()
    let start = start
    let reporter = MacPresenceReporter(
      system: system, client: { api }, isEnabled: { enabled },
      now: { start.addingTimeInterval(Double(clock.now.offset.components.seconds)) }, clock: clock)
    return (reporter, system, api, clock)
  }

  /// Runs the loop through one hour of the clock and counts the sleeps it asked for.
  private func sleepsInAnHour(_ clock: SleepClock) async -> Int {
    var passed = Duration.zero
    var sleeps = 0
    while passed < .seconds(3600) {
      passed += await clock.wakeNext()
      sleeps += 1
    }
    return sleeps
  }

  @Test(
    "an hour at the Mac asks for at most 60 sleeps and keeps reporting", .timeLimit(.minutes(1)),
    arguments: [1, 5, 60, 119])
  func hourPresent(inputEvery: Int) async {
    let (reporter, system, api, clock) = running()
    system.type { Double(clock.now.offset.components.seconds % Int64(inputEvery)) }
    reporter.start()
    #expect(await sleepsInAnHour(clock) <= 60)
    #expect(await presences(api).count >= 30)
    reporter.stop()
  }

  @Test("an idle hour asks for at most 30 sleeps", .timeLimit(.minutes(1)))
  func hourIdle() async {
    let (reporter, system, api, clock) = running()
    system.set(idle: 600)
    reporter.start()
    #expect(await sleepsInAnHour(clock) <= 30)
    #expect(await presences(api).isEmpty)
    reporter.stop()
  }

  @Test("a locked Mac asks for no sleep, and unlock reports at once", .timeLimit(.minutes(1)))
  func lockAndUnlock() async {
    let (reporter, system, api, clock) = running()
    reporter.start()
    await clock.wakeNext()
    system.set(locked: true)
    reporter.suspend()
    let asked = clock.asked

    // A wake before the unlock ends again at once.
    reporter.resume()
    await reporter.loop?.value
    #expect(clock.asked == asked)
    let before = await presences(api)
    #expect(before.last == .some(nil))

    system.set(locked: false)
    reporter.resume()
    await clock.wakeNext()
    #expect(await presences(api).count == before.count + 1)
    #expect(await presences(api).last != .some(nil))
    reporter.stop()
  }

  @Test("with the switch off an unlock starts nothing", .timeLimit(.minutes(1)))
  func unlockSwitchedOff() async {
    let (reporter, _, api, clock) = running(enabled: false)
    reporter.start()
    await reporter.loop?.value
    reporter.resume()
    await reporter.loop?.value
    #expect(clock.asked == 0)
    #expect(await presences(api).isEmpty)
    reporter.stop()
  }

  @Test("logs the first success after a start, a clear or a failure, and every failure and clear")
  func logsChanges() async {
    let system = ScriptedPresenceSystem()
    let api = FakeAPIClient()
    let clock = TestClock(start)
    let records = Records()
    let reporter = MacPresenceReporter(
      system: system, client: { api }, isEnabled: { true }, now: { clock.at },
      report: { action, ok, error in records.all.append("\(action) \(ok ? "ok" : error ?? "")") })
    func next() async {
      clock.at += MacPresenceReporter.reportEvery
      await reporter.tick()
    }
    await next()
    await next()
    await api.enqueueFailure(.transport(.timedOut), for: .setPresence)
    await next()
    await api.enqueueFailure(.transport(.timedOut), for: .setPresence)
    await next()
    await next()
    await next()
    await reporter.clear()
    await next()
    #expect(
      records.all == [
        "report ok", "report transport -1001", "report transport -1001", "report ok", "clear ok", "report ok",
      ])
  }

  @Test("a failed send registers again")
  func failureRegistersAgain() async {
    let (reporter, _, api, clock) = make()
    await reporter.tick()
    await api.enqueueFailure(.unauthorized, for: .setPresence)
    clock.at = start.addingTimeInterval(MacPresenceReporter.reportEvery)
    await reporter.tick()
    clock.at = start.addingTimeInterval(2 * MacPresenceReporter.reportEvery)
    await reporter.tick()
    let registers = await api.calls.filter { if case .registerDevice = $0 { true } else { false } }
    #expect(registers.count == 2)
  }

  @Test("a failure names the error's case or code, never its text")
  func errorNames() {
    #expect(MacPresenceReporter.errorName(APIError.decoding("https://example.com")) == "decoding")
    #expect(MacPresenceReporter.errorName(APIError.unauthorized) == "unauthorized")
    #expect(MacPresenceReporter.errorName(URLError(.timedOut)) == "url -1001")
  }

  /// The presence calls in order: the time of a report, nil for a clear.
  private func presences(_ api: FakeAPIClient) async -> [Date?] {
    var seen: [Date?] = []
    for case .setPresence(let request) in await api.calls { seen.append(request.activeUntil) }
    return seen
  }

  @Test("an active Mac registers as macOS without a token, then reports a time ahead")
  func reportsWhenActive() async {
    let (reporter, _, api, _) = make()
    await reporter.tick()
    let calls = await api.calls
    #expect(calls.first == .registerDevice(RegisterDeviceRequest(name: "Mac", platform: .macos)))
    #expect(await presences(api) == [start.addingTimeInterval(MacPresenceReporter.activeFor)])
    #expect(reporter.reported)
  }

  @Test("reports at most every two minutes while active")
  func throttled() async {
    let (reporter, _, api, clock) = make()
    await reporter.tick()
    clock.at = start.addingTimeInterval(MacPresenceReporter.reportEvery - 1)
    await reporter.tick()
    #expect(await presences(api).count == 1)
    clock.at = start.addingTimeInterval(MacPresenceReporter.reportEvery)
    await reporter.tick()
    #expect(await presences(api).count == 2)
  }

  @Test("an idle, locked or notification-less Mac reports nothing")
  func notActive() async {
    let (reporter, system, api, _) = make()
    system.set(idle: MacPresenceReporter.idleLimit)
    await reporter.tick()
    system.set(idle: 1, locked: true)
    await reporter.tick()
    system.set(locked: false, canNotify: false)
    await reporter.tick()
    #expect(await presences(api).isEmpty)
    #expect(!reporter.reported)
  }

  @Test("going idle and clearing take a standing report back once")
  func clears() async {
    let (reporter, system, api, clock) = make()
    await reporter.tick()
    system.set(idle: 600)
    await reporter.tick()
    await reporter.tick()
    var seen = await presences(api)
    #expect(seen.count == 2)
    #expect(seen.last == .some(nil))
    #expect(!reporter.reported)

    system.set(idle: 1)
    clock.at = start.addingTimeInterval(MacPresenceReporter.reportEvery)
    await reporter.tick()
    await reporter.clear()
    seen = await presences(api)
    #expect(seen.count == 4)
    #expect(seen.last == .some(nil))
  }

  @Test("with the switch off it never reports, but still registers the Mac")
  func switchedOff() async {
    let (reporter, _, api, _) = make(enabled: false)
    await reporter.tick()
    #expect(await api.calls == [.registerDevice(RegisterDeviceRequest(name: "Mac", platform: .macos))])
    #expect(!reporter.reported)
  }

  @Test("a failed report is tried again after two minutes, not on the next poll")
  func failedReport() async {
    let (reporter, _, api, clock) = make()
    await api.enqueueFailure(.transport(.notConnectedToInternet), for: .setPresence)
    await reporter.tick()
    #expect(!reporter.reported)
    clock.at = start.addingTimeInterval(20)
    await reporter.tick()
    #expect(await presences(api).count == 1)
    clock.at = start.addingTimeInterval(MacPresenceReporter.reportEvery)
    await reporter.tick()
    #expect(reporter.reported)
  }

  @Test("a failed registration is tried again after two minutes, not on every poll")
  func failedRegistrationPaced() async {
    let (reporter, _, api, clock) = make(enabled: false)
    await api.enqueueFailure(.transport(.notConnectedToInternet), for: .registerDevice)
    await reporter.tick()
    clock.at = start.addingTimeInterval(20)
    await reporter.tick()
    #expect(await api.calls.count == 1)
    clock.at = start.addingTimeInterval(MacPresenceReporter.reportEvery)
    await reporter.tick()
    #expect(await api.calls.count == 2)
  }

  @Test("a new connection registers again")
  func connectionChange() async {
    let (reporter, _, api, clock) = make()
    await reporter.tick()
    reporter.connectionChanged()
    clock.at = start.addingTimeInterval(MacPresenceReporter.reportEvery)
    await reporter.tick()
    let registers = await api.calls.filter { if case .registerDevice = $0 { true } else { false } }
    #expect(registers.count == 2)
  }
}
