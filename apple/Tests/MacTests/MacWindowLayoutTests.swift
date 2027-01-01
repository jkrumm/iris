import AppKit
import IrisUI
import SwiftUI
import Testing

@testable import IrisMac

/// What the main window shows at which width, and that a resize or a visit to Agents loses nothing.
@MainActor
@Suite("Mac window layout", .serialized, .timeLimit(.minutes(2)))
struct MacWindowLayoutTests {
  /// The main window on the sample memos, in a borderless window that is never key.
  @MainActor private final class Rig {
    let root: MacCompositionRoot
    let window: NSWindow

    init(width: CGFloat = 1100) async {
      let root = MacCompositionRoot(
        arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
        poster: RecordingNotificationPoster())
      root.begin()
      _ = await eventually { !root.history.memos.isEmpty }
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: 720), styleMask: [.borderless, .resizable],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(rootView: MacMainWindow(root: root))
      window.orderFrontRegardless()
      self.root = root
      self.window = window
      _ = await eventually { root.windowHistory.memos.count >= 3 }
      await resize(to: width)
    }

    func resize(to width: CGFloat) async {
      window.setContentSize(NSSize(width: width, height: 720))
      _ = await eventually { self.root.columns.isMeasured && self.form == MacWindowLayout(width: width).form }
      window.layoutIfNeeded()
    }

    var form: MacWindowLayout.Form { root.columns.layout.form }

    /// The sidebar and the memo list: SwiftUI draws both as an `NSOutlineView`.
    var outlines: [NSOutlineView] {
      func below(_ view: NSView) -> [NSOutlineView] {
        (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap(below)
      }
      return window.contentView.map(below) ?? []
    }

    /// Gives the keyboard to the memo list and returns it: the one way to tell it from the sidebar.
    func focusedList() async -> NSOutlineView? {
      root.focus.ask(.list)
      _ = await eventually { self.root.focus.pending == nil && self.window.firstResponder is NSOutlineView }
      return window.firstResponder as? NSOutlineView
    }
  }

  @Test(
    "the form of a width",
    arguments: [
      (480, .single), (639, .single), (640, .pair), (909, .pair), (910, .full), (1100, .full),
    ] as [(CGFloat, MacWindowLayout.Form)])
  func forms(width: CGFloat, form: MacWindowLayout.Form) {
    let layout = MacWindowLayout(width: width)
    #expect(layout.form == form)
    #expect(layout.content(isAgents: true, detailInFront: true) == .agents)
    let both: MacWindowLayout.Content = .listAndDetail
    #expect(layout.content(isAgents: false, detailInFront: false) == (form == .single ? .list : both))
    #expect(layout.content(isAgents: false, detailInFront: true) == (form == .single ? .detail : both))
  }

  @Test("list and chat keep their least widths, however wide the list was dragged")
  func listWidth() {
    let narrow = MacWindowLayout(width: 640)
    #expect(narrow.listWidth(in: 640, chosen: 460) == 260)
    let least = MacWindowLayout(width: 910)
    #expect(least.sidebarMax == 190)
    #expect(least.listWidth(in: 720, chosen: 460) == 300)
    let wide = MacWindowLayout(width: 1100)
    #expect(wide.sidebarMax == 260)
    #expect(wide.listWidth(in: 880, chosen: 340) == 340)
    #expect(wide.listWidth(in: 840, chosen: 900) == 420)
  }

  @Test("the sidebar choice of the full form is saved, and a narrow window leaves it alone")
  func sidebarChoice() throws {
    let suite = "MacWindowLayoutTests"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let columns = MacWindowColumns(defaults: defaults)
    #expect(columns.isSidebarVisible)
    columns.resized(to: MacWindowLayout(width: 480), keepsDetail: false)
    columns.splitMoved(to: .detailOnly)
    columns.toggleSidebar()
    #expect(columns.isSidebarOver && columns.isSidebarVisible)
    columns.resized(to: MacWindowLayout(width: 1100), keepsDetail: false)
    #expect(!columns.isSidebarOver && columns.isSidebarVisible)
    columns.toggleSidebar()
    #expect(!MacWindowColumns(defaults: defaults).isSidebarVisible)
  }

  @Test("a window set to 480 points keeps them", arguments: [false, true])
  func keepsNarrowWidth(agents: Bool) async {
    let rig = await Rig()
    defer { rig.window.close() }
    if agents { rig.root.scope = .agents }
    await rig.resize(to: 480)
    #expect(rig.form == .single)
    #expect(rig.window.frame.width == 480)
    #expect(rig.window.contentView?.fittingSize.width ?? .infinity <= 480)
  }

  @Test("the sidebar is the same view after Agents and back")
  func sidebarStays() async throws {
    let rig = await Rig()
    defer { rig.window.close() }
    let list = try #require(await rig.focusedList())
    let before = try #require(rig.outlines.first { $0 !== list })
    rig.root.scope = .agents
    #expect(await eventually { !rig.outlines.contains(list) })
    #expect(rig.outlines.contains(before))
    rig.root.scope = .chats
    #expect(await eventually { rig.outlines.count == 2 })
    #expect(rig.outlines.contains(before))
  }

  @Test("a selected chat, the list and the keyboard survive 1,100 to 480 to 1,100")
  func resizeKeepsChat() async throws {
    let rig = await Rig()
    defer { rig.window.close() }
    rig.root.selectedMemoID = SampleData.hermesThreadID
    let list = try #require(await rig.focusedList())
    await rig.resize(to: 480)
    #expect(rig.root.canGoBackToChats)
    #expect(rig.root.selectedMemoID == SampleData.hermesThreadID)
    #expect(rig.outlines.contains(list) && rig.window.firstResponder === list)
    await rig.resize(to: 1100)
    #expect(!rig.root.canGoBackToChats)
    #expect(rig.root.selectedMemoID == SampleData.hermesThreadID)
    #expect(rig.outlines.contains(list) && rig.window.firstResponder === list)
  }

  @Test("in a narrow window a chat replaces the list, and the way back keeps it selected with its draft")
  func backToChats() async throws {
    let rig = await Rig(width: 480)
    defer { rig.window.close() }
    let root = rig.root
    root.backToChats()
    #expect(!root.canGoBackToChats && !MacCommand.backToChats.isEnabled(in: root.commandState))
    root.selectedMemoID = SampleData.hermesThreadID
    #expect(root.canGoBackToChats && MacCommand.backToChats.isEnabled(in: root.commandState))
    let model = root.detailModel(for: SampleData.hermesThreadID)
    try #require(await eventually { model.replyThreadID != nil })
    let composer = root.composer(for: model.replyThreadID)
    composer.text = "half a sentence"
    root.perform(.backToChats)
    #expect(!root.canGoBackToChats && root.selectedMemoID == SampleData.hermesThreadID)
    #expect(await eventually { root.focus.pending == nil && rig.window.firstResponder is NSOutlineView })
    root.openInList(SampleData.hermesThreadID)
    #expect(root.canGoBackToChats)
    #expect(root.composer(for: model.replyThreadID).text == "half a sentence")
  }

  @Test("the sidebar over a narrow window closes on a choice, also of the entry already chosen")
  func sidebarOver() async {
    let rig = await Rig(width: 700)
    defer { rig.window.close() }
    for scope in [MacLibraryScope.favorites, .favorites, .agents, .chats] {
      rig.root.perform(.toggleSidebar)
      #expect(rig.root.columns.isSidebarOver)
      rig.root.choose(scope)
      #expect(!rig.root.columns.isSidebarOver && rig.root.scope == scope)
    }
  }
}
