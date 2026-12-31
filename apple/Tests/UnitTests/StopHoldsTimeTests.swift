import Foundation
import IrisCapture
import IrisCore
import Synchronization
import Testing

@testable import Iris

/// What happened, in order: the hold beginning and the recorder stopping.
private nonisolated final class Order: Sendable {
  private let entries = Mutex<[String]>([])
  func add(_ entry: String) { entries.withLock { $0.append(entry) } }
  var all: [String] { entries.withLock { $0 } }
}

private nonisolated struct OrderedRecorder: SegmentRecorder {
  let base: FakeSegmentRecorder
  let order: Order

  var events: AsyncStream<CaptureEvent> { base.events }
  var levels: AsyncStream<Float> { base.levels }

  func start(memoID: MemoID) async throws { try await base.start(memoID: memoID) }
  func stop() async throws {
    order.add("stop")
    try await base.stop()
  }
  func rotate(for reason: RotationReason) async { await base.rotate(for: reason) }
  func pause() async { await base.pause() }
  func resume() async { await base.resume() }
}

private final class RecordedTime: BackgroundTime {
  private(set) var ends = 0
  private(set) var expire: (@MainActor @Sendable () -> Void)?
  private let order: Order

  init(order: Order) { self.order = order }

  func begin(name: String, onExpiry: @escaping @MainActor @Sendable () -> Void) {
    order.add("begin")
    expire = onExpiry
  }

  func end() { ends += 1 }
}

/// Stop, then the pocket: the app holds background time from before the recorder stops until the take has left the outbox.
@MainActor
@Suite("Stop holds background time")
struct StopHoldsTimeTests {
  let client = FakeAPIClient(now: { MemoFactory.now })
  private let order = Order()
  private let time: RecordedTime
  /// The 25 s of the one hold a test takes: over when the test says so.
  private let deadline = AsyncStream<Void>.makeStream()

  init() { time = RecordedTime(order: order) }

  private nonisolated final class Asked: Sendable {
    private let durations = Mutex<[Duration]>([])
    func add(_ duration: Duration) { durations.withLock { $0.append(duration) } }
    var all: [Duration] { durations.withLock { $0 } }
  }

  private let limits = Asked()

  private var holds: SendHolds {
    let (stream, limits) = (deadline.stream, limits)
    return SendHolds(
      time: { [time] in time },
      sleep: { duration in
        limits.add(duration)
        for await _ in stream { return }
        try Task.checkCancellation()
      })
  }

  private func rig() -> OutboxRig {
    OutboxRig(client: client) { [order] in OrderedRecorder(base: $0, order: order) }
  }

  private func controller(_ rig: OutboxRig) -> TakeController {
    TakeController(
      stack: rig.stack,
      liveActivity: TakeLiveActivityCoordinator(
        activity: RecordingLiveActivity(), stack: rig.stack, created: rig.created),
      outbox: rig.service, microphone: nil, canRecord: true, isConfigured: { true }, requestPermission: { true },
      preview: nil, holds: holds)
  }

  /// A running take with `seconds` of audio.
  private func record(_ rig: OutboxRig, seconds: Double = 3) async throws -> TakeController {
    let controller = controller(rig)
    try await controller.start(mode: .hermes)
    await rig.capture.recordWithoutClock(seconds: seconds)
    return controller
  }

  @Test("sent: the hold begins before the recorder stops and ends once the take has left the queue")
  func sent() async throws {
    let rig = rig()
    let controller = try await record(rig)
    let gate = await client.hold(.completeMemo)

    #expect(try await controller.stop() != nil)
    #expect(order.all == ["begin", "stop"])
    #expect(await waitUntilHeld(gate))
    #expect(time.ends == 0, "the server has not answered yet")

    gate.release()
    #expect(await waitForCondition { time.ends > 0 })
    #expect(await rig.service.queuedItems().isEmpty)
    #expect(time.ends == 1)
  }

  @Test("stalled: a take the server refuses ends the hold")
  func stalled() async throws {
    let rig = rig()
    await client.enqueueFailure(
      .server(status: 404, body: ErrorBody(error: .notFound, message: "gone")), for: .createMemo)
    let controller = try await record(rig)

    _ = try await controller.stop()
    #expect(await waitForCondition { time.ends > 0 })
    #expect(await rig.service.queuedItems().isEmpty == false)
    #expect(time.ends == 1)
  }

  @Test("nothing said: the hold ends with the stop")
  func nothingSaid() async throws {
    let controller = try await record(rig(), seconds: 0)
    #expect(try await controller.stop() == nil)
    #expect(order.all == ["begin", "stop"])
    #expect(time.ends == 1)
  }

  @Test("throw: a stop that fails ends the hold")
  func failed() async throws {
    let rig = rig()
    let controller = try await record(rig, seconds: 0)
    await rig.capture.recorder.failNextStop(reason: "disk full")

    await #expect(throws: (any Error).self) { try await controller.stop() }
    #expect(time.ends == 1)
  }

  @Test("25 s over: a take that is still not sent gives the time back")
  func limit() async throws {
    let rig = rig()
    let controller = try await record(rig)
    let gate = await client.hold(.completeMemo)

    _ = try await controller.stop()
    #expect(await waitUntilHeld(gate))
    #expect(time.ends == 0)
    deadline.continuation.yield()
    #expect(await waitForCondition { time.ends > 0 })
    #expect(limits.all == [.seconds(25)])

    gate.release()
    #expect(await rig.drain())
    #expect(time.ends == 1, "the send that follows does not end it again")
  }

  @Test("the system takes the time back: ended once")
  func expired() async throws {
    let controller = try await record(rig())
    let gate = await client.hold(.completeMemo)
    _ = try await controller.stop()
    time.expire?()
    #expect(time.ends == 1)
    gate.release()
  }

  @Test("a discard holds the time until the server's copy is deleted")
  func cancelled() async throws {
    let rig = rig()
    let controller = try await record(rig, seconds: 12)
    #expect(await waitForCondition { await client.memos.count == 1 })
    let gate = await client.hold(.deleteMemo)

    try await controller.cancel()
    #expect(order.all == ["begin", "stop"])
    #expect(await waitUntilHeld(gate))
    #expect(time.ends == 0)
    gate.release()
    #expect(await waitForCondition { time.ends > 0 })
    #expect(time.ends == 1)
  }

  @Test("a voice reply holds the time the same way")
  func voiceReply() async throws {
    let rig = rig()
    let voice = OutboxVoiceReplyCapture(
      stack: rig.stack, service: rig.service,
      willEnd: { [capture = rig.capture] in await capture.recordWithoutClock(seconds: 3) }, holds: holds)
    await client.seed(
      ThreadDetail(
        thread: MemoThread(
          id: "thread-1", kind: "hermes", title: "T", createdAt: MemoFactory.now, updatedAt: MemoFactory.now),
        memos: [], messages: []))
    let gate = await client.hold(.completeMemo)
    try await voice.begin(VoiceReplyRequest(threadId: "thread-1", mode: .hermes))

    let ending = Task { try await voice.end(cancelled: false) }
    #expect(await waitUntilHeld(gate))
    #expect(order.all == ["begin", "stop"])
    #expect(time.ends == 0)
    gate.release()
    _ = try await ending.value
    #expect(await waitForCondition { time.ends > 0 })
    #expect(time.ends == 1)
  }
}
