import AppKit
import BasaltApp
import CryptoKit
import Foundation
import IrisCapture
import IrisCore
import IrisTelemetry
import IrisUI
import Observation
import SwiftUI
import Synchronization
import os

/// The tabs of the Settings scene.
enum MacSettingsTab: Hashable {
  case connection
  case recording
  case general
}

/// The one place that decides which adapters the Mac app runs on. Launch arguments are read here, once.
///
/// - `-IrisFakeData` (screenshots, tests): the fake API client with the sample memos, an in-memory credential store (an
///   unsigned build has no Keychain, `-34018`) and a poster that records instead of notifying.
/// - Otherwise: production. The server URL and device token come from the Settings scene or the onboarding window (token in the
///   Keychain), and each connection gets its own ``ReconfigurableAPIClient``. With nothing saved the popover shows a connect
///   prompt, the onboarding window opens at launch and nothing loads.
///
/// - The capture side (Wave 18 M2): under `-IrisFakeData` a scripted ``FakeTakeEngine`` and permission, no microphone and no
///   hotkey registration; otherwise ``MacCaptureStack`` (the outbox on the Mac's audio devices, uploading over the saved
///   connection), the system microphone permission and the `KeyboardShortcuts` hotkey.
///
/// History's list and event stream run from launch, not from the first time the popover opens: a notification per finished
/// memo needs the stream while the panel is closed.
@MainActor
@Observable
final class MacCompositionRoot {
  enum Mode: Equatable {
    case fake
    case production
  }

  let mode: Mode
  /// "Launch at login" (Settings, General). Nil in the app a person runs: the package's row then takes the system's item.
  /// Fake runs, pictures and tests get one in memory, which waits for approval once switched on, and never register the app.
  let loginItem: (any LoginItem)?
  /// The popover's memo list (always unfiltered: the newest memos) of the current connection; a
  /// connection change replaces it, so nothing of the old server stays.
  private(set) var history: HistoryModel
  /// The main window's own list: the sidebar scope and the search narrow it, so it never fights the popover's. It loads and follows
  /// events only while the window is open (``windowDidAppear()``); events come over a client of its own, so the popover's
  /// stream tap counts no second `ready`.
  private(set) var windowHistory: HistoryModel
  /// The last rows of both lists, for the next start; on disk in production.
  private let historySnapshots: HistorySnapshotStore
  /// The editable connection (server URL + token).
  @ObservationIgnored private(set) lazy var connectionForm = ConnectionModel(connection: connection) { [weak self] in
    self?.connectionChanged()
  }
  /// Probes a server with the values typed in Settings, before or after saving them.
  @ObservationIgnored private(set) lazy var connectionTest = ConnectionTester { [fakeAPI] credentials in
    if let fakeAPI { return fakeAPI }
    return URLSessionAPIClient(baseURL: credentials.serverURL, bearerToken: credentials.token)
  }
  /// Bumped when the saved connection changes.
  private(set) var connectionRevision = 0
  /// The main window's sidebar selection. Choosing one narrows ``windowHistory`` to it (the search text and the switch stay); the sidebar's list
  /// can deselect, which keeps the current scope.
  var scope: MacLibraryScope? = .chats {
    didSet {
      guard let scope else {
        self.scope = oldValue
        return
      }
      defer { keepPlace() }
      if oldValue == .agents, scope != .agents { focus.ask(.list) }
      // The entry named Chats shows chats, wherever the switch was left.
      if scope == .chats, oldValue != .chats { windowHistory.select(scope: .chats) }
      var filters = windowHistory.filters
      scope.apply(to: &filters)
      guard filters != windowHistory.filters else { return }
      windowHistory.filters = filters
    }
  }
  /// The memo the main window shows in its detail column; nil until one is selected.
  var selectedMemoID: String? {
    didSet {
      focus.selectionChanged(to: selectedMemoID)
      guard oldValue != selectedMemoID else { return }
      restoredID = nil
      keepPlace()
      if selectedMemoID == nil { columns.showList() } else { columns.showDetail() }
    }
  }
  /// Where the window was left, per server: section, chat and switch, ids only. It is opened again at the next start.
  @ObservationIgnored private let places: any LastPlaceStore
  /// The chat the last run left selected, while the user has not picked one himself.
  @ObservationIgnored private var restoredID: String?
  /// The place is being put back or the old server's is being cleared: nothing is kept.
  @ObservationIgnored private var isPlacing = false
  /// Something has asked for the window (a link, a banner, New memo): a connection that only now becomes readable leaves it there.
  @ObservationIgnored private var isPlaceClaimed = false
  /// What the main window shows at its width.
  let columns: MacWindowColumns
  /// View, Bigger and Smaller.
  let textSize: MacTextSize
  /// Requests for the main window's keyboard.
  let focus = MacFocus()
  /// The main window's one player: its toolbar, its list and the Chat menu drive it.
  let windowPlayer: MacAudioPlayer
  /// Bumped by every ``show(_:)``; the always-present menu-bar label opens the main window when it changes.
  private(set) var windowRequest = 0
  /// The app was started by the user (not at login) and the main window is still to open: the menu-bar label takes it once
  /// (``takeLaunchWindow()``), because only a view can open a window.
  private(set) var launchWindowPending = false
  /// The main window is the key window. The global key continues the conversation open in it (``frontConversationThreadID``).
  var isMainWindowFront = false
  /// Links and banner clicks (``MacRouter``).
  @ObservationIgnored private(set) lazy var router = MacRouter(root: self) { [events] in
    events.route(source: $0, result: $1)
  }
  /// Bumped to open the onboarding window (the popover's connect prompt, and once at launch while nothing is saved).
  private(set) var onboardingRequest = 0
  /// Memos whose Delete is queued and has not run yet: the toolbar's Delete is off for them, and a second tap does nothing.
  private(set) var deletingIDs: Set<String> = []
  /// A Delete the user has not answered yet: the dialog of the surface that asked is up (MacMemoActions.requestDelete).
  var deleteRequest: MacDeleteRequest?
  /// Opens a scene window without activating the app; set by the menu-bar label, used by the live shots (`MacShots`).
  @ObservationIgnored var openScene: (@MainActor (MacShotScene) -> Void)?
  /// Bumped to open the Settings scene.
  private(set) var settingsRequest = 0
  /// The Settings tab that shows (the snapshot run switches it).
  var settingsTab = MacSettingsTab.connection
  /// Times the server came back after the stream had been down; an open detail reloads on each.
  private(set) var reconnects = 0
  /// A refresh the user asked for is running.
  private(set) var isRefreshing = false
  /// Whether the popover or a window is on screen: nothing is polled for a list nobody sees (tests replace it).
  @ObservationIgnored var isShowingUI: @MainActor () -> Bool = MacVisibility.isShowingUI
  private var reconnecting: Task<Void, Never>?
  /// Tells the server while this Mac is in use, so the iPhone stays quiet for replies. Production only (the fake composition has no server).
  @ObservationIgnored private(set) var presence: MacPresenceReporter?

