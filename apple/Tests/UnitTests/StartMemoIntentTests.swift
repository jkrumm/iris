import Foundation
import IrisCapture
import IrisCore
import Testing

@testable import Iris

extension CaptureHandlerSuites {
  @MainActor
  @Suite("StartMemoIntent")
  struct StartMemoIntentTests {

    /// A take that has just started has written `.recording` and nothing later. The follower also writes a `.recording` update
    /// (it carries the input name) once it has subscribed, so the count is not fixed; the phases are.
    private func expectOnlyRecordingSoFar(_ activity: RecordingLiveActivity) async {
      let phases = activity.phases
      #expect(phases.first == .recording)
      #expect(phases.allSatisfy { $0 == .recording }, "no phase beyond recording before the take stops: \(phases)")
    }

    @Test("performing the intent records a take in auto mode and requests the Live Activity")
    func performStartsTheTakeAndTheActivity() async throws {
      let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
      #expect(CaptureIntents.handler === root)
      let activity = try #require(root.fakeLiveActivity)

      _ = try await StartMemoIntent().perform()

      let starts = activity.starts
      #expect(starts.count == 1)
      #expect(starts.first?.mode == .hermes)
      await expectOnlyRecordingSoFar(activity)

      // The silent microphone feeds the take; stopping finishes the memo and the outbox sends it.
      let result = try #require(try await root.stopMemo())
      #expect(result.segmentCount >= 1)
      #expect(await waitForCondition { activity.handedOver })
      let phases = activity.phases
      #expect(phases.first == .recording && phases.contains(.uploading) && phases.last == .processing)
      #expect(!activity.ended, "a sent memo's activity is left to the server's pushes, not ended")
      #expect(await root.outbox.queuedItems().isEmpty)
    }

    @Test("the intent refuses when no server is saved")
    func notConfigured() async {
      let root = CompositionRoot(arguments: [], credentials: InMemoryCredentialStore())
      await #expect(throws: StartMemoError.self) { try await root.startMemo() }
    }

    @Test("the Record control's OpenIntent starts the same take, in the foreground path")
    func controlIntentStartsTheTake() async throws {
      let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
      let activity = try #require(root.fakeLiveActivity)

      _ = try await OpenRecorderIntent().perform()

      #expect(activity.starts.count == 1)
      await expectOnlyRecordingSoFar(activity)
      #expect(root.take.failure == nil)
      _ = try await root.stopMemo()
    }

    @Test("the Transcribe control's OpenIntent starts a transcribe take through the same road")
    func transcribeControlStartsATranscribeTake() async throws {
      let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
      let activity = try #require(root.fakeLiveActivity)

      _ = try await OpenTranscribeRecorderIntent().perform()

      let starts = activity.starts
      #expect(starts.count == 1)
      #expect(starts.first?.mode == .transcribe)
      await expectOnlyRecordingSoFar(activity)
      #expect(root.take.failure == nil)
      #expect(OpenTranscribeRecorderIntent.authenticationPolicy == .requiresAuthentication)
      #expect(OpenTranscribeRecorderIntent().target == .recorder)
      _ = try await root.stopMemo()
    }

    @Test("a control press that cannot start a take says so in the app and to the system")
    func controlIntentFailureIsVisible() async {
      let root = CompositionRoot(arguments: [], credentials: InMemoryCredentialStore())
      await #expect(throws: StartMemoError.self) { _ = try await OpenRecorderIntent().perform() }
      #expect(root.take.failure == String(localized: StartMemoError.notConfigured.localizedStringResource))
    }

    @Test("the control's intent asks for an unlock on the Lock Screen and targets the one destination")
    func controlIntentPolicy() {
      #expect(OpenRecorderIntent.authenticationPolicy == .requiresAuthentication)
      // The Siri / Shortcuts start is the other road in and stays as it was: no unlock demanded by the intent itself.
      #expect(StartMemoIntent.authenticationPolicy == .alwaysAllowed)
      #expect(OpenRecorderIntent().target == .recorder)
    }

    @Test("a cancelled control press never starts a recording")
    func cancelledPressStartsNothing() async throws {
      let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
      let activity = try #require(root.fakeLiveActivity)

      let press = Task { @MainActor in try await OpenRecorderIntent().perform() }
      press.cancel()
      await #expect(throws: CancellationError.self) { _ = try await press.value }

      #expect(activity.starts.isEmpty)
      #expect(root.take.state.phase == .idle)
    }

