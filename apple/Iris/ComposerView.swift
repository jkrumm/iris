import IrisCore
import IrisUI
import SwiftUI

/// The typed-memo composer as a sheet: the text fills it, one bar above the keyboard sends it to Hermes or saves the text only. `onSent` gets the created memo before the
/// sheet closes, so History can show it at once; `onQueued` says the memo waits in the outbox instead.
struct ComposerView: View {
  @State private var model: ComposerModel
  private let onSent: (Memo) -> Void
  private let onQueued: () -> Void
  /// Told of the conversation a Hermes send opened, after `onSent` / `onQueued`.
  private let onConversation: (Memo) -> Void
  @Environment(\.dismiss) private var dismiss
  /// The source the plus button chose; `attachmentSources` takes it up.
  @State private var attachmentRequest: AttachmentSource?

  init(
    model: ComposerModel, onSent: @escaping (Memo) -> Void, onQueued: @escaping () -> Void = {},
    onConversation: @escaping (Memo) -> Void = { _ in }
  ) {
    _model = State(initialValue: model)
    self.onSent = onSent
    self.onQueued = onQueued
    self.onConversation = onConversation
  }

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
        if model.openedOnDraft, !model.text.isEmpty { clearButton }
        ComposerField(
          text: $model.text,
          placeholder: String(localized: "What should Iris do?", comment: "Composer placeholder"))
        if let failure = model.failure {
          Text(verbatim: failure)
            .themeFont(.footnote)
            .foregroundStyle(Theme.Status.bad)
            .accessibilityIdentifier("composer.error")
        }
      }
      .padding(.horizontal, Theme.Spacing.screenMargin)
      .padding(.top, Theme.Spacing.sm)
      .background(Theme.Surface.background)
      .reportsScreen("sheet.composer")
      .navigationTitle(
        model.threadId == nil
          ? String(localized: "New memo", comment: "Composer title")
          : String(localized: "Reply", comment: "Composer title when continuing a thread")
      )
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(String(localized: "Cancel", comment: "Closes the composer")) { dismiss() }
            .disabled(!model.canCancel)
            .accessibilityIdentifier("composer.cancel")
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
      .attachmentSources(tray: model.tray, request: $attachmentRequest)
      .interactiveDismissDisabled(model.isSending)
      .task { await model.refreshPresets() }
    }
  }

  /// Throws the kept draft away.
  private var clearButton: some View {
    Button {
      model.text = ""
    } label: {
      Text("Clear", comment: "Composer: empties the text kept from last time")
        .themeFont(.footnote, weight: .semibold)
        .frame(minWidth: Theme.Spacing.tapTarget, minHeight: Theme.Spacing.tapTarget, alignment: .trailing)
    }
    .buttonStyle(.plain)
    .foregroundStyle(Theme.Accent.fill)
    .frame(maxWidth: .infinity, alignment: .trailing)
    .disabled(model.isSending)
    .accessibilityIdentifier("composer.clear")
  }

  /// One bar directly above the keyboard: the pictures as a strip, then plus, the model chip, Save text only and the round send
  /// button. When the row does not fit (a large text size, the narrowest phone), the text-only button takes a row of its own.
  private var bottomBar: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      attachmentNotice
      AttachmentStrip(
        pictures: model.tray.pictures, preparing: model.tray.preparing,
        onRemove: { id in Task { await model.tray.remove(id) } })
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Theme.Spacing.sm) {
          plusAndChip
          Spacer(minLength: 0)
          if model.offersTranscribe { textOnlyButton }
          sendButton
        }
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
          HStack(spacing: Theme.Spacing.barGap) {
            plusAndChip
            Spacer(minLength: 0)
            sendButton
          }
          if model.offersTranscribe { textOnlyButton }
        }
      }
    }
    .padding(.horizontal, Theme.Spacing.barInset)
    .padding(.vertical, Theme.Spacing.barGap)
    .background(Theme.Surface.background)
  }

  private var plusAndChip: some View {
    HStack(spacing: Theme.Spacing.sm) {
      AttachmentMenu(isEnabled: !model.isSending) { attachmentRequest = $0 }
      presetRow
    }
  }

  /// Hermes is the primary send; it is the round button. Save text only is not offered to a reply in a thread.
  private var sendButton: some View {
    Button {
      Task { await send(as: .hermes) }
    } label: {
      Image(systemName: "arrow.up")
        .font(.system(size: 20, weight: .bold))
        .foregroundStyle(model.canSend ? Theme.Accent.onFill : Theme.Ink.muted)
        .frame(width: Theme.Spacing.tapTarget, height: Theme.Spacing.tapTarget)
        .background(model.canSend ? Theme.Accent.fill : Theme.Surface.elevated, in: .circle)
    }
    .buttonStyle(.plain)
    .disabled(!model.canSend)
    .accessibilityLabel(Text("Send to Hermes"))
    .accessibilityIdentifier("composer.send")
  }

  /// The second send target: the words only, no model runs.
  private var textOnlyButton: some View {
    Button {
      Task { await send(as: .transcribe) }
    } label: {
      Text("Save text only", comment: "Composer: sends the typed text as a memo that is only stored, no model runs")
        .themeFont(.subheadline, weight: .semibold)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, Theme.Spacing.cozy)
        .frame(minHeight: Theme.Spacing.tapTarget)
        .background(Theme.Surface.elevated, in: .capsule)
    }
    .buttonStyle(.plain)
    .foregroundStyle(model.canTranscribe ? Theme.Ink.primary : Theme.Ink.muted)
    .disabled(!model.canTranscribe)
    .accessibilityHint("Sends the text as a memo that is only transcribed.")
    .accessibilityIdentifier("composer.send.transcribe")
  }

  /// A note when a picture did not make it in, and the limit when the text is past it (send is off then).
  @ViewBuilder private var attachmentNotice: some View {
    if let notice = model.tray.notice {
      Text(verbatim: noticeText(notice))
        .themeFont(.footnote)
        .foregroundStyle(Theme.Status.bad)
        .accessibilityIdentifier("composer.attachments.notice")
    }
    if model.isOverLimit {
      Text(verbatim: overLimitText)
        .themeFont(.footnote)
        .foregroundStyle(Theme.Status.bad)
        .monospacedDigit()
        .accessibilityIdentifier("composer.limit")
    }
  }

  private func noticeText(_ notice: AttachmentTray.Notice) -> String {
    switch notice {
    case .limitReached:
      String(
        localized: "A memo carries at most 6 pictures.", comment: "Composer notice when a seventh picture is added")
    case .unreadable:
      String(localized: "That picture could not be read.", comment: "Composer notice when a picture cannot be decoded")
    case .notAdded:
      String(localized: "That picture could not be added.", comment: "Composer notice when a picture was not taken")
    }
  }

  /// The model of the memo, as in the take screen. It applies to Hermes only: Transcribe runs no model.
  @ViewBuilder private var presetRow: some View {
    if model.offersPreset, let current = model.shownPreset {
      PresetChip(
        current: current, options: model.presetOptions, isAboveDefault: model.isPresetAboveDefault,
        identifier: "composer.preset", onSelect: { model.chosenPreset = $0 })
    }
  }

  private var overLimitText: String {
    let count = model.characterCount
    let limit = CreateTextMemoRequest.maxTextCharacters
    return String(localized: "\(count) of \(limit) characters", comment: "Composer counter past the limit")
  }

  private func send(as mode: MemoMode) async {
    guard let outcome = await model.send(mode: mode) else { return }
    switch outcome {
    case .sent(let memo): onSent(memo)
    case .queued: onQueued()
    case .delivered: break
    case .refused, .stalled: return
    }
    if let conversation = model.conversation { onConversation(conversation) }
    dismiss()
  }
}
