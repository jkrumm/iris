#if os(iOS)
  import SnapshotTesting
  import SwiftUI
  import Testing

  @testable import IrisUI

  /// History with topics: the chip row under the switch (none, three, twelve topics) and the rows of both styles, a chat and a transcript,
  /// with the emoji of their topic, and the suggestion under a first answer.
  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct TopicSnapshotTests {
    private static let three = [
      TopicChipItem(id: "1", emoji: "🗾", name: "Japan"), TopicChipItem(id: "2", emoji: "🏠", name: "Haus"),
      TopicChipItem(id: "3", emoji: "🌱", name: "Garten"),
    ]

    private static let twelve =
      three + [
        TopicChipItem(id: "4", emoji: "🧾", name: "Steuer"), TopicChipItem(id: "5", emoji: "🧳", name: "Lissabon"),
        TopicChipItem(id: "6", emoji: "🚗", name: "Auto"), TopicChipItem(id: "7", emoji: "🍳", name: "Rezepte"),
        TopicChipItem(id: "8", emoji: "📚", name: "Lesen"), TopicChipItem(id: "9", emoji: "🏃", name: "Sport"),
        TopicChipItem(id: "10", emoji: "🎁", name: "Geschenke"), TopicChipItem(id: "11", emoji: "🎵", name: "Musik"),
        TopicChipItem(id: "12", emoji: "💼", name: "Arbeit"),
      ]

    /// The list as History draws it under the switch: the chip row (only with topics), a chat row and a transcript row.
    private func list(topics: [TopicChipItem], emoji: String?) -> some View {
      VStack(alignment: .leading, spacing: 0) {
        if !topics.isEmpty {
          TopicChipRow(items: topics, onSelect: { _ in }, onAdd: {})
            .padding(.vertical, Theme.Spacing.sm)
        }
        HistoryRow(
          status: .settled(kind: "Chat", dot: KindPalette.color(forKind: "Chat"), duration: nil),
          headline: "Flüge nach Tokio vergleichen", secondary: "Direkt ab Frankfurt ist am Dienstag am günstigsten",
          timeText: "9:46", isThread: true, topicEmoji: emoji
        )
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.vertical, Theme.Spacing.rowVertical)
        HistoryRow(
          status: .settled(kind: "Note", dot: KindPalette.color(forKind: "Note"), duration: "38 s"),
          headline: "Hotel in Kyoto: zwei Nächte, Frühstück dabei", timeText: "9:21",
          layout: .transcript(duration: "38 s", showsGlyph: true), topicEmoji: emoji
        )
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.vertical, Theme.Spacing.rowVertical)
      }
    }

    @Test("no topic: no chip row and rows without an emoji", .tags(.snapshot))
    func none() {
      SnapshotSupport.assertLightAndDark(list(topics: [], emoji: nil), width: 390, height: 190)
    }

    @Test("three topics: the chips, and the rows of both styles with their emoji", .tags(.snapshot))
    func three3() {
      SnapshotSupport.assertLightAndDark(list(topics: Self.three, emoji: "🗾"), width: 390, height: 240)
    }

    @Test("twelve topics: the chip row scrolls sideways past the screen edge", .tags(.snapshot))
    func twelve12() {
      SnapshotSupport.assertLightAndDark(list(topics: Self.twelve, emoji: "🏠"), width: 390, height: 240)
    }

    @Test("the suggestion under the first answer: one quiet line with Yes and a cross", .tags(.snapshot))
    func suggestion() {
      SnapshotSupport.assertLightAndDark(
        TopicSuggestionLine(emoji: "✈️", name: "Japan", onAccept: {}, onDismiss: {})
          .padding(.horizontal, Theme.Spacing.screenMargin),
        width: 390, height: 60)
    }
  }
#endif
