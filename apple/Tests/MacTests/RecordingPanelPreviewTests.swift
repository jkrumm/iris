import Foundation
import IrisCapture
import IrisTelemetry
import Testing

@testable import IrisMac

@MainActor
@Suite("Recording panel preview")
struct RecordingPanelPreviewTests {
  private func panel(
    _ script: [FakeLivePreviewEngine.Step], available: Bool = true, engine: FakeTakeEngine,
    log: DeviceLog = DeviceLog.shared
  ) -> RecordingPanelModel {
    let recognizer = FakeLivePreviewEngine(available: available, script: script, chunksPerStep: 1)
    return RecordingPanelModel(
      engine: engine, permission: FakeMicrophonePermission(), isConfigured: { true },
      preview: .fake(tap: engine, engine: recognizer), log: log)
  }

  private func record(_ model: RecordingPanelModel) async {
    model.toggle()
    await model.settled()
    #expect(await eventually { model.preview.isRunning })
  }

  @Test("the words the recognizer hears appear while the take records, and go with the take")
  func wordsAppear() async {
    let engine = FakeTakeEngine()
    let model = panel([.final("Buy milk."), .volatile("and")], engine: engine)
    await record(model)
    engine.level(0.5)
    #expect(await eventually { model.preview.finalized == "Buy milk." })
    engine.level(0.5)
    #expect(await eventually { model.preview.volatile == "and" })
    model.toggle()
    await model.settled()
    #expect(model.phase == .idle)
    #expect(model.preview.finalized.isEmpty && model.preview.volatile.isEmpty && !model.preview.isRunning)
  }

  @Test("a recognizer that fails clears the row and the take ends as queued")
  func failingRecognizer() async {
    let engine = FakeTakeEngine()
    let model = panel([.volatile("one"), .fail], engine: engine)
    await record(model)
    engine.level(0.5)
    #expect(await eventually { model.preview.volatile == "one" })
    engine.level(0.5)
    #expect(await eventually { !model.preview.isRunning })
    #expect(model.preview.finalized.isEmpty && model.preview.volatile.isEmpty)
    #expect(model.isRecording)
    model.stop()
    await model.settled()
    #expect(model.phase == .idle)
    #expect(engine.calls == ["start", "stop"])
  }

  @Test("a recognizer that is not available shows no row")
  func unavailableRecognizer() async throws {
    let engine = FakeTakeEngine()
    let model = panel([.volatile("never")], available: false, engine: engine)
    model.toggle()
    await model.settled()
    for _ in 0..<5 {
      engine.level(0.5)
      try await Task.sleep(for: .milliseconds(40))
    }
    #expect(model.isRecording && !model.preview.isRunning)
    #expect(model.preview.finalized.isEmpty && model.preview.volatile.isEmpty)
  }

  @Test("a second take starts without the first one's words")
  func secondTake() async {
    let engine = FakeTakeEngine()
    let model = panel([.final("First.")], engine: engine)
    await record(model)
    engine.level(0.5)
    #expect(await eventually { model.preview.finalized == "First." })
    model.cancel()
    await model.settled()
    await record(model)
    #expect(model.preview.finalized.isEmpty && model.preview.volatile.isEmpty)
    engine.level(0.5)
    #expect(await eventually { model.preview.finalized == "First." })
  }

  @Test("Cancel during a start leaves no preview running")
  func cancelDuringStart() async {
    let engine = FakeTakeEngine()
    engine.stallStart(true)
    let model = panel([.volatile("never")], engine: engine)
    model.toggle()
    #expect(await eventually { engine.calls == ["start"] })
    model.cancel()
    #expect(await eventually { model.phase == .idle })
    // The cleanup of the abandoned start waits for the start to return, so `settled()` only returns after the release.
    engine.releaseStart()
    await model.settled()
    engine.level(0.5)
    #expect(model.phase == .idle)
    #expect(!model.preview.isRunning && model.preview.volatile.isEmpty)
  }

  @Test("the words appear in no log line")
  func wordsAreNeverLogged() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "iris-panel-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    let log = MacTelemetry.makeDeviceLog(fake: true, credentials: InMemoryCredentialStore(), dump: file)
    let engine = FakeTakeEngine()
    let model = panel([.final("Zebra crossing.")], engine: engine, log: log)
    await record(model)
    engine.level(0.5)
    #expect(await eventually { model.preview.finalized == "Zebra crossing." })
    model.stop()
    await model.settled()
    await log.flush()
    let text = try String(contentsOf: file, encoding: .utf8)
    #expect(text.contains("preview.first_words"))
    #expect(!text.contains("Zebra"))
  }
}
