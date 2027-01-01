import SwiftUI

/// One whole memo or chat message waiting to be sent: what it is, a line of detail, and where it stands.
public struct OutboxItemRow: View {
  public enum Status: Sendable { case waiting, sending, failed }

  private let systemImage: String
  private let title: String
  private let detail: String?
  private let status: Status
  private let statusText: String

  public init(systemImage: String, title: String, detail: String? = nil, status: Status, statusText: String) {
    self.systemImage = systemImage
    self.title = title
    self.detail = detail
    self.status = status
    self.statusText = statusText
  }

  public var body: some View {
    HStack(spacing: Theme.Spacing.md) {
      Image(systemName: systemImage)
        .foregroundStyle(Theme.Ink.muted)
        .frame(width: 24)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Theme.Spacing.hair) {
        Text(verbatim: title)
          .irisThemeFont(.subheadline, weight: .medium)
          .foregroundStyle(Theme.Ink.primary)
          .lineLimit(1)
        if let detail {
          Text(verbatim: detail)
            .irisThemeFont(.footnote)
            .foregroundStyle(Theme.Ink.muted)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
        // The status has a line of its own: beside the detail it took the width and cut the detail to "27 sec…".
        HStack(spacing: Theme.Spacing.xs) {
          if status == .sending { ProgressView().controlSize(.small) }
          Text(verbatim: statusText)
            .irisThemeFont(.footnote)
            .foregroundStyle(status == .failed ? Theme.Status.warn : Theme.Ink.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 0)
    }
    .accessibilityElement(children: .combine)
  }
}
