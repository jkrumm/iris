import IrisCore
import IrisUI
import SwiftUI

/// The main window "Iris": sidebar (``MacSidebar``), the memo list and the selected memo, in one native `NavigationSplitView` whose
/// detail column holds the list and the memo (``MacListAndDetail``); ``MacWindowLayout`` says what shows at which width. The window has a list model of its own (``MacCompositionRoot/windowHistory``), so its filters and search
/// never change the popover's home list.
struct MacMainWindow: View {
  @Bindable var root: MacCompositionRoot
  @Environment(\.controlActiveState) private var activeState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var columns: MacWindowColumns { root.columns }

  var body: some View {
    split
      .navigationTitle(String(localized: "Iris", comment: "Main window title"))
      .navigationSubtitle(subtitle)
      .overlay(alignment: .leading) { sidebarOver }
      .animation(reduceMotion ? nil : .snappy, value: columns.isSidebarOver)
      .frame(minWidth: Theme.Spacing.windowMinWidth, minHeight: 480)
      .onGeometryChange(for: MacWindowLayout.self) {
        MacWindowLayout(width: $0.size.width)
      } action: {
        root.windowResized(to: $0)
      }
      .toolbar {
        ToolbarItem(placement: .navigation) { sidebarButton }
        if root.canGoBackToChats {
          ToolbarItem(placement: .navigation) { backButton }.macStaysInToolbar()
        }
        ToolbarItem(placement: .navigation) {
          Button(
            String(localized: "New memo", comment: "Main window toolbar: opens the New memo page"),
            systemImage: "square.and.pencil"
          ) {
            root.newMemo()
          }
          .macToolbarInk()
          .macTip(
            MacTip(
              String(localized: "New memo", comment: "Main window toolbar: opens the New memo page"),
              String(
                localized: "Open the New memo page in the main window",
                comment: "Tooltip of the popover's New memo line"),
              shortcut: MacCommand.newMemo.key?.symbol)
          )
          .accessibilityIdentifier("mac.toolbar.new-memo")
        }
        .macStaysInToolbar()
        ToolbarItem(placement: .navigation) { MacTranscribeButton(root: root).macToolbarInk() }
        ToolbarItem(placement: .primaryAction) { MacRefreshControl(root: root, bindsKey: false).macToolbarInk() }
          .macLeavesToolbarFirst()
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
          root.factory.send(memoID: memo.id, target: target, text: text)
        }
      }
      .factoryTranscriptUnread(Binding(get: { root.factoryUnread }, set: { root.factoryUnread = $0 }))
      .macClearsTextSelection()
      // Rows the owner has to go back to, from Agents or from one chat in a narrow window, do not time the launch.
      .onChange(of: isListElsewhere, initial: true) { _, elsewhere in
        if elsewhere { LaunchTiming.shared.skipFirstRows() }
      }
      .background(MacWindowReader { root.focus.window = $0 })
      .onChange(of: root.deleteRequest?.id) { if root.deleteRequest == nil { root.focus.returnToList() } }
      .environment(\.replyImageStore, root.replyImages)
      .environment(\.artifactStore, root.artifacts)
      .environment(\.factoryConsole, root.factory.base)
      .macToast(root: root, model: root.windowHistory)
      // The global key continues the conversation open here while this is the key window.
      .onChange(of: activeState, initial: true) { root.isMainWindowFront = activeState == .key }
      .onAppear {
        root.windowDidAppear()
        root.windowAsksForKeyboard()
        root.noteWindow("main", "open")
      }
      .onDisappear {
        root.windowPlayer.stop()
        root.isMainWindowFront = false
        root.windowDidDisappear()
        root.noteWindow("main", "close")
      }
      .accessibilityIdentifier("mac.window")
      .replyLinks()
      // Command-= is Bigger too: on many layouts plus needs Shift. A menu entry carries one key, so the second one is here.
      .background {
        Button(MacCommand.biggerText.title(in: MacCommandState())) { root.perform(.biggerText) }
          .keyboardShortcut("=", modifiers: .command)
          .opacity(0)
          .accessibilityHidden(true)
      }
      .environment(\.macTextScale, root.textSize.scale)
  }

  private var isListElsewhere: Bool { root.scope == .agents || root.canGoBackToChats }

  /// One split view for every width and every sidebar entry: a second one would build the sidebar again. Agents takes the place of the
  /// list and the memo within the detail column.
  private var split: some View {
    NavigationSplitView(
      columnVisibility: Binding(
        get: { columns.layout.form == .full && columns.isSidebarVisible ? .all : .detailOnly },
        set: { columns.splitMoved(to: $0) })
    ) {
      MacSidebar(root: root)
        .navigationSplitViewColumnWidth(
          min: Theme.Spacing.windowSidebarMin,
          ideal: min(Theme.Spacing.windowSidebarIdeal, columns.layout.sidebarMax), max: columns.layout.sidebarMax
        )
        // The window's own button also opens the sidebar over a narrow window.
        .toolbar(removing: .sidebarToggle)
    } detail: {
      if root.scope == .agents {
        MacAgentsView(root: root)
      } else {
        MacListAndDetail(columns: columns) {
          MacMemoList(root: root, model: root.windowHistory, player: root.windowPlayer)
        } detail: {
          detail
        }
      }
    }
  }

  /// The sidebar of a window too narrow to hold it: over the content until an entry is chosen, a click beside it or Escape.
  @ViewBuilder private var sidebarOver: some View {
    if columns.isSidebarOver {
      ZStack(alignment: .leading) {
        Color.black.opacity(0.12)
          .ignoresSafeArea()
          .contentShape(.rect)
          .onTapGesture { root.toggleSidebar() }
          .accessibilityHidden(true)
          .transition(.opacity)
        MacSidebar(root: root, isOver: true)
          .frame(width: Theme.Spacing.windowSidebarIdeal)
          .background(Theme.Surface.panel)
          .overlay(alignment: .trailing) { Theme.Surface.border.frame(width: 1).ignoresSafeArea() }
          .onExitCommand { root.toggleSidebar() }
          .transition(.move(edge: .leading))
      }
    }
  }

  private var sidebarButton: some View {
    let title = MacCommand.toggleSidebar.title(in: MacCommandState())
    return Button(title, systemImage: "sidebar.leading") { root.toggleSidebar() }
      .macToolbarInk()
      .macTip(
        MacTip(
          title, String(localized: "Show or hide the sidebar", comment: "Tooltip of the toolbar's sidebar button"),
          shortcut: MacCommand.toggleSidebar.key?.symbol)
      )
      .accessibilityIdentifier("mac.toolbar.sidebar")
  }

  /// The way back from a chat to the list while the window shows one at a time.
  private var backButton: some View {
    Button {
      root.backToChats()
    } label: {
      Label(
        String(localized: "Chats", comment: "History switch: the conversations"), systemImage: "chevron.backward"
      )
      .labelStyle(.titleAndIcon)
    }
    .macToolbarInk()
    .macTip(
      MacTip(
        MacCommand.backToChats.title(in: MacCommandState()),
        String(localized: "Show the list again", comment: "Tooltip of the toolbar's way back from a chat to the list"),
        shortcut: MacCommand.backToChats.key?.symbol)
    )
    .accessibilityIdentifier("mac.toolbar.back")
  }

  @ViewBuilder private var detail: some View {
    if let id = root.selectedMemoID {
      // A new id is a new memo: the pane and its model start over.
      let model = root.detailModel(for: id)
      MacMemoDetailPane(root: root, model: model, player: root.windowPlayer)
        // The owner's other device offers the selected conversation; the New memo page and Agents offer none.
        .userActivity(ConversationActivity.type, isActive: root.handoff(for: model) != nil) { activity in
          root.handoff(for: model)?.write(to: activity)
        }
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
    }
  }
}
