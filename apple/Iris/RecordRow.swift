import IrisCore
import IrisUI
import SwiftUI

/// The record control: three separate buttons with a gap between them and nothing drawn around them as a group. Hermes is the
/// wide one, filled with `Accent.fill` (the default: a take whose memo goes to Hermes); Transcribe (a take that only becomes a
/// transcript) and Text (opens the composer, the one entry to it) are each their own glass capsule with a border, in the normal
/// ink. All are `recordButtonHeight` high and dim or shrink while pressed. When the titles do not fit (a narrow phone, a large
/// Dynamic Type size) both glass buttons drop theirs together and become circles; Hermes keeps its title. The buttons never share
/// a `GlassEffectContainer`, which would melt their shapes together. Hit targets are at least 44 pt.
struct RecordRow: View {
  let model: TakeModel
  let onCompose: () -> Void
  /// The topic a take started here is filed in (a topic's screen); `nil` files nothing.
  var topicID: String?

  var body: some View {
    ViewThatFits(in: .horizontal) {
      buttons(showsSecondaryTitles: true)
      buttons(showsSecondaryTitles: false)
    }
    .themeFont(.subheadline, weight: .semibold)
    // Past the first accessibility size the title would outgrow the row: a bar of buttons stops growing, like the tab bar.
    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    .disabled(!model.canStart)
  }

  private func buttons(showsSecondaryTitles: Bool) -> some View {
    HStack(spacing: Theme.Spacing.barGap) {
      Button {
        Task { await model.start(mode: .hermes, topicID: topicID) }
      } label: {
        Label(MemoMode.hermes.recordTitle, systemImage: MemoMode.hermes.recordIcon)
          .labelStyle(RecordLabelStyle(showsTitle: true))
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(HermesButtonStyle())
      .accessibilityLabel("Hermes")
      .accessibilityHint("Starts a voice memo for Hermes.")
      .accessibilityIdentifier("record.start")

      Button {
        Task { await model.start(mode: .transcribe, topicID: topicID) }
      } label: {
        Label(MemoMode.transcribe.recordShortTitle, systemImage: MemoMode.transcribe.recordIcon)
          .labelStyle(RecordLabelStyle(showsTitle: showsSecondaryTitles))
      }
      .buttonStyle(GlassRecordButtonStyle())
      .accessibilityLabel("Transcribe")
      .accessibilityHint("Starts a voice memo that is only transcribed.")
      .accessibilityIdentifier("record.transcribe")

      Button(action: onCompose) {
        Label("Text", systemImage: "pencil")
          .labelStyle(RecordLabelStyle(showsTitle: showsSecondaryTitles))
      }
      .buttonStyle(GlassRecordButtonStyle())
      .accessibilityLabel("Text")
      .accessibilityHint("Opens the composer to type a memo.")
      .accessibilityIdentifier("record.text")
    }
  }
}

/// The primary: a filled accent capsule. Pressed it dims and shrinks a little.
private struct HermesButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(Theme.Accent.onFill)
      .frame(minHeight: Theme.Spacing.recordButtonHeight)
      .background(Theme.Accent.fill, in: .capsule)
      .opacity(configuration.isPressed ? 0.75 : 1)
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
      .animation(.snappy(duration: 0.15), value: configuration.isPressed)
      .contentShape(.capsule)
  }
}

/// A secondary: its own glass capsule with a border, glyph and title in the normal ink. With no title the label is as wide as the
/// button is high, so the capsule is a circle. Pressed it dims and shrinks a little.
private struct GlassRecordButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(Theme.Ink.primary)
      .frame(minWidth: Theme.Spacing.recordButtonHeight, minHeight: Theme.Spacing.recordButtonHeight)
      .glassEffect(.regular, in: .capsule)
      .overlay { Capsule().strokeBorder(Theme.Surface.border, lineWidth: 1) }
      .opacity(configuration.isPressed ? 0.55 : 1)
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
      .animation(.snappy(duration: 0.15), value: configuration.isPressed)
      .contentShape(.capsule)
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

extension View {
  /// The record buttons in a bottom bar of the screen, above the tab bar; a take that runs takes them off, and so does `isHidden` (History's search keyboard). Applied to the root view
  /// of a tab's navigation stack, so a pushed screen (which has its own bottom bar and no tab bar) never carries them.
  /// `fadesContent`: the screen's background fades in behind the buttons and down behind the tab bar, so the content that scrolls
  /// under them does not show between the buttons and the tab bar (the Agents tab, whose cards hold text there).
  func recordBar(
    isHidden: Bool = false, fadesContent: Bool = false, topicID: String? = nil, onCompose: @escaping () -> Void
  ) -> some View {
    modifier(RecordBarModifier(isHidden: isHidden, fadesContent: fadesContent, topicID: topicID, onCompose: onCompose))
  }
}

private struct RecordBarModifier: ViewModifier {
  @Environment(TakeModel.self) private var take: TakeModel?
  let isHidden: Bool
  let fadesContent: Bool
  let topicID: String?
  let onCompose: () -> Void

  func body(content: Content) -> some View {
    content.safeAreaBar(edge: .bottom, spacing: 0) {
      if let take, !take.isActive, !isHidden {
        RecordRow(model: take, onCompose: onCompose, topicID: topicID)
          .padding(.horizontal, Theme.Spacing.barInset)
          .padding(.top, Theme.Spacing.snug)
          .padding(.bottom, Theme.Spacing.barGap)
          .background(alignment: .bottom) { if fadesContent { fade } }
      }
    }
  }

  /// Clear at the top, the screen's own background from about the buttons' top edge down, through the safe area to the screen's edge.
  private var fade: some View {
    LinearGradient(
      stops: [
        .init(color: Theme.Surface.background.opacity(0), location: 0),
        .init(color: Theme.Surface.background, location: 0.4),
      ], startPoint: .top, endPoint: .bottom
    )
    .padding(.top, -Theme.Spacing.lg)
    .ignoresSafeArea(edges: .bottom)
    .allowsHitTesting(false)
  }
}

extension MemoMode {
  /// The name of the mode on the record row, the take screen and the banner.
  var recordTitle: String {
    switch self {
    case .hermes: String(localized: "Hermes", comment: "Memo mode")
    case .transcribe: String(localized: "Transcribe", comment: "Memo mode")
    }
  }

  /// The title on the record row's secondary button, where the row is narrow: "Transkript" for "Transcribe" in German. The accessibility label
  /// stays the full verb.
  var recordShortTitle: String {
    switch self {
    case .hermes: recordTitle
    case .transcribe:
      String(
        localized: "Transcribe (short title)",
        comment: "Short title of the Transcribe button on the record row; the accessibility label is the full verb")
    }
  }

  /// The glyph of the mode on the record row: a microphone for Hermes; no two modes share a glyph.
  var recordIcon: String {
    switch self {
    case .hermes: "mic.fill"
    case .transcribe: "text.alignleft"
    }
  }
}
