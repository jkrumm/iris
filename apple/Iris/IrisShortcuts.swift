import AppIntents

/// The phrases Siri, Spotlight and the Shortcuts app know Iris by; the German ones are in `AppShortcuts.xcstrings`.
struct IrisShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: StartMemoIntent(),
      phrases: ["Record with \(.applicationName)", "Start a recording with \(.applicationName)"],
      shortTitle: "Record", systemImageName: "mic.fill")
    AppShortcut(
      intent: StartTranscribeIntent(),
      phrases: ["Transcribe with \(.applicationName)", "Start a transcript with \(.applicationName)"],
      shortTitle: "Transcribe", systemImageName: "text.alignleft")
    AppShortcut(
      intent: CallHermesIntent(),
      phrases: ["Call Hermes with \(.applicationName)", "Call \(.applicationName)"],
      shortTitle: "Call Hermes", systemImageName: "phone.fill")
  }
}
