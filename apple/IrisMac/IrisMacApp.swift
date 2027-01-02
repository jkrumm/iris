import AppKit
import IrisCore
import IrisUI
import SwiftUI

/// A Dock click on the running app: SwiftUI has no hook for it, AppKit sends it to the delegate.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
  /// Set once by ``IrisMacApp``; returns whether it handled the reopen.
  @MainActor static var onReopen: (() -> Void)?

  /// Set once by ``IrisMacApp``: the `iris://` URLs the system hands the app.
  @MainActor static var onOpenURLs: (([URL]) -> Void)?

  /// Set once by ``IrisMacApp``: a Handoff activity; returns whether it was ours.
  @MainActor static var onContinue: ((NSUserActivity) -> Bool)?

  /// SwiftUI's `onContinueUserActivity` is reported not to fire on macOS, and the main window may be closed: this one always
  /// answers.
  @MainActor func application(
    _ application: NSApplication, continue userActivity: NSUserActivity,
    restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
  ) -> Bool {
    Self.onContinue?(userActivity) ?? false
  }

  @MainActor func application(_ application: NSApplication, open urls: [URL]) {
    Self.onOpenURLs?(urls)
  }

  @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    guard let onReopen = Self.onReopen else { return true }
    onReopen()
    return false
  }
}

@main
struct IrisMacApp: App {
  @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
  @State private var root: MacCompositionRoot
  /// ⌘Tab and the Dock while a real window is open.
  private let activation = MacActivationPolicy()

  init() {
    // swiftlint:disable:previous function_body_length - one sequence, a split for the number alone hides it
    // Sparkle only on a real launch: fake runs (screenshots, tests) get no updater, no network, no window.
    let isFake = ProcessInfo.processInfo.arguments.contains(MacCompositionRoot.fakeDataArgument)
    // The screenshot proof shows Settings' version and update state, so its fake run gets a scripted engine.
    #if DEBUG
      let scriptedEngine: ScriptedUpdateEngine? =
        isFake && ProcessInfo.processInfo.arguments.contains(MacSnapshotRun.argument)
        ? ScriptedUpdateEngine(status: .upToDate) : nil
    #else
      let scriptedEngine: ScriptedUpdateEngine? = nil
    #endif
    let updateEngine: (any UpdateEngine)?
    // The demo run (`-IrisDemoServer`) has no updater either: no Sparkle, no network beyond its own server.
    let isDemo = DemoConnection.credentials() != nil
    if isFake || isDemo {
      updateEngine = scriptedEngine
    } else {
      updateEngine = SparkleUpdateEngine()
    }
    let root = MacCompositionRoot(updateEngine: updateEngine)
    _root = State(initialValue: root)
    root.installNotificationClicks()
    root.installReconnectTriggers()
    root.installSnapshotFlush()
    root.installHotkey()
    root.installServices()
    root.installIntents()
    root.installLaunchDetection()
    root.startTelemetry()
    root.installPresence()
    root.installCallTriggers()
    // The list and the event stream run from launch, popover open or not: a notification per finished memo needs them.
    root.begin()
    activation.install()
    // `iris://debug/shot`: pictures of the app's own windows, only while the owner's default allows them.
    let shots = MacShots(root: root)
    root.router.openShot = { shots.open([$0]) }
    MacAppDelegate.onOpenURLs = { [root] urls in root.router.open(urls) }
    MacAppDelegate.onContinue = { [root] activity in root.continueActivity(activity) }
    MacAppDelegate.onReopen = { [root] in
      // The main window is asked for in every case: SwiftUI opens it, or raises it above Settings and the other windows.
      switch MacActivationPolicy.reopenAction(mainWindowOpen: root.isWindowOpen, needsOnboarding: root.needsOnboarding)
      {
      case .openMain, .raiseMain: root.showMainWindow(source: "dock")
      case .openOnboarding: root.showOnboarding(source: "dock")
      }
    }
    // The screenshot proof exists in Debug builds only (it reaches for a private window capture), and only on the fake composition.
    #if DEBUG
      if root.mode == .fake || isDemo,
        let snapshot = MacSnapshotRun(
          arguments: ProcessInfo.processInfo.arguments, root: root, updateEngine: scriptedEngine)
      {
        Task { await snapshot.run() }
      }
      // The CI check of the live shots wants a pin, so its viewer is pictured too.
      if root.mode == .fake, ProcessInfo.processInfo.arguments.contains("-IrisMacSampleAgents") {
        Task {
          await root.seedSampleAgents()
          await root.loadAgents()
        }
      }
    #endif
  }

