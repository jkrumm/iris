import IrisCore
import IrisUI
import SwiftUI

struct HistoryView: View {
  @Bindable var model: HistoryModel
  /// The pushed screens; the root sets it when a link, a notification or the Live Activity opens a conversation.
  @Binding var path: [Memo]
  /// A server URL and token are saved. Without them there is nothing to load, and the list says how to connect.
  let isConfigured: Bool
  /// Opens Settings → Connection (the prompt's button).
  let onConnect: () -> Void
  /// Builds the detail model of a tapped row (the composition root owns the client and the media source).
  let makeDetail: (Memo) -> MemoDetailModel
  /// Builds the model of a conversation screen.
  let makeThread: (Memo) -> ThreadModel
  /// The mockup's row: 12 pt above and below, 20 pt screen margin on both sides (`history.html` `.row`).
  private static let rowInsets = EdgeInsets(
    top: Theme.Spacing.rowVertical, leading: Theme.Spacing.screenMargin, bottom: Theme.Spacing.rowVertical,
    trailing: Theme.Spacing.screenMargin)
  /// The day header draws its own margin: its solid backing has to reach both screen edges.
  private static let headerInsets = EdgeInsets()
  @State private var showingFilters = false

  var body: some View {
    NavigationStack(path: $path) {
      List {
        // There is no title and no filter row: the tab bar says where you are, the bottom bar holds the filters.
        ForEach(model.listSections) { section in
          Section {
            ForEach(section.memos) { memo in
              cell(memo)
                .listRowInsets(Self.rowInsets)
                .listRowBackground(HistoryRowBackground(needsAttention: false))
                .modifier(MemoSwipeActions(memo: memo, model: model))
                .task { await model.loadMoreIfNeeded(current: memo) }
            }
          } header: {
            Text(verbatim: section.title())
              .themeFont(.caption, weight: .semibold)
              .textCase(.uppercase)
              .foregroundStyle(Theme.Ink.muted)
              .padding(.top, Theme.Spacing.sectionTop)
              .padding(.bottom, Theme.Spacing.sectionBottom)
              .padding(.horizontal, Theme.Spacing.screenMargin)
              .frame(maxWidth: .infinity, alignment: .leading)
              // A pinned header is transparent by default: rows scrolled under it read through as ghost text.
              .background(Theme.Surface.background)
              .listRowInsets(Self.headerInsets)
          }
        }
      }
      .listStyle(.plain)
      .environment(\.defaultMinListHeaderHeight, 0)
      .environment(\.defaultMinListRowHeight, 0)
      .listSectionSpacing(.custom(0))
      .accessibilityIdentifier("history.list")
      .scrollContentBackground(.hidden)
      .background(Theme.Surface.background)
      .animation(.snappy, value: model.rowOrder)
      .overlay { emptyState }
      .takeBanner()
      .overlay(alignment: .bottom) { toastBanner }
      .navigationTitle(String(localized: "History", comment: "Navigation title of the memo list"))
      .toolbar(.hidden, for: .navigationBar)
      .navigationDestination(for: Memo.self) { memo in
        // A Hermes memo is a conversation; a transcript (or a deleted memo) is a document.
        Group {
          if memo.isConversation {
            threadView(memo)
          } else {
            BuiltOnce(make: { makeDetail(memo) }) { detail in
              MemoDetailView(model: detail, refreshToken: { model.transcriptRevision(of: memo) })
            }
            .id(memo.id)
          }
        }
        // The answer is read once the conversation is open, and again when it closes: a turn that landed meanwhile is read too.
        .onAppear { model.markSeen(model.row(for: memo)?.id ?? memo.id) }
        .onDisappear { model.markSeen(model.row(for: memo)?.id ?? memo.id) }
      }
      .safeAreaInset(edge: .top, spacing: 0) {
        scopePicker.background(Theme.Surface.background)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        HistorySearchBar(
          text: $model.filters.searchText, filterCount: model.filters.activeFilterCount,
          onFilter: { showingFilters = true }
        )
        // Solid down to the screen edge: the Record accessory and the tab bar (also the minimized one under a take banner)
        // are glass over this, not over the rows.
        .floatingBarBackdrop(edge: .bottom)
      }
      .statusBarScrim()
      .scrollEdgeEffectStyle(.hard, for: .top)
      .sheet(isPresented: $showingFilters) {
        HistoryFilterSheet(
          filters: $model.filters,
          resultCount: HistoryResultCount.exact(
            memos: model.memos.count, isSettled: model.hasLoaded && !model.isLoading),
          kinds: model.filters.kinds(in: model.memos)
        )
        .presentationDragIndicator(.visible)
      }
      .refreshable { await model.load(fromTop: true) }
      .task(id: model.filters) {
        // Typing restarts this task, so only the last keystroke of a burst reaches the server.
        if !model.filters.searchText.isEmpty {
          guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
        }
        await model.load()
      }
      .task(id: model.toast?.id) {
        guard let id = model.toast?.id, (try? await Task.sleep(for: .seconds(undoSeconds))) != nil else { return }
        model.dismissToast(id: id)
      }
    }
  }

