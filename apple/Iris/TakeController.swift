import Foundation
import IrisCapture
import IrisCore

/// The one door to a take in the app: the take screen, the banner, the start intent and the Live Activity buttons all go
/// through it. A take starts the capture session, feeds the silent microphone under `-IrisFakeCapture`, and requests the
/// take's Live Activity (Apple stops a background recording that has none), so leaving the app moves the take there.
///
/// Recording takes priority over playback, through one synchronous flag, ``captureActive``: a start sets it before it awaits
/// anything, and it is cleared only once the session has ended (the recorder's stop has returned). The player reads it
/// right before it starts anything. A thread's hold-to-talk takes the same claim (``claimCapture()``) through
/// ``OutboxVoiceReplyCapture``.
@MainActor
final class TakeController {
  private let stack: CaptureStack
  private let liveActivity: TakeLiveActivityCoordinator
  private let outbox: OutboxService
  /// Tells the user when the take stands still.
  private let notices: CaptureNoticeCenter?
  private let microphone: FakeMicrophone?
  private let isConfigured: () -> Bool
  private let isUnreadable: () -> Bool
  private let requestPermission: @Sendable () async -> Bool
  private let speech: SpeechPlayer?
  /// Background time for the last seconds of a stopped take.
  private let holds: SendHolds
  /// The live preview's tap and recognizer; `nil` leaves the take screen without one.
  let preview: LivePreviewSource?
  /// A take holds the microphone or is about to: set synchronously by ``claimCapture()``, cleared by ``releaseCapture(_:)``
  /// when the session has ended. No timeout.
  private(set) var captureActive = false
  /// The latest claim, so a release that belongs to an earlier take cannot clear a newer one.
  private var captureClaim = 0
  /// `false` when the engine recorder could not be built: nothing can record.
  let canRecord: Bool
  /// A call with Hermes runs: a take and a call never run together, so a start is refused with one line. Set by the composition root.
  var callRunning: () -> Bool = { false }
  /// Told the id of a take the user discarded.
  var onDiscard: ((String) -> Void)?
  /// The start in flight: a second start while it runs joins it instead of racing it (the Control and the record button
  /// pressed together, a double tap), so the two calls yield one take.
  private var starting: Task<MemoID, any Error>?

  init(
    stack: CaptureStack, liveActivity: TakeLiveActivityCoordinator, outbox: OutboxService, microphone: FakeMicrophone?,
    canRecord: Bool, isConfigured: @escaping () -> Bool, isUnreadable: @escaping () -> Bool = { false },
    requestPermission: @escaping @Sendable () async -> Bool,
    speech: SpeechPlayer? = nil, preview: LivePreviewSource?, notices: CaptureNoticeCenter? = nil,
    holds: SendHolds = .system
  ) {
    self.holds = holds
    self.stack = stack
    self.liveActivity = liveActivity
    self.outbox = outbox
    self.microphone = microphone
    self.canRecord = canRecord
    self.isConfigured = isConfigured
    self.isUnreadable = isUnreadable
    self.requestPermission = requestPermission
    self.speech = speech
    self.preview = preview
    self.notices = notices
  }

  /// Whether a take can be started right now (a server is saved and a recorder exists).
  var canStart: Bool { canRecord && isConfigured() }

  /// Starts a take in `mode` with its Live Activity; with `threadID` the memo continues that thread (a full take all the
  /// same, unlike a thread's hold-to-talk). Starts that overlap are one take: the later call returns the memo the
  /// first one started, and so does a start that finds a take already running.
  @discardableResult
  func start(
    mode: MemoMode, threadID: String? = nil, source: String = "app", activityFirst: Bool = false,
    to: OutboxReceiver? = nil
  ) async throws -> MemoID {
    DeviceLog.shared.commandSource = source
    if let starting { return try await starting.value }
    // Before the claim: a refused start that had claimed would release the claim the running call holds.
    guard !callRunning() else { throw StartMemoError.callRunning }
    let claim = claimCapture()
    let task = Task {
      try await beginOrJoinRunning(mode: mode, threadID: threadID, activityFirst: activityFirst, to: to)
    }
    starting = task
    defer { starting = nil }
    do {
      return try await task.value
    } catch {
      await releaseCapture(claim)
      throw error
    }
  }

  /// A take is about to open the microphone: playback stops now and nothing starts until ``releaseCapture(_:)``. Called
  /// before the first `await` of a start, a thread's included. The token goes back to `releaseCapture`.
  @discardableResult
  func claimCapture() -> Int {
    captureClaim += 1
    captureActive = true
    speech?.pauseForTake()
    return captureClaim
  }

  /// The take of `claim` is over, or never began: clears the flag unless a later claim exists or the session still holds a
  /// take (a start that failed because another take was running does not end that one).
  func releaseCapture(_ claim: Int) async {
    guard claim == captureClaim else { return }
    let holding = await sessionHoldsMicrophone()
    guard claim == captureClaim, !holding else { return }
    captureActive = false
  }

