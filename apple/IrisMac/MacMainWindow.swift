import IrisCore
import IrisUI
import SwiftUI

/// The main window "Iris": sidebar (``MacSidebar``), the memo list and the selected memo, in a native three-column
/// `NavigationSplitView`. The window has a list model of its own (``MacCompositionRoot/windowHistory``), so its filters and search
/// never change the popover's home list.
struct MacMainWindow: View {
  @Bindable var root: MacCompositionRoot
  @State private var player = MacAudioPlayer()
  @Environment(\.controlActiveState) private var activeState

  var body: some View {
    split
      .navigationTitle(String(localized: "Iris", comment: "Main window title"))
      .navigationSubtitle(subtitle)
      .frame(
        minWidth: Theme.Spacing.windowSidebarMin + Theme.Spacing.windowListMin + Theme.Spacing.windowDetailMin,
        minHeight: 480
      )
      .toolbar {
        ToolbarItem(placement: .navigation) {
          Button(
            String(localized: "New memo", comment: "Main window toolbar: opens the New memo page"),
            systemImage: "square.and.pencil"
          ) {
            root.newMemo()
          }
          .keyboardShortcut("n")
          .macToolbarInk()
          .macTip(
            MacTip(
              String(localized: "New memo", comment: "Main window toolbar: opens the New memo page"),
              String(
                localized: "Open the New memo page in the main window",
                comment: "Tooltip of the popover's New memo line"),
              shortcut: "⌘N")
          )
          .accessibilityIdentifier("mac.toolbar.new-memo")
        }
        ToolbarItem(placement: .navigation) { MacTranscribeButton(root: root).macToolbarInk() }
        ToolbarItem(placement: .primaryAction) { MacRefreshControl(root: root).macToolbarInk() }
        if let updater = root.updater {
          ToolbarItem(placement: .primaryAction) { UpdateBadge(updater: updater) }
        }
      }
      // The accent is for selection and focus rings; every toolbar control sets its own neutral ink (`macToolbarInk`).
      .tint(Theme.Accent.fill)
      // The title bar and toolbar strip draw no surface of their own: each column's surface runs up under them, so the sidebar's panel
      // colour reaches the top edge instead of being cut by a strip in another colour.
      .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
      .macDeleteConfirmation(root: root, inWindow: true)
      .macNewTopicAlert(root: root)
      .factoryChatPicker(
        isPresented: Binding(get: { root.factoryRequest != nil }, set: { if !$0 { root.factoryRequest = nil } }),
        sends: root.factory
      ) { target in
        guard let memo = root.factoryRequest else { return }
        Task {
          // Without a text the sender would read this one memo, which of a continued transcript is a part.
          guard let text = await root.wholeTranscript(of: memo) else {
            root.factoryUnread = true
            return
          }
          root.factory.expect(memoID: memo.id, target: target, text: text)
        }
      }
      .factoryTranscriptUnread(Binding(get: { root.factoryUnread }, set: { root.factoryUnread = $0 }))
      .macClearsTextSelection()
      .environment(\.replyImageStore, root.replyImages)
      .environment(\.artifactStore, root.artifacts)
      .macToast(root: root, model: root.windowHistory)
      // The sidebar's topics: read when the window first opens and again for a new connection (the model also reads them on each
      // stream `ready` and `memo.done`).
      .task(id: root.connectionRevision) {
        guard root.isConfigured else { return }
        await root.windowHistory.loadTopics()
      }
      // The global key continues the conversation open here while this is the key window.
      .onChange(of: activeState, initial: true) { root.isMainWindowFront = activeState == .key }
      .onAppear {
        root.windowDidAppear()
        root.noteWindow("main", "open")
      }
      .onDisappear {
        player.stop()
        root.isMainWindowFront = false
        root.windowDidDisappear()
        root.noteWindow("main", "close")
      }
      .accessibilityIdentifier("mac.window")
      .replyLinks()
  }

  /// The Agents view takes the place of the list and the memo: two columns, the sidebar and one wide pane.
  @ViewBuilder private var split: some View {
    if root.scope == .agents {
      NavigationSplitView {
        sidebar
      } detail: {
        MacAgentsView(root: root)
      }
    } else {
      NavigationSplitView {
        sidebar
      } content: {
        MacMemoList(root: root, model: root.windowHistory, player: player)
          .navigationSplitViewColumnWidth(
            min: Theme.Spacing.windowListMin, ideal: Theme.Spacing.windowListIdeal,
            max: Theme.Spacing.windowListIdeal + 120)
      } detail: {
        detail
      }
    }
  }

  private var sidebar: some View {
    MacSidebar(root: root)
      .navigationSplitViewColumnWidth(
        min: Theme.Spacing.windowSidebarMin, ideal: Theme.Spacing.windowSidebarIdeal,
        max: Theme.Spacing.windowSidebarIdeal + 40)
  }

  @ViewBuilder private var detail: some View {
    if let id = root.selectedMemoID {
      // A new id is a new memo: the pane and its model start over.
      MacMemoDetailPane(root: root, model: root.detailModel(for: id), player: player)
        .id(id)
    } else {
      MacNewMemoPage(root: root)
    }
  }

  private var subtitle: String {
    switch root.scope ?? .chats {
    case .agents: String(localized: "Agents", comment: "Sidebar item: questions and pinned cards from agents")
    // Under the main list the switch decides what is listed.
    case .chats: root.windowHistory.filters.scope.title
    case .favorites: String(localized: "Favorites", comment: "Sidebar item")
    case .archive:
      String(localized: "sidebar.archive", defaultValue: "Archive", comment: "Sidebar item: the archived memos")
    case .topic(let id): root.windowHistory.topics.topic(id: id)?.name ?? ""
    }
  }
}
