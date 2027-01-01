import Foundation
import IrisCore
import IrisUI
import Testing

@testable import Iris

@MainActor
@Suite("CallModel")
struct CallModelTests {
  /// A call on fakes: the fake server, the fake system call and a fake media that connects at once.
  private struct Rig {
    let model: CallModel
    let api: FakeAPIClient
    let system: FakeCallSystem
    let media: FakeCallMedia
    let opened: Opened
  }

  /// The conversations the call model asked the app to open.
  @MainActor
  final class Opened {
    private(set) var ids: [String] = []
    func record(_ id: String) { ids.append(id) }
  }

  private func rig(
    isRecording: Bool = false, micAllowed: Bool = true, levels: CallLevels = CallLevels(), configured: Bool = true
  ) -> Rig {
    let api = FakeAPIClient(now: { Date(timeIntervalSince1970: 1_767_225_600) })
    let system = FakeCallSystem()
    let media = FakeCallMedia(levels: levels, connectsAfter: .milliseconds(20))
    let opened = Opened()
    let model = CallModel(
      api: api, system: system, makeMedia: { media }, isConfigured: { configured },
      requestPermission: { micAllowed }, isRecording: { isRecording }, openConversation: { id, _ in opened.record(id) },
      language: { "de-DE" }, log: { _, _ in }, pollInterval: .milliseconds(10), connectTimeout: .seconds(5),
      endTimeout: .milliseconds(200))
    return Rig(model: model, api: api, system: system, media: media, opened: opened)
  }

