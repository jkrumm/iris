import IrisCore
import IrisUI
import SwiftUI

/// The sheet that files a chat: the topics with a search field, the one the chat is in checked, and "New topic". A new topic gets an
/// emoji from its name, which the field next to it changes. Without a chat (`memo` is `nil`: the chips' plus) it only creates a topic
/// and opens it.
struct TopicPicker: View {
  let model: HistoryModel
  /// The chat to file; `nil` creates a topic and opens it.
  let memo: Memo?
  @Environment(\.dismiss) private var dismiss
  @State private var search = ""
  @State private var isCreating = false
  @State private var name = ""
  @State private var emoji = Topic.defaultEmoji
  /// The owner typed an emoji: the name no longer chooses it.
  @State private var emojiChosen = false
  @State private var isWorking = false
  @FocusState private var nameFocused: Bool

  /// The chat as the list holds it now (filing moves its topic).
  private var current: Memo? { memo.map { model.row(for: $0) ?? $0 } }
  private var creates: Bool { isCreating || memo == nil }

  var body: some View {
    NavigationStack {
      List {
        if memo != nil, !isCreating {
          Section {
            TextField(
              String(localized: "Search topics", comment: "Search field of the topic picker"), text: $search
            )
            .autocorrectionDisabled()
            .accessibilityIdentifier("topic.search")
          }
          if let current, let filed = model.topic(of: current) {
            Section {
              Button(role: .destructive) {
                Task {
                  await model.unfile(current)
                  dismiss()
                }
              } label: {
                Label(
                  String(
                    localized: "Take out of \(filed.name)", comment: "Topic picker: takes the chat out of its topic"),
                  systemImage: "folder.badge.minus")
              }
              .accessibilityIdentifier("topic.unfile")
            }
          }
          Section {
            ForEach(model.topics.matching(search)) { topic in
              topicRow(topic)
            }
          }
        }
        Section {
          if creates { createForm } else { newButton }
        } footer: {
          if creates, let message = problemMessage {
            Text(verbatim: message).foregroundStyle(Theme.Status.bad)
          }
        }
      }
      .navigationTitle(
        creates
          ? String(localized: "New topic", comment: "Title of the new topic form")
          : String(localized: "Topic", comment: "Title of the topic picker")
      )
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(String(localized: "Cancel", comment: "Closes the topic picker")) { dismiss() }
        }
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
    .accessibilityIdentifier("topic.picker")
    .onAppear {
      if memo == nil { startCreating() }
    }
  }

  private func topicRow(_ topic: Topic) -> some View {
    Button {
      guard let current else { return }
      Task {
        await model.file(current, in: topic)
        dismiss()
      }
    } label: {
      HStack(spacing: Theme.Spacing.rowColumnGap) {
        Text(verbatim: topic.emoji)
        Text(verbatim: topic.name).foregroundStyle(Theme.Ink.primary)
        Spacer(minLength: 0)
        if current?.topicId == topic.id {
          Image(systemName: "checkmark").foregroundStyle(Theme.Accent.tint).accessibilityHidden(true)
        }
      }
      .contentShape(.rect)
    }
    .accessibilityIdentifier("topic.pick.\(topic.id)")
    .accessibilityAddTraits(current?.topicId == topic.id ? .isSelected : [])
  }

  private var newButton: some View {
    Button {
      name = search.trimmingCharacters(in: .whitespacesAndNewlines)
      startCreating()
    } label: {
      Label(String(localized: "New topic", comment: "Starts a new topic from the topic picker"), systemImage: "plus")
    }
    .accessibilityIdentifier("topic.new")
  }

  private func startCreating() {
    isCreating = true
    emoji = TopicEmoji.suggest(for: name)
    nameFocused = true
  }

  private var createForm: some View {
    Group {
      HStack(spacing: Theme.Spacing.rowColumnGap) {
        TextField(
          String(localized: "Emoji", comment: "Emoji field of a new topic"),
          text: Binding(
            get: { emoji },
            set: { value in
              emoji = String(value.suffix(1))
              emojiChosen = true
            })
        )
        .multilineTextAlignment(.center)
        .frame(width: Theme.Spacing.tapTarget)
        .accessibilityIdentifier("topic.emoji")
        TextField(String(localized: "Name", comment: "Name field of a new topic"), text: $name)
          .focused($nameFocused)
          .submitLabel(.done)
          .onSubmit { create() }
          .accessibilityIdentifier("topic.name")
      }
      .onChange(of: name) {
        if !emojiChosen { emoji = TopicEmoji.suggest(for: name) }
      }
      Button(action: create) {
        Text(
          memo == nil
            ? String(localized: "Create", comment: "Creates the new topic")
            : String(localized: "Create and file", comment: "Creates the new topic and files the chat in it")
        )
      }
      .disabled(isWorking || model.problem(creating: name) != nil)
      .accessibilityIdentifier("topic.create")
    }
  }

  /// Why the name cannot be used yet; nothing for an empty field, which only waits.
  private var problemMessage: String? {
    guard let problem = model.problem(creating: name), problem != .empty else { return nil }
    return problem.message
  }

  private func create() {
    guard !isWorking, model.problem(creating: name) == nil else { return }
    isWorking = true
    Task {
      defer { isWorking = false }
      if let current {
        guard await model.createTopic(name: name, emoji: emoji, filing: current) else { return }
      } else {
        guard let created = await model.createTopic(name: name, emoji: emoji) else { return }
        model.open(topic: created.id)
      }
      dismiss()
    }
  }
}
