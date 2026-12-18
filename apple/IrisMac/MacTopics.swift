import IrisCore
import IrisUI
import SwiftUI

// MARK: Dropping a chat on a topic

/// A chat dragged from the window's list onto a sidebar topic: the payload is the row's id (`Memo.rowID`), the drop files the row's
/// whole conversation. A row already in the topic, and a payload that names no row of the list, do nothing.
enum MacTopicDrop {
  /// The list's row a payload names, when it is not filed in `topic` yet.
  static func row(of payloads: [String], in model: HistoryModel, for topic: Topic) -> Memo? {
    for payload in payloads {
      guard let row = model.memos.first(where: { $0.rowID == payload || $0.id == payload }) else { continue }
      if row.topicId != topic.id { return row }
    }
    return nil
  }

  /// Files the dropped chat in `topic`; false when there was nothing to file.
  @discardableResult
  static func file(_ payloads: [String], in topic: Topic, model: HistoryModel) async -> Bool {
    guard let row = row(of: payloads, in: model, for: topic) else { return false }
    await model.file(row, in: topic)
    return true
  }
}

// MARK: Filing from a chat

/// The entries of a chat's Topic menu (context menu and detail toolbar): the topics with a checkmark on the current one, Take out of
/// topic while it is filed, and New topic… which asks for a name and files the chat there.
struct MacTopicMenuItems: View {
  let actions: MacMemoActions
  let memo: Memo

  var body: some View {
    ForEach(actions.model.topics.topics) { topic in
      let filed = memo.topicId == topic.id
      Toggle(
        isOn: Binding(
          get: { filed },
          set: { _ in
            if !filed { actions.file(memo, in: topic) }
          })
      ) {
        Text(verbatim: "\(topic.emoji) \(topic.name)")
      }
    }
    if memo.topicId != nil {
      Divider()
      Button(String(localized: "Take out of topic", comment: "Topic menu: the chat leaves its topic")) {
        actions.unfile(memo)
      }
      .help(MacMemoControl.takeOutOfTopic.help)
    }
    Divider()
    Button(String(localized: "New topic…", comment: "Topic menu: asks for a name and files the chat in a new topic")) {
      actions.requestNewTopic(for: memo)
    }
    .help(
      String(localized: "Create a topic and file this chat in it", comment: "Tooltip of New topic… in the Topic menu"))
  }
}

/// The alert of "New topic…": a name, then the topic is created and the chat filed in it.
private struct MacNewTopicAlert: ViewModifier {
  let root: MacCompositionRoot
  @State private var name = ""

  func body(content: Content) -> some View {
    content.alert(
      String(localized: "New topic", comment: "Alert title: the name of a topic made from a chat"),
      isPresented: Binding(get: { root.newTopicRequest != nil }, set: { if !$0 { root.newTopicRequest = nil } })
    ) {
      TextField(String(localized: "Name", comment: "Placeholder of a topic's name"), text: $name)
      Button(String(localized: "Create and file", comment: "Alert button: creates the topic and files the chat in it"))
      {
        if let memo = root.newTopicRequest {
          MacMemoActions(root: root, model: root.windowHistory).createTopic(named: name, filing: memo)
        }
        name = ""
      }
      Button(String(localized: "Cancel", comment: "Delete confirmation: keeps everything as it is"), role: .cancel) {
        name = ""
      }
    } message: {
      Text("The chat is filed in the new topic.", comment: "Message of the new topic alert")
    }
  }
}

extension View {
  /// Asks for the name of a new topic made from a chat's Topic menu (the main window).
  func macNewTopicAlert(root: MacCompositionRoot) -> some View {
    modifier(MacNewTopicAlert(root: root))
  }
}

// MARK: Sidebar rows

/// A one-line name field that commits on Return and on losing focus and cancels on Escape: the rename in place of a topic and the
/// name of a new one.
struct MacInlineNameField: View {
  let placeholder: String
  let onCommit: (String) -> Void
  let onCancel: () -> Void
  @State private var text: String
  @State private var finished = false
  @FocusState private var focused: Bool

  init(text: String = "", placeholder: String, onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
    _text = State(initialValue: text)
    self.placeholder = placeholder
    self.onCommit = onCommit
    self.onCancel = onCancel
  }

  var body: some View {
    TextField(placeholder, text: $text)
      .textFieldStyle(.plain)
      .macFont(.body)
      .focused($focused)
      .onSubmit { finish(commit: true) }
      .onExitCommand { finish(commit: false) }
      .onChange(of: focused) { _, isFocused in
        if !isFocused { finish(commit: true) }
      }
      .onAppear { focused = true }
  }