  @Test("a call starts the system call, sends the offer and the device language, and is live once the media connects")
  func startsAndGoesLive() async throws {
    let rig = rig()
    await rig.model.start(conversationID: nil)

    #expect(rig.model.phase == .connecting || rig.model.phase == .live)
    #expect(rig.model.showsFull)
    #expect(await waitForCondition { rig.model.phase == .live })
    #expect(rig.model.startedAt != nil)
    #expect(rig.system.log == ["start", "connected"])
    #expect(rig.media.isAudioEnabled, "the system activated the audio session")
    #expect(rig.media.appliedAnswer?.hasPrefix("v=0") == true)
    let calls = await rig.api.calls
    guard case .startCall(let request) = try #require(calls.first) else {
      Issue.record("the first call was not a start")
      return
    }
    #expect(request.offer?.hasPrefix("v=0") == true && request.language == "de-DE" && request.conversationId == nil)
  }

  @Test("a call from a conversation continues that conversation")
  func continuesAConversation() async throws {
    let rig = rig()
    let created = Date(timeIntervalSince1970: 1_000)
    let thread = ThreadDetail(
      thread: MemoThread(id: "thread-1", kind: "hermes", title: "Plan", createdAt: created, updatedAt: created),
      memos: [], messages: [])
    await rig.api.seed(thread)

    await rig.model.start(conversationID: "thread-1")

    let calls = await rig.api.calls
    guard case .startCall(let request) = try #require(calls.first) else {
      Issue.record("the first call was not a start")
      return
    }
    #expect(request.conversationId == "thread-1")
    await rig.model.end()
    await waitForCondition { rig.model.phase == .idle }
    await waitForCondition { !rig.opened.ids.isEmpty }
    #expect(rig.opened.ids == ["thread-1"])
  }

  @Test("who speaks follows the louder side, and nobody speaks below the threshold")
  func speaking() async throws {
    let hermes = rig(levels: CallLevels(you: 0.1, hermes: 0.7))
    await hermes.model.start()
    #expect(await waitForCondition { hermes.model.speaking == .hermes })
    #expect(hermes.model.levels.last.map { $0 > 0.5 } == true)
    await hermes.model.end()
    await waitForCondition { hermes.model.phase == .idle }

    let you = rig(levels: CallLevels(you: 0.5, hermes: 0.2))
    await you.model.start()
    #expect(await waitForCondition { you.model.speaking == .you })
    await you.model.end()
    await waitForCondition { you.model.phase == .idle }

    let quiet = rig(levels: CallLevels(you: 0.05, hermes: 0.05))
    await quiet.model.start()
    #expect(await waitForCondition { quiet.model.phase == .live })
    #expect(quiet.model.speaking == .nobody)
    await quiet.model.end()
    await waitForCondition { quiet.model.phase == .idle }
  }

  @Test("End hangs up through the system, ends the server's call and opens the call's conversation")
  func endOpensTheConversation() async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })

    await rig.model.end()
    await waitForCondition { rig.model.phase == .idle }

    #expect(rig.model.phase == .idle && !rig.model.showsFull && rig.model.failure == nil)
    #expect(rig.system.log.contains("end"))
    #expect(await waitForCondition { rig.media.isClosed })
    // The server is told after the screen is gone; the conversation opens once it has answered.
    await waitForCondition { !rig.opened.ids.isEmpty }
    let calls = await rig.api.calls
    #expect(calls.contains { if case .endCall = $0 { true } else { false } })
    let record = try #require(await rig.api.callRecords.values.first)
    #expect(record.state == .ended && record.reason == .client)
    #expect(rig.opened.ids == [record.conversationId])
  }

  @Test("Mute goes through the system and the media; a held call is muted too")
  func muteAndHold() async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })

    await rig.model.toggleMute()
    #expect(rig.model.isMuted && rig.media.isMuted && rig.system.log.contains("mute"))

    await rig.model.toggleMute()
    #expect(!rig.model.isMuted && !rig.media.isMuted)

    rig.system.hold(true)
    #expect(rig.model.isHeld && rig.media.isMuted && !rig.media.isAudioEnabled)
    #expect(rig.model.screenState.phase == .held)
    rig.system.hold(false)
    #expect(!rig.model.isHeld && !rig.media.isMuted && rig.media.isAudioEnabled)

    rig.model.toggleSpeaker()
    #expect(rig.model.isSpeaker && rig.media.isSpeaker)
    await rig.model.end()
    await waitForCondition { rig.model.phase == .idle }
  }

  @Test("a mute set before the offer still mutes the microphone")
  func muteBeforeTheOffer() async throws {
    let rig = rig()
    rig.system.holdsStart = true
    let starting = Task { await rig.model.start() }
    #expect(await waitForCondition { rig.system.log == ["start"] })

    await rig.model.toggleMute()
    rig.system.releaseStart()
    await starting.value

    #expect(rig.model.isMuted && rig.media.isMuted)
    await rig.model.end()
    await waitForCondition { rig.model.phase == .idle }
  }

  @Test("a call is refused with one line while a take records")
  func refusedDuringATake() async throws {
    let rig = rig(isRecording: true)
    await rig.model.start()

    #expect(rig.model.phase == .idle && !rig.model.showsFull)
    #expect(rig.model.failure == CallWords.recordingRuns)
    #expect(await rig.api.calls.isEmpty)
    #expect(rig.system.log.isEmpty)
  }

  @Test("a refused microphone is said in words and nothing is started")
  func microphoneRefused() async throws {
    let rig = rig(micAllowed: false)
    await rig.model.start()

    #expect(rig.model.phase == .idle)
    #expect(rig.model.failure == CallWords.microphone)
    #expect(await rig.api.calls.isEmpty)
  }

  @Test("no connection saved: the call says so")
  func notConfigured() async throws {
    let rig = rig(configured: false)
    await rig.model.start()
    #expect(rig.model.phase == .idle && rig.model.failure == CallWords.notConfigured)
  }

  @Test("no network at the start: said in words, the system's call is reported failed and the claim released")
  func noNetwork() async throws {
    let rig = rig()
    await rig.api.enqueueFailure(.transport(.notConnectedToInternet), for: .startCall)

    await rig.model.start()

    #expect(rig.model.phase == .idle && !rig.model.showsFull)
    #expect(rig.model.failure == CallWords.start(APIError.transport(.notConnectedToInternet)))
    #expect(rig.system.log == ["start", "ended.failed"])
    #expect(rig.media.isClosed)
    #expect(rig.opened.ids.isEmpty, "a call that never began opens no conversation")
  }

  @Test("a call already running on the server is a 409 in words")
  func serverBusy() async throws {
    let rig = rig()
    _ = try await rig.api.startCall(StartCallRequest(transport: CallTransport()))

    await rig.model.start()

    #expect(rig.model.phase == .idle)
    #expect(rig.model.failure?.isEmpty == false)
    #expect(rig.model.failure != CallWords.start(APIError.transport(.notConnectedToInternet)))
  }

  @Test("the system refusing the call is said in words")
  func systemRefuses() async throws {
    let rig = rig()
    rig.system.refusesStart = true
    await rig.model.start()
    #expect(rig.model.phase == .idle && rig.model.failure == CallWords.systemRefused)
    #expect(await rig.api.calls.isEmpty)
  }

  @Test("the server's cap ends the call and says the limit with its time")
  func capReached() async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })
    let id = try #require(await rig.api.callRecords.keys.first)

    await rig.api.endCall(id: id, reason: .maxDuration)
    rig.model.handle(CallEvent(id: id, state: .ended, reason: .maxDuration))

    #expect(await waitForCondition { rig.model.phase == .idle })
    #expect(rig.model.failure == CallWords.cap(.maxDuration, limits: CallLimits(maxSeconds: 1800, idleSeconds: 180)))
    #expect(rig.model.failure?.contains("30") == true)
    #expect(rig.system.log.last == "ended")
    await waitForCondition { !rig.opened.ids.isEmpty }
    #expect(rig.opened.ids.count == 1, "the conversation with what was said opens all the same")
  }

  @Test("silence ends the call after the idle time")
  func idleEnds() async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })
    let id = try #require(await rig.api.callRecords.keys.first)

    rig.model.handle(CallEvent(id: id, state: .ended, reason: .idle))

    #expect(await waitForCondition { rig.model.phase == .idle })
    #expect(rig.model.failure == CallWords.cap(.idle, limits: CallLimits(maxSeconds: 1800, idleSeconds: 180)))
    #expect(rig.model.failure?.contains("3") == true)
  }

  @Test("a lost media path ends the call as failed")
  func mediaLost() async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })

    rig.media.lose()

    #expect(await waitForCondition { rig.model.phase == .idle })
    #expect(rig.model.failure == CallWords.lost)
    #expect(rig.system.log.last == "ended.failed")
  }

  @Test("a media path that never connects ends the call after the time limit")
  func neverConnects() async throws {
    let api = FakeAPIClient()
    let system = FakeCallSystem()
    let media = FakeCallMedia(connectsAfter: nil)
    let model = CallModel(
      api: api, system: system, makeMedia: { media }, isConfigured: { true }, requestPermission: { true },
      isRecording: { false }, log: { _, _ in }, pollInterval: .milliseconds(10), connectTimeout: .milliseconds(100))

    await model.start()

    #expect(await waitForCondition { model.phase == .idle })
    #expect(model.failure == CallWords.noConnection)
  }

  @Test("the progress line and the last sentence come with the server's events")
  func activityAndSentence() async throws {
    let rig = rig()
    await rig.api.setCallScript(
      .init(owner: "Wie sieht mein Tag aus?", voice: "Zwei Termine.", activity: "Ich schaue in den Kalender"))
    let events = rig.api.events()
    let following = Task { await rig.model.observe(events) }
    defer { following.cancel() }

    await rig.model.start()

    #expect(await waitForCondition { rig.model.activity == "Ich schaue in den Kalender" })
    #expect(await waitForCondition { rig.model.sentence?.text == "Zwei Termine." })
    #expect(rig.model.sentence?.speaker == .hermes)
    await rig.model.end()
    await waitForCondition { rig.model.phase == .idle }
    #expect(rig.model.activity == nil && rig.model.sentence == nil)
  }

  private struct ToneRig {
    let model: CallModel
    let media: FakeCallMedia
    let clock: Clock
    let id: String
  }

  /// A live call on a clock the test moves, so the quiet times pass at once.
  private func toneRig() async -> ToneRig {
    let api = FakeAPIClient(now: { Date(timeIntervalSince1970: 1_767_225_600) })
    let media = FakeCallMedia(connectsAfter: .milliseconds(20))
    let clock = Clock()
    let model = CallModel(
      api: api, system: FakeCallSystem(), makeMedia: { media }, isConfigured: { true },
      requestPermission: { true }, isRecording: { false }, now: { clock.now }, log: { _, _ in },
      pollInterval: .milliseconds(10), endTimeout: .milliseconds(200))
    await model.start()
    await waitForCondition { model.phase == .live }
    let id = await api.callRecords.keys.first ?? ""
    return ToneRig(model: model, media: media, clock: clock, id: id)
  }

  @Test("a running task sounds its tones on a quiet line; speech, the result and the hang-up stop them")
  func tonesOfARunningTask() async throws {
    let rig = await toneRig()
    let (model, media, clock, id) = (rig.model, rig.media, rig.clock, rig.id)
    clock.advance(30)
    try await Task.sleep(for: .milliseconds(100))
    #expect(media.tones.isEmpty, "no task runs")

    model.handle(CallEvent(id: id, state: .live, tasks: 1))
    #expect(await waitForCondition { media.tones == [.taken] })

    media.levels = CallLevels(you: 0.6, hermes: 0)
    #expect(await waitForCondition { !media.isToneSounding })
    clock.advance(30)
    try await Task.sleep(for: .milliseconds(100))
    #expect(media.tones == [.taken], "never over speech")

    media.levels = CallLevels()
    #expect(await waitForCondition { model.speaking == .nobody })
    clock.advance(6)
    #expect(await waitForCondition { media.tones == [.taken, .working] && media.isToneSounding })

    media.levels = CallLevels(you: 0, hermes: 0.6)
    #expect(await waitForCondition { !media.isToneSounding }, "the voice stops it too")
    media.levels = CallLevels()
    #expect(await waitForCondition { model.speaking == .nobody })
    clock.advance(6)
    #expect(await waitForCondition { media.isToneSounding })

    model.handle(CallEvent(id: id, state: .live, tasks: 0))
    #expect(!media.isToneSounding, "the result stops it")
    let heard = media.tones
    clock.advance(30)
    try await Task.sleep(for: .milliseconds(100))
    #expect(media.tones == heard)

    model.handle(CallEvent(id: id, state: .live, tasks: 1))
    #expect(await waitForCondition { media.isToneSounding })
    await model.end()
    #expect(!media.isToneSounding)
  }

  @Test("a take is refused while a call runs, and the call holds the capture claim")
  func takeRefusedDuringACall() async throws {
    let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
    await root.call.start()
    #expect(root.call.isActive)
    #expect(root.takeController.captureActive, "a spoken reply waits for the call as it does for a take")

    await root.take.start(mode: .hermes)

    #expect(root.take.failure == String(localized: StartMemoError.callRunning.localizedStringResource))
    #expect(root.take.isActive == false)
    #expect(root.takeController.captureActive, "the refused take leaves the call's claim in place")
    await root.call.end()
    await waitForCondition { !root.call.isActive }
    #expect(!root.call.isActive)
    #expect(await waitForCondition { !root.takeController.captureActive }, "the claim is released after the end")
  }

  @Test("the Hermes-anrufen intent starts a call through the composition root")
  func intentStartsACall() async throws {
    let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
    #expect(CallIntents.handler === root)

    // As on a cold launch: nothing has asked the server yet.
    _ = try await CallHermesIntent().perform()

    #expect(root.call.isActive)
    #expect(root.call.showsFull)
    await root.call.end()
    await waitForCondition { !root.call.isActive }
    #expect(!root.call.isActive)
  }

  @Test("the intent on a server that takes no calls says so and starts none")
  func intentWithoutCalls() async throws {
    let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
    await root.fakeAPI?.setCallsOffered(false)
    await root.call.refreshOffer()

    await #expect(throws: CallIntentError.notAvailable) { _ = try await CallHermesIntent().perform() }

    #expect(!root.call.isActive)
    #expect(root.call.failure == CallWords.notAvailable)
    let calls = await root.fakeAPI?.calls ?? []
    #expect(!calls.contains { if case .startCall = $0 { true } else { false } })
  }

  @Test("the offer follows the server, survives a launch, and a 404 is no calls while another failure keeps the answer")
  func offerFollowsTheServer() async throws {
    let api = FakeAPIClient()
    let offers = InMemoryCallOfferStore()
    func model(server: String = "a") -> CallModel {
      CallModel(
        api: api, system: FakeCallSystem(), makeMedia: { FakeCallMedia() }, isConfigured: { true },
        requestPermission: { true }, isRecording: { false }, log: { _, _ in }, serverKey: { server }, offers: offers)
    }
    let first = model()
    #expect(!first.isOffered, "nothing is offered before the server has said so")
    await first.refreshOffer()
    #expect(first.isOffered)
    #expect(model().isOffered, "the last answer is there at the next launch")
    #expect(!model(server: "b").isOffered)

    await api.enqueueFailure(.transport(.notConnectedToInternet), for: .capabilities)
    await first.refreshOffer()
    #expect(first.isOffered)
    await api.enqueueFailure(.unexpectedStatus(404), for: .capabilities)
    await first.refreshOffer()
    #expect(!first.isOffered)
    #expect(!model().isOffered)
  }

  @Test("End while the system call opens ends that call too, and a failure of the stale start finishes nothing")
  func endDuringTheSystemStart() async throws {
    let rig = rig()
    rig.system.holdsStart = true
    let starting = Task { await rig.model.start() }
    #expect(await waitForCondition { rig.system.log == ["start"] })

    await rig.model.end()
    #expect(rig.model.phase == .idle)
    rig.system.releaseStart()
    await starting.value

    #expect(rig.system.log == ["start", "ended"], "the system's call is not left on the Lock Screen")
    #expect(await rig.api.calls.isEmpty, "no server call was started")
    #expect(rig.model.phase == .idle)
  }

  @Test("a lost server does not hold the call's teardown: the screen, the system and the claim go first")
  func endDoesNotWaitForTheServer() async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })
    let gate = await rig.api.hold(.endCall)

    let lost = Task { rig.media.lose() }
    #expect(await waitForCondition { rig.model.phase == .idle })
    #expect(rig.system.log.last == "ended.failed")
    #expect(rig.model.failure == CallWords.lost)
    #expect(await waitUntilHeld(gate))
    gate.release()
    await lost.value
  }

  @Test("a hung server holds the conversation back only for the end timeout, and a new call is not pushed under")
  func conversationOpensAfterTheTimeout() async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })
    let gate = await rig.api.hold(.endCall)

    await rig.model.end()
    #expect(await waitForCondition { !rig.opened.ids.isEmpty }, "it opens without the server's answer")
    #expect(rig.model.phase == .idle)
    gate.release()
  }

  @Test("a call that starts while the old one waits for the server does not get the old conversation pushed")
  func newCallWinsOverAnOldConversation() async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })
    let gate = await rig.api.hold(.endCall)

    let ending = Task { await rig.model.end() }
    #expect(await waitForCondition { rig.model.phase == .idle })
    await rig.model.start()
    gate.release()
    await ending.value

    #expect(rig.opened.ids.isEmpty)
    #expect(rig.model.isActive)
    await rig.model.end()
  }

  @Test("the end request outlives the wait for it: the conversation opens and the request is not cancelled")
  func endRequestIsNotCancelled() async throws {
    let api = SlowEndAPI(base: FakeAPIClient())
    let opened = Opened()
    let model = CallModel(
      api: api, system: FakeCallSystem(), makeMedia: { FakeCallMedia(connectsAfter: .milliseconds(20)) },
      isConfigured: { true }, requestPermission: { true }, isRecording: { false },
      openConversation: { id, _ in opened.record(id) }, log: { _, _ in }, endTimeout: .milliseconds(50))
    await model.start()
    #expect(await waitForCondition { model.phase == .live })

    await model.end()
    #expect(await waitForCondition { !opened.ids.isEmpty })
    #expect(await waitForCondition { await api.cancelled != nil })
    #expect(await api.cancelled == false)
  }

  @Test("a hang-up mutes at once and closes the media only when the server has the end", arguments: [false, true])
  func hangUpClosesTheMediaAfterTheServer(fromSystem: Bool) async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })
    let gate = await rig.api.hold(.endCall)

    if fromSystem { rig.model.systemEnded() } else { await rig.model.end() }
    #expect(await waitUntilHeld(gate))
    #expect(rig.media.isMuted)
    #expect(!rig.media.isClosed, "a close now would reach the server as the provider's end")

    gate.release()
    #expect(await waitForCondition { rig.media.isClosed })
  }

  @Test("a hung server holds the media of a hang-up open only for the end timeout")
  func hangUpClosesTheMediaAfterTheTimeout() async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })
    let gate = await rig.api.hold(.endCall)

    await rig.model.end()
    #expect(await waitForCondition { rig.media.isClosed })
    gate.release()
  }

  @Test("a lost connection closes the media at once")
  func dropClosesTheMediaAtOnce() async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })
    let gate = await rig.api.hold(.endCall)

    rig.media.lose()
    #expect(await waitForCondition { rig.model.phase == .idle })
    #expect(rig.media.isClosed)
    gate.release()
  }

  @Test("a new call closes the media a hang-up still holds open, before it takes the audio")
  func newCallClosesTheLeavingMedia() async throws {
    let api = FakeAPIClient()
    let medias = [FakeCallMedia(connectsAfter: .milliseconds(20)), FakeCallMedia(connectsAfter: .milliseconds(20))]
    var made = 0
    let model = CallModel(
      api: api, system: FakeCallSystem(),
      makeMedia: {
        defer { made += 1 }
        return medias[made]
      }, isConfigured: { true }, requestPermission: { true }, isRecording: { false }, log: { _, _ in },
      endTimeout: .seconds(30))
    await model.start()
    #expect(await waitForCondition { model.phase == .live })
    let gate = await api.hold(.endCall)
    await model.end()
    #expect(await waitUntilHeld(gate))
    #expect(!medias[0].isClosed)

    await model.start()

    #expect(medias[0].isClosed)
    #expect(!medias[1].isClosed)
    gate.release()
    await model.end()
  }

  @Test("the system's deactivation after the end still reaches the closed media")
  func deactivationAfterTheEnd() async throws {
    let rig = rig()
    await rig.model.start()
    #expect(await waitForCondition { rig.model.phase == .live })
    await rig.model.end()
    #expect(await waitForCondition { rig.model.phase == .idle })

    rig.media.setAudioEnabled(true)
    rig.model.systemAudioChanged(isActive: false)

    #expect(!rig.media.isAudioEnabled)
  }
}