  var body: some Scene {
    MenuBarExtra {
      MacMenuPanel(root: root)
        .environment(\.basaltDensity, .desktop)
    } label: {
      MenuBarLabel(root: root)
    }
    .menuBarExtraStyle(.window)

    // The main window: sidebar, memo list and the selected memo. Opened by the popover, a clicked banner and onboarding.
    Window(String(localized: "Iris", comment: "Main window title"), id: MacWindowID.main) {
      MacMainWindow(root: root)
        .environment(\.basaltDensity, .desktop)
        .onContinueUserActivity(ConversationActivity.type) { root.continueActivity($0) }
    }
    .defaultSize(width: Theme.Spacing.windowWidth, height: Theme.Spacing.windowHeight)
    .windowResizability(.contentMinSize)
    .defaultLaunchBehavior(.suppressed)
    .commands { MacCommands(root: root) }
    // A URL is the app delegate's (`MacRouter`): it opens no window by itself. Every window scene declines, else SwiftUI hands the
    // event to the next one. This window alone takes a Handoff activity (`targetContentIdentifier`).
    .handlesExternalEvents(matching: [ConversationActivity.type])

    // First launch with nothing saved, and the popover's connect prompt.
    Window(String(localized: "Welcome to Iris", comment: "Onboarding window title"), id: MacWindowID.onboarding) {
      MacOnboardingView(root: root, model: root.connectionForm, tester: root.connectionTest)
        .environment(\.basaltDensity, .desktop)
    }
    .windowResizability(.contentSize)
    .defaultLaunchBehavior(.suppressed)
    .handlesExternalEvents(matching: [])

    // After an update: what changed since the version this Mac had. Opened by the menu-bar label once the launch is calm.
    Window(String(localized: "What's new", comment: "Window title of the What's new window"), id: MacWindowID.whatsNew)
    {
      MacWhatsNewWindow(presenter: root.whatsNew)
        .environment(\.basaltDensity, .desktop)
    }
    .windowResizability(.contentSize)
    .defaultLaunchBehavior(.suppressed)
    .handlesExternalEvents(matching: [])

    // A reply's chart, table or document at reading size: one window per artifact, opened by a card's Open.
    WindowGroup(
      String(localized: "Document", comment: "Window title of an opened reply artifact"), id: MacWindowID.artifact,
      for: ArtifactViewerRequest.self
    ) { $request in
      if let request {
        ArtifactViewer(request: request)
          .navigationTitle(
            request.asset.kind == .show
              ? ArtifactLabels.title(for: request.asset)
              : (request.asset.title
                ?? String(localized: "Document", comment: "Window title of an opened reply artifact"))
          )
          .environment(\.artifactStore, root.artifacts)
          .environment(\.basaltDensity, .desktop)
      }
    }
    .defaultSize(width: 640, height: 520)
    .defaultLaunchBehavior(.suppressed)
    .handlesExternalEvents(matching: [])

    // ⌘, : the native tabbed Settings window.
    Settings {
      MacSettingsView(root: root)
        .environment(\.basaltDensity, .desktop)
    }

    // The panel as a regular window, only for screenshots: a menu-bar popover cannot be opened without a click.
    Window(String(localized: "Iris panel", comment: "Window title of the verification panel"), id: "panel") {
      MacMenuPanel(root: root)
        .environment(\.basaltDensity, .desktop)
    }
    .windowResizability(.contentSize)
    .defaultLaunchBehavior(
      ProcessInfo.processInfo.arguments.contains(MacCompositionRoot.panelWindowArgument) ? .presented : .suppressed
    )
    .handlesExternalEvents(matching: [])
  }
}

