import IrisCore
import IrisUI
import SwiftUI

/// The main window's list column: the switch and the filter (``MacListHeader``) over the window's own ``HistoryModel`` in day sections on a native `List` (selection highlight,
/// arrow keys), search in the toolbar, paging as the end comes into view. Delete asks, then removes the selected memo (with the undo toast),
/// Space plays its recording, Return goes to the reply field. The arrows keep the keyboard here.
struct MacMemoList: View {
  @Bindable var root: MacCompositionRoot
  @Bindable var model: HistoryModel
  let player: MacAudioPlayer
  @FocusState private var focused: Bool
  @FocusState private var searchFocused: Bool
  @Environment(\.macTextScale) private var textScale

  var body: some View {
    List(selection: $root.selectedMemoID) {
      ForEach(model.sections) { section in
        Section {
          ForEach(section.memos) { memo in
            // swiftlint:disable:next accessibility_trait_for_button - the row is no button: the list selects it, the tap only repeats a choice
            MacMemoListRow(root: root, memo: memo)
              .tag(memo.rowID)
              .draggable(MacMemoDrag(memo))
              // In a window that shows the list alone, a click on the chat that is still selected opens it again.
              .simultaneousGesture(
                TapGesture().onEnded { root.openInList(memo.rowID) }, isEnabled: root.columns.layout.form == .single
              )
              .contextMenu { MacMemoContextMenu(actions: actions, memo: memo) }
              .task { await model.loadMoreIfNeeded(current: memo) }
              .onAppear { reportFirstRows() }
          }
        } header: {
          Text(verbatim: section.title())
            .macFont(.caption, weight: .semibold)
            .textCase(.uppercase)
            .foregroundStyle(Theme.Ink.muted)
        }
      }
      if model.pageFailed {
        HistoryNotice(
          text: String(localized: "Could not load more", comment: "Last row of the list when an older page failed")
        ) { Task { await model.loadMore() } }
        .accessibilityIdentifier("mac.list.pageFailed")
      }
    }
    .focused($focused)
    // Before the inset and the overlay: after them it would replace the identifiers of their buttons.
    .accessibilityIdentifier("mac.list")
    .listStyle(.inset)
    .macShellList(Theme.Surface.background)
    .environment(\.defaultMinListRowHeight, Theme.Spacing.macRowMinHeight * max(1, textScale))
    .overlay { emptyState }
    .safeAreaInset(edge: .top, spacing: 0) {
      VStack(spacing: 0) {
        MacListHeader(root: root, model: model)
        if root.isConfigured, let since = model.offlineSince {
          HistoryNotice(text: HistoryModel.offlineText(since: since)) { Task { await model.load() } }
            .accessibilityIdentifier("mac.list.offline")
            .padding(.horizontal, Theme.Spacing.cozy)
            .padding(.bottom, Theme.Spacing.sm)
        }
      }
      .background(Theme.Surface.background)
      .basaltAnimation(.snappy, value: model.offlineSince)
    }
    .searchable(
      text: $model.filters.searchText, placement: .toolbar,
      prompt: String(localized: "Search transcripts", comment: "Search field prompt on the memo list")
    )
    .searchFocused($searchFocused)
    .takesKeyboard(.search, from: root.focus, focused: $searchFocused)
    .onChange(of: searchFocused) { if searchFocused { root.columns.showList() } else { root.focus.returnToList() } }
    .takesKeyboard(.list, from: root.focus, focused: $focused)
    .onDeleteCommand { if let memo = selected ?? root.openRow(in: model) { actions.requestDelete(memo) } }
    .onKeyPress(.space) {
      guard let memo = selected, let request = root.mediaSource.audio(for: memo) else { return .ignored }
      player.toggle(memo.id, .recording, request: request)
      return .handled
    }
    .onKeyPress(keys: [.return]) { press in
      guard press.modifiers.isEmpty, !searchFocused else { return .ignored }
      root.focusComposer()
      return .handled
    }
    .task(id: model.filters) {
      guard root.isConfigured else { return }
      // Typing restarts this task, so only the last keystroke of a burst reaches the server.
      if !model.filters.searchText.isEmpty {
        guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
      }
      await model.load(joins: true)
    }
  }

  private func reportFirstRows() {
    root.noteFirstRows(fromDisk: model.savedAt != nil)
  }

  private var actions: MacMemoActions { MacMemoActions(root: root, model: model) }

  private var selected: Memo? {
    root.selectedMemoID.flatMap { id in model.memos.first { $0.rowID == id || $0.id == id } }
  }

  @ViewBuilder private var emptyState: some View {
    if root.isKeychainUnreadable {
      ContentUnavailableView {
        Label(MacConnectionStatus.unreadableTitle, systemImage: "lock.trianglebadge.exclamationmark")
      } actions: {
        MacKeychainRetryButton(root: root)
      }
    } else if !root.isConfigured {
      ContentUnavailableView {
        Label(
          String(localized: "Not connected", comment: "Empty list without a connection"), systemImage: "bolt.horizontal"
        )
      } description: {
        Text("Add your server URL and device token to see your memos.", comment: "History prompt without a connection")
      } actions: {
        Button(String(localized: "Set Up Iris", comment: "Opens the onboarding window")) { root.showOnboarding() }
          .help(
            String(
              localized: "Open the setup window to connect Iris to the server", comment: "Tooltip of Set Up Iris"))
      }
    } else if model.listState == .loading {
      VStack {
        HistoryPlaceholderRows().padding(.horizontal, Theme.Spacing.cozy)
        Spacer(minLength: 0)
      }
    } else if model.listState == .failed {
      ContentUnavailableView {
        Label(
          String(localized: "Could not load memos", comment: "History error title"),
          systemImage: "exclamationmark.triangle")
      } actions: {
        Button(String(localized: "Retry", comment: "Asks the server for the list again")) {
          Task { await model.load() }
        }
        .accessibilityIdentifier("history.retry")
      }
    } else if model.hasLoaded && !model.isLoading && model.memos.isEmpty {
      if !model.filters.searchText.isEmpty {
        ContentUnavailableView.search(text: model.filters.searchText)
      } else {
        ContentUnavailableView(
          String(localized: "No memos", comment: "History empty title"), systemImage: "waveform")
      }
    }
  }
}
