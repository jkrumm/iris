import Foundation
import IrisCore

/// A run of consecutive memos from one calendar day. History is already newest first, so the sections follow the list order.
struct HistoryDaySection: Identifiable {
  /// The day alone is not an identity: `occurrence` counts the sections of that day in list order (0 for the first), so
  /// two runs of one day never share an id.
  struct ID: Hashable {
    let day: Date
    let occurrence: Int
  }

  let day: Date
  let occurrence: Int
  let memos: [Memo]

  var id: ID { ID(day: day, occurrence: occurrence) }

  static func group(_ memos: [Memo], calendar: Calendar = .current) -> [HistoryDaySection] {
    // Runs are filled in place and turned into sections once: no array is copied per row.
    var runs: [(day: Date, occurrence: Int, memos: [Memo])] = []
    var occurrences: [Date: Int] = [:]
    for memo in memos {
      let day = calendar.startOfDay(for: memo.createdAt)
      if let last = runs.indices.last, runs[last].day == day {
        runs[last].memos.append(memo)
      } else {
        let occurrence = occurrences[day, default: 0]
        occurrences[day] = occurrence + 1
        runs.append((day, occurrence, [memo]))
      }
    }
    return runs.map { HistoryDaySection(day: $0.day, occurrence: $0.occurrence, memos: $0.memos) }
  }

  func title(now: Date = Date(), calendar: Calendar = .current) -> String {
    Self.title(of: day, now: now, calendar: calendar)
  }

  /// "Today", "Yesterday", else "Mon 2 Nov": a day's name wherever one is shown (History's headers, a thread's dividers).
  static func title(of day: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
    if calendar.isDate(day, inSameDayAs: now) { return String(localized: "Today", comment: "History day header") }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
      return String(localized: "Yesterday", comment: "History day header")
    }
    return day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
  }
}

/// One block of the iPhone's History list. In Chats the conversations that are still running come first, then the favorites under
/// "Pinned", then the days as ever; Transcripts and All are the days alone, and so is a search.
struct HistoryListSection: Identifiable {
  enum Kind: Hashable {
    case running
    case pinned
    case day(HistoryDaySection.ID)
  }

  let kind: Kind
  /// The day of a `.day` section.
  let day: Date?
  let memos: [Memo]

  var id: Kind { kind }

  func title(now: Date = Date(), calendar: Calendar = .current) -> String {
    switch kind {
    case .running: String(localized: "Running", comment: "History section of the conversations that are still running")
    case .pinned: String(localized: "Pinned", comment: "History section of the favorites")
    case .day: day.map { HistoryDaySection.title(of: $0, now: now, calendar: calendar) } ?? ""
    }
  }

  /// `memos` (newest first) laid out for `scope`. A running memo is never also pinned; each memo is in exactly one section.
  static func arrange(_ memos: [Memo], scope: HistoryScope, calendar: Calendar = .current) -> [HistoryListSection] {
    guard scope == .chats else { return days(memos, calendar: calendar) }
    let running = memos.filter(\.isRunning)
    let pinned = memos.filter { $0.favorite && !$0.isRunning }
    let rest = memos.filter { !$0.favorite && !$0.isRunning }
    var sections: [HistoryListSection] = []
    if !running.isEmpty { sections.append(HistoryListSection(kind: .running, day: nil, memos: running)) }
    if !pinned.isEmpty { sections.append(HistoryListSection(kind: .pinned, day: nil, memos: pinned)) }
    return sections + days(rest, calendar: calendar)
  }

  private static func days(_ memos: [Memo], calendar: Calendar) -> [HistoryListSection] {
    HistoryDaySection.group(memos, calendar: calendar).map {
      HistoryListSection(kind: .day($0.id), day: $0.day, memos: $0.memos)
    }
  }
}

extension Memo {
  /// The pipeline is still working on the memo: not finished, not failed, not an old parked one. A take that has not ended
  /// (`receiving`) is not running: the server never expires one whose app was killed, so it would sit above everything for good.
  var isRunning: Bool {
    switch state {
    case .received, .transcribed, .routed, .acted, .summarized: true
    case .receiving, .needsRoute, .notified, .failed: false
    }
  }
}
