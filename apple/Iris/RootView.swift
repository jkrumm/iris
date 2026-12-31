import IrisCore
import IrisUI
import SwiftUI

/// History · Agents · Settings. Threads are not a tab: a conversation is a History row (round 2).
struct RootView: View {
  let history: HistoryModel
  /// A server URL and token are saved; without them History shows a prompt that opens Settings → Connection.
  let isConfigured: Bool
  /// Reads an unreadable Keychain again; nil while it can be read.
  var retryKeychain: (() -> Void)?
  @Bindable var take: TakeModel
  /// The voice call with Hermes: its screen, its bar and the entry points read it.
  @Bindable var call: CallModel
  let stats: StatsModel
  let agents: AgentsModel
  let makeGallery: () -> ArtifactGalleryModel
  /// The viewer's request for an item of the artifact list; `nil` when its memo cannot be read.
  let makeViewer: (ArtifactItem) async -> ArtifactViewerRequest?
  let artifacts: ArtifactStore
  let settings: SettingsModel
  let diagnostics: DiagnosticsModel
  let micRules: MicRulesModel
  let spokenReplies: SpokenReplies
  var connectionForm: ConnectionModel?
  let makeDetail: (Memo) -> MemoDetailModel
  let makeComposer: (ComposerRequest) -> ComposerModel
  let makeThread: (Memo) -> ThreadModel
  let router: ConversationRouter
  let presence: ConversationPresence
  /// Starts a Hermes take that continues the thread (Reply by voice).
  let startReplyByVoice: (String) -> Void
  /// Reads a memo History's list does not hold (a link on a cold launch).
  let fetchMemo: (String) async throws -> Memo
  /// The sheet that tells what an update changed; nil where none is wanted (previews and tests).
  var whatsNew: WhatsNewPresenter?

  /// The tab shown first and the one the app jumps to when the connection is missing.
  enum Section: Hashable {
    case history, agents, settings
  }

  /// A screen the app opens on at launch (`-IrisOpen take|composer|filters`, fakes only: the proof run's screen tour).
  enum LaunchScreen: String {
    case take, composer, filters
  }

  @State private var selection: Section
  /// The composer the record row's Text button opens.
  @State private var composer: ComposerRequest?
  /// The composer sheet or the take screen is on screen, its dismissal included.
  @State private var isSheetUp = false
  @State private var isTakeCoverUp = false
  @State private var isCallCoverUp = false
  private let launchScreen: LaunchScreen?
  /// The screens pushed on History's stack.
  @State private var historyPath: [Memo] = []

  init(
    history: HistoryModel, isConfigured: Bool = true, retryKeychain: (() -> Void)? = nil, take: TakeModel,
    call: CallModel, stats: StatsModel,
    agents: AgentsModel,
    makeGallery: @escaping () -> ArtifactGalleryModel,
    makeViewer: @escaping (ArtifactItem) async -> ArtifactViewerRequest?, artifacts: ArtifactStore,
    settings: SettingsModel,
    diagnostics: DiagnosticsModel, micRules: MicRulesModel, spokenReplies: SpokenReplies,
    connectionForm: ConnectionModel? = nil, startsOnSettings: Bool = false, startsOn: Section? = nil,
    opens: LaunchScreen? = nil, makeDetail: @escaping (Memo) -> MemoDetailModel,
    makeComposer: @escaping (ComposerRequest) -> ComposerModel,
    makeThread: @escaping (Memo) -> ThreadModel, router: ConversationRouter, presence: ConversationPresence,
    startReplyByVoice: @escaping (String) -> Void = { _ in }, fetchMemo: @escaping (String) async throws -> Memo,
    whatsNew: WhatsNewPresenter? = nil
  ) {
    self.history = history
    self.isConfigured = isConfigured
    self.retryKeychain = retryKeychain
    self.take = take
    self.call = call
    self.stats = stats
    self.agents = agents
    self.makeGallery = makeGallery
    self.makeViewer = makeViewer
    self.artifacts = artifacts
    self.settings = settings
    self.diagnostics = diagnostics
    self.micRules = micRules
    self.spokenReplies = spokenReplies
    self.connectionForm = connectionForm
    self.makeDetail = makeDetail
    self.makeComposer = makeComposer
    self.makeThread = makeThread
    self.router = router
    self.presence = presence
    self.startReplyByVoice = startReplyByVoice
    self.fetchMemo = fetchMemo
    self.whatsNew = whatsNew
    _selection = State(initialValue: startsOn ?? (startsOnSettings ? .settings : .history))
    launchScreen = opens
    _composer = State(initialValue: opens == .composer ? ComposerRequest() : nil)
  }

