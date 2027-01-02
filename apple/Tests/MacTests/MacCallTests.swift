import AppKit
import IrisCore
import IrisUI
import Testing

@testable import IrisMac

/// The call on the Mac: the shared `CallModel` on the Mac's call system, and what the app around it does during a call.
@MainActor
@Suite("Mac call", .timeLimit(.minutes(2)))
struct MacCallTests {
  /// A call on fakes: the fake server, the Mac's own call system and a fake media that connects at once.
  private struct Rig {
    let model: CallModel
    let api: FakeAPIClient
    let media: FakeCallMedia
  }

  private func rig(micAllowed: Bool = true, isRecording: Bool = false) -> Rig {
    let api = FakeAPIClient()
    let media = FakeCallMedia(connectsAfter: .milliseconds(20))
    let model = CallModel(
      api: api, system: MacCallSystem(), makeMedia: { media }, isConfigured: { true },
      requestPermission: { micAllowed }, isRecording: { isRecording }, log: { _, _ in },
      pollInterval: .milliseconds(10), endTimeout: .milliseconds(200))
    return Rig(model: model, api: api, media: media)
  }

  private func liveRig() async -> Rig {
    let rig = rig()
    await rig.model.start()
    #expect(await eventually { rig.model.phase == .live })
    return rig
  }

  private func fakeRoot() -> MacCompositionRoot {
    MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster(), takeEngine: FakeTakeEngine(), permission: FakeMicrophonePermission(),
      hotkey: FakeTakeHotkey(), askHotkey: FakeTakeHotkey())
  }

  @Test("a call goes live with its audio on, and can be muted")
  func startAndMute() async {
    let rig = await liveRig()
    #expect(rig.media.isAudioEnabled)

    await rig.model.toggleMute()
    #expect(rig.model.isMuted && rig.media.isMuted)
    await rig.model.toggleMute()
    #expect(!rig.model.isMuted && !rig.media.isMuted)
    await rig.model.end()
  }

  @Test("End hangs up on the server and closes the media")
  func endByTheOwner() async throws {
    let rig = await liveRig()

    await rig.model.end()

    #expect(await eventually { rig.model.phase == .idle })
    #expect(rig.model.failure == nil)
    #expect(await eventually { rig.media.isClosed })
    #expect(!rig.media.isAudioEnabled)
    let record = try #require(await rig.api.callRecords.values.first)
    #expect(record.state == .ended && record.reason == .client)
  }

  @Test("a connection saved during a call leaves the hang-up with the server of the call")
  func serverChangedDuringACall() async throws {
    let first = FakeAPIClient()
    let second = FakeAPIClient()
    let old = try #require(ConnectionCredentials(urlText: "https://one.example.com", token: "token"))
    let new = try #require(ConnectionCredentials(urlText: "https://two.example.com", token: "token"))
    let client = ReconfigurableAPIClient(credentials: old) { $0.serverURL == old.serverURL ? first : second }
    var opened: [String] = []
    let model = CallModel(
      api: client, system: MacCallSystem(), makeMedia: { FakeCallMedia(connectsAfter: .milliseconds(20)) },
      isConfigured: { true }, requestPermission: { true }, isRecording: { false },
      openConversation: { id, _ in opened.append(id) }, log: { _, _ in },
      pollInterval: .milliseconds(10), endTimeout: .milliseconds(200), serverKey: { client.serverKey })
    await model.start()
    #expect(await eventually { model.phase == .live })

    client.reconfigure(new)
    await model.end()

    #expect(await eventually { model.phase == .idle })
    var ended = false
    for _ in 0..<200 where !ended {
      ended = await first.callRecords.values.first?.state == .ended
      if !ended { try await Task.sleep(for: .milliseconds(10)) }
    }
    #expect(ended)
    #expect(await second.callRecords.isEmpty)
    // Nothing follows the server's record of the end but the conversation, so give it its turn before reading.
    try await Task.sleep(for: .milliseconds(200))
    #expect(opened.isEmpty)
  }

  @Test("a call the server ends is over on the Mac too, and says why")
  func endByTheServer() async throws {
    let rig = await liveRig()
    let id = try #require(await rig.api.callRecords.keys.first)

    rig.model.handle(CallEvent(id: id, state: .ended, reason: .idle))

    #expect(await eventually { rig.model.phase == .idle })
    #expect(rig.model.failure != nil)
    #expect(rig.media.isClosed)
  }

  @Test("a lost connection ends the call in words")
  func lostConnection() async {
    let rig = await liveRig()

    rig.media.lose()

    #expect(await eventually { rig.model.phase == .idle })
    #expect(rig.model.failure == CallWords.lost)
  }

  @Test("a refused microphone is said in words and no call is started")
  func refusedMicrophone() async {
    let rig = rig(micAllowed: false)
    await rig.model.start()

    #expect(rig.model.phase == .idle && rig.model.failure == CallWords.microphone)
    #expect(await rig.api.calls.isEmpty)
  }

  @Test("no call starts while a take records")
  func takeRunning() async {
    let rig = rig(isRecording: true)
    await rig.model.start()

    #expect(rig.model.phase == .idle && rig.model.failure == CallWords.recordingRuns)
    #expect(await rig.api.calls.isEmpty)
  }

  @Test("no take starts while a call runs")
  func takeRefusedDuringACall() async {
    let root = fakeRoot()
    await root.call.start()
    #expect(root.call.isActive)

    root.recording.toggle(mode: .hermes)

    #expect(await eventually { root.recording.phase == .failed(.callRunning) })
    #expect(root.call.isActive, "the refused take leaves the call alone")
    await root.call.end()
  }

  @Test("sleep ends a running call")
  func sleepEndsTheCall() async {
    let root = fakeRoot()
    let center = NotificationCenter()
    root.installCallTriggers(center: center)
    await root.call.start()
    #expect(root.call.isActive)

    center.post(name: NSWorkspace.willSleepNotification, object: nil)

    #expect(await eventually { !root.call.isActive })
  }

  @Test("the menu draws the call commands only while the server offers calls")
  func commandsFollowTheOffer() {
    var state = MacCommandState(isConfigured: true, isWindowOpen: true, chat: .init(canReply: true))
    #expect(MacCommand.callHermes.isHidden(in: state) && MacCommand.callInChat.isHidden(in: state))

    state.isCallOffered = true
    #expect(!MacCommand.callHermes.isHidden(in: state) && !MacCommand.callInChat.isHidden(in: state))
    #expect(MacCommand.callHermes.isEnabled(in: state) && MacCommand.callInChat.isEnabled(in: state))

    state.isCalling = true
    #expect(MacCommand.callHermes.isEnabled(in: state), "the same entry hangs up")
    #expect(!MacCommand.callInChat.isEnabled(in: state))
  }

  @Test("the popover has a call control only while the server offers calls")
  func panelItem() {
    #expect(!MacPanelContent().items.contains(.call))
    #expect(MacPanelContent(offersCall: true).items.contains(.call))
  }
}
