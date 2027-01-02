import Foundation
import IrisCapture
import IrisCore
import IrisTelemetry
import IrisUI
import Observation
import UIKit
import notify

#if canImport(AVFAudio)
  import AVFAudio
#endif

/// What `CreatedMemoLog` tells History about a discarded memo, in the order it happened.
private enum HiddenChange: Sendable {
  case hide(String)
  case unhide(String)
}

/// The id of a background task, filled after the closure that ends it is made.
@MainActor
private final class BackgroundTaskBox {
  var id = UIBackgroundTaskIdentifier.invalid
}

/// The one place that decides which adapters the app runs on. Launch arguments are read here, once.
///
/// - `-IrisFakeCapture` (every UI test and `make run-sim`): the fake API client with sample data, silent media clips
///   and fake capture, no network and no Keychain.
/// - Otherwise: production. The server URL and device token come from the connection form in Settings (token in the
///   Keychain); every model holds one ``ReconfigurableAPIClient``, which follows the saved connection. With nothing
///   saved the app opens on Settings and loads nothing, so there is neither a crash nor a silent fake.
///
/// Capture runs through one ``CaptureStack`` (the persistent outbox and the capture session): typed memos and
/// voice takes all go in through it, Settings reads the queue out, and the start intent records through the same session.
/// Under `-IrisFakeCapture` the stack runs on fake audio and the fake API; `-IrisFakeOffline` makes the first create call
/// of each kind fail, so a memo is queued and "retry now" sends it.
@MainActor
@Observable
final class CompositionRoot: CaptureIntentHandler, PlaybackIntentHandler, CallIntentHandler, AskIntentHandler,
  ConversationIntentHandler
{
  enum Mode: Equatable {
    case fake
    case production
  }

  let mode: Mode
  /// The clock the fake sample memos are relative to: the real one, or the one a UI test pinned (`-IrisSampleNow`).
  private let sampleNow: Date
  /// Production with nothing saved at launch: the app opens on Settings.
  let opensOnSettings: Bool
  /// `-IrisStartTab agents|settings` (fakes only, the proof run's screen tour): the tab the app opens on instead of History.
  let launchSection: RootView.Section?
  /// `-IrisOpen take|composer|filters` (fakes only, the proof run's screen tour): the screen the app opens on over History.
  let launchScreen: RootView.LaunchScreen?
  let fakeCapture: FakeCapture?
  let history: HistoryModel
  /// History's last rows of each scope, for the next start; on disk in production.
  let historySnapshots: HistorySnapshotStore
  let stats: StatsModel
  let agents: AgentsModel
  let settings: SettingsModel
  let diagnostics: DiagnosticsModel
  /// The microphone rule of the active audio route (Settings).
  let micRules: MicRulesModel
  /// The spoken-replies setting and the reader of finished replies.
  let spokenReplies: SpokenReplies
  /// The app's one spoken-reply player: the detail's Play, `PlayReplyIntent` and spoken replies.
  let speech = SpeechPlayer()
  /// The queue of whole memos and messages: submissions go in here, Settings reads it.
  let outbox: OutboxService
  /// The take in progress, for the take screen, the banner and the record control.
  let take: TakeModel
  /// The voice call with Hermes, on the system's call screen (CallKit) and WebRTC audio; fakes under `-IrisFakeCapture`.
  let call: CallModel
  /// The model presets of the connected server, behind the chip of the take, the composer and the reply bar.
  let presets: PresetStore
  /// The Settings tab's copy of the list, so unsaved choices stay across tabs.
  let presetEditor: PresetEditor
  /// Deep links, notification taps and Live Activity buttons that open a conversation.
  let router = ConversationRouter()
  /// Memos whose words go to a chat of the software factory, recorded from `iris://record` or sent by hand.
  let factory: FactorySends
  /// The conversation on screen, for the foreground notification decision.
  let presence = ConversationPresence()
  /// The What's new sheet after an update; the bundled history is empty in a development build, so nothing shows there.
  let whatsNew = WhatsNewPresenter.production()
  /// The Live Activity requests of takes the app starts on its own; the tests read the fake's record.
  let fakeLiveActivity: RecordingLiveActivity?
  /// The decoded images of every reply on screen (Mermaid diagrams), shared by all thread screens.
  let replyImages: ReplyImageStore
  let artifacts: ArtifactStore
  /// Typed replies held for a first memo's thread, kept past the life of their screen.
  let heldReplies: HeldReplyQueue
  /// What was typed and not sent, in the composer and the reply bars; on disk in production.
  let drafts: DraftStore
  /// The editable connection; nil when running on fakes.
  private(set) var connectionForm: ConnectionModel?
  /// Bumped when the saved connection changes; `IrisApp` restarts ``start()`` on it.
  private(set) var connectionRevision = 0

  private let api: any APIClient
  /// Answers to a reply's question the server has not confirmed; on disk in production, so a relaunch keeps them.
  private let askAnswers: any PendingAskAnswerStore
  let fakeAPI: FakeAPIClient?
  /// The saved connection, read at start, after a save and on a retry; nil on fakes.
  private let connection: ConnectionState?
  /// Where the app was left (`PlaceKeeping`): `UserDefaults`, in memory on fakes unless `-IrisKeepPlace <name>` asks for a
  /// relaunch to find it.
  private let placeStore: any LastPlaceStore
  private let placeFakeKey: String
  /// The fake server holds its samples.
  private var isSeeded = false
  /// The Keychain could not be read at start, so the snapshots were made without knowing their server.
  private var isServerUnknown = false
  private let reconfigurable: ReconfigurableAPIClient?
  private let voiceReply: any VoiceReplyCapture
  private let liveActivity: TakeLiveActivityCoordinator
  let takeController: TakeController
  private let simulatesOffline: Bool
  /// `-IrisFakeNoAgents` (fakes only): no sample questions or pins, the Agents tab's empty state.
  private let seedsAgents: Bool
  /// `-IrisOpenURL iris://memo/<id>` (fakes only, UI tests): opened once the sample memos are seeded, as a link would be.
  private var launchLink: ConversationLink?
  /// `-IrisOpenAsk <id>` (fakes only, UI tests): opens the ask as a tap on its notification does, once the sample asks are seeded.
  private var launchAskID: String?
  /// Whether the app is in the foreground and running; the tests set it.
  @ObservationIgnored var isAppActive: @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }

  init(
    // swiftlint:disable:previous function_body_length - one sequence, a split for the number alone hides it
    arguments: [String] = ProcessInfo.processInfo.arguments,
    credentials: any CredentialStore = KeychainCredentialStore()
  ) {
    let log = DeviceLog.shared
    let diagnostics = DiagnosticsModel(
      pasteboard: SystemPasteboard(), runID: log.runID, onRunIDChange: { log.setRunID($0) })
    self.diagnostics = diagnostics
    let pinnedNow = SampleData.now(arguments: arguments)
    sampleNow = pinnedNow
    if FakeCapture.isRequested(arguments: arguments) {
      // The fake server's clock starts at the sample clock and runs from there, so a memo created in the app is newer than the
      // samples whatever instant they were pinned to.
      let launched = Date()
      let fake = FakeAPIClient(now: { pinnedNow.addingTimeInterval(Date().timeIntervalSince(launched)) })
      mode = .fake
      let keptPlace = arguments.firstIndex(of: "-IrisKeepPlace")
        .flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
      placeStore = keptPlace == nil ? InMemoryLastPlaceStore() : UserDefaultsLastPlaceStore()
      placeFakeKey = keptPlace.map { "fake-" + $0 } ?? "fake"
      opensOnSettings = false
      launchSection = arguments.firstIndex(of: "-IrisStartTab")
        .flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        .flatMap { ["agents": RootView.Section.agents, "settings": .settings][$0] }
      launchScreen = arguments.firstIndex(of: "-IrisOpen")
        .flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        .flatMap(RootView.LaunchScreen.init(rawValue:))
      launchLink = arguments.firstIndex(of: "-IrisOpenURL")
        .flatMap { arguments.indices.contains($0 + 1) ? URL(string: arguments[$0 + 1]) : nil }
        .flatMap { ConversationLink(url: $0) }
      launchAskID = arguments.firstIndex(of: "-IrisOpenAsk")
        .flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
      api = fake
      let presetStore = PresetStore(client: fake)
      presets = presetStore
      presetEditor = PresetEditor(store: presetStore)
      askAnswers = InMemoryPendingAskAnswerStore()
      drafts = DraftStore()
      fakeAPI = fake
      connection = nil
      reconfigurable = nil
      let capture = FakeCapture(directory: FileManager.default.temporaryDirectory.appending(path: "iris-fake-capture"))
      fakeCapture = capture
      let created = CreatedMemoLog()
      // `-IrisFakeUnreadableOutbox`: a saved queue that cannot be decoded, for the Settings reset row.
      let fakeStore: any OutboxStore =
        arguments.contains("-IrisFakeUnreadableOutbox") ? UnreadableOutboxStore() : InMemoryOutboxStore()
      let stack = CaptureStack(
        .init(
          session: capture.session, routes: capture.routes, recorder: capture.recorder, clock: SystemCaptureClock(),
          store: fakeStore,
          uploader: ObservedSegmentUploader(
            FakePipelineUploader(
              base: APIOutboxUploader(client: fake, created: created),
              pipeline: FakePipeline(
                client: fake, step: Self.fakePipelineStep(arguments),
                holdsForFollowUp: arguments.contains("-IrisFakeHoldForFollowUp")))),
          // No automatic retry within a test: a queued item stays queued until "retry now". 30 s was not enough, a hosted
          // runner spent that long between two queries.
          policy: OutboxPolicy(baseDelay: 3600, maxDelay: 3600), events: DeviceLogCaptureEvents(),
          deletesFilesWhenDone: false))
      let service = OutboxService(stack: stack, created: created)
      outbox = service
      micRules = MicRulesModel(routes: stack.routes)
      let mic = FakeMicrophone(capture: capture)
      simulatesOffline = arguments.contains("-IrisFakeOffline")
      let recording = RecordingLiveActivity()
      fakeLiveActivity = recording
      let coordinator = TakeLiveActivityCoordinator(
        activity: ObservedTakeLiveActivity(recording), stack: stack, created: created)
      liveActivity = coordinator
      let notices = CaptureNoticeCenter(poster: RecordingCaptureNoticePoster())
      notices.follow(queueOf: stack, service)
      takeController = TakeController(
        stack: stack, liveActivity: coordinator, outbox: service, microphone: mic, canRecord: true,
        isConfigured: { true }, requestPermission: { true }, speech: speech, preview: .fake(tap: capture.recorder),
        notices: notices)
      historySnapshots = HistorySnapshotStore()
      history = HistoryModel(
        client: fake, evictMedia: { MediaDownloader.shared.evict(memoID: $0) }, pasteboard: SystemPasteboard(),
        // Nothing saved by an earlier run of the same simulator: the scope is the launch argument's, else the first start's.
        scopeStore: InMemoryHistoryScopeStore(
          arguments.firstIndex(of: "-IrisHistoryScope")
            .flatMap { arguments.indices.contains($0 + 1) ? HistoryScope(rawValue: arguments[$0 + 1]) : nil }
            ?? .chats))
      stats = StatsModel(client: fake)
      seedsAgents = !arguments.contains("-IrisFakeNoAgents")
      agents = AgentsModel(client: fake, answers: askAnswers)
      settings = SettingsModel(client: fake, queue: service)
      replyImages = ReplyImageStore(
        loader: MediaAssetLoader(source: { FakeMediaSource() }, downloader: .shared))
      artifacts = ArtifactStore(
        loader: MediaAssetLoader(source: { FakeMediaSource() }, downloader: .shared))
      voiceReply = OutboxVoiceReplyCapture(
        stack: stack, service: service, claim: { [takeController] in takeController.claimCapture() },
        release: { [takeController] in await takeController.releaseCapture($0) }, onBegan: { mic.start() },
        willEnd: { await mic.stop() }, isBlocked: { [takeController] in takeController.callRunning() },
        notices: notices, preview: takeController.preview)
      take = TakeModel(controller: takeController, presets: presetStore)
    } else {
      let connection = ConnectionState(store: credentials)
      let latest = connection.latest
      let saved = connection.credentials
      isServerUnknown = connection.isUnreadable
      let client = ReconfigurableAPIClient(credentials: saved)
      mode = .production
      placeStore = UserDefaultsLastPlaceStore()
      placeFakeKey = "fake"
      opensOnSettings = connection.saved == SavedConnection.none
      launchSection = nil
      launchScreen = nil
      api = client
      let presetStore = PresetStore(client: client, cache: UserDefaultsPresetCache())
      presets = presetStore
      presetEditor = PresetEditor(store: presetStore)
      // The file a notification button writes too (`AskNotificationAnswerer`), through the same store instance.
      askAnswers = AskAnswerStorage.store(serverKey: { latest.credentials?.serverKey })
      fakeAPI = nil
      self.connection = connection
      reconfigurable = client
      let created = CreatedMemoLog()
      let production = Self.productionStack(client: client, created: created)
      let service = OutboxService(stack: production.stack, created: created)
      outbox = service
      micRules = MicRulesModel(routes: production.stack.routes)
      simulatesOffline = false
      fakeLiveActivity = nil
      let coordinator = TakeLiveActivityCoordinator(
        activity: ActivityKitTakeLiveActivity(
          client: client, serverKey: { latest.credentials?.serverKey },
          isForeground: { UIApplication.shared.applicationState == .active }),
        stack: production.stack, created: created)
      liveActivity = coordinator
      let notices = CaptureNoticeCenter(poster: SystemCaptureNoticePoster())
      notices.follow(queueOf: production.stack, service)
      takeController = TakeController(
        stack: production.stack, liveActivity: coordinator, outbox: service, microphone: nil,
        canRecord: production.canRecord, isConfigured: { latest.credentials != nil },
        isUnreadable: { connection.isUnreadable },
        requestPermission: { await AVAudioApplication.requestRecordPermission() }, speech: speech,
        preview: production.preview, notices: notices)
      let support = URL.applicationSupportDirectory.appending(path: "Iris", directoryHint: .isDirectory)
      historySnapshots = HistorySnapshotStore(folder: support, server: saved?.serverKey)
      history = HistoryModel(
        client: client, hiddenStore: UserDefaultsHiddenMemoStore(),
        evictMedia: { MediaDownloader.shared.evict(memoID: $0) }, pasteboard: SystemPasteboard(),
        scopeStore: UserDefaultsHistoryScopeStore(), seenStore: UserDefaultsHistorySeenStore(),
        snapshots: historySnapshots)
      stats = StatsModel(client: client)
      seedsAgents = false
      drafts = DraftStore(
        url: support.appending(path: "drafts.json"),
        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      agents = AgentsModel(
        client: client, answers: askAnswers,
        snapshots: AgentsSnapshotStore(url: support.appending(path: "agents.json")),
        hiddenStore: UserDefaultsHiddenMemoStore(key: UserDefaultsHiddenMemoStore.pinsKey), server: saved?.serverKey)
      settings = SettingsModel(client: client, queue: service, connection: connection)
      fakeCapture = nil
      voiceReply = OutboxVoiceReplyCapture(
        stack: production.stack, service: service, isAvailable: production.canRecord,
        requestPermission: { await AVAudioApplication.requestRecordPermission() },
        claim: { [takeController] in takeController.claimCapture() },
        release: { [takeController] in await takeController.releaseCapture($0) },
        isBlocked: { [takeController] in takeController.callRunning() }, notices: notices,
        preview: takeController.preview)
      replyImages = ReplyImageStore(
        loader: MediaAssetLoader(
          source: { Self.mediaSource(for: latest.credentials) }, downloader: .shared))
      artifacts = ArtifactStore(
        loader: MediaAssetLoader(
          source: { Self.mediaSource(for: latest.credentials) }, downloader: .shared))
      take = TakeModel(controller: takeController, presets: presetStore)
    }
    factory = Self.makeFactory(api: api)
    takeController.onDiscard = { [factory] in factory.forget(memoID: $0) }
    let outbox = outbox
    call = Self.makeCall(
      arguments: arguments, fake: fakeAPI, production: reconfigurable, take: take, controller: takeController,
      isUnreadable: { [connection] in connection?.isUnreadable ?? false },
      openConversation: { [api, router] id, isCurrent in
        // The call is one entry of its conversation: the newest memo of the thread is where the screen opens.
        guard let detail = try? await api.thread(id: id), let memo = detail.memos.last, isCurrent() else { return }
        router.start(memo)
      })
    takeController.callRunning = { [call] in call.isActive }
    let fake = mode == .fake
    let latest = self.connection?.latest
    let sendHeld = Self.heldReplySender(outbox: outbox)
    let queue = HeldReplyQueue(
      client: api,
      url: fake
        ? nil
        : URL.applicationSupportDirectory.appending(path: "Iris", directoryHint: .isDirectory)
          .appending(path: "held-replies.json"),
      serverKey: { fake ? "fake" : latest?.credentials?.serverKey }, sendReply: sendHeld)
    heldReplies = queue
    // Every playback start reads the take controller's capture flag at the moment it starts. Weak: the controller owns the
    // player, not the other way round.
    speech.captureActive = { [weak controller = takeController] in controller?.captureActive ?? false }
    speech.player.captureActive = speech.captureActive
    let reader = SpokenReplies(
      store: fake ? InMemorySpokenRepliesStore() : UserDefaultsSpokenRepliesStore(), speech: speech, client: api,
      media: { fake ? FakeMediaSource() : Self.mediaSource(for: latest?.credentials) },
      createdHere: { await outbox.created.memo(id: $0) != nil },
      takes: { [take] in TakeActivity(isOpen: take.isCapturing, started: take.takesStarted) })
    spokenReplies = reader
    history.onDeleted = { [weak self] memo, scope in
      guard let self else { return }
      drafts.remove(deleted: memo, scope: scope, server: draftServerKey)
      heldReplies.remove(deleted: memo, scope: scope)
    }
    // An answer kept while the server was away goes out on every connect, whether or not its conversation is open.
    history.onStreamReady = { [api, askAnswers, outbox] in
      Task { _ = await AskAnswerDelivery.flush(api: api, store: askAnswers) }
      queue.resume()
      // Production only, as on foreground: a fake keeps its queue (a UI test reads a queued item).
      if !fake { Task { await outbox.resume() } }
    }
    history.onMemoUpdated = { id in reader.memoUpdated(id: id) }
    history.onMemoDone = { id in
      // Sampled here, on the event, not after the task hop: a take that opens in between still blocks the reply.
      let takes = reader.consumeSample(id: id)
      Task { await reader.memoDone(id: id, takes: takes) }
    }
    CaptureIntents.handler = self
    PlaybackIntents.handler = self
    if let connection = self.connection {
      connectionForm = ConnectionModel(connection: connection) { [weak self] in self?.connectionChanged() }
    }
    CallIntents.handler = self
    AskIntents.handler = self
    ConversationIntents.handler = self
    let history = history
    queue.onSent = { history.insert($0) }
    let router = router
    take.onConversation = { router.start($0) }
    // Hide and unhide of one memo must reach History in the order they happened (a discard, then its delete settling): one
    // stream, one consumer, instead of a task per call.
    let (hiddenChanges, hiddenChanged) = AsyncStream.makeStream(of: HiddenChange.self)
    Task {
      for await change in hiddenChanges {
        switch change {
        case .hide(let id): history.hide(id)
        case .unhide(let id): history.unhide(id)
        }
      }
    }
    Task {
      // The hand-off hops to the main actor, and the connection can switch meanwhile: `insert` compares the memo's server with the
      // one History reads when it runs.
      await outbox.created.setServerHandler { memo, origin in
        Task { @MainActor in history.insert(memo, origin: origin) }
      }
      await outbox.created.setForgottenHandler { id in hiddenChanged.yield(.hide(id)) }
      await outbox.created.setSettledHandler { id in hiddenChanged.yield(.unhide(id)) }
    }
  }

  private static func makeFactory(api: any APIClient) -> FactorySends {
    let address = FactoryAddress()
    return FactorySends(
      address: {
        await address.resolve {
          guard let server = api as? any CallAPI else { throw APIError.unauthorized }
          return try await server.capabilities()
        }
      },
      offersChats: { address.offersChats })
  }

  /// `iris://record?to=factory…`: a Transcribe take whose words go to a chat of the factory, never to Hermes: the memo names
  /// the chat (`to`) and the server delivers it. With no chat in the address, or a server that takes no `to`, it is a plain
  /// transcript whose screen then asks for the chat. A take that runs already is left alone: its words were not meant for one.
  func recordForFactory(_ target: FactoryTarget?) async {
    guard !take.isCapturing else {
      DeviceLog.shared.event("ui.route", ["opened": false, "reason": "take_running"])
      return
    }
    let receiver = factory.offersChats ? target?.receiver : nil
    do {
      let id = try await takeController.start(
        mode: .transcribe, source: "link", activityFirst: false, to: receiver?.outbox)
      if let receiver {
        take.showReceiver(await factory.name(of: receiver), for: id)
      } else {
        factory.pickerMemoID = id.wireID
        take.asksChat(for: id)
      }
    } catch {
      take.reportStartFailure(error)
    }
  }

  /// Sends what the queue of an earlier version still held.
  private func sendLeftoverFactorySends() async {
    guard mode == .production else { return }
    await factory.sendLeftovers(memo: { [api] in try await api.memo(id: $0).memo })
  }

  /// How long each fake pipeline stage takes: 1.2 s, or `-IrisFakeStepMs <n>` (a UI test that must catch the pending turn
  /// before the answer replaces it asks for a slower server).
  private static func fakePipelineStep(_ arguments: [String]) -> Duration {
    guard let index = arguments.firstIndex(of: "-IrisFakeStepMs"), arguments.indices.contains(index + 1),
      let milliseconds = Int(arguments[index + 1]), milliseconds > 0
    else { return .milliseconds(1_200) }
    return .milliseconds(milliseconds)
  }

  /// A server URL and token are saved (always true on fakes). Reads `connectionRevision`, so a view that shows this
  /// follows the connection form's saves.
  var isConfigured: Bool { mode == .fake || connection?.credentials != nil }

  /// The saved connection could not be read: neither set up nor not set up, shown as an error with Try Again.
  var isKeychainUnreadable: Bool { connection?.isUnreadable ?? false }

  /// Reads an unreadable Keychain again (Try Again, the app active, protected data available). The first read that works
  /// connects, once.
  func retryConnection() {
    guard isKeychainUnreadable else { return }
    connectionForm?.retry()
  }

  /// The model behind one open memo detail.
  func detailModel(for memo: Memo) -> MemoDetailModel {
    // UI tests hold the "Copied" confirmation (`-IrisCopiedSeconds 600`) so no query races the timer on a slow runner.
    let held = UserDefaults.standard.double(forKey: "IrisCopiedSeconds")
    return MemoDetailModel(
      memo: memo, client: api, media: mediaSource(), speech: speech,
      copiedDuration: held > 0 ? .seconds(held) : .seconds(1.5))
  }

  /// The model behind one open composer sheet.
  func composerModel(for request: ComposerRequest) -> ComposerModel {
    ComposerModel(request: request, outbox: outbox, presets: presets, drafts: drafts, serverKey: draftServerKey)
  }

  /// A conversation handed over by the owner's other device (Handoff). Held by the router until the screen can open it, so it
  /// also works while the app is still starting.
  func continueActivity(_ activity: NSUserActivity) {
    guard let arrival = ConversationActivity.arrival(of: activity, serverKey: draftServerKey) else { return }
    router.arrive(arrival)
  }

  /// The server a draft typed now belongs to.
  private var draftServerKey: String? { mode == .fake ? "fake" : connection?.credentials?.serverKey }

  /// The model behind one open conversation, anchored at the memo History opened. A typed reply goes through the composer's
  /// path (the outbox), so there is no second way to create a memo.
  func threadModel(for memo: Memo) -> ThreadModel {
    ThreadModel(
      memo: memo, client: api, voice: voiceReply, sendText: Self.typedReplySender(outbox: outbox), presets: presets,
      heldReplies: heldReplies, askAnswers: askAnswers, sendPictures: Self.pictureReplySender(outbox: outbox),
      factory: factory, drafts: drafts, serverKey: draftServerKey, pasteboard: SystemPasteboard(), outbox: outbox)
  }

  /// The typed path of a reply into a thread: the composer's, so the outbox stays the one way to create a memo.
  static func typedReplySender(
    outbox: OutboxService
  ) -> (_ text: String, _ threadID: String, _ preset: String?, _ to: MemoReceiver?) async -> TypedReplyResult {
    { text, threadID, preset, to in
      let composer = ComposerModel(request: .reply(toThread: threadID), outbox: outbox)
      composer.receiver = to
      return await sendTyped(text, preset: preset, composer: composer)
    }
  }

  /// The same path for a held reply: its memo id and start time were made when it was held, so a send repeated after a kill is the
  /// same memo to the server.
  static func heldReplySender(
    outbox: OutboxService
  ) -> (_ reply: HeldReplyQueue.Reply, _ threadID: String) async -> TypedReplyResult {
    { reply, threadID in
      await sendTyped(
        reply.text, preset: reply.preset,
        composer: ComposerModel(
          request: .reply(toThread: threadID), outbox: outbox, now: { reply.startedAt }, makeID: { reply.id }))
    }
  }

  private static func sendTyped(
    _ text: String, preset: String?, composer: ComposerModel
  ) async -> TypedReplyResult {
    composer.chosenPreset = preset
    composer.text = text
    return await reply(from: composer)
  }

  private static func reply(from composer: ComposerModel) async -> TypedReplyResult {
    switch await composer.send() {
    case .sent(let memo): return .sent(memo)
    // The composer keeps a stand-in for every memo it queued.
    case .queued: return composer.outgoing.map(TypedReplyResult.queued) ?? .delivered
    case .delivered: return .delivered
    case .refused, .stalled, nil: return .failed
    }
  }

  /// The same path for a reply that carries pictures (at least one, or a text that went with them).
  static func pictureReplySender(
    outbox: OutboxService
  ) -> (_ text: String, _ threadID: String, _ preset: String?, _ pictures: [PreparedPicture]) async -> TypedReplyResult
  {
    { text, threadID, preset, pictures in
      let composer = ComposerModel(request: .reply(toThread: threadID), outbox: outbox)
      composer.chosenPreset = preset
      composer.text = text
      composer.tray.restore(pictures)
      return await reply(from: composer)
    }
  }

  /// Fakes: seeds the sample memos. Then, when there is a connection: loads the list and follows the server's events
  /// until the app's task is cancelled. After a connection change Settings and Stats reload too.
  func start() async {
    // swiftlint:disable:previous cyclomatic_complexity function_body_length - one decision in order, a split for the number alone hides it
    // On its own task in production: a slow answer holds nothing else back.
    if mode == .production { Task { await call.refreshOffer() } }
    if simulatesOffline, let fakeAPI {
      for endpoint in [FakeAPIClient.Endpoint.createTextMemo, .createMemo] {
        await fakeAPI.enqueueFailure(.transport(.notConnectedToInternet), for: endpoint)
      }
    }
    if let fakeAPI {
      // `-IrisPresets`: the fake server offers the sample presets, so the chip shows (off otherwise: no screen changes for a test that does not ask).
      if ProcessInfo.processInfo.arguments.contains("-IrisPresets") { await fakeAPI.setPresets(SampleData.presets) }
      // `-IrisFakeListDown`: set before the rows exist, so no load of the launch brings any.
      if ProcessInfo.processInfo.arguments.contains(SampleData.listDownArgument) {
        await fakeAPI.setListDown(true)
        var token: Int32 = 0
        notify_register_dispatch(SampleData.listBackSignal, &token, .main) { _ in
          Task { await fakeAPI.setListDown(false) }
        }
      }
      if ProcessInfo.processInfo.arguments.contains(SampleData.threadDownArgument) {
        await fakeAPI.setThreadDown(true)
        var token: Int32 = 0
        notify_register_dispatch(SampleData.threadBackSignal, &token, .main) { _ in
          Task { await fakeAPI.setThreadDown(false) }
        }
      }
      await SampleData.seed(fakeAPI, now: sampleNow)
      isSeeded = true
      if seedsAgents { await SampleData.seedAgents(fakeAPI, now: sampleNow) }
      // `-IrisFakeCallScript`: the next call hears a sentence, answers it and shows a progress line (the call screen's pictures).
      // `-IrisFakeCallDelay <s>` holds the script back, so a picture can be taken of the call before it.
      let arguments = ProcessInfo.processInfo.arguments
      // `-IrisFakeNoCalls`: the fake server takes no calls. Read before `-IrisStartCall` below asks.
      if arguments.contains("-IrisFakeNoCalls") { await fakeAPI.setCallsOffered(false) }
      // `-IrisFakeFactory`: the fake server knows a factory, so "Send to a chat" is offered (its chats do not answer).
      if arguments.contains("-IrisFakeFactory") {
        await fakeAPI.setFactory("https://factory.invalid")
        await factory.refreshAddress()
      }
      await call.refreshOffer()
      // The cost an ended call's Details show on the fake.
      await fakeAPI.setCallCost(
        CallCost(voiceUsd: 0.1075, hermesUsd: 0.399, totalUsd: 0.5065, complete: true, turns: 1, incompleteTurns: 0))
      if arguments.contains("-IrisFakeCallScript") {
        let seconds = arguments.firstIndex(of: "-IrisFakeCallDelay")
          .flatMap { arguments.indices.contains($0 + 1) ? Double(arguments[$0 + 1]) : nil }
        await fakeAPI.setCallScript(
          .init(
            owner: "Wie sieht mein Tag aus?", voice: "Du hast heute zwei Termine, die Übersicht steht im Gespräch.",
            activity: "Ich schaue in den Kalender", delay: seconds.map { .seconds($0) } ?? .milliseconds(400)))
      }
      if ProcessInfo.processInfo.arguments.contains(SampleData.postsArgument) {
        await SampleData.seedPosts(fakeAPI, now: sampleNow)
        if ProcessInfo.processInfo.arguments.contains(SampleData.readElsewhereArgument) {
          // Another device reads the conversation: `thread.updated` reaches the list the way the server's would.
          var token: Int32 = 0
          notify_register_dispatch(SampleData.readElsewhereSignal, &token, .main) { _ in
            Task { await fakeAPI.readElsewhere(thread: SampleData.postThreadID) }
          }
        }
      }
      if ProcessInfo.processInfo.arguments.contains(SampleData.tallAnswerArgument) {
        await SampleData.seedTallAnswer(fakeAPI, now: sampleNow)
      }
      if let link = launchLink {
        launchLink = nil
        router.open(link)
      }
      // `-IrisStartCall`: the Hermes-anrufen intent's own path, for the UI test (an intent cannot be performed from one).
      if ProcessInfo.processInfo.arguments.contains("-IrisStartCall") {
        Task { try? await startCallFromIntent() }
      }
      if let askID = launchAskID {
        launchAskID = nil
        router.openAsk(askID)
      }
    }
    // Cached media that outlived its memo (deleted elsewhere, or while the app was gone) does not pile up.
    MediaDownloader.shared.sweepStale()
    // An unreadable Keychain says nothing about the server: what is saved on this device stays as it is.
    guard !isKeychainUnreadable else {
      await logLaunchOnce()
      return
    }
    // Before the guard: a removed connection leaves nothing of the old server either.
    let server = connection?.credentials?.serverKey
    if isServerUnknown, let server {
      isServerUnknown = false
      await historySnapshots.adopt(server: server)
    }
    await historySnapshots.use(server: server)
    await agents.use(server: server)
    guard isConfigured else {
      await logLaunchOnce()
      return
    }
    // Loads the saved queue and sends what is due: items left over from the last session, or from before a connection change.
    await outbox.resume()
    heldReplies.resume()
    Task {
      await factory.refreshAddress()
      await sendLeftoverFactorySends()
    }
    // The presets and the list load beside the event stream, which opens below without waiting for either.
    async let presetsLoad: Void = presets.refresh()
    // An outbox that cannot be opened says nothing about its deletes: the persisted hidden ids are left as they are.
    if let pending = await outbox.pendingDeletionIDs() { history.reconcileHidden(pendingDeletions: pending) }
    await logLaunchOnce()
    liveActivity.snapshot(reason: "launch")
    // A take's Live Activity does not outlive its process: end the ones the last run left in a client phase. Off to the side:
    // its server lookups never hold up the list.
    let orphans = Task {
      await liveActivity.endOrphans()
      liveActivity.snapshot(reason: "launch_swept")
    }
    defer { orphans.cancel() }
    if connectionRevision > 0 {
      await settings.load()
      await stats.load()
    }
    // Asks and pins follow the same stream as History; the stream is opened here so no event is missed, and the first load
    // runs off to the side so it never holds up the list.
    let events = history.liveEvents()
    let followsAgents = Task {
      await agents.load(joins: true)
      await agents.observe(events)
    }
    defer { followsAgents.cancel() }
    let callEvents = history.liveEvents()
    let followsCall = Task { await call.observe(callEvents) }
    defer { followsCall.cancel() }
    async let listLoad: Void = history.load(joins: true)
    // Coming to the front and a network change reconnect the event stream at once.
    let triggers: AsyncStream<Void> =
      mode == .production
      ? ReconnectTriggers.stream(
        notifications: [(NotificationCenter.default, UIApplication.didBecomeActiveNotification)],
        paths: ReconnectTriggers.systemPaths())
      : AsyncStream { $0.finish() }
    async let reconnects: Void = history.reconnect(on: triggers)
    await history.observeEvents()
    _ = await (reconnects, presetsLoad, listLoad)
  }

  private var hasLoggedLaunch = false
  /// What the last `app.launch` / `outbox.state` found: the queue was open.
  private var lastOutboxState = true

  /// `app.launch`, once per process: why it started, what the last run was doing when it ended, and what the queue and the
  /// set-aside folder hold (a kill without a crash report shows as files in there).
  private func logLaunchOnce() async {
    guard !hasLoggedLaunch else { return }
    hasLoggedLaunch = true
    let aside = await outbox.setAside()
    let log = DeviceLog.shared
    var attributes = await outboxStateAttributes(aside: aside)
    attributes["launch.reason"] = .string(
      UIApplication.shared.applicationState == .background ? "background_launch" : "user")
    attributes["previous.phase"] = .string(log.previousPhase)
    attributes["previous.exit"] = "unknown"
    attributes["mode"] = .string(mode == .fake ? "fake" : "production")
    attributes.merge(LaunchTiming.shared.launchAttributes) { current, _ in current }
    log.event("app.launch", attributes)
    // The server never hears of a file in the set-aside folder: one record each, read off the main actor.
    await log.recordQuarantine(aside.recordings + aside.queueFiles)
  }

  /// The queue as the log reports it: its state, and its item count only when it could be read.
  private func outboxStateAttributes(aside: SetAsideSummary) async -> [String: AttributeValue] {
    let available = await outbox.isAvailable()
    let unreadable = available ? false : await outbox.isUnreadable()
    let items = available ? await outbox.queuedItems().count : 0
    lastOutboxState = available
    return OutboxStateRecord.attributes(
      available: available, unreadable: unreadable, items: items, quarantined: aside.count)
  }

  /// The launch found the queue closed or unreadable: say so again when it opens, so the record that read "unavailable" is not
  /// the last word.
  private func reportOutboxRecovery() async {
    guard !lastOutboxState else { return }
    let attributes = await outboxStateAttributes(aside: await outbox.setAside())
    guard lastOutboxState else { return }
    DeviceLog.shared.event("outbox.state", attributes.merging(["reason": "recovered"]) { current, _ in current })
  }

  // MARK: CaptureIntentHandler

  /// Starts a take in `hermes` mode with its Live Activity: what the Control (`OpenRecorderIntent`, in the foreground), Siri and the
  /// Shortcuts app (`StartMemoIntent`) run. A failure is shown in the app too: the control's press must never end in silence.
  func startMemo() async throws {
    try await startTake(mode: .hermes)
  }

  /// The Transcribe control's start (`OpenTranscribeRecorderIntent`): a `transcribe` take, otherwise like ``startMemo()``.
  func startTranscribeMemo() async throws {
    try await startTake(mode: .transcribe)
  }

  /// The Shortcuts / Siri start (`StartMemoIntent`): with the app not active the Live Activity is requested before the audio
  /// session (``TakeController/start(mode:threadID:source:activityFirst:)``). The Control's `OpenRecorderIntent` and an app in the
  /// foreground start in today's order.
  func startMemoFromShortcut() async throws {
    try await startTake(mode: .hermes, fromShortcut: true)
  }

  /// The Shortcut's start after the system refused the background one and the intent continued in the foreground: today's
  /// order, with the same localized recorder errors as ``startMemoFromShortcut()``.
  func startMemoFromShortcutInForeground() async throws {
    try await startTake(mode: .hermes, fromShortcut: true, activityFirst: false)
  }

  /// The Shortcuts / Siri start of a transcript (`StartTranscribeIntent`), otherwise like ``startMemoFromShortcut()``.
  func startTranscribeMemoFromShortcut() async throws {
    try await startTake(mode: .transcribe, fromShortcut: true)
  }

  func startTranscribeMemoFromShortcutInForeground() async throws {
    try await startTake(mode: .transcribe, fromShortcut: true, activityFirst: false)
  }

  private func startTake(mode: MemoMode, fromShortcut: Bool = false, activityFirst: Bool? = nil) async throws {
    let activityFirst = activityFirst ?? (fromShortcut && !isAppActive())
    do {
      // The controller would join the running take, whose memo may take the other road. A call holds the claim too; the
      // controller refuses that one itself.
      if fromShortcut, takeController.captureActive, !takeController.callRunning() {
        let running = await takeController.runningMode()
        if mode == .transcribe || running == .transcribe { throw StartMemoError.takeRunning }
      }
      // A conversation on top continues that thread; anywhere else this is a new memo.
      let threadID = TakeThreadBinding.threadID(for: mode, presence: presence.current)
      try await takeController.start(mode: mode, threadID: threadID, source: "intent", activityFirst: activityFirst)
    } catch StartMemoError.backgroundStartRefused {
      // The intent continues in the foreground, or shows this: the take screen has nothing to say yet.
      throw StartMemoError.backgroundStartRefused
    } catch {
      take.reportStartFailure(error)
      throw fromShortcut ? Self.startError(for: error) : error
    }
  }

  /// What a Shortcut shows for a start that failed: a recorder or audio session failure in words, anything else as it is.
  private static func startError(for error: any Error) -> any Error {
    switch error as? CaptureError {
    case .sessionFailure, .sessionRefused, .engineFailure, .recordingFailed: StartMemoError.recordingFailed
    default: error
    }
  }

  /// Reply by voice (the notification action, a `focus=voice` link): a foreground Hermes take that continues `threadID`.
  /// A failure is shown on the take model, like ``startTake(mode:fromShortcut:activityFirst:)``.
  func startReplyByVoice(threadID: String) async {
    do {
      try await takeController.start(mode: .hermes, threadID: threadID, source: "notification", activityFirst: false)
    } catch {
      take.reportStartFailure(error)
    }
  }

  /// Ends the take and sends it: the Live Activity's Stop.
  func endTake(memoID: String?) async throws {
    take.reportCutShort(try await takeController.stop(source: "island", ifMemo: memoID))
  }

  func toggleTakePause(memoID: String?) async {
    await takeController.togglePause(source: "island", ifMemo: memoID)
  }

  func switchTakeInput() async throws {
    try await takeController.switchToNextInput(source: "island")
  }

  /// Ends the take the intent started: the memo is finished in the outbox. `nil` when there is none, or nothing was said.
  @discardableResult
  func stopMemo() async throws -> TakeResult? {
    let result = try await takeController.stop(source: "intent")
    take.reportCutShort(result)
    return result
  }

  // MARK: CallIntentHandler

  /// Hermes anrufen: a new call. The call screen is the answer; a refusal is the alert of the root, and the intent says so too.
  func startCallFromIntent() async throws {
    // A cold launch performs the intent before `start()` has asked: a stored "no" is checked again first.
    if !call.isOffered && !call.isActive { await call.refreshOffer() }
    guard call.isOffered || call.isActive else {
      call.failure = CallWords.notAvailable
      throw CallIntentError.notAvailable
    }
    await call.start()
    if call.failure != nil { throw CallIntentError.notStarted }
  }

  /// The call model on the adapters of the mode: fakes (no network, no microphone, no system call screen) or CallKit with WebRTC.
  /// `-IrisFakeCallSpeaker you|hermes` sets who the fake meter hears, `-IrisFakeCallMicDenied` refuses the microphone.
  private static func makeCall(
    // swiftlint:disable:previous function_parameter_count - each argument is a separate collaborator
    arguments: [String], fake: FakeAPIClient?, production: ReconfigurableAPIClient?, take: TakeModel,
    controller: TakeController, isUnreadable: @escaping () -> Bool,
    openConversation: @escaping CallModel.OpenConversation
  ) -> CallModel {
    // The claim too: it is set the moment a take starts, before the session's first snapshot says it is capturing.
    let isRecording: () -> Bool = { [take, controller] in take.isCapturing || controller.captureActive }
    let claim: () -> Int = { [controller] in controller.claimCapture() }
    let release: (Int) async -> Void = { [controller] in await controller.releaseCapture($0) }
    if let fake {
      let speaker = arguments.firstIndex(of: "-IrisFakeCallSpeaker")
        .flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
      let levels =
        switch speaker {
        case "you": CallLevels(you: 0.6, hermes: 0)
        case "hermes": CallLevels(you: 0, hermes: 0.6)
        default: CallLevels()
        }
      let micDenied = arguments.contains("-IrisFakeCallMicDenied")
      return CallModel(
        api: fake, system: FakeCallSystem(),
        makeMedia: { FakeCallMedia(levels: levels, tonePlayer: CallTonePlayer()) }, isConfigured: { true },
        requestPermission: { !micDenied }, isRecording: isRecording, claimAudio: claim, releaseAudio: release,
        openConversation: openConversation, serverKey: { "fake" })
    }
    return CallModel(
      api: production ?? ReconfigurableAPIClient(credentials: nil), system: CallKitSystem(),
      makeMedia: { WebRTCCallMedia() }, isConfigured: { production?.serverKey != nil }, isUnreadable: isUnreadable,
      requestPermission: { await AVAudioApplication.requestRecordPermission() }, isRecording: isRecording,
      claimAudio: claim, releaseAudio: release, openConversation: openConversation,
      serverKey: { production?.serverKey }, offers: UserDefaultsCallOfferStore())
  }

  // MARK: AskIntentHandler

  func ask(_ text: String) async throws -> IntentAnswer {
    retryConnection()
    guard !isKeychainUnreadable else { throw AskIntentError.keychainUnreadable }
    guard isConfigured else { throw AskIntentError.notConfigured }
    let id = MemoID()
    // Siri speaks this answer: the app in the foreground does not read it out as well.
    spokenReplies.leave(id.wireID, toSiri: true)
    defer { spokenReplies.leave(id.wireID, toSiri: false) }
    let answer = try await IntentQuestion(api: api, outbox: outbox).ask(text, id: id)
    if case .answer = answer { spokenReplies.markSpoken(id.wireID) }
    return answer
  }

  // MARK: ConversationIntentHandler

  /// History's list as it is loaded; one page of its own when there is none, or a filter or the Transcripts scope narrows it.
  func conversations() async throws -> [ConversationEntity] {
    try await conversationRows().map { ConversationEntity(id: $0.rowID, title: $0.listHeadline) }
  }

  func conversations(ids: [String]) async throws -> [ConversationEntity] {
    let listed = try await conversations()
    var found: [ConversationEntity] = []
    for id in ids {
      if let known = listed.first(where: { $0.id == id }) {
        found.append(known)
      } else if let memo = try await conversationMemo(id: id) {
        found.append(ConversationEntity(id: id, title: memo.listHeadline))
      }
    }
    return found
  }

  /// Asks the server first: the router drops a link it cannot resolve without a word, and the shortcut has to say so.
  func openConversation(id: String) async throws {
    try requireConnection()
    let row = history.items.first { $0.rowID == id }
    guard let memo = try await conversationMemo(id: row?.id ?? id) else { throw ConversationIntentError.gone }
    router.open(ConversationLink(memoID: memo.id))
  }

  private func requireConnection() throws {
    retryConnection()
    guard !isKeychainUnreadable else { throw ConversationIntentError.keychainUnreadable }
    guard isConfigured else { throw ConversationIntentError.notConfigured }
  }

  private func conversationRows() async throws -> [Memo] {
    try requireConnection()
    let loaded = history.loadedFilters?.plainScope
    if history.savedAt == nil, loaded == .chats || loaded == .all { return history.items.filter(\.isConversation) }
    var filters = HistoryFilters()
    filters.scope = .chats
    do {
      return try await api.listMemos(filters.query()).items
        .filter { $0.isConversation && !history.hidden.contains($0.id) }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw ConversationIntentError.notLoaded
    }
  }

  /// The memo a conversation is opened by; `nil` when it was deleted.
  private func conversationMemo(id: String) async throws -> Memo? {
    do {
      let memo = try await fetchMemo(id: id)
      return memo.isDeleted ? nil : memo
    } catch let error as APIError {
      if error.isNotFound { return nil }
      throw ConversationIntentError.notLoaded
    }
  }

  // MARK: PlaybackIntentHandler

  /// Speaks the reply of `memoID` (the Play intent): the memo is fetched fresh, so a reply that finished while the app was
  /// away is there.
  func playReply(memoID: String) async throws {
    let memo = try await api.memo(id: memoID).memo
    let source = mediaSource()
    guard memo.hasReply, !memo.isDeleted, source.speech(for: memo) != nil else { throw PlayReplyError.noReply }
    guard await speech.play(memo, source: source) else { throw PlayReplyError.busy }
  }

  /// What the viewer needs for an artifact of the list: the memo's own record of it (its size and fence index).
  func viewerRequest(for item: ArtifactItem) async -> ArtifactViewerRequest? {
    await ArtifactViewerLookup.request(for: item, api: api)
  }

  func makeGallery() -> ArtifactGalleryModel { ArtifactGalleryModel(client: api) }

  var places: PlaceKeeping {
    PlaceKeeping(
      store: placeStore,
      server: { [mode, connection, placeFakeKey] in mode == .fake ? placeFakeKey : connection?.credentials?.serverKey },
      local: { [weak self] id in await self?.knownMemo(id: id) })
  }

  /// A memo History lists, or one of the rows the last run saved.
  private func knownMemo(id: String) async -> Memo? {
    // A start asks at once; the fake server has nothing to fetch before its samples are seeded.
    while mode == .fake, !isSeeded {
      guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return nil }
    }
    if let memo = history.memos.first(where: { $0.id == id }) { return memo }
    guard let server = connection?.credentials?.serverKey else { return nil }
    for scope in HistoryScope.allCases {
      if let memo = await historySnapshots.load(scope, server: server)?.rows.first(where: { $0.id == id }) {
        return memo
      }
    }
    return nil
  }

  /// The memo of a deep link that History's list does not hold (a cold launch, an old memo).
  func fetchMemo(id: String) async throws -> Memo {
    try await api.memo(id: id).memo
  }

  /// The media routes for the connection saved right now, so a detail opened after a change uses the new token.
  private func mediaSource() -> any MemoMediaSource {
    switch mode {
    case .fake: FakeMediaSource()
    case .production: Self.mediaSource(for: connection?.credentials)
    }
  }

  private static func mediaSource(for saved: ConnectionCredentials?) -> any MemoMediaSource {
    saved.map { AuthenticatedMediaSource(baseURL: $0.serverURL, bearerToken: $0.token) } ?? UnavailableMediaSource()
  }

  /// The app came to the foreground: what waited out a backoff while it was away is tried now. Fakes keep their queue as
  /// it is (a UI test reads a queued item).
  func foregrounded() async {
    retryConnection()
    liveActivity.snapshot(reason: "foreground")
    guard mode == .production, isConfigured else { return }
    Task { await call.refreshOffer() }
    Task {
      await factory.refreshAddress()
      await sendLeftoverFactorySends()
    }
    await outbox.resume()
    heldReplies.resume()
    await reportOutboxRecovery()
    // The stream says so only once it is back; without a connection the Agents tab marks what it shows as old now.
    // At a launch this runs beside the start's own load, so it takes that one's answer.
    await agents.load(joins: true)
    // A follower does not poll while the app is suspended: look at the handed-over activities again.
    await liveActivity.endOrphans()
  }

  /// The app left the screen and is about to be suspended: a handed-over Live Activity nobody can move on is ended for the
  /// system to remove (a suspended app polls nothing, and a build without push never gets the server's `end`).
  func backgrounded() async {
    liveActivity.snapshot(reason: "background")
    guard mode == .production else { return }
    // Without a grace period the suspension would cut the `end` off; it needs a moment, not a service.
    let application = UIApplication.shared
    // A box, because the expiry handler needs the id that only `beginBackgroundTask` returns.
    let task = BackgroundTaskBox()
    task.id = application.beginBackgroundTask(withName: "liveactivity.end") {
      application.endBackgroundTask(task.id)
    }
    await liveActivity.endUnreachable()
    if task.id != .invalid { application.endBackgroundTask(task.id) }
  }

  private func connectionChanged() {
    let saved = connection?.credentials
    reconfigurable?.reconfigure(saved)
    // Before any load: the first server after an unreadable start is not another server (the history store: `start`).
    if isServerUnknown, let server = saved?.serverKey { agents.adopt(server: server) }
    // The same client, but a request still out went to the connection just left: its answer is not this one's.
    presets.use(client: api)
    if saved != nil { Task { [outbox] in await outbox.connectionSaved() } }
    DeviceLog.shared.serverChanged(saved?.serverURL)
    connectionRevision += 1
  }

  /// The real recorder, session and route manager, with the queue and the segment files in Application Support.
  private static func productionStack(
    client: ReconfigurableAPIClient, created: CreatedMemoLog
  ) -> (stack: CaptureStack, canRecord: Bool, preview: LivePreviewSource?) {
    let root = URL.applicationSupportDirectory.appending(path: "Iris", directoryHint: .isDirectory)
    let captureDirectory = root.appending(path: "capture", directoryHint: .isDirectory)
    let events = DeviceLogCaptureEvents()
    let recorder = try? AVAudioEngineSegmentRecorder(directory: captureDirectory, events: events)
    let segmentFiles = DirectorySegmentFiles(directory: captureDirectory)
    let stack = CaptureStack(
      .init(
        session: AVAudioSessionController(events: events), routes: AVAudioSessionRouteManager(events: events),
        recorder: recorder ?? UnavailableSegmentRecorder(), clock: SystemCaptureClock(),
        store: JSONFileOutboxStore(fileURL: root.appending(path: "outbox.json"), segmentDirectory: captureDirectory),
        uploader: ObservedSegmentUploader(APIOutboxUploader(client: client, created: created, keeping: segmentFiles)),
        events: events, segmentFiles: segmentFiles, imageDirectory: captureDirectory, serverKey: { client.serverKey },
        appActivity: UIKitAppActivity()))
    return (stack, recorder != nil, recorder.map { .speech(tap: $0) })
  }
}
