import IrisCapture
import IrisCore
import IrisUI
import SwiftUI

@main
struct IrisApp: App {
  @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var pushDelegate
  @State private var root = CompositionRoot(credentials: IrisApp.connectionStore())
  @Environment(\.scenePhase) private var scenePhase

  init() {
    // Made here: iOS drops the prewarm marker once the launch is over.
    _ = LaunchTiming.shared
    IntentEvents.sink = DeviceLogIntentSink()
    DeviceLog.shared.start()
    if !FakeCapture.isRequested() { MetricKitRelay.shared.start() }
  }

  /// The Keychain, except in a Debug demo run (`-IrisDemoServer`, `DemoConnection`).
  private static func connectionStore() -> any CredentialStore {
    DemoConnection.store() ?? KeychainCredentialStore()
  }

  var body: some Scene {
    WindowGroup {
      #if DEBUG
        if let sample = ArtifactSample.requested() {
          ArtifactSampleScreen(sample: sample)
        } else {
          rootView.preferredColorScheme(DemoConnection.colorScheme())
        }
      #else
        rootView
      #endif
    }
  }

  private var rootView: some View {
    RootView(
      history: root.history, isConfigured: root.isConfigured,
      retryKeychain: root.isKeychainUnreadable ? { root.retryConnection() } : nil, take: root.take, call: root.call,
      stats: root.stats,
      agents: root.agents, makeGallery: root.makeGallery, makeViewer: root.viewerRequest(for:),
      artifacts: root.artifacts,
      settings: root.settings,
      diagnostics: root.diagnostics, micRules: root.micRules, spokenReplies: root.spokenReplies,
      presetEditor: root.presetEditor,
      connectionForm: root.connectionForm, startsOnSettings: root.opensOnSettings, startsOn: root.launchSection,
      opens: root.launchScreen, makeDetail: root.detailModel(for:), makeComposer: root.composerModel(for:),
      makeThread: root.threadModel(for:), router: root.router, presence: root.presence,
      startReplyByVoice: { threadID in Task { await root.startReplyByVoice(threadID: threadID) } },
      fetchMemo: root.fetchMemo(id:), whatsNew: root.whatsNew, places: root.places
    )
    .onOpenURL { url in
      if let record = FactoryRecordLink(url: url) {
        Task { await root.recordForFactory(record.target) }
        return
      }
      guard let link = ConversationLink(url: url) else {
        DeviceLog.shared.event("ui.route", ["opened": false, "reason": "unknown_url"])
        return
      }
      root.router.open(link)
    }
    // Handoff from the owner's other device, on a running app and on a cold start.
    .onContinueUserActivity(ConversationActivity.type) { root.continueActivity($0) }
    .task {
      pushDelegate.attach(router: root.router, presence: root.presence, play: { try await root.playReply(memoID: $0) })
    }
    .environment(\.replyImageStore, root.replyImages)
    .environment(\.artifactStore, root.artifacts)
    .environment(\.factoryConsole, root.factory.base)
    .environment(root.presets)
    .environment(root.factory)
    .environment(root.heldReplies)
    .replyLinks()
    .onReceive(
      NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
    ) { _ in
      root.retryConnection()
    }
    .task { DeviceLog.shared.sceneChanged(to: scenePhase.telemetryName) }
    .task(id: root.connectionRevision) { await root.start() }
    .task(id: root.connectionRevision) { await PushRegistrar.shared.connectionChanged() }
    .onChange(of: scenePhase) { _, phase in
      DeviceLog.shared.sceneChanged(to: phase.telemetryName)
      root.spokenReplies.isForeground = phase == .active
      if phase != .active {
        root.drafts.flush()
        Task { await root.historySnapshots.flush() }
      }
      if phase == .background {
        LaunchTiming.shared.skipFirstRows()
        Task { await root.backgrounded() }
      }
      guard phase == .active else { return }
      Task { await root.foregrounded() }
      Task { await PushRegistrar.shared.foregrounded() }
    }
  }
}

extension ScenePhase {
  /// The name `app.lifecycle` and the ambient `app.state` carry.
  var telemetryName: String {
    switch self {
    case .active: "active"
    case .inactive: "inactive"
    case .background: "background"
    @unknown default: "unknown"
    }
  }
}
