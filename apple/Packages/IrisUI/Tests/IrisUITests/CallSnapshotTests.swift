#if os(iOS)
  import SwiftUI
  import Testing

  @testable import IrisUI

  /// The call screen and bar in German, as the owner sees them, light and dark.
  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct CallSnapshotTests {
    private static let labels = CallScreenLabels(
      title: "Hermes", connecting: "Verbinde …", listening: "Hört zu", held: "Gehalten", ending: "Beende …", you: "Du",
      hermes: "Hermes", mute: "Stummschalten", unmute: "Stummschaltung aus", speaker: "Lautsprecher",
      speakerOff: "Lautsprecher aus", end: "Anruf beenden", minimize: "Zurück zur App", openHint: "Öffnet den Anruf")

    private static let sentence = CallSentence(
      speaker: .hermes, text: "Du hast heute zwei Termine, die Übersicht steht im Gespräch.")

    private func screen(_ state: CallScreenState) -> some View {
      CallScreen(
        state: state, labels: Self.labels, onMinimize: {}, onToggleMute: {}, onToggleSpeaker: {}, onEnd: {})
    }

    @Test("the call screen while nobody speaks", .tags(.snapshot))
    func screenIdle() {
      let state = CallScreenState(
        phase: .live, start: CaptureSamples.start, frozenAt: CaptureSamples.now, speaking: .nobody,
        levels: Array(repeating: 0.08, count: 44))
      SnapshotSupport.assertLightAndDark(screen(state), width: 390, height: 780)
    }

    @Test("the call screen while Hermes works: its line and the last sentence", .tags(.snapshot))
    func screenWorking() {
      let state = CallScreenState(
        phase: .live, start: CaptureSamples.start, frozenAt: CaptureSamples.now, speaking: .hermes,
        levels: CaptureSamples.levels, activity: "Ich schaue in den Kalender", sentence: Self.sentence)
      SnapshotSupport.assertLightAndDark(screen(state), width: 390, height: 780)
    }

    @Test("the call screen muted, on the speaker, with the owner's sentence", .tags(.snapshot))
    func screenMutedOnSpeaker() {
      let state = CallScreenState(
        phase: .live, start: CaptureSamples.start, frozenAt: CaptureSamples.now, speaking: .you,
        levels: CaptureSamples.levels,
        sentence: CallSentence(speaker: .you, text: "Wie sieht mein Tag aus?"), isMuted: true, isSpeaker: true)
      SnapshotSupport.assertLightAndDark(screen(state), width: 390, height: 780)
    }

    @Test("the call screen while the line opens, and a failure in words", .tags(.snapshot))
    func screenConnecting() {
      let state = CallScreenState(
        phase: .connecting, levels: Array(repeating: 0.08, count: 44),
        notice: "Kein Netz. Prüfe deine Verbindung und versuche es noch einmal.")
      SnapshotSupport.assertLightAndDark(screen(state), width: 390, height: 780)
    }

    private func bar(_ state: CallScreenState) -> some View {
      CallBar(state: state, labels: Self.labels, onOpen: {}, onEnd: {})
        .padding(Theme.Spacing.lg)
    }

    @Test("the bar of a running call", .tags(.snapshot))
    func barRunning() {
      let state = CallScreenState(phase: .live, start: CaptureSamples.start, frozenAt: CaptureSamples.now)
      SnapshotSupport.assertLightAndDark(bar(state), width: 390, height: 84)
    }

    @Test("the bar of a call while Hermes works, and of a muted one", .tags(.snapshot))
    func barWorkingAndMuted() {
      let working = CallScreenState(
        phase: .live, start: CaptureSamples.start, frozenAt: CaptureSamples.now,
        activity: "Ich schaue in den Kalender")
      let muted = CallScreenState(
        phase: .live, start: CaptureSamples.start, frozenAt: CaptureSamples.now, isMuted: true)
      SnapshotSupport.assertLightAndDark(
        VStack(spacing: 0) {
          bar(working)
          bar(muted)
        }, width: 390, height: 168)
    }
  }
#endif
