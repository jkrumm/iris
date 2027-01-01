import Foundation
import Testing

@testable import IrisCore

@MainActor
@Suite("ReplyBarModel")
struct ReplyBarModelTests {
  private let start = ConversationFixtures.now
  private let notices = Notices()

  private func model(
    voice: any VoiceReplyCapture, clock: Clock, tray: AttachmentTray = AttachmentTray()
  ) -> ReplyBarModel {
    let notices = notices
    return ReplyBarModel(voice: voice, tray: tray, now: { clock.now }, onNotice: { notices.list.append($0) })
  }

  /// Starts a take and lets the microphone's start run, as the app does between a touch and its release.
  private func startVoice(_ bar: ReplyBarModel) async {
    bar.beginVoice(threadID: "t")
    await Task.yield()
  }

  // MARK: Draft

  @Test("a draft is sendable once it has more than whitespace; taking it trims and clears")
  func takeDraft() {
    let bar = model(voice: UnavailableVoiceReplyCapture(), clock: Clock(start))
    #expect(!bar.canSendDraft && bar.takeDraft() == nil)
    bar.draft = "  \n "
    #expect(!bar.canSendDraft && bar.takeDraft() == nil)

    bar.draft = "  hello there \n"
    #expect(bar.canSendDraft)
    #expect(bar.takeDraft() == "hello there")
    #expect(bar.draft.isEmpty && !bar.canSendDraft)
  }

  @Test("a restored text fills a blank draft and goes in front of a newer one")
  func restoreDraft() {
    let bar = model(voice: UnavailableVoiceReplyCapture(), clock: Clock(start))
    bar.restoreDraft("first")
    #expect(bar.draft == "first")

    bar.draft = "newer"
    bar.restoreDraft("older")
    #expect(bar.draft == "older\nnewer")
  }

  @Test(
    "a restored text keeps what was typed while a picture is being reduced, and staged pictures add no empty line",
    .timeLimit(.minutes(1)))
  func restoreDraftWithPictures() async {
    let (gate, open) = AsyncStream<Void>.makeStream()
    let (started, begun) = AsyncStream<Void>.makeStream()
    let tray = AttachmentTray { data in
      begun.yield()
      for await _ in gate { break }
      return PictureReducer.prepare(data)
    }
    let bar = model(voice: UnavailableVoiceReplyCapture(), clock: Clock(start), tray: tray)
    let adding = Task { await bar.tray.add(PictureFixtures.data(width: 90, height: 60)) }
    for await _ in started { break }
    #expect(bar.tray.preparing == 1)
    bar.draft = "newer"
    bar.restoreDraft("older")
    #expect(bar.draft == "older\nnewer")

    open.yield()
    await adding.value
    bar.draft = ""
    bar.restoreDraft("again")
    #expect(bar.tray.count == 1 && bar.draft == "again")
  }

  @Test("a take the recorder cut short is sent, and the user is told")
  func cutShortTakeIsSent() async throws {
    let sent = ConversationFixtures.memo("v", state: .receiving, threadId: "t")
    let clock = Clock(start)
    let bar = model(voice: ScriptedVoice(outcome: .sent(sent, .init(cutShort: true))), clock: clock)
    await startVoice(bar)
    clock.now = start.addingTimeInterval(3)
    #expect(try #require(await bar.endVoice(cancelled: false)) == sent)
    #expect(notices.list == [.cutShort])
  }

  @Test("a picture that did not join is back in the bar, and one notice says both things")
  func lostPictureReturns() async throws {
    let picture = PreparedPicture(jpeg: Data([1]), width: 1, height: 1, thumbnail: Data([1]))
    let loss = VoiceReplyLoss(cutShort: true, missingPictures: [picture])
    let clock = Clock(start)
    let bar = model(voice: ScriptedVoice(outcome: .stalled(take, reason: "no thread", loss)), clock: clock)
    await startVoice(bar)
    clock.now = start.addingTimeInterval(3)
    #expect(await bar.endVoice(cancelled: false) == nil)
    #expect(bar.tray.pictures == [picture])
    #expect(notices.list == [.several([.cutShort, .pictureMissing, .notSent("no thread")])])
  }

  // MARK: Pictures

