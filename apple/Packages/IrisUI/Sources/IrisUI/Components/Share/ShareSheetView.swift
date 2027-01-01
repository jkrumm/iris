import IrisCore
import SwiftUI

/// The share extension's sheet: what was shared (pictures, a PDF, text, a link, or a recording with the choice to transcribe it or ask about it), a field for what Hermes should do with them, the model
/// chip when the server has presets, and Send. It sends from here; a failure keeps everything and the button turns to Try again.
/// `onFinished` is called once the confirmation has been shown; `onCancel` when the user closes the sheet.
public struct ShareSheetView: View {
  @Bindable private var model: ShareModel
  private let onCancel: () -> Void
  private let onFinished: () -> Void
  /// How long the confirmation stays before the sheet closes.
  private let confirmationSeconds: Double
  @FocusState private var isFocused: Bool

  public init(
    model: ShareModel, confirmationSeconds: Double = 1.2, onCancel: @escaping () -> Void,
    onFinished: @escaping () -> Void
  ) {
    self.model = model
    self.confirmationSeconds = confirmationSeconds
    self.onCancel = onCancel
    self.onFinished = onFinished
  }

  private var isSending: Bool { model.phase == .sending }

  public var body: some View {
    VStack(spacing: 0) {
      header
      if model.isKeychainUnreadable {
        unreadable
      } else if !model.hasConnection {
        notConnected
      } else if model.phase == .sent {
        confirmation
      } else {
        form
      }
    }
    .background(Theme.Surface.background)
    .task(id: model.phase) {
      guard model.phase == .sent else { return }
      try? await Task.sleep(for: .seconds(confirmationSeconds))
      onFinished()
    }
    .task { await model.refreshPresets() }
    .task { await model.refreshFactory() }
  }

  private var header: some View {
    ZStack {
      Text(verbatim: "Iris")  // l10n:ignore the app's name
        .themeFont(.body, weight: .semibold)
        .foregroundStyle(Theme.Ink.primary)
        .accessibilityAddTraits(.isHeader)
      HStack {
        Button {
          Task {
            await model.discard()
            onCancel()
          }
        } label: {
          Text("Cancel", bundle: #bundle, comment: "Closes the share sheet")
        }
        .disabled(isSending || model.isDiscarding)
        .accessibilityIdentifier("share.cancel")
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, Theme.Spacing.lg)
    .padding(.vertical, Theme.Spacing.md)
  }

  private var form: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
      AttachmentStrip(
        pictures: model.tray.pictures, preparing: model.tray.preparing,
        onRemove: { id in Task { await model.remove(picture: id) } })
      documentRow
      audioRow
      refusalRow
      sharedTextRow
      linkRow
      if model.audio != nil {
        audioModePicker
      } else if model.audioRefusal == nil {
        field
      }
      // A refused recording is shared alone and cannot be sent, so there is nothing to pick for it.
      if model.audioRefusal == nil {
        destinationRow
        if model.destination == nil, model.audio == nil || model.audioMode == .hermes { presetRow }
      }
      status
      Spacer(minLength: 0)
      sendButton
    }
    .disabled(isSending)
    .padding(.horizontal, Theme.Spacing.lg)
    .padding(.bottom, Theme.Spacing.lg)
  }

  @ViewBuilder private var documentRow: some View {
    if let document = model.document {
      HStack(spacing: Theme.Spacing.sm) {
        Image(systemName: "doc.text")
          .foregroundStyle(Theme.Accent.tint)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Theme.Spacing.hair) {
          Text(verbatim: document.name)
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(Theme.Ink.primary)
          Group {
            if let last = model.lastPageSent {
              Text(verbatim: ShareWords.localized.pagesCut(last, document.pageCount))
            } else {
              Text("\(document.pageCount) pages", bundle: #bundle, comment: "Page count of a shared PDF")
            }
          }
          .foregroundStyle(Theme.Ink.secondary)
        }
        .accessibilityElement(children: .combine)
        Spacer(minLength: 0)
        Button {
          model.removeDocument()
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(Theme.Ink.muted)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Remove file", bundle: #bundle, comment: "Button that takes a shared PDF out"))
        .accessibilityIdentifier("share.document.remove")
      }
      .themeFont(.footnote)
      .irisDetailCard()
      .accessibilityIdentifier("share.document")
    }
  }

  @ViewBuilder private var audioRow: some View {
    if let audio = model.audio {
      HStack(spacing: Theme.Spacing.sm) {
        Image(systemName: "waveform")
          .foregroundStyle(Theme.Accent.tint)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Theme.Spacing.hair) {
          Text(verbatim: audio.name)
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(Theme.Ink.primary)
          Text(verbatim: Duration.seconds(audio.seconds.rounded()).formatted(.time(pattern: .minuteSecond)))
            .monospacedDigit()
            .foregroundStyle(Theme.Ink.secondary)
        }
        Spacer(minLength: 0)
      }
      .themeFont(.footnote)
      .irisDetailCard()
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("share.audio")
    }
  }

