import AppKit
import Foundation
import IrisCore
import UserNotifications

/// What presence reads from the system. It is only the time since the last input, whether the screen is locked and whether banners
/// may show: no event monitoring, no permission prompt, nothing about what the person does.
nonisolated protocol PresenceSystem: Sendable {
  /// Seconds since the last keyboard or mouse input of the session.
  func secondsSinceLastInput() -> TimeInterval
  func isScreenLocked() -> Bool
  /// Whether the system lets Iris show a banner now. Reads the setting; never asks.
  func mayShowNotifications() async -> Bool
}

nonisolated struct SystemPresence: PresenceSystem {
  func secondsSinceLastInput() -> TimeInterval {
    // kCGAnyInputEventType: any keyboard, mouse or tablet event. Needs no permission (unlike an event tap).
    guard let anyInput = CGEventType(rawValue: ~0) else { return .infinity }
    return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
  }

  func isScreenLocked() -> Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
    return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
  }

  func mayShowNotifications() async -> Bool {
    await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized
  }
}

/// Tells the server while this Mac is in use, so the iPhone stays quiet for replies (PUT /v1/devices/presence).
///
/// Active means: the last input is under idleLimit old, the screen is unlocked and banners may show. While active it reports an
/// activeUntil activeFor ahead, at most every reportEvery; the server counts at most five minutes of it. Its loop sleeps until the
/// next report is due or the idle limit can be reached, looks every idleEvery while idle, and does not run while the Mac is locked
/// or asleep: unlock and wake start it again. It clears the report at
/// once on lock, sleep and quit (the quit is best effort: the process may end first, then the time simply runs out), when the
/// person turns the switch off, and when the Mac goes idle. The Mac registers as a device on each connection, switch on or off (platform macos, no token), which
/// the server needs to accept presence.
@MainActor
final class MacPresenceReporter {
  /// The Settings switch "Keep the iPhone quiet while I'm at the Mac"; on unless set.
  nonisolated static let defaultsKey = "iris.mac.keepPhoneQuiet"
  /// A new report is sent at most this often while the Mac stays active.
  nonisolated static let reportEvery: TimeInterval = 120
  /// No input for this long and the person is away.
  nonisolated static let idleLimit: TimeInterval = 120
  /// How far ahead one report says the Mac is active; longer than reportEvery so a late report leaves no gap.
  nonisolated static let activeFor: TimeInterval = 180
  /// How often it looks while there is nothing to report: a return after idling without a lock has no event without a permission.
  nonisolated static let idleEvery: TimeInterval = 120

