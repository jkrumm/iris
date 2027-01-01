import IrisUI
import Observation
import SwiftUI

/// What the main window shows at a width: a pure rule, so the widths are decided and tested in one place.
///
/// - `full`, from 910 pt: sidebar, list and chat.
/// - `pair`, 640 to 909 pt: list and chat; the sidebar opens over them.
/// - `single`, 480 to 639 pt: the list or the chat; the sidebar opens over it.
///
/// Agents takes the place of the list and the chat at every width.
nonisolated struct MacWindowLayout: Equatable {
  nonisolated enum Form { case full, pair, single }

  /// What fills the room beside the sidebar.
  nonisolated enum Content { case agents, listAndDetail, list, detail }

  static let fullWidth = Theme.Spacing.windowSidebarMin + Theme.Spacing.windowListMin + Theme.Spacing.windowDetailMin
  static let pairWidth = Theme.Spacing.windowListNarrow + Theme.Spacing.windowDetailNarrow

  let form: Form
  /// The widest the sidebar may be drawn, so the list and the chat keep their least width beside it.
  let sidebarMax: CGFloat

  init(width: CGFloat) {
    form = width >= Self.fullWidth ? .full : width >= Self.pairWidth ? .pair : .single
    let room = width - Theme.Spacing.windowListMin - Theme.Spacing.windowDetailMin
    sidebarMax = min(max(room, Theme.Spacing.windowSidebarMin), Theme.Spacing.windowSidebarIdeal + 40)
  }

  func content(isAgents: Bool, detailInFront: Bool) -> Content {
    if isAgents { return .agents }
    guard form == .single else { return .listAndDetail }
    return detailInFront ? .detail : .list
  }

  /// The list's width beside a chat in `room` points; `chosen` is where the owner dragged the divider.
  func listWidth(in room: CGFloat, chosen: CGFloat) -> CGFloat {
    guard form == .full else { return Theme.Spacing.windowListNarrow }
    let most = min(room - Theme.Spacing.windowDetailMin, Theme.Spacing.windowListIdeal + 120)
    return max(min(chosen, most), Theme.Spacing.windowListMin)
  }
}

/// The main window's columns: the form of its width and what the owner opened in it.
@MainActor
@Observable
final class MacWindowColumns {
  static let sidebarKey = "macSidebarVisible"
  static let listWidthKey = "macListWidth"

  private(set) var layout = MacWindowLayout(width: Theme.Spacing.windowWidth)
  /// The window has told its width once: before that `layout` is a guess.
  private(set) var isMeasured = false
  /// In the single form the chat (or the New memo page) is shown, else the list.
  private(set) var isDetailInFront = false
  /// The sidebar lies over the content (below the full form only).
  private(set) var isSidebarOver = false
  /// The owner's choice for the full form.
  private(set) var isSidebarVisible: Bool
  private(set) var listWidth: CGFloat
  /// Where the choices are kept; nil under the fakes.
  @ObservationIgnored private let defaults: UserDefaults?

  init(defaults: UserDefaults?) {
    self.defaults = defaults
    isSidebarVisible = defaults?.object(forKey: Self.sidebarKey) as? Bool ?? true
    listWidth = defaults?.object(forKey: Self.listWidthKey) as? Double ?? Theme.Spacing.windowListIdeal
  }

  /// The window has another width. Entering the single form shows the chat when `keepsDetail` (one is selected, or its field has the
  /// keyboard), else the list.
  func resized(to new: MacWindowLayout, keepsDetail: Bool) {
    isMeasured = true
    guard new != layout else { return }
    if new.form == .single, layout.form != .single { isDetailInFront = keepsDetail }
    if new.form == .full { isSidebarOver = false }
    layout = new
  }

  func showDetail() { isDetailInFront = true }
  func showList() { isDetailInFront = false }

  func toggleSidebar() {
    if layout.form == .full { setSidebarVisible(!isSidebarVisible) } else { isSidebarOver.toggle() }
  }

  func closeSidebar() { isSidebarOver = false }

  /// The split view moved its sidebar itself (its divider was dragged shut). Below the full form that is the layout's doing, no choice.
  func splitMoved(to visibility: NavigationSplitViewVisibility) {
    if layout.form == .full { setSidebarVisible(visibility != .detailOnly) }
  }

  private func setSidebarVisible(_ visible: Bool) {
    guard visible != isSidebarVisible else { return }
    isSidebarVisible = visible
    defaults?.set(visible, forKey: Self.sidebarKey)
  }

  func dragList(to width: CGFloat) { listWidth = width }

  func saveListWidth() { defaults?.set(Double(listWidth), forKey: Self.listWidthKey) }
}

/// The list and the chat beside the sidebar. The list stays built in every form, under the chat in the single one, so a resize keeps
/// its scroll position and the keyboard.
struct MacListAndDetail<List: View, Detail: View>: View {
  let columns: MacWindowColumns
  @ViewBuilder let list: List
  @ViewBuilder let detail: Detail
  @State private var dragStart: CGFloat?

  var body: some View {
    let content = columns.layout.content(isAgents: false, detailInFront: columns.isDetailInFront)
    MacColumnsLayout(layout: columns.layout, chosen: columns.listWidth) {
      list
        .opacity(content == .detail ? 0 : 1)
        .allowsHitTesting(content != .detail)
        .accessibilityHidden(content == .detail)
      divider
        .opacity(content == .listAndDetail ? 1 : 0)
        .allowsHitTesting(content == .listAndDetail && columns.layout.form == .full)
        .zIndex(1)
      if content != .list { detail }
    }
  }

  private var divider: some View {
    Theme.Surface.hairline
      .ignoresSafeArea()
      .overlay {
        Color.clear
          .frame(width: Theme.Spacing.windowDividerGrip)
          .contentShape(.rect)
          .pointerStyle(.columnResize)
          .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
              .onChanged { drag in
                let start = dragStart ?? columns.listWidth
                dragStart = start
                let most = Theme.Spacing.windowListIdeal + 120
                columns.dragList(to: min(max(start + drag.translation.width, Theme.Spacing.windowListMin), most))
              }
              .onEnded { _ in
                dragStart = nil
                columns.saveListWidth()
              })
      }
      .accessibilityHidden(true)
  }
}

/// Places the list, the divider and (while it is shown) the chat: side by side, or each over the whole room in the single form.
private struct MacColumnsLayout: Layout {
  let layout: MacWindowLayout
  let chosen: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions(by: .zero)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let isSingle = layout.form == .single
    let list = isSingle ? bounds.width : layout.listWidth(in: bounds.width, chosen: chosen)
    let widths = [list, 1, isSingle ? bounds.width : max(bounds.width - list - 1, 0)]
    let offsets = [0, isSingle ? 0 : list, isSingle ? 0 : list + 1]
    for (index, subview) in subviews.enumerated() where index < widths.count {
      subview.place(
        at: CGPoint(x: bounds.minX + offsets[index], y: bounds.minY), anchor: .topLeading,
        proposal: ProposedViewSize(width: widths[index], height: bounds.height))
    }
  }
}

extension ToolbarContent {
  /// What a narrow toolbar keeps to the last; everything else goes to the system's overflow menu first.
  @ToolbarContentBuilder func macStaysInToolbar() -> some ToolbarContent {
    if #available(macOS 26.1, *) { visibilityPriority(.high) } else { self }
  }

  /// What goes to the overflow menu first.
  @ToolbarContentBuilder func macLeavesToolbarFirst() -> some ToolbarContent {
    if #available(macOS 26.1, *) { visibilityPriority(.low) } else { self }
  }
}
