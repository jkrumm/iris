import IrisCore
import IrisUI
import SwiftUI

struct HistoryView: View {
  @Bindable var model: HistoryModel
  /// The pushed screens; the root sets it when a link, a notification or the Live Activity opens a conversation.
  @Binding var path: [Memo]
  /// A server URL and token are saved. Without them there is nothing to load, and the list says how to connect.
  let isConfigured: Bool
  /// Reads an unreadable Keychain again; nil while it can be read.
  var retryKeychain: (() -> Void)?
  /// Opens Settings → Connection (the prompt's button).
  let onConnect: () -> Void
  /// Opens the composer (the record buttons' Text).
  let onCompose: () -> Void
  /// Builds the detail model of a tapped row (the composition root owns the client and the media source).
  let makeDetail: (Memo) -> MemoDetailModel
  /// Builds the model of a conversation screen.
  let makeThread: (Memo) -> ThreadModel
  /// Opens the filter sheet once at launch (`-IrisOpen filters`, the proof run's screen tour).
  var opensFilters = false
  /// The day header draws its own margin: its solid backing has to reach both screen edges.
  private static let headerInsets = EdgeInsets()
  @Environment(HeldReplyQueue.self) private var heldReplies: HeldReplyQueue?
  @Environment(ConversationPresence.self) private var presence: ConversationPresence?
  @State private var showingFilters = false
  /// VoiceOver goes back to the button the filter sheet was opened with.
  @AccessibilityFocusState private var filterFocused: Bool
  @State private var openedFiltersAtLaunch = false
  /// The search field has the keyboard.
  @State private var isSearchEditing = false
  var body: some View {
    NavigationStack(path: $path) {
      List {
        // There is no title: the tab bar says where you are, the top row holds the switch, the search and the filters.
        ForEach(model.listSections) { section in
          Section {
            ForEach(section.memos) { memo in
              cell(memo)
                .listRowInsets(showsTranscriptRow(memo) ? HistoryListInsets.transcript : HistoryListInsets.standard)
                .listRowBackground(HistoryRowBackground(needsAttention: false))
                .modifier(MemoSwipeActions(memo: memo, model: model))
                .task { await model.loadMoreIfNeeded(current: memo) }
                .onAppear { reportFirstRows() }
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
        if model.pageFailed {
          HistoryNotice(
            text: String(localized: "Could not load more", comment: "Last row of the list when an older page failed")
          ) { Task { await model.loadMore() } }
          .accessibilityIdentifier("history.pageFailed")
          .listRowInsets(HistoryListInsets.standard)
          .listRowBackground(HistoryRowBackground(needsAttention: false))
        }
      }
      .listStyle(.plain)
      .environment(\.defaultMinListHeaderHeight, 0)
      .environment(\.defaultMinListRowHeight, 0)
      .listSectionSpacing(.custom(0))
      .accessibilityIdentifier("history.list")
      .scrollContentBackground(.hidden)
      .background(Theme.Surface.background)
      .basaltAnimation(.snappy, value: model.rowOrder)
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
            BuiltOnce(
              make: { makeDetail(memo) },
              content: { detail in
                MemoDetailView(model: detail, refreshToken: { model.transcriptRevision(of: memo) })
              }
            )
            .id(memo.id)
          }
        }
        // The answer is read once the conversation is open, and again when it closes: a turn that landed meanwhile is read too.
        // One the app restored by itself is read only once it has stayed on screen, as its posts are.
        .onAppear { if presence?.restoredID != memo.id { markSeen(memo) } }
        .onDisappear { if presence?.restoredID != memo.id { markSeen(memo) } }
        .task {
          guard presence?.restoredID == memo.id, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
          markSeen(memo)
        }
      }
      .safeAreaInset(edge: .top, spacing: 0) {
        VStack(spacing: 0) {
          HistoryTopBar(
            scope: Binding(get: { model.filters.scope }, set: { model.select(scope: $0) }),
            searchText: $model.filters.searchText, filterCount: model.filters.activeFilterCount,
            onFilter: { showingFilters = true }, filterFocus: $filterFocused, isEditing: $isSearchEditing
          )
          if isConfigured, let since = model.offlineSince {
            HistoryNotice(text: HistoryModel.offlineText(since: since)) { Task { await model.load() } }
              .accessibilityIdentifier("history.offline")
              .padding(.horizontal, Theme.Spacing.screenMargin)
              .padding(.vertical, Theme.Spacing.rowVertical)
          }
        }
        .background(Theme.Surface.background)
        .basaltAnimation(.snappy, value: model.offlineSince)
      }
      .recordBar(isHidden: isSearchEditing, onCompose: onCompose)
      .statusBarScrim()
      .scrollEdgeEffectStyle(.hard, for: .top)
      .sheet(isPresented: $showingFilters, onDismiss: returnToFilterButton) {
        HistoryFilterSheet(
          filters: $model.filters,
          resultCount: HistoryResultCount.exact(
            memos: model.memos.count, isSettled: model.hasLoaded && !model.isLoading),
          kinds: model.filters.kinds(in: model.memos)
        )
        .presentationDragIndicator(.visible)
      }
      .refreshable {
        await model.load(fromTop: true)
      }
      .task {
        guard opensFilters, !openedFiltersAtLaunch else { return }
        openedFiltersAtLaunch = true
        showingFilters = true
      }
      .task(id: model.filters) {
        // Typing restarts this task, so only the last keystroke of a burst reaches the server.
        if !model.filters.searchText.isEmpty {
          guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
        }
        await model.load(joins: true)
      }
      .task(id: model.toast?.id) {
        guard let id = model.toast?.id, (try? await Task.sleep(for: .seconds(undoSeconds))) != nil else { return }
        model.dismissToast(id: id)
      }
    }
  }

