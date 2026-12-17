#if os(iOS)
  import SnapshotTesting
  import SwiftUI
  import Testing

  @testable import IrisUI

  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct HistoryRowSnapshotTests {
    private func row(
      _ status: HistoryRowStatus, headline: String, secondary: String? = nil, time: String = "9:21",
      needsAttention: Bool = false, done: Bool = false, favorite: Bool = false, thread: Bool = false,
      badge: String? = nil, unread: Bool = false, length: String? = nil, copy: (() -> Void)? = nil
    ) -> some View {
      VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
        HistoryRow(
          status: status, headline: headline, secondary: secondary, timeText: time, isDone: done,
          isFavorite: favorite, isThread: thread, kindBadge: badge, isUnread: unread)
        // A transcript's length and Copy sit under the row's link (`HistoryView.cell`).
        if length != nil || copy != nil { HistoryTranscriptFooter(lengthText: length, onCopy: copy) }
      }
      // The list's row insets (`HistoryView.rowInsets`): the row itself carries no padding.
      .padding(.horizontal, Theme.Spacing.screenMargin)
      .padding(.vertical, Theme.Spacing.rowVertical)
      .background { HistoryRowBackground(needsAttention: needsAttention) }
    }

    @Test("a settled row: kind, audio length, summary line", .tags(.snapshot))
    func settled() {
      SnapshotSupport.assertLightAndDark(
        row(
          .settled(kind: "Answer", dot: KindPalette.color(forKind: "Answer"), duration: "38 s"),
          headline: "Wochenplan abgestimmt, Release am Donnerstag",
          secondary: "Montag PR-Review, Mittwoch Feature-Freeze, Donnerstag Release"),
        width: 390, height: 120)
    }

    @Test("a chat row carries a speech bubble next to the time", .tags(.snapshot))
    func chatThread() {
      SnapshotSupport.assertLightAndDark(
        row(
          .settled(kind: "Chat", dot: KindPalette.color(forKind: "Chat"), duration: "14 s"),
          headline: "Which Postgres index fits the herd snapshot query?", time: "9:46", favorite: true, thread: true),
        width: 390, height: 100)
    }

    @Test("a failed row names the step and the retry", .tags(.snapshot))
    func failed() {
      SnapshotSupport.assertLightAndDark(
        row(
          .alert(label: "Failed · summarize", color: Theme.Status.bad),
          headline: "Prompt an Tab dotfiles: Brewfile um xcodegen ergänzen",
          secondary: "agw job failed (upstream 503) — retry from summarize", time: "9:31"),
        width: 390, height: 120)
    }

    @Test("a row in flight says Acting", .tags(.snapshot))
    func inFlight() {
      SnapshotSupport.assertLightAndDark(
        row(
          .inFlight(kind: "Task", dot: KindPalette.color(forKind: "Task"), label: "Acting"),
          headline: "Which Postgres index fits the herd snapshot query?", time: "9:46"),
        width: 390, height: 100)
    }

    @Test("an in-flight row shows one dash per step, filled as steps finish", .tags(.snapshot))
    func inFlightProgress() {
      SnapshotSupport.assertLightAndDark(
        row(
          .inFlight(
            kind: "Task", dot: KindPalette.color(forKind: "Task"), label: "Acting",
            progress: StepProgress(completed: 3, total: 5)),
          headline: "Which Postgres index fits the herd snapshot query?", time: "9:46"),
        width: 390, height: 100)
    }

    @Test("at accessibility XL the status label keeps its word whole", .tags(.snapshot))
    func inFlightAccessibilityXL() {
      SnapshotSupport.assertLightAndDark(
        row(
          .inFlight(kind: "Answer", dot: KindPalette.color(forKind: "Answer"), label: "Wird ausgeführt"),
          headline: "Wochenplan abgestimmt, Release am Donnerstag", time: "9:46"
        )
        .dynamicTypeSize(.accessibility3),
        width: 390, height: 260)
    }

    @Test("at accessibility5 the status label still keeps its words whole", .tags(.snapshot))
    func inFlightAccessibility5() {
      SnapshotSupport.assertLightAndDark(
        row(
          .inFlight(kind: "Answer", dot: KindPalette.color(forKind: "Answer"), label: "Wird ausgeführt"),
          headline: "Wochenplan abgestimmt, Release am Donnerstag", time: "9:46"
        )
        .dynamicTypeSize(.accessibility5),
        width: 390, height: 360)
    }

    @Test("a recording row shows a red dot and the take's title, no kind", .tags(.snapshot))
    func recording() {
      SnapshotSupport.assertLightAndDark(
        row(.recording(label: "Recording", color: Theme.Status.bad), headline: "Recording…", time: "9:52"),
        width: 390, height: 100)
    }

    @Test("a done favorite is dimmed with a check and a star", .tags(.snapshot))
    func doneFavorite() {
      SnapshotSupport.assertLightAndDark(
        row(
          .settled(kind: "Github issue", dot: KindPalette.color(forKind: "Github issue"), duration: "21 s"),
          headline: "Docs tab adds a troubleshooting section for upload retries", done: true, favorite: true),
        width: 390, height: 100)
    }

    // The rows below are the German strings the owner reads: History in Chats, Transcripts and a search.

    @Test("a chat row is the title, the answer's first line and the time: no kind, no grey dot", .tags(.snapshot))
    func chatTitleAndAnswer() {
      SnapshotSupport.assertLightAndDark(
        row(
          .settled(kind: "Chat", dot: KindPalette.color(forKind: "Chat"), duration: "38 s"),
          headline: "Welcher Index passt zur Herd-Abfrage?",
          secondary: "Ein zusammengesetzter Index auf (herd_id, created_at) reicht.", time: "9:46"),
        width: 390, height: 100)
    }

    @Test("an unread chat carries one dot before its title", .tags(.snapshot))
    func chatUnread() {
      SnapshotSupport.assertLightAndDark(
        row(
          .settled(kind: "Chat", dot: KindPalette.color(forKind: "Chat"), duration: nil),
          headline: "Wochenplan abgestimmt, Release am Donnerstag",
          secondary: "Montag PR-Review, Mittwoch Feature-Freeze.", time: "9:21", unread: true),
        width: 390, height: 100)
    }

    @Test("a running conversation shows its current step and its dashes", .tags(.snapshot))
    func chatRunning() {
      SnapshotSupport.assertLightAndDark(
        row(
          .inFlight(
            kind: "Chat", dot: KindPalette.color(forKind: "Chat"), label: "Wird zusammengefasst",
            progress: StepProgress(completed: 2, total: 3)),
          headline: "Welcher Index passt zur Herd-Abfrage?", time: "9:50"),
        width: 390, height: 100)
    }

    @Test("a transcript row is the title, the length and Copy", .tags(.snapshot))
    func transcript() {
      SnapshotSupport.assertLightAndDark(
        row(
          .settled(kind: "Transkript", dot: Theme.Ink.faint, duration: "8 min 12 s"),
          headline: "Notizen zum Gespräch mit dem Steuerberater", time: "17:05",
          length: "8 min 12 s", copy: {}
        )
        .environment(\.locale, Locale(identifier: "de")),
        width: 390, height: 100)
    }

    @Test("a search hit says which kind it is", .tags(.snapshot))
    func searchHits() {
      SnapshotSupport.assertLightAndDark(
        VStack(spacing: 0) {
          row(
            .settled(kind: "Chat", dot: KindPalette.color(forKind: "Chat"), duration: nil),
            headline: "Tomaten und Hafermilch für Samstag", secondary: "Auf die Liste gesetzt.", time: "9:21",
            badge: "Chat")
          row(
            .settled(kind: "Transkript", dot: Theme.Ink.faint, duration: "2 min"),
            headline: "Einkaufsliste fürs Wochenende", time: "8:03", badge: "Transkript",
            length: "2 min", copy: {})
        }
        .environment(\.locale, Locale(identifier: "de")),
        width: 390, height: 190)
    }

    @Test("a transcript at accessibility size keeps its length and Copy readable", .tags(.snapshot))
    func transcriptAccessibility() {
      SnapshotSupport.assertLightAndDark(
        row(
          .settled(kind: "Transkript", dot: Theme.Ink.faint, duration: "8 min 12 s"),
          headline: "Notizen zum Gespräch mit dem Steuerberater", time: "17:05",
          length: "8 min 12 s", copy: {}
        )
        .dynamicTypeSize(.accessibility3)
        .environment(\.locale, Locale(identifier: "de")),
        width: 390, height: 300)
    }
  }
#endif
