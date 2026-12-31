import Foundation
import IrisCapture
import IrisCore
import Testing
import UserNotifications

@testable import Iris

/// When the phone says that a recording stands still or a memo is stuck.
@MainActor
@Suite("Capture notices")
struct CaptureNoticeTests {
  private let memo = MemoID()

  private func take(_ phase: TakePhase, _ pause: TakePause? = nil) -> TakeState {
    var state = TakeState.idle
    state.phase = phase
    state.memoID = memo
    state.startedAt = MemoFactory.now
    state.pause = pause
    return state
  }

  private var bySystem: TakeState { take(.paused, .system(since: MemoFactory.now)) }

  /// What is on the phone after these snapshots, one after the other.
  private func notices(after snapshots: [TakeState]) async -> [CaptureNotice: TimeInterval?] {
    let poster = RecordingCaptureNoticePoster()
    var previous = TakeState.idle
    for next in snapshots {
      for change in CaptureNoticeChange.changes(from: previous, to: next) {
        switch change {
        case .post(let notice, let delay): await poster.post(notice, after: delay)
        case .remove(let notices): poster.remove(notices)
        }
      }
      previous = next
    }
    return poster.notices
  }

  @Test("a pause of the system schedules two notices, one of the user the late one")
  func pauses() async {
    #expect(await notices(after: [take(.recording), bySystem]) == [.paused: 20, .stillPaused: 600])
    #expect(await notices(after: [take(.recording), take(.paused, .user)]) == [.stillPaused: 600])
    #expect(await notices(after: [take(.recording), bySystem, take(.paused, .user)]) == [.stillPaused: 600])
  }

  @Test("a resume, a stop and a discard leave none", arguments: [TakePhase.recording, .stopping])
  func ends(phase: TakePhase) async {
    #expect(await notices(after: [take(.recording), bySystem, take(phase)]).isEmpty)
    #expect(await notices(after: [take(.recording), take(.paused, .user), take(phase)]).isEmpty)
    #expect(await notices(after: [take(.recording), bySystem, .idle]).isEmpty)
  }

  @Test("a snapshot that changes only the microphone does not start the wait again")
  func repeated() {
    var renamed = bySystem
    renamed.inputName = "AirPods"
    #expect(CaptureNoticeChange.changes(from: bySystem, to: renamed).isEmpty)
  }

  @Test("a take that fails while it is paused says so until it is over; one that fails while recording does not")
  func failed() async {
    #expect(await notices(after: [take(.recording), bySystem, take(.failed)]) == [.stopped: nil])
    #expect(await notices(after: [take(.recording), bySystem, take(.failed), take(.stopping)]).isEmpty)
    #expect(await notices(after: [take(.recording), take(.failed)]).isEmpty)
  }

  @Test("a stalled item is told once, not when it was stalled at launch, and its notice goes with it")
  func stalled() {
    var told: Set<String>? = nil
    var changes: [CaptureNoticeChange] = []
    func look(_ stalled: Set<String>) {
      changes += CaptureNoticeChange.changes(told: told, stalled: stalled)
      told = stalled
    }
    look(["old"])
    #expect(changes.isEmpty)
    for _ in 0..<5 { look(["old", "new"]) }
    #expect(changes == [.post(.stalled("new"), after: nil)])
    look(["old"])
    #expect(changes.last == .remove([.stalled("new")]))
  }

  @Test("an open app shows no banner for one")
  func foreground() {
    let userInfo = [CaptureNotice.userInfoKey: true]
    #expect(NotificationRoute.presentationOptions(for: userInfo, onScreenThreadID: nil).isEmpty)
    #expect(NotificationRoute.route(actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: userInfo) == nil)
  }

  // MARK: Following

  private let client = FakeAPIClient(now: { MemoFactory.now })

  private func controller(_ rig: OutboxRig, _ notices: CaptureNoticeCenter) -> TakeController {
    TakeController(
      stack: rig.stack,
      liveActivity: TakeLiveActivityCoordinator(
        activity: RecordingLiveActivity(), stack: rig.stack, created: rig.created),
      outbox: rig.service, microphone: nil, canRecord: true, isConfigured: { true }, requestPermission: { true },
      preview: nil, notices: notices)
  }

  @Test("a take started without a screen is followed, whichever way it starts", arguments: [false, true])
  func followsATakeOfTheController(activityFirst: Bool) async throws {
    let rig = OutboxRig(client: client)
    let poster = RecordingCaptureNoticePoster()
    let controller = controller(rig, CaptureNoticeCenter(poster: poster))
    try await controller.start(mode: .hermes, activityFirst: activityFirst)
    await rig.capture.session.deliver(.began)
    await waitForCondition(seconds: 10) { poster.notices == [.paused: 20, .stillPaused: 600] }

    try await controller.cancel()
    await waitForCondition(seconds: 10) { poster.notices.isEmpty }

    // The next take of the same session too.
    try await controller.start(mode: .hermes, activityFirst: activityFirst)
    await controller.togglePause()
    await waitForCondition(seconds: 10) { poster.notices == [.stillPaused: 600] }
    try await controller.cancel()
  }

  @Test("a voice reply in a conversation is followed")
  func followsAVoiceReply() async throws {
    let rig = OutboxRig(client: client)
    let poster = RecordingCaptureNoticePoster()
    let voice = OutboxVoiceReplyCapture(
      stack: rig.stack, service: rig.service, notices: CaptureNoticeCenter(poster: poster))
    try await voice.begin(VoiceReplyRequest(threadId: "thread", mode: .hermes))
    await rig.capture.session.deliver(.began)
    await waitForCondition(seconds: 10) { poster.notices == [.paused: 20, .stillPaused: 600] }
    _ = try await voice.end(cancelled: true)
    await waitForCondition(seconds: 10) { poster.notices.isEmpty }
  }

  @Test("a memo the server refuses is told once and its notice goes when it is discarded")
  func followsTheQueue() async throws {
    let rig = OutboxRig(client: client)
    let poster = RecordingCaptureNoticePoster()
    let center = CaptureNoticeCenter(poster: poster)
    center.follow(queueOf: rig.stack, rig.service)
    let controller = controller(rig, center)
    // The first look counts what it finds as told, so it has to be over before the memo stalls.
    _ = try await rig.stack.outbox()
    await waitForCondition(seconds: 10) { center.told != nil }
    await client.enqueueFailure(.tooLarge(message: "no", maxBytes: 1), for: .createMemo)
    let id = try await controller.start(mode: .hermes)
    await rig.capture.recordWithoutClock(seconds: 3)
    try await controller.stop()
    let item = try #require(await rig.service.queuedItems().first?.id)
    await waitForCondition(seconds: 10) { poster.notices == [.stalled(item): nil] }
    #expect(poster.postCount == 1)

    await rig.service.discard(id)
    await waitForCondition(seconds: 10) { poster.notices.isEmpty }
  }
}
