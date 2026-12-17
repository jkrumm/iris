import IrisCore
import IrisUI
import SwiftUI

/// History · Agents · Settings. Threads are not a tab: a conversation is a History row (round 2).
struct RootView: View {
  let history: HistoryModel
  /// A server URL and token are saved; without them History shows a prompt that opens Settings → Connection.
  let isConfigured: Bool
  @Bindable var take: TakeModel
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

  @State private var selection: Section
  /// Screens with their own bottom actions (a memo's detail, a thread) take the record control off the screen while shown.
  @State private var accessoryPresence = RecordAccessoryPresence()
  /// The composer the record row's Text button opens.
  @State private var composer: ComposerRequest?
  /// The screens pushed on History's stack.
  @State private var historyPath: [Memo] = []

  init(
    history: HistoryModel, isConfigured: Bool = true, take: TakeModel, stats: StatsModel, agents: AgentsModel,
    makeGallery: @escaping () -> ArtifactGalleryModel,
    makeViewer: @escaping (ArtifactItem) async -> ArtifactViewerRequest?, artifacts: ArtifactStore,
    settings: SettingsModel,
    diagnostics: DiagnosticsModel, micRules: MicRulesModel, spokenReplies: SpokenReplies,
    connectionForm: ConnectionModel? = nil, startsOnSettings: Bool = false, startsOn: Section? = nil,
    makeDetail: @escaping (Memo) -> MemoDetailModel, makeComposer: @escaping (ComposerRequest) -> ComposerModel,
    makeThread: @escaping (Memo) -> ThreadModel, router: ConversationRouter, presence: ConversationPresence,
    startReplyByVoice: @escaping (String) -> Void = { _ in }, fetchMemo: @escaping (String) async throws -> Memo,
    whatsNew: WhatsNewPresenter? = nil
  ) {
    self.history = history
    self.isConfigured = isConfigured
    self.take = take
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
  }

  var body: some View {
    TabView(selection: $selection) {
      Tab(String(localized: "History", comment: "Tab title"), systemImage: "clock", value: Section.history) {
        HistoryView(
          model: history, path: $historyPath, isConfigured: isConfigured, onConnect: { selection = .settings },
          makeDetail: makeDetail, makeThread: makeThread)
      }
      Tab(String(localized: "Agents", comment: "Tab title"), systemImage: "bubble.left.fill", value: Section.agents) {
        AgentsView(
          model: agents, isConfigured: isConfigured, makeGallery: makeGallery, makeViewer: makeViewer,
          artifacts: artifacts)
      }
      .badge(agents.openCount)
      Tab(String(localized: "Settings", comment: "Tab title"), systemImage: "gearshape", value: Section.settings) {
        SettingsView(
          model: settings, history: history, diagnostics: diagnostics, micRules: micRules,
          spokenReplies: spokenReplies, stats: stats, agents: agents, connectionForm: connectionForm)
      }
    }
    .tint(Theme.Accent.tint)
    // The record control sits above the tab bar on every screen; a running take replaces it (the banner below).
    .modifier(
      RecordRowModifier(model: take, isCovered: accessoryPresence.isHidden, onCompose: { composer = ComposerRequest() })
    )
    .sheet(item: $composer) { request in
      BuiltOnce(make: { makeComposer(request) }) { composer in
        ComposerView(model: composer, onSent: { history.insert($0) }, onQueued: { history.didQueue() })
      }
      .id(request.id)
    }
    .environment(accessoryPresence)
    .environment(router)
    .environment(presence)
    // A take continues as a compact banner under each screen's navigation bar (`takeBanner()`); tapping it brings the
    // take screen back.
    .environment(take)
    .fullScreenCover(isPresented: $take.showsFull) {
      TakeView(model: take)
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
    .modifier(WhatsNewModifier(presenter: whatsNew, isCalm: { isCalmForWhatsNew }))
    // A link, a notification or the Live Activity wants a conversation. A running take is left alone; the composer sheet goes.
    .task(id: router.pending?.id) { await openPendingConversation() }
    // A question's notification wants its card in the Agents tab.
    .task(id: router.pendingAsk?.id) { await openPendingAsk() }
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

  /// Opens the Agents tab on the ask a notification named: its card is shown in full, and the list is read again, since the ask may
  /// be newer than the last load.
  private func openPendingAsk() async {
    guard let request = router.takeAsk() else { return }
    composer = nil
    selection = .agents
    agents.expand(request.askID)
    if isConfigured { await agents.load() }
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

/// The record row (Hermes, Transcribe, Text) as the tab bar's bottom accessory. `isEnabled` (iOS 26.1) hides it while a take runs and while a screen
/// with its own bottom actions is shown (`isCovered`: hiding the tab bar does not hide the accessory, and it would sit over those
/// actions); on 26.0 it stays and is disabled while a take runs, since `canStart` is false then.
private struct RecordRowModifier: ViewModifier {
  let model: TakeModel
  let isCovered: Bool
  let onCompose: () -> Void

  func body(content: Content) -> some View {
    if #available(iOS 26.1, *) {
      content.tabViewBottomAccessory(isEnabled: !model.isActive && !isCovered) {
        RecordRow(model: model, onCompose: onCompose)
      }
    } else {
      content.tabViewBottomAccessory { RecordRow(model: model, onCompose: onCompose) }
    }
  }
}
