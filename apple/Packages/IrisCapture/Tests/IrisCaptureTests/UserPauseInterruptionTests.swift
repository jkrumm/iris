import Foundation
import Testing

@testable import IrisCapture

/// A pause the user made stands when an interruption (a call, Siri) ends with a recommendation to resume: the take stays paused
/// until the user resumes it. The mark belongs to the take, so the next take is interrupted and resumed as usual.
struct UserPauseInterruptionTests {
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
      clock: harness.clock, reactivationDelay: 0, appActivity: fake.appActivity)
    return Rig(session: session, fake: fake, harness: harness, directory: directory)
  }

  private func finish(_ rig: Rig) async {
    await rig.session.shutdown()
    await rig.harness.outbox.shutdown()
    try? FileManager.default.removeItem(at: rig.directory)
  }

  private let request = TakeRequest(mode: "auto", title: "Voice memo")

  private func wait(_ phase: TakePhase, in session: CaptureSession) async throws {
    for _ in 0..<300 {
      if await session.current.phase == phase { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("the take never reached \(phase)")
  }

  @Test func anInterruptionThatEndsWithResumeLeavesAUserPausedTakePaused() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 3)
    await rig.session.pause()
    await rig.fake.session.deliver(.began)
    await rig.fake.session.deliver(.ended(shouldResume: true))
    try await Task.sleep(for: .milliseconds(80))

    #expect(await rig.session.current.phase == .paused)
    #expect(await rig.session.current.failure == nil)
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aRefusedResumeAfterAUserPauseDoesNotResumeWhenTheAppBecomesActive() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 3)
    await rig.session.pause()
    await rig.fake.appActivity.setActive(false)
    await rig.fake.session.deliver(.began)
    await rig.fake.session.failActivations(1, refused: true)
    await rig.fake.session.deliver(.ended(shouldResume: true))
    try await Task.sleep(for: .milliseconds(80))
    await rig.fake.appActivity.setActive(true)
    try await Task.sleep(for: .milliseconds(80))

    #expect(await rig.session.current.phase == .paused)
    #expect(await rig.session.current.failure == nil)
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aPauseThatLandsOnATakeAnInterruptionAlreadyPausedStandsWhenItEnds() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 3)
    await rig.fake.session.deliver(.began)
    try await wait(.paused, in: rig.session)
    await rig.session.pause()
    await rig.fake.session.deliver(.ended(shouldResume: true))
    try await Task.sleep(for: .milliseconds(80))

    #expect(await rig.session.current.phase == .paused)
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aPauseMadeWhileAResumeWaitsForTheAppStandsWhenItBecomesActive() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 3)
    await rig.fake.appActivity.setActive(false)
    await rig.fake.session.deliver(.began)
    await rig.fake.session.failActivations(1, refused: true)
    await rig.fake.session.deliver(.ended(shouldResume: true))
    try await Task.sleep(for: .milliseconds(80))
    await rig.session.pause()
    await rig.fake.appActivity.setActive(true)
    try await Task.sleep(for: .milliseconds(80))

    #expect(await rig.session.current.phase == .paused)
    #expect(await rig.session.current.failure == nil)
    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aUserResumeEndsThePauseSoALaterInterruptionResumesTheTake() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request)
    await rig.fake.record(seconds: 3)
    await rig.session.pause()
    await rig.session.resume()
    await rig.fake.session.deliver(.began)
    try await wait(.paused, in: rig.session)
    await rig.fake.session.deliver(.ended(shouldResume: true))
    try await wait(.recording, in: rig.session)

    await rig.session.cancel()
    await finish(rig)
  }

  @Test func aPausedTakeThatWasStoppedDoesNotHoldTheNextTakeInPause() async throws {
    let rig = try await makeRig()
    let first = try await rig.session.start(request)
    await rig.fake.record(seconds: 2)
    await rig.session.pause()
    let result = try #require(try await rig.session.stop())
    await rig.harness.outbox.settledInTime()
    #expect(result.memoID == first)

    let second = try await rig.session.start(request)
    await rig.fake.record(seconds: 2)
    await rig.fake.session.deliver(.began)
    try await wait(.paused, in: rig.session)
    await rig.fake.session.deliver(.ended(shouldResume: true))
    try await wait(.recording, in: rig.session)

    #expect(await rig.session.current.memoID == second)
    await rig.session.cancel()
    await finish(rig)
  }
}