  let notifier: MemoNotifier
  /// The speech model of the live words (Settings, Recording).
  let speechModel: MacSpeechModel
  /// The open questions and the pins (`GET /v1/asks`, `/v1/pins`), kept current by the event stream whether or not a window is open:
  /// the sidebar's count, the popover's card and the menu-bar dot read them. A connection change replaces it.
  private(set) var agents: AgentsModel
  /// Banners for the questions that open while the app runs, with the options as buttons.
  let askNotifier: MacAskNotifier
  /// Bumped to look at one ask in the Agents view (a clicked banner); `agentsFocusID` names it.
  private(set) var agentsFocusRequest = 0
  private(set) var agentsFocusID: String?
  /// The floating recording panel's state machine, and the controller that shows the panel for it.
  let recording: RecordingPanelModel
  /// The software factory: its chats, and the send of a finished transcript.
  let factory: FactorySends
  /// The memo whose "Send to a chat" asks for the chat: the window shows the picker.
  var factoryRequest: Memo?
  var factoryUnread = false
  let recordingPanel: RecordingPanelController
  /// The global key that toggles a take.
  let hotkey: any TakeHotkey
  /// The global key that opens and closes the ask panel.
  let askHotkey: any TakeHotkey
  /// Bumped when a global key changes: the keys live in `UserDefaults`, which no view observes.
  private var keyRevision = 0
  /// The ask panel, made when it is first asked for.
  @ObservationIgnored private var madeAskPanel: AskPanelController?
  /// The call, its panel and the client of its routes, made when first asked for (`MacCall.swift`).
  @ObservationIgnored var madeCall: CallModel?
  @ObservationIgnored var callPanel: CallPanelController?
  @ObservationIgnored var madeCallClient: ReconfigurableAPIClient?
  /// The microphone's permission, the one a take asks too.
  let recordingPermission: any MicrophonePermission
  @ObservationIgnored private var services: MacServices?
  /// The stalled-upload panel: the outbox's queue, Retry now and Discard.
  let outbox: MacOutboxModel
  /// The device log (`service.name=iris-macos`) and the Mac's own records on it.
  let log: DeviceLog
  /// Held for the life of the app: the system hands it crash and hang diagnostics.
  @ObservationIgnored private var metricKit: MetricKitRelay?
  /// "Check for Updates…" and Sparkle's schedule. Nil unless the launch passed an engine (`IrisMacApp` does, outside `-IrisFakeData`),
  /// so fake runs, snapshots and tests never start an updater.
  let updater: Updater?
  /// The What's new window after an update (fake runs and tests: never).
  let whatsNew: WhatsNewPresenter
  private let events: MacEvents
  /// The server key of the saved connection, read by every ``HistoryModel`` the root makes: after a connection change the old model
  /// sees a different key and drops its stale answers, and a memo created on another server is not inserted (TDD §5).
  private let serverBox: ServerKeyBox
  /// The scripted engine behind ``Mode/fake``; the snapshot run feeds its levels.
  let fakeTake: FakeTakeEngine?
  /// Production only: the outbox the takes go through, and the client its uploader talks to.
  private let capture: MacCaptureStack?
  /// The outbox a typed memo goes through: the takes' own in production, one on the fake API (and fake pipeline) under
  /// `-IrisFakeData`.
  let textOutbox: OutboxService
  /// The model presets of the connected server, behind the chip of the recording panel and the composers.
  let presets: PresetStore
  /// The memos that outbox created on the server, the source of what History is told at once.
  private let createdLog: CreatedMemoLog
  /// The decoded Mermaid images of every reply on screen, shared by the conversation views.
  let replyImages: ReplyImageStore
  let artifacts: ArtifactStore
  /// One composer per server and conversation (empty key: the New memo page), so what was typed, and a send that is out, stay
  /// with their server through a new token, a switch and the way back.
  @ObservationIgnored private var composers: [ComposerKey: ComposerModel] = [:]
  /// What was typed and not sent, over a restart and an update.
  private let drafts: DraftStore
  /// The composer whose memo went to the outbox instead of the server: its bar says so for a few seconds.
  private(set) var queuedNote: ObjectIdentifier?
  @ObservationIgnored private var queuedTimer: Task<Void, Never>?
  /// The row Copy that is reading its transcript (``copyTranscript(of:to:)``).
  @ObservationIgnored private var copying: Task<Bool, Never>?
  /// How long the "Queued" note stays.
  @ObservationIgnored var queuedNoteDuration = Duration.seconds(4)
  private var hotkeyListening: Task<Void, Never>?
  private var askHotkeyListening: Task<Void, Never>?
  @ObservationIgnored private var launchObserver: (any NSObjectProtocol)?
  private var createdListening: Task<Void, Never>?
  private var outboxObserving: Task<Void, Never>?
  /// Signals each `ready` of the current connection's event stream (see ``StreamTappingClient``).
  private var streamReady: AsyncStream<Void>
  /// Every memo state the current connection's event stream reports, in order (see ``StreamTappingClient``).
  private var memoStates: AsyncStream<MemoEvent>
  /// The client of the current connection. Each connection gets its own, so a task that started on the old server can never
  /// reach the new one.
  private(set) var api: any APIClient
  /// Answers to a reply's question the server has not confirmed; on disk in production, so a relaunch keeps them.
  private let askAnswers: any PendingAskAnswerStore
  /// The saved connection, read at start and held: nothing here reads the Keychain per access.
  let connection: ConnectionState
  /// The Keychain could not be read at start, so the history snapshots were made without knowing their server.
  private var isSnapshotServerUnknown = false
  /// The fake server behind ``Mode/fake``; tests push events through it.
  let fakeAPI: FakeAPIClient?
  private let sampleNow: Date
  /// What ``windowHistory`` talks to: the connection's client without the stream tap (its events come mirrored, below).
  private var baseAPI: any APIClient
  /// Every event of the current connection's one stream, mirrored for the main window's list.
  private var windowEvents: AsyncStream<ServerEvent>
  /// The detail pane's model (see ``detailModel(for:)``).
  @ObservationIgnored private var detailCache: MacMemoDetailModel?
  /// The ask panel's answer: the memo its question just created, followed live. Nil until a question is asked.
  private(set) var quickAnswer: MacMemoDetailModel?
  @ObservationIgnored private var quickAnswerFollowing: Task<Void, Never>?
  /// The main window is on screen: its list takes the mirrored events.
  private(set) var isWindowOpen = false
  /// The window appeared before its width was known.
  @ObservationIgnored private var opensWithKeyboard = false
  private var following: Task<Void, Never>?
  /// The last queued action per memo; the next one waits for it.
  private var queues: [String: (token: UUID, task: Task<Void, Never>)] = [:]
  private var clickHandler: NotificationClickHandler?

  init(
    // swiftlint:disable:previous function_body_length - one sequence, a split for the number alone hides it
    arguments: [String] = ProcessInfo.processInfo.arguments,
    credentials: (any CredentialStore)? = nil,
    poster: (any NotificationPoster)? = nil,
    askPoster: (any AskNotificationPoster)? = nil,
    takeEngine: (any TakeEngine)? = nil,
    permission: (any MicrophonePermission)? = nil,
    hotkey: (any TakeHotkey)? = nil,
    askHotkey: (any TakeHotkey)? = nil,
    log deviceLog: DeviceLog? = nil,
    updateEngine: (any UpdateEngine)? = nil,
    historySnapshots: HistorySnapshotStore? = nil,
    drafts: DraftStore? = nil,
    places: (any LastPlaceStore)? = nil,
    whatsNew: WhatsNewPresenter? = nil,
    loginItem: (any LoginItem)? = nil
  ) {
    updater = updateEngine.map(Updater.init(engine:))
    columns = MacWindowColumns(defaults: arguments.contains(Self.fakeDataArgument) ? nil : .standard)
    textSize = MacTextSize(defaults: arguments.contains(Self.fakeDataArgument) ? nil : .standard)
    // A demo run (`-IrisDemoServer`, `DemoConnection`) is the production composition on a connection held in memory.
    let demoStore = DemoConnection.store(arguments: arguments)
    let isSample = arguments.contains(Self.fakeDataArgument) || demoStore != nil
    self.whatsNew = whatsNew ?? (isSample ? .inactive : .production())
    // A caller with its own credential store is a test: it keeps nothing in the real defaults either.
    let keepsNothing = isSample || credentials != nil
    self.places = places ?? (keepsNothing ? InMemoryLastPlaceStore() : UserDefaultsLastPlaceStore())
    if let loginItem {
      self.loginItem = loginItem
    } else if keepsNothing {
      self.loginItem = InMemoryLoginItem(registered: .requiresApproval)
    } else {
      self.loginItem = nil
    }
    // Only the app a person runs takes the media keys.
    windowPlayer = MacAudioPlayer(nowPlaying: keepsNothing ? FakeMacNowPlaying() : SystemMacNowPlaying())
    sampleNow = SampleData.now(arguments: arguments)
    let client: any APIClient
    let isFakeLaunch = arguments.contains(Self.fakeDataArgument)
    let store = credentials ?? demoStore ?? (isFakeLaunch ? InMemoryCredentialStore() : KeychainCredentialStore())
    speechModel = MacSpeechModel(status: isFakeLaunch ? FakeSpeechModelStatus() : SystemSpeechModelStatus())
    let connection = ConnectionState(store: store)
    self.connection = connection
    let saved = connection.credentials
    log =
      deviceLog
      ?? MacTelemetry.makeDeviceLog(fake: isFakeLaunch, credentials: store, server: saved?.serverURL)
    events = MacEvents(log: log)
    self.drafts = drafts ?? Self.makeDrafts(fake: isFakeLaunch, log: log)
    // An island that is empty or never reported is a device event, so the next report of "nothing shows" has a record.
    ArtifactIslandLedger.onProblem = { [events] status, problem in events.artifactIsland(status, problem: problem) }
    let serverBox = ServerKeyBox(saved?.serverKey)
    self.serverBox = serverBox
    if isFakeLaunch {
      let launched = Date()
      let pinned = sampleNow
      let fake = FakeAPIClient(now: { pinned.addingTimeInterval(Date().timeIntervalSince(launched)) })
      mode = .fake
      client = fake
      fakeAPI = fake
      askAnswers = InMemoryPendingAskAnswerStore()
      capture = nil
      // A typed memo goes create -> acted -> notified with the fake reply, through an outbox of its own (no microphone, no disk).
      let fakeCreated = CreatedMemoLog()
      createdLog = fakeCreated
      textOutbox = Self.fakeOutbox(
        client: fake, created: fakeCreated, log: log, step: Self.fakePipelineStep(arguments))
      replyImages = ReplyImageStore(
        loader: MediaAssetLoader(source: { FakeMediaSource() }, downloader: .shared))
      artifacts = ArtifactStore(
        loader: MediaAssetLoader(source: { FakeMediaSource() }, downloader: .shared))
    } else {
      let reconfigurable = ReconfigurableAPIClient(credentials: saved)
      mode = .production
      client = reconfigurable
      fakeAPI = nil
      askAnswers = ServerBoundAskAnswerStore(
        FilePendingAskAnswerStore(
          url: URL.applicationSupportDirectory.appending(path: "Iris/ask-answers.json", directoryHint: .notDirectory),
          onProblem: { [log] in log.storeProblem($0, $1) }),
        serverKey: { [latest = connection.latest] in latest.credentials?.serverKey })
      let stack = MacCaptureStack.production(credentials: saved, log: log)
      capture = stack
      createdLog = stack.created
      textOutbox = stack.service
      replyImages = ReplyImageStore(
        loader: MediaAssetLoader(
          source: {
            guard let saved = connection.credentials else { return UnavailableMediaSource() }
            return AuthenticatedMediaSource(baseURL: saved.serverURL, bearerToken: saved.token)
          }, downloader: .shared))
      artifacts = ArtifactStore(
        loader: MediaAssetLoader(
          source: {
            guard let saved = connection.credentials else { return UnavailableMediaSource() }
            return AuthenticatedMediaSource(baseURL: saved.serverURL, bearerToken: saved.token)
          }, downloader: .shared))
    }
    presets = PresetStore(client: client, cache: isFakeLaunch ? InMemoryPresetCache() : UserDefaultsPresetCache())
    let registering = MacRegisteringClient(base: client)
    let tap = TappedConnection(base: registering)
    streamReady = tap.ready
    memoStates = tap.states
    windowEvents = tap.events
    let tapped = tap.client
    api = tapped
    baseAPI = registering
    let support = URL.applicationSupportDirectory.appending(path: "Iris", directoryHint: .isDirectory)
    let snapshots =
      historySnapshots
      ?? HistorySnapshotStore(folder: mode == .production ? support : nil, server: serverBox.value)
    self.historySnapshots = snapshots
    isSnapshotServerUnknown = connection.isUnreadable
    history = Self.makeHistory(client: tapped, mode: mode, serverBox: serverBox, snapshots: snapshots)
    windowHistory = Self.makeHistory(
      client: registering, mode: mode, serverBox: serverBox, snapshots: snapshots, view: .chats)
    agents = Self.makeAgents(client: registering, answers: askAnswers, mode: mode, serverBox: serverBox)
    let isFake = mode == .fake
    notifier = MemoNotifier(
      poster: poster ?? (isFake ? RecordingNotificationPoster() : UserNotificationPoster()),
      connectionID: Self.connectionID(for: isFake ? nil : saved), lookup: { _ in nil })
    askNotifier = MacAskNotifier(
      poster: askPoster ?? (isFake ? RecordingAskNotificationPoster() : UserAskNotificationPoster()),
      connectionID: Self.connectionID(for: isFake ? nil : saved))
    let engine: any TakeEngine = takeEngine ?? capture?.engine ?? FakeTakeEngine()
    fakeTake = engine as? FakeTakeEngine
    factory = Self.makeFactory(connection: connection.latest, fake: fakeAPI)
    let microphone: any MicrophonePermission =
      permission ?? (isFake ? FakeMicrophonePermission() : SystemMicrophonePermission())
    recordingPermission = microphone
    recording = RecordingPanelModel(
      engine: engine, permission: microphone,
      isConfigured: { isFake || connection.credentials != nil }, isUnreadable: { connection.isUnreadable },
      presets: presets, preview: capture?.preview ?? fakeTake?.previewSource, log: log)
    let takeHotkey: any TakeHotkey = hotkey ?? (isFake ? FakeTakeHotkey() : KeyboardShortcutsHotkey())
    recordingPanel = RecordingPanelController(model: recording, shortcut: { takeHotkey.shortcutDescription })
    let queue: any QueuedItemSource
    if let capture {
      queue = capture.service
    } else {
      queue = ScriptedQueue(arguments.contains(Self.stalledArgument) ? ScriptedQueue.stalledSample : [])
    }
    outbox = MacOutboxModel(source: queue)
    self.hotkey = takeHotkey
    self.askHotkey =
      askHotkey ?? (isFake ? FakeTakeHotkey(shortcut: "⌃⌥I") : KeyboardShortcutsHotkey(name: .askIris))
    // Always fetched: the list's copy can be stale, and a failed refresh must not announce a memo that is still running.
    notifier.lookup = { [weak self] id in try? await self?.api.memo(id: id).memo }
    // The catch-up reads the newest memos with no filter: History's filters decide what its list shows, not what is announced.
    notifier.isOnScreen = { [weak self] memo in self?.isShowing(thread: memo.threadId) ?? false }
    notifier.isAnswerOnScreen = { [weak self] memo in self?.madeAskPanel?.isShowing(memoID: memo.id) ?? false }
    notifier.fetchRecent = { [weak self] limit in
      guard let page = try? await self?.api.listMemos(ListMemosQuery(limit: limit)) else { return nil }
      return page.items
    }
    wireCreatedMemos()
    wireTelemetry()
    keepDraftsOverQuit()
    dropDraftsOfDeleted()
    keepPlaceOfSwitch()
    restorePlace()
    // Made now, so no view's body makes it, and a take refuses from the start while a call runs.
    _ = call
  }

