#if os(iOS)
  import SnapshotTesting
  import SwiftUI
  import Testing

  @testable import IrisUI

  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct ComposerSnapshotTests {
    @Test("the empty field shows its placeholder, with no frame", .tags(.snapshot))
    func emptyField() {
      let field = ComposerField(text: .constant(""), placeholder: "What should Iris do?")
        .padding(Theme.Spacing.lg)
      SnapshotSupport.assertLightAndDark(field, width: 390, height: 200)
    }

    @Test("a typed memo reads as plain text on the sheet", .tags(.snapshot))
    func filledField() {
      let field = ComposerField(
        text: .constant("Router bestellen und Netzwerkplan prüfen. Erinnere mich Freitag an die Rechnung."),
        placeholder: "What should Iris do?"
      )
      .padding(Theme.Spacing.lg)
      SnapshotSupport.assertLightAndDark(field, width: 390, height: 200)
    }
  }
#endif
