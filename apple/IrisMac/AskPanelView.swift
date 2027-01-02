import AppKit
import IrisCore
import IrisUI
import SwiftUI

/// The ask panel's content, top to bottom: the field with its buttons, the chat the question would continue, what became of the last
/// question, its answer, and the foot with the keys.
struct AskPanelView: View {
  let model: AskPanelModel
  /// Told the content's size whenever it changes (the field and the answer grow), so the panel follows it.
  var onResize: (CGSize) -> Void = { _ in }

  @FocusState private var focused: Bool
  /// The source the plus button chose; `attachmentSources` takes it up.
  @State private var attachmentRequest: AttachmentSource?

  private var root: MacCompositionRoot { model.root }
  private var isSetUp: Bool { model.state != .notSetUp }

  var body: some View {
    let composer = model.composer
    VStack(alignment: .leading, spacing: 0) {
      if isSetUp {
        AttachmentStrip(
          pictures: composer.tray.pictures, preparing: composer.tray.preparing,
          onRemove: { id in Task { await composer.tray.remove(id) } })
      }
      askRow(composer)
      if isSetUp {
        if let chat = model.recentChat { chatRow(chat) }
        note(composer)
        if let answer = model.answer {
          Divider().overlay(Theme.Surface.hairline).padding(.vertical, Theme.Spacing.snug)
          MacAskConversation(root: root, answer: answer, maxHeight: Theme.Spacing.askPanelAnswerMaxHeight) {
            model.openInWindow()
          }
          .accessibilityIdentifier("mac.ask.answer")
        }
      } else {
        setUp
      }
      foot
    }
    .padding(.horizontal, Theme.Spacing.md)
    .padding(.vertical, Theme.Spacing.snug)
    .frame(width: Theme.Spacing.askPanelWidth, alignment: .leading)
    .background(Theme.Surface.elevated, in: .rect(cornerRadius: Theme.Spacing.askPanelRadius))
    .overlay { RoundedRectangle(cornerRadius: Theme.Spacing.askPanelRadius).stroke(Theme.Surface.hairline) }
    .attachmentSources(tray: composer.tray, request: $attachmentRequest)
    .attachmentPaste(tray: composer.tray)
    .tint(Theme.Accent.fill)
    .environment(\.replyImageStore, root.replyImages)
    .environment(\.artifactStore, root.artifacts)
    .environment(\.factoryConsole, root.factory.base)
    .replyLinks()
    .onGeometryChange(for: CGSize.self) {
      $0.size
    } action: {
      onResize($0)
    }
    // The panel keeps its content between openings, so a first appearance is not the only moment the field takes the keyboard.
    .task { focused = true }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
      if (note.object as? NSWindow)?.title == AskPanelController.title { focused = true }
    }
    .accessibilityIdentifier("mac.ask.panel")
  }

  // MARK: Question

  private func askRow(_ composer: ComposerModel) -> some View {
    HStack(alignment: .bottom, spacing: Theme.Spacing.macComposerGap) {
      AttachmentMenu(size: Theme.Spacing.macComposerButtonSize, isEnabled: isSetUp && !composer.isSending) {
        attachmentRequest = $0
      }
      .macTooltip(
        MacTooltip(
          String(localized: "Add a picture", comment: "Tooltip of the composer's plus button"),
          String(
            localized: "Attach a file, or the picture on the pasteboard",
            comment: "Tooltip of the composer's plus button"))
      )
      MacPromptField(
        model: composer, placeholder: placeholder, isEnabled: isSetUp, identifier: "mac.ask.field",
        onLeave: { model.close() }, onTab: { model.switchChat() }, focus: $focused,
        onSend: {
          send()
        })
      microphone
      sendButton(composer)
    }
    .frame(minHeight: Theme.Spacing.askPanelRowHeight)
  }

  private var placeholder: String {
    if isSetUp { return String(localized: "Ask Hermes…", comment: "Ask panel field placeholder") }
    if root.isKeychainUnreadable { return MacConnectionStatus.unreadableTitle }
    return String(localized: "Connect Iris in Settings first.", comment: "Composer placeholder without a connection")
  }

  private var microphone: some View {
    Button {
      model.talk()
    } label: {
      Image(systemName: "mic")
        .foregroundStyle(Theme.Accent.tint)
        .frame(width: Theme.Spacing.macComposerButtonSize, height: Theme.Spacing.macComposerButtonSize)
        .contentShape(.circle)
    }
    .buttonStyle(.plain)
    .disabled(!isSetUp || root.recording.isVisible)
    .macTooltip(
      MacTooltip(
        model.continues == nil
          ? String(localized: "Talk to Hermes", comment: "Composer: starts a voice memo for Hermes")
          : String(localized: "Reply by voice", comment: "Composer: records a spoken reply in the conversation"),
        model.continues == nil
          ? String(localized: "Record a voice memo for Hermes", comment: "Tooltip of the composer's microphone")
          : String(
            localized: "Record your reply to this conversation by voice",
            comment: "Tooltip of the composer's microphone in a conversation"),
        disabledBecause: root.recording.isVisible
          ? String(
            localized: "The recording panel is open.",
            comment: "Tooltip of the ask panel's microphone while a take runs or its message shows")
          : nil)
    )
    .accessibilityLabel(
      model.continues == nil
        ? Text("Talk to Hermes", comment: "Composer: starts a voice memo for Hermes")
        : Text("Reply by voice", comment: "Composer: records a spoken reply in the conversation")
    )
    .accessibilityIdentifier("mac.ask.mic")
  }

  private func sendButton(_ composer: ComposerModel) -> some View {
    let ready = composer.canSend && isSetUp
    return Button(action: send) {
      Group {
        if composer.isSending {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: "arrow.up").accessibilityHidden(true).fontWeight(.semibold)
        }
      }
      .foregroundStyle(ready ? Theme.Accent.onFill : Theme.Ink.muted)
      .frame(width: Theme.Spacing.macComposerButtonSize, height: Theme.Spacing.macComposerButtonSize)
      .background(ready ? Theme.Accent.fill : Theme.Surface.panel, in: .circle)
      .contentShape(.circle)
    }
    .buttonStyle(.plain)
    .disabled(!ready)
    .macTooltip(
      MacTooltip(
        String(localized: "Send to Hermes", comment: "Composer: sends the text to Hermes"),
        model.continues == nil
          ? String(
            localized: "Send the question to Hermes as a new memo", comment: "Tooltip of the ask panel's send")
          : String(
            localized: "Send the text to Hermes as your reply",
            comment: "Tooltip of the composer's send in a conversation"),
        shortcut: "↩",
        disabledBecause: composer.macSendBlockedReason(
          whenEmpty: String(
            localized: "Type a question first.", comment: "Tooltip of the ask panel's send while the field is empty")))
    )
    .accessibilityLabel(Text("Send to Hermes", comment: "Composer: sends the text to Hermes"))
    .accessibilityIdentifier("mac.ask.send")
  }

  private func send() {
    Task { await model.send() }
  }

  // MARK: Chat

  private func chatRow(_ chat: AskPanelModel.Chat) -> some View {
    let isOn = model.continues != nil
    return Button {
      model.switchChat()
    } label: {
      HStack(spacing: Theme.Spacing.snug) {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
        Text(
          "Continue: “\(chat.title)”", comment: "Ask panel: the question goes into this chat; the argument is its title"
        )
        .lineLimit(1)
        .truncationMode(.tail)
        Spacer(minLength: 0)
        Text(verbatim: "⇥").foregroundStyle(Theme.Ink.faint).accessibilityHidden(true)
      }
      .macFont(.caption, weight: isOn ? .semibold : .regular)
      .foregroundStyle(isOn ? Theme.Accent.tint : Theme.Ink.muted)
      .padding(.horizontal, Theme.Spacing.snug)
      .frame(height: Theme.Spacing.askPanelChatHeight)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(model.composer.isSending)
    .macTooltip(
      MacTooltip(
        String(localized: "Last chat", comment: "Tooltip title of the ask panel's Continue line"),
        isOn
          ? String(
            localized: "Send the question into a new chat instead",
            comment: "Tooltip of the ask panel's Continue line while it is on")
          : String(
            localized: "Send the question into this chat instead of a new one",
            comment: "Tooltip of the ask panel's Continue line"),
        shortcut: "⇥")
    )
    .accessibilityAddTraits(isOn ? .isSelected : [])
    .accessibilityIdentifier("mac.ask.continue")
  }

  // MARK: Notes

  @ViewBuilder private func note(_ composer: ComposerModel) -> some View {
    if let failure = composer.failure {
      line(failure, color: Theme.Status.bad, identifier: "mac.ask.error")
    }
    if let notice = composer.tray.notice {
      line(notice.macText, color: Theme.Status.bad, identifier: "mac.ask.attachments.notice")
    }
    if model.isQueued {
      line(
        String(
          localized: "Queued. It is sent as soon as the server answers.",
          comment: "Note under the composer after a memo went to the outbox"),
        color: Theme.Ink.muted, identifier: "mac.ask.queued")
    }
  }

  private func line(_ text: String, color: Color, identifier: String) -> some View {
    Text(verbatim: text)
      .macFont(.caption)
      .foregroundStyle(color)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, Theme.Spacing.snug)
      .padding(.vertical, Theme.Spacing.hair)
      .accessibilityIdentifier(identifier)
  }

  @ViewBuilder private var setUp: some View {
    if root.isKeychainUnreadable {
      MacKeychainNotice(root: root).padding(.vertical, Theme.Spacing.snug)
    } else {
      Button(String(localized: "Set Up Iris", comment: "Opens the onboarding window")) { model.setUp() }
        .buttonStyle(.borderedProminent)
        .padding(.vertical, Theme.Spacing.snug)
        .frame(maxWidth: .infinity)
        .macTooltip(
          MacTooltip(
            String(localized: "Set Up Iris", comment: "Opens the onboarding window"),
            String(
              localized: "Open the setup window to connect Iris to the server", comment: "Tooltip of Set Up Iris"))
        )
        .accessibilityIdentifier("mac.ask.connect")
    }
  }

  // MARK: Foot

  private var foot: some View {
    HStack(spacing: Theme.Spacing.lg) {
      if model.answer != nil {
        footButton(
          model.isCopied
            ? String(localized: "Copied", comment: "Copy button right after a copy")
            : String(localized: "Copy", comment: "Copies the text"),
          key: "⇧⌘C", identifier: "mac.ask.copy"
        ) {
          model.copy()
        }
        .keyboardShortcut("c", modifiers: [.command, .shift])
        .disabled(model.copyText == nil)
      }
      if model.canOpenInWindow {
        footButton(
          String(localized: "Open in Iris", comment: "Ask panel: shows the chat in the main window"), key: "⌘O",
          identifier: "mac.ask.open"
        ) {
          model.openInWindow()
        }
        .keyboardShortcut("o", modifiers: .command)
      }
      Spacer(minLength: 0)
      footButton(String(localized: "Close", comment: "Closes the ask panel"), key: "Esc", identifier: "mac.ask.close") {
        model.close()
      }
      .keyboardShortcut(.cancelAction)
    }
    .padding(.horizontal, Theme.Spacing.snug)
    .frame(height: Theme.Spacing.askPanelFootHeight)
  }

  private func footButton(_ title: String, key: String, identifier: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: Theme.Spacing.snug) {
        Text(verbatim: title).foregroundStyle(Theme.Ink.secondary)
        Text(verbatim: key).foregroundStyle(Theme.Ink.faint).accessibilityHidden(true)
      }
      .macFont(.caption)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityIdentifier(identifier)
  }
}

/// The turns of the ask panel's answer, as tall as they are up to `maxHeight`, then scrolling. It reloads when the popover's list
/// hears the memo change, which is when the stored answer replaces the stream.
struct MacAskConversation: View {
  let root: MacCompositionRoot
  let answer: MacMemoDetailModel
  let maxHeight: CGFloat
  /// The panel has no reply bar for a question: "Own answer" continues in the window.
  let onOwnAnswer: () -> Void

  var body: some View {
    ScrollView {
      MacConversationView(
        turns: answer.turnsSinceQuestion, onCopy: { answer.copyTurn($0) }, onOpenImage: { _ in },
        asks: AskControls(
          slot: { id in answer.memo(id: id).flatMap { answer.asks.slot(for: $0) } }, onOwnAnswer: onOwnAnswer),
        onStop: { id in Task { await answer.stop(memoID: id) } }, stopping: answer.stopping)
    }
    .frame(maxHeight: maxHeight)
    .fixedSize(horizontal: false, vertical: true)
    .task(id: root.history.revision(of: answer.memoID) + root.reconnects) { await answer.load() }
  }
}
