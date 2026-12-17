import IrisCore
import IrisUI
import SwiftUI

/// The typed-memo composer as a sheet: the text field and two send targets, Hermes and Transcribe. `onSent` gets the created memo before the
/// sheet closes, so History can show it at once; `onQueued` says the memo waits in the outbox instead.
struct ComposerView: View {
  @State private var model: ComposerModel
  private let onSent: (Memo) -> Void
  private let onQueued: () -> Void
  @Environment(\.dismiss) private var dismiss
  /// The source the plus button chose; `attachmentSources` takes it up.
  @State private var attachmentRequest: AttachmentSource?

  init(model: ComposerModel, onSent: @escaping (Memo) -> Void, onQueued: @escaping () -> Void = {}) {
    _model = State(initialValue: model)
    self.onSent = onSent
    self.onQueued = onQueued
  }

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: Theme.Spacing.md) {
        ComposerField(
          text: $model.text,
          placeholder: String(localized: "What should Iris do?", comment: "Composer placeholder"),
          counter: counter, isOverLimit: model.isOverLimit)
        attachments
        hint
        presetRow
        if let failure = model.failure {
          Text(verbatim: failure)
            .themeFont(.footnote)
            .foregroundStyle(Theme.Status.bad)
            .accessibilityIdentifier("composer.error")
        }
        Spacer(minLength: 0)
      }
      .padding(Theme.Spacing.lg)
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
      .safeAreaInset(edge: .bottom) { sendBar }
      .attachmentSources(tray: model.tray, request: $attachmentRequest)
      .interactiveDismissDisabled(model.isSending)
      .task { await model.refreshPresets() }
    }
  }

  /// Hermes is the primary send; Transcribe is the second one and is not offered to a reply in a thread.
  private var sendBar: some View {
    HStack(spacing: Theme.Spacing.barGap) {
      Button {
        Task { await send(as: .hermes) }
      } label: {
        Label("Send to Hermes", systemImage: "arrow.up")
          .frame(maxWidth: .infinity)
          .foregroundStyle(model.canSend ? Theme.Accent.onFill : Theme.Ink.muted)
      }
      // The disabled button swaps to a quiet panel with a muted label, like the toolbar Send it replaces.
      .buttonStyle(.borderedProminent)
      .tint(model.canSend ? Theme.Accent.fill : Theme.Surface.elevated)
      .disabled(!model.canSend)
      .accessibilityIdentifier("composer.send")

      if model.offersTranscribe {
        Button {
          Task { await send(as: .transcribe) }
        } label: {
          Label("Transcribe", systemImage: "text.alignleft")
        }
        .buttonStyle(.bordered)
        .tint(Theme.Accent.tint)
        .disabled(!model.canTranscribe)
        .accessibilityHint("Sends the text as a memo that is only transcribed.")
        .accessibilityIdentifier("composer.send.transcribe")
      }
    }
    .controlSize(.large)
    .padding(.horizontal, Theme.Spacing.lg)
    .padding(.vertical, Theme.Spacing.barGap)
    .background(Theme.Surface.background)
  }

  /// The pictures of the memo: the plus button and what was picked, with a note when one did not make it in.
  private var attachments: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      HStack(spacing: Theme.Spacing.sm) {
        AttachmentMenu(isEnabled: !model.isSending) { attachmentRequest = $0 }
        AttachmentStrip(
          pictures: model.tray.pictures, preparing: model.tray.preparing,
          onRemove: { id in Task { await model.tray.remove(id) } })
        Spacer(minLength: 0)
      }
      if let notice = model.tray.notice {
        Text(verbatim: noticeText(notice))
          .themeFont(.footnote)
          .foregroundStyle(Theme.Status.bad)
          .accessibilityIdentifier("composer.attachments.notice")
      }
    }
  }

  private func noticeText(_ notice: AttachmentTray.Notice) -> String {
    switch notice {
    case .limitReached:
      String(
        localized: "A memo carries at most 6 pictures.", comment: "Composer notice when a seventh picture is added")
    case .unreadable:
      String(localized: "That picture could not be read.", comment: "Composer notice when a picture cannot be decoded")
    }
  }

  /// The model of the memo, as in the take screen. It applies to Hermes only: Transcribe runs no model.
  @ViewBuilder private var presetRow: some View {
    if model.offersPreset, let current = model.shownPreset {
      HStack {
        PresetChip(
          current: current, options: model.presetOptions, isAboveDefault: model.isPresetAboveDefault,
          identifier: "composer.preset", onSelect: { model.chosenPreset = $0 })
        Spacer(minLength: 0)
      }
    }
  }

  private var counter: String {
    let count = model.characterCount
    guard model.isOverLimit else { return String(localized: "\(count) characters", comment: "Composer counter") }
    let limit = CreateTextMemoRequest.maxTextCharacters
    return String(localized: "\(count) of \(limit) characters", comment: "Composer counter past the limit")
  }

  private var hint: some View {
    Label {
      Text(
        model.threadId == nil
          ? "Typed memos land in the same history as spoken ones."
          : "Continues this conversation.", comment: "Composer hint")
    } icon: {
      Image(systemName: model.threadId == nil ? "mic" : "bubble.left.and.bubble.right")
        .foregroundStyle(Theme.Accent.tint)
    }
    .themeFont(.footnote)
    .foregroundStyle(Theme.Ink.secondary)
    .detailCard()
  }

  private func send(as mode: MemoMode) async {
    guard let outcome = await model.send(mode: mode) else { return }
    switch outcome {
    case .sent(let memo): onSent(memo)
    case .queued: onQueued()
    case .refused, .stalled: return
    }
    dismiss()
  }
}