  @Test("pictures alone make a sendable reply, and the send takes both")
  func picturesAlone() async throws {
    let bar = model(voice: UnavailableVoiceReplyCapture(), clock: Clock(start))
    #expect(!bar.canSendDraft)
    await bar.tray.add(PictureFixtures.data(width: 90, height: 60))
    #expect(bar.canSendDraft)

    let send = try #require(bar.takeSend())
    #expect(send.text.isEmpty && send.pictures.count == 1)
    #expect(bar.tray.isEmpty && !bar.canSendDraft)

    bar.restoreSend(text: "", pictures: send.pictures)
    #expect(bar.tray.count == 1 && bar.draft.isEmpty, "a send that did not go out leaves the pictures in the bar")
  }

  @Test("text and pictures go together")
  func textWithPictures() async throws {
    let bar = model(voice: UnavailableVoiceReplyCapture(), clock: Clock(start))
    bar.draft = " look at this "
    await bar.tray.add(PictureFixtures.data(width: 90, height: 60))
    let send = try #require(bar.takeSend())
    #expect(send.text == "look at this" && send.pictures.count == 1)
  }

  @Test("pictures staged in the bar go with the take, and come back when the take is discarded")
  func stagedPicturesGoWithTheTake() async throws {
    let sent = ConversationFixtures.memo("v", state: .receiving, threadId: "t")
    let voice = ScriptedVoice(outcome: .sent(sent))
    let clock = Clock(start)
    let bar = model(voice: voice, clock: clock)
    await bar.tray.add(PictureFixtures.data(width: 90, height: 60))

    await startVoice(bar)
    #expect(bar.tray.isEmpty, "the take has them")
    clock.now = start.addingTimeInterval(3)
    #expect(try #require(await bar.endVoice(cancelled: false)) == sent)
    #expect(voice.requests.first?.pictures.count == 1)
    #expect(bar.tray.isEmpty)

    let discarded = ScriptedVoice(outcome: .discarded)
    let second = model(voice: discarded, clock: Clock(start))
    await second.tray.add(PictureFixtures.data(width: 90, height: 60))
    await startVoice(second)
    #expect(await second.endVoice(cancelled: true) == nil)
    #expect(second.tray.count == 1, "nothing was sent, so the pictures are back in the bar")
  }

  @Test("pictures staged for a take that could not start come back")
  func stagedPicturesComeBackWhenTheTakeCannotStart() async {
    let voice = ScriptedVoice(beginFails: true)
    let bar = model(voice: voice, clock: Clock(start))
    await bar.tray.add(PictureFixtures.data(width: 90, height: 60))
    await startVoice(bar)
    _ = await bar.endVoice(cancelled: false)
    #expect(bar.tray.count == 1)
  }

  // MARK: Voice

  @Test("a voice reply is a capture request bound to the thread, and the take becomes the memo")
  func voiceReply() async throws {
    let sent = ConversationFixtures.memo("v", state: .receiving, threadId: "t")
    let voice = ScriptedVoice(outcome: .sent(sent))
    let clock = Clock(start)
    let bar = model(voice: voice, clock: clock)

    await startVoice(bar)
    #expect(bar.voiceStartedAt == start)
    clock.now = start.addingTimeInterval(3)
    let memo = try #require(await bar.endVoice(cancelled: false))

    #expect(memo == sent)
    #expect(voice.requests == [VoiceReplyRequest(threadId: "t", mode: .hermes)])
    #expect(bar.voiceStartedAt == nil && notices.list.isEmpty)
  }

  @Test("a new hold waits while the last take is still being stopped and sent")
  func holdDuringSend() async {
    let voice = GatedVoice()
    let clock = Clock(start)
    let bar = model(voice: voice, clock: clock)

    await startVoice(bar)
    clock.now = start.addingTimeInterval(3)
    let ending = Task { await bar.endVoice(cancelled: false) }
    await voice.waitUntilEnding()
    #expect(!bar.isVoiceAvailable)
    await startVoice(bar)
    #expect(bar.voiceStartedAt == nil)
    #expect(voice.begins == 1)

    voice.finish()
    _ = await ending.value
    #expect(bar.isVoiceAvailable)
    await startVoice(bar)
    #expect(bar.voiceStartedAt != nil)
  }

  @Test("a release and a cancel arriving together end the take once")
  func endTwice() async {
    let voice = GatedVoice()
    let clock = Clock(start)
    let bar = model(voice: voice, clock: clock)

    await startVoice(bar)
    clock.now = start.addingTimeInterval(3)
    let release = Task { await bar.endVoice(cancelled: false) }
    await voice.waitUntilEnding()
    #expect(await bar.endVoice(cancelled: true) == nil)
    voice.finish()
    _ = await release.value
    #expect(voice.ends == 1)
  }

