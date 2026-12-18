import IrisCore
import IrisUI
import SwiftUI

/// The head of an opened topic: back to the list, the emoji and name, and a menu to rename it, change its emoji or delete it. The list
/// under it is History's own, narrowed to the topic (`HistoryFilters.topic`), so its rows, swipes and the record buttons work as they do
/// there; the record buttons file what is started here.
struct TopicView: View {
  let model: HistoryModel
  let topic: Topic
  @State private var renaming = false
  @State private var changingEmoji = false
  @State private var confirmingDelete = false
  @State private var draftName = ""
  @State private var draftEmoji = ""

  var body: some View {
    HStack(spacing: Theme.Spacing.sm) {
      Button {
        model.open(topic: nil)
      } label: {
        Image(systemName: "chevron.left")
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(Theme.Accent.tint)
          .frame(width: Theme.Spacing.barControlSize, height: Theme.Spacing.barControlSize)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(String(localized: "History", comment: "Navigation title of the memo list"))
      .accessibilityIdentifier("topic.back")
      Text(verbatim: "\(topic.emoji) \(topic.name)")
        .themeFont(.title3, weight: .semibold)
        .foregroundStyle(Theme.Ink.primary)
        .lineLimit(1)
        .truncationMode(.tail)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("topic.title")
      Spacer(minLength: 0)
      menu
    }
    .padding(.horizontal, Theme.Spacing.screenMargin)
    .padding(.vertical, Theme.Spacing.sm)
    .alert(String(localized: "Rename topic", comment: "Alert title"), isPresented: $renaming) {
      TextField(String(localized: "Name", comment: "Name field of a new topic"), text: $draftName)
      Button(String(localized: "Rename", comment: "Confirms the new topic name")) {
        Task { await model.rename(topic, to: draftName) }
      }
      Button(String(localized: "Cancel", comment: "Closes the topic picker"), role: .cancel) {}
    }
    .alert(String(localized: "Change emoji", comment: "Alert title"), isPresented: $changingEmoji) {
      TextField(String(localized: "Emoji", comment: "Emoji field of a new topic"), text: $draftEmoji)
      Button(String(localized: "Change", comment: "Confirms the new topic emoji")) {
        Task { await model.setEmoji(String(draftEmoji.suffix(1)), of: topic) }
      }
      Button(String(localized: "Cancel", comment: "Closes the topic picker"), role: .cancel) {}
    }
    .confirmationDialog(
      String(localized: "Delete \(topic.name)?", comment: "Confirmation title for deleting a topic"),
      isPresented: $confirmingDelete, titleVisibility: .visible
    ) {
      Button(String(localized: "Delete topic", comment: "Deletes the topic, not its chats"), role: .destructive) {
        Task { await model.delete(topic) }
      }
    } message: {
      Text("The chats stay; they are just no longer in a topic.", comment: "Message of the delete topic confirmation")
    }
  }

  private var menu: some View {
    Menu {
      Button(String(localized: "Rename", comment: "Topic menu"), systemImage: "pencil") {
        draftName = topic.name
        renaming = true
      }
      Button(String(localized: "Change emoji", comment: "Topic menu"), systemImage: "face.smiling") {
        draftEmoji = topic.emoji
        changingEmoji = true
      }
      Button(String(localized: "Delete topic", comment: "Topic menu"), systemImage: "trash", role: .destructive) {
        confirmingDelete = true
      }
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 18))
        .foregroundStyle(Theme.Accent.tint)
        .frame(width: Theme.Spacing.barControlSize, height: Theme.Spacing.barControlSize)
        .contentShape(.rect)
    }
    .accessibilityLabel(String(localized: "Topic options", comment: "VoiceOver label of the topic menu"))
    .accessibilityIdentifier("topic.menu")
  }
}
