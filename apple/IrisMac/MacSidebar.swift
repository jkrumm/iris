import IrisCore
import IrisUI
import SwiftUI

/// The main window's sidebar: Agents, Chats, Favorites, Archive and the topics. A selection narrows the list column through the
/// root's scope; which kind of memo the list shows is the switch above the list (``MacListHeader``).
struct MacSidebar: View {
  @Bindable var root: MacCompositionRoot
  @State private var isAddingTopic = false

  var body: some View {
    List(selection: $root.scope) {
      row(
        .agents, String(localized: "Agents", comment: "Sidebar item: questions and pinned cards from agents"),
        "questionmark.bubble",
        help: agentsHelp,
        badge: root.agents.openCount > 0 ? root.agents.openCount.formatted() : nil)
      row(
        .chats, String(localized: "Chats", comment: "History switch: the conversations"), "bubble.left",
        help: String(
          localized: "Show only the conversations with Hermes and what they answered",
          comment: "Tooltip of the sidebar's Chats"),
        badge: root.history.unreadChats > 0 ? root.history.unreadChats.formatted() : nil)
      row(
        .favorites, String(localized: "Favorites", comment: "Sidebar item"), "star",
        help: String(
          localized: "Show only the memos you marked as favorites", comment: "Tooltip of the sidebar's Favorites"),
        badge: MacFavoritesCount.text(
          memos: root.history.memos.filter(root.windowHistory.filters.scope.includes),
          hasMore: root.history.hasMorePages))
      row(
        .archive,
        String(localized: "sidebar.archive", defaultValue: "Archive", comment: "Sidebar item: the archived memos"),
        "archivebox",
        help: String(localized: "Show the memos you archived", comment: "Tooltip of the sidebar's Archive"))
      if !topics.isEmpty { topicsSection }
    }
    .listStyle(.sidebar)
    .macShellList(Theme.Surface.panel)
    .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    .accessibilityIdentifier("mac.sidebar")
  }

  /// The window list's topics, in the server's order (the sidebar selection drives that list).
  private var topics: [Topic] { root.windowHistory.topics.topics }

  /// The topics of the window's list: shown once one exists. A row is selectable, takes a dropped chat, renames in place and moves
  /// by dragging; the header's plus adds one through an inline name field.
  private var topicsSection: some View {
    Section {
      ForEach(topics) { topic in
        MacTopicRow(root: root, topic: topic)
      }
      .onMove(perform: moveTopics)
      if isAddingTopic {
        Label {
          MacInlineNameField(
            placeholder: String(localized: "Name", comment: "Placeholder of a topic's name"),
            onCommit: { name in
              isAddingTopic = false
              guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
              Task { await root.windowHistory.createTopic(name: name) }
            },
            onCancel: { isAddingTopic = false })
        } icon: {
          Image(systemName: "folder").macRowInk(Theme.Ink.secondary)
        }
        .accessibilityIdentifier("mac.sidebar.topic.new")
      }
    } header: {
      HStack {
        Text("Topics", comment: "Sidebar section")
        Spacer(minLength: 0)
        Button {
          isAddingTopic = true
        } label: {
          Label(String(localized: "New topic", comment: "Sidebar: adds a topic"), systemImage: "plus")
            .labelStyle(.iconOnly)
        }
        .buttonStyle(.plain)
        .macTip(
          MacTip(
            String(localized: "New topic", comment: "Sidebar: adds a topic"),
            String(localized: "Add a topic to file chats in", comment: "Tooltip of the sidebar's New topic button"))
        )
        .accessibilityIdentifier("mac.sidebar.topic.add")
      }
    }
  }

  /// A drag of a topic row: the server gets the new order.
  private func moveTopics(from source: IndexSet, to destination: Int) {
    var ids = topics.map(\.id)
    ids.move(fromOffsets: source, toOffset: destination)
    Task { await root.windowHistory.reorderTopics(ids) }
  }

  /// What Agents holds, and how many questions wait for an answer.
  private var agentsHelp: String {
    let open = root.agents.openCount
    guard open > 0 else {
      return String(
        localized: "Show the questions agents ask you and their pinned cards",
        comment: "Tooltip of the sidebar's Agents")
    }
    return String(
      localized: "Show the questions agents ask you and their pinned cards (\(open) open)",
      comment: "Tooltip of the sidebar's Agents; the argument is the number of open questions")
  }

  /// The system's sidebar row: the one highlight is the List's own selection, so the row draws no background of its own. It keeps
  /// the Theme ink (``macRowInk``): the system's vibrant label washes out on the opaque panel colour.
  private func row(
    _ scope: MacLibraryScope, _ title: String, _ systemImage: String, help: String, badge: String? = nil
  ) -> some View {
    Label {
      Text(verbatim: title).macFont(.body).macRowInk(Theme.Ink.primary)
    } icon: {
      Image(systemName: systemImage).macRowInk(Theme.Ink.secondary)
    }
    .badge(badge.map { Text(verbatim: $0) })
    .tag(scope)
    .macTip(MacTip(title, help))
    .accessibilityIdentifier("mac.sidebar.\(String(describing: scope))")
  }

  /// The link to the server, as in the popover's foot (absent while the link is fine).
  @ViewBuilder private var footer: some View {
    let status = MacConnectionStatus(isConfigured: root.isConfigured, link: root.history.link)
    if status.isShown { statusLine(status) }
  }

  private func statusLine(_ status: MacConnectionStatus) -> some View {
    HStack(spacing: Theme.Spacing.snug) {
      Circle()
        .fill(status.tone.color)
        .frame(width: Theme.Spacing.macDot, height: Theme.Spacing.macDot)
        .accessibilityHidden(true)
      Text(verbatim: status.title)
        .macFont(.caption)
        .foregroundStyle(Theme.Ink.muted)
        .macTip(status.hint.map { MacTip(status.title, $0) })
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Spacing.cozy)
    .padding(.vertical, Theme.Spacing.sm)
    .accessibilityIdentifier("mac.sidebar.status")
  }
}

extension MacConnectionStatus.Tone {
  var color: Color {
    switch self {
    case .good: Theme.Status.good
    case .warn: Theme.Status.warn
    case .bad: Theme.Status.bad
    case .muted: Theme.Ink.faint
    }
  }
}

/// The number beside Favorites: the favorites among the popover's unfiltered list (the newest 50 memos the app always holds, kept
/// current by the event stream), so no route is added. A longer list than was loaded shows "n+".
enum MacFavoritesCount {
  static func text(memos: [Memo], hasMore: Bool) -> String? {
    let count = memos.count { $0.favorite }
    guard count > 0 else { return nil }
    return hasMore ? "\(count)+" : "\(count)"
  }
}