  nonisolated static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: defaultsKey) as? Bool ?? true
  }

  private let system: any PresenceSystem
  private let client: () -> (any APIClient)?
  private let deviceName: String
  private let isEnabled: () -> Bool
  private let now: () -> Date
  private let clock: any Clock<Duration>
  private let report: (_ action: String, _ ok: Bool, _ error: String?) -> Void

  /// The server holds an active report of ours.
  private(set) var reported = false
  private var registered = false
  /// The standing report is already in the log: the next successes say nothing new.
  private var reportLogged = false
  /// Bumped by a connection change: an answer of the earlier server sets nothing.
  private var connection = 0
  private var lastAttempt: Date?
  /// When a registration last failed: the next one waits reportEvery, however soon the next look is.
  private var lastRegisterFailure: Date?
  private var tail: Task<Void, Never>?
  /// Readable so a test can wait for it to end.
  private(set) var loop: Task<Void, Never>?
  private var started = false
  private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

  /// - Parameter client: the current connection's client; nil without a saved connection.
  init(
    system: any PresenceSystem = SystemPresence(), client: @escaping () -> (any APIClient)?,
    deviceName: String = MacRegisteringClient.deviceName,
    isEnabled: @escaping () -> Bool = { MacPresenceReporter.isEnabled() },
    now: @escaping () -> Date = Date.init, clock: any Clock<Duration> = ContinuousClock(),
    report: @escaping (String, Bool, String?) -> Void = { _, _, _ in }
  ) {
    self.system = system
    self.client = client
    self.deviceName = deviceName
    self.isEnabled = isEnabled
    self.now = now
    self.clock = clock
    self.report = report
  }

  /// Looks while the Mac is in use, clears on lock, sleep and quit and starts again on unlock and wake.
  func start() {
    guard !started else { return }
    started = true
    let workspace = NSWorkspace.shared.notificationCenter
    let distributed = DistributedNotificationCenter.default()
    observe(workspace, NSWorkspace.willSleepNotification) { $0.suspend() }
    observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.suspend() }
    observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.suspend() }
    observe(NotificationCenter.default, NSApplication.willTerminateNotification) { $0.suspend() }
    observe(workspace, NSWorkspace.didWakeNotification) { $0.resume() }
    observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.resume() }
    observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.resume() }
    restartLoop()
  }

  private func observe(
    _ center: NotificationCenter, _ name: Notification.Name,
    _ action: @escaping @MainActor (MacPresenceReporter) -> Void
  ) {
    let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        if let self { action(self) }
      }
    }
    observers.append((center, token))
  }

  func stop() {
    started = false
    loop?.cancel()
    loop = nil
    for (center, token) in observers { center.removeObserver(token) }
    observers = []
  }

  /// Lock, sleep of the Mac or its screens, quit: nothing looks until `resume`, and a standing report is taken back.
  func suspend() {
    loop?.cancel()
    loop = nil
    Task { await clear() }
  }

  /// Unlock or wake: a report at once. With the switch off nothing starts; a screen that is still locked ends the loop after
  /// its first look.
  func resume() {
    guard started, isEnabled() else { return }
    lastAttempt = nil
    restartLoop()
  }

  private func restartLoop() {
    loop?.cancel()
    loop = Task { [weak self, clock] in
      while !Task.isCancelled {
        await self?.tick()
        guard !Task.isCancelled, let wait = self?.nextLook() else { return }
        guard (try? await clock.sleep(for: wait)) != nil else { return }
      }
    }
  }

  /// How long after a look the next one is due; nil when only an event (unlock, wake, the switch, a new connection) can
  /// change anything.
  private func nextLook() -> Duration? {
    let idleWait = Duration.seconds(Self.idleEvery)
    // With the switch off only the registration is left to do.
    guard isEnabled() else { return registered || client() == nil ? nil : idleWait }
    guard !system.isScreenLocked() else { return nil }
    let idle = system.secondsSinceLastInput()
    guard let last = lastAttempt, idle < Self.idleLimit else { return idleWait }
    let reportDue = last.addingTimeInterval(Self.reportEvery).timeIntervalSince(now())
    return .seconds(max(1, min(reportDue, Self.idleLimit - idle)))
  }

  /// The saved connection changed: the new server knows nothing of this Mac yet, and holds no report of ours.
  func connectionChanged() {
    connection += 1
    registered = false
    reported = false
    reportLogged = false
    lastAttempt = nil
    lastRegisterFailure = nil
    lookNow()
  }

  /// The switch in Settings moved: a report is cleared at once when it went off, sent at once when it went on.
  func settingChanged() {
    lookNow()
  }

  /// A look out of turn; the loop, if there is one, is timed from it.
  private func lookNow() {
    if started {
      restartLoop()
    } else {
      Task { await tick() }
    }
  }

  /// One look: register once per connection, then report when active (and the last report is old enough), clear when a report stands
  /// and the Mac is not active. The registration does not wait for the switch: an answer needs a registered Mac too.
  func tick() async {
    await serialized { [self] in
      await registerIfNeeded()
      guard isEnabled(), client() != nil, await isActive() else {
        await clearReport()
        return
      }
      let at = now()
      if let last = lastAttempt, at.timeIntervalSince(last) < Self.reportEvery { return }
      lastAttempt = at
      let sent = connection
      let error = await send(activeUntil: at.addingTimeInterval(Self.activeFor))
      guard sent == connection else { return }
      if error == nil { reported = true }
      // The first success after a start, a clear or a failure, and every failure.
      if error != nil || !reportLogged { report("report", error == nil, error) }
      reportLogged = error == nil
    }
  }

  /// Registers this Mac as a device once per connection. A failure is not reported here: the next look tries again, and a failed
  /// report says what failed.
  private func registerIfNeeded() async {
    guard let client = client() else { return }
    let at = now()
    if let failed = lastRegisterFailure, at.timeIntervalSince(failed) < Self.reportEvery { return }
    do {
      try await register(client)
      lastRegisterFailure = nil
    } catch {
      lastRegisterFailure = at
    }
  }

  /// The one registration of this Mac per connection (`registered` says it is done).
  /// Throws what the server or the transport said.
  private func register(_ client: any APIClient) async throws {
    guard !registered else { return }
    let sent = connection
    _ = try await client.registerDevice(RegisterDeviceRequest(name: deviceName, platform: .macos))
    if sent == connection { registered = true }
  }

  /// Takes the report back now (lock, sleep, quit).
  func clear() async {
    await serialized { [self] in await clearReport() }
  }

  private func isActive() async -> Bool {
    guard system.secondsSinceLastInput() < Self.idleLimit, !system.isScreenLocked() else { return false }
    return await system.mayShowNotifications()
  }

  private func clearReport() async {
    guard reported else {
      lastAttempt = nil
      return
    }
    let sent = connection
    let error = await send(activeUntil: nil)
    guard sent == connection else { return }
    report("clear", error == nil, error)
    reportLogged = false
    if error == nil {
      reported = false
      lastAttempt = nil
    }
  }

  /// `nil` when the server took it, else what failed (see `errorName`). A failure registers again next time.
  private func send(activeUntil: Date?) async -> String? {
    guard let client = client() else { return "no_client" }
    let sent = connection
    do {
      try await register(client)
      try await client.setPresence(PresenceRequest(activeUntil: activeUntil))
      return nil
    } catch {
      if sent == connection { registered = false }
      return Self.errorName(error)
    }
  }

  /// The error's case or type, with the `URLError` code or HTTP status; never its text, which may name the server.
  nonisolated static func errorName(_ error: any Error) -> String {
    switch error {
    case APIError.transport(let code): "transport \(code.rawValue)"
    case APIError.server(let status, _): "server \(status)"
    case APIError.unexpectedStatus(let status): "status \(status)"
    case let error as APIError: Mirror(reflecting: error).children.first?.label ?? String(describing: error)
    case let error as URLError: "url \(error.code.rawValue)"
    default: String(describing: type(of: error))
    }
  }

  /// One operation at a time, in the order asked for: a clear never overtakes the report before it, nor the reverse.
  private func serialized(_ operation: @escaping @MainActor () async -> Void) async {
    let previous = tail
    let run = Task { @MainActor in
      await previous?.value
      await operation()
    }
    tail = run
    await run.value
  }
}
