#if os(iOS)
  import SnapshotTesting
  import SwiftUI
  import Testing

  @testable import IrisUI

  /// What a transcript row looks like inside a real `List`, the way `HistoryView` builds it (insets, link, Copy beside it): the
  /// faults of the old footer only showed there, in the row's height and in the space under the Copy line. German strings,
  /// the way the owner reads them.
  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct HistoryTranscriptListSnapshotTests {
    private struct Entry: Identifiable, Hashable {
      let id: Int
      let title: String
      let time: String
      let duration: String?
      let chat: String?
      var isTranscript: Bool { chat == nil }
    }

    private static let entries = [
      Entry(id: 1, title: "Einkaufsliste für das Wochenende", time: "09:33", duration: "7 s", chat: nil),
      Entry(
        id: 2, title: "Nur ein Gedanke für später: die Aufnahme beim Anruf nicht abbrechen, sondern pausieren",
        time: "07:43", duration: "13 s", chat: nil),
      Entry(
        id: 3, title: "Welcher Index passt zur Herd-Abfrage?", time: "07:12", duration: "38 s",
        chat: "Ein zusammengesetzter Index auf (herd_id, created_at) reicht."),
      Entry(id: 4, title: "Wochenplanung mit dem Team", time: "16:10", duration: "42 Min.", chat: nil),
    ]

    /// The list rows of `HistoryView`: a transcript with Copy beside its link and tighter insets, a chat as before.
    @ViewBuilder private static func cell(_ entry: Entry, showsGlyph: Bool) -> some View {
      if entry.isTranscript {
        HistoryRowCell(onCopy: {}) {
          NavigationLink(value: entry.id) {
            HistoryRow(
              status: .settled(kind: "Transkript", dot: Theme.Ink.faint, duration: entry.duration),
              headline: entry.title, timeText: entry.time,
              layout: .transcript(duration: entry.duration, showsGlyph: showsGlyph))
          }
          .navigationLinkIndicatorVisibility(.hidden)
        }
        .listRowInsets(insets(vertical: Theme.Spacing.rowVerticalCompact))
        .listRowBackground(HistoryRowBackground(needsAttention: false))
      } else {
        NavigationLink(value: entry.id) {
          HistoryRow(
            status: .settled(kind: "Chat", dot: KindPalette.color(forKind: "Chat"), duration: entry.duration),
            headline: entry.title, secondary: entry.chat, timeText: entry.time, isThread: true)
        }
        .listRowInsets(insets(vertical: Theme.Spacing.rowVertical))
        .listRowBackground(HistoryRowBackground(needsAttention: false))
      }
    }

    private static func insets(vertical: CGFloat) -> EdgeInsets {
      EdgeInsets(
        top: vertical, leading: Theme.Spacing.screenMargin, bottom: vertical, trailing: Theme.Spacing.screenMargin)
    }

    private func list(_ entries: [Entry], showsGlyph: Bool) -> some View {
      NavigationStack {
        List {
          Section {
            ForEach(entries) { Self.cell($0, showsGlyph: showsGlyph) }
          } header: {
            Text(verbatim: "HEUTE")
              .themeFont(.caption, weight: .semibold)
              .foregroundStyle(Theme.Ink.muted)
              .padding(.top, Theme.Spacing.sectionTop)
              .padding(.bottom, Theme.Spacing.sectionBottom)
              .padding(.horizontal, Theme.Spacing.screenMargin)
              .frame(maxWidth: .infinity, alignment: .leading)
              .listRowInsets(EdgeInsets())
          }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListHeaderHeight, 0)
        .environment(\.defaultMinListRowHeight, 0)
        .listSectionSpacing(.custom(0))
        .scrollContentBackground(.hidden)
        .background(Theme.Surface.background)
        .navigationDestination(for: Int.self) { Text(verbatim: "\($0)") }
        .toolbar(.hidden, for: .navigationBar)
      }
      .environment(\.locale, Locale(identifier: "de"))
    }

    private var transcripts: [Entry] { Self.entries.filter(\.isTranscript) }

    @Test("Transcripts in a List: two tight lines, Copy at the right edge", .tags(.snapshot))
    func transcriptsList() {
      SnapshotSupport.assertLightAndDark(list(transcripts, showsGlyph: false), width: 390, height: 330)
    }

    @Test("All in a List: a transcript carries the text glyph, a chat keeps its answer line", .tags(.snapshot))
    func allList() {
      SnapshotSupport.assertLightAndDark(list(Self.entries, showsGlyph: true), width: 390, height: 400)
    }

    @Test("Transcripts in a List at accessibility size wrap their title and keep Copy", .tags(.snapshot))
    func transcriptsListAccessibility() {
      SnapshotSupport.assertLightAndDark(
        list(transcripts, showsGlyph: false).dynamicTypeSize(.accessibility3), width: 390, height: 760)
    }

    @Test("All in a List at accessibility size", .tags(.snapshot))
    func allListAccessibility() {
      SnapshotSupport.assertLightAndDark(
        list(Self.entries, showsGlyph: true).dynamicTypeSize(.accessibility3), width: 390, height: 1000)
    }

    @Test("a transcript row is at most 64 pt high at the default text size")
    func rowHeight() {
      let row = HistoryRowCell(onCopy: {}) {
        HistoryRow(
          status: .settled(kind: "Transkript", dot: Theme.Ink.faint, duration: "7 s"),
          headline: "Nur ein Gedanke für später: die Aufnahme beim Anruf nicht abbrechen", timeText: "07:43",
          layout: .transcript(duration: "7 s", showsGlyph: true))
      }
      .padding(.horizontal, Theme.Spacing.screenMargin)
      .padding(.vertical, Theme.Spacing.rowVerticalCompact)
      .frame(width: 390)
      .environment(\.dynamicTypeSize, .large)
      let host = UIHostingController(rootView: row)
      let height = host.sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude)).height
      #expect(height <= 64, "a transcript row is \(height) pt high")
      #expect(height >= Theme.Spacing.tapTarget, "the Copy target fits inside the row")
    }
  }
#endif
