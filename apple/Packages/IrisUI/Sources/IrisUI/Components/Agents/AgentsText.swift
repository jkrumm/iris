import Foundation
import IrisCore
import SwiftUI

/// Words and colors the ask and pin cards share.
public enum AgentsText {
  /// "vor 4 Min.": the age of `date` at `now`, never finer than a minute.
  public static func age(_ date: Date, now: Date, locale: Locale) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = locale
    formatter.unitsStyle = .short
    formatter.dateTimeStyle = .numeric
    let seconds = max(60, now.timeIntervalSince(date))
    return formatter.localizedString(for: now.addingTimeInterval(-seconds), relativeTo: now)
  }

  /// "18:00", or "17. Dez., 18:00" when `date` is not on the day of `now`.
  static func clock(_ date: Date, now: Date, locale: Locale, timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let sameDay = calendar.isDate(date, inSameDayAs: now)
    let style = Date.FormatStyle(
      date: sameDay ? .omitted : .abbreviated, time: .shortened, locale: locale, calendar: calendar,
      timeZone: timeZone)
    return date.formatted(style)
  }

  static func color(for tone: ShowSpec.Tone?) -> Color {
    switch tone {
    case .info: Theme.Accent.tint
    case .success: Theme.Status.good
    case .warning: Theme.Status.warn
    case .danger: Theme.Status.bad
    case .neutral, nil: Theme.Status.neutral
    }
  }

  static func color(for tone: AskOutcomeTone) -> Color {
    switch tone {
    case .info: Theme.Accent.tint
    case .success: Theme.Status.good
    case .warning: Theme.Status.warn
    case .danger: Theme.Status.bad
    case .neutral: Theme.Status.neutral
    }
  }

  static func symbol(for tone: AskOutcomeTone) -> String {
    switch tone {
    case .success: "checkmark.circle.fill"
    case .warning: "exclamationmark.triangle.fill"
    case .danger: "xmark.octagon.fill"
    case .info: "info.circle.fill"
    case .neutral: "circle.fill"
    }
  }
}

/// A file that is never fetched: the inline artifacts of asks and pins are seeded into their store, so a load is a failure.
struct InlineAssetLoader: ReplyAssetLoader {
  struct Missing: Error {}
  func data(for ref: ReplyAssetRef) async throws -> Data { throw Missing() }
}
