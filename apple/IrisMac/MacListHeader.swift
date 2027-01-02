import IrisUI
import SwiftUI

/// The top of the list column: the iPhone's switch between chats, transcripts and everything, and the filter button. As on the
/// iPhone, a search covers every memo, so the switch is out while one runs.
struct MacListHeader: View {
  let root: MacCompositionRoot
  let model: HistoryModel
  @State private var isFilterOpen = false

  private var showsSwitch: Bool { !model.filters.isSearching }

  /// The kind and the state: what the popover holds.
  private var filterCount: Int { (model.filters.kind == nil ? 0 : 1) + (model.filters.state == nil ? 0 : 1) }

  var body: some View {
    HStack(spacing: Theme.Spacing.snug) {
      if showsSwitch {
        scopeSwitch
      } else {
        Spacer(minLength: 0)
      }
      if root.isConfigured { filterButton }
    }
    .padding(.horizontal, Theme.Spacing.cozy)
    .padding(.vertical, Theme.Spacing.sm)
    .background(Theme.Surface.background)
  }

  private var scopeSwitch: some View {
    let title = String(localized: "Show", comment: "Accessibility label of the list's Chats, Transcripts, All switch")
    let picker = Picker(title, selection: Binding(get: { model.filters.scope }, set: { model.select(scope: $0) })) {
      ForEach(HistoryScope.allCases, id: \.self) { scope in
        Text(verbatim: scope.title).tag(scope)
      }
    }
    // The narrow list is too small for three segments in a language with long words: a menu instead of cut titles.
    return ViewThatFits(in: .horizontal) {
      picker.pickerStyle(.segmented)
      picker.pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
    }
    .labelsHidden()
    .macTooltip(
      MacTooltip(
        title,
        String(
          localized: "List the chats, the transcripts or every memo", comment: "Tooltip of the list's switch"),
        shortcut: [MacCommand.chats, .transcripts, .all].compactMap { $0.key?.symbol }.joined(separator: " "))
    )
    .accessibilityIdentifier("mac.list.scope")
  }

  private var filterButton: some View {
    let title = String(localized: "Filter", comment: "Filter popover: narrows the memo list by kind and state")
    return Button {
      isFilterOpen.toggle()
    } label: {
      HStack(spacing: Theme.Spacing.xs) {
        Image(systemName: "line.3.horizontal.decrease")
        if filterCount > 0 {
          Text(verbatim: filterCount.formatted()).monospacedDigit()
        }
      }
      .macFont(.body)
      // The Mac's smallest hit target.
      .frame(minHeight: 24)
      .contentShape(.rect)
    }
    .popover(isPresented: $isFilterOpen, arrowEdge: .bottom) {
      MacListFilter(root: root).frame(width: Theme.Spacing.windowSidebarIdeal)
    }
    .onChange(of: isFilterOpen) { if !isFilterOpen { root.focus.returnToList() } }
    .macTooltip(
      MacTooltip(
        title, String(localized: "Narrow the list by kind and state", comment: "Tooltip of the list's filter button"))
    )
    .accessibilityLabel(title)
    .accessibilityValue(filterCount > 0 ? Text(verbatim: filterCount.formatted()) : Text(verbatim: ""))
    .accessibilityIdentifier("mac.list.filter")
  }
}