    @Test("waiting for the handler of a cold launch stops as soon as the press is cancelled")
    func coldLaunchWaitEndsOnCancellation() async {
      CaptureIntents.handler = nil
      let started = ContinuousClock.now
      let wait = Task { @MainActor in _ = try await CaptureIntents.readyHandler(timeout: .seconds(30)) }
      try? await Task.sleep(for: .milliseconds(100))
      wait.cancel()
      await #expect(throws: CancellationError.self) { try await wait.value }
      #expect(ContinuousClock.now - started < .seconds(5), "it did not run out the 30 s")
    }

    @Test("a control press with no handler throws appNotReady instead of doing nothing")
    func controlIntentWithoutHandler() async {
      CaptureIntents.handler = nil
      await #expect(throws: StartMemoError.self) { _ = try await OpenRecorderIntent().perform() }
    }

    @Test("a refused Shortcut start goes through the Shortcut entry points, never plain startMemo")
    func refusedShortcutStartUsesTheShortcutRoad() async {
      let handler = CountingHandler()
      handler.shortcutFailure = StartMemoError.backgroundStartRefused
      CaptureIntents.handler = handler
      defer { CaptureIntents.handler = nil }

      // Outside an AppIntent runtime the system cannot continue in the foreground, so the refusal is what comes out.
      await #expect(throws: StartMemoError.backgroundStartRefused) { _ = try await StartMemoIntent().perform() }
      #expect(handler.calls == ["startShortcut"])
    }

    @Test("performing the Transcribe intent records a transcribe take and requests its Live Activity")
    func transcribeIntentStartsATranscribeTake() async throws {
      let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
      let activity = try #require(root.fakeLiveActivity)

      _ = try await StartTranscribeIntent().perform()

      #expect(activity.starts.map(\.mode) == [.transcribe])
      #expect(StartTranscribeIntent.authenticationPolicy == StartMemoIntent.authenticationPolicy)
      #expect(StartTranscribeIntent.supportedModes == StartMemoIntent.supportedModes)
      _ = try await root.stopMemo()
    }

    @Test("Transcribe during a take is refused in words, and the take goes on as it was")
    func transcribeDuringATake() async throws {
      let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
      let activity = try #require(root.fakeLiveActivity)
      _ = try await StartMemoIntent().perform()

      await #expect(throws: StartMemoError.takeRunning) { _ = try await StartTranscribeIntent().perform() }

      #expect(activity.starts.map(\.mode) == [.hermes])
      #expect(activity.ends.isEmpty)
      #expect(root.take.failure == String(localized: StartMemoError.takeRunning.localizedStringResource))
      #expect(try await root.stopMemo() != nil, "the first take was still recording")
    }

    /// The app's state picks the start's order (the activity or the session first), and a test host is not reliably active.
    @Test(
      "Record during a transcript is refused, and during a Hermes take it joins that one",
      arguments: [true, false])
    func recordDuringATake(appActive: Bool) async throws {
      let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
      root.isAppActive = { appActive }
      let activity = try #require(root.fakeLiveActivity)
      _ = try await StartTranscribeIntent().perform()

      await #expect(throws: StartMemoError.takeRunning) { _ = try await StartMemoIntent().perform() }
      #expect(activity.starts.map(\.mode) == [.transcribe])
      #expect(try await root.stopMemo() != nil, "the transcript was still recording")

      _ = try await StartMemoIntent().perform()
      _ = try await StartMemoIntent().perform()
      #expect(activity.starts.map(\.mode) == [.transcribe, .hermes])
      _ = try await root.stopMemo()
    }

    @Test("Transcribe during a call is refused with the call's line")
    func transcribeDuringACall() async throws {
      let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
      await root.call.start()
      #expect(root.call.isActive)

      await #expect(throws: StartMemoError.callRunning) { _ = try await StartTranscribeIntent().perform() }

      await root.call.end()
      #expect(await waitForCondition { !root.call.isActive })
    }
  }
}

/// What Siri, Spotlight and the Shortcuts app read from the built app. `AppShortcut` does not expose its phrases, so the test
/// reads the metadata the build extracted and the compiled German phrases.
@Suite("App Shortcuts")
struct AppShortcutsTests {
  private struct Metadata: Decodable {
    struct Shortcut: Decodable {
      struct Phrase: Decodable { let key: String }
      // swiftlint:disable:previous nesting - the shape of the decoded payload
      let actionIdentifier: String
      let phraseTemplates: [Phrase]
    }
    let autoShortcuts: [Shortcut]
  }

