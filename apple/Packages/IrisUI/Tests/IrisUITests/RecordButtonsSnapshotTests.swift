#if os(iOS)
  import SnapshotTesting
  import SwiftUI
  import Testing

  @testable import IrisUI

  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct RecordButtonsSnapshotTests {
    /// The German titles the app passes in; the row is as wide as the bar of the pinned simulator.
    private func row(_ size: DynamicTypeSize) -> some View {
      func item(_ title: String, _ systemImage: String, _ identifier: String) -> RecordButtonItem {
        RecordButtonItem(
          title: title, systemImage: systemImage, accessibilityLabel: title, accessibilityHint: "",
          identifier: identifier, action: {})
      }
      return RecordButtons(
        primary: item("Hermes", "mic.fill", "record.start"),
        secondaries: [item("Transkript", "text.alignleft", "record.transcribe"), item("Text", "pencil", "record.text")]
      )
      .environment(\.dynamicTypeSize, size)
      .padding(.horizontal, Theme.Spacing.barInset)
    }

    @Test("the capsules are as wide as their labels, centred, at the default text size", .tags(.snapshot))
    func defaultSize() {
      SnapshotSupport.assertFitting(row(.large), width: 402)
    }

    @Test("at the capped large text size the secondaries are circles and no title is cut", .tags(.snapshot))
    func largeText() {
      SnapshotSupport.assertFitting(row(.accessibility5), width: 402)
    }
  }
#endif