/// The menu-bar icon. It is the one view that always exists, so it opens the windows when the popover, a clicked notification
/// or the onboarding asks for one, and the onboarding window at launch while nothing is saved.
private struct MenuBarLabel: View {
  let root: MacCompositionRoot
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  /// The waveform; while a take runs, white on a red rounded square (`.extra.rec` in the mockup). A coloured image, not a
  /// template, because the menu bar tints templates itself.
  @ViewBuilder private var icon: some View {
    if root.recording.isRecording {
      // swiftlint:disable:next accessibility_label_for_image - `body` labels the whole menu-bar item
      Image(nsImage: Self.recordingIcon)
    } else if root.hasOpenAsk {
      // swiftlint:disable:next accessibility_label_for_image - `body` labels the whole menu-bar item
      Image(nsImage: Self.askIcon)
    } else {
      // swiftlint:disable:next accessibility_label_for_image - `body` labels the whole menu-bar item
      Image(systemName: "waveform")
    }
  }

  /// The waveform with a small dot at its corner while a question is open. A template like the plain icon, so the menu bar tints
  /// it for light, dark and a busy wallpaper; a ring cut out around the dot keeps it apart from the waveform.
  private static let askIcon: NSImage = {
    let symbol = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
    let size = NSSize(width: (symbol?.size.width ?? 18) + 2, height: 18)
    let image = NSImage(size: size, flipped: false) { rect in
      symbol?.draw(
        at: NSPoint(x: 0, y: (rect.height - (symbol?.size.height ?? 0)) / 2), from: .zero, operation: .sourceOver,
        fraction: 1)
      let dot = NSRect(x: rect.width - 7, y: rect.height - 7, width: 7, height: 7)
      NSGraphicsContext.current?.compositingOperation = .clear
      NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
      NSGraphicsContext.current?.compositingOperation = .sourceOver
      NSColor.black.setFill()
      NSBezierPath(ovalIn: dot).fill()
      return true
    }
    image.isTemplate = true
    return image
  }()

  private static let recordingIcon: NSImage = {
    let size = NSSize(width: 26, height: 18)
    let image = NSImage(size: size, flipped: false) { rect in
      NSColor.systemRed.setFill()
      NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
      let symbol = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold).applying(.init(paletteColors: [.white])))
      guard let symbol else { return true }
      let origin = NSPoint(x: (rect.width - symbol.size.width) / 2, y: (rect.height - symbol.size.height) / 2)
      symbol.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
      return true
    }
    image.isTemplate = false
    return image
  }()

  var body: some View {
    icon
      .accessibilityLabel(
        root.hasOpenAsk
          ? String(localized: "Iris, a question is waiting", comment: "Menu bar item title while a question is open")
          : String(localized: "Iris", comment: "Menu bar item title")
      )
      .task {
        root.openScene = { scene in
          switch scene {
          case .main: openWindow(id: MacWindowID.main)
          case .artifact(let request): openWindow(id: MacWindowID.artifact, value: request)
          }
        }
        // A link that started the app waited for this view.
        root.router.ready()
      }
      .task {
        guard root.needsOnboarding else { return }
        root.showOnboarding(source: "launch")
      }
      // A launch by the user opens the window (a launch at login stays in the menu bar); `initial` catches a decision made before this view existed.
      .onChange(of: root.launchWindowPending, initial: true) {
        if root.takeLaunchWindow() { open(MacWindowID.main) }
      }
      .onChange(of: root.windowRequest) { open(MacWindowID.main) }
      .onChange(of: root.onboardingRequest) { open(MacWindowID.onboarding) }
      .onChange(of: root.whatsNew.request) { open(MacWindowID.whatsNew) }
      // The launch has settled (a notification click or the hotkey would have shown by now): tell what the update changed.
      .task {
        try? await Task.sleep(for: .milliseconds(2000))
        root.evaluateWhatsNew()
      }
      // The Dock tile carries the conversations with unread posts (the sidebar's Chats entry shows the same number).
      .onChange(of: root.history.unreadChats, initial: true) { root.updateDockBadge() }
      .onChange(of: root.settingsRequest) {
        // An accessory app has no active window to host the scene: activate first.
        NSApp.activate()
        openSettings()
      }
  }

  private func open(_ id: String) {
    openWindow(id: id)
    NSApp.activate()
  }
}
