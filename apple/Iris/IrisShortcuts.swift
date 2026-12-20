import AppIntents

/// The phrases Siri and the Shortcuts app know Iris by; the German ones are in `AppShortcuts.xcstrings`.
struct IrisShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: CallHermesIntent(),
      phrases: ["Call Hermes with \(.applicationName)", "Call \(.applicationName)"],
      shortTitle: "Call Hermes", systemImageName: "phone.fill")
  }
}
