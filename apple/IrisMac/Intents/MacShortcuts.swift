import AppIntents

/// The phrases Siri, Spotlight, the Shortcuts app and launchers know the Mac app by; the German ones are in
/// `Resources/AppShortcuts.xcstrings`.
struct MacShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: AskIrisMacIntent(), phrases: ["Ask \(.applicationName)"],
      shortTitle: "Ask Iris", systemImageName: "questionmark.bubble")
    AppShortcut(
      intent: StartMemoMacIntent(), phrases: ["Start a memo with \(.applicationName)"],
      shortTitle: "Start Memo", systemImageName: "mic.fill")
    // No title in the phrase: a phrase with a parameter would put the titles into Spotlight.
    AppShortcut(
      intent: OpenChatMacIntent(), phrases: ["Open a chat in \(.applicationName)"],
      shortTitle: "Open Chat", systemImageName: "bubble.left.and.bubble.right")
  }
}