extension CallModelTests {
  @Test("a call is refused from the moment a take claims the audio, before it captures")
  func refusedWhileATakeStarts() async throws {
    let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
    root.takeController.claimCapture()

    await root.call.start()

    #expect(!root.call.isActive)
    #expect(root.call.failure == CallWords.recordingRuns)
  }

  @Test("a new call forgets what an earlier one failed with")
  func newCallClearsTheOldFailure() async throws {
    let rig = rig()
    await rig.api.enqueueFailure(.transport(.notConnectedToInternet), for: .startCall)
    await rig.model.start()
    #expect(rig.model.failure != nil)

    await rig.model.start()

    #expect(rig.model.failure == nil)
    await rig.model.end()
  }
}

/// The time a tone test moves by hand.
@MainActor
private final class Clock {
  private(set) var now = Date(timeIntervalSince1970: 1_767_225_600)
  func advance(_ seconds: TimeInterval) { now.addTimeInterval(seconds) }
}

/// The fake server with an end that answers late, and notes whether the request was cancelled while it waited.
private actor SlowEndAPI: CallAPI {
  private let base: FakeAPIClient
  private(set) var cancelled: Bool?

  init(base: FakeAPIClient) { self.base = base }

  func capabilities() async throws -> Capabilities { try await base.capabilities() }

  func startCall(_ request: StartCallRequest) async throws -> StartCallResponse { try await base.startCall(request) }

  func endCall(id: String) async throws -> VoiceCall {
    try? await Task.sleep(for: .milliseconds(300))
    cancelled = Task.isCancelled
    return try await base.endCall(id: id)
  }

  func call(id: String) async throws -> CallDetail { try await base.call(id: id) }
}
