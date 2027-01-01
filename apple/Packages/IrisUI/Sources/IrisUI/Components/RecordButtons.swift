import SwiftUI

/// One button of the record row: what it shows, what VoiceOver says and what a tap does. The app localizes the strings.
public struct RecordButtonItem {
  let title: String
  let systemImage: String
  let accessibilityLabel: String
  let accessibilityHint: String
  let identifier: String
  let focus: AccessibilityFocusState<Bool>.Binding?
  let action: () -> Void

  /// - Parameter focus: moves VoiceOver to this button when set, for a screen that closes what the button opened.
  public init(
    title: String, systemImage: String, accessibilityLabel: String, accessibilityHint: String, identifier: String,
    focus: AccessibilityFocusState<Bool>.Binding? = nil, action: @escaping () -> Void
  ) {
    self.title = title
    self.systemImage = systemImage
    self.accessibilityLabel = accessibilityLabel
    self.accessibilityHint = accessibilityHint
    self.identifier = identifier
    self.focus = focus
    self.action = action
  }
}

/// The drawn record row: separate capsules, each as wide as its label plus the padding, centred, with nothing around them as a
/// group. The primary is filled with `Accent.fill`, the others are glass capsules with a border in the normal ink. A capsule is
/// `recordButtonHeight` high and its button answers taps in at least `tapTarget`, the rest above and below being clear. When the
/// titles do not fit (a narrow phone, a large Dynamic Type size) the secondaries drop theirs together and become circles; the
/// primary keeps its title. The buttons never share a `GlassEffectContainer`, which would melt their shapes together.
public struct RecordButtons: View {
  let primary: RecordButtonItem
  let secondaries: [RecordButtonItem]
  let round: RecordButtonItem?

  /// - Parameter round: one more button at the right end, always a glass circle with its glyph only (the call button).
  public init(primary: RecordButtonItem, secondaries: [RecordButtonItem], round: RecordButtonItem? = nil) {
    self.primary = primary
    self.secondaries = secondaries
    self.round = round
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      row(showsSecondaryTitles: true)
      row(showsSecondaryTitles: false)
    }
    .frame(maxWidth: .infinity)
    .themeFont(.footnote, weight: .semibold)
    // Past the first accessibility size the title would outgrow the row: a bar of buttons stops growing, like the tab bar.
    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
  }

  private func row(showsSecondaryTitles: Bool) -> some View {
    HStack(spacing: Theme.Spacing.barGap) {
      button(primary, showsTitle: true, isPrimary: true)
      ForEach(secondaries, id: \.identifier) { item in
        button(item, showsTitle: showsSecondaryTitles, isPrimary: false)
      }
      if let round { button(round, showsTitle: false, isPrimary: false) }
    }
  }

  private func button(_ item: RecordButtonItem, showsTitle: Bool, isPrimary: Bool) -> some View {
    Button(action: item.action) {
      Label {
        Text(verbatim: item.title)
      } icon: {
        Image(systemName: item.systemImage)
      }
      .labelStyle(RecordLabelStyle(showsTitle: showsTitle))
    }
    .buttonStyle(RecordButtonStyle(isPrimary: isPrimary))
    .accessibilityLabel(Text(verbatim: item.accessibilityLabel))
    .accessibilityHint(Text(verbatim: item.accessibilityHint))
    .accessibilityIdentifier(item.identifier)
    .modifier(ReturningFocus(binding: item.focus))
  }
}

/// Applies an accessibility focus binding where the item has one.
private struct ReturningFocus: ViewModifier {
  let binding: AccessibilityFocusState<Bool>.Binding?

  func body(content: Content) -> some View {
    if let binding {
      content.accessibilityFocused(binding)
    } else {
      content
    }
  }
}

/// The capsule, `recordButtonHeight` high (with no title as wide as that, so a circle), inside a hit area of at least
/// `tapTarget` each way. Pressed it dims and shrinks a little.
private struct RecordButtonStyle: ButtonStyle {
  let isPrimary: Bool

  func makeBody(configuration: Configuration) -> some View {
    capsule(configuration)
      .opacity(configuration.isPressed ? (isPrimary ? 0.75 : 0.55) : 1)
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
      .basaltAnimation(.snappy(duration: 0.15), value: configuration.isPressed)
      .frame(minWidth: Theme.Spacing.tapTarget, minHeight: Theme.Spacing.tapTarget)
      .contentShape(.rect)
  }

  @ViewBuilder private func capsule(_ configuration: Configuration) -> some View {
    let label = configuration.label
      .frame(minWidth: Theme.Spacing.recordButtonHeight, minHeight: Theme.Spacing.recordButtonHeight)
    if isPrimary {
      label
        .foregroundStyle(Theme.Accent.onFill)
        .background(Theme.Accent.fill, in: .capsule)
    } else {
      label
        .foregroundStyle(Theme.Ink.primary)
        .glassEffect(.regular, in: .capsule)
        .overlay { Capsule().strokeBorder(Theme.Surface.border, lineWidth: 1) }
    }
  }
}

/// Icon and title side by side, one line at its natural width: the row chooses between titles and no titles, a title never
/// wraps or truncates. Without a title the glyph is centred in the button.
private struct RecordLabelStyle: LabelStyle {
  let showsTitle: Bool

  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: Theme.Spacing.snug) {
      configuration.icon
      if showsTitle { configuration.title.lineLimit(1) }
    }
    .fixedSize()
    .padding(.horizontal, showsTitle ? Theme.Spacing.lg : 0)
  }
}
