import Foundation
import IrisCapture
import IrisCore
import Testing

@testable import Iris

private let standard = ModelPreset(id: "standard", label: "Standard", detail: "Everyday", isDefault: true)
private let smart = ModelPreset(id: "smart", label: "Smart", detail: "A harder request")

/// What the take screen's and the composer's chip show and send: the pick lives in the take's request, so a new take starts at the
/// default; no presets means no chip; a preset the server removed shows as the default.
@MainActor
@Suite("Model chip")
struct PresetChipTests {
  let client = FakeAPIClient(now: { MemoFactory.now })

  private func store(_ items: [ModelPreset]) -> PresetStore {
    PresetStore(client: client, cache: InMemoryPresetCache(PresetCatalog(items: items)))
  }

  private func takeModel(presets: PresetStore) -> TakeModel {
    let rig = OutboxRig(client: client)
    let controller = TakeController(
      stack: rig.stack,
      liveActivity: TakeLiveActivityCoordinator(
        activity: RecordingLiveActivity(), stack: rig.stack, created: rig.created),
      outbox: rig.service, microphone: nil, canRecord: true, isConfigured: { true }, requestPermission: { true },
      preview: nil)
    return TakeModel(controller: controller, presets: presets)
  }

  private func snapshot(mode: String = "hermes", preset: String? = nil) -> TakeState {
    var take = TakeState.idle
    take.phase = .recording
    take.memoID = MemoID()
    take.startedAt = Date(timeIntervalSince1970: 1_800_000_000)
    take.request = TakeRequest(mode: mode, title: "Voice memo", preset: preset)
    return take
  }

  @Test("a take shows the default until a preset is picked; a stronger one tints the chip")
  func defaultThenPick() {
    let take = takeModel(presets: store([standard, smart]))
    take.apply(snapshot())
    #expect(take.offersPreset && take.shownPreset == standard && !take.isPresetAboveDefault)

    take.apply(snapshot(preset: "smart"))
    #expect(take.shownPreset == smart && take.isPresetAboveDefault)
    #expect(take.presetOptions.map(\.isSelected) == [false, true])
  }

  @Test("the next take is back at the default")
  func nextTakeResets() {
    let take = takeModel(presets: store([standard, smart]))
    take.apply(snapshot(preset: "smart"))
    take.apply(.idle)
    take.apply(snapshot())
    #expect(take.shownPreset == standard)
  }

  @Test("a server without presets and a Transcribe take have no chip")
  func noChip() {
    let none = takeModel(presets: store([]))
    none.apply(snapshot())
    #expect(!none.offersPreset && none.shownPreset == nil)

    let transcribe = takeModel(presets: store([standard, smart]))
    transcribe.apply(snapshot(mode: "transcribe"))
    #expect(!transcribe.offersPreset)
  }

  @Test("a preset the server removed shows as the default")
  func removedPreset() {
    let take = takeModel(presets: store([standard, smart]))
    take.apply(snapshot(preset: "gone"))
    #expect(take.shownPreset == standard && !take.isPresetAboveDefault)
  }

  @Test("a typed memo carries the pick, drops one the server removed, and the next memo is back at the default")
  func composerSends() async throws {
    let rig = OutboxRig(client: client)
    let composer = ComposerModel(
      request: ComposerRequest(), outbox: rig.service, presets: store([standard, smart]), now: { MemoFactory.now })
    composer.text = "first"
    composer.chosenPreset = "smart"
    _ = await composer.send()
    #expect(composer.chosenPreset == nil, "the next memo starts at the default")

    composer.text = "second"
    composer.chosenPreset = "gone"
    _ = await composer.send()

    let presets = await client.calls.compactMap { call -> String?? in
      guard case .createTextMemo(let request) = call else { return nil }
      return .some(request.preset)
    }
    #expect(presets == ["smart", nil])
  }

  @Test("a Transcribe memo never carries a preset")
  func transcribeSendsNone() async throws {
    let rig = OutboxRig(client: client)
    let composer = ComposerModel(
      request: ComposerRequest(), outbox: rig.service, presets: store([standard, smart]), now: { MemoFactory.now })
    composer.text = "only the words"
    composer.chosenPreset = "smart"
    _ = await composer.send(mode: .transcribe)

    let sent = await client.calls.compactMap { call -> CreateTextMemoRequest? in
      guard case .createTextMemo(let request) = call else { return nil }
      return request
    }
    #expect(sent.map(\.preset) == [nil])
  }

  @Test("a reply sent through the typed path carries the id it was handed")
  func replyCarriesThePick() async throws {
    let rig = OutboxRig(client: client)
    let composer = ComposerModel(request: .reply(toThread: "gone"), outbox: rig.service, now: { MemoFactory.now })
    composer.chosenPreset = "smart"
    composer.text = "continue"
    _ = await composer.send()
    let sent = await client.calls.compactMap { call -> CreateTextMemoRequest? in
      guard case .createTextMemo(let request) = call else { return nil }
      return request
    }
    #expect(sent.first?.preset == "smart")
  }
}
