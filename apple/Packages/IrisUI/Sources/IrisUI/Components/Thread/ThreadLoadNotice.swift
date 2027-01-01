import SwiftUI

/// A quiet line under a conversation whose last load failed, with the way to load it again.
public struct ThreadLoadNotice: View {
  private let text: String
  private let retryTitle: String
  private let onRetry: () -> Void

  public init(text: String, retryTitle: String, onRetry: @escaping () -> Void) {
    self.text = text
    self.retryTitle = retryTitle
    self.onRetry = onRetry
  }

  public var body: some View {
    VStack(spacing: Theme.Spacing.sm) {
      Text(verbatim: text)
        .irisThemeFont(.footnote)
        .foregroundStyle(Theme.Ink.muted)
        .multilineTextAlignment(.center)
        .accessibilityIdentifier("thread.load.failed")
      Button(action: onRetry) {
        Text(verbatim: retryTitle).irisThemeFont(.footnote, weight: .semibold)
      }
      .buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .tint(Theme.Accent.tint)
      .accessibilityIdentifier("thread.load.retry")
    }
    .frame(maxWidth: .infinity)
  }
}
