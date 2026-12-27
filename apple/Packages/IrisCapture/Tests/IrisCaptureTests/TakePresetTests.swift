import Foundation
import Testing

@testable import IrisCapture

/// The model preset of a take: picked while it records, kept with it through a crash and an offline send, and gone for the next one.
struct TakePresetTests {
  private struct Rig {
    let session: CaptureSession
    let fake: FakeCapture
    let harness: OutboxHarness
    let directory: URL
  }

  private func makeRig(record: OutboxRecord = OutboxRecord()) async throws -> Rig {
    let directory = try temporaryDirectory()
    let harness = try await OutboxHarness(record: record)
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

  private func request(preset: String? = nil) -> TakeRequest {
    TakeRequest(mode: "hermes", title: "Voice memo", preset: preset)
  }

  @Test func aPickMadeWhileRecordingReplacesTheOneTheMemoWasCreatedWith() async throws {
    let rig = try await makeRig()
    let id = try await rig.session.start(request(preset: "standard"))
    // Twelve seconds close the first segment, so the memo is created on the server with the preset it started with.
    await rig.fake.record(seconds: 12)
    // The segment travels recorder -> event pump -> outbox: poll (bounded) until the create has gone out.
    for _ in 0..<200 {
      guard await rig.harness.outbox.settledInTime() else { break }
      if await rig.harness.uploader.created.count == 1 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await rig.harness.uploader.created.first?.preset == "standard")

    await rig.session.setPreset("thorough")
    #expect(await rig.session.current.request?.preset == "thorough")
    #expect(await rig.harness.outbox.items().first?.preset == "thorough")

    try await rig.session.stop()
    await rig.harness.outbox.settledInTime()
    // `complete` carries the last pick, which replaces the one `create` sent.
    #expect(await rig.harness.uploader.completed.map(\.memoID) == [id])
    #expect(await rig.harness.uploader.completedPresets == ["thorough"])
    await finish(rig)
  }

  @Test func aPickBeforeTheFirstSegmentIsWhatCreateSends() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request())
    await rig.session.setPreset("smart")
    await rig.fake.record(seconds: 12)
    try await rig.session.stop()
    await rig.harness.outbox.settledInTime()

    #expect(await rig.harness.uploader.created.first?.preset == "smart")
    #expect(await rig.harness.uploader.completedPresets == ["smart"])
    await finish(rig)
  }

  @Test func theNextTakeStartsAtTheDefaultAgain() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request())
    await rig.session.setPreset("smart")
    await rig.fake.record(seconds: 12)
    try await rig.session.stop()
    await rig.harness.outbox.settledInTime()

    try await rig.session.start(request())
    #expect(await rig.session.current.request?.preset == nil)
    await rig.fake.record(seconds: 12)
    try await rig.session.stop()
    await rig.harness.outbox.settledInTime()
    #expect(await rig.harness.uploader.completedPresets == ["smart", nil])
    await finish(rig)
  }

  @Test func aPickAfterTheTakeEndedChangesNothing() async throws {
    let rig = try await makeRig()
    try await rig.session.start(request(preset: "standard"))
    await rig.fake.record(seconds: 12)
    try await rig.session.stop()
    await rig.harness.outbox.settledInTime()

    await rig.session.setPreset("thorough")
    #expect(await rig.session.current.request == nil)
    #expect(await rig.harness.uploader.completedPresets == ["standard"])
    await finish(rig)
  }

  @Test func anOfflineTakeKeepsItsPresetThroughACrashAndSendsItOnceTheServerAnswers() async throws {
    let rig = try await makeRig()
    // No connection: the memo cannot be created, so the take waits in the queue, with its preset.
    await rig.harness.uploader.failNextCreates(100)
    try await rig.session.start(request())
    await rig.session.setPreset("smart")
    await rig.fake.record(seconds: 12)
    try await rig.session.stop()
    await rig.harness.outbox.settledInTime()
    #expect(await rig.harness.uploader.completedPresets.isEmpty)

    // The app is killed: what is on disk is all that is left.
    let onDisk = await rig.harness.store.load()
    #expect(onDisk.items.first?.preset == "smart")
    await finish(rig)

    let relaunched = try await OutboxHarness(record: onDisk)
    await relaunched.outbox.resume()
    await relaunched.outbox.retryBackedOff()
    await relaunched.outbox.settledInTime()
    #expect(await relaunched.uploader.created.first?.preset == "smart")
    #expect(await relaunched.uploader.completedPresets == ["smart"])
    await relaunched.outbox.shutdown()
  }

  @Test func aRecordWrittenBeforePresetsHasNone() throws {
    let item = OutboxItem(
      memoID: memo(1), kind: .voice, mode: "hermes", startedAt: Date(timeIntervalSince1970: 0),
      queuedAt: Date(timeIntervalSince1970: 0), title: "Voice memo")
    var object = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
    object["preset"] = nil
    let decoded = try JSONDecoder().decode(OutboxItem.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(decoded.preset == nil)
  }
}
