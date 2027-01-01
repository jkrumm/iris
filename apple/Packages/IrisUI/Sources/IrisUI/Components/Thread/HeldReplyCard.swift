import IrisCore
import SwiftUI

/// A spoken reply to a chat before it goes: "To <chat> · sends in 3 s" with the words the device heard, and the three things
/// that can be done about it. The app owns the clock; the card only counts down to it.
public struct HeldReplyCard: View {
  private let reply: ReplyBarModel.HeldReply
  private let onDrop: () -> Void
  private let onEdit: () -> Void
  private let onSend: () -> Void

  public init(
    reply: ReplyBarModel.HeldReply, onDrop: @escaping () -> Void, onEdit: @escaping () -> Void,
    onSend: @escaping () -> Void
  ) {
    self.reply = reply
    self.onDrop = onDrop
    self.onEdit = onEdit
    self.onSend = onSend
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      TimelineView(.periodic(from: reply.sendsAt - ReplyBarModel.cardSeconds, by: 1)) { context in
        let left = max(Int(reply.sendsAt.timeIntervalSince(context.date).rounded(.up)), 1)
        Text(
          "To \(reply.receiver) · sends in \(left) s", bundle: #bundle,
          comment: "Card of a spoken reply; the chat's title and the seconds left"
        )
        .irisThemeFont(.footnote, weight: .semibold)
        .foregroundStyle(Theme.Ink.primary)
        .lineLimit(1)
      }
      if let words = reply.words {
        Text(verbatim: words)
          .irisThemeFont(.callout)
          .foregroundStyle(Theme.Ink.secondary)
          .lineLimit(3)
          .truncationMode(.head)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack(spacing: Theme.Spacing.barGap) {
        Button(action: onDrop) {
          Image(systemName: "xmark")
        }
        .accessibilityLabel(
          Text("Discard recording", bundle: #bundle, comment: "VoiceOver label of the cross of a locked recording")
        )
        .accessibilityIdentifier("thread.reply.card.drop")
        Spacer()
        if reply.words != nil {
          Button(action: onEdit) {
            Text("Edit", bundle: #bundle, comment: "Puts a spoken reply's words into the reply field")
          }
          .accessibilityIdentifier("thread.reply.card.edit")
        }
        Button(action: onSend) {
          Text("Send", bundle: #bundle, comment: "VoiceOver label of the button that sends a typed reply")
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("thread.reply.card.send")
      }
      .buttonStyle(.bordered)
    }
    .irisDetailCard()
    .padding(.horizontal, Theme.Spacing.barInset)
    .accessibilityIdentifier("thread.reply.card")
  }
}
