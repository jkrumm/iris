import IrisCore
import IrisUI
import SwiftUI

/// The bar pinned to the foot of the detail column where the owner types: a field that grows from one line to eight, a Send
/// button, and a microphone that starts a Hermes take (in a conversation, a take that continues it). Return sends, Shift-Return
/// starts a new line at the caret, Command-Return always sends, Command-L (the Chat menu's Reply) focuses the field and Escape
/// gives the keyboard to the list. The field takes the keyboard only when asked (``MacFocus``), never because a chat was selected. A new memo can
/// go to Hermes or be only transcribed (the send is a menu); a reply into a conversation goes to Hermes, or, in one
/// that came from a factory chat, to who its first line names. What the outbox says (a refusal, "queued") and the length near the server's limit show above the field.
struct MacComposerBar: View {
  let root: MacCompositionRoot
  @Bindable var model: ComposerModel
  /// The open conversation: text typed while its newest reply asks something is the answer.
  var conversation: MacMemoDetailModel?
  @FocusState private var focused: Bool
  /// The source the plus button chose; `attachmentSources` takes it up.
  @State private var attachmentRequest: AttachmentSource?
  @State private var isDropTargeted = false

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.hair) {
      receiverRow
      notes
      // A chat runs no model and takes no pictures.
      if chat == nil { presetRow }
      AttachmentStrip(
        pictures: model.tray.pictures, preparing: model.tray.preparing,
        onRemove: { id in Task { await model.tray.remove(id) } })
      HStack(alignment: .bottom, spacing: Theme.Spacing.macComposerGap) {
        if chat == nil { attach }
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
    .takesKeyboard(.composer, memoID: conversation?.memoID, from: root.focus, focused: $focused)
    .onChange(of: focused) { root.focus.isComposing = focused }
    .onDisappear { root.focus.isComposing = false }
    .onChange(of: conversationPreset, initial: true) { model.conversationPreset = conversationPreset }
    .accessibilityIdentifier("mac.composer")
  }

  // MARK: Receiver

  /// Nil for the New memo page and wherever there is nobody to switch to.
  private var target: ReplyTarget? {
    conversation.map { root.replyTarget(for: $0) }.flatMap { $0.isOffered ? $0 : nil }
  }

  /// The chat the reply goes to; nil is Hermes.
  private var chat: MemoChat? { target?.chat }

  @ViewBuilder private var receiverRow: some View {
    if let conversation, let target {
      ReceiverLine(
        receiver: .init(
          chat: target.chat?.title,
          onSwitch: target.canSwitch ? { conversation.choseHermes.toggle() } : nil)
      )
      .macFont(.caption, weight: .semibold)
      .help(String(localized: "Switch who gets the reply (⇧⌘H)", comment: "Tooltip of the composer's receiver line"))
      .accessibilityIdentifier("mac.composer.receiver")
    }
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

  /// Why there is no connection to send over; nil when there is one.
  private var connectionReason: String? {
    if root.isKeychainUnreadable { return MacConnectionStatus.unreadableTitle }
    guard !root.isConfigured else { return nil }
    return String(localized: "Connect Iris in Settings first.", comment: "Composer placeholder without a connection")
  }

  private var placeholder: String {
    if let reason = connectionReason { return reason }
    if chat != nil { return String(localized: "Reply…", comment: "Composer placeholder when the reply goes to a chat") }
    return model.threadId == nil
      ? String(localized: "What should Iris do?", comment: "Composer placeholder")
      : String(localized: "Reply to Hermes…", comment: "Composer placeholder when continuing a conversation")
  }

  private var field: some View {
    MacPromptField(
      model: model, placeholder: placeholder, isEnabled: root.isConfigured, identifier: "mac.composer.field",
      onLeave: { root.leaveComposer() }, focus: $focused,
      onSend: { submit(.hermes) })
  }

  // MARK: Buttons

  /// The plus button: a file, or the picture on the pasteboard. A picture can also be pasted or dropped on the bar.
  private var attach: some View {
    AttachmentMenu(size: Theme.Spacing.macComposerButtonSize, isEnabled: root.isConfigured && !model.isSending) {
      attachmentRequest = $0
    }
    .macTooltip(
      MacTooltip(
        String(localized: "Add a picture", comment: "Tooltip of the composer's plus button"),
        String(
          localized: "Attach a file, or the picture on the pasteboard",
          comment: "Tooltip of the composer's plus button"),
        disabledBecause: unavailableReason)
    )
  }

  /// Why the composer's buttons are off: the connection is missing, or a memo is on its way.
  private var unavailableReason: String? {
    if let connectionReason { return connectionReason }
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
    .macTooltip(
      MacTooltip(
        model.threadId == nil
          ? String(localized: "Talk to Hermes", comment: "Composer: starts a voice memo for Hermes")
          : String(localized: "Reply by voice", comment: "Composer: records a spoken reply in the conversation"),
        model.threadId == nil
          ? String(localized: "Record a voice memo for Hermes", comment: "Tooltip of the composer's microphone")
          : String(
            localized: "Record your reply to this conversation by voice",
            comment: "Tooltip of the composer's microphone in a conversation"),
        shortcut: root.hotkey.shortcutDescription,
        disabledBecause: connectionReason)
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
    .macTooltip(MacTooltip(sendTitle, sendSentence, shortcut: "↩", disabledBecause: sendUnavailableReason))
    .accessibilityLabel(Text(verbatim: sendTitle))
    .accessibilityIdentifier("mac.composer.send")
    .background {
      // The guaranteed key: a multi-line field may keep Return for itself.
      Button(action: { if model.canSend { submit(.hermes) } }, label: { Color.clear })
        .keyboardShortcut(.return, modifiers: .command)
        .opacity(0)
        .accessibilityHidden(true)
    }
  }

  private var sendTitle: String {
    chat == nil
      ? String(localized: "Send to Hermes", comment: "Composer: sends the text to Hermes")
      : String(localized: "Send to the chat", comment: "Composer: sends the text to the chat named above the field")
  }

  private var sendSentence: String {
    if chat != nil {
      return String(
        localized: "Send the text to the chat as your reply", comment: "Tooltip of the composer's send to a chat")
    }
    return model.threadId == nil
      ? String(localized: "Send the text to Hermes as a new memo", comment: "Tooltip of the composer's send")
      : String(
        localized: "Send the text to Hermes as your reply",
        comment: "Tooltip of the composer's send in a conversation")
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
        Image(systemName: "arrow.up").accessibilityHidden(true).fontWeight(.semibold)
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
        await root.send(model, through: conversation)
      } else {
        await root.sendTyped(model, mode: mode)
      }
    }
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
      Text(verbatim: notice.macText)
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

extension AttachmentTray.Notice {
  var macText: String {
    switch self {
    case .limitReached:
      String(
        localized: "A memo carries at most 6 pictures.", comment: "Composer notice when a seventh picture is added")
    case .unreadable:
      String(localized: "That picture could not be read.", comment: "Composer notice when a picture cannot be decoded")
    case .notAdded:
      String(localized: "That picture could not be added.", comment: "Composer notice when a picture was not taken")
    }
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
