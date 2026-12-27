import Foundation
import Testing

@testable import IrisCapture

struct CaptureEventsTests {
  private struct Rig {
    let session: CaptureSession
    let fake: FakeCapture
    let harness: OutboxHarness
    let events: RecordingCaptureEvents
    let directory: URL
  }

  private func makeRig() async throws -> Rig {
    let directory = try temporaryDirectory()
    let harness = try await OutboxHarness()
    let fake = FakeCapture(directory: directory, clock: harness.clock)
    let events = RecordingCaptureEvents()
    let session = CaptureSession(
      session: fake.session, routes: fake.routes, recorder: fake.recorder, outbox: harness.outbox,
      clock: harness.clock, events: events)
    return Rig(session: session, fake: fake, harness: harness, events: events, directory: directory)
  }

  private func finish(_ rig: Rig) async {
    await rig.session.shutdown()
    await rig.harness.outbox.shutdown()
    try? FileManager.default.removeItem(at: rig.directory)
  }

  private func waitForPhase(_ phase: TakePhase, in session: CaptureSession) async throws {
    for _ in 0..<200 {
      if await session.current.phase == phase { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("never reached \(phase)")
  }

  private let request = TakeRequest(mode: "auto", title: "Voice memo")

  @Test func aTakeIsATimelineOfPhasesSegmentsAndAStopForItsMemo() async throws {
    let rig = try await makeRig()
    let id = try await rig.session.start(request)
    await rig.fake.record(seconds: 12)
    _ = try await rig.session.stop()
    await rig.harness.outbox.settledInTime()

    let phases = rig.events.entries(named: "take.phase")
    #expect(phases.map { $0.attributes["phase"] } == ["starting", "recording", "stopping", "stopped"])
    #expect(phases.allSatisfy { $0.memoID == id })
    #expect(phases.dropFirst().first?.attributes["mode"] == "auto")

    let segments = rig.events.entries(named: "capture.segment.closed")
    #expect(segments.map { $0.attributes["index"] } == [0, 1])
    #expect(segments.map { $0.attributes["reason"] } == ["rotate", "stop"])
    #expect(segments.allSatisfy { $0.memoID == id && $0.attributes["closed_ok"] == true })
    await finish(rig)
  }

  @Test func aPhaseThatDoesNotChangeIsNotReportedAgain() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 1)
    await rig.session.cancel()

    let phases = rig.events.entries(named: "take.phase").map { $0.attributes["phase"] }
    #expect(phases == ["starting", "recording", "stopping", "stopped"])
    await finish(rig)
  }

  @Test func anInterruptionIsPausedThenAResumeWithItsResultAndTheGapBetween() async throws {
    let rig = try await makeRig()
    let id = try await rig.session.start(request)
    await rig.fake.record(seconds: 2)
    await rig.fake.interrupt()
    try await waitForPhase(.paused, in: rig.session)
    await rig.harness.clock.advance(by: 4)
    await rig.fake.endInterruption(shouldResume: true)
    try await waitForPhase(.recording, in: rig.session)
    await rig.session.cancel()

    let gap = try #require(rig.events.entries(named: "capture.gap").first)
    #expect(gap.memoID == id)
    #expect(gap.attributes["reason"] == "interruption")
    #expect(gap.attributes["ms"] == 4000)
    #expect(gap.attributes["frames_lost"] == 64_000, "4 s at the 16 kHz capture rate")
    let resume = rig.events.entries(named: "audio.interruption").first { $0.attributes["type"] == "resume" }
    #expect(resume?.attributes["resume.result"] == "ok")
    await finish(rig)
  }

  @Test func anInterruptionThatDoesNotRecommendResumingSaysSoInsteadOfLeavingSilence() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.interrupt()
    try await waitForPhase(.paused, in: rig.session)
    await rig.fake.endInterruption(shouldResume: false)
    try await Task.sleep(for: .milliseconds(50))

    let skipped = try #require(rig.events.entries(named: "audio.interruption").first)
    #expect(skipped.attributes["type"] == "resume_skipped")
    #expect(skipped.attributes["should_resume"] == false)
    #expect(rig.events.entries(named: "capture.gap").isEmpty, "still paused: the gap is open")
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aUserPauseIsAGapWithItsOwnReason() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.session.pause()
    await rig.harness.clock.advance(by: 1.5)
    await rig.session.resume()

    let gap = try #require(rig.events.entries(named: "capture.gap").first)
    #expect(gap.attributes["reason"] == "pause")
    #expect(gap.attributes["ms"] == 1500)
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aRefusedStartStillLeavesAnErrorRecord() async throws {
    let rig = try await makeRig()
    await rig.fake.session.failActivations(1, refused: true)
    await #expect(throws: CaptureError.self) { try await rig.session.start(request) }

    let record = try #require(rig.events.entries(named: "capture.session.error").first)
    #expect(record.error)
    #expect(record.memoID != nil)
    #expect(record.attributes["call"] == "take.start")
    #expect(record.attributes["error.code"] == 560_557_684)
    #expect(record.attributes["error.fourcc"] == "!int")
    await finish(rig)
  }

  @Test(arguments: [
    ("setActive", 560_557_684, false), ("setActive", 561_145_187, false), ("setActive", -50, true),
    ("engine.start", 561_145_187, true),
  ])
  func onlyARefusedActivationIsNotAnError(call: String, code: Int, isError: Bool) throws {
    let events = RecordingCaptureEvents()
    events.sessionError(call: call, error: NSError(domain: NSOSStatusErrorDomain, code: code))

    let record = try #require(events.entries(named: "capture.session.error").first)
    #expect(record.error == isError)
  }