  // MARK: Last place

  /// The server the place is kept for; nil without a connection, and then nothing is kept or opened. The fake server has none saved.
  private var placeServer: String? { serverBox.value ?? (mode == .fake ? "fake" : nil) }

  private func keepPlace() {
    guard !isPlacing, let server = placeServer, let scope else { return }
    places.save(
      LastPlace(
        section: scope.storedName, conversationID: selectedMemoID, listScope: windowHistory.filters.scope,
        savedAt: Date()), server: server)
  }

  /// The switch above the window's list is the list model's: it says when it turns. Each connection's model is wired anew.
  private func keepPlaceOfSwitch() {
    windowHistory.onScopeSelected = { [weak self] in self?.keepPlace() }
  }

  /// Opens this server's place, however old: section first, then the switch, then the chat. Whether the chat still exists
  /// is asked once the server answers (``dropRestoredIfGone()``); until then its pane says how the load went.
  private func restorePlace() {
    guard let server = placeServer, let place = places.load(server: server) else { return }
    isPlacing = true
    defer { isPlacing = false }
    scope = MacLibraryScope(storedName: place.section)
    if let view = place.listScope { windowHistory.select(scope: view) }
    selectedMemoID = place.conversationID
    restoredID = place.conversationID
  }

  /// A restored chat the server knows as deleted, or not at all, gives way to the list of its section. Without an answer it stays.
  private func dropRestoredIfGone() async {
    guard let id = restoredID else { return }
    let revision = connectionRevision
    let gone = await LastPlaceRestore.isGone(id, fetch: { [self] in try await fetchMemo(id: $0) })
    guard gone, revision == connectionRevision, restoredID == id else { return }
    selectedMemoID = nil
  }

  private static func makeDrafts(fake: Bool, log: DeviceLog) -> DraftStore {
    guard !fake else { return DraftStore() }
    return DraftStore(
      url: URL.applicationSupportDirectory.appending(path: "Iris/drafts.json", directoryHint: .notDirectory),
      onProblem: { log.storeProblem($0, $1) })
  }

  /// A deleted conversation's draft goes with it, once the server confirms. Each connection's lists are wired anew.
  private func dropDraftsOfDeleted() {
    let server = serverBox.value
    for model in [history, windowHistory] {
      model.onDeleted = { [drafts] memo, scope in
        drafts.remove(deleted: memo, scope: scope, server: server)
      }
    }
  }

