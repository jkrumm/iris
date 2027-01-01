import SwiftUI

/// "To <chat>" or "To Hermes" above a reply field; a tap switches. The caller gives it its font: the iPhone's reply bar and the
/// Mac's composer have their own text sizes.
public struct ReceiverLine: View {
  private let receiver: ThreadReplyBar.Receiver
  /// A take records: it has its receiver already.
  private let isFixed: Bool

  public init(receiver: ThreadReplyBar.Receiver, isFixed: Bool = false) {
    self.receiver = receiver
    self.isFixed = isFixed
  }

  public var body: some View {
    Button {
      receiver.onSwitch?()
    } label: {
      HStack(spacing: Theme.Spacing.xs) {
        Group {
          if let chat = receiver.chat {
            Text("To \(chat)", bundle: #bundle, comment: "Who gets a reply; the argument is a chat's title")
          } else {
            Text("To Hermes", bundle: #bundle, comment: "Who gets a reply")
          }
        }
        .lineLimit(1)
        if receiver.onSwitch != nil {
          Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
        }
      }
      .foregroundStyle(Theme.Ink.secondary)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(receiver.onSwitch == nil || isFixed)
  }
}