  private var audioModePicker: some View {
    Picker(selection: $model.audioMode) {
      Text("Transcribe", bundle: #bundle, comment: "Share sheet: turn a shared recording into text")
        .tag(MemoMode.transcribe)
      Text("Ask Iris about it", bundle: #bundle, comment: "Share sheet: hand a shared recording to the assistant")
        .tag(MemoMode.hermes)
    } label: {
      Text("Action", bundle: #bundle, comment: "VoiceOver label of the choice for a shared recording")
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .accessibilityIdentifier("share.audio.mode")
  }

  private func message(for refusal: SharedAudio.Refusal) -> String {
    switch refusal.reason {
    case .notCopied:
      String(
        localized: "The audio could not be prepared. Is the storage full?", bundle: #bundle,
        comment: "Share sheet error when a recording cannot be converted")
    case .unreadable:
      String(
        localized: "Iris can't read the audio file \(refusal.name).", bundle: #bundle,
        comment: "Share sheet: a shared recording cannot be read")
    case .tooLong:
      String(
        localized: "\(refusal.name) is longer than 60 minutes.", bundle: #bundle,
        comment: "Share sheet: a shared recording is too long")
    }
  }

  @ViewBuilder private var refusalRow: some View {
    if let refusal = model.audioRefusal {
      Text(verbatim: message(for: refusal))
        .themeFont(.footnote)
        .foregroundStyle(Theme.Status.bad)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("share.audio.refusal")
    }
    if let refusal = model.refusal {
      Text(verbatim: message(for: refusal))
        .themeFont(.footnote)
        .foregroundStyle(Theme.Status.bad)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("share.refusal")
    }
  }

  @ViewBuilder private var sharedTextRow: some View {
    if !model.sharedText.isEmpty {
      Label {
        Text(verbatim: model.sharedText)
          .lineLimit(3)
      } icon: {
        Image(systemName: "text.quote")
          .foregroundStyle(Theme.Accent.tint)
      }
      .themeFont(.footnote)
      .foregroundStyle(Theme.Ink.secondary)
      .irisDetailCard()
      .accessibilityElement(children: .combine)
      .accessibilityHint(
        Text("Shared text", bundle: #bundle, comment: "VoiceOver label of the text row in the share sheet")
      )
      .accessibilityIdentifier("share.text")
    }
  }

  private func message(for refusal: SharedDocument.Refusal) -> String {
    switch refusal {
    case .scan:
      String(
        localized: "Iris can't read this PDF: it has only pictures of pages, no text.", bundle: #bundle,
        comment: "Share sheet: a scanned PDF is refused")
    case .locked:
      String(
        localized: "Iris can't read this PDF because it's password-protected.", bundle: #bundle,
        comment: "Share sheet: a locked PDF is refused")
    case .unreadable:
      String(
        localized: "Iris can't read this file.", bundle: #bundle,
        comment: "Share sheet: a shared PDF or text file cannot be read")
    }
  }

  @ViewBuilder private var linkRow: some View {
    if let link = model.link {
      Label {
        Text(verbatim: link.absoluteString)
          .lineLimit(2)
          .truncationMode(.middle)
      } icon: {
        Image(systemName: "link")
          .foregroundStyle(Theme.Accent.tint)
      }
      .themeFont(.footnote)
      .foregroundStyle(Theme.Ink.secondary)
      .irisDetailCard()
      .accessibilityElement(children: .combine)
      .accessibilityHint(
        Text("Shared link", bundle: #bundle, comment: "VoiceOver label of the link row in the share sheet")
      )
      .accessibilityIdentifier("share.link")
    }
  }

  private var field: some View {
    let placeholder = String(
      localized: "What should Hermes do with this?", bundle: #bundle,
      comment: "Placeholder of the field in the share sheet")
    return TextEditor(text: $model.text)
      .focused($isFocused)
      .scrollContentBackground(.hidden)
      .font(.system(size: 17))
      .foregroundStyle(Theme.Ink.primary)
      .overlay(alignment: .topLeading) {
        if model.text.isEmpty {
          Text(verbatim: placeholder)
            .font(.system(size: 17))
            .foregroundStyle(Theme.Ink.faint)
            .padding(.top, Theme.Spacing.sm)
            .padding(.leading, Theme.Spacing.xs)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .frame(height: 96)
      .irisDetailCard()
      .accessibilityLabel(Text(verbatim: placeholder))
      .accessibilityIdentifier("share.field")
      .task { isFocused = true }
  }

  @ViewBuilder private var presetRow: some View {
    if model.offersPreset, let current = model.shownPreset {
      HStack {
        PresetChip(
          current: current, options: model.presetOptions, isAboveDefault: model.isPresetAboveDefault,
          identifier: "share.preset", onSelect: { model.chosenPreset = $0 })
        Spacer(minLength: 0)
      }
    }
  }

  /// Hermes, or a chat of the software factory, when the factory answers and nothing but words and a link are shared.
  @ViewBuilder private var destinationRow: some View {
    if let chats = model.factoryChats, model.offersFactory {
      Menu {
        Button {
          model.destination = nil
        } label: {
          Text(verbatim: "Hermes")  // l10n:ignore a name
        }
        Section {
          ForEach(chats.open) { chat in
            Button {
              model.destination = .chat(chat.thread)
            } label: {
              Text(verbatim: chat.title)
            }
          }
        } header: {
          Text("Open chats", bundle: #bundle, comment: "Section of the factory chat picker")
        }
        Section {
          ForEach(chats.on) { product in
            Button {
              model.destination = .newChat(product: product.product)
            } label: {
              Text(verbatim: product.name)
            }
          }
          Button {
            model.destination = .newChat(product: nil)
          } label: {
            Text(verbatim: FactoryWords.noProduct)
          }
        } header: {
          Text("New chat", bundle: #bundle, comment: "Section of the factory chat picker")
        }
      } label: {
        Label {
          Text(verbatim: destinationName(chats))
            .lineLimit(1)
        } icon: {
          Image(systemName: "paperplane")
        }
        .themeFont(.footnote, weight: .medium)
      }
      .accessibilityIdentifier("share.destination")
    }
  }

  private func destinationName(_ chats: FactoryChats) -> String {
    switch model.destination {
    case nil: FactoryWords.send
    case .chat(let number): chats.open.first { $0.thread == number }?.title ?? "#\(number)"
    case .newChat(let slug):
      newChatName(chats.on.first { $0.product == slug }?.name ?? FactoryWords.noProduct)
    }
  }

  private func newChatName(_ product: String) -> String {
    String(
      localized: "New chat: \(product)", bundle: #bundle,
      comment: "Share sheet: the words begin a new factory chat for this product")
  }

  @ViewBuilder private var status: some View {
    if isSending {
      HStack(spacing: Theme.Spacing.sm) {
        ProgressView()
        sendingText
          .themeFont(.footnote)
          .foregroundStyle(Theme.Ink.secondary)
      }
      .accessibilityIdentifier("share.sending")
    } else if case .failed(let failure) = model.phase {
      Text(verbatim: message(for: failure))
        .themeFont(.footnote)
        .foregroundStyle(Theme.Status.bad)
        .accessibilityIdentifier("share.error")
    } else if let notice = model.tray.notice {
      Text(verbatim: message(for: notice))
        .themeFont(.footnote)
        .foregroundStyle(Theme.Status.bad)
        .accessibilityIdentifier("share.notice")
    } else if model.isOverLimit {
      Text(verbatim: "\(model.characterCount) / \(CreateTextMemoRequest.maxTextCharacters)")  // l10n:ignore a count
        .themeFont(.footnote)
        .foregroundStyle(Theme.Status.bad)
        .monospacedDigit()
    }
  }

  private var sendingText: Text {
    switch model.audioStep {
    case .preparing:
      Text("Preparing the audio…", bundle: #bundle, comment: "Share sheet while a recording is converted")
    case .sending(let part, let parts):
      Text("Sending part \(part) of \(parts)…", bundle: #bundle, comment: "Share sheet while a recording uploads")
    case nil:
      Text("Sending…", bundle: #bundle, comment: "Share sheet while the pictures upload and the memo is created")
    }
  }

  private var sendButton: some View {
    Button {
      Task { await model.send() }
    } label: {
      Group {
        if case .failed = model.phase {
          Label {
            Text("Try again", bundle: #bundle, comment: "Button of the share sheet after a send failed")
          } icon: {
            Image(systemName: "arrow.clockwise")
          }
        } else {
          Label {
            Text("Send", bundle: #bundle, comment: "Button that sends the share sheet's memo")
          } icon: {
            Image(systemName: "arrow.up")
          }
        }
      }
      .frame(maxWidth: .infinity)
      .foregroundStyle(model.canSend ? Theme.Accent.onFill : Theme.Ink.muted)
    }
    .buttonStyle(.borderedProminent)
    .tint(model.canSend ? Theme.Accent.fill : Theme.Surface.elevated)
    .controlSize(.large)
    .disabled(!model.canSend)
    .accessibilityIdentifier("share.send")
  }

  private var confirmation: some View {
    VStack(spacing: Theme.Spacing.md) {
      Spacer(minLength: 0)
      Image(systemName: "checkmark.circle.fill")
        .font(.system(size: 56))
        .foregroundStyle(Theme.Status.good)
        .accessibilityHidden(true)
      Text("Sent", bundle: #bundle, comment: "Confirmation the share sheet shows once the memo is sent")
        .themeFont(.title3, weight: .semibold)
        .foregroundStyle(Theme.Ink.primary)
      Group {
        if model.audio != nil, model.audioMode == .transcribe {
          Text("The text comes as a notification.", bundle: #bundle, comment: "Second line after a recording was sent")
        } else if model.destination == nil {
          Text(
            "Hermes answers as a notification.", bundle: #bundle,
            comment: "Second line of the share sheet's confirmation")
        } else {
          Text("Sent to the chat", bundle: #bundle, comment: "Memo line once its words are in a factory chat")
        }
      }
      .themeFont(.footnote)
      .foregroundStyle(Theme.Ink.secondary)
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("share.sent")
  }

  private var unreadable: some View {
    VStack(spacing: Theme.Spacing.md) {
      Spacer(minLength: 0)
      Image(systemName: "lock.trianglebadge.exclamationmark")
        .font(.system(size: 40))
        .foregroundStyle(Theme.Ink.muted)
        .accessibilityHidden(true)
      KeychainUnreadableLine()
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Spacing.xl)
    .frame(maxWidth: .infinity)
  }

  private var notConnected: some View {
    VStack(spacing: Theme.Spacing.md) {
      Spacer(minLength: 0)
      Image(systemName: "wifi.slash")
        .font(.system(size: 40))
        .foregroundStyle(Theme.Ink.muted)
        .accessibilityHidden(true)
      Text(
        "Iris is not connected yet", bundle: #bundle, comment: "Share sheet title when no server connection is saved"
      )
      .themeFont(.title3, weight: .semibold)
      .foregroundStyle(Theme.Ink.primary)
      Text(
        "Open Iris and save the server address and device token in Settings, then share again.", bundle: #bundle,
        comment: "Share sheet explanation when no server connection is saved"
      )
      .themeFont(.footnote)
      .foregroundStyle(Theme.Ink.secondary)
      .multilineTextAlignment(.center)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Spacing.xl)
    .frame(maxWidth: .infinity)
    .accessibilityIdentifier("share.notConnected")
  }

  private func message(for failure: ShareModel.Failure) -> String {
    switch failure {
    case .offline where model.audio != nil:
      String(
        localized: "Could not reach Iris. The audio is still here.", bundle: #bundle,
        comment: "Share sheet error when a recording cannot be sent")
    case .offline:
      String(
        localized: "Could not reach Iris. Your text is still here.", bundle: #bundle,
        comment: "Share sheet error when the server cannot be reached")
    case .cannotPrepare:
      String(
        localized: "The audio could not be prepared. Is the storage full?", bundle: #bundle,
        comment: "Share sheet error when a recording cannot be converted")
    case .factoryAway:
      String(
        localized: "The factory does not answer. Your text is still here.", bundle: #bundle,
        comment: "Share sheet error when the factory cannot be reached")
    case .unauthorized:
      String(
        localized:
          "The server does not accept this device's token. Check the connection in Iris. Your text is still here.",
        bundle: #bundle, comment: "Share sheet error when the token is rejected")
    case .rejected(let reason):
      String(
        localized: "The server refused it: \(reason). Your text is still here.", bundle: #bundle,
        comment: "Share sheet error when the server refused the memo")
    }
  }

  private func message(for notice: AttachmentTray.Notice) -> String {
    switch notice {
    case .limitReached:
      String(
        localized: "A memo carries at most 6 pictures.", bundle: #bundle,
        comment: "Share sheet notice when more pictures are shared than a memo carries")
    case .unreadable:
      String(
        localized: "That picture could not be read.", bundle: #bundle,
        comment: "Share sheet notice when a shared picture cannot be decoded")
    case .notAdded:
      String(
        localized: "That picture could not be added.", bundle: #bundle,
        comment: "Share sheet notice when a shared picture was not taken")
    }
  }
}
