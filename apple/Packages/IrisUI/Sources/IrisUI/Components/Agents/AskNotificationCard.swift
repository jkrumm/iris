import IrisCore
import SwiftUI

/// The words of an ask notification's buttons and card, shared by the app (its fixed `ASK` category) and the content
/// extension (the option buttons it sets per notification).
public enum AskNotificationText {
  public static var answerTitle: String {
    String(
      localized: "Answer", bundle: #bundle, comment: "Notification action of a question: type an answer of your own")
  }

  public static var answerPlaceholder: String {
    String(
      localized: "Your answer", bundle: #bundle,
      comment: "Placeholder of the text input of a question's notification action")
  }

  public static var sendTitle: String {
    String(localized: "Send", bundle: #bundle, comment: "Button of the text input of a question's notification action")
  }

  public static var voiceTitle: String {
    String(
      localized: "Answer by voice", bundle: #bundle,
      comment: "Notification action of a question: opens the app to answer by voice")
  }
}

/// The expanded notification of an ask: who asks and what, the start of the context, every option with its detail and the line
/// that says what happens without an answer. The answering is the notification's own buttons, so nothing here is tappable.
public struct AskNotificationCard: View {
  private let content: AskNotificationContent
  private let now: Date

  @Environment(\.locale) private var locale
  @Environment(\.timeZone) private var timeZone

  public init(content: AskNotificationContent, now: Date = Date()) {
    self.content = content
    self.now = now
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.cardGap) {
      VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
        Text(verbatim: content.from)
          .themeFont(.caption)
          .foregroundStyle(Theme.Ink.muted)
        Text(verbatim: content.question)
          .themeFont(.title3, weight: .bold)
          .foregroundStyle(Theme.Ink.primary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(.isHeader)
      }
      if let context = content.context, !context.isEmpty {
        Text(Self.inline(context))
          .themeFont(.callout)
          .foregroundStyle(Theme.Ink.secondary)
          .lineLimit(3)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityIdentifier("ask.notification.context")
      }
      if !content.options.isEmpty { options }
      if content.hiddenOptionCount > 0 {
        Text(
          "More options in the app", bundle: #bundle,
          comment: "Under the options of a question's notification: some have no button of their own"
        )
        .themeFont(.footnote)
        .foregroundStyle(Theme.Ink.muted)
      }
      fallbackLine
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Theme.Spacing.lg)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ask.notification")
  }

  private var options: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.optionGap) {
      ForEach(content.options) { option in
        VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
          HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
            Text(verbatim: option.label)
              .themeFont(.callout, weight: .semibold)
              .foregroundStyle(option.destructive ? Theme.Status.bad : Theme.Ink.primary)
            if option.recommended {
              Text("Recommended", bundle: #bundle, comment: "Marks the option the sender recommends")
                .themeFont(.caption, weight: .semibold)
                .foregroundStyle(Theme.Accent.tint)
            }
          }
          if let detail = option.detail, !detail.isEmpty {
            Text(verbatim: detail)
              .themeFont(.footnote)
              .foregroundStyle(Theme.Ink.muted)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
      }
    }
  }

  @ViewBuilder private var fallbackLine: some View {
    if let fallback = content.fallback, let label = content.options.first(where: { $0.id == fallback.option })?.label {
      Text(
        "Without an answer by \(AgentsText.clock(fallback.at, now: now, locale: locale, timeZone: timeZone)): \(label)",
        bundle: #bundle,
        comment: "Last line of a question: the time its sender stops waiting and the option it then takes"
      )
      .themeFont(.footnote)
      .foregroundStyle(Theme.Ink.muted)
      .fixedSize(horizontal: false, vertical: true)
    } else if let expires = content.expiresAt {
      Text(
        "Expires at \(AgentsText.clock(expires, now: now, locale: locale, timeZone: timeZone))",
        bundle: #bundle, comment: "Last line of a question without a fallback: when it lapses"
      )
      .themeFont(.footnote)
      .foregroundStyle(Theme.Ink.muted)
    }
  }

  /// Inline Markdown (bold, italic, code, links) on one paragraph; text that does not parse is shown as it is.
  private static func inline(_ markdown: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
    return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
  }
}
