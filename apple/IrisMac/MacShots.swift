import AppKit
import IrisCore
import IrisUI
import os

/// The live shots: `iris://debug/shot` makes the running app write pictures of its own windows, so a session that reaches the Mac
/// by ssh can look at what the owner sees. `scripts/mac-live-shot` asks for them; how: `docs/validate.md`.
///
/// Only Iris's windows are pictured, and only while the default `IrisDebugShots` is true: any app or web page can open a URL.
nonisolated enum MacShotGate {
  static let defaultsKey = "IrisDebugShots"

  static func accepts(_ url: URL, defaults: UserDefaults) -> Bool {
    url.scheme?.lowercased() == "iris" && url.host() == "debug" && url.path() == "/shot"
      && defaults.bool(forKey: defaultsKey)
  }
}

/// `manifest.json` of one run, written last: its presence says the pictures are complete.
nonisolated struct MacShotManifest: Codable, Equatable {
  static let fileName = "manifest.json"

  struct Picture: Codable, Equatable {
    var file: String
    /// The window's title, else its class.
    var window: String
    /// The sidebar entry of a main window picture, the pin of the viewer's; nil for any other window.
    var scope: String?
    /// `light` or `dark`.
    var appearance: String
    /// `windowServer`: the window as it is composited. `view`: the window server gave one colour, the app drew its content view
    /// (no title bar, no web content).
    var source: String
  }

  var version: String
  var build: String
  var sha: String
  var takenAt: Date
  var pictures: [Picture] = []
  /// What was asked for and is not among the pictures, with the reason.
  var missing: [String] = []

  func write(to directory: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(self).write(to: directory.appending(path: Self.fileName), options: .atomic)
  }
}

/// The folders the runs write into: one per run, named by its time, deleted after a day.
nonisolated struct MacShotFolders {
  static let maxAge: TimeInterval = 24 * 3600

  let root: URL

  /// `~/Library/Caches/<bundle id>/shots`.
  static var standard: MacShotFolders {
    let bundleID = Bundle.main.bundleIdentifier ?? "com.jkrumm.iris.mac"
    return MacShotFolders(
      root: URL.cachesDirectory.appending(path: "\(bundleID)/shots", directoryHint: .isDirectory))
  }

  func prune(now: Date = Date()) {
    let manager = FileManager.default
    let keys: [URLResourceKey] = [.contentModificationDateKey]
    let folders = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)) ?? []
    for folder in folders {
      let modified = try? folder.resourceValues(forKeys: Set(keys)).contentModificationDate
      guard let modified, now.timeIntervalSince(modified) > Self.maxAge else { continue }
      try? manager.removeItem(at: folder)
    }
  }

  func create(now: Date = Date()) throws -> URL {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    // `2026-12-19T20:04:24Z` without the separators, which a path does not want.
    let name = now.formatted(.iso8601).replacing("-", with: "").replacing(":", with: "")
    var folder = root.appending(path: name, directoryHint: .isDirectory)
    var copy = 1
    while FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
      copy += 1
      folder = root.appending(path: "\(name)-\(copy)", directoryHint: .isDirectory)
    }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
  }
}

/// A window the live shots ask SwiftUI to open. Only a view can (`openWindow`), so the menu-bar label hands the root a way to.
enum MacShotScene {
  case main
  case artifact(ArtifactViewerRequest)
}

/// One run: every open window as it is, then the main window on each sidebar entry and the viewer on a pin; the selection the
/// owner had is put back.
@MainActor
final class MacShots {
  /// Debug and fake runs only: quits after the run, so the CI check leaves no app behind.
  static let quitArgument = "-IrisMacShotQuit"
  private static let logger = Logger(subsystem: "com.jkrumm.iris", category: "shots")

  private let root: MacCompositionRoot
  private let defaults: UserDefaults
  private let folders: MacShotFolders
  private(set) var running: Task<Void, Never>?

  init(root: MacCompositionRoot, defaults: UserDefaults = .standard, folders: MacShotFolders = .standard) {
    self.root = root
    self.defaults = defaults
    self.folders = folders
    folders.prune()
  }

  /// A URL opened the app. Ignored unless the gate accepts it; a request during a run is ignored too.
  func open(_ urls: [URL]) {
    guard urls.contains(where: { MacShotGate.accepts($0, defaults: defaults) }), running == nil else { return }
    running = Task { [weak self] in
      await self?.run()
      self?.running = nil
    }
  }

  private func run() async {
    folders.prune()
    let folder: URL
    do {
      folder = try folders.create()
    } catch {
      Self.logger.error("no folder for the shots: \(String(describing: error), privacy: .public)")
      return
    }
    var manifest = MacShotManifest(
      version: Self.info("CFBundleShortVersionString"), build: Self.info("CFBundleVersion"),
      sha: Self.info("IrisBuildSHA"), takenAt: Date())
    shootOpenWindows(into: folder, &manifest)
    // A run that started with the app waits for the menu-bar label to be there.
    for _ in 0..<50 where root.openScene == nil { await pause(.milliseconds(200)) }
    await shootMainWindow(into: folder, &manifest)
    await shootViewer(into: folder, &manifest)
    do {
      try manifest.write(to: folder)
    } catch {
      Self.logger.error("manifest not written: \(String(describing: error), privacy: .public)")
    }
    #if DEBUG
      if root.mode == .fake, ProcessInfo.processInfo.arguments.contains(Self.quitArgument) { NSApp.terminate(nil) }
    #endif
  }

