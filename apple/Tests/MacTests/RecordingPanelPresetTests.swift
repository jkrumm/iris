import Foundation
import IrisCore
import Testing

@testable import IrisMac

private let standard = ModelPreset(id: "standard", label: "Standard", detail: "Everyday", isDefault: true)
private let smart = ModelPreset(id: "smart", label: "Smart", detail: "A harder request")

/// The model chip of the recording panel: a pick goes to the running take, and every take starts at the default again.
@MainActor
@Suite("Recording panel model chip")
struct RecordingPanelPresetTests {
  private func harness(items: [ModelPreset] = [standard, smart]) -> (RecordingPanelModel, FakeTakeEngine) {
    let engine = FakeTakeEngine()
    let store = PresetStore(
      client: FakeAPIClient(), cache: InMemoryPresetCache(PresetCatalog(items: items)))
    let model = RecordingPanelModel(
      engine: engine, permission: FakeMicrophonePermission(.granted), isConfigured: { true }, presets: store)
    return (model, engine)
  }

  @Test("the chip shows while a Hermes take records, at the default until a pick; the pick reaches the engine")
  func pickGoesToTheTake() async {
    let (model, engine) = harness()
    #expect(!model.offersPreset, "nothing records yet")
    model.toggle()
    await model.settled()
    #expect(model.offersPreset && model.shownPreset == standard)

    model.select(preset: "smart")
    await model.settled()
    #expect(model.shownPreset == smart && model.isPresetAboveDefault)
    #expect(engine.presets == ["smart"])
  }

  @Test("the next take starts at the default again")
  func nextTakeResets() async {
    let (model, _) = harness()
    model.toggle()
    await model.settled()
    model.select(preset: "smart")
    model.toggle()
    await model.settled()
    #expect(model.phase == .idle)

    model.toggle()
    await model.settled()
    #expect(model.shownPreset == standard && model.preset == nil)
  }

  @Test("a Transcribe take and a server without presets have no chip")
  func noChip() async {
    let (model, _) = harness()
    model.toggle(mode: .transcribe)
    await model.settled()
    #expect(model.isRecording && !model.offersPreset)

    let (bare, _) = harness(items: [])
    bare.toggle()
    await bare.settled()
    #expect(bare.isRecording && !bare.offersPreset)
  }

  @Test("a pick outside a take changes nothing")
  func pickOutsideATake() async {
    let (model, engine) = harness()
    model.select(preset: "smart")
    await model.settled()
    #expect(model.preset == nil && engine.presets.isEmpty)
  }
}