  /// The row's link, and under it a finished transcript's length and Copy: a button beside the link, so a tap on it never opens the transcript.
  @ViewBuilder private func cell(_ memo: Memo) -> some View {
    let link = NavigationLink(value: memo) { row(memo) }
      .accessibilityIdentifier("history.row")
    if showsTranscriptFooter(memo) {
      VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
        link
        HistoryTranscriptFooter(
          lengthText: memo.audioSeconds.map(DurationText.string(seconds:)),
          onCopy: memo.plainTranscript == nil ? nil : { model.copyTranscript(of: memo) })
      }
    } else {
      link
    }
  }

  private func showsTranscriptFooter(_ memo: Memo) -> Bool {
    memo.mode == .transcribe && memo.state == .notified && !memo.isDeleted
  }

  /// One row: a chat is its title and its last answer's first line; a transcript is its title, its length and Copy.
  private func row(_ memo: Memo) -> some View {
    let isTranscript = memo.mode == .transcribe
    return HistoryRow(
      status: memo.rowStatus, headline: memo.listHeadline,
      secondary: isTranscript ? (showsTranscriptFooter(memo) ? nil : memo.rowSecondary) : memo.chatSecondary,
      timeText: memo.timeText, isDone: memo.done,
      isFavorite: memo.favorite, isThread: !isTranscript && memo.isConversationRow,
      // A search covers both kinds, so a hit says which one it is.
      hasPictures: !memo.images.isEmpty,
      kindBadge: model.filters.isSearching ? memo.historyKindName : nil, isUnread: model.isUnread(memo))
  }

  /// Chats, Transcripts, All. A search covers everything, so the switch rests while there is one.
  private var scopePicker: some View {
    Picker(
      String(localized: "Show", comment: "Accessibility label of History's Chats, Transcripts, All switch"),
      selection: Binding(get: { model.filters.scope }, set: { model.select(scope: $0) })
    ) {
      ForEach(HistoryScope.allCases, id: \.self) { scope in
        Text(verbatim: scope.title).tag(scope)
      }
    }
    .pickerStyle(.segmented)
    .disabled(model.filters.isSearching)
    .padding(.horizontal, Theme.Spacing.screenMargin)
    .padding(.vertical, Theme.Spacing.sm)
    .accessibilityIdentifier("history.scope")
  }

  private func threadView(_ memo: Memo) -> some View {
    BuiltOnce(make: { makeThread(memo) }) { thread in
      ThreadView(
        model: thread,
        refreshToken: { threadID, ids in
          // Any event for a memo of the conversation (the anchor's too: before `act` it has no thread yet), or a new turn of it
          // showing up in the list (another device's turn).
          let inThread = threadID.map { model.threadActivity($0) } ?? 0
          return ids.reduce(inThread) { $0 &+ model.revision(of: $1) }
        },
        makeDetail: makeDetail, memoRevision: { model.revision(of: $0) }, onSent: { model.insert($0) },
        liveEvents: model.liveEvents)
    }
    .id(memo.id)
  }

  /// How long the undo toast stays; UI tests stretch it (`-IrisUndoSeconds 60`) so a slow runner can still tap Undo.
  private var undoSeconds: Double {
    let override = UserDefaults.standard.double(forKey: "IrisUndoSeconds")
    return override > 0 ? override : 5
  }

  @ViewBuilder private var emptyState: some View {
    if !isConfigured {
      ContentUnavailableView {
        Label(
          String(localized: "Not connected", comment: "History title without a server connection"),
          systemImage: "network.slash")
      } description: {
        Text("Add your server URL and device token to see your memos.", comment: "History prompt without a connection")
      } actions: {
        Button(String(localized: "Open Settings", comment: "Opens Settings → Connection"), action: onConnect)
          .buttonStyle(.primary)
          .accessibilityIdentifier("history.connect")
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("history.connectPrompt")
    } else if model.loadFailed && model.memos.isEmpty {
      ContentUnavailableView(
        String(localized: "Could not load memos", comment: "History error title"),
        systemImage: "exclamationmark.triangle")
    } else if model.hasLoaded && !model.isLoading && model.memos.isEmpty {
      if model.filters.searchText.isEmpty {
        ContentUnavailableView(
          String(localized: "No memos", comment: "History empty title"), systemImage: "tray",
          description: model.filters.isFiltering
            ? Text("No memo matches these filters.", comment: "History empty description") : nil)
      } else {
        ContentUnavailableView.search
      }
    }
  }

  @ViewBuilder private var toastBanner: some View {
    if let toast = model.toast {
      ToastBanner(
        message: toast.message,
        actionTitle: toast.kind.actionTitle,
        action: {
          if toast.kind.isNewTranscript {
            model.showTranscripts()
          } else {
            Task { await model.undoDelete() }
          }
        }
      )
      .padding(.horizontal, Theme.Spacing.barInset)
      .padding(.bottom, Theme.Spacing.barInset)
      .transition(.move(edge: .bottom).combined(with: .opacity))
      .accessibilityIdentifier("history.toast")
    }
  }
}
