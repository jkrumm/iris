import SwiftUI

/// A list's line about itself with a Retry: saved rows while the server is not reached, or an older page that failed.
public struct HistoryNotice: View {
  private let text: String
  private let onRetry: () -> Void

  public init(text: String, onRetry: @escaping () -> Void) {
    self.text = text
    self.onRetry = onRetry
  }

  public var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.rowColumnGap) {
      Text(verbatim: text)
        .irisThemeFont(.footnote)
        .foregroundStyle(Theme.Ink.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: onRetry) {
        Text("Retry", bundle: #bundle, comment: "Asks the server for the list again")
          .irisThemeFont(.footnote, weight: .semibold)
          .foregroundStyle(Theme.Accent.tint)
      }
      .buttonStyle(.borderless)
      .accessibilityIdentifier("history.retry")
    }
    .accessibilityElement(children: .contain)
  }
}

/// Three grey rows in the shape of the list, while its first page is on the way. Still: no shimmer.
public struct HistoryPlaceholderRows: View {
  /// Text that only gives the redacted bars their length; none of it is read.
  private static let lengths = [(30, 44), (22, 36), (36, 28)]

  public init() {}

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Self.lengths, id: \.0) { headline, secondary in
        HistoryRow(
          status: .settled(kind: "", dot: Theme.Ink.faint, duration: nil),
          headline: String(repeating: "n", count: headline), secondary: String(repeating: "n", count: secondary),
          timeText: "00:00"
        )
        .padding(.vertical, Theme.Spacing.rowVertical)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .redacted(reason: .placeholder)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      Text("Loading conversations", bundle: #bundle, comment: "The placeholder rows of a loading list")
    )
    .accessibilityIdentifier("history.loading")
  }
}
