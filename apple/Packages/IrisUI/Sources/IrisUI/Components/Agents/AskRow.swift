import IrisCore
import SwiftUI

/// An open ask as one line that opens in place: the question, then sender, number of options and until when it can be answered.
public struct AskRow: View {
  private let ask: Ask
  private let now: Date
  private let onOpen: () -> Void
  @Environment(\.locale) private var locale
  @Environment(\.timeZone) private var timeZone

  public init(ask: Ask, now: Date = Date(), onOpen: @escaping () -> Void) {
    self.ask = ask
    self.now = now
    self.onOpen = onOpen
  }

  public var body: some View {
    Button(action: onOpen) {
      HStack(spacing: Theme.Spacing.sm) {
        VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
          Text(verbatim: ask.question)
            .irisThemeFont(.callout, weight: .semibold)
            .foregroundStyle(Theme.Ink.primary)
            .fixedSize(horizontal: false, vertical: true)
          detail
            .irisThemeFont(.footnote)
            .foregroundStyle(Theme.Ink.muted)
        }
        .multilineTextAlignment(.leading)
        Spacer(minLength: Theme.Spacing.sm)
        Image(systemName: "chevron.right")
          .irisThemeFont(.caption, weight: .semibold)
          .foregroundStyle(Theme.Ink.faint)
          .accessibilityHidden(true)
      }
      .irisDetailCard()
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("ask.row")
  }

  private var detail: Text {
    var line = Text(verbatim: ask.from)
    if !ask.options.isEmpty {
      line = Text(
        "\(line) · \(ask.options.count) options", bundle: #bundle,
        comment: "Sender and number of choices of a question shown as one line")
    }
    if let deadline = ask.fallback?.at ?? ask.expiresAt {
      line = until(deadline, after: line)
    }
    return line
  }

  /// Today the time, tomorrow just the day's name, later the date without its year.
  private func until(_ deadline: Date, after line: Text) -> Text {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let today = calendar.startOfDay(for: now)
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
      calendar.isDate(deadline, inSameDayAs: tomorrow)
    {
      return Text(
        "\(line) · until tomorrow", bundle: #bundle,
        comment: "A question shown as one line that can be answered until some time tomorrow")
    }
    let time =
      calendar.isDate(deadline, inSameDayAs: now)
      ? AgentsText.clock(deadline, now: now, locale: locale, timeZone: timeZone)
      : deadline.formatted(
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).day().month(.abbreviated))
    return Text(
      "\(line) · until \(time)", bundle: #bundle,
      comment: "A question shown as one line: until when it can be answered, e.g. 'reports · 3 options · until 18:00'")
  }
}