  @Test func aRecorderFailureIsAnErrorLevelPhase() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 1)
    await rig.fake.recorder.fail(reason: "segment write failed")
    try await waitForPhase(.failed, in: rig.session)

    let failed = try #require(rig.events.entries(named: "take.phase").first { $0.attributes["phase"] == "failed" })
    #expect(failed.error)
    #expect(failed.attributes["failure"] == "segment write failed")
    await rig.session.cancel()
    await finish(rig)
  }
}

extension CaptureEventsTests {
  @Test func aDiscardedTakeSaysSoAndItsClosedSegmentsAreNotAMissingUpload() async throws {
    let rig = try await makeRig()
    let id = try await rig.session.start(request)
    await rig.fake.record(seconds: 12)
    _ = await rig.session.cancel()
    for _ in 0..<100 where rig.events.entries(named: "capture.segment.closed").count < 2 {
      try await Task.sleep(for: .milliseconds(10))
    }

    let discarded = try #require(rig.events.entries(named: "take.discarded").first)
    #expect(discarded.memoID == id)
    // The first segment's event may be handled before or after the cancel (the pump runs on its own task); the one the
    // cancel itself closes is always discarded.
    let dispositions = rig.events.entries(named: "capture.segment.closed").compactMap { $0.attributes["disposition"] }
    #expect(dispositions.count == 2)
    #expect(dispositions.last == "discarded")
    #expect(dispositions.allSatisfy { $0 == "queued" || $0 == "discarded" })
    await finish(rig)
  }
}

struct PortLabelTests {
  @Test func aPersonalDeviceNameNeverLeavesTheLabel() {
    let label = PortLabel.describe(type: "BluetoothHFP", name: "Johannes's AirPods Pro")
    #expect(label.hasPrefix("BluetoothHFP:"))
    #expect(!label.contains("Johannes") && !label.contains("AirPods"))
    #expect(
      label == PortLabel.describe(type: "BluetoothHFP", name: "Johannes's AirPods Pro"),
      "stable, so two events can be compared")
    #expect(label != PortLabel.describe(type: "BluetoothHFP", name: "Anna's AirPods"))
  }

  @Test func theBuiltInPortsKeepTheirGenericProductNames() {
    #expect(
      PortLabel.describe(type: "MicrophoneBuiltIn", name: "iPhone Microphone") == "MicrophoneBuiltIn:iPhone Microphone")
    #expect(PortLabel.name("Speaker") == "Speaker")
    #expect(PortLabel.name("Johannes's iPhone Microphone") != "Johannes's iPhone Microphone")
  }
}

struct FourCCTests {
  @Test(arguments: [
    (561_145_187, "!rec"), (560_557_684, "!int"), (561_015_905, "!pla"), (561_017_449, "!pri"),
  ])
  func decodesTheCodesTheAudioFrameworksDocument(code: Int, text: String) {
    #expect(FourCC.string(from: code) == text)
  }

  @Test(arguments: [0, -50, 7, 1_000_000_000_000])
  func aCodeThatIsNotFourPrintableCharactersHasNoSpelling(code: Int) {
    #expect(FourCC.string(from: code) == nil)
  }

  @Test func errorDetailCarriesDomainCodeAndSpelling() {
    let error = NSError(domain: NSOSStatusErrorDomain, code: 561_145_187)
    let attributes = CaptureErrorDetail.attributes(of: error)
    #expect(attributes["error.domain"] == .string(NSOSStatusErrorDomain))
    #expect(attributes["error.code"] == 561_145_187)
    #expect(attributes["error.fourcc"] == "!rec")
  }
}

struct LevelReporterTests {
  @Test func aSteadyLevelIsReportedAboutEveryFiveSeconds() {
    var reporter = LevelReporter(sampleRate: 16_000)
    var reports = 0
    // 4096-frame buffers for about 10 s of audio: 39 buffers.
    for _ in 0..<39 where reporter.add([Float](repeating: 0.1, count: 4096)) != nil { reports += 1 }
    #expect(reports >= 1 && reports <= 3, "ten seconds of a steady room are at most three records, not twenty")
  }

  @Test func theFirstMeasurementIsReportedAndTheNextSteadyOnesAreNot() {
    var reporter = LevelReporter(sampleRate: 100)
    let steady = [Float](repeating: 0.1, count: 50)
    #expect(reporter.add(steady) != nil)
    for _ in 0..<9 { #expect(reporter.add(steady) == nil) }
    #expect(reporter.add(steady) != nil, "five seconds after the last report")
  }

  @Test func aClearChangeIsReportedAtOnce() throws {
    var reporter = LevelReporter(sampleRate: 100)
    #expect(reporter.add([Float](repeating: 0.01, count: 50)) != nil)
    #expect(reporter.add([Float](repeating: 0.012, count: 50)) == nil, "1.6 dB is no change")
    let reported = reporter.add([Float](repeating: 0.3, count: 50))
    let loud = try #require(reported)
    #expect(loud.rmsDecibels > -12)
    #expect(reporter.add([Float](repeating: 0.3, count: 50)) == nil)
  }

  @Test func rmsAndPeakAreInDecibelsFullScale() throws {
    var reporter = LevelReporter(sampleRate: 100)
    let samples: [Float] = (0..<50).map { $0 == 0 ? 0.5 : 0.1 }
    let reported = reporter.add(samples)
    let level = try #require(reported)
    #expect(level.peakDecibels == -6.0)
    #expect(abs(level.rmsDecibels - -18.3) < 0.1)
  }

  @Test func silenceIsTheFloorNotMinusInfinity() throws {
    var reporter = LevelReporter(sampleRate: 100)
    let reported = reporter.add([Float](repeating: 0, count: 50))
    let level = try #require(reported)
    #expect(level.rmsDecibels == -120)
    #expect(level.peakDecibels == -120)
  }
}