  private func returnToFilterButton() { filterFocused = true }

  private func reportFirstRows() {
    guard let attributes = LaunchTiming.shared.firstRows(fromDisk: model.savedAt != nil) else { return }
    DeviceLog.shared.event("app.first_rows", attributes)
  }

  private func markSeen(_ memo: Memo) {
    model.markSeen(model.row(for: memo)?.id ?? memo.id)
  }

  /// The row's link; a finished transcript has its Copy glyph beside the link, so a tap on it never opens the transcript.
  @ViewBuilder private func cell(_ memo: Memo) -> some View {
    let link = NavigationLink(value: memo) { row(memo) }
      .accessibilityIdentifier("history.row")
    if showsTranscriptRow(memo) {
      HistoryRowCell(onCopy: memo.plainTranscript == nil ? nil : { await model.copyTranscriptAndWait(of: memo) }) {
        link.navigationLinkIndicatorVisibility(.hidden)
      }
    } else {
      link
    }
  }

  private func showsTranscriptRow(_ memo: Memo) -> Bool {
    memo.mode == .transcribe && memo.state == .notified && !memo.isDeleted
  }

  /// One row: a chat is its title and its last answer's first line; a transcript is its title and, under it, its time and length.
  private func row(_ memo: Memo) -> some View {
    let isTranscript = memo.mode == .transcribe
    return HistoryRow(
      status: memo.rowStatus, headline: memo.listHeadline,
      secondary: isTranscript ? (showsTranscriptRow(memo) ? nil : memo.rowSecondary) : memo.chatSecondary,
      timeText: memo.timeText, isDone: memo.done,
      isFavorite: memo.favorite, isThread: !isTranscript && memo.isConversationRow,
      // A search covers both kinds, so a hit says which one it is.
      hasPictures: !memo.images.isEmpty,
      kindBadge: model.filters.isSearching ? memo.historyKindName : nil, isUnread: model.isUnread(memo),
      replyNotSent: heldReplies?.hasFailed(memo) ?? false,
      layout: showsTranscriptRow(memo)
        ? .transcript(
          duration: memo.audioSeconds.map(DurationText.string(seconds:)),
          // Where chats are listed too (All, a search), a glyph tells a transcript at a glance.
          showsGlyph: model.filters.effectiveScope == .all)
        : .standard)
  }

  private func threadView(_ memo: Memo) -> some View {
    BuiltOnce(
      make: { makeThread(memo) },
      content: { thread in
        ThreadView(
          model: thread,
          refreshToken: {
            model.conversationRevision(thread: $0.threadID, anchor: $0.anchor.id, memos: $0.revisions)
          },
          counts: { model.revisions },
          makeDetail: makeDetail, memoRevision: { model.revision(of: $0) }, onSent: { model.insert($0) },
          liveEvents: model.liveEvents,
          onRead: { model.apply(unread: $1, toThread: $0) })
      }
    )
    .id(memo.id)
  }

  /// How long the undo toast stays; UI tests stretch it (`-IrisUndoSeconds 60`) so a slow runner can still tap Undo.
  private var undoSeconds: Double {
    let override = UserDefaults.standard.double(forKey: "IrisUndoSeconds")
    return override > 0 ? override : 5
  }

  @ViewBuilder private var emptyState: some View {
    if let retryKeychain {
      ContentUnavailableView {
        Label(CallWords.keychainUnreadable, systemImage: "lock.trianglebadge.exclamationmark")
      } actions: {
        Button(
          String(localized: "Try Again", comment: "Reads the saved connection from the Keychain again"),
          action: retryKeychain
        )
        .buttonStyle(.primary)
        .accessibilityIdentifier("history.keychain.retry")
      }
    } else if !isConfigured {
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
    } else if model.listState == .loading {
      VStack {
        HistoryPlaceholderRows().padding(.horizontal, Theme.Spacing.screenMargin)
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
        .buttonStyle(.primary)
        .accessibilityIdentifier("history.retry")
      }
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