  @Test("a take the recorder lost is told to the user, not dropped quietly")
  func lostRecording() async {
    let clock = Clock(start)
    let bar = model(voice: ScriptedVoice(outcome: .recordingFailed), clock: clock)

    await startVoice(bar)
    clock.now = start.addingTimeInterval(3)
    #expect(await bar.endVoice(cancelled: false) == nil)
    #expect(notices.list == [.recordingFailed])
  }

  private var take: OutboxedTake { OutboxedTake(memoID: "m", startedAt: start) }

  @Test("a take kept in the outbox is told as queued")
  func queued() async {
    let clock = Clock(start)
    let bar = model(voice: ScriptedVoice(outcome: .queued(take)), clock: clock)

    var kept: [OutboxedTake] = []
    bar.onKept = { take, _ in kept.append(take) }

    await startVoice(bar)
    clock.now = start.addingTimeInterval(3)
    #expect(await bar.endVoice(cancelled: false) == nil)
    #expect(notices.list == [.queued])
    #expect(kept == [take])
  }

  @Test("a capture that cannot start or end reports a notice and leaves the bar idle")
  func failures() async {
    let clock = Clock(start)
    let cannotStart = model(voice: ScriptedVoice(beginFails: true), clock: clock)
    await startVoice(cannotStart)
    #expect(await cannotStart.endVoice(cancelled: false) == nil)
    #expect(cannotStart.voiceStartedAt == nil)
    #expect(notices.list == [.couldNotStartRecording])

    let cannotEnd = model(voice: ScriptedVoice(endFails: true), clock: clock)
    await startVoice(cannotEnd)
    clock.now = start.addingTimeInterval(3)
    #expect(await cannotEnd.endVoice(cancelled: false) == nil)
    #expect(notices.list == [.couldNotStartRecording, .voiceFailed])
  }

  @Test("a cancelled take sends nothing and says nothing")
  func cancelled() async {
    let voice = ScriptedVoice(outcome: .sent(ConversationFixtures.memo("v")))
    let clock = Clock(start)
    let bar = model(voice: voice, clock: clock)

    await startVoice(bar)
    clock.now = start.addingTimeInterval(3)
    #expect(await bar.endVoice(cancelled: true) == nil)
    #expect(voice.cancelledEnds == [true])
    #expect(bar.voiceStartedAt == nil && notices.list.isEmpty)
  }

  @Test("a touch shorter than the minimum take is a cancel with a hint")
  func tooShort() async {
    let voice = ScriptedVoice(outcome: .sent(ConversationFixtures.memo("v")))
    let bar = model(voice: voice, clock: Clock(start))

    await startVoice(bar)
    #expect(await bar.endVoice(cancelled: false) == nil)
    #expect(voice.cancelledEnds == [true], "the capture is told to discard it")
    #expect(notices.list == [.tooShort])
  }

  @Test("a hold released before a slow microphone start is too short, however long the start takes")
  func slowStartIsNoHold() async {
    let clock = Clock(start)
    let voice = ScriptedVoice(onBegin: { clock.now = start.addingTimeInterval(4) })
    let bar = model(voice: voice, clock: clock)
    bar.beginVoice(threadID: "t")
    clock.now = start.addingTimeInterval(0.5)
    #expect(await bar.endVoice(cancelled: false) == nil)
    #expect(voice.cancelledEnds == [true])
    #expect(notices.list == [.tooShort])
  }

  @Test("a hold released before the microphone began is too short, and sends nothing")
  func holdReleasedBeforeTheMicrophoneBegan() async {
    let clock = Clock(start)
    let voice = ScriptedVoice(
      outcome: .sent(ConversationFixtures.memo("v")), onBegin: { clock.now = start.addingTimeInterval(1.5) })
    let bar = model(voice: voice, clock: clock)
    bar.beginVoice(threadID: "t")
    clock.now = start.addingTimeInterval(1)
    #expect(await bar.endVoice(cancelled: false) == nil)
    #expect(voice.cancelledEnds == [true], "the capture is told to discard it")
    #expect(notices.list == [.tooShort])
  }

