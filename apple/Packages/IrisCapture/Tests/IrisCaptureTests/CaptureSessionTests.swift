import Foundation
import Testing

@testable import IrisCapture

struct CaptureSessionTests {
  private struct Rig {
    let session: CaptureSession
    let fake: FakeCapture
    let harness: OutboxHarness
    let directory: URL
  }

  private func makeRig() async throws -> Rig {
    let directory = try temporaryDirectory()
    let harness = try await OutboxHarness()
    let fake = FakeCapture(directory: directory, clock: harness.clock)
    let session = CaptureSession(
      session: fake.session, routes: fake.routes, recorder: fake.recorder, outbox: harness.outbox,
      clock: harness.clock)
    return Rig(session: session, fake: fake, harness: harness, directory: directory)
  }

  private func finish(_ rig: Rig) async {
    await rig.session.shutdown()
    await rig.harness.outbox.shutdown()
    try? FileManager.default.removeItem(at: rig.directory)
  }

  private let request = TakeRequest(mode: "hermes", threadID: "thread-1", title: "Voice reply")

  @Test func aTakeCreatesTheMemoFirstThenUploadsItsSegmentsAndCompletes() async throws {
    let rig = try await makeRig()
    let id = try await rig.session.start(request)
    #expect(await rig.session.current.phase == .recording)
    await rig.fake.record(seconds: 12)
    let result = try #require(try await rig.session.stop())
    await rig.harness.outbox.settledInTime()

    #expect(result.memoID == id)
    #expect(result.segmentCount == 2)
    let created = try #require(await rig.harness.uploader.created.first)
    #expect(created.memoID == id)
    #expect(created.kind == .voice)
    #expect(created.mode == "hermes")
    #expect(created.threadID == "thread-1")
    let log = await rig.harness.uploader.log
    #expect(log.first == "create")
    #expect(log.last == "complete")
    #expect(await rig.harness.uploader.completed == [.init(memoID: id, segmentCount: 2)])
    #expect(await rig.harness.outbox.queue().isEmpty)
    #expect(await rig.session.current == .idle)
    await finish(rig)
  }