  var body: some View {
    TabView(selection: $selection) {
      Tab(String(localized: "History", comment: "Tab title"), systemImage: "clock", value: Section.history) {
        HistoryView(
          model: history, path: $historyPath, isConfigured: isConfigured, retryKeychain: retryKeychain,
          onConnect: { selection = .settings },
          onCompose: openComposer, makeDetail: makeDetail, makeThread: makeThread,
          opensFilters: launchScreen == .filters)
      }
      // The conversations with posts nobody has read; the Agents tab's badge stays the open questions.
      .badge(history.unreadChats)
      Tab(String(localized: "Agents", comment: "Tab title"), systemImage: "bubble.left.fill", value: Section.agents) {
        AgentsView(
          model: agents, isConfigured: isConfigured, onCompose: openComposer, makeGallery: makeGallery,
          makeViewer: makeViewer, artifacts: artifacts)
      }
      .badge(agents.openCount)
      Tab(String(localized: "Settings", comment: "Tab title"), systemImage: "gearshape", value: Section.settings) {
        SettingsView(
          model: settings, history: history, diagnostics: diagnostics, micRules: micRules,
          spokenReplies: spokenReplies, stats: stats, agents: agents, connectionForm: connectionForm)
      }
    }
    .tint(Theme.Accent.tint)
    .sheet(item: $composer, onDismiss: sheetClosed) { request in
      BuiltOnce(make: { makeComposer(request) }) { composer in
        ComposerView(
          model: composer, onSent: { history.insert($0) }, onQueued: { history.didQueue() },
          onConversation: { router.start($0) })
      }
      .id(request.id)
      .onAppear { isSheetUp = true }
    }
    .environment(router)
    .environment(presence)
    // A take continues as a compact banner under each screen's navigation bar (`takeBanner()`); tapping it brings the
    // take screen back.
    .environment(take)
    .environment(call)
    .fullScreenCover(isPresented: $take.showsFull, onDismiss: takeCoverClosed) {
      TakeView(model: take)
        .onAppear { isTakeCoverUp = true }
    }
    // The call screen; a swipe down or its chevron keeps the call running as the bar under each navigation bar.
    .fullScreenCover(isPresented: $call.showsFull, onDismiss: callCoverClosed) {
      CallView(model: call)
        .onAppear { isCallCoverUp = true }
    }
    .alert(
      String(localized: "Call", comment: "Call failure alert title"),
      isPresented: Binding(
        get: { call.failure != nil && !call.showsFull }, set: { if !$0 { call.failure = nil } })
    ) {
      Button(String(localized: "OK", comment: "Dismisses the call failure alert"), role: .cancel) {}
    } message: {
      Text(verbatim: call.failure ?? "")
    }
    .alert(
      String(localized: "Recording", comment: "Take failure alert title"),
      isPresented: Binding(get: { take.failure != nil }, set: { if !$0 { take.failure = nil } })
    ) {
      Button(String(localized: "OK", comment: "Dismisses the take failure alert"), role: .cancel) {}
    } message: {
      Text(verbatim: take.failure ?? "")
    }
    .task { await take.run() }
    .task {
      guard launchScreen == .take else { return }
      // The take loop and the fake server's seed are started by the tasks above and the root's; the take opens on the full screen.
      try? await Task.sleep(for: .seconds(1))
      await take.start()
    }
    .modifier(WhatsNewModifier(presenter: whatsNew, isCalm: { isCalmForWhatsNew }))
    // A link, a notification or the Live Activity wants a conversation. A running take is left alone; the composer sheet goes.
    .task(id: router.pending?.id) { await openPendingConversation() }
    // Speaking or typing to Hermes ends in the conversation; Back is the History list.
    .onChange(of: router.started?.id) { openStartedConversation() }
    // A question's notification wants its card in the Agents tab.
    .task(id: router.pendingAsk?.id) { openPendingAsk() }
    // A conversation that opens takes the screen: the sheet is not stacked over it.
    .onChange(of: router.pending?.id) { whatsNew?.dismiss() }
    .onChange(of: router.pendingAsk?.id) { whatsNew?.dismiss() }
    .onChange(of: visibleScreen, initial: true) { previous, screen in
      if previous != screen {
        DeviceLog.shared.event("ui.screen", ["screen": .string(previous), "shown": false])
      }
      DeviceLog.shared.event("ui.screen", ["screen": .string(screen), "shown": true])
    }
  }

  /// The record buttons of History and Agents open the composer.
  private func openComposer() { composer = ComposerRequest() }

  /// Resolves the router's pending request and pushes the conversation (or the detail of a memo that is not one) on History.
  private func openPendingConversation() async {
    guard let request = router.pending else { return }
    let opened = await router.resolve(
      request, isConfigured: isConfigured, local: { id in history.memos.first { $0.id == id } }, fetch: fetchMemo)
    guard let opened else { return }
    composer = nil
    selection = .history
    historyPath = [opened.memo]
    router.startVoiceReply(opened, start: startReplyByVoice)
  }

  private func sheetClosed() {
    isSheetUp = false
    openStartedConversation()
  }

  private func takeCoverClosed() {
    isTakeCoverUp = false
    openStartedConversation()
  }

  /// A call that ends opens its conversation: the push waits for the call screen to be gone.
  private func callCoverClosed() {
    isCallCoverUp = false
    openStartedConversation()
  }

  /// Pushes only once no sheet or take screen is left: SwiftUI drops the navigation title of a screen pushed while one is still
  /// closing. Whichever closes last calls this again.
  private func openStartedConversation() {
    guard !isSheetUp, !isTakeCoverUp, !take.showsFull, !isCallCoverUp, !call.showsFull, let memo = router.takeStarted()
    else { return }
    composer = nil
    whatsNew?.dismiss()
    selection = .history
    historyPath = [memo]
  }

  /// Opens the Agents tab on the ask a notification named: its card is shown in full, and the list is read again, since the ask may
  /// be newer than the last load.
  private func openPendingAsk() {
    guard let request = router.openPendingAsk(load: { if isConfigured { await agents.load() } }) else { return }
    composer = nil
    selection = .agents
    agents.expand(request.askID)
  }

  /// Nothing is running or opening: no take, no composer, no link or notification waiting for its conversation.
  private var isCalmForWhatsNew: Bool {
    !take.isActive && !take.showsFull && composer == nil && router.pending == nil && router.pendingAsk == nil
  }

  /// What the owner is looking at, for `ui.screen`: the take screen over the selected tab.
  private var visibleScreen: String {
    if take.showsFull { return "take" }
    return switch selection {
    case .history: "history"
    case .agents: "agents"
    case .settings: "settings"
    }
  }
}
