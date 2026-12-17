#if os(iOS)
  import IrisCore
  import SnapshotTesting
  import SwiftUI
  import Testing

  @testable import IrisUI

  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct TakeSnapshotTests {
    private func banner(paused: Bool = false, detail: String? = nil) -> some View {
      TakeBanner(
        isPaused: paused, start: CaptureSamples.start, frozenAt: CaptureSamples.now,
        title: "Auto · iPhone Microphone", detail: detail, stopLabel: "Stop", openHint: "Opens the recording",
        onOpen: {}, onStop: {}
      )
      .padding(Theme.Spacing.lg)
    }

    @Test("the banner of a running take", .tags(.snapshot))
    func bannerRecording() {
      SnapshotSupport.assertLightAndDark(banner(), width: 390, height: 84)
    }

    @Test("the banner of a paused take with earlier memos still sending", .tags(.snapshot))
    func bannerPaused() {
      SnapshotSupport.assertLightAndDark(banner(paused: true, detail: "2 sending"), width: 390, height: 96)
    }

    private func screen(paused: Bool, notice: String? = nil, preview: LiveTranscriptText? = nil) -> some View {
      TakeScreen(
        isPaused: paused, start: CaptureSamples.start, frozenAt: CaptureSamples.now, modeLabel: "Auto",
        inputName: "iPhone Microphone", levels: CaptureSamples.levels, notice: notice, preview: preview,
        labels: CaptureSamples.labels,
        onMinimize: {}, onPickInput: {}, onTogglePause: {}, onStop: {}, onDiscard: {})
    }

    @Test("the take screen while recording", .tags(.snapshot))
    func screenRecording() {
      SnapshotSupport.assertLightAndDark(screen(paused: false), width: 390, height: 780)
    }

    @Test(
      "the take screen with the live transcript: settled text primary, still-changing text secondary", .tags(.snapshot))
    func screenWithPreview() {
      let preview = LiveTranscriptText(
        finalized: "Remind me to call the dentist on Monday. And move the Thursday meeting to the afternoon.",
        volatile: "Also tell Anna the")
      SnapshotSupport.assertLightAndDark(screen(paused: false, preview: preview), width: 390, height: 780)
    }

    @Test("the take screen with a long live transcript keeps the newest lines in view", .tags(.snapshot))
    func screenWithLongPreview() {
      let sentence = "The quarterly numbers look better than last time, so the plan stays as it is."
      let preview = LiveTranscriptText(
        finalized: Array(repeating: sentence, count: 6).joined(separator: " "), volatile: "Next we should")
      SnapshotSupport.assertLightAndDark(screen(paused: false, preview: preview), width: 390, height: 780)
    }

    private static let presets = PresetCatalog(items: [
      ModelPreset(id: "standard", label: "Standard", detail: "Fast and cheap, for everyday memos", isDefault: true),
      ModelPreset(id: "smart", label: "Smart", detail: "A stronger model for a harder request"),
      ModelPreset(id: "thorough", label: "Thorough", detail: "The stronger model, thinking longer"),
    ])

    /// The take screen with the model chip beside a microphone whose German name is as long as one gets (a Bluetooth headset
    /// named after its owner): the name gives way, the chip keeps its place and its width.
    private func screen(preset id: String?) -> some View {
      let catalog = Self.presets
      let current = catalog.shown(chosen: id) ?? catalog.items[0]
      return TakeScreen(
        isPaused: false, start: CaptureSamples.start, frozenAt: CaptureSamples.now, modeLabel: "Auto",
        inputName: "AirPods Pro von Johannes Müller-Lüdenscheidt (Bluetooth-Freisprecheinrichtung)",
        levels: CaptureSamples.levels,
        presetChip: PresetChip(
          current: current, options: catalog.options(chosen: id), isAboveDefault: catalog.isAboveDefault(current),
          style: .glass, onSelect: { _ in }),
        labels: CaptureSamples.labels,
        onMinimize: {}, onPickInput: {}, onTogglePause: {}, onStop: {}, onDiscard: {})
    }

    @Test("the take screen with the model chip on the default, beside a long German microphone name", .tags(.snapshot))
    func screenWithDefaultPreset() {
      SnapshotSupport.assertLightAndDark(screen(preset: nil), width: 390, height: 780)
    }

    @Test("the take screen with the model chip tinted: a preset above the default", .tags(.snapshot))
    func screenWithStrongerPreset() {
      SnapshotSupport.assertLightAndDark(screen(preset: "smart"), width: 390, height: 780)
    }

    @Test("the take screen while paused, with a notice", .tags(.snapshot))
    func screenPaused() {
      SnapshotSupport.assertLightAndDark(
        screen(paused: true, notice: "The recording is paused by a call."), width: 390, height: 780)
    }
  }
#endif