  /// The store writes shortly after the last change: a quit, or the relaunch of an update, writes at once.
  private func keepDraftsOverQuit() {
    // swiftlint:disable:next discarded_notification_center_observer - observes as long as the app runs, never removed
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main)
    { [drafts] _ in
      MainActor.assumeIsolated { drafts.flush() }
    }
    updater?.beforeRelaunch = { [drafts] in drafts.flush() }
  }

  /// The Mac's take, panel, banners and queue actions on the device log. Every record is an enum or a count: nothing a person
  /// said, nothing a server answered, no token, URL or device id.
  private func wireTelemetry() {
    let log = log
    let events = events
    recording.onCommand = { log.commandSource = $0 }
    recording.receiverFor = { [factory] in factory.offersChats ? $0?.receiver : nil }
    recording.onFactoryTake = { [factory] id, receiver in
      guard let receiver else {
        factory.pickerMemoID = id
        return nil
      }
      return await factory.name(of: receiver)
    }
    recording.onDiscard = { [factory] in factory.forget(memoID: $0) }
    recording.onPhaseChange = { events.panel(phase: $0.telemetryName, failure: $0.telemetryFailure) }
    notifier.report = { event in
      switch event {
      case .posted(let id, let kind): events.notification("posted", memoID: id, kind: kind.telemetryName)
      case .withdrawn(let id, let kind): events.notification("withdrawn", memoID: id, kind: kind.telemetryName)
      case .caughtUp(let announced, let seen):
        events.notification("catchup", memoID: nil, kind: nil, count: announced, seen: seen)
      }
    }
    outbox.report = { action, item, ok in
      events.outboxAction(action, memoID: item.id, kind: item.kind.telemetryName, ok: ok)
    }
  }

  /// Starts the relay (production only: the fake composition keeps its records in memory) and records the launch.
  func startTelemetry() {
    log.commandSource = "panel"
    events.lifecycle(.launch)
    guard mode == .production else { return }
    log.start()
    // Never `MetricKitRelay.shared`: it logs through `DeviceLog.shared`, an `iris-ios` log this app never flushes.
    let metricKit = MetricKitRelay(log: log)
    metricKit.start()
    self.metricKit = metricKit
    // Delivered on the main queue, so the main actor is where this runs.
    // swiftlint:disable:next discarded_notification_center_observer - observes as long as the app runs, never removed
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main)
    { [events] _ in
      MainActor.assumeIsolated { events.lifecycle(.quit) }
    }
  }

  /// `view`: where the model's switch starts. The popover's list shows everything, the window's starts on the chats.
  private static func makeHistory(
    client: any APIClient, mode: Mode, serverBox: ServerKeyBox, snapshots: HistorySnapshotStore,
    view: HistoryScope = .all
  ) -> HistoryModel {
    // The key is given explicitly: the client is wrapped (`StreamTappingClient`), so the model cannot read it from the client.
    let serverKey: () -> String? = { serverBox.value }
    let scopeStore = InMemoryHistoryScopeStore(view)
    return mode == .fake
      ? HistoryModel(client: client, serverKey: serverKey, scopeStore: scopeStore, snapshots: snapshots)
      : HistoryModel(
        client: client, hiddenStore: UserDefaultsHiddenMemoStore(), serverKey: serverKey, scopeStore: scopeStore,
        snapshots: snapshots)
  }

  private static func makeAgents(
    client: any APIClient, answers: any PendingAskAnswerStore, mode: Mode, serverBox: ServerKeyBox
  ) -> AgentsModel {
    guard mode == .production else { return AgentsModel(client: client, answers: answers, server: serverBox.value) }
    let support = URL.applicationSupportDirectory.appending(path: "Iris", directoryHint: .isDirectory)
    return AgentsModel(
      client: client, answers: answers, snapshots: AgentsSnapshotStore(url: support.appending(path: "agents.json")),
      hiddenStore: UserDefaultsHiddenMemoStore(key: UserDefaultsHiddenMemoStore.pinsKey), server: serverBox.value)
  }

  /// What the outbox tells History, in the order it happened.
  private enum CreatedChange: Sendable {
    /// `origin` is the server key the memo was created on (nil: the item was bound to none).
    case created(Memo, origin: String?)
    /// A cancelled take: its memo is dropped and stays out of the list until its server `DELETE` settles.
    case hide(String)
    case unhide(String)
  }

  /// A memo the outbox created on the server shows in History at once, before the event stream has told the list; a cancelled
  /// take's memo goes from it at once and stays out until the server `DELETE` has settled (the iPhone's hide/settle lifecycle).
  /// One stream, one consumer: a discard and its delete settling reach History in the order they happened.
  private func wireCreatedMemos() {
    let created = createdLog
    let (changes, changed) = AsyncStream.makeStream(of: CreatedChange.self)
    // Owned by the root, which lives as long as the app. Reads `history` per change: the model of the current connection.
    createdListening = Task { [weak self] in
      for await change in changes {
        // Both lists: the popover's and the main window's.
        guard let lists = self.map({ [$0.history, $0.windowHistory] }) else { return }
        for history in lists {
          switch change {
          case .created(let memo, let origin): history.insert(memo, origin: origin)
          case .hide(let id): history.hide(id)
          case .unhide(let id): history.unhide(id)
          }
        }
      }
    }
    Task {
      await created.setServerHandler { changed.yield(.created($0, origin: $1)) }
      await created.setForgottenHandler { changed.yield(.hide($0)) }
      await created.setSettledHandler { changed.yield(.unhide($0)) }
    }
  }

  /// Starts listening to the global keys: one toggles a take, the other the ask panel. Called once at launch.
  func installHotkey() {
    guard hotkeyListening == nil else { return }
    let presses = hotkey.presses
    // Owned by the root, which lives as long as the app.
    hotkeyListening = Task { [weak self] in
      for await _ in presses {
        self?.events.hotkey()
        let threadID = self?.frontConversationThreadID
        self?.recording.toggle(threadID: threadID, receiver: self?.voiceReceiver(in: threadID))
      }
    }
    let askPresses = askHotkey.presses
    askHotkeyListening = Task { [weak self] in
      for await _ in askPresses { self?.askPanel.toggle() }
    }
  }

  /// Registers the Services menu's provider. At launch, before the first event, so a call that starts the app is served.
  func installServices() {
    let provider = services ?? MacServices(root: self)
    services = provider
    NSApplication.shared.servicesProvider = provider
  }

  /// The floating panel that asks Hermes from any app.
  var askPanel: AskPanelController {
    if let madeAskPanel { return madeAskPanel }
    let made = AskPanelController(root: self)
    madeAskPanel = made
    return made
  }

  /// The popover's Ask Iris line: the popover goes and the panel opens.
  func askFromMenu(closing menu: NSWindow?) {
    if let menu { MacMenuPopover.close(menu) }
    askPanel.open()
  }

  /// A key was recorded or cleared in Settings: what shows a key reads it again.
  func keysChanged() { keyRevision += 1 }

  /// The ask panel's key as the system writes it; nil when none is set.
  var askKeyDescription: String? {
    _ = keyRevision
    return askHotkey.shortcutDescription
  }

  /// The key a menu entry shows: the command's own, and for Ask Iris the recorded global key.
  func menuShortcut(for command: MacCommand) -> KeyboardShortcut? {
    guard command == .askIris else { return command.key?.shortcut }
    _ = keyRevision
    return askHotkey.menuShortcut
  }

  /// The device log's record of the ask panel opening or closing.
  func logAskPanel(_ action: String) {
    events.window("ask", action: action)
  }

  /// The generation is read now, not when the task runs: an event of the old server that only gets to run after a switch is dropped.
  private func announce(_ id: String, with notifier: MemoNotifier) {
    let generation = notifier.generation
    Task { await notifier.memoDone(id: id, generation: generation) }
  }

  /// Runs a row action of the list on the model it was made for, and drops it when the connection has changed since: it must
  /// never act on the new server.
  ///
  /// Actions on one memo (`memoID`) run one after the other in the order they were made, so the last tap is the last request the
  /// server sees; a later action looks the memo up again when it runs (see ``MacMemoRow``), it does not act on a copy from tap time.
  func perform(
    on model: HistoryModel, memoID: String? = nil, _ action: @escaping @MainActor (HistoryModel) async -> Void
  ) {
    let revision = connectionRevision
    let previous = memoID.flatMap { queues[$0]?.task }
    let token = UUID()
    let task = Task { [weak self] in
      await previous?.value
      guard let self, revision == connectionRevision, model === history || model === windowHistory else { return }
      await action(model)
      if let memoID, queues[memoID]?.token == token { queues[memoID] = nil }
    }
    if let memoID { queues[memoID] = (token, task) }
  }

  /// The id banners carry for a saved connection: a digest of the server URL and the token, so it is the same after a restart,
  /// and a new server or a new token gives a new one. Not reversible; nothing but the app reads it.
  static func connectionID(for credentials: ConnectionCredentials?) -> String {
    guard let credentials else { return "none" }
    let digest = SHA256.hash(data: Data("\(credentials.serverURL.absoluteString)\n\(credentials.token)".utf8))
    return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  static let fakeDataArgument = "-IrisFakeData"
  /// Fakes: the outbox panel starts with a stalled upload, a waiting one and a queued removal (screenshots).
  static let stalledArgument = "-IrisMacStalled"
  /// Opens the popover as a regular window at launch, because a menu-bar popover cannot be opened without a click
  /// (screenshots).
  static let panelWindowArgument = "-IrisMacPanelWindow"

  /// A server URL and token are saved (always true on fakes).
  var isConfigured: Bool { mode == .fake || connection.credentials != nil }

  /// The saved connection could not be read: neither set up nor not set up, shown as an error with Try Again.
  var isKeychainUnreadable: Bool { connection.isUnreadable }

  /// Reads an unreadable Keychain again (Try Again, app activation, wake). The first read that works connects, once.
  func retryConnection() {
    guard connection.isUnreadable else { return }
    connectionForm.retry()
  }

  /// Starts following the server: the list and its event stream. Called once at launch
  /// and again on each connection change.
  /// Each call takes the latest read of the saved connection, so a changed server is asked at once.
  private static func makeFactory(connection: LatestConnection, fake: FakeAPIClient?) -> FactorySends {
    let address = FactoryAddress()
    let client: @Sendable () -> URLSessionAPIClient? = {
      connection.credentials.map { URLSessionAPIClient(baseURL: $0.serverURL, bearerToken: $0.token) }
    }
    // The fake's answer stays in memory: a fake launch must not write the app's remembered capability.
    var fakeOffersChats = false
    return FactorySends(
      address: {
        if let fake {
          let answer = try? await fake.capabilities()
          fakeOffersChats = answer?.chats == true
          return answer?.factory.flatMap(URL.init(string:))
        }
        return await address.resolve {
          guard let server = client() else { throw APIError.unauthorized }
          return try await server.capabilities()
        }
      },
      offersChats: { fake == nil ? address.offersChats : fakeOffersChats })
  }

  /// Fetches the factory's address, and sends what the queue of an earlier version still held.
  func refreshFactory() {
    Task {
      await factory.refreshAddress()
      guard mode == .production else { return }
      await factory.sendLeftovers(memo: { [api] in try await api.memo(id: $0).memo })
    }
  }

  /// A transcript recorded for a chat no address named has its words: the window opens it and asks for the chat.
  private func askChat(for id: String) async {
    guard factory.pickerMemoID == id, let memo = try? await fetchMemo(id: id), memo.transcript != nil,
      factory.pickerMemoID == id
    else { return }
    factory.pickerMemoID = nil
    show(id, source: "link")
    factoryRequest = memo
  }

  func begin() {
    windowPlayer.headline = { [weak self] in self?.chatHeadline(of: $0) ?? "" }
    refreshFactory()
    // The queue is followed for the life of the app: a take made before any connection was saved can be waiting in it.
    if outboxObserving == nil { outboxObserving = Task { [outbox] in await outbox.observe() } }
    following?.cancel()
    following = Task { [weak self] in await self?.follow() }
  }

  /// Fakes: seeds the sample memos. Then, when there is a connection: loads the list and follows `/v1/events` until cancelled.
  /// The notification prompt is shown on the side: an unanswered prompt never holds History or the stream back.
  private func follow() async {
    if let fakeAPI {
      // `-IrisPresets`: the fake server offers the sample presets, so the chip shows (off otherwise).
      if ProcessInfo.processInfo.arguments.contains("-IrisPresets") { await fakeAPI.setPresets(SampleData.presets) }
      await SampleData.seed(fakeAPI, now: sampleNow)
    }
    guard isConfigured else { return }
    // Off to the side: the chip works on the cached presets meanwhile, and a failed fetch keeps them.
    Task { await presets.refresh() }
    Task { await call.refreshOffer() }
    let lists = [history, windowHistory]
    // Opens the outbox and sends what an earlier run left in it (a take made offline, or cut short by a quit). Then the hidden
    // ids of discarded takes whose server `DELETE` is no longer queued are let go (an outbox that cannot be opened says nothing).
    Task {
      await capture?.service.resume()
      if let pending = await capture?.service.pendingDeletionIDs() {
        for list in lists { list.reconcileHidden(pendingDeletions: pending) }
      }
    }
    notifier.requestPermissionIfNeeded()
    // Banners left by an earlier run or an earlier server do not name this one's memos.
    notifier.withdrawForeignBanners()
    // The stream does not wait for the first list request: a slow or hung list must not keep the notifications away. The stream's
    // `ready` event reloads the list on its own.
    async let list: Void = history.load(joins: true)
    async let events: Void = history.observeEvents()
    async let returns: Void = countReturns(of: streamReady)
    async let states: Void = followStates(of: memoStates)
    async let window: Void = followWindow(of: windowEvents)
    async let polling: Void = pollWhileDown(history.feed)
    async let questions: Void = loadAgents(joins: true)
    _ = await (list, events, returns, states, window, polling, questions)
  }

  // MARK: Staying current

  private func pollWhileDown(_ feed: LiveFeed) async {
    await feed.pollWhileDown(
      isVisible: { [weak self] in self?.isShowingUI() ?? false }, poll: { [weak self] in await self?.pollLists() })
  }

  /// The first page of both lists again, in the background, while the event stream is down.
  func pollLists() async {
    await history.load(quiet: true, joins: true)
    if isWindowOpen { await windowHistory.load(quiet: true, joins: true) }
  }

  /// The refresh button and Command-R: the lists, the open conversation and the ask panel's answer are read again, and a
  /// stream that is down reconnects at once. The selection, the scroll position and every draft stay.
  func refresh() async {
    guard !isRefreshing, isConfigured else { return }
    isRefreshing = true
    defer { isRefreshing = false }
    if !history.feed.isLive { history.feed.reconnect() }
    await history.load()
    if isWindowOpen {
      await windowHistory.load()
      if let open = detailCache, open.memoID == selectedMemoID { await open.load() }
    }
    await quickAnswer?.load()
  }

  /// Production: starts reporting presence (see `MacPresenceReporter`). It reads the Settings switch on every look.
  func installPresence() {
    guard mode == .production, presence == nil else { return }
    let events = events
    let reporter = MacPresenceReporter(
      client: { [weak self] in self?.isConfigured == true ? self?.baseAPI : nil },
      report: { action, ok, error in events.presence(action, ok: ok, error: error) })
    presence = reporter
    reporter.start()
  }

  /// Production: wake from sleep, a network change and the app coming to the front reconnect the stream at once, and read
  /// an unreadable Keychain again.
  func installReconnectTriggers() {
    guard mode == .production, reconnecting == nil else { return }
    let triggers = ReconnectTriggers.stream(
      notifications: [
        (NotificationCenter.default, NSApplication.didBecomeActiveNotification),
        (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
      ], paths: ReconnectTriggers.systemPaths())
    // Owned by the root, which lives as long as the app. Reads `history` per trigger: the model of the current connection.
    reconnecting = Task { [weak self] in
      for await _ in triggers {
        self?.retryConnection()
        self?.history.feed.reconnect()
        await self?.call.refreshOffer()
      }
    }
  }

  /// Production: the lists' last rows are written when the app leaves the front, not only after the store's delay.
  func installSnapshotFlush() {
    guard mode == .production else { return }
    // swiftlint:disable:next discarded_notification_center_observer - observes as long as the app runs, never removed
    NotificationCenter.default.addObserver(
      forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
    ) { [historySnapshots] _ in
      Task { await historySnapshots.flush() }
    }
  }

  /// Every `ready` of the event stream after the first is the server coming back; an open detail reloads on it, and the
  /// notifier catches up on what finished while the stream was down (the first `ready` of a connection is its baseline).
  private func countReturns(of ready: AsyncStream<Void>) async {
    for await _ in ready {
      guard !Task.isCancelled else { return }
      reconnects += 1
      Task { await dropRestoredIfGone() }
      Task { await call.refreshOffer() }
      // Items that waited out a backoff go now: the server being back is the moment they can succeed.
      Task { [textOutbox] in await textOutbox.resume() }
      // An answer kept while the server was away goes out on every connect, whether or not its conversation is open.
      Task { [api, askAnswers] in _ = await AskAnswerDelivery.flush(api: api, store: askAnswers) }
      let generation = notifier.generation
      // One catch-up per `ready`, on its own task: it fetches and may post, and must not hold the next `ready` back. The list
      // reloads on the same `ready`: when that load is unfiltered the catch-up reads its page instead of asking again.
      let list = history
      let loads = list.loadsFinished
      Task { [notifier] in
        await notifier.catchUp(generation: generation, shared: { await list.firstPage(after: loads) })
      }
    }
  }

  /// The states the stream reports, in order: a memo that reached a kind of banner it was not announced as is delivered.
  /// Noting a state is synchronous, so a later event can never be overtaken by an earlier one.
  private func followStates(of states: AsyncStream<MemoEvent>) async {
    for await event in states {
      guard !Task.isCancelled else { return }
      if notifier.noteState(of: event) { announce(event.id, with: notifier) }
      if event.id == factory.pickerMemoID { Task { await askChat(for: event.id) } }
    }
  }

  /// Installs the click handler that opens a memo from its notification banner. Production only: the fake never posts.
  func installNotificationClicks() {
    guard mode == .production, clickHandler == nil else { return }
    let handler = NotificationClickHandler(
      open: { [weak self] id, connection in self?.openFromNotification(id, connection: connection) },
      ask: { [weak self] id, connection, response in
        self?.answerFromNotification(askID: id, connection: connection, response: response)
      })
    handler.install()
    clickHandler = handler
  }

  /// A clicked banner: opens the memo unless the banner is of another connection (posted before a server switch).
  func openFromNotification(_ id: String, connection: String) {
    guard connection == notifier.connectionID else { return }
    router.open(.conversation(ConversationLink(memoID: id)), source: "notification")
  }

  /// Puts the keyboard into the field of what the window shows: the open conversation's reply or the New memo page's.
  func focusComposer() {
    columns.showDetail()
    focus.ask(.composer, memoID: selectedMemoID)
  }

  /// The main window came up: the New memo page starts in its field, else the list has the keyboard, as it has in a window that shows
  /// one of the two. A request made before (New memo, a banner) stands.
  func focusOnOpen() {
    guard focus.pending == nil else { return }
    if selectedMemoID == nil, columns.layout.form != .single { focusComposer() } else { focus.ask(.list) }
  }

  /// The main window appeared. Who gets its keyboard depends on its width, which may not be known yet.
  func windowAsksForKeyboard() {
    if columns.isMeasured { focusOnOpen() } else { opensWithKeyboard = true }
  }

  func windowResized(to layout: MacWindowLayout) {
    let keepsDetail = selectedMemoID != nil || focus.isComposing || focus.pending?.target == .composer
    columns.resized(to: layout, keepsDetail: keepsDetail)
    guard opensWithKeyboard else { return }
    opensWithKeyboard = false
    focusOnOpen()
  }

  /// `app.first_rows`: the window's list showed its first rows.
  func noteFirstRows(fromDisk: Bool) {
    guard let attributes = LaunchTiming.shared.firstRows(fromDisk: fromDisk) else { return }
    events.firstRows(attributes)
  }

  /// A chat (or the New memo page) stands where the list was, in a window that shows one of the two.
  var canGoBackToChats: Bool {
    columns.layout.content(isAgents: scope == .agents, detailInFront: columns.isDetailInFront) == .detail
  }

  /// The list again; the chat stays selected.
  func backToChats() {
    columns.showList()
    focus.ask(.list)
  }

  /// A row of the list was clicked while the window shows the list alone.
  func openInList(_ rowID: String) {
    claimPlace()
    selectedMemoID = rowID
    columns.showDetail()
  }

  /// An entry of the sidebar was chosen.
  func choose(_ scope: MacLibraryScope) {
    self.scope = scope
    columns.showList()
    guard columns.isSidebarOver else { return }
    columns.closeSidebar()
    if scope != .agents { focus.ask(.list) }
  }

  func toggleSidebar() {
    let wasOver = columns.isSidebarOver
    columns.toggleSidebar()
    guard !columns.isSidebarOver else { return }
    if !wasOver || scope == .agents {
      focus.returnToList()
    } else if canGoBackToChats {
      focusComposer()
    } else {
      focus.ask(.list)
    }
  }

  /// Escape in the field: the list takes the keyboard. On the New memo page with an empty list the field keeps it.
  func leaveComposer() {
    if selectedMemoID == nil, windowHistory.memos.isEmpty { return }
    backToChats()
  }

  /// The server's copy of a memo.
  func fetchMemo(id: String) async throws -> Memo {
    try await baseAPI.memo(id: id).memo
  }

  /// Shows `id` in the main window (`source`: `menu` or `notification`, for the device log). Selects the memo and asks the menu-bar label
  /// to open (or raise) the window, with the keyboard in the reply field. A memo is in the list, so the Agents view gives way to it.
  func show(_ id: String, source: String = "menu") {
    claimPlace()
    if scope == .agents { scope = .chats }
    if let memo = (windowHistory.memos + history.memos).first(where: { $0.id == id }) { turnSwitch(to: memo) }
    selectedMemoID = id
    focusComposer()
    showMainWindow(source: source)
  }

  // MARK: Handoff

  /// The server a conversation on this Mac belongs to, as the other device compares it.
  private var activityServerKey: String? { mode == .fake ? "fake" : connection.credentials?.serverKey }

  /// The conversation of `model` as the other device can open it; nil until its memo is read, and while the server does not
  /// have it (it waits in the outbox).
  func handoff(for model: MacMemoDetailModel) -> ConversationActivity? {
    guard isWindowOpen, let activityServerKey, let memo = model.memo, !memo.isOutgoing else { return nil }
    return ConversationActivity(memoID: model.memoID, serverKey: activityServerKey)
  }

  /// A conversation handed over by the owner's other device. The router holds it until the app can open windows, so it also
  /// works while the app is still starting. False for an activity that is not ours.
  @discardableResult
  func continueActivity(_ activity: NSUserActivity) -> Bool {
    switch ConversationActivity.arrival(of: activity, serverKey: activityServerKey) {
    case .open(let link): router.open(.conversation(link), source: "handoff")
    case .otherServer: router.open(.otherServer, source: "handoff")
    case nil: return false
    }
    return true
  }

  /// Opens (or raises) the main window and says that the handed conversation is elsewhere.
  func showOtherServerNotice(source: String) {
    showMainWindow(source: source)
    windowHistory.showNotice(
      String(
        localized: "This conversation is on another server.",
        comment: "Toast when Handoff brings a conversation of a server this Mac is not connected to"))
  }

  /// The Dock tile's badge: the conversations with posts nobody has read, nothing at zero.
  func updateDockBadge() {
    let count = history.unreadChats
    NSApp.dockTile.badgeLabel = count > 0 ? count.formatted() : nil
  }

  /// The conversation of `threadID` has been on screen long enough: the read mark moves for every device (one call), and both lists follow it. `false` when the server did not take it.
  func markRead(thread threadID: String) async -> Bool {
    guard let unread = await history.markRead(thread: threadID) else { return false }
    windowHistory.apply(unread: unread, toThread: threadID)
    return true
  }

  /// A fresh memo to type: the New memo page in the main window, which is opened or raised.
  func newMemo() {
    claimPlace()
    if scope == .agents { scope = .chats }
    selectedMemoID = nil
    focusComposer()
    showMainWindow(source: "new-memo")
  }

  // MARK: Agents

  /// A question is open: the menu-bar icon carries a dot.
  var hasOpenAsk: Bool { agents.openCount > 0 }

  /// The ask a clicked banner named, once: the Agents view takes it when it appears, so a later visit does not look at it again.
  func takeAgentsFocus() -> String? {
    defer { agentsFocusID = nil }
    return agentsFocusID
  }

  /// Opens (or raises) the main window on the Agents view; `askID` is the question to look at (a clicked banner).
  func showAgents(focus askID: String? = nil, source: String = "menu") {
    claimPlace()
    scope = .agents
    if let askID {
      agentsFocusID = askID
      agentsFocusRequest += 1
    }
    showMainWindow(source: source)
  }

  private func claimPlace() {
    isPlaceClaimed = true
    restoredID = nil
  }

  /// The model of the artifact list (the Agents view's gallery) and what its viewer needs for an item.
  func makeGallery() -> ArtifactGalleryModel { ArtifactGalleryModel(client: api) }

  func viewerRequest(for item: ArtifactItem) async -> ArtifactViewerRequest? {
    await ArtifactViewerLookup.request(for: item, api: api)
  }

  /// Both lists again, then the banners for what is newly open. A failed load keeps what is shown and announces nothing.
  func loadAgents(joins: Bool = false) async {
    let current = agents
    await current.load(joins: joins)
    await reconcileAskBanners(of: current)
  }

  /// `ready` and `ask.updated` reload the lists. `pin.updated` does only while the Agents view is on screen, which alone shows
  /// pins, or after a failed load; the view loads when it appears. The load is a task of its own, so it never holds the window's
  /// list back. Returns it, `nil` for an event that loads nothing.
  @discardableResult
  func followAgents(_ event: ServerEvent) -> Task<Void, Never>? {
    switch event {
    case .ready, .askUpdated: break
    case .pinUpdated where (isWindowOpen && scope == .agents) || agents.isOffline: break
    default: return nil
    }
    let current = agents
    return Task {
      await current.handle(event)
      await reconcileAskBanners(of: current)
    }
  }

  private func reconcileAskBanners(of model: AgentsModel) async {
    // Only a list the server delivered counts: a snapshot shown before it is not "what is open now", so it never sets the baseline.
    guard model === agents, !model.isOffline, model.fetchedAt != nil else { return }
    await askNotifier.reconcile(open: model.cards.values.map(\.ask).filter { $0.state == .open })
  }

  /// A click on an ask banner: the body opens the ask in the Agents view, a button or the typed text answers it. A banner of
  /// another connection (posted before a server switch) is ignored.
  func answerFromNotification(askID: String, connection: String, response: MacAskResponse) {
    guard connection == notifier.connectionID else { return }
    switch response {
    case .open:
      showAgents(focus: askID, source: "notification")
    case .answer(let choice):
      Task {
        let answerer = MacAskAnswerer(
          client: { [self] in baseAPI }, store: askAnswers,
          notify: { [askNotifier] notice, id in await askNotifier.notify(notice, askID: id) })
        let result = await answerer.answer(askID: askID, choice: choice)
        events.notification("ask-answer", memoID: nil, kind: String(describing: result))
        await loadAgents()
      }
    }
  }

  /// Fakes: the sample questions and pins (the snapshot run shows them).
  func seedSampleAgents() async {
    guard let fakeAPI else { return }
    await SampleData.seedAgents(fakeAPI, now: sampleNow)
  }

  // MARK: Typed memos

  /// The composer of a conversation (`threadId`) or of the New memo page (nil), for the saved server. What was typed survives
  /// a look at another memo, a restart and an update.
  func composer(for threadId: String?) -> ComposerModel {
    composer(key: threadId ?? "", threadId: threadId)
  }

  /// The ask panel's composer for a new chat: a Hermes memo with a draft of its own, apart from the New memo page's.
  var quickAskComposer: ComposerModel {
    composer(key: Self.quickAskKey, threadId: nil)
  }

  /// The ask panel's composer while it continues the chat `threadID`. It is not the chat's own composer, whose draft stays; the
  /// draft is kept where the new chat's is, because the panel's text moves between the two.
  func quickAskComposer(continuing threadID: String) -> ComposerModel {
    composer(
      key: "\(Self.quickAskKey)/\(threadID)", threadId: threadID, place: .conversation(Self.quickAskKey))
  }

  /// Not a thread id (those are UUIDs), so it never meets a conversation's composer or draft.
  private static let quickAskKey = "quick-ask"

  /// The ask panel sent it, so the answer shows there and not in the window.
  private func isQuickAsk(_ model: ComposerModel) -> Bool {
    composers.contains { $0.value === model && $0.key.key.hasPrefix(Self.quickAskKey) }
  }

  private struct ComposerKey: Hashable {
    var server: String?
    var key: String
  }

  private func composer(key: String, threadId: String?, place: DraftStore.Place? = nil) -> ComposerModel {
    // A view that shows a composer asks again after a connection change.
    _ = connectionRevision
    let cacheKey = ComposerKey(server: serverBox.value, key: key)
    if let cached = composers[cacheKey] { return cached }
    let model = ComposerModel(
      request: ComposerRequest(threadId: threadId), outbox: textOutbox, presets: presets, drafts: drafts,
      serverKey: serverBox.value, place: place ?? (key.isEmpty ? .newMemo : .conversation(key)))
    composers[cacheKey] = model
    return model
  }

  /// Sends what `model` holds as a memo of `mode`. A memo the server has, or the outbox keeps for later, clears the text; a refusal
  /// leaves it with the reason in ``ComposerModel/failure``. A new memo opens in the window; a reply stays in its conversation,
  /// which shows it at once. True when the memo was taken, sent or queued.
  @discardableResult
  func sendTyped(_ model: ComposerModel, mode: MemoMode) async -> Bool {
    let revision = connectionRevision
    let sent = model.text
    guard let outcome = await model.send(mode: mode) else { return false }
    // A connection saved during the send: the field still loses what went out (else it would be sent twice), and nothing of
    // the old connection opens.
    switch outcome {
    case .sent(let memo):
      clear(sent, from: model)
      if revision == connectionRevision { didSend(memo, from: model) }
    case .queued:
      clear(sent, from: model)
      if revision == connectionRevision { noteQueued(model) }
    case .delivered:
      clear(sent, from: model)
    case .refused, .stalled:
      return false
    }
    return true
  }

  /// The conversation's question first. The field empties at once, so a second Return sends nothing; text the question did
  /// not take comes back ahead of what was typed meanwhile, and text that is no answer goes out on its own.
  func send(_ model: ComposerModel, through conversation: MacMemoDetailModel) async {
    // A second Return during the lookup or the send: what was typed stays in the field.
    guard !model.isTextHeld, !model.isSending else { return }
    // Words for a chat are no answer to a question Hermes asked.
    if let to = replyTarget(for: conversation).to {
      model.receiver = to
      // The composer lives on: its next send says its receiver again.
      defer { model.receiver = nil }
      await sendTyped(model, mode: .hermes)
      return
    }
    let text = model.text
    model.show("", before: text)
    switch await conversation.answer(text) {
    case .answered:
      model.show(model.text)
    case .rejected, .waiting, .unreached:
      model.show(Self.joined(text, model.text))
    case .notAnAnswer:
      let typed = model.text
      model.show(text, after: typed)
      // A memo that was taken left only what was typed during the send, which is newer than the lookup's.
      let taken = await sendTyped(model, mode: .hermes)
      model.show(taken ? Self.joined(typed, model.text) : Self.joined(model.text, typed))
    }
  }

  private static func joined(_ first: String, _ second: String) -> String {
    [first, second].filter { !$0.isEmpty }.joined(separator: "\n")
  }

  /// Takes what was sent out of the field. What was typed behind it while the send was out stays; a text changed within the
  /// sent part is left whole.
  private func clear(_ sent: String, from model: ComposerModel) {
    guard model.text.hasPrefix(sent) else { return }
    model.text.removeFirst(sent.count)
    // A kill must not bring the sent part back.
    drafts.flush()
  }

  private func didSend(_ memo: Memo, from model: ComposerModel) {
    if isQuickAsk(model) {
      showQuickAnswer(for: memo)
      return
    }
    if let threadId = model.threadId, let open = detailCache, open.memoID == selectedMemoID,
      open.memo?.threadId == threadId
    {
      open.didSend(memo)
      return
    }
    if detailCache?.memoID != memo.id {
      detailCache = MacMemoDetailModel(
        memoID: memo.id, memo: memo, client: api, pasteboard: MacPasteboard(), askAnswers: askAnswers)
    }
    selectedMemoID = memo.id
    // Typing goes on in the conversation the memo became.
    focusComposer()
  }

  // MARK: Quick ask

  /// The memo the ask panel created shows there with its live turn (tools, then the streaming answer), until the next question or
  /// until it is opened in the window. The window's selection stays as it was.
  private func showQuickAnswer(for memo: Memo) {
    quickAnswerFollowing?.cancel()
    let answer = MacMemoDetailModel(
      memoID: memo.id, memo: memo, client: api, pasteboard: MacPasteboard(), askAnswers: askAnswers)
    quickAnswer = answer
    let events = history.liveEvents()
    // Owned by the root; replaced by the next question, cancelled by a dismiss or a connection change.
    quickAnswerFollowing = Task {
      for await event in events { await answer.apply(event) }
    }
  }

  /// The answer leaves the ask panel.
  func dismissQuickAnswer() {
    quickAnswerFollowing?.cancel()
    quickAnswerFollowing = nil
    quickAnswer = nil
  }

  /// "Open in window": the question and its answer continue in the main window.
  func openQuickAnswerInWindow() {
    guard let id = quickAnswer?.memoID else { return }
    dismissQuickAnswer()
    show(id, source: "quick-ask")
  }

  // MARK: Voice

  /// Who gets a reply typed or spoken into `conversation`: what its composer says.
  func replyTarget(for conversation: MacMemoDetailModel) -> ReplyTarget {
    replyTarget(
      threadID: conversation.replyThreadID, latestChat: conversation.latestChat,
      choseHermes: conversation.choseHermes)
  }

  private func replyTarget(threadID: String?, latestChat: MemoChat?, choseHermes: Bool) -> ReplyTarget {
    let tray = threadID.map { composer(for: $0).tray }
    return ReplyTarget(
      offersChats: factory.offersChats, latestChat: latestChat,
      hasPictures: (tray?.count ?? 0) > 0 || (tray?.preparing ?? 0) > 0, choseHermes: choseHermes)
  }

  /// The receiver of a link's voice reply, whose conversation the window only just asked for: read from the server, so the
  /// take does not go out before the composer could say who gets it. A thread that cannot be read leaves the memo's own chat,
  /// which is what the composer shows then.
  func linkReceiver(for memo: Memo, in threadID: String) async -> VoiceReceiver? {
    var memos = [memo]
    do {
      memos = try await api.thread(id: threadID).memos
    } catch {
      Logger(subsystem: "com.jkrumm.iris", category: "detail")
        .error("thread read for a link failed: \(logDescription(of: error), privacy: .public)")
    }
    let open = detailCache?.memoID == memo.id ? detailCache : nil
    return Self.voiceReceiver(
      replyTarget(threadID: threadID, latestChat: memos.latestChat, choseHermes: open?.choseHermes ?? false))
  }

  private static func voiceReceiver(_ target: ReplyTarget) -> VoiceReceiver? {
    guard let to = target.to, let chat = target.chat else { return nil }
    return VoiceReceiver(to: to, name: chat.title)
  }

  /// The chat a take that continues `threadID` goes to, when that is the open conversation and its composer names one.
  private func voiceReceiver(in threadID: String?) -> VoiceReceiver? {
    guard let threadID, let open = detailCache, open.memoID == selectedMemoID, open.replyThreadID == threadID else {
      return nil
    }
    return Self.voiceReceiver(replyTarget(for: open))
  }

  /// The composer's microphone: a Hermes take; in a conversation (`threadID`) the memo continues it.
  func talk(in threadID: String?) {
    recording.toggle(mode: .hermes, threadID: threadID, receiver: voiceReceiver(in: threadID))
  }

  /// The main window's Transcribe action: a transcript-only take, the same one as the popover's button, with the recording
  /// panel. While a take runs (either mode) it stops it.
  func toggleTranscribe() {
    recording.toggle(mode: .transcribe)
  }

  // MARK: List filter

  /// The kinds the list's filter offers: the kinds of the window's list and of the popover's unfiltered newest memos (so a narrowed list
  /// does not take the other kinds away), most frequent first; the selected kind is always among them.
  var filterKinds: [String] {
    windowHistory.filters.kinds(in: history.memos + windowHistory.memos)
  }

  /// The states the list's filter offers: the iPhone's filter sheet's.
  static let filterStates: [MemoState] = [.failed, .notified]

  func toggleKindFilter(_ kind: String) {
    windowHistory.filters.toggleKind(kind)
  }

  func toggleStateFilter(_ state: MemoState) {
    windowHistory.filters.toggleState(state)
  }

  func clearKindAndStateFilter() {
    windowHistory.filters.clearKindAndState()
  }

  /// The conversation the global key continues: the one open in the main window while that window is the key window. Nil
  /// otherwise (a new memo), and for a memo with no Hermes session.
  var frontConversationThreadID: String? {
    guard isMainWindowFront, isDetailShown, let id = selectedMemoID, let open = detailCache, open.memoID == id else {
      return nil
    }
    return open.replyThreadID
  }

  // MARK: Launch

  /// Called once the system has finished launching the app. A launch by the user opens the main window (the menu bar alone looked
  /// like nothing had started); a launch at login stays in the menu bar, and a first run shows the onboarding window instead.
  func launchDidFinish(loginItem: Bool) {
    launchWindowPending = MacLaunchOrigin(loginItem: loginItem).opensMainWindow(needsOnboarding: needsOnboarding)
    // No window now: whenever the list shows later, its first rows do not time the launch.
    if !launchWindowPending { LaunchTiming.shared.skipFirstRows() }
  }

  /// The label's one look at the launch: true once, when the main window is to open.
  func takeLaunchWindow() -> Bool {
    defer { launchWindowPending = false }
    if launchWindowPending { events.window("main", action: "request", source: "launch") }
    return launchWindowPending
  }

  /// Production: watches for the end of launching and reads how the app was started.
  func installLaunchDetection() {
    guard mode == .production, launchObserver == nil else { return }
    launchObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // Delivered on the main queue, so the main actor is where this runs. The launch event is only current inside this call.
      MainActor.assumeIsolated {
        let loginItem = MacLaunchOrigin.isLoginItem(NSAppleEventManager.shared().currentAppleEvent)
        self?.launchDidFinish(loginItem: loginItem)
      }
    }
  }

  private func noteQueued(_ model: ComposerModel) {
    queuedTimer?.cancel()
    let id = ObjectIdentifier(model)
    queuedNote = id
    let duration = queuedNoteDuration
    // Owned by the root, replaced by the next note.
    queuedTimer = Task { [weak self] in
      guard (try? await Task.sleep(for: duration)) != nil, self?.queuedNote == id else { return }
      self?.queuedNote = nil
    }
  }

  /// How long each fake pipeline stage takes: 1.2 s, or `-IrisFakeStepMs <n>` (tests ask for a fast server).
  private static func fakePipelineStep(_ arguments: [String]) -> Duration {
    guard let index = arguments.firstIndex(of: "-IrisFakeStepMs"), arguments.indices.contains(index + 1),
      let milliseconds = Int(arguments[index + 1]), milliseconds > 0
    else { return .milliseconds(1_200) }
    return .milliseconds(milliseconds)
  }

  /// The outbox of `-IrisFakeData`: the real queue over the fake API on fake audio, and the fake pipeline walks a typed memo to
  /// `notified` with the fake reply. A slow first retry keeps a failed item visible.
  private static func fakeOutbox(
    client: FakeAPIClient, created: CreatedMemoLog, log: DeviceLog, step: Duration
  ) -> OutboxService {
    let fakeCapture = FakeCapture(
      directory: FileManager.default.temporaryDirectory.appending(path: "iris-fake-capture"))
    let stack = CaptureStack(
      .init(
        session: fakeCapture.session, routes: fakeCapture.routes, recorder: fakeCapture.recorder,
        clock: SystemCaptureClock(), store: InMemoryOutboxStore(),
        uploader: ObservedSegmentUploader(
          FakePipelineUploader(
            base: APIOutboxUploader(client: client, created: created),
            pipeline: FakePipeline(client: client, step: step)),
          log: log),
        policy: OutboxPolicy(baseDelay: 30), events: DeviceLogCaptureEvents(log: log), deletesFilesWhenDone: false))
    return OutboxService(stack: stack, created: created)
  }

  func beginDelete(_ id: String) -> Bool { deletingIDs.insert(id).inserted }
  func endDelete(_ id: String) { deletingIDs.remove(id) }

  /// Asks the What's new gate once per launch. Not calm while a take runs, while onboarding is still needed, or when a notification
  /// already opened a memo: the sheet then waits for the next calm launch.
  func evaluateWhatsNew() {
    // A chat the last run left selected is not one he has just opened.
    let isAtRest = selectedMemoID == nil || selectedMemoID == restoredID
    whatsNew.evaluate(isCalm: !recording.isRecording && !needsOnboarding && isAtRest)
  }

  /// Opens (or raises) the main window as it is.
  func showMainWindow(source: String = "menu") {
    windowRequest += 1
    events.window("main", action: "request", source: source)
  }

  /// A window or scene appeared or closed (`main`, `settings`, `onboarding`), for the device log.
  func noteWindow(_ name: String, _ action: String, source: String? = nil) {
    events.window(name, action: action, source: source)
  }

  /// Opens the onboarding window (the popover's connect prompt).
  func showOnboarding(source: String = "menu") {
    onboardingRequest += 1
    events.window("onboarding", action: "request", source: source)
  }

  /// Opens the Settings scene.
  func showSettings(source: String = "menu") {
    settingsRequest += 1
    events.window("settings", action: "request", source: source)
  }

  /// Nothing is saved on a real install: the app has nothing to show until the onboarding window has taken a connection.
  var needsOnboarding: Bool { mode == .production && connection.saved == SavedConnection.none }

  /// The main window is on screen: its list follows the mirrored events until ``windowDidDisappear()``. The window's own
  /// `.task(id: filters)` loads the first page; the stream's `ready` reloads it.
  func windowDidAppear() {
    focus.watchTextFocus()
    isWindowOpen = true
  }

  func windowDidDisappear() {
    isWindowOpen = false
  }

  /// Hands the stream's events to the window's list while the window is open; the popover's list consumes the same events itself.
  private func followWindow(of events: AsyncStream<ServerEvent>) async {
    for await event in events {
      guard !Task.isCancelled else { return }
      // The questions follow the stream whether or not the window is open: the dot and the banners depend on them.
      followAgents(event)
      // A call outlives the window: its state and what Hermes does follow the stream either way.
      if case .callUpdated(let update) = event { call.handle(update) }
      guard isWindowOpen else { continue }
      await windowHistory.handle(event)
    }
  }

  /// The Mac window's media: a recording or the spoken reply downloaded with the device token (fake clips under `-IrisFakeData`).
  var mediaSource: any MemoMediaSource {
    _ = connectionRevision
    if mode == .fake { return FakeMediaSource() }
    guard let saved = connection.credentials else { return UnavailableMediaSource() }
    return AuthenticatedMediaSource(baseURL: saved.serverURL, bearerToken: saved.token)
  }

  /// The list's row of the memo the pane shows when the selection is a turn the list has no row of (an older turn a banner opened): what
  /// the Delete key acts on then.
  func openRow(in list: HistoryModel) -> Memo? {
    guard let selected = selectedMemoID, let open = detailCache, open.memoID == selected, let memo = open.memo else {
      return nil
    }
    return list.row(for: memo)
  }

  /// The selected chat is on screen: not while a narrow window shows the list instead.
  private var isDetailShown: Bool { columns.layout.form != .single || columns.isDetailInFront }

  /// The conversation of `threadID` is open in the main window while that window is the key one.
  func isShowing(thread threadID: String?) -> Bool {
    guard let threadID, isMainWindowFront, isDetailShown, let id = selectedMemoID, let open = detailCache,
      open.memoID == id
    else {
      return false
    }
    return open.memo?.threadId == threadID
  }

  /// The window's selection is a turn of `row`'s conversation (or the row's own memo): deleting the row takes it away, so the pane must
  /// not keep showing it. The open memo may be an older turn the list has no row for; the detail model knows its thread.
  func selection(isPartOf row: Memo) -> Bool {
    guard let selected = selectedMemoID else { return false }
    if selected == row.rowID || selected == row.id { return true }
    guard let thread = row.threadId, let open = detailCache, open.memoID == selected else { return false }
    return open.memo?.threadId == thread
  }

  /// Makes the main window's list hold `memo`, which it may not (a popover row or a banner opened a memo past the window's filter or
  /// loaded pages): the scope goes to Chats (Archive for an archived memo, which Chats hides) with the switch turned to show it, the search and the filter's kind and state are cleared, the first
  /// page loads, and the memo is inserted into the list. Its actions resolve the memo in the list when they run, so it must be there.
  /// A load that finishes after the insert replaces the list, so the insert is repeated until it sticks (bounded).
  func ensureHeld(_ memo: Memo) async {
    guard isConfigured, windowHistory.row(for: memo) == nil else { return }
    // A restored chat the restored switch hides was left that way: the list is not turned to it.
    if memo.id == restoredID, !windowHistory.filters.effectiveScope.includes(memo) { return }
    // A switch just turned (here or by `show`) has not reloaded the list yet: the entry may well list the memo, so it is asked
    // before the window is moved off it.
    turnSwitch(to: memo)
    await windowHistory.load()
    await windowSettled()
    // A memo the entry lists but that load did not bring (an older page, a failed or superseded load) is put in where it is. A
    // search only the server can judge, so it is left to the move below.
    if windowHistory.row(for: memo) == nil, !windowHistory.filters.needsServerMatching { windowHistory.insert(memo) }
    guard windowHistory.row(for: memo) == nil else { return }
    windowHistory.filters.searchText = ""
    windowHistory.filters.clearKindAndState()
    scope = memo.archived ? .archive : .chats
    turnSwitch(to: memo)
    await windowHistory.load()
    for _ in 0..<5 {
      guard windowHistory.row(for: memo) == nil else { return }
      windowHistory.insert(memo)
      try? await Task.sleep(for: .milliseconds(100))
      await windowSettled()
    }
  }

  /// Waits until no visible load of the window's list is running (a newer one supersedes the one just awaited).
  private func windowSettled() async {
    while windowHistory.isLoading, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
  }

  /// Turns the switch above the window's list when it hides `memo`.
  private func turnSwitch(to memo: Memo) {
    guard !windowHistory.filters.effectiveScope.includes(memo) else { return }
    windowHistory.select(scope: memo.mode == .transcribe ? .transcripts : .chats)
  }

  /// The window's list turned to the transcripts (the action of a finished transcript's toast).
  func showTranscripts() {
    scope = .chats
    windowHistory.select(scope: .transcripts)
  }

  /// The model behind the detail pane for `id`: the list's copy of the memo shows at once, the first load brings the steps. One per
  /// memo, kept until another memo is asked for or the connection changes.
  /// The headline of the chat `memoID` belongs to: its row's, also for an earlier turn of the open conversation.
  func chatHeadline(of memoID: String) -> String {
    let rows = windowHistory.memos + history.memos
    let turn = detailCache?.memo(id: memoID)
    let row =
      rows.first { $0.id == memoID }
      ?? turn?.threadId.flatMap { thread in rows.first { $0.threadId == thread } }
    return (row ?? turn)?.listHeadline ?? ""
  }

  func detailModel(for id: String) -> MacMemoDetailModel {
    if let cached = detailCache, cached.memoID == id { return cached }
    let model = MacMemoDetailModel(
      memoID: id, memo: (windowHistory.memos + history.memos).first { $0.id == id }, client: api,
      pasteboard: MacPasteboard(), askAnswers: askAnswers)
    detailCache = model
    return model
  }

  /// What a row's Copy puts on the pasteboard: the memo's whole transcript, every part of a continued one (its thread is read for
  /// it), else the memo's own words for a memo with no thread. A memo with a thread whose read failed gives nothing: one part's words
  /// are not the transcript.
  func wholeTranscript(of memo: Memo) async -> String? {
    let model = detailsModel(for: memo)
    await model.load()
    // A cancelled read leaves no thread: nothing is better than the first part's words passed off as the whole.
    guard !Task.isCancelled else { return nil }
    // A memo with a thread whose read failed has only itself as its parts: its words alone would be one part passed off as the whole.
    // The fresh copy the model loaded decides whether there is a thread (another device may have continued a listed transcript).
    if (model.memo?.threadId ?? memo.threadId) != nil, model.thread == nil { return nil }
    return model.wholeTranscript ?? memo.plainTranscript
  }

  /// A row's Copy: reads the whole transcript and puts it on the pasteboard in a task the root owns, so the copy still happens
  /// when the row's button goes with the pointer. A newer Copy replaces one still reading. True when something was copied.
  @discardableResult
  func copyTranscript(of memo: Memo, to pasteboard: any Pasteboard = MacPasteboard()) async -> Bool {
    copying?.cancel()
    let task = Task {
      guard let text = await wholeTranscript(of: memo) else { return false }
      pasteboard.copy(text)
      return true
    }
    copying = task
    return await task.value
  }

  /// A model of its own for one memo of the open conversation, for the Details popover's steps (the pane's cached model belongs
  /// to the memo it shows). Not cached: the popover builds it once per memo it shows.
  func detailsModel(for memo: Memo) -> MacMemoDetailModel {
    MacMemoDetailModel(
      memoID: memo.id, memo: memo, client: api, pasteboard: MacPasteboard(), askAnswers: askAnswers)
  }

  /// The saved connection changed: everything that belongs to the old server goes (its lists, the selected memo,
  /// what was announced), the client points at the new one, and following starts over.
  private func connectionChanged() {
    // swiftlint:disable:previous function_body_length - one sequence, a split for the number alone hides it
    following?.cancel()
    // The chat it continues is of the old server; its text goes back to that server's new-chat draft.
    madeAskPanel?.model.startNewChat()
    let saved = connection.credentials
    let direct: any APIClient = fakeAPI ?? ReconfigurableAPIClient(credentials: saved)
    let base: any APIClient = MacRegisteringClient(base: direct)
    let tap = TappedConnection(base: base)
    streamReady = tap.ready
    memoStates = tap.states
    windowEvents = tap.events
    api = tap.client
    baseAPI = base
    presets.use(client: base)
    let server = saved?.serverKey
    moveCall(to: saved, serverChanged: serverBox.value != server)
    // The Keychain was unreadable at launch and only now answers: what was opened meanwhile stays. No saved server is not
    // that case, so a first save or a switch clears the selection as ever.
    let adopts = isSnapshotServerUnknown
    isSnapshotServerUnknown = false
    let isClaimedLaunch = adopts && isPlaceClaimed
    let opened = isClaimedLaunch ? selectedMemoID : nil
    // The new lists start at their defaults and the selection goes: neither is where the user left this server.
    isPlacing = true
    if let old = serverBox.value, old != server { router.serverReplaced() }
    serverBox.value = server
    Task { [historySnapshots] in
      if adopts, let server {
        await historySnapshots.adopt(server: server)
      } else {
        await historySnapshots.use(server: server)
      }
    }
    history = Self.makeHistory(client: api, mode: mode, serverBox: serverBox, snapshots: historySnapshots)
    windowHistory = Self.makeHistory(
      client: base, mode: mode, serverBox: serverBox, snapshots: historySnapshots, view: .chats)
    agents = Self.makeAgents(client: base, answers: askAnswers, mode: mode, serverBox: serverBox)
    askNotifier.reset(connectionID: Self.connectionID(for: saved))
    dropDraftsOfDeleted()
    scope?.apply(to: &windowHistory.filters)
    notifier.reset(connectionID: Self.connectionID(for: saved))
    queues = [:]
    deletingIDs = []
    deleteRequest = nil
    detailCache = nil
    dismissQuickAnswer()
    queuedTimer?.cancel()
    queuedNote = nil
    copying?.cancel()
    capture?.reconnect(saved)
    if server != nil, let service = capture?.service { Task { await service.connectionSaved() } }
    presence?.connectionChanged()
    log.serverChanged(saved?.serverURL)
    selectedMemoID = nil
    reconnects = 0
    connectionRevision += 1
    keepPlaceOfSwitch()
    isPlacing = false
    if let opened {
      selectedMemoID = opened
    } else if !isClaimedLaunch {
      restorePlace()
    }
    begin()
  }
}

