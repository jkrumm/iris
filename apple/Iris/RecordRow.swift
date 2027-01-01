import IrisCore
import IrisUI
import SwiftUI

/// The record control (`RecordButtons` draws it): Hermes is the primary (the default: a take whose memo goes to Hermes),
/// Transcribe starts a take that only becomes a transcript and Text opens the composer, the one entry to it.
struct RecordRow: View {
  let model: TakeModel
  let onCompose: () -> Void
  /// Where VoiceOver goes back to when the composer closes: the Text button.
  var textFocus: AccessibilityFocusState<Bool>.Binding?
  /// The call model behind the round button at the end of the row; `nil`, or a server that takes no calls, leaves three buttons.
  var call: CallModel?

  var body: some View {
    RecordButtons(
      primary: RecordButtonItem(
        title: MemoMode.hermes.recordTitle, systemImage: MemoMode.hermes.recordIcon,
        accessibilityLabel: MemoMode.hermes.recordTitle,
        accessibilityHint: String(
          localized: "Starts a voice memo for Hermes.", comment: "Accessibility hint of the Hermes record button"),
        identifier: "record.start",
        action: { Task { await model.start(mode: .hermes) } }),
      secondaries: [
        RecordButtonItem(
          title: MemoMode.transcribe.recordShortTitle, systemImage: MemoMode.transcribe.recordIcon,
          accessibilityLabel: MemoMode.transcribe.recordTitle,
          accessibilityHint: String(
            localized: "Starts a voice memo that is only transcribed.",
            comment: "Accessibility hint of the Transcribe record button"),
          identifier: "record.transcribe",
          action: { Task { await model.start(mode: .transcribe) } }),
        RecordButtonItem(
          title: String(localized: "Text", comment: "Title of the record row's button that opens the composer"),
          systemImage: "pencil",
          accessibilityLabel: String(
            localized: "Text", comment: "Title of the record row's button that opens the composer"),
          accessibilityHint: String(
            localized: "Opens the composer to type a memo.", comment: "Accessibility hint of the Text record button"),
          identifier: "record.text", focus: textFocus, action: onCompose),
      ],
      round: call.flatMap { call in
        guard call.isOffered else { return nil }
        return RecordButtonItem(
          title: String(localized: "Call Hermes", comment: "Title of the record row's round button that starts a call"),
          systemImage: "phone.fill",
          accessibilityLabel: String(
            localized: "Call Hermes", comment: "Title of the record row's round button that starts a call"),
          accessibilityHint: String(
            localized: "Starts a voice call with Hermes in a new conversation.",
            comment: "Accessibility hint of the call button"),
          identifier: "record.call", action: { Task { await call.start() } })
      }
    )
    .disabled(!model.canStart)
  }
}

extension EnvironmentValues {
  /// Counts the composer sheets that have closed; `RootView` sets it.
  @Entry var composerDismissals = 0
}

extension View {
  /// The record buttons in a bottom bar of the screen, above the tab bar; a take that runs takes them off, and so does `isHidden` (History's search keyboard). Applied to the root view
  /// of a tab's navigation stack, so a pushed screen (which has its own bottom bar and no tab bar) never carries them.
  /// `fadesContent`: the screen's background fades in behind the buttons and down behind the tab bar, so the content that scrolls
  /// under them does not show between the buttons and the tab bar (the Agents tab, whose cards hold text there).
  func recordBar(
    isHidden: Bool = false, fadesContent: Bool = false, onCompose: @escaping () -> Void
  ) -> some View {
    modifier(RecordBarModifier(isHidden: isHidden, fadesContent: fadesContent, onCompose: onCompose))
  }
}

private struct RecordBarModifier: ViewModifier {
  @Environment(TakeModel.self) private var take: TakeModel?
  @Environment(CallModel.self) private var call: CallModel?
  let isHidden: Bool
  let fadesContent: Bool
  let onCompose: () -> Void
  @Environment(\.composerDismissals) private var composerDismissals
  /// This bar's Text button opened the composer that is up: the other tab's bar takes no focus back.
  @State private var openedComposer = false
  @AccessibilityFocusState private var textFocused: Bool

  func body(content: Content) -> some View {
    content.safeAreaBar(edge: .bottom, spacing: 0) {
      if let take, !take.isActive, !isHidden {
        RecordRow(
          model: take,
          onCompose: {
            openedComposer = true
            onCompose()
          }, textFocus: $textFocused, call: call
        )
        .padding(.horizontal, Theme.Spacing.barInset)
        // The capsules are 4 pt inside their tap areas, so this small a padding still separates them from the content and the tab bar.
        .padding(.vertical, Theme.Spacing.hair)
        .background(alignment: .bottom) { if fadesContent { fade } }
      }
    }
    .onChange(of: composerDismissals) {
      guard openedComposer else { return }
      openedComposer = false
      textFocused = true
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