  private func shootOpenWindows(into folder: URL, _ manifest: inout MacShotManifest) {
    // The menu-bar item is a window of the system's kind, not one of ours to look at.
    let open = NSApp.windows.filter {
      $0.isVisible && $0.frame.width > 1 && $0.frame.height > 1 && !$0.className.contains("StatusBar")
    }
    let main = mainWindow()
    for (offset, window) in open.enumerated() {
      let scope = window === main ? root.scope.map(Self.name(of:)) : nil
      shoot(window, as: "open-\(offset + 1)", scope: scope, into: folder, &manifest)
    }
  }

  private func shootMainWindow(into folder: URL, _ manifest: inout MacShotManifest) async {
    let scope = root.scope
    let selected = root.selectedMemoID
    let filters = root.windowHistory.filters
    let existing = mainWindow()
    let wasMiniaturized = existing?.isMiniaturized == true
    if existing == nil { root.openScene?(.main) }
    existing?.deminiaturize(nil)
    guard let window = await window(where: { [self] in mainWindow() }) else {
      manifest.missing.append("main window: it did not open")
      return
    }
    // A window behind others is not composited as it would be seen. The app is not activated: the keyboard stays where it is.
    window.orderFrontRegardless()
    await root.loadAgents()
    await root.windowHistory.loadTopics()
    let entries = MacLibraryScope.plain + root.windowHistory.topics.topics.map { .topic($0.id) }
    for entry in entries {
      root.scope = entry
      // The pins are web pages: they take longer than a list.
      await settle(for: entry == .agents ? .seconds(6) : .seconds(2))
      shoot(window, as: "main-\(Self.name(of: entry))", scope: Self.name(of: entry), into: folder, &manifest)
    }
    root.scope = scope
    root.windowHistory.filters = filters
    await settle(for: .seconds(1))
    root.selectedMemoID = selected
    if existing == nil { window.close() }
    if wasMiniaturized { window.miniaturize(nil) }
  }

  private func shootViewer(into folder: URL, _ manifest: inout MacShotManifest) async {
    guard let pin = root.agents.visiblePins.first(where: { $0.content != nil }),
      let request = PinCard.viewerRequest(for: pin)
    else { return }
    let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
    root.openScene?(.artifact(request))
    let opened = await window {
      NSApp.windows.first {
        $0.isVisible && Self.belongs($0, to: MacWindowID.artifact) && !before.contains(ObjectIdentifier($0))
      }
    }
    // A viewer the owner already had open for this pin is brought forward instead of a new one; it stays open.
    let viewer = opened ?? NSApp.orderedWindows.first { $0.isVisible && Self.belongs($0, to: MacWindowID.artifact) }
    guard let viewer else {
      manifest.missing.append("viewer: no window opened for the pin")
      return
    }
    viewer.orderFrontRegardless()
    await pause(.seconds(6))
    shoot(viewer, as: "viewer", scope: "pin/\(pin.key)", into: folder, &manifest)
    opened?.close()
  }

  private func shoot(
    _ window: NSWindow, as name: String, scope: String?, into folder: URL, _ manifest: inout MacShotManifest
  ) {
    window.displayIfNeeded()
    var source = "windowServer"
    var bitmap = MacWindowCapture.windowImage(window).map(NSBitmapImageRep.init(cgImage:))
    if bitmap?.isSingleColor != false, let drawn = MacWindowCapture.contentBitmap(of: window) {
      bitmap = drawn
      source = "view"
    }
    let file = "\(name).png"
    do {
      guard let png = bitmap?.representation(using: .png, properties: [:]) else {
        manifest.missing.append("\(name): the window gave no picture")
        return
      }
      try png.write(to: folder.appending(path: file))
    } catch {
      manifest.missing.append("\(name): not written")
      return
    }
    let dark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    manifest.pictures.append(
      MacShotManifest.Picture(
        file: file, window: window.title.isEmpty ? window.className : window.title, scope: scope,
        appearance: dark ? "dark" : "light", source: source))
  }

  private func mainWindow() -> NSWindow? {
    NSApp.windows.first { Self.belongs($0, to: MacWindowID.main) && ($0.isVisible || $0.isMiniaturized) }
  }

  /// Whether `window` is one of the scene `id`'s (SwiftUI names them `<id>-AppWindow-<n>`). Not its title: a pushed page (All
  /// artifacts in the Agents view) replaces the main window's.
  private static func belongs(_ window: NSWindow, to id: String) -> Bool {
    guard let identifier = window.identifier?.rawValue else { return false }
    return identifier == id || identifier.hasPrefix("\(id)-")
  }

  /// The window `find` names, once it is on screen; nil after five seconds.
  private func window(where find: () -> NSWindow?) async -> NSWindow? {
    for _ in 0..<50 {
      if let window = find(), window.isVisible { return window }
      await pause(.milliseconds(100))
    }
    return nil
  }

  /// The list's load of the new scope, bounded, then the time the views take to draw it.
  private func settle(for drawing: Duration) async {
    await pause(.milliseconds(300))
    for _ in 0..<100 where root.windowHistory.isLoading { await pause(.milliseconds(100)) }
    await pause(drawing)
  }

  private func pause(_ duration: Duration) async {
    try? await Task.sleep(for: duration)
  }

  private static func name(of scope: MacLibraryScope) -> String {
    switch scope {
    case .topic(let id): "topic-\(id)"
    default: String(describing: scope)
    }
  }

  private static func info(_ key: String) -> String {
    Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
  }
}
