import IrisCore
import SwiftUI

public enum FactoryWords {
  /// The action of a finished memo.
  public static var send: String {
    String(
      localized: "Send to a chat", bundle: #bundle,
      comment: "Action that sends a memo's words to a chat of the software factory")
  }

  public static var noProduct: String {
    String(localized: "No product", bundle: #bundle, comment: "A new factory chat that belongs to no product")
  }

  static func status(_ state: FactorySend.State) -> String {
    switch state {
    case .sending: sending
    case .sent: sent
    case .away:
      String(localized: "The factory does not answer", bundle: #bundle, comment: "The chat picker could not load")
    case .refused(let reason):
      String(
        localized: "Not sent: \(reason)", bundle: #bundle,
        comment: "Memo line when the factory said no, with its own words")
    }
  }

  static var sending: String {
    String(localized: "Sending to the chat…", bundle: #bundle, comment: "Memo line while its words are on the way")
  }

  static var sent: String {
    String(localized: "Sent to the chat", bundle: #bundle, comment: "Memo line once its words are in a factory chat")
  }
}

/// Where a memo's words go: how far that is, the way to the chat once they are there, and Retry or another chat when a send
/// failed. Nothing for a memo that goes to no chat.
public struct FactorySendRow: View {
  private let sends: FactorySends
  private let memo: Memo
  @Environment(\.openURL) private var openURL
  @State private var isChoosing = false

  public init(sends: FactorySends, memo: Memo) {
    self.sends = sends
    self.memo = memo
  }

  public var body: some View {
    if let send = sends.send(of: memo.id) {
      row(icon: icon(send.state), tint: tint(send.state), status: FactoryWords.status(send.state)) {
        if let url = sends.chatURL(of: send) {
          openButton(url)
        } else if send.state == .away || isRefused(send.state) {
          Button {
            sends.retry(memoID: memo.id)
          } label: {
            Text("Retry", bundle: #bundle, comment: "VoiceOver label of the button that retries a failed memo")
          }
          .accessibilityIdentifier("factory.retry")
          if isRefused(send.state) { chooseButton }
        }
      }
      .factoryChatPicker(isPresented: $isChoosing, sends: sends) {
        sends.forget(memoID: memo.id)
        sends.send(memoID: memo.id, target: $0, text: send.text)
      }
    } else if memo.to != nil, memo.to != .hermes, memo.state != .failed {
      // The server delivers it: the line of the chat comes with the memo.
      if let chat = memo.chat {
        row(icon: "checkmark.circle.fill", tint: Theme.Status.good, status: FactoryWords.sent) {
          if let url = URL(string: chat.url) { openButton(url) }
        }
      } else {
        row(icon: "paperplane", tint: Theme.Ink.muted, status: FactoryWords.sending) { EmptyView() }
      }
    }
  }

  private func row(icon: String, tint: Color, status: String, @ViewBuilder actions: () -> some View) -> some View {
    HStack(spacing: Theme.Spacing.sm) {
      Image(systemName: icon)
        .foregroundStyle(tint)
        .accessibilityHidden(true)
      Text(verbatim: status)
        .irisThemeFont(.footnote)
        .foregroundStyle(Theme.Ink.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("factory.status")
      actions()
    }
    .irisDetailCard()
  }

  private func openButton(_ url: URL) -> some View {
    Button {
      openURL(url)
    } label: {
      Text("Open chat", bundle: #bundle, comment: "Opens the factory chat a memo was sent to")
    }
    .accessibilityIdentifier("factory.open")
  }

  private var chooseButton: some View {
    Button {
      isChoosing = true
    } label: {
      Text("Choose chat", bundle: #bundle, comment: "Picks a factory chat after a refusal")
    }
    .accessibilityIdentifier("factory.choose")
  }

  private func isRefused(_ state: FactorySend.State) -> Bool {
    if case .refused = state { true } else { false }
  }

  private func icon(_ state: FactorySend.State) -> String {
    switch state {
    case .sending: "paperplane"
    case .sent: "checkmark.circle.fill"
    case .away, .refused: "exclamationmark.triangle"
    }
  }

  private func tint(_ state: FactorySend.State) -> Color {
    switch state {
    case .sending: Theme.Ink.muted
    case .sent: Theme.Status.good
    case .away, .refused: Theme.Status.bad
    }
  }
}

extension View {
  /// Says that nothing was sent because only a part of a continued transcript could be read.
  public func factoryTranscriptUnread(_ isPresented: Binding<Bool>) -> some View {
    alert(
      String(
        localized: "The whole transcript could not be read. Nothing was sent.", bundle: #bundle,
        comment: "Alert when a continued transcript's other parts cannot be loaded"),
      isPresented: isPresented
    ) {
      Button(role: .cancel) {
      } label: {
        Text("OK", bundle: #bundle, comment: "Closes an alert")
      }
    }
  }

  /// The sheet with the open chats and the products a new one can be for.
  public func factoryChatPicker(
    isPresented: Binding<Bool>, sends: FactorySends?, pick: @escaping (FactoryTarget) -> Void
  ) -> some View {
    sheet(isPresented: isPresented) {
      if let sends { FactoryChatPicker(sends: sends, pick: pick) }
    }
  }
}

private struct FactoryChatPicker: View {
  let sends: FactorySends
  let pick: (FactoryTarget) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var chats: FactoryChats?
  @State private var isAway = false
  @State private var attempt = 0

  var body: some View {
    NavigationStack {
      content
        .navigationTitle(Text(verbatim: FactoryWords.send))
        // A large title cuts the German words off.
        #if os(iOS)
          .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button {
              dismiss()
            } label: {
              Text("Cancel", bundle: #bundle, comment: "Closes the chat picker")
            }
          }
        }
    }
    #if os(macOS)
      .frame(minWidth: 380, minHeight: 420)
    #endif
    .task(id: attempt) { await load() }
  }

  @ViewBuilder private var content: some View {
    if let chats {
      List {
        if !chats.open.isEmpty {
          Section {
            ForEach(chats.open) { chat in
              row(chat.title, detail: chat.product) { .chat(chat.thread) }
            }
          } header: {
            Text("Open chats", bundle: #bundle, comment: "Section of the factory chat picker")
          }
        }
        Section {
          ForEach(chats.on) { product in
            row(product.name, detail: nil) { .newChat(product: product.product) }
          }
        } header: {
          Text("New chat", bundle: #bundle, comment: "Section of the factory chat picker")
        }
      }
    } else if isAway {
      ContentUnavailableView {
        Label {
          Text("The factory does not answer", bundle: #bundle, comment: "The chat picker could not load")
        } icon: {
          Image(systemName: "wifi.slash")
        }
      } actions: {
        Button {
          attempt += 1
        } label: {
          Text("Try again", bundle: #bundle, comment: "Button of the share sheet after a send failed")
        }
      }
    } else {
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func row(_ title: String, detail: String?, target: @escaping () -> FactoryTarget) -> some View {
    Button {
      pick(target())
      dismiss()
    } label: {
      VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
        Text(verbatim: title)
          .foregroundStyle(Theme.Ink.primary)
          .lineLimit(2)
        if let detail {
          Text(verbatim: detail)
            .irisThemeFont(.footnote)
            .foregroundStyle(Theme.Ink.muted)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
  }

  private func load() async {
    isAway = false
    do {
      chats = try await sends.chats()
    } catch {
      isAway = true
    }
  }
}