  private func paused(_ session: CaptureSession, where matches: (TakePause) -> Bool) async throws -> Bool {
    for _ in 0..<300 {
      if let pause = await session.current.pause, matches(pause) { return true }
      try await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  @Test func anInterruptedTakeIsPausedByTheSystemUntilItRecordsAgain() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    #expect(await rig.session.current.pause == nil)
    let since = await rig.harness.clock.now()
    await rig.fake.session.deliver(.began)
    try #require(try await paused(rig.session) { $0 == .system(since: since) })

    await rig.session.resume()
    #expect(await rig.session.current.phase == .recording)
    #expect(await rig.session.current.pause == nil)
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aPauseOfTheUserIsTheUsersAlsoOverOneOfTheSystem() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.session.pause()
    #expect(await rig.session.current.pause == .user)
    await rig.session.resume()
    #expect(await rig.session.current.pause == nil)

    await rig.fake.session.deliver(.began)
    try #require(try await paused(rig.session) { $0 != .user })
    await rig.session.pause()
    #expect(await rig.session.current.pause == .user)
    await rig.session.cancel()
    #expect(await rig.session.current == .idle)
    await finish(rig)
  }

  @Test func aResumeTheSystemRefusesTurnsTheUsersPauseIntoTheSystems() async throws {
    let directory = try temporaryDirectory()
    let harness = try await OutboxHarness()
    let fake = FakeCapture(directory: directory, clock: harness.clock)
    let session = CaptureSession(
      session: fake.session, routes: fake.routes, recorder: fake.recorder, outbox: harness.outbox,
      clock: harness.clock, reactivationDelay: 0, appActivity: fake.appActivity)
    let rig = Rig(session: session, fake: fake, harness: harness, directory: directory)
    try await session.start(request)
    await fake.record(seconds: 5)
    await session.pause()
    await fake.appActivity.setActive(false)
    await fake.session.failActivations(100, refused: true)

    await session.resume()
    #expect(await session.current.phase == .paused)
    #expect(await session.current.pause == .system(since: harness.clock.now()))

    try await session.stop()
    #expect(await session.current.pause == nil)
    await finish(rig)
  }

  @Test func aFailedCreateWhileRecordingShowsInTheQueueAndIsRetriedAfterTheStop() async throws {
    let rig = try await makeRig()
    await rig.harness.uploader.failNextCreates(1)
    try await rig.session.start(request)
    // Frames straight into the recorder (the clock stays put): 10 s close the first segment, so the memo is created.
    await rig.fake.recorder.feed(frames: 10 * SegmentRotationPolicy().sampleRate)
    // The segment travels recorder -> event pump -> outbox: poll (bounded) until the create has failed.
    var create: OutboxState?
    for _ in 0..<200 {
      guard await rig.harness.outbox.settledInTime() else { break }
      create = await rig.harness.outbox.items().first?.create
      if case .failed? = create { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    guard case .failed(let retryAt)? = create else {
      Issue.record("expected a failed create, got \(String(describing: create))")
      await finish(rig)
      return
    }
    #expect(retryAt > (await rig.harness.clock.now()))
    // The row stays a recording one while the take runs: Settings must not offer Retry or Discard on a live take.
    #expect(await rig.harness.outbox.queue().first?.status == .recording)

    await rig.fake.record(seconds: 1)
    try await rig.session.stop()
    if case .failed(let at?, _)? = await rig.harness.outbox.queue().first?.status {
      #expect(at > (await rig.harness.clock.now()), "after the stop the failure shows, with its retry time")
    } else {
      Issue.record("expected the failed create to show once the take is over")
    }
    await rig.harness.clock.advance(by: 30)
    // The retry timer is a task: poll (bounded) until the memo has gone through.
    for _ in 0..<200 {
      guard await rig.harness.outbox.settledInTime() else { break }
      if await rig.harness.uploader.completed.count == 1 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await rig.harness.uploader.completed.count == 1)
    #expect(await rig.harness.outbox.queue().isEmpty)
    await finish(rig)
  }

  @Test func aTakeCancelledBeforeItsFirstSegmentNeverReachesTheServer() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 4)
    await rig.session.cancel()
    await rig.harness.outbox.settledInTime()

    #expect(await rig.harness.uploader.createAttempts == 0)
    #expect(await rig.harness.outbox.queue().isEmpty)
    await finish(rig)
  }

  @Test func aRecorderFailureBeforeAnySegmentMakesStopThrowInsteadOfDroppingTheTakeSilently() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.recorder.fail(reason: "segment write failed")

    await #expect(throws: CaptureError.recordingFailed("segment write failed")) { try await rig.session.stop() }
    await rig.harness.outbox.settledInTime()
    #expect(await rig.harness.outbox.queue().isEmpty)
    #expect(await rig.session.current == .idle)
    await finish(rig)
  }