  @Test("all five are registered, each phrase with the app's name and in German")
  @MainActor
  func phrases() throws {
    #expect(IrisShortcuts.appShortcuts.count == 5)

    let metadata = try #require(
      Bundle.main.url(forResource: "extract", withExtension: "actionsdata", subdirectory: "Metadata.appintents"))
    let shortcuts = try JSONDecoder().decode(Metadata.self, from: Data(contentsOf: metadata)).autoShortcuts
    #expect(
      Set(shortcuts.map(\.actionIdentifier)) == [
        "StartMemoIntent", "StartTranscribeIntent", "CallHermesIntent", "AskIrisIntent", "OpenConversationIntent",
      ])

    let strings = try #require(
      Bundle.main.url(forResource: "AppShortcuts", withExtension: "strings", subdirectory: nil, localization: "de"))
    let german = try #require(
      try PropertyListSerialization.propertyList(from: Data(contentsOf: strings), format: nil) as? [String: String])
    for shortcut in shortcuts {
      #expect(!shortcut.phraseTemplates.isEmpty, "\(shortcut.actionIdentifier) has an English phrase")
      for phrase in shortcut.phraseTemplates {
        #expect(phrase.key.contains("${applicationName}"), "\(phrase.key) names the app")
        let translated = try #require(german[phrase.key], "\(phrase.key) has a German phrase")
        #expect(translated.contains("${applicationName}") && translated != phrase.key)
      }
    }
  }
}

/// What the intents report to, in order.
@MainActor
private final class RecordingSink: IntentEventSink {
  private(set) var performed: [IntentRun] = []
  private(set) var finished: [(intent: String, error: String?)] = []

  func intentPerformed(_ run: IntentRun) { performed.append(run) }
  func intentFinished(intent: String, error: String?) { finished.append((intent, error)) }
  func intentRoad(intent: String, road: String) {}
}

/// What the intents call into, counting the calls.
@MainActor
private final class CountingHandler: CaptureIntentHandler {
  private(set) var calls: [String] = []
  var shortcutFailure: (any Error)?

  func startMemo() async throws { calls.append("start") }
  func startMemoFromShortcut() async throws {
    calls.append("startShortcut")
    if let shortcutFailure { throw shortcutFailure }
  }
  func startMemoFromShortcutInForeground() async throws { calls.append("startShortcutForeground") }
  func startTranscribeMemo() async throws { calls.append("startTranscribe") }
  func startTranscribeMemoFromShortcut() async throws {
    calls.append("startTranscribeShortcut")
    if let shortcutFailure { throw shortcutFailure }
  }
  func startTranscribeMemoFromShortcutInForeground() async throws { calls.append("startTranscribeShortcutForeground") }
  func endTake(memoID: String?) async throws { calls.append("end") }
  func toggleTakePause(memoID: String?) async { calls.append("pause") }
  func switchTakeInput() async throws { calls.append("switch") }
}

/// Wave 20 I1: every intent that reaches the app waits (bounded) for the composition root, like the control's `OpenRecorderIntent`.
extension CaptureHandlerSuites {
  @MainActor
  @Suite("Intents wait for the composition root")
  struct IntentReadyTests {
    private let intents: [(name: String, run: @MainActor () async throws -> Void, call: String)] = [
      ("StartMemoIntent", { _ = try await StartMemoIntent().perform() }, "startShortcut"),
      ("StartTranscribeIntent", { _ = try await StartTranscribeIntent().perform() }, "startTranscribeShortcut"),
      ("StopMemoIntent", { _ = try await StopMemoIntent().perform() }, "end"),
      ("PauseMemoIntent", { _ = try await PauseMemoIntent().perform() }, "pause"),
      ("SwitchInputIntent", { _ = try await SwitchInputIntent().perform() }, "switch"),
    ]

    @Test("a handler registered after the intent started is still used")
    func handlerArrivesLate() async throws {
      for intent in intents {
        CaptureIntents.handler = nil
        let handler = CountingHandler()
        let press = Task { @MainActor in try await intent.run() }
        try await Task.sleep(for: .milliseconds(150))
        CaptureIntents.handler = handler

        try await press.value
        #expect(handler.calls == [intent.call], "\(intent.name) ran against the handler that arrived")
      }
      CaptureIntents.handler = nil
    }

