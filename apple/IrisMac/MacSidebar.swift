import IrisCore
import IrisUI
import SwiftUI

/// The main window's sidebar: Agents, Chats, Favorites and Archive. A selection narrows the list column through the
/// root's scope; which kind of memo the list shows is the switch above the list (``MacListHeader``).
struct MacSidebar: View {
  let root: MacCompositionRoot
  /// It lies over a narrow window: it has the keyboard, and a choice closes it.
  var isOver = false
  @FocusState private var focused: Bool

  var body: some View {
    List(selection: Binding(get: { root.scope }, set: { if let scope = $0 { root.choose(scope) } })) {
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
    }
    .listStyle(.sidebar)
    .focused($focused)
    .onAppear { if isOver { focused = true } }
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

  /// The system's sidebar row: the one highlight is the List's own selection, so the row draws no background of its own. It keeps
  /// the Theme ink (``macRowInk``): the system's vibrant label washes out on the opaque panel colour.
  private func row(
    _ scope: MacLibraryScope, _ title: String, _ systemImage: String, help: String, badge: String? = nil
  ) -> some View {
    // swiftlint:disable:next accessibility_trait_for_button - the row is no button: the list selects it, the tap only repeats a choice
    Label {
      Text(verbatim: title).macFont(.body).macRowInk(Theme.Ink.primary)
    } icon: {
      Image(systemName: systemImage).macRowInk(Theme.Ink.secondary)
    }
    .badge(badge.map { Text(verbatim: $0) })
    .tag(scope)
    // The list reports no choice for the entry that is already selected.
    .simultaneousGesture(TapGesture().onEnded { root.choose(scope) }, isEnabled: isOver)
    .macTooltip(MacTooltip(title, help))
    .accessibilityIdentifier("mac.sidebar.\(String(describing: scope))")
  }

  /// The link to the server, as in the popover's foot (absent while the link is fine).
  @ViewBuilder private var footer: some View {
    if root.isKeychainUnreadable {
      MacKeychainNotice(root: root)
        .padding(.horizontal, Theme.Spacing.cozy)
        .padding(.vertical, Theme.Spacing.sm)
        .accessibilityIdentifier("mac.sidebar.status")
    } else {
      let status = MacConnectionStatus(isConfigured: root.isConfigured, link: root.history.link)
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
        .macTooltip(status.hint.map { MacTooltip(status.title, $0) })
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Spacing.cozy)
    .padding(.vertical, Theme.Spacing.sm)
    .accessibilityIdentifier("mac.sidebar.status")
  }
}

/// An unreadable Keychain in one place: the red line and Try Again.
struct MacKeychainNotice: View {
  let root: MacCompositionRoot

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.snug) {
        Circle()
          .fill(Theme.Status.bad)
          .frame(width: Theme.Spacing.macDot, height: Theme.Spacing.macDot)
          .accessibilityHidden(true)
        Text(verbatim: MacConnectionStatus.unreadableTitle)
          .macFont(.caption)
          .foregroundStyle(Theme.Status.bad)
          .fixedSize(horizontal: false, vertical: true)
      }
      MacKeychainRetryButton(root: root)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct MacKeychainRetryButton: View {
  let root: MacCompositionRoot

  var body: some View {
    Button(String(localized: "Try Again", comment: "Reads the saved connection from the Keychain again")) {
      root.retryConnection()
    }.accessibilityIdentifier("mac.keychain.retry")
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