  @Test func aRecorderWhoseStopThrowsKeepsTheClosedSegments() async throws {
    let rig = try await makeRig()
    let id = try await rig.session.start(request)
    await rig.fake.record(seconds: 22)  // two closed segments, 2 s in the open one
    // The pump has queued both before the stop: the upload of the second one says so.
    for _ in 0..<200 {
      guard await rig.harness.outbox.settledInTime() else { break }
      if await rig.harness.uploader.log.count >= 3 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    await rig.fake.recorder.failNextStop(reason: "writer gone")

    let result = try #require(try await rig.session.stop())
    #expect(result.memoID == id)
    #expect(result.segmentCount == 2)
    #expect(result.failure != nil)
    await rig.harness.outbox.settledInTime()
    #expect(await rig.harness.outbox.queue().map(\.id) == [id], "kept, not discarded")

    // No `stopped` comes: the grace period finishes the memo with what closed.
    for _ in 0..<200 {
      await rig.harness.clock.advance(by: 11)
      if await !rig.harness.uploader.completed.isEmpty { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await rig.harness.uploader.completed == [.init(memoID: id, segmentCount: 2)])
    await finish(rig)
  }

  @Test func aRecorderFailureShowsInTheTakeStateAndKeepsWhatWasCaptured() async throws {
    let rig = try await makeRig()
    let id = try await rig.session.start(request)
    await rig.fake.record(seconds: 12)  // one closed segment, 2 s in the open one
    await rig.fake.recorder.fail(reason: "segment write failed")

    var state = await rig.session.current
    for _ in 0..<200 where state.phase != .failed {
      try await Task.sleep(for: .milliseconds(10))
      state = await rig.session.current
    }
    #expect(state.phase == .failed)
    #expect(state.failure == "segment write failed")

    let result = try #require(try await rig.session.stop())
    await rig.harness.outbox.settledInTime()
    #expect(result.memoID == id)
    #expect(result.segmentCount >= 1)
    #expect(result.failure == "segment write failed")
    #expect(await rig.harness.uploader.completed.map(\.memoID) == [id])
    #expect(await rig.session.current == .idle)
    await finish(rig)
  }

  @Test func aFailedTakeCanBeCancelled() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 12)
    await rig.fake.recorder.fail(reason: "engine restart failed")
    var phase = await rig.session.current.phase
    for _ in 0..<200 where phase != .failed {
      try await Task.sleep(for: .milliseconds(10))
      phase = await rig.session.current.phase
    }
    #expect(phase == .failed)

    await rig.session.cancel()
    await rig.harness.outbox.settledInTime()
    #expect(await rig.session.current == .idle)
    #expect(await rig.harness.outbox.queue().isEmpty)
    // The failed take was already finished on its own (nothing is lost to a stop that never comes); the outbox only drops what it
    // still holds, a memo the server has completed stays there.
    await finish(rig)
  }

  @Test func aRecorderFailureDuringAPauseIsNotOverwrittenByThePause() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let harness = try await OutboxHarness()
    let recorder = PauseGatedRecorder()
    let fake = FakeCapture(directory: directory, clock: harness.clock)
    let session = CaptureSession(
      session: fake.session, routes: fake.routes, recorder: recorder, outbox: harness.outbox, clock: harness.clock)
    try await session.start(request)

    let pausing = Task { await session.pause() }
    try #require(await waitUntil { await recorder.isPausing })
    await recorder.fail("segment write failed")  // the recorder fails while the pause is still in flight
    var phase = await session.current.phase
    for _ in 0..<200 where phase != .failed {
      try await Task.sleep(for: .milliseconds(10))
      phase = await session.current.phase
    }
    #expect(phase == .failed)