/// One connection's client wrapped in the stream tap, with the three streams the tap feeds: `ready` (the stream connected), the memo
/// states in order, and every event (mirrored to the main window's list). A new connection gets a new one, so nothing of the old
/// server's stream reaches the new consumers.
private struct TappedConnection {
  let client: StreamTappingClient
  let ready: AsyncStream<Void>
  let states: AsyncStream<MemoEvent>
  let events: AsyncStream<ServerEvent>

  init(base: any APIClient) {
    let (ready, readySignal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let (states, stateSignal) = AsyncStream<MemoEvent>.makeStream()
    let (events, eventSignal) = AsyncStream<ServerEvent>.makeStream()
    self.ready = ready
    self.states = states
    self.events = events
    client = StreamTappingClient(base: base, ready: readySignal, states: stateSignal, mirror: eventSignal)
  }
}

/// The fake composition's credential store: nothing touches the Keychain (an unsigned build gets `-34018` from it).
nonisolated final class InMemoryCredentialStore: CredentialStore {
  private let state = Mutex<ConnectionCredentials?>(nil)
  private let failure = Mutex<KeychainError?>(nil)

  func read() throws -> ConnectionCredentials? {
    if let failure = failure.withLock({ $0 }) { throw failure }
    return state.withLock { $0 }
  }

  /// Makes every read fail like a locked Keychain, or work again with nil (snapshots).
  func fail(_ error: KeychainError?) { failure.withLock { $0 = error } }

  func save(_ credentials: ConnectionCredentials) throws { state.withLock { $0 = credentials } }
  func clear() { state.withLock { $0 = nil } }
}

/// The server key of the saved connection, shared with every ``HistoryModel`` of the root (see ``MacCompositionRoot``).
@MainActor
final class ServerKeyBox {
  var value: String?

  init(_ value: String?) {
    self.value = value
  }
}