    @Test("with no handler they give up with appNotReady after the bound")
    func handlerNeverArrives() async {
      for intent in intents {
        CaptureIntents.handler = nil
        let started = ContinuousClock.now
        await #expect(throws: StartMemoError.appNotReady, "\(intent.name)") { try await intent.run() }
        #expect(ContinuousClock.now - started >= .seconds(2.5), "\(intent.name) waited for the root first")
      }
    }
  }

  @Test("a press that never finds the root is still logged, as performed and as failed")
  func unreadyPressIsLogged() async {
    let previous = IntentEvents.sink
    defer { IntentEvents.sink = previous }
    let sink = RecordingSink()
    IntentEvents.sink = sink
    CaptureIntents.handler = nil

    await #expect(throws: StartMemoError.appNotReady) { _ = try await StopMemoIntent().perform() }

    #expect(sink.performed.map(\.intent) == ["StopMemoIntent"])
    #expect(sink.performed.first?.handlerPresent == false)
    #expect(sink.finished.map(\.intent) == ["StopMemoIntent"])
    #expect(sink.finished.first?.error?.contains("appNotReady") == true)
  }
}

@MainActor
@Suite("Live Activity phases of a take")
struct TakeLiveActivityTests {
  let client = FakeAPIClient(now: { MemoFactory.now })

  /// A take of a few seconds, stopped; the Live Activity follows it.
  private func takeAndStop(
    _ rig: OutboxRig, _ activity: RecordingLiveActivity,
    request: TakeRequest = TakeRequest(mode: "auto", title: "Voice memo")
  ) async throws -> (TakeLiveActivityCoordinator, MemoID) {
    let coordinator = TakeLiveActivityCoordinator(activity: activity, stack: rig.stack, created: rig.created)
    let session = try await rig.stack.session()
    let id = try await session.start(request)
    await coordinator.begin(memoID: id, mode: .hermes, startedAt: MemoFactory.now)
    await rig.capture.recordWithoutClock(seconds: 3)
    _ = try await session.stop()
    return (coordinator, id)
  }

  @Test("recording, paused by an interruption, uploading, then processing; the server's pushes take over")
  func phases() async throws {
    let rig = OutboxRig(client: client)
    let activity = RecordingLiveActivity()
    let coordinator = TakeLiveActivityCoordinator(activity: activity, stack: rig.stack, created: rig.created)
    let session = try await rig.stack.session()
    let id = try await session.start(TakeRequest(mode: "auto", title: "Voice memo"))
    await coordinator.begin(memoID: id, mode: .hermes, startedAt: MemoFactory.now)

    await rig.capture.recordWithoutClock(seconds: 3)
    await rig.capture.interrupt()
    #expect(await waitForCondition { activity.phases.contains(.paused) })
    await rig.capture.endInterruption()
    await rig.capture.recordWithoutClock(seconds: 2)
    _ = try await session.stop()
    #expect(await rig.drain())
    await coordinator.finished()

    let phases = activity.phases
    #expect(phases.first == .recording)
    #expect(phases.contains(.paused) && phases.contains(.uploading))
    #expect(phases.last == .processing)
    #expect(activity.handedOver)
    #expect(!activity.ended)
    #expect(activity.memoCreatedCount == 1, "the push token is registered once the server has the memo")
    #expect(activity.starts.map(\.memoID) == [id.wireID])
  }

  @Test("a retryable failure keeps the activity on uploading; once the memo is sent it moves on")
  func retryableFailureDoesNotEndTheActivity() async throws {
    let rig = OutboxRig(client: client)
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .createMemo)
    let activity = RecordingLiveActivity()
    let (coordinator, _) = try await takeAndStop(rig, activity)