  private func sessionHoldsMicrophone() async -> Bool {
    guard let session = try? await stack.session() else { return false }
    let state = await session.current
    switch state.phase {
    case .starting, .recording, .paused, .stopping: return true
    case .failed: return !state.recorderReleased
    case .idle: return false
    }
  }

  /// A snapshot of the session. A take that failed on its own and whose recorder has stopped no longer holds the microphone:
  /// playback may resume without waiting for a Stop or Discard the user may never press.
  func sessionUpdated(_ take: TakeState) async {
    guard take.phase == .failed, take.recorderReleased else { return }
    await releaseCapture(captureClaim)
  }

  /// The shared start: callers that joined it get the same answer, the recovery included.
  private func beginOrJoinRunning(
    mode: MemoMode, threadID: String?, activityFirst: Bool, to: OutboxReceiver?
  ) async throws -> MemoID {
    do {
      return try await begin(mode: mode, threadID: threadID, activityFirst: activityFirst, to: to)
    } catch CaptureError.alreadyRecording {
      // A take that was already running (started by something that is not in flight any more): that is the take.
      guard let session = try? await stack.session(), let running = await runningMemoID(of: session) else {
        throw CaptureError.alreadyRecording
      }
      return running
    }
  }

  /// The mode of the take that runs or is starting; nil when none does.
  func runningMode() async -> MemoMode? {
    guard captureActive else { return nil }
    _ = try? await starting?.value
    guard let session = try? await stack.session(), await runningMemoID(of: session) != nil else { return nil }
    return await session.current.request.flatMap { MemoMode(rawValue: $0.mode) }
  }

  private func runningMemoID(of session: CaptureSession) async -> MemoID? {
    let state = await session.current
    // A thread's hold-to-talk is not the take a start was asking for.
    guard state.request?.holdToTalk != true else { return nil }
    switch state.phase {
    case .starting, .recording, .paused: return state.memoID
    case .idle, .stopping, .failed: return nil
    }
  }

  private func begin(
    mode: MemoMode, threadID: String?, activityFirst: Bool, to: OutboxReceiver?
  ) async throws -> MemoID {
    guard isConfigured() else {
      throw isUnreadable() ? StartMemoError.keychainUnreadable : StartMemoError.notConfigured
    }
    guard canRecord else { throw StartMemoError.queueUnavailable }
    guard await requestPermission() else { throw StartMemoError.microphoneDenied }
    guard let session = try? await stack.session() else { throw StartMemoError.queueUnavailable }
    let request = TakeRequest(
      mode: mode.rawValue, threadID: threadID,
      title: threadID == nil
        ? String(localized: "Voice memo", comment: "Outbox row of a recorded memo")
        : String(localized: "Voice reply", comment: "Outbox row of a recorded reply"), to: to)
    if activityFirst { return try await beginActivityFirst(request, mode: mode, session: session) }
    let id = try await session.start(request)
    notices?.follow(session)
    microphone?.start()
    let startedAt = await session.current.startedAt ?? Date()
    await liveActivity.begin(memoID: id, mode: mode, startedAt: startedAt)
    return id
  }

  /// A start from the background (Shortcuts, Siri): the system may refuse to activate the audio session of an app that has not
  /// requested its Live Activity yet (D1-3: `setActive` failed with `!int` before the activity was ever asked for), so the activity
  /// goes first, under the memo id the session then uses. A refusal of either ends here with nothing left behind and surfaces as
  /// ``StartMemoError/backgroundStartRefused``, which the intent answers by continuing in the foreground. Not verified on a device.
  private func beginActivityFirst(
    _ request: TakeRequest, mode: MemoMode, session: CaptureSession
  ) async throws -> MemoID {
    // A take that already runs is joined (the caller recovers it): asked for first, an activity would show a second card
    // before the session refused the start.
    guard await session.current.phase == .idle else { throw CaptureError.alreadyRecording }
    let id = MemoID()
    let result = await liveActivity.requestActivity(memoID: id, mode: mode, startedAt: Date())
    if case .refused = result {
      await liveActivity.abandon(memoID: id, endActivity: false)
      throw StartMemoError.backgroundStartRefused
    }
    do {
      try await session.start(request, memoID: id)
    } catch {
      // The session has discarded its outbox item; the card that was requested goes with it.
      await liveActivity.abandon(memoID: id, endActivity: true)
      throw BackgroundStartRefusal.isRefusal(error) ? StartMemoError.backgroundStartRefused : error
    }
    notices?.follow(session)
    microphone?.start()
    await liveActivity.attach(memoID: id)
    return id
  }

  /// Gives a picture to the take being recorded: it goes up at once and the take's `complete` waits for it. The key takes it back.
  /// `nil` when no take of this screen is running, or the queue is closed.
  func attachPicture(_ picture: PreparedPicture) async -> SegmentKey? {
    guard let session = try? await stack.session() else { return nil }
    let state = await session.current
    switch state.phase {
    case .starting, .recording, .paused: break
    case .idle, .stopping, .failed: return nil
    }
    guard let request = state.request, request.holdToTalk != true, MemoMode(rawValue: request.mode) != .transcribe,
      let memoID = state.memoID
    else { return nil }
    return await outbox.attach(picture, toTake: memoID)
  }

