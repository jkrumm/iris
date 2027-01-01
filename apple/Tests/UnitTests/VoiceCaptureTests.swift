import Foundation
import IrisCapture
import IrisCore
import Testing

@testable import Iris

@MainActor
@Suite("Voice capture through the outbox")
struct VoiceCaptureTests {
  let client = FakeAPIClient(now: { MemoFactory.now })
  let request = VoiceReplyRequest(threadId: "t", mode: .hermes)

  private func seedThread() async {
    await client.seed(
      ThreadDetail(
        thread: MemoThread(id: "t", kind: "hermes", title: "T", createdAt: MemoFactory.now, updatedAt: MemoFactory.now),
        memos: [], messages: []))
  }

  @Test("a take creates the memo, uploads its segments and completes it")
  func take() async throws {
    await seedThread()
    let rig = OutboxRig(client: client)
    let voice = rig.voice(seconds: 12)
    try await voice.begin(request)
    guard case .sent(let memo, VoiceReplyLoss()) = try await voice.end(cancelled: false) else {
      Issue.record("expected the memo")
      return
    }
    #expect(memo.threadId == "t" && memo.mode == .hermes)

    #expect(await rig.drain())
    let id = memo.id
    #expect(await client.segments[id]?.keys.sorted() == [0, 1])
    #expect(await client.memos[id]?.memo.state == .received)
    #expect(await client.memos[id]?.memo.segmentCount == 2)
  }

  @Test("a take without a connection is queued, and everything goes up once it is back")
  func offlineTake() async throws {
    await seedThread()
    let rig = OutboxRig(client: client)
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .createMemo)
    let voice = rig.voice(seconds: 3)
    try await voice.begin(request)
    guard case .queued(let take, VoiceReplyLoss()) = try await voice.end(cancelled: false) else {
      Issue.record("expected the take to be queued")
      return
    }
    let item = try #require(await rig.service.queuedItems().first)
    #expect(take.memoID == item.id)
    #expect(item.kind == .voiceReply)

    await rig.clock.advance(by: 2)
    #expect(await rig.drain())
    #expect(await client.memos[item.id]?.memo.state == .received)
  }

  @Test("a cancelled take sends nothing and leaves nothing in the queue")
  func cancelled() async throws {
    await seedThread()
    let rig = OutboxRig(client: client)
    let voice = rig.voice(seconds: 3)
    try await voice.begin(request)
    #expect(try await voice.end(cancelled: true) == .discarded)
    #expect(await client.calls.isEmpty)
    #expect(await rig.service.queuedItems().isEmpty)
  }

  @Test("a take that heard nothing is dropped")
  func silent() async throws {
    await seedThread()
    let rig = OutboxRig(client: client)
    let voice = rig.voice(seconds: 0)
    try await voice.begin(request)
    #expect(try await voice.end(cancelled: false) == .discarded)
    #expect(await client.calls.isEmpty)
  }

  @Test("a cut-short take, a refused picture and a refused reply each end differently")
  func losses() async throws {
    await seedThread()
    let picture = PreparedPicture(jpeg: Data([1, 2, 3]), width: 30, height: 20, thumbnail: Data([1]))

    let failing = OutboxRig(client: client)
    let cut = OutboxVoiceReplyCapture(
      stack: failing.stack, service: failing.service,
      willEnd: { [capture = failing.capture] in
        await capture.recordWithoutClock(seconds: 12)
        await capture.recorder.fail(reason: "segment write failed")
      })
    try await cut.begin(request)
    guard case .sent(_, let cutLoss) = try await cut.end(cancelled: false) else {
      Issue.record("expected the cut-short memo to be sent")
      return
    }
    #expect(cutLoss == VoiceReplyLoss(cutShort: true))

    // A file where the picture directory belongs: the picture cannot be written, so it cannot join.
    let blocked = FileManager.default.temporaryDirectory.appending(path: "iris-unit-\(UUID().uuidString)")
    try Data().write(to: blocked)
    let refusing = OutboxRig(client: client, imageDirectory: blocked)
    let bar = ReplyBarModel(voice: refusing.voice(seconds: 3))
    var notices: [ReplyBarModel.Notice] = []
    bar.onNotice = { notices.append($0) }
    bar.tray.restore([picture])
    bar.beginVoice(threadID: "t")
    #expect(await waitForCondition { bar.recordingStartedAt != nil })
    try await Task.sleep(for: .seconds(ReplyBarModel.minimumTake))
    await bar.endVoice(cancelled: false)
    #expect(bar.tray.pictures == [picture])
    #expect(notices == [.pictureMissing])

    let stalling = OutboxRig(client: client)
    await client.enqueueFailure(
      .server(status: 404, body: ErrorBody(error: .notFound, message: "no thread")), for: .createMemo)
    let stalled = stalling.voice(seconds: 3)
    try await stalled.begin(request)
    guard case .stalled(_, let reason, VoiceReplyLoss()) = try await stalled.end(cancelled: false) else {
      Issue.record("expected the reply to be refused")
      return
    }
    #expect(!reason.isEmpty)
  }

  @Test("a denied microphone fails the start")
  func denied() async {
    let rig = OutboxRig(client: client)
    let voice = OutboxVoiceReplyCapture(stack: rig.stack, service: rig.service, requestPermission: { false })
    await #expect(throws: CaptureError.self) { try await voice.begin(request) }
  }
}
