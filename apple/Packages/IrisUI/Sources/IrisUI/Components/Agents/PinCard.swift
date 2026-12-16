import IrisCore
import SwiftUI

/// A pin's card: title and age ("vor 4 Min.", amber with "veraltet" once stale), then the content in an artifact island at its
/// height. Collapsed it is one line: the tone, the title and the summary. Every pin's island counts against the
/// `ArtifactIslandBudget` of the environment.
public struct PinCard: View {
  private let pin: Pin
  @Binding private var isCollapsed: Bool
  private let now: Date
  @Environment(\.locale) private var locale

  public init(pin: Pin, isCollapsed: Binding<Bool>, now: Date = Date()) {
    self.pin = pin
    _isCollapsed = isCollapsed
    self.now = now
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.cardGap) {
      Button {
        withAnimation(.snappy) { isCollapsed.toggle() }
      } label: {
        if isCollapsed { collapsedLine } else { header }
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .combine)
      .accessibilityHint(
        isCollapsed
          ? Text("Shows the pin", bundle: #bundle, comment: "VoiceOver hint of a collapsed pin")
          : Text("Folds the pin to one line", bundle: #bundle, comment: "VoiceOver hint of an open pin")
      )
      .accessibilityIdentifier("pin.header.\(pin.key)")
      if !isCollapsed, let content = pin.content {
        InlineArtifactHost(
          artifact: content, memoID: "pin", assetID: "\(pin.key)-\(Int(pin.updatedAt.timeIntervalSince1970))",
          style: .island)
      }
    }
    .detailCard()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("pin.card.\(pin.key)")
  }

  private var toneColor: Color { AgentsText.color(for: pin.tone) }

  private var header: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
      VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
        Text(verbatim: pin.title)
          .themeFont(.callout, weight: .semibold)
          .foregroundStyle(Theme.Ink.primary)
          .fixedSize(horizontal: false, vertical: true)
        age
      }
      Spacer(minLength: Theme.Spacing.sm)
      chevron
    }
    .contentShape(.rect)
  }

  /// "vor 4 Min.", or in amber "vor 2 Std. · veraltet".
  private var age: some View {
    let text = AgentsText.age(pin.checkedAt, now: now, locale: locale)
    return Group {
      if pin.stale {
        Text(
          "\(pin.from) · \(text) · stale", bundle: #bundle,
          comment:
            "Sender and age of a pin whose sender has not confirmed it for longer than it said it would, e.g. 'reports · 2 hr. ago · stale'"
        )
        .foregroundStyle(Theme.Status.warn)
      } else {
        Text(verbatim: "\(pin.from) · \(text)")
          .foregroundStyle(Theme.Ink.muted)
      }
    }
    .themeFont(.caption)
  }

  private var collapsedLine: some View {
    HStack(spacing: Theme.Spacing.sm) {
      Circle()
        .fill(pin.stale ? Theme.Status.warn : toneColor)
        .frame(width: Theme.Spacing.toneDot, height: Theme.Spacing.toneDot)
        .accessibilityHidden(true)
      Text(verbatim: pin.title)
        .themeFont(.callout, weight: .semibold)
        .foregroundStyle(Theme.Ink.primary)
        .lineLimit(1)
      if let summary = pin.summary {
        Text(verbatim: summary)
          .themeFont(.callout)
          .foregroundStyle(Theme.Ink.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: Theme.Spacing.sm)
      chevron
    }
    .frame(minHeight: Theme.Spacing.tapTarget)
    .contentShape(.rect)
  }

  private var chevron: some View {
    Image(systemName: isCollapsed ? "chevron.down" : "chevron.up")
      .themeFont(.caption, weight: .semibold)
      .foregroundStyle(Theme.Ink.faint)
      .accessibilityHidden(true)
  }
}
