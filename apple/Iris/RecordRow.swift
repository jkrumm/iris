import IrisCore
import IrisUI
import SwiftUI

/// The record control in the tab bar's bottom accessory, which the system already draws as a glass capsule: one control, not
/// boxes in a box. Hermes is the one filled capsule (`Accent.fill`, the default: a take whose memo goes to Hermes), inset evenly so
/// its ends are concentric with the accessory, and it takes the width the others leave. Transcribe (a take that only becomes a
/// transcript) and Text (opens the composer) are plain glyph-and-title buttons in the accent, with no outline and no fill.
/// When the titles do not fit (a narrow phone, a large Dynamic Type size) both secondaries drop them together, never one,
/// and never by overflow or truncation. The `inline` placement (the tab bar is minimized) is icon-only from the start.
/// Every button is at least 44 pt each way and keeps its accessibility label.
struct RecordRow: View {
  let model: TakeModel
  let onCompose: () -> Void
  @Environment(\.tabViewBottomAccessoryPlacement) private var placement

  var body: some View {
    ViewThatFits(in: .horizontal) {
      buttons(showsSecondaryTitles: placement != .inline)
      buttons(showsSecondaryTitles: false)
    }
    .themeFont(.subheadline, weight: .semibold)
    .disabled(!model.canStart)
  }

  private func buttons(showsSecondaryTitles: Bool) -> some View {
    HStack(spacing: Theme.Spacing.snug) {
      Button {
        Task { await model.start(mode: .hermes) }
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
        Task { await model.start(mode: .transcribe) }
      } label: {
        Label(MemoMode.transcribe.recordShortTitle, systemImage: MemoMode.transcribe.recordIcon)
          .labelStyle(RecordLabelStyle(showsTitle: showsSecondaryTitles))
      }
      .buttonStyle(SecondaryRecordButtonStyle())
      .accessibilityLabel("Transcribe")
      .accessibilityHint("Starts a voice memo that is only transcribed.")
      .accessibilityIdentifier("record.transcribe")

      Button(action: onCompose) {
        Label("Text", systemImage: "keyboard")
          .labelStyle(RecordLabelStyle(showsTitle: showsSecondaryTitles))
      }
      .buttonStyle(SecondaryRecordButtonStyle())
      .accessibilityLabel("Text")
      .accessibilityHint("Opens the composer to type a memo.")
      .accessibilityIdentifier("record.text")
    }
    // The system's accessory capsule insets nothing for us: this keeps the Hermes fill off its edge evenly on every side.
    .padding(Theme.Spacing.recordInset)
  }
}

/// The primary: a filled accent capsule that fills the row's height, so its ends follow the accessory's.
private struct HermesButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(Theme.Accent.onFill)
      .frame(minHeight: Theme.Spacing.tapTarget)
      .background(Theme.Accent.fill, in: .capsule)
      .opacity(configuration.isPressed ? 0.8 : 1)
      .contentShape(.capsule)
  }
}

/// A secondary: glyph and title in the accent, nothing around them; pressed it dims. It is padded to the tap target.
private struct SecondaryRecordButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(Theme.Accent.tint)
      .frame(minWidth: Theme.Spacing.tapTarget, minHeight: Theme.Spacing.tapTarget)
      .opacity(configuration.isPressed ? 0.45 : 1)
      .contentShape(.rect)
  }
}

/// Icon and title side by side, one line at its natural width: the row chooses between titles and no titles, a title never
/// wraps or truncates.
private struct RecordLabelStyle: LabelStyle {
  let showsTitle: Bool

  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: Theme.Spacing.snug) {
      configuration.icon
      if showsTitle { configuration.title.lineLimit(1) }
    }
    .fixedSize()
    .padding(.horizontal, Theme.Spacing.cozy)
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

  /// The SF Symbols of the SDK (Xcode 27.1) have no robot glyph, so `sparkles` stands for Hermes; no two modes share a glyph.
  var recordIcon: String {
    switch self {
    case .hermes: "sparkles"
    case .transcribe: "text.alignleft"
    }
  }
}