  func detachPicture(_ key: SegmentKey) async {
    await outbox.detach(key)
  }

  /// The memo of a take as the server answered for it; `nil` while it has not.
  func createdMemo(_ memoID: MemoID) async -> Memo? { await outbox.created.memo(id: memoID.wireID) }

  /// Ends the take: the memo is finished in the outbox. `nil` when there is none, or nothing was said.
  @discardableResult
  func stop(source: String = "app", ifMemo memoID: String? = nil) async throws -> TakeResult? {
    DeviceLog.shared.commandSource = source
    // Before the first await: the app may be suspended as soon as this yields.
    let hold = holds.hold()
    guard await isCurrentTake(memoID) else {
      hold.end()
      return nil
    }
    let claim = captureClaim
    await microphone?.stop()
    do {
      let result = try await stack.session().stop()
      await releaseCapture(claim)
      if let result { hold.end(whenSent: result.memoID, by: stack) } else { hold.end() }
      return result
    } catch {
      hold.end()
      await releaseCapture(claim)
      throw error
    }
  }

  /// Drops the take. History stops showing its memo at once (the server may already have it), and the outbox deletes it there.
  /// Only the memo the session actually discarded is hidden: a Stop already in flight wins the session's gate, the take is
  /// then sent, and the Discard that arrived late changes nothing. Throws `queueUnavailable` when the capture session cannot
  /// be opened (the outbox file is unreadable): nothing was discarded, and the caller says so instead of looking done.
  func cancel() async throws {
    // Held until the server's copy is deleted.
    let hold = holds.hold()
    let claim = captureClaim
    await microphone?.stop()
    guard let session = try? await stack.session() else {
      hold.end()
      throw StartMemoError.queueUnavailable
    }
    let id = await session.cancel()
    if let id { hold.end(whenSent: id, by: stack) } else { hold.end() }
    await releaseCapture(claim)
    if let id {
      onDiscard?(id.wireID)
      await outbox.created.forget(id.wireID)
    }
  }

  /// Whether a control that names `memoID` (a Live Activity button) is about the take the session holds. A stale button of an
  /// earlier take, or of the take of another screen (a thread's hold-to-talk), must not act on this one. No id (a control of an
  /// activity that predates the id) matches any take.
  private func isCurrentTake(_ memoID: String?) async -> Bool {
    guard let memoID else { return true }
    guard let session = try? await stack.session() else { return false }
    let matches = await session.current.memoID?.wireID == memoID
    if !matches { DeviceLog.shared.event("take.control_ignored", ["memo": .string(memoID)]) }
    return matches
  }

  /// Pauses a recording take, resumes a paused one.
  func togglePause(source: String = "app", ifMemo memoID: String? = nil) async {
    DeviceLog.shared.commandSource = source
    guard let session = try? await stack.session() else { return }
    guard await isCurrentTake(memoID) else { return }
    if await session.current.phase == .paused {
      await session.resume()
    } else {
      await session.pause()
    }
  }

  func switchInput(to uid: String, source: String = "app") async throws {
    DeviceLog.shared.commandSource = source
    try await stack.session().switchInput(to: uid)
  }

  /// The next available microphone after the one in use (the Live Activity's mic-swap button).
  func switchToNextInput(source: String = "app") async throws {
    let route = await stack.routes.currentRoute()
    let inputs = route.availableInputs
    guard inputs.count > 1 else { return }
    let current = inputs.firstIndex { $0.uid == route.currentInput?.uid } ?? -1
    try await switchInput(to: inputs[(current + 1) % inputs.count].uid, source: source)
  }

  /// Changes the model preset of the take that runs; it is saved with the take.
  func setPreset(_ preset: String?) async {
    guard let session = try? await stack.session() else { return }
    await session.setPreset(preset)
  }

  func route() async -> RouteSnapshot { await stack.routes.currentRoute() }

  func updates() async -> AsyncStream<TakeState>? {
    guard let session = try? await stack.session() else { return nil }
    return await session.updates()
  }

  func levels() async -> AsyncStream<Float>? {
    guard let session = try? await stack.session() else { return nil }
    return session.levels
  }

  /// Suspends until the capture queue is open (returns at once when it is). `false` when the wait was cancelled.
  func waitUntilOpen() async -> Bool {
    for await _ in await stack.openings() { return true }
    return false
  }

  func queueChanges() async -> AsyncStream<Void> { await outbox.changes() }

  func queuedItems() async -> [QueuedItem] { await outbox.queuedItems() }
}

/// Which failures of a background start the foreground can fix: the audio session would not activate (`!int`) or the engine would
/// not start (`!rec`). Anything else (a take already running, a denied microphone) would fail the same way in the foreground.
nonisolated enum BackgroundStartRefusal {
  static func isRefusal(_ error: any Error) -> Bool {
    switch error as? CaptureError {
    case .sessionFailure, .sessionRefused, .engineFailure: true
    default: false
    }
  }
}