    // Offline: the item is failed with a retry coming. The follower must still be waiting.
    #expect(
      await waitForCondition {
        await rig.service.queuedItems().contains { if case .failed(let at, _) = $0.state { at != nil } else { false } }
      })
    try await Task.sleep(for: .milliseconds(100))
    #expect(activity.phases.last == .uploading)
    #expect(!activity.ended && !activity.handedOver)

    await rig.clock.advance(by: 2)
    #expect(await rig.drain())
    await coordinator.finished()
    #expect(activity.phases.last == .processing)
    #expect(activity.handedOver && !activity.ended)
    #expect(activity.memoCreatedCount == 1)
  }

  @Test("a stall ends the activity as failed, kept for a while")
  func stallEndsTheActivity() async throws {
    let rig = OutboxRig(client: client)
    let activity = RecordingLiveActivity()
    // An unknown thread is a 404: the server will say it again, so the item stalls.
    let (coordinator, _) = try await takeAndStop(
      rig, activity, request: TakeRequest(mode: "hermes", threadID: "gone", title: "Voice reply"))
    await coordinator.finished()

    let ends = activity.ends
    #expect(ends.count == 1)
    #expect(ends.first?.dismissal == .later)
    #expect(ends.first?.finalState?.phase == .failed)
    #expect(!activity.handedOver)
    #expect(!activity.phases.contains(.processing))
  }

  @Test("discarding the queued take ends the activity at once")
  func discardEndsTheActivity() async throws {
    let rig = OutboxRig(client: client)
    await client.enqueueFailure(.transport(.timedOut), for: .createMemo)
    let activity = RecordingLiveActivity()
    let (coordinator, id) = try await takeAndStop(rig, activity)
    #expect(await waitForCondition { await rig.service.queuedItems().first != nil })

    _ = await rig.service.discardQueued(id: id.wireID)
    await coordinator.finished()
    #expect(activity.ends == [.init(finalState: nil, dismissal: .immediate)])
    #expect(!activity.handedOver)
  }

  @Test("at launch the coordinator asks for the activities a client phase left behind to be ended")
  func orphansAreSwept() async {
    let rig = OutboxRig(client: client)
    let activity = RecordingLiveActivity()
    let coordinator = TakeLiveActivityCoordinator(activity: activity, stack: rig.stack, created: rig.created)
    await coordinator.endOrphans()
    #expect(activity.orphanSweeps == 1)
  }

  @Test("only the phases the device sets are client phases")
  func clientPhases() {
    #expect(LiveActivityPhase.allCases.filter(\.isClientPhase) == [.recording, .paused, .uploading])
  }
}

/// A store that cannot be read for its first `failures` loads (a file unreadable before the first unlock, say), then works.
private actor FlakyStore: OutboxStore {
  struct Unreadable: Error {}

  private var failures: Int
  private var record = OutboxRecord()
  private(set) var saves = 0

  init(failures: Int) {
    self.failures = failures
  }

  func load() throws -> OutboxRecord {
    if failures > 0 {
      failures -= 1
      throw Unreadable()
    }
    return record
  }

  func save(_ record: OutboxRecord) {
    self.record = record
    saves += 1
  }

  var items: [OutboxItem] { record.items }
}

@MainActor
@Suite("The queue that cannot be opened")
struct UnavailableQueueTests {
  let client = FakeAPIClient(now: { MemoFactory.now })

  private func submission(_ text: String = "hello") -> TextSubmission {
    TextSubmission(id: MemoID(), mode: .hermes, text: text, threadId: nil, startedAt: MemoFactory.now)
  }

  @Test("while the store cannot be read nothing is accepted, and nothing is queued into a throwaway list")
  func refusesInsteadOfQueueingInMemory() async {
    let store = FlakyStore(failures: 1)
    let rig = OutboxRig(client: client, store: store)

    #expect(await rig.service.submitText(submission()) == .refused)
    #expect(await client.calls.isEmpty, "the memo was not sent either: it stays with the caller")
    #expect(await store.saves == 0)
    #expect(await store.items.isEmpty)
    #expect(await rig.service.queuedItems().isEmpty)
  }

  @Test("the next call tries the real store again, and accepts writes once it opens")
  func retriesTheRealStore() async {
    let store = FlakyStore(failures: 2)
    let rig = OutboxRig(client: client, store: store)

    #expect(await rig.service.submitText(submission()) == .refused)
    await rig.service.resume()  // second attempt: still unreadable
    #expect(await rig.service.submitText(submission("third")) != .refused)
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)
    #expect(await rig.service.submitText(submission("offline")) == .queued)
    let stored = await store.items
    #expect(stored.map(\.title) == ["offline"], "the queue lives in the real store")
  }

  @Test("Settings says the outbox is closed, and clears it once it opens")
  func settingsShowsIt() async {
    let rig = OutboxRig(client: client, store: FlakyStore(failures: 1))
    let settings = SettingsModel(client: client, queue: rig.service)
    await settings.load()
    #expect(settings.queueUnavailable)
    await settings.load()
    #expect(!settings.queueUnavailable)
  }

  @Test("the composer keeps the text and says why when the outbox refused it")
  func composerKeepsTheText() async {
    let rig = OutboxRig(client: client, store: FlakyStore(failures: 1))
    let composer = ComposerModel(request: ComposerRequest(), outbox: rig.service, now: { MemoFactory.now })
    composer.text = "do not lose me"

    #expect(await composer.send() == nil)
    #expect(composer.failure != nil && composer.text == "do not lose me")
    #expect(await composer.send() != nil, "the retry finds the store open")
    #expect(composer.failure == nil)
  }

  @Test("a voice take cannot start while the outbox is closed")
  func voiceCannotStart() async {
    let rig = OutboxRig(client: client, store: FlakyStore(failures: 1))
    let voice = rig.voice()
    await #expect(throws: CaptureStackError.self) {
      try await voice.begin(VoiceReplyRequest(threadId: "t", mode: .hermes))
    }
  }
}

