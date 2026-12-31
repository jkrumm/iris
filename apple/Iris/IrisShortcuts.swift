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
    AppShortcut(
      intent: AskIrisIntent(),
      phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) a question"],
      shortTitle: "Ask Iris", systemImageName: "questionmark.bubble")
    // No title in the phrase: a phrase with a parameter would put the titles into Spotlight. Siri asks for it.
    AppShortcut(
      intent: OpenConversationIntent(),
      phrases: ["Open a conversation in \(.applicationName)", "Show a conversation in \(.applicationName)"],
      shortTitle: "Open conversation", systemImageName: "bubble.left.and.bubble.right")
  }
}
