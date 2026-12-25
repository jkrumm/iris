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
  }
  private let state = Mutex(State())

  func set(idle: TimeInterval? = nil, locked: Bool? = nil, canNotify: Bool? = nil) {
    state.withLock {
      if let idle { $0.idle = idle }
      if let locked { $0.locked = locked }
      if let canNotify { $0.canNotify = canNotify }
    }
  }

  func secondsSinceLastInput() -> TimeInterval { state.withLock { $0.idle } }
  func isScreenLocked() -> Bool { state.withLock { $0.locked } }
  func mayShowNotifications() async -> Bool { state.withLock { $0.canNotify } }
}

private final class TestClock {
  var at: Date
  init(_ at: Date) { self.at = at }
}

@MainActor
@Suite("Mac presence reporter")
struct MacPresenceReporterTests {
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  private func make(enabled: Bool = true) -> (MacPresenceReporter, ScriptedPresenceSystem, FakeAPIClient, TestClock) {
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
