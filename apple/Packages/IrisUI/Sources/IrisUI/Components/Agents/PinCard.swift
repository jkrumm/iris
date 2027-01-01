import IrisCore
import SwiftUI

/// A pin's card: one line of title and age ("vor 4 Min.", amber with "veraltet" once stale), the button that opens the content
/// full screen and the fold chevron, then the content as it is: the card is the only frame (an island inside has none of its own
/// and no padding). The sender's name is in the long-press menu (`PinSender`) and read by VoiceOver. Collapsed it is one line: the
/// tone, the title and the summary. Every pin's island counts against the `ArtifactIslandBudget` of the environment.
public struct PinCard: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let pin: Pin
  @Binding private var isCollapsed: Bool
  private let now: Date
  @State private var opensContent = false
  @Environment(\.locale) private var locale

  public init(pin: Pin, isCollapsed: Binding<Bool>, now: Date = Date()) {
    self.pin = pin
    _isCollapsed = isCollapsed
    self.now = now
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.cardGap) {
      if isCollapsed { collapsed } else { header }
      if !isCollapsed, let content = pin.content {
        InlineArtifactHost(
          artifact: content, memoID: "pin", assetID: Self.assetID(of: pin),
          style: .island(heading: pin.title), opens: $opensContent)
      }
    }
    .detailCard()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("pin.card.\(pin.key)")
  }

  /// What the card's Open hands the viewer; nil for a pin with no content.
  public static func viewerRequest(for pin: Pin) -> ArtifactViewerRequest? {
    guard let content = pin.content,
      let file = InlineArtifactFile(content, memoID: "pin", assetID: assetID(of: pin))
    else { return nil }
    return ArtifactViewerRequest(asset: file.asset, source: file.source)
  }

  private static func assetID(of pin: Pin) -> String { "\(pin.key)-\(Int(pin.updatedAt.timeIntervalSince1970))" }

  private func toggle() {
    // swiftlint:disable:next raw_animation - already resolved against Reduce Motion, basalt-swift has no `withBasaltAnimation`
    withAnimation(Theme.Motion.resolved(.snappy, reduceMotion: reduceMotion)) { isCollapsed.toggle() }
  }

  private var toneColor: Color { AgentsText.color(for: pin.tone) }

  private var ageText: String { AgentsText.age(pin.checkedAt, now: now, locale: locale) }

  // MARK: Open

  /// Title and age on one line (two where the text size or a long title leaves no room), the open button and the chevron.
  private var header: some View {
    HStack(spacing: 0) {
      Button(action: toggle) {
        titleLine
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, Theme.Spacing.sm)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      // Taller than its line to hit, without making the row taller (as `reach` does for the icons).
      .padding(.vertical, -Theme.Spacing.sm)
      .accessibilityLabel(spokenLabel)
      .accessibilityHint(Text("Folds the pin to one line", bundle: #bundle, comment: "VoiceOver hint of an open pin"))
      .accessibilityIdentifier("pin.header.\(pin.key)")
      if pin.content != nil { openButton }
      Button(action: toggle) {
        reach { chevron }
      }
      .buttonStyle(.plain)
      .accessibilityHidden(true)
    }
  }

  /// An icon button's target: 44 pt wide and taller than the line it sits on, without making the row taller than its text.
  private func reach(@ViewBuilder _ icon: () -> some View) -> some View {
    icon()
      .frame(width: Theme.Spacing.tapTarget)
      .padding(.vertical, Theme.Spacing.sm)
      .contentShape(.rect)
      .padding(.vertical, -Theme.Spacing.sm)
  }

  private var titleLine: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
        title.lineLimit(1)
        age.lineLimit(1)
      }
      VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
        title.fixedSize(horizontal: false, vertical: true)
        age
      }
    }
  }

  private var title: some View {
    Text(verbatim: pin.title)
      .themeFont(.callout, weight: .semibold)
      .foregroundStyle(Theme.Ink.primary)
  }

  /// "vor 4 Min.", or in amber "vor 2 Std. · veraltet".
  private var age: some View {
    Group {
      if pin.stale {
        Text(
          "\(ageText) · stale", bundle: #bundle,
          comment:
            "Age of a pin whose sender has not confirmed it for longer than it said it would, e.g. '2 hr. ago · stale'"
        )
        .foregroundStyle(Theme.Status.warn)
      } else {
        Text(verbatim: ageText).foregroundStyle(Theme.Ink.muted)
      }
    }
    .themeFont(.caption)
  }

  /// The same text as a String for VoiceOver, in the system language (a `Text` follows the view's locale instead).
  private var staleText: String {
    String(
      localized: "\(ageText) · stale", bundle: #bundle,
      comment:
        "Age of a pin whose sender has not confirmed it for longer than it said it would, e.g. '2 hr. ago · stale'")
  }

  /// What VoiceOver reads for the header: the title, who pinned it and how old it is.
  private var spokenLabel: String {
    String(
      localized: "\(pin.title), from \(pin.from), \(pin.stale ? staleText : ageText)", bundle: #bundle,
      comment: "VoiceOver label of a pin's header: title, sender, age")
  }

  private var openButton: some View {
    Button {
      opensContent = true
    } label: {
      reach {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
          .themeFont(.caption, weight: .semibold)
          .foregroundStyle(Theme.Ink.faint)
      }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      Text("Show full screen", bundle: #bundle, comment: "Button on an inline artifact: opens it full screen")
    )
    .help(Text("Show full screen", bundle: #bundle, comment: "Button on an inline artifact: opens it full screen"))
    .accessibilityIdentifier("pin.open.\(pin.key)")
  }

  // MARK: Collapsed

  private var collapsed: some View {
    Button(action: toggle) {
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
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(spokenLabel)
    .accessibilityHint(Text("Shows the pin", bundle: #bundle, comment: "VoiceOver hint of a collapsed pin"))
    .accessibilityIdentifier("pin.header.\(pin.key)")
  }

  private var chevron: some View {
    Image(systemName: isCollapsed ? "chevron.down" : "chevron.up")
      .themeFont(.caption, weight: .semibold)
      .foregroundStyle(Theme.Ink.faint)
      .accessibilityHidden(true)
  }
}

/// The sender of a pin, for the item at the top of its long-press menu: "From builder".
public struct PinSender: View {
  private let pin: Pin

  public init(pin: Pin) {
    self.pin = pin
  }

  public var body: some View {
    Label {
      Text("From \(pin.from)", bundle: #bundle, comment: "Top of a pinned card's long-press menu: who pinned it")
    } icon: {
      Image(systemName: "person")
    }
  }
}