  @Test("a hold counts from the moment the microphone began, not from the touch")
  func holdCountsFromTheMicrophoneStart() async throws {
    let sent = ConversationFixtures.memo("v", state: .receiving, threadId: "t")
    let clock = Clock(start)
    let voice = ScriptedVoice(outcome: .sent(sent), onBegin: { clock.now = start.addingTimeInterval(1.5) })
    let bar = model(voice: voice, clock: clock)
    bar.beginVoice(threadID: "t")
    clock.now = start.addingTimeInterval(3)
    #expect(try #require(await bar.endVoice(cancelled: false)) == sent)
    #expect(voice.cancelledEnds == [false] && notices.list.isEmpty)
  }

  @Test("a take that ends with no audio and was not cancelled says so")
  func noAudioNotCancelled() async {
    let clock = Clock(start)
    let bar = model(voice: ScriptedVoice(outcome: .discarded), clock: clock)
    await startVoice(bar)
    clock.now = start.addingTimeInterval(3)
    #expect(await bar.endVoice(cancelled: false) == nil)
    #expect(notices.list == [.tooShort])
  }

  @Test("a cancelled take with no audio says nothing")
  func noAudioCancelled() async {
    let clock = Clock(start)
    let bar = model(voice: ScriptedVoice(outcome: .discarded), clock: clock)
    await startVoice(bar)
    clock.now = start.addingTimeInterval(3)
    #expect(await bar.endVoice(cancelled: true) == nil)
    #expect(notices.list.isEmpty)
  }

  @Test("without capture the control is unavailable and a hold does nothing")
  func voiceUnavailable() async {
    let bar = model(voice: UnavailableVoiceReplyCapture(), clock: Clock(start))
    #expect(!bar.isVoiceAvailable)
    await startVoice(bar)
    #expect(bar.voiceStartedAt == nil)
    #expect(await bar.endVoice(cancelled: false) == nil)
  }
}

@MainActor
private final class Notices {
  var list: [ReplyBarModel.Notice] = []
}

/// A clock the test moves by hand.
@MainActor
private final class Clock {
  var now: Date
  init(_ now: Date) { self.now = now }
}

private struct VoiceError: Error {}

/// A capture that answers as scripted and remembers what it was asked.
@MainActor
private final class ScriptedVoice: VoiceReplyCapture {
  private let outcome: VoiceReplyOutcome
  private let beginFails: Bool
  private let endFails: Bool
  private let onBegin: () -> Void
  private(set) var requests: [VoiceReplyRequest] = []
  private(set) var cancelledEnds: [Bool] = []

  init(
    outcome: VoiceReplyOutcome = .discarded, beginFails: Bool = false, endFails: Bool = false,
    onBegin: @escaping () -> Void = {}
  ) {
    self.outcome = outcome
    self.beginFails = beginFails
    self.endFails = endFails
    self.onBegin = onBegin
  }

  var isAvailable: Bool { true }

  func begin(_ request: VoiceReplyRequest) async throws {
    requests.append(request)
    onBegin()
    if beginFails { throw VoiceError() }
  }

  func end(cancelled: Bool) async throws -> VoiceReplyOutcome {
    cancelledEnds.append(cancelled)
    if endFails { throw VoiceError() }
    return cancelled ? .discarded : outcome
  }
}

/// A capture whose `end` waits for the test, to hold a take in the middle of being sent.
@MainActor
private final class GatedVoice: VoiceReplyCapture {
  private(set) var begins = 0
  private(set) var ends = 0
  private let ending: AsyncStream<Void>
  private let endingSignal: AsyncStream<Void>.Continuation
  private let release: AsyncStream<Void>
  private let releaseSignal: AsyncStream<Void>.Continuation

  init() {
    (ending, endingSignal) = AsyncStream.makeStream()
    (release, releaseSignal) = AsyncStream.makeStream()
  }

  var isAvailable: Bool { true }

  func begin(_ request: VoiceReplyRequest) async throws { begins += 1 }

  func end(cancelled: Bool) async throws -> VoiceReplyOutcome {
    ends += 1
    endingSignal.yield()
    for await _ in release { break }
    return .discarded
  }

  /// Waits for `end` to be called, but never forever: past `seconds` the test fails instead of hanging.
  func waitUntilEnding(seconds: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async {
    let ending = ending
    let arrived = await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        for await _ in ending { return true }
        return false
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(seconds))
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
    if !arrived { Issue.record("end was not called within \(seconds) s", sourceLocation: sourceLocation) }
  }

  func finish() { releaseSignal.yield() }
}