    await recorder.releasePause()
    try await inTime { await pausing.value }
    #expect(await session.current.phase == .failed, "the pause finds the take failed and leaves it so")
    await #expect(throws: CaptureError.recordingFailed("segment write failed")) { try await session.stop() }
    await session.shutdown()
    await harness.outbox.shutdown()
  }

  @Test func aRecorderFailureWhileTheTakeIsStartingIsNotLost() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let harness = try await OutboxHarness()
    let recorder = PauseGatedRecorder(failsOnStart: "engine restart failed")
    let fake = FakeCapture(directory: directory, clock: harness.clock)
    let session = CaptureSession(
      session: fake.session, routes: fake.routes, recorder: recorder, outbox: harness.outbox, clock: harness.clock)
    try await session.start(request)

    var phase = await session.current.phase
    for _ in 0..<200 where phase != .failed {
      try await Task.sleep(for: .milliseconds(10))
      phase = await session.current.phase
    }
    #expect(phase == .failed, "a failure that came in during the start shows once the take is up")
    await #expect(throws: CaptureError.recordingFailed("engine restart failed")) { try await session.stop() }
    await session.shutdown()
    await harness.outbox.shutdown()
  }

  @Test func aSecondStartWhileRecordingIsRejected() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await #expect(throws: CaptureError.alreadyRecording) { try await rig.session.start(request) }
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func stopWithoutATakeThrows() async throws {
    let rig = try await makeRig()
    await #expect(throws: CaptureError.notRecording) { try await rig.session.stop() }
    await finish(rig)
  }

  @Test func aTakeThatNeverHeardAnythingIsDropped() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    let result = try await rig.session.stop()
    await rig.harness.outbox.settledInTime()

    #expect(result == nil)
    #expect(await rig.harness.outbox.queue().isEmpty)
    await finish(rig)
  }

  @Test func cancelNamesTheMemoItDiscardedAndNothingWhenThereWasNone() async throws {
    let rig = try await makeRig()
    #expect(await rig.session.cancel() == nil, "no take, nothing discarded")
    let id = try await rig.session.start(request)
    #expect(await rig.session.cancel() == id)
    #expect(await rig.session.cancel() == nil, "the take is already gone")
    await finish(rig)
  }

  @Test func cancelSendsNothingAndDeletesTheFiles() async throws {
    let rig = try await makeRig()
    await rig.harness.uploader.hold()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 11)  // one closed segment
    await rig.session.cancel()
    await rig.harness.uploader.releaseAll()
    await rig.harness.outbox.settledInTime()

    #expect(await rig.harness.outbox.queue().isEmpty)
    #expect(await rig.harness.uploader.completed.isEmpty)
    #expect(await rig.session.current == .idle)
    let files = try FileManager.default.contentsOfDirectory(atPath: rig.directory.path).filter { $0.hasSuffix(".m4a") }
    #expect(files.isEmpty)
    await finish(rig)
  }

  @Test func anInterruptionPausesTheTakeAndResumeContinuesIt() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 2)
    await rig.fake.interrupt()
    try await waitForPhase(.paused, in: rig.session)
    await rig.fake.record(seconds: 3)  // dropped while paused
    await rig.fake.endInterruption(shouldResume: true)
    try await waitForPhase(.recording, in: rig.session)
    await rig.fake.record(seconds: 4)
    let result = try await rig.session.stop()
    await rig.harness.outbox.settledInTime()

    #expect(result?.segmentCount == 2, "the interruption closed segment 0 (2 s); the rest is segment 1 (4 s)")
    #expect(await rig.harness.uploader.uploaded.count == 2)
    await finish(rig)
  }

  @Test func aPictureAddedWhileTheTakeRecordsDoesNotTouchTheRecording() async throws {
    // The photo picker runs out of process and the paste is instant: neither touches the audio session, so the take records on.
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 2)
    let memoID = try #require(await rig.session.current.memoID)
    let file = rig.directory.appending(path: "\(memoID.uuidString)-img-picker.jpg")
    try Data("jpeg".utf8).write(to: file)
    #expect(await rig.harness.outbox.addImage(memoID: memoID, fileURL: file, byteCount: 4) != nil)
    #expect(await rig.session.current.phase == .recording)
    await rig.fake.record(seconds: 2)
    let result = try await rig.session.stop()
    await rig.harness.outbox.settledInTime()

    #expect(result?.segmentCount == 1, "one segment: nothing rotated or paused")
    #expect(await rig.harness.uploader.completedImages == [["iris-image:0-1"]])
    await finish(rig)
  }

  @Test func theCameraInterruptsARecordingTakeAndTheTakeResumesWithItsPicture() async throws {
    // The system camera takes the audio session while it is up: the take pauses on the interruption, a picture arrives meanwhile and
    // goes into the outbox, and when the camera closes the session says it may resume and the take records on. The pictures and the
    // take are completed together.
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 2)
    await rig.fake.interrupt()  // the camera opens
    try await waitForPhase(.paused, in: rig.session)
    let memoID = try #require(await rig.session.current.memoID)
    let file = rig.directory.appending(path: "\(memoID.uuidString)-img-camera.jpg")
    try Data("jpeg".utf8).write(to: file)
    #expect(await rig.harness.outbox.addImage(memoID: memoID, fileURL: file, byteCount: 4) != nil)
    await rig.fake.endInterruption(shouldResume: true)  // the camera closes
    try await waitForPhase(.recording, in: rig.session)
    await rig.fake.record(seconds: 4)
    let result = try await rig.session.stop()
    await rig.harness.outbox.settledInTime()

    #expect(result?.segmentCount == 2, "the interruption closed segment 0; the rest is segment 1")
    #expect(await rig.harness.uploader.completedImages == [["iris-image:0-1"]], "the take completes with the picture")
    #expect(await rig.harness.uploader.uploaded.count == 2)
    await finish(rig)
  }

  @Test func aUserResumeReactivatesTheSessionBeforeTheRecorderRestarts() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 2)
    await rig.session.pause()
    let before = await rig.fake.session.activationCount
    await rig.session.resume()
    #expect(await rig.fake.session.activationCount == before + 1)
    #expect(await rig.session.current.phase == .recording)
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aUserResumeThatTheRecorderCannotCarryOutFailsTheTakeAndKeepsWhatWasCaptured() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 2)
    await rig.session.pause()
    await rig.fake.recorder.failNextResume(reason: "engine resume failed")
    await rig.session.resume()
    try await waitForPhase(.failed, in: rig.session)
    #expect(await rig.session.current.failure == "engine resume failed")
    let result = try #require(try await rig.session.stop())
    await rig.harness.outbox.settledInTime()
    #expect(result.segmentCount == 1, "the segment closed by the pause is kept")
    #expect(result.failure == "engine resume failed")
    await finish(rig)
  }

  @Test func anInterruptionThatDoesNotRecommendResumingKeepsTheTakePaused() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 2)
    await rig.fake.interrupt()
    try await waitForPhase(.paused, in: rig.session)
    await rig.fake.endInterruption(shouldResume: false)
    try await Task.sleep(for: .milliseconds(50))
    #expect(await rig.session.current.phase == .paused)

    await rig.session.resume()
    #expect(await rig.session.current.phase == .recording)
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aVoiceReplyResumesAfterAnInterruptionThatDoesNotRecommendIt() async throws {
    let rig = try await makeRig()
    try await rig.session.start(
      TakeRequest(mode: "hermes", threadID: "thread-1", holdToTalk: true, title: "Voice reply"))
    await rig.fake.record(seconds: 2)
    await rig.fake.interrupt()
    try await waitForPhase(.paused, in: rig.session)
    await rig.fake.endInterruption(shouldResume: false)
    try await waitForPhase(.recording, in: rig.session)
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func switchingTheMicrophoneRollsTheSegmentAndUpdatesTheInputName() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    #expect(await rig.session.current.inputName == FakeRouteManager.builtInMic.name)
    await rig.fake.record(seconds: 2)
    try await rig.session.switchInput(to: FakeRouteManager.headsetMic.uid)
    #expect(await rig.session.current.inputName == FakeRouteManager.headsetMic.name)
    await rig.fake.record(seconds: 2)
    let result = try await rig.session.stop()
    #expect(result?.segmentCount == 2)
    await finish(rig)
  }

  @Test func aRouteRuleSelectsTheInputAtStart() async throws {
    let rig = try await makeRig()
    let route = await rig.fake.routes.currentRoute()
    await rig.fake.routes.setRule(fingerprint: route.fingerprint, preferredPortUID: FakeRouteManager.headsetMic.uid)
    try await rig.session.start(request)
    #expect(await rig.session.current.inputName == FakeRouteManager.headsetMic.name)
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aRouteRuleThatAppliesMidTakeRollsTheSegmentSoOneFileHasOneInput() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 3)
    let route = await rig.fake.routes.currentRoute()
    await rig.fake.routes.setRule(fingerprint: route.fingerprint, preferredPortUID: FakeRouteManager.headsetMic.uid)
    await rig.fake.routes.setAvailable(
      inputs: route.availableInputs, outputUIDs: route.outputUIDs, reason: .deviceAppeared)

    var entries = 0
    for _ in 0..<200 where entries == 0 {
      try await Task.sleep(for: .milliseconds(10))
      entries = await rig.harness.outbox.entries().count
    }
    #expect(entries == 1, "the 3 s on the built-in mic closed as their own segment when the input changed")
    #expect(await rig.fake.routes.currentRoute().currentInput == FakeRouteManager.headsetMic)
    #expect(await rig.session.current.inputName == FakeRouteManager.headsetMic.name)
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aRouteChangeAfterTheTakeHasEndedDoesNotTouchTheInput() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 2)
    _ = try await rig.session.stop()
    let route = await rig.fake.routes.currentRoute()
    await rig.fake.routes.setRule(fingerprint: route.fingerprint, preferredPortUID: FakeRouteManager.headsetMic.uid)
    await rig.fake.routes.setAvailable(
      inputs: route.availableInputs, outputUIDs: route.outputUIDs, reason: .deviceAppeared)

    try await Task.sleep(for: .milliseconds(200))
    #expect(await rig.fake.routes.currentRoute().currentInput == FakeRouteManager.builtInMic)
    await finish(rig)
  }

  @Test(.timeLimit(.minutes(1))) func updatesStartWithTheCurrentStateAndFollowThePhases() async throws {
    let rig = try await makeRig()
    var iterator = await rig.session.updates().makeAsyncIterator()
    #expect(await iterator.next() == .idle)
    try await rig.session.start(request)
    var last: TakeState?
    while let state = await iterator.next() {
      last = state
      if state.phase == .recording, state.inputName != nil { break }
    }
    #expect(last?.phase == .recording)
    #expect(last?.request == request)
    await rig.session.cancel()
    await finish(rig)
  }

  /// Bounded poll: an interruption event travels through a stream, so the phase changes a moment later.
  private func waitForPhase(_ phase: TakePhase, in session: CaptureSession) async throws {
    for _ in 0..<200 {
      if await session.current.phase == phase { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("the take never reached \(phase)")
  }
}

/// A recorder whose `pause` waits for the test, and which can fail on demand or right after it starts. Stopping it twice
/// throws, as the real one does.
actor PauseGatedRecorder: SegmentRecorder {
  nonisolated let events: AsyncStream<CaptureEvent>
  nonisolated let levels: AsyncStream<Float>
  private let eventContinuation: AsyncStream<CaptureEvent>.Continuation
  private let failsOnStart: String?
  private var memoID: MemoID?
  private var pauseGate: CheckedContinuation<Void, Never>?
  private(set) var isPausing = false

  init(failsOnStart: String? = nil) {
    self.failsOnStart = failsOnStart
    (events, eventContinuation) = AsyncStream.makeStream(of: CaptureEvent.self)
    levels = AsyncStream { $0.finish() }
  }

  func start(memoID: MemoID) async throws {
    self.memoID = memoID
    eventContinuation.yield(.started(memoID))
    guard let failsOnStart else { return }
    eventContinuation.yield(.failed(reason: failsOnStart))
    // The session's event pump sees the failure while the start is still in flight.
    try? await Task.sleep(for: .milliseconds(80))
  }

  func stop() throws {
    guard let memoID else { throw CaptureError.notRecording }
    eventContinuation.yield(.stopped(memoID, segmentCount: 0))
    self.memoID = nil
  }

  func fail(_ reason: String) { eventContinuation.yield(.failed(reason: reason)) }
  func rotate(for reason: RotationReason) {}
  func resume() {}

  func pause() async {
    isPausing = true
    await withCheckedContinuation { pauseGate = $0 }
  }

  func releasePause() {
    pauseGate?.resume()
    pauseGate = nil
  }
}
