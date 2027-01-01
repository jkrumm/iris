import AppKit
import Foundation
import IrisCapture
import KeyboardShortcuts
import Testing

@testable import IrisMac

@MainActor
@Suite("Recording panel model")
struct RecordingPanelModelTests {
  private struct Harness {
    let model: RecordingPanelModel
    let engine: FakeTakeEngine
    let permission: FakeMicrophonePermission
    let visibility: Visibility
  }

  /// Every show / hide the model asked the panel for.
  @MainActor
  final class Visibility {
    var changes: [Bool] = []
  }

  private func harness(
    access: MicrophoneAccess = .granted, answer: Bool = true, configured: Bool = true, promptHangs: Bool = false,
    deadline: Duration = .seconds(15), permissionDeadline: Duration = .seconds(60)
  ) -> Harness {
    let engine = FakeTakeEngine()
    let permission = FakeMicrophonePermission(access, answer: answer, hangs: promptHangs)
    let model = RecordingPanelModel(
      engine: engine, permission: permission, isConfigured: { configured }, startDeadline: deadline,
      permissionDeadline: permissionDeadline)
    let visibility = Visibility()
    model.onVisibilityChange = { visibility.changes.append($0) }
    return Harness(model: model, engine: engine, permission: permission, visibility: visibility)
  }

  private func isRecording(_ model: RecordingPanelModel) -> Bool { model.isRecording }

