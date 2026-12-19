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
  /// Opens the composer (the record buttons' Text).
  let onCompose: () -> Void
  /// Opens the composer for a memo filed in this topic (the record buttons' Text on a topic's screen).
  var onComposeInTopic: (String) -> Void = { _ in }
  /// Builds the detail model of a tapped row (the composition root owns the client and the media source).
  let makeDetail: (Memo) -> MemoDetailModel
  /// Builds the model of a conversation screen.
  let makeThread: (Memo) -> ThreadModel
  /// Opens the filter sheet once at launch (`-IrisOpen filters`, the proof run's screen tour).
  var opensFilters = false
  /// The day header draws its own margin: its solid backing has to reach both screen edges.
  private static let headerInsets = EdgeInsets()
  @State private var showingFilters = false
  @State private var openedFiltersAtLaunch = false
  /// The search field has the keyboard.
  @State private var isSearchEditing = false
  /// The topic sheet: files a chat, or starts a topic from the chips' plus.
  @State private var topicSheet: TopicSheet?

  private enum TopicSheet: Identifiable {
    case file(Memo)
    case new

    var id: String {
      switch self {
      case .file(let memo): "file.\(memo.id)"
      case .new: "new"
      }
    }
  }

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
                .modifier(MemoSwipeActions(memo: memo, model: model, onTopic: { topicSheet = .file($0) }))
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
        VStack(spacing: 0) {
          if let topic = model.openTopic {
            TopicView(model: model, topic: topic)
          } else {
            HistoryTopBar(
              scope: Binding(get: { model.filters.scope }, set: { model.select(scope: $0) }),
              searchText: $model.filters.searchText, filterCount: model.filters.activeFilterCount,
              onFilter: { showingFilters = true }, isEditing: $isSearchEditing
            )
            topicChips
          }
        }
        .background(Theme.Surface.background)
      }
      .recordBar(
        isHidden: isSearchEditing, topicID: model.openTopic?.id,
        onCompose: { model.openTopic.map { onComposeInTopic($0.id) } ?? onCompose() }
      )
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
      .sheet(item: $topicSheet) { sheet in
        switch sheet {
        case .file(let memo): TopicPicker(model: model, memo: memo)
        case .new: TopicPicker(model: model, memo: nil)
        }
      }
      .refreshable {
        await model.load(fromTop: true)
        await model.loadTopics()
      }
      .task { await model.loadTopics() }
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
        await model.load()
      }
      .task(id: model.toast?.id) {
        guard let id = model.toast?.id, (try? await Task.sleep(for: .seconds(undoSeconds))) != nil else { return }
        model.dismissToast(id: id)
      }
    }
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
      layout: showsTranscriptRow(memo)
        ? .transcript(
          duration: memo.audioSeconds.map(DurationText.string(seconds:)),
          // Where chats are listed too (All, a search), a glyph tells a transcript at a glance.
          showsGlyph: model.filters.effectiveScope == .all)
        : .standard,
      // Inside a topic every row has the same emoji: it says nothing there.
      topicEmoji: model.filters.topic == nil ? model.topic(of: memo)?.emoji : nil)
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
        liveEvents: model.liveEvents, topicSuggestion: suggestionControls(for: memo),
        onRead: { model.apply(unread: $1, toThread: $0) })
    }
    .id(memo.id)
  }

  /// The "Add to <topic>?" line of a conversation: only under its first answer, and only while the server suggests a topic.
  private func suggestionControls(for memo: Memo) -> TopicSuggestionControls {
    TopicSuggestionControls(
      slot: { id in
        guard let row = model.row(for: memo), id == (row.conversation?.id ?? row.id),
          let topic = model.suggestion(for: row)
        else { return nil }
        return TopicSuggestionItem(emoji: topic.emoji, name: topic.name)
      },
      onAccept: { _ in
        guard let row = model.row(for: memo) else { return }
        Task { await model.acceptSuggestion(for: row) }
      },
      onDismiss: { _ in
        guard let row = model.row(for: memo) else { return }
        Task { await model.dismissSuggestion(for: row) }
      })
  }

  /// The topics under the switch, by last activity: absent until the first topic exists, and while a search runs.
  @ViewBuilder private var topicChips: some View {
    if !model.topics.isEmpty, !model.filters.isSearching, !isSearchEditing {
      TopicChipRow(
        items: model.topics.byActivity.map { TopicChipItem(id: $0.id, emoji: $0.emoji, name: $0.name) },
        onSelect: { model.open(topic: $0) }, onAdd: { topicSheet = .new }
      )
      .padding(.bottom, Theme.Spacing.sm)
    }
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
      if model.filters.topic != nil, model.filters.searchText.isEmpty {
        ContentUnavailableView(
          String(localized: "Nothing here yet", comment: "Empty topic title"), systemImage: "folder",
          description: Text(
            "File a chat here, or record with the buttons below.", comment: "Empty topic description"))
      } else if model.filters.searchText.isEmpty {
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
