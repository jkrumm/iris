import SwiftUI

/// The one quiet line under a conversation's first answer when the server suggests a topic for it: "Add to ✈️ Japan?" with Yes and a
/// cross. Yes files the conversation, the cross turns the suggestion down for good. Nothing is filed by itself.
public struct TopicSuggestionLine: View {
  private let emoji: String
  private let name: String
  private let onAccept: () -> Void
  private let onDismiss: () -> Void

  public init(emoji: String, name: String, onAccept: @escaping () -> Void, onDismiss: @escaping () -> Void) {
    self.emoji = emoji
    self.name = name
    self.onAccept = onAccept
    self.onDismiss = onDismiss
  }

  public var body: some View {
    let topic = "\(emoji) \(name)"
    HStack(spacing: Theme.Spacing.sm) {
      Text("Add to \(topic)?", bundle: #bundle, comment: "Under the first answer: suggests filing the chat in a topic")
        .themeFont(.footnote)
        .foregroundStyle(Theme.Ink.muted)
        .lineLimit(1)
      Button(action: onAccept) {
        Text("Yes", bundle: #bundle, comment: "Accepts the suggested topic")
          .themeFont(.footnote, weight: .semibold)
          .foregroundStyle(Theme.Accent.tint)
          .frame(minHeight: Theme.Spacing.tapTarget)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("thread.topic.accept")
      Button(action: onDismiss) {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(Theme.Ink.faint)
          .frame(width: Theme.Spacing.tapTarget, height: Theme.Spacing.tapTarget)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        String(
          localized: "No topic", bundle: #bundle,
          comment: "VoiceOver label of the cross that turns a suggested topic down")
      )
      .accessibilityIdentifier("thread.topic.dismiss")
      Spacer(minLength: 0)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("thread.topic.suggestion")
  }
}
