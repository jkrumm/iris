import IrisCore
import IrisUI
import SwiftUI

/// The main window's sidebar: the library (everything, favorites, the archive) and the conversations (threads). A selection narrows
/// the list column through the root's scope.
struct MacSidebar: View {
  @Bindable var root: MacCompositionRoot

  var body: some View {
    List(selection: $root.scope) {
      Section {
        row(
          .agents, String(localized: "Agents", comment: "Sidebar item: questions and pinned cards from agents"),
          "questionmark.bubble",
          help: agentsHelp,
          badge: root.agents.openCount > 0 ? root.agents.openCount.formatted() : nil)
      }
      Section(String(localized: "Library", comment: "Sidebar section")) {
        row(
          .chats, String(localized: "Chats", comment: "History switch: the conversations"), "bubble.left",
          help: String(
            localized: "Show only the conversations with Hermes and what they answered",
            comment: "Tooltip of the sidebar's Chats"))
        row(
          .transcripts, String(localized: "Transcripts", comment: "History switch: the transcript-only memos"),
          "text.alignleft",
          help: String(
            localized: "Show only the transcripts: recordings turned into text",
            comment: "Tooltip of the sidebar's Transcripts"))
        row(
          .all, String(localized: "All memos", comment: "Sidebar item"), "tray.full",
          help: String(localized: "Show every memo", comment: "Tooltip of the sidebar's All memos"))
        row(
          .favorites, String(localized: "Favorites", comment: "Sidebar item"), "star",
          help: String(
            localized: "Show only the memos you marked as favorites", comment: "Tooltip of the sidebar's Favorites"),
          badge: MacFavoritesCount.text(memos: root.history.memos, hasMore: root.history.hasMorePages))
        row(
          .archive, String(localized: "Archive", comment: "Sidebar item"), "archivebox",
          help: String(localized: "Show the memos you archived", comment: "Tooltip of the sidebar's Archive"))
      }
      Section(String(localized: "Conversations", comment: "Sidebar section")) {
        row(
          .threads, String(localized: "Threads", comment: "Sidebar item"), "bubble.left.and.bubble.right",
          help: String(
            localized: "Show only the conversations with Hermes", comment: "Tooltip of the sidebar's Threads"))
      }
    }
    .listStyle(.sidebar)
    .macShellList(Theme.Surface.panel)
    .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    .accessibilityIdentifier("mac.sidebar")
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

  private func row(
    _ scope: MacLibraryScope, _ title: String, _ systemImage: String, help: String, badge: String? = nil
  ) -> some View {
    Label {
      HStack {
        Text(verbatim: title).macFont(.body).macRowInk(Theme.Ink.primary)
        if let badge {
          Spacer(minLength: 0)
          Text(verbatim: badge)
            .macFont(.caption)
            .macRowInk(Theme.Ink.muted)
            .monospacedDigit()
            .accessibilityIdentifier("mac.sidebar.\(String(describing: scope)).count")
        }
      }
    } icon: {
      Image(systemName: systemImage).macRowInk(Theme.Ink.secondary)
    }
    .tag(scope)
    .macTip(MacTip(title, help))
    .accessibilityIdentifier("mac.sidebar.\(String(describing: scope))")
  }

  /// The kind and state filter, and under it the link to the server, as in the popover's foot (absent while the link is fine).
  @ViewBuilder private var footer: some View {
    let status = MacConnectionStatus(isConfigured: root.isConfigured, link: root.history.link)
    VStack(alignment: .leading, spacing: 0) {
      if root.isConfigured {
        MacShellDivider()
        MacSidebarFilter(root: root)
      }
      if status.isShown { statusLine(status) }
    }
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
