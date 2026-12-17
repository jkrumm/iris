import IrisCore
import IrisUI
import SwiftUI

/// The bar pinned to the foot of the detail column where the owner types: a field that grows from one line to eight, a Send
/// button, and a microphone that starts a Hermes take (in a conversation, a take that continues it). Return sends, Shift-Return
/// starts a new line at the caret, Command-Return always sends, Command-L focuses the field and Escape leaves it. A conversation
/// opens with the field focused. A new memo can go to Hermes or be only transcribed (the send is a menu); a reply into a conversation
/// goes to Hermes. What the outbox says (a refusal, "queued") and the length near the server's limit show above the field.
struct MacComposerBar: View {
  let root: MacCompositionRoot
  @Bindable var model: ComposerModel
  /// The open conversation: text typed while its newest reply asks something is the answer.
  var conversation: MacMemoDetailModel?
  /// Each change puts the keyboard into the field ("Own answer" on a question's card).
  var focusRequest = 0
  @FocusState private var focused: Bool
  /// The source the plus button chose; `attachmentSources` takes it up.
  @State private var attachmentRequest: AttachmentSource?
  @State private var isDropTargeted = false

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.hair) {
      notes
      presetRow
      AttachmentStrip(
        pictures: model.tray.pictures, preparing: model.tray.preparing,
        onRemove: { id in Task { await model.tray.remove(id) } })
      HStack(alignment: .bottom, spacing: Theme.Spacing.macComposerGap) {
        attach
        microphone
        field
        send
      }
    }
    .attachmentSources(tray: model.tray, request: $attachmentRequest)
    .attachmentDrop(tray: model.tray, isTargeted: $isDropTargeted)
    .attachmentPaste(tray: model.tray)
    .overlay {
      if isDropTargeted {
        RoundedRectangle(cornerRadius: Theme.Radius.card)
          .strokeBorder(Theme.Accent.tint, style: StrokeStyle(lineWidth: 2, dash: [6]))
          .allowsHitTesting(false)
      }
    }
    .frame(maxWidth: Theme.Spacing.macReadableWidth)
    .padding(.horizontal, Theme.Spacing.macDetailMargin)
    .padding(.vertical, Theme.Spacing.macComposerInsetVertical)
    .frame(maxWidth: .infinity)
    .background(Theme.Surface.background)
    .overlay(alignment: .top) { Divider().overlay(Theme.Surface.hairline) }
    .task { focused = true }
    .onChange(of: conversationPreset, initial: true) { model.conversationPreset = conversationPreset }
    .onChange(of: focusRequest) { focused = true }
    .background {
      // Command-L: the keyboard goes to the field from anywhere in the window.
      Button(action: { focused = true }) { Color.clear }
        .keyboardShortcut("l")
        .opacity(0)
        .accessibilityHidden(true)
    }
    .accessibilityIdentifier("mac.composer")
  }

  // MARK: Model

  /// What the server runs the next reply on when none is sent: the newest live memo's preset (a turn still queued or running counts),
  /// else the thread's.
  private var conversationPreset: String? {
    let newest = conversation?.thread?.memos.last(where: { !$0.isDeleted }) ?? conversation?.memo
    return newest?.preset ?? conversation?.thread?.thread.preset
  }

  /// The model of the memo, above the field. It applies to Hermes only: Transcribe runs no model, and a server without presets
  /// offers none.
  @ViewBuilder private var presetRow: some View {
    if model.offersPreset, let current = model.shownPreset {
      PresetChip(
        current: current, options: model.presetOptions, isAboveDefault: model.isPresetAboveDefault, style: .mac,
        identifier: "mac.composer.preset", onSelect: { model.chosenPreset = $0 })
    }
  }

  // MARK: Field

  private var placeholder: String {
    guard root.isConfigured else {
      return String(localized: "Connect Iris in Settings first.", comment: "Composer placeholder without a connection")
    }
    return model.threadId == nil
      ? String(localized: "What should Iris do?", comment: "Composer placeholder")
      : String(localized: "Reply to Hermes…", comment: "Composer placeholder when continuing a conversation")
  }

  private var field: some View {
    MacPromptField(
      model: model, placeholder: placeholder, isEnabled: root.isConfigured, identifier: "mac.composer.field",
      leavesOnEscape: true, focus: $focused
    ) {
      submit(.hermes)
    }
  }

  // MARK: Buttons

  /// The plus button: a file, or the picture on the pasteboard. A picture can also be pasted or dropped on the bar.
  private var attach: some View {
    AttachmentMenu(size: Theme.Spacing.macComposerButtonSize, isEnabled: root.isConfigured && !model.isSending) {
      attachmentRequest = $0
    }
    .macTip(
      MacTip(
        String(localized: "Add a picture", comment: "Tooltip of the composer's plus button"),
        String(
          localized: "Attach a file, or the picture on the pasteboard",
          comment: "Tooltip of the composer's plus button"),
        disabledBecause: unavailableReason)
    )
  }

  /// Why the composer's buttons are off: the connection is missing, or a memo is on its way.
  private var unavailableReason: String? {
    guard root.isConfigured else {
      return String(localized: "Connect Iris in Settings first.", comment: "Composer placeholder without a connection")
    }
    guard !model.isSending else {
      return String(localized: "The memo is being sent.", comment: "Tooltip of the composer's buttons while it sends")
    }
    return nil
  }

  private var microphone: some View {
    Button {
      root.talk(in: model.threadId)
    } label: {
      Image(systemName: "mic")
        .foregroundStyle(Theme.Accent.tint)
        .frame(width: Theme.Spacing.macComposerButtonSize, height: Theme.Spacing.macComposerButtonSize)
        .contentShape(.circle)
    }
    .buttonStyle(.plain)
    .disabled(!root.isConfigured)
    .macTip(
      MacTip(
        model.threadId == nil
          ? String(localized: "Talk to Hermes", comment: "Composer: starts a voice memo for Hermes")
          : String(localized: "Reply by voice", comment: "Composer: records a spoken reply in the conversation"),
        model.threadId == nil
          ? String(localized: "Record a voice memo for Hermes", comment: "Tooltip of the composer's microphone")
          : String(
            localized: "Record your reply to this conversation by voice",
            comment: "Tooltip of the composer's microphone in a conversation"),
        shortcut: root.hotkey.shortcutDescription,
        disabledBecause: root.isConfigured
          ? nil
          : String(localized: "Connect Iris in Settings first.", comment: "Composer placeholder without a connection"))
    )
    .accessibilityLabel(
      model.threadId == nil
        ? Text("Talk to Hermes", comment: "Composer: starts a voice memo for Hermes")
        : Text("Reply by voice", comment: "Composer: records a spoken reply in the conversation")
    )
    .accessibilityIdentifier("mac.composer.mic")
  }

  /// A new memo offers Transcribe only beside Hermes (the send is a menu); a reply goes to Hermes.
  @ViewBuilder private var send: some View {
    Group {
      if model.offersTranscribe {
        Menu {
          Button(String(localized: "Send to Hermes", comment: "Composer: sends the text to Hermes")) {
            submit(.hermes)
          }
          .help(
            String(
              localized: "Send the text to Hermes as a new memo",
              comment: "Tooltip of the composer menu's Send to Hermes"))
          Button(
            String(localized: "Transcribe only", comment: "Composer: sends the text as a memo that is only transcribed")
          ) {
            submit(.transcribe)
          }
          .help(
            String(
              localized: "Send the text as a new memo that is only transcribed",
              comment: "Tooltip of the composer menu's Transcribe only")
          )
          .disabled(!model.canTranscribe)
          .accessibilityIdentifier("mac.composer.transcribe")
        } label: {
          sendFace
        } primaryAction: {
          submit(.hermes)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
      } else {
        Button {
          submit(.hermes)
        } label: {
          sendFace
        }
        .buttonStyle(.plain)
      }
    }
    .disabled(!model.canSend || !root.isConfigured)
    .macTip(
      MacTip(
        String(localized: "Send to Hermes", comment: "Composer: sends the text to Hermes"),
        model.threadId == nil
          ? String(localized: "Send the text to Hermes as a new memo", comment: "Tooltip of the composer's send")
          : String(
            localized: "Send the text to Hermes as your reply",
            comment: "Tooltip of the composer's send in a conversation"),
        shortcut: "↩",
        disabledBecause: sendUnavailableReason)
    )
    .accessibilityLabel(Text("Send to Hermes", comment: "Composer: sends the text to Hermes"))
    .accessibilityIdentifier("mac.composer.send")
    .background {
      // The guaranteed key: a multi-line field may keep Return for itself.
      Button(action: { if model.canSend { submit(.hermes) } }) { Color.clear }
        .keyboardShortcut(.return, modifiers: .command)
        .opacity(0)
        .accessibilityHidden(true)
    }
  }

  private var sendUnavailableReason: String? {
    unavailableReason
      ?? model.macSendBlockedReason(
        whenEmpty: String(
          localized: "Type something to send first.",
          comment: "Tooltip of the composer's send while the field is empty"))
  }

  private var sendFace: some View {
    let ready = model.canSend && root.isConfigured
    return Group {
      if model.isSending {
        ProgressView().controlSize(.small)
      } else {
        Image(systemName: "arrow.up").fontWeight(.semibold)
      }
    }
    .foregroundStyle(ready ? Theme.Accent.onFill : Theme.Ink.muted)
    .frame(width: Theme.Spacing.macComposerButtonSize, height: Theme.Spacing.macComposerButtonSize)
    .background(ready ? Theme.Accent.fill : Theme.Surface.elevated, in: .circle)
    .contentShape(.circle)
  }

  private func submit(_ mode: MemoMode) {
    Task {
      if mode == .hermes, let conversation, model.tray.isEmpty {
        await send(through: conversation)
      } else {
        await root.sendTyped(model, mode: mode)
      }
    }
  }

  /// The conversation's question first. The field empties at once, so a second Return sends nothing; text the question did
  /// not take comes back ahead of what was typed meanwhile, and text that is no answer goes out on its own.
  private func send(through conversation: MacMemoDetailModel) async {
    let text = model.text
    model.text = ""
    switch await conversation.answer(text) {
    case .answered: return
    case .rejected, .waiting, .unreached:
      model.text = Self.joined(text, model.text)
    case .notAnAnswer:
      let typed = model.text
      model.text = text
      await root.sendTyped(model, mode: .hermes)
      model.text = Self.joined(model.text, typed)
    }
  }

  private static func joined(_ first: String, _ second: String) -> String {
    [first, second].filter { !$0.isEmpty }.joined(separator: "\n")
  }

  // MARK: Notes

  @ViewBuilder private var notes: some View {
    if let failure = model.failure {
      Text(verbatim: failure)
        .macFont(.caption)
        .foregroundStyle(Theme.Status.bad)
        .accessibilityIdentifier("mac.composer.error")
    }
    if let notice = model.tray.notice {
      Text(verbatim: noticeText(notice))
        .macFont(.caption)
        .foregroundStyle(Theme.Status.bad)
        .accessibilityIdentifier("mac.composer.attachments.notice")
    }
    if root.queuedNote == ObjectIdentifier(model) {
      Text(
        "Queued. It is sent as soon as the server answers.",
        comment: "Note under the composer after a memo went to the outbox"
      )
      .macFont(.caption)
      .foregroundStyle(Theme.Ink.muted)
      .accessibilityIdentifier("mac.composer.queued")
    }
    if showsCounter {
      Text(verbatim: counter)
        .macFont(.caption)
        .foregroundStyle(model.isOverLimit ? Theme.Status.bad : Theme.Ink.muted)
        .accessibilityIdentifier("mac.composer.counter")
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

  /// The length shows once it nears the server's limit (80 %), and in red past it.
  private var showsCounter: Bool {
    model.characterCount * 5 > CreateTextMemoRequest.maxTextCharacters * 4
  }

  private var counter: String {
    let count = model.characterCount
    let limit = CreateTextMemoRequest.maxTextCharacters
    return String(localized: "\(count) of \(limit) characters", comment: "Composer counter near the limit")
  }
}

extension ComposerModel {
  /// Why Send is off, by its cause, for its tooltip; nil when Send works (or the model is sending, which the caller names).
  func macSendBlockedReason(whenEmpty empty: String) -> String? {
    guard !canSend, !isSending else { return nil }
    if isOverLimit {
      return String(
        localized: "The text is longer than a memo may be.", comment: "Tooltip of Send while the text is over the limit"
      )
    }
    if tray.preparing > 0 {
      return String(
        localized: "A picture is still being prepared.", comment: "Tooltip of Send while a picture is prepared")
    }
    return empty
  }
}