  private func finish(commit: Bool) {
    guard !finished else { return }
    finished = true
    if commit { onCommit(text) } else { onCancel() }
  }
}

/// A topic in the sidebar: emoji, name and count, selectable as `MacLibraryScope.topic`, a drop target for chats, renamed in place
/// (double-click or the context menu), its emoji changed from a small popover, deleted after a confirmation.
struct MacTopicRow: View {
  let root: MacCompositionRoot
  let topic: Topic
  @State private var isRenaming = false
  @State private var isChangingEmoji = false
  @State private var isConfirmingDelete = false
  @State private var isDropTarget = false

  private var model: HistoryModel { root.windowHistory }

  var body: some View {
    Label {
      HStack {
        if isRenaming {
          MacInlineNameField(
            text: topic.name, placeholder: String(localized: "Name", comment: "Placeholder of a topic's name"),
            onCommit: { name in
              isRenaming = false
              Task { await model.rename(topic, to: name) }
            },
            onCancel: { isRenaming = false })
        } else {
          Text(verbatim: topic.name).macFont(.body).macRowInk(Theme.Ink.primary).lineLimit(1)
        }
        Spacer(minLength: 0)
        Text(verbatim: topic.count.formatted())
          .macFont(.caption)
          .macRowInk(Theme.Ink.muted)
          .monospacedDigit()
          .accessibilityIdentifier("mac.sidebar.topic.\(topic.id).count")
      }
    } icon: {
      Text(verbatim: topic.emoji)
        .popover(isPresented: $isChangingEmoji, arrowEdge: .trailing) {
          MacTopicEmojiPopover(current: topic.emoji) { emoji in
            isChangingEmoji = false
            Task { await model.setEmoji(emoji, of: topic) }
          }
        }
    }
    .padding(.vertical, Theme.Spacing.hair)
    .background(
      isDropTarget ? Theme.Accent.fill.opacity(0.25) : Color.clear, in: .rect(cornerRadius: Theme.Radius.fine)
    )
    .tag(MacLibraryScope.topic(topic.id))
    .macTip(
      MacTip(
        topic.name,
        String(
          localized: "Show the chats and transcripts in this topic; drop a chat here to file it",
          comment: "Tooltip of a topic in the sidebar"))
    )
    .simultaneousGesture(TapGesture(count: 2).onEnded { isRenaming = true })
    .dropDestination(for: String.self) { payloads, _ in
      guard MacTopicDrop.row(of: payloads, in: model, for: topic) != nil else { return false }
      Task { await MacTopicDrop.file(payloads, in: topic, model: model) }
      return true
    } isTargeted: {
      isDropTarget = $0
    }
    .contextMenu {
      Button(String(localized: "Rename", comment: "Topic context menu"), systemImage: "pencil") { isRenaming = true }
      Button(String(localized: "Change emoji", comment: "Topic context menu"), systemImage: "face.smiling") {
        isChangingEmoji = true
      }
      Divider()
      Button(String(localized: "Delete", comment: "Context menu"), systemImage: "trash", role: .destructive) {
        isConfirmingDelete = true
      }
    }
    .confirmationDialog(
      String(localized: "Delete this topic?", comment: "Delete topic confirmation title"),
      isPresented: $isConfirmingDelete, titleVisibility: .visible
    ) {
      Button(String(localized: "Delete", comment: "Delete confirmation: deletes the memo"), role: .destructive) {
        if root.scope == .topic(topic.id) { root.scope = .all }
        Task { await model.delete(topic) }
      }
      Button(String(localized: "Cancel", comment: "Delete confirmation: keeps everything as it is"), role: .cancel) {}
    } message: {
      Text(
        "The chats in it stay; they are only taken out of the topic.", comment: "Delete topic confirmation message")
    }
    .accessibilityIdentifier("mac.sidebar.topic.\(topic.id)")
  }
}

/// The popover of Change emoji: one field that takes one emoji, applied on Return.
private struct MacTopicEmojiPopover: View {
  let onCommit: (String) -> Void
  @State private var text: String
  @FocusState private var focused: Bool

  init(current: String, onCommit: @escaping (String) -> Void) {
    _text = State(initialValue: current)
    self.onCommit = onCommit
  }

  var body: some View {
    TextField(String(localized: "Emoji", comment: "Placeholder of a topic's emoji"), text: $text)
      .multilineTextAlignment(.center)
      .macFont(.title)
      .focused($focused)
      .onSubmit { onCommit(text) }
      .onAppear { focused = true }
      .frame(width: 72)
      .padding(Theme.Spacing.sm)
      .help(String(localized: "Type one emoji and press Return", comment: "Tooltip of the topic emoji field"))
      .accessibilityIdentifier("mac.sidebar.topic.emoji")
  }
}