  @Test("the key starts a take and shows the panel; the key again stops it and hides the panel")
  func toggleStartsAndStops() async {
    let rig = harness()
    rig.model.toggle()
    await rig.model.settled()
    #expect(isRecording(rig.model) && rig.model.isVisible)
    #expect(await eventually { rig.model.microphones.current?.uid == FakeAudioDeviceDirectory.builtIn.uid })
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.model.phase == .idle)
    #expect(rig.engine.calls == ["start", "stop"])
    #expect(rig.visibility.changes == [true, false])
  }

  @Test("without a saved connection the panel says so and nothing starts")
  func notConfigured() async {
    let rig = harness(configured: false)
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.model.phase == .failed(.notConfigured))
    #expect(rig.engine.calls.isEmpty)
  }

  @Test("a refused microphone shows the failure without asking again or starting")
  func permissionDenied() async {
    let rig = harness(access: .denied)
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.model.phase == .failed(.microphoneDenied))
    #expect(rig.permission.requests == 0 && rig.engine.calls.isEmpty)
  }

  @Test("an open permission question is asked once and the take starts on yes")
  func permissionAsked() async {
    let rig = harness(access: .undetermined)
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.permission.requests == 1)
    #expect(isRecording(rig.model))
  }

  @Test("a no at the prompt is the denied failure")
  func permissionRefusedAtThePrompt() async {
    let rig = harness(access: .undetermined, answer: false)
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.model.phase == .failed(.microphoneDenied))
    #expect(rig.engine.calls.isEmpty)
  }

  @Test("an engine that cannot start leaves a message, and the key tries again")
  func startFailure() async {
    let rig = harness()
    rig.engine.failStart(with: CaptureError.engineFailure("no input"))
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.model.phase == .failed(.couldNotStart))
    rig.engine.failStart(with: nil)
    rig.model.toggle()
    await rig.model.settled()
    #expect(isRecording(rig.model))
  }

  @Test("a second press while a start is running is dropped, not queued as a stop")
  func pressesDuringStartAreDropped() async {
    let rig = harness(access: .undetermined)
    rig.model.toggle()
    rig.model.toggle()
    rig.model.toggle()
    await rig.model.settled()
    #expect(isRecording(rig.model))
    #expect(rig.engine.calls == ["start"])
  }

  @Test("an engine start that never returns ends as a failure at the deadline, and the key works again")
  func stalledEngineStart() async {
    let rig = harness(deadline: .milliseconds(50))
    rig.engine.hangStart(true)
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.model.phase == .failed(.couldNotStart))
    #expect(rig.engine.calls == ["start", "cancel"])
    rig.engine.hangStart(false)
    rig.model.toggle()
    await rig.model.settled()
    #expect(isRecording(rig.model))
  }

  @Test(
    "a permission prompt nobody answers ends as a failure at the deadline, and the key works again on the same model")
  func unansweredPermission() async {
    let rig = harness(
      access: .undetermined, promptHangs: true, deadline: .milliseconds(50), permissionDeadline: .milliseconds(50))
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.model.phase == .failed(.couldNotStart))
    #expect(rig.engine.calls.isEmpty)  // the engine was never asked, so there is nothing to cancel
    rig.permission.setHangs(false)
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.model.isRecording)
    #expect(rig.engine.calls == ["start"])
  }

  @Test("Cancel while starting abandons the start: idle, no take left running, the key starts a new one")
  func cancelWhileStarting() async {
    let rig = harness()
    rig.engine.hangStart(true)
    rig.model.toggle()
    #expect(await eventually { !rig.engine.calls.isEmpty })  // the engine is stalled in its start
    #expect(rig.model.phase == .starting)
    rig.model.cancel()
    await rig.model.settled()
    #expect(rig.model.phase == .idle)
    #expect(rig.engine.calls == ["start", "cancel"])
    rig.engine.hangStart(false)
    rig.model.toggle()
    await rig.model.settled()
    #expect(isRecording(rig.model))
    #expect(rig.engine.calls == ["start", "cancel", "start"])
  }

  @Test("a stalled start that returns late never cancels the next take: the new start waits for the cleanup")
  func lateReturnDoesNotCancelTheNextTake() async {
    let rig = harness(deadline: .milliseconds(300))
    rig.engine.stallStart(true)
    rig.model.toggle()
    #expect(await eventually { rig.model.phase == .failed(.couldNotStart) })
    rig.model.toggle()
    #expect(await eventually { rig.model.phase == .starting })
    #expect(rig.engine.calls == ["start"])  // the second start waits for the first one's cleanup
    rig.engine.releaseStart()
    await rig.model.settled()
    #expect(isRecording(rig.model))
    #expect(rig.engine.calls == ["start", "cancel", "start"])
  }

  @Test("a cleanup that is still pending at the deadline fails the next start visibly instead of starting")
  func pendingCleanupFailsTheNextStart() async {
    let rig = harness(deadline: .milliseconds(60))
    rig.engine.stallStart(true)
    rig.model.toggle()
    #expect(await eventually { rig.model.phase == .failed(.couldNotStart) })
    rig.model.toggle()
    #expect(await eventually { rig.model.phase == .starting })
    try? await Task.sleep(for: .milliseconds(250))  // past the deadline, the cleanup still pending
    #expect(rig.model.phase == .failed(.couldNotStart))
    #expect(rig.engine.calls == ["start"])
    rig.engine.releaseStart()
    await rig.model.settled()
    #expect(rig.engine.calls == ["start", "cancel"])
  }

  @Test("the permission prompt has its own, longer bound than the engine start")
  func permissionPromptOutlivesTheStartDeadline() async {
    let rig = harness(
      access: .undetermined, promptHangs: true, deadline: .milliseconds(40), permissionDeadline: .milliseconds(400))
    rig.model.toggle()
    try? await Task.sleep(for: .milliseconds(200))
    #expect(rig.model.phase == .starting)  // past the engine deadline, still within the prompt's
    await rig.model.settled()
    #expect(rig.model.phase == .failed(.couldNotStart))
  }

  @Test("a microphone list that never loads costs the list, not the take: Stop ends it and the key works again")
  func hungMicrophoneListDoesNotWedgeTheTake() async {
    let rig = harness()
    rig.engine.holdMicrophones(true)
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.model.isRecording)
    #expect(await eventually { rig.engine.isHoldingMicrophones })
    rig.model.stop()
    await rig.model.settled()
    #expect(rig.model.phase == .idle)
    #expect(rig.engine.calls == ["start", "stop"])
    rig.engine.holdMicrophones(false)
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.model.isRecording)
    rig.engine.releaseMicrophones()
  }

  @Test("a start that answers within the deadline is unaffected by it")
  func normalStartWithinDeadline() async {
    let rig = harness(access: .undetermined, deadline: .milliseconds(500))
    rig.model.toggle()
    await rig.model.settled()
    #expect(isRecording(rig.model))
    #expect(rig.engine.calls == ["start"])
  }

  @Test("a take that closed no segment says nothing was recorded; Close dismisses it")
  func nothingRecorded() async {
    let rig = harness()
    rig.engine.endStop(with: .nothingRecorded)
    rig.model.toggle()
    await rig.model.settled()
    rig.model.stop()
    await rig.model.settled()
    #expect(rig.model.phase == .failed(.nothingRecorded))
    rig.model.cancel()
    #expect(rig.model.phase == .idle && rig.visibility.changes == [true, false])
  }

  @Test("a stop that loses the audio is a failure, not a silent idle")
  func stopFailure() async {
    let rig = harness()
    rig.engine.failStop(with: CaptureError.recordingFailed("disk"))
    rig.model.toggle()
    await rig.model.settled()
    rig.model.stop()
    await rig.model.settled()
    #expect(rig.model.phase == .failed(.lost))
  }

  @Test("Cancel drops the take without stopping it")
  func cancelDropsTheTake() async {
    let rig = harness()
    rig.model.toggle()
    await rig.model.settled()
    rig.model.cancel()
    await rig.model.settled()
    #expect(rig.model.phase == .idle)
    #expect(rig.engine.calls == ["start", "cancel"])
  }

  @Test("another microphone is applied during the take only, and the list follows it")
  func selectMicrophone() async {
    let rig = harness()
    rig.model.select(microphone: FakeAudioDeviceDirectory.usb.uid)
    await rig.model.settled()
    #expect(rig.engine.calls.isEmpty)  // not recording: ignored
    rig.model.toggle()
    await rig.model.settled()
    rig.model.select(microphone: FakeAudioDeviceDirectory.builtIn.uid)  // already in use
    rig.model.select(microphone: FakeAudioDeviceDirectory.usb.uid)
    await rig.model.settled()
    #expect(rig.engine.calls == ["start", "select:\(FakeAudioDeviceDirectory.usb.uid)"])
    #expect(rig.model.microphones.current?.uid == FakeAudioDeviceDirectory.usb.uid)
  }

  @Test("a microphone that appears or goes shows in the panel")
  func microphoneListFollowsTheDevices() async {
    let rig = harness()
    rig.model.toggle()
    await rig.model.settled()
    rig.engine.setMicrophones(
      Microphones(inputs: [FakeAudioDeviceDirectory.usb], current: FakeAudioDeviceDirectory.usb))
    #expect(await eventually { rig.model.microphones.inputs.count == 1 })
  }

  @Test("the level and the last bars follow the engine, capped to the waveform, and are cleared with the take")
  func levels() async {
    let rig = harness()
    rig.model.toggle()
    await rig.model.settled()
    for index in 0..<(RecordingPanelModel.waveformBars + 10) {
      rig.engine.level(Float(index % 10) / 10)
      #expect(await eventually { rig.model.recentLevels.last == Float(index % 10) / 10 || index == 0 })
    }
    #expect(rig.model.recentLevels.count == RecordingPanelModel.waveformBars)
    rig.model.stop()
    await rig.model.settled()
    #expect(rig.model.level == 0)
  }

  @Test("the waveform, the microphone list and the failure watch work in every take, not only the first")
  func theConsumersSurviveTheFirstTake() async {
    let rig = harness()
    for round in 1...3 {
      rig.model.toggle()
      await rig.model.settled()
      let level = Float(round) / 10
      rig.engine.level(level)
      #expect(await eventually { rig.model.level == level })
      let mics = Microphones(inputs: [FakeAudioDeviceDirectory.usb], current: FakeAudioDeviceDirectory.usb)
      rig.engine.setMicrophones(mics)
      #expect(await eventually { rig.model.microphones == mics })
      rig.engine.setMicrophones(FakeTakeEngine.microphones)
      #expect(await eventually { rig.model.microphones == FakeTakeEngine.microphones })
      if round == 3 {
        rig.engine.fail()
        #expect(await eventually { rig.model.phase == .failed(.stoppedEarly) })
      } else {
        rig.model.stop()
        await rig.model.settled()
        #expect(rig.model.phase == .idle)
        #expect(rig.model.level == 0)
      }
    }
  }

  @Test("a take that kept only part of the audio says the recording stopped early")
  func partialTake() async {
    let rig = harness()
    rig.engine.endStop(with: .partial)
    rig.model.toggle()
    await rig.model.settled()
    rig.model.stop()
    await rig.model.settled()
    #expect(rig.model.phase == .failed(.stoppedEarly))
  }

  @Test("the recorder failing mid-take stops it, keeps what closed and says so")
  func recorderFailure() async {
    let rig = harness()
    rig.model.toggle()
    await rig.model.settled()
    rig.engine.fail()
    #expect(await eventually { rig.model.phase == .failed(.stoppedEarly) })
    #expect(rig.engine.calls == ["start", "stop"])
  }

  @Test("the running time counts from the start of the take and is zero outside one")
  func elapsed() async {
    let rig = harness()
    #expect(rig.model.elapsed(at: Date()) == 0)
    rig.model.toggle()
    await rig.model.settled()
    #expect(rig.model.elapsed(at: Date().addingTimeInterval(5)) >= 4.9)
  }

  @Test("every failure has a sentence")
  func failureTexts() {
    let failures: [RecordingPanelModel.Failure] = [
      .notConfigured, .microphoneDenied, .couldNotStart, .nothingRecorded, .stoppedEarly, .lost, .keychainUnreadable,
    ]
    #expect(Set(failures.map(RecordingPanelView.text(for:))).count == failures.count)
  }
}

@MainActor
@Suite("Hotkey")
struct HotkeyTests {
  @Test("a press of the key toggles the take through the composition root")
  func pressToggles() async throws {
    let hotkey = FakeTakeHotkey()
    let engine = FakeTakeEngine()
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster(), takeEngine: engine, permission: FakeMicrophonePermission(),
      hotkey: hotkey)
    root.installHotkey()
    hotkey.press()
    #expect(await eventually { root.recording.isRecording })
    hotkey.press()
    #expect(await eventually { root.recording.phase == .idle && engine.calls == ["start", "stop"] })
  }

  @Test("the real hotkey registers Control-Option-M by default, not a dictation or input-source key")
  func defaultShortcut() {
    let shortcut = KeyboardShortcutsHotkey.defaultShortcut
    #expect(shortcut.modifiers == [.control, .option])
    #expect(shortcut.carbonKeyCode == 46)  // kVK_ANSI_M
  }
}
