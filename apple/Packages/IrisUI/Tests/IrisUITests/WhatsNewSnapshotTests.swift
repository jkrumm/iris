#if os(iOS)
  import SnapshotTesting
  import SwiftUI
  import Testing

  @testable import IrisUI

  /// The What's new sheet after one skipped version and after three, at the iPhone's width and at the Mac window's, and the history screen.
  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct WhatsNewSnapshotTests {
    /// The simulator may run in German; the references are English.
    private static let english = Locale(identifier: "en")

    private static let one = [
      WhatsNewSection(
        kind: "Added",
        rows: [
          WhatsNewRow(text: "The update window now lists everything since the version you had.", version: "0.25.0"),
          WhatsNewRow(text: "Settings has a What's new entry with every release's notes.", version: "0.25.0"),
        ]),
      WhatsNewSection(
        kind: "Fixed",
        rows: [WhatsNewRow(text: "A memo that finished while the app was closed shows its reply.", version: "0.25.0")]),
    ]

    private static let three = [
      WhatsNewSection(
        kind: "Added",
        rows: [
          WhatsNewRow(text: "The update window now lists everything since the version you had.", version: "0.25.0"),
          WhatsNewRow(text: "Spoken replies can read the short summary or the full answer.", version: "0.24.11"),
          WhatsNewRow(text: "A conversation shows its memos' cost in Details.", version: "0.24.9"),
        ]),
      WhatsNewSection(
        kind: "Changed",
        rows: [
          WhatsNewRow(
            text: "Memos are deleted 30 days after the last memo of their conversation, unless it holds a favorite.",
            version: "0.24.11"),
          WhatsNewRow(text: "The record row hides while a screen has its own bottom actions.", version: "0.24.9"),
        ]),
      WhatsNewSection(
        kind: "Fixed",
        rows: [
          WhatsNewRow(text: "A memo that finished while the app was closed shows its reply.", version: "0.25.0"),
          WhatsNewRow(text: "A stalled segment of a finished take no longer strands it.", version: "0.24.9"),
        ]),
    ]

    private static let releases = [
      WhatsNewRelease(
        version: "0.25.0", dateText: "Dec 16, 2026", title: "What's new everywhere",
        sections: [WhatsNewSection(kind: "Added", rows: [WhatsNewRow(text: "The notes of every skipped version.")])]),
      WhatsNewRelease(
        version: "0.24.11", dateText: "Dec 15, 2026", title: nil,
        sections: [
          WhatsNewSection(
            kind: "Changed", rows: [WhatsNewRow(text: "Memos are kept 30 days after their conversation's last memo.")]),
          WhatsNewSection(kind: "Fixed", rows: [WhatsNewRow(text: "The reply player no longer jumps back.")]),
        ]),
    ]

    @Test("one skipped version on the iPhone", .tags(.snapshot))
    func oneVersionPhone() {
      SnapshotSupport.assertLightAndDark(
        WhatsNewView(sections: Self.one) {}.environment(\.locale, Self.english), width: 390, height: 520)
    }

    @Test("three skipped versions on the iPhone", .tags(.snapshot))
    func threeVersionsPhone() {
      SnapshotSupport.assertLightAndDark(
        WhatsNewView(sections: Self.three) {}.environment(\.locale, Self.english), width: 390, height: 780)
    }

    @Test("one skipped version at the Mac window's size", .tags(.snapshot))
    func oneVersionMac() {
      SnapshotSupport.assertLightAndDark(
        WhatsNewView(sections: Self.one) {}.environment(\.locale, Self.english), width: Theme.Spacing.macWhatsNewWidth,
        height: Theme.Spacing.macWhatsNewHeight)
    }

    @Test("three skipped versions at the Mac window's size", .tags(.snapshot))
    func threeVersionsMac() {
      SnapshotSupport.assertLightAndDark(
        WhatsNewView(sections: Self.three) {}.environment(\.locale, Self.english),
        width: Theme.Spacing.macWhatsNewWidth, height: Theme.Spacing.macWhatsNewHeight)
    }

    @Test("the release history by version", .tags(.snapshot))
    func history() {
      SnapshotSupport.assertLightAndDark(
        WhatsNewHistoryView(releases: Self.releases).environment(\.locale, Self.english), width: 390, height: 560)
    }
  }
#endif
