import SwiftUI

/// What a topic chip shows: the emoji and the name.
public struct TopicChipItem: Identifiable, Hashable, Sendable {
  public var id: String
  public var emoji: String
  public var name: String

  public init(id: String, emoji: String, name: String) {
    self.id = id
    self.emoji = emoji
    self.name = name
  }
}

/// History's row of topics under the Chats, Transcripts, All switch: a chip per topic (emoji and name) that scrolls sideways, with a
/// plus at its end. The caller orders the items (by last activity) and leaves the row out until the first topic exists.
public struct TopicChipRow: View {
  private let items: [TopicChipItem]
  private let onSelect: (String) -> Void
  private let onAdd: () -> Void

  public init(items: [TopicChipItem], onSelect: @escaping (String) -> Void, onAdd: @escaping () -> Void) {
    self.items = items
    self.onSelect = onSelect
    self.onAdd = onAdd
  }

  public var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Theme.Spacing.chipGap) {
        ForEach(items) { item in
          FilterChip(title: "\(item.emoji) \(item.name)", isOn: false, size: .compact) { onSelect(item.id) }
            .accessibilityIdentifier("history.topic.\(item.id)")
        }
        addButton
      }
      .padding(.horizontal, Theme.Spacing.screenMargin)
    }
    .scrollClipDisabled()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("history.topics")
  }

  private var addButton: some View {
    Button(action: onAdd) {
      Image(systemName: "plus")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Theme.Accent.tint)
        .frame(width: Theme.Spacing.chipHeight, height: Theme.Spacing.chipHeight)
        .background(Theme.Surface.subtle, in: .circle)
        .overlay { Circle().strokeBorder(Theme.Surface.border, lineWidth: 0.5) }
        .frame(width: Theme.Spacing.tapTarget, height: Theme.Spacing.tapTarget)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      String(localized: "New topic", bundle: #bundle, comment: "Starts a new topic from the topic chips")
    )
    .accessibilityIdentifier("history.topic.add")
  }
}
