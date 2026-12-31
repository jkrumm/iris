#if os(iOS)
  import SnapshotTesting
  import SwiftUI
  import Testing

  @testable import IrisUI

  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct HistoryNoticeSnapshotTests {
    @Test("the offline line with its Retry", .tags(.snapshot))
    func offline() {
      let notice = HistoryNotice(text: "Offline. As of 09:21") {}
        .padding(Theme.Spacing.screenMargin)
      SnapshotSupport.assertLightAndDark(notice, width: 390, height: 60)
    }

    @Test("the placeholder rows of a list that is loading", .tags(.snapshot))
    func placeholder() {
      let rows = HistoryPlaceholderRows()
        .padding(.horizontal, Theme.Spacing.screenMargin)
      SnapshotSupport.assertLightAndDark(rows, width: 390, height: 240)
    }
  }
#endif