/// A store that cannot write (a full disk) until `heal()`.
private actor UnwritableStore: OutboxStore {
  struct DiskFull: Error {}

  private var isHealthy = false
  private var record = OutboxRecord()

  func heal() { isHealthy = true }
  func load() -> OutboxRecord { record }

  func save(_ record: OutboxRecord) throws {
    guard isHealthy else { throw DiskFull() }
    self.record = record
  }
}

/// A queue source that remembers what was asked of it.
private final class RecordingQueue: QueuedItemSource, @unchecked Sendable {
  // Invariant: only touched from the main actor in these tests.
  private(set) var discarded: [String] = []

  func queuedItems() async -> [QueuedItem] { [] }
  func isAvailable() async -> Bool { true }
  func changes() async -> AsyncStream<Void> { AsyncStream { $0.finish() } }
  func retry(id: String) async {}
  func discardQueued(id: String) async -> Bool {
    discarded.append(id)
    return true
  }
}

@MainActor
@Suite("Queue persistence and the Settings rows")
struct QueuePersistenceTests {
  let client = FakeAPIClient(now: { MemoFactory.now })

  private func submission(_ text: String = "keep me") -> TextSubmission {
    TextSubmission(id: MemoID(), mode: .hermes, text: text, threadId: nil, startedAt: MemoFactory.now)
  }

  @Test("a memo whose queue write failed is refused, not reported as queued, and the composer keeps the text")
  func failedWriteIsRefused() async {
    let store = UnwritableStore()
    let rig = OutboxRig(client: client, store: store)
    let composer = ComposerModel(request: ComposerRequest(), outbox: rig.service, now: { MemoFactory.now })
    composer.text = "do not lose me"

    #expect(await composer.send() == nil)
    #expect(composer.failure != nil && composer.text == "do not lose me")
    #expect(await rig.service.queuedItems().isEmpty)
    #expect(await client.calls.isEmpty)

    await store.heal()
    #expect(await composer.send() != nil, "the disk works again: the same text goes through")
  }

  @Test("a queue file this build cannot decode keeps the outbox closed and is left on disk as it was")
  func undecodableQueueStaysClosed() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "iris-undecodable-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "outbox.json")
    let original = Data(#"{"entries":[],"memos":[],"items":[{"kind":"from the future"}],"nextSequence":0}"#.utf8)
    try original.write(to: file)
    let rig = OutboxRig(client: client, store: JSONFileOutboxStore(fileURL: file))

    #expect(await rig.service.submitText(submission()) == .refused)
    #expect(await !rig.service.isAvailable())
    #expect(try Data(contentsOf: file) == original)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["outbox.json"])
  }

  @Test("a take that is still recording cannot be discarded from Settings")
  func recordingRowCannotBeDiscarded() async {
    let recording = QueuedItem(
      id: "r", kind: .voiceMemo, title: "Voice memo", queuedAt: MemoFactory.now, state: .recording)
    let failed = QueuedItem(
      id: "f", kind: .typedMemo, title: "Typed", queuedAt: MemoFactory.now, state: .failed(retryAt: nil, reason: nil))
    #expect(!recording.offersDiscard && failed.offersDiscard)
    var removal = QueuedItem(
      id: "d", kind: .removal, title: "Discarded memo", queuedAt: MemoFactory.now, state: .sending)
    #expect(!removal.offersDiscard, "a delete that is running is already discarded")
    removal.state = .failed(retryAt: MemoFactory.now, reason: nil)
    #expect(removal.offersDiscard, "one whose attempt failed can be stopped")

    let source = RecordingQueue()
    let model = SettingsModel(client: client, queue: source)
    await model.discard(recording)
    await model.discard(failed)
    #expect(source.discarded == ["f"], "the recorder is only stopped by the take's own controls")
  }
}
