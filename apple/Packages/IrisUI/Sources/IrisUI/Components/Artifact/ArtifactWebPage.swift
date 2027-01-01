import BasaltUI
import CoreGraphics
import Foundation
import Observation
import SwiftUI
import WebKit
import os

/// Heights of artifacts seen before, by caller id, so a lazy stack that recycles a card starts at the size it had.
@MainActor
enum ArtifactHeightCache {
  /// The height before a page has measured itself and none is cached.
  static let placeholder: CGFloat = 120
  private static var heights: [String: CGFloat] = [:]

  static func height(for id: String) -> CGFloat? { heights[id] }
  static func store(_ height: CGFloat, for id: String) { heights[id] = height }
  static func removeAll() { heights.removeAll() }
}

/// What a borrowed page is asked to show.
struct ArtifactPageContent: Equatable {
  var entry: ArtifactEntry
  /// `nil` for an HTML document, which has no renderer to call.
  var payloadJSON: String?
  var colorScheme: ColorScheme
  var contrast: ColorSchemeContrast = .standard
  /// The size of a document's text relative to its default (`--iris-doc-scale`).
  var textScale: Double = 1
  /// The full-screen page: it scrolls and has no side padding of its own.
  var scrollable = false
  /// The host shows the artifact's title itself, so the page leaves its own out.
  var isTitled = false

  /// What `WebIsland` sets on the root over the variables (`data-theme`, `color-scheme`): it has to agree with them.
  var appearance: WebIslandAppearance { WebIslandAppearance(colorScheme: colorScheme, contrast: contrast) }

  /// The Theme's variables and the page's own attributes. `data-bare`: the page draws no card, the host's card is the frame.
  var root: WebIslandRoot {
    var variables = ArtifactTheme.variables(for: colorScheme)
    variables["--iris-doc-scale"] = String(format: "%g", textScale)
    if scrollable { variables["--iris-doc-inset-x"] = "0px" }
    var attributes = ["data-bare": ""]
    // An HTML document's headings are its own, so it is never marked.
    if isTitled, payloadJSON != nil { attributes["data-titled"] = "" }
    return WebIslandRoot(variables: variables, attributes: attributes)
  }
}

/// What a page reports once it has rendered.
struct ArtifactRendering: Equatable {
  var height: CGFloat
  /// The renderer answered with its notice ("This content could not be displayed."): a spec it refuses.
  var isRefused: Bool
}

/// A web page the pool lends out. A port, so the pool is tested without a WebContent process.
@MainActor
protocol ArtifactPage: AnyObject {
  /// Every height the page measures; the pool decides whom it belongs to.
  var onHeight: ((CGFloat) -> Void)? { get set }
  /// A borrower takes the page; `end` gives it back.
  func begin(borrower: String)
  func end()
  /// Shows `content`; `nil` when the page cannot, and then it is not lent again. Calls are served in order.
  func render(_ content: ArtifactPageContent) async -> ArtifactRendering?
  func snapshot() async -> CGImage?
  func teardown()
}

/// One sandboxed page (basalt-swift's `WebIsland`): bridge name `iris`, its files from `ArtifactPageSource`, plus the tap on
/// a picture. The page's own `window.iris.render(payload)` receives the data.
@MainActor
final class ArtifactWebPage: ArtifactPage {
  private static let logger = Logger(subsystem: "com.jkrumm.iris", category: "artifact")
  private static let renderCeiling: Duration = .seconds(30)

  let island: WebIsland
  var onHeight: ((CGFloat) -> Void)?
  /// Called with the `data:image/…` URL of a picture the reader taps (the viewer opens it full screen).
  var onImageTap: ((String) -> Void)?
  private let entry: ArtifactEntry
  private var borrower: String?
  private var borrowedAt = ContinuousClock.now
  private var renderCount = 0
  private var isRefused = false
  private var tail: Task<Void, Never>?
  private var watchdog: Task<Void, Never>?
  private var isTornDown = false

  init(content: ArtifactPageContent, openExternal: (@MainActor (URL) -> Void)? = nil) {
    entry = content.entry
    let document: String? = if case .html(let html) = content.entry { html } else { nil }
    let name: String =
      switch content.entry {
      case .bundled(let file): file
      case .html: ArtifactPageSource.documentPage
      }
    island = WebIsland(
      page: name,
      configuration: WebIslandConfiguration(
        source: ArtifactPageSource(document: document), scheme: ArtifactPageSource.scheme, bridgeName: "iris",
        loggerSubsystem: "com.jkrumm.iris"),
      appearance: content.appearance, root: content.root, scrollable: content.scrollable,
      placeholderHeight: ArtifactHeightCache.placeholder,
      bridgeScripts: [Self.bridgeScript(root: content.root)], openExternal: openExternal)
    island.onMessage = { [weak self] message in self?.receive(message) }
    watchHeight()
    ArtifactIslandLedger.register(self)
  }

  func begin(borrower: String) {
    self.borrower = borrower
    borrowedAt = .now
    renderCount = 0
    isRefused = false
    watchdog?.cancel()
    watchdog = Task { [weak self] in
      try? await Task.sleep(for: ArtifactIslandLedger.watchdogDelay)
      guard !Task.isCancelled, let self, let status = self.status,
        let problem = status.problem(grace: 0, needsRender: true)
      else { return }
      ArtifactIslandLedger.onProblem?(status, problem)
    }
  }

  func end() {
    borrower = nil
    watchdog?.cancel()
  }

  func render(_ content: ArtifactPageContent) async -> ArtifactRendering? {
    let previous = tail
    let task = Task { [weak self] () -> ArtifactRendering? in
      await previous?.value
      return await self?.perform(content)
    }
    tail = Task { _ = await task.value }
    return await task.value
  }

  func snapshot() async -> CGImage? {
    guard !isTornDown else { return nil }
    // A chart measures its box first, so it draws on a later frame.
    try? await Task.sleep(for: .milliseconds(300))
    return await island.exportImage()
  }

  func teardown() {
    guard !isTornDown else { return }
    isTornDown = true
    end()
    island.teardown()
  }

  /// `nil` while nothing borrows the page: a free page is judged by nobody.
  var status: ArtifactIslandStatus? {
    borrower.map {
      ArtifactIslandStatus(
        id: $0, height: Double(island.height), isReady: island.isReady, renderCount: renderCount,
        isRefused: isRefused, failure: island.failure, age: (ContinuousClock.now - borrowedAt) / .seconds(1),
        heightReports: renderCount)
    }
  }

  private func perform(_ content: ArtifactPageContent) async -> ArtifactRendering? {
    guard !isTornDown, content.entry == entry else { return nil }
    island.setAppearance(content.appearance)
    island.setRoot(content.root)
    if let json = content.payloadJSON {
      let before = island.renderCount
      island.render(payloadJSON: json)
      guard await settled({ self.island.renderCount > before }) else { return nil }
    } else {
      guard await settled({ self.island.isReady }) else { return nil }
      await island.refreshHeight()
    }
    // The renderer's one notice (`web/src/App.tsx` `Notice`) stands for a payload or spec it refused. An HTML document has no
    // renderer: the same markup in it is its own.
    if content.payloadJSON != nil {
      let refused = try? await island.page.callJavaScript(
        "return document.querySelector('p.notice[role=\"status\"]') !== null", contentWorld: .page)
      isRefused = (refused as? Bool) == true
    }
    renderCount += 1
    let elapsed = (ContinuousClock.now - borrowedAt).formatted(.units(allowed: [.milliseconds], width: .narrow))
    Self.logger.notice("rendered \(self.island.height, privacy: .public) high after \(elapsed, privacy: .public)")
    return ArtifactRendering(height: island.height, isRefused: isRefused)
  }

  /// Waits for the island to get there; `false` when it failed, is gone or never does.
  private func settled(_ done: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + Self.renderCeiling
    while !done() {
      guard !isTornDown, island.failure == nil, ContinuousClock.now < deadline, !Task.isCancelled else { return false }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return island.failure == nil || done()
  }

  private func watchHeight() {
    withObservationTracking {
      _ = island.height
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, !self.isTornDown else { return }
        self.onHeight?(self.island.height)
        self.watchHeight()
      }
    }
  }

  private func receive(_ message: WebIslandMessage) {
    guard message.type == "image",
      let object = try? JSONSerialization.jsonObject(with: Data(message.json.utf8)) as? [String: Any],
      let source = object["src"] as? String, source.lowercased().hasPrefix("data:image/")
    else { return }
    onImageTap?(source)
  }

  /// Runs in the isolated bridge world at document start: the Theme before the first frame, and a tap on a picture (not
  /// inside a link) goes to the host. Only data images ever load.
  private static func bridgeScript(root: WebIslandRoot) -> String {
    let data = try? JSONSerialization.data(
      withJSONObject: ["variables": root.variables, "attributes": root.attributes], options: [.sortedKeys])
    let initial = data.flatMap { String(bytes: $0, encoding: .utf8) } ?? #"{"variables":{},"attributes":{}}"#
    return """
      (() => {
        const initial = \(initial);
        const scheme = initial.variables["color-scheme"];
        if (scheme) initial.attributes["data-theme"] = scheme;
        window.__islandApply(initial);
        document.addEventListener("click", (event) => {
          const image = event.target && event.target.closest ? event.target.closest("img") : null;
          if (!image || image.closest("a")) return;
          const source = image.currentSrc || image.src;
          if (source.startsWith("data:image/")) window.__islandPost({ type: "image", src: source });
        }, true);
      })();
      """
  }

  #if DEBUG
    /// What the page holds right now, as one JSON line: the sizes its layout gives, its charts' svgs, whether the renderer is defined.
    func probe() async -> String {
      let answer = try? await island.page.callJavaScript(
        """
        const root = document.documentElement.getBoundingClientRect();
        const charts = [...document.querySelectorAll(".basalt-chart svg")].map((svg) => {
          const box = svg.getBoundingClientRect();
          return Math.round(box.width) + "x" + Math.round(box.height) + " marks " + svg.querySelectorAll("rect, path, circle").length;
        });
        return JSON.stringify({
          viewport: innerWidth + "x" + innerHeight, document: Math.round(root.height), charts,
          renderer: typeof window.iris, text: document.body ? document.body.innerText.length : -1,
          visibility: document.visibilityState });
        """, contentWorld: .page)
      return (answer as? String) ?? "no answer"
    }
  #endif
}

/// What one borrowed page reports about itself: the numbers a host reads to tell a page that is up from one that stayed empty.
public struct ArtifactIslandStatus: Sendable, Equatable {
  public let id: String
  public let height: Double
  public let isReady: Bool
  public let renderCount: Int
  public let isRefused: Bool
  public let failure: String?
  /// Seconds since the page was borrowed.
  public let age: Double
  /// How many height reports reached the host.
  public let heightReports: Int

  /// Why a page is not a working one.
  public enum Problem: String, Sendable {
    case failed
    case noHeightReport = "no_height_report"
    case heightZero = "height_zero"
    case notReady = "not_ready"
    case notRendered = "not_rendered"
  }

  /// Why this page is not a working one, or `nil` when it is: it never reported, reported nothing taller than a pixel, never
  /// became ready, never rendered, or failed. A page borrowed less than `grace` seconds ago is not judged yet.
  public func problem(grace: Double = 10, needsRender: Bool = true) -> Problem? {
    if failure != nil { return .failed }
    guard age >= grace else { return nil }
    if heightReports == 0 { return .noHeightReport }
    if height < 1 { return .heightZero }
    if !isReady { return .notReady }
    if needsRender, renderCount == 0 { return .notRendered }
    return nil
  }
}

/// Every page and pool alive in this process, weakly: a Debug run and the Mac's telemetry ask it which pages are empty.
@MainActor
public enum ArtifactIslandLedger {
  private struct WeakPage {
    weak var page: ArtifactWebPage?
  }

  private struct WeakPool {
    weak var pool: ArtifactPagePool?
  }

  private static var pages: [WeakPage] = []
  private static var pools: [WeakPool] = []

  static func register(_ pool: ArtifactPagePool) {
    pools.removeAll { $0.pool == nil }
    pools.append(WeakPool(pool: pool))
  }

  static func register(_ page: ArtifactWebPage) {
    pages.removeAll { $0.page == nil }
    pages.append(WeakPage(page: page))
  }

  /// One line per live pool: which cards it counts as on screen and which borrow a page.
  public static func poolSummaries() -> [String] {
    pools.removeAll { $0.pool == nil }
    return pools.compactMap { $0.pool?.summary }
  }

  /// Called once for a borrowed page that is not working `watchdogDelay` after it was borrowed (the Mac sends it to its
  /// device log).
  public static var onProblem: (@MainActor (ArtifactIslandStatus, ArtifactIslandStatus.Problem) -> Void)?
  static let watchdogDelay: Duration = .seconds(12)

  public static func statuses() -> [ArtifactIslandStatus] {
    pages.removeAll { $0.page == nil }
    return pages.compactMap { $0.page?.status }
  }

  #if DEBUG
    /// What each borrowed page holds, for a run that has to say why one is empty.
    public static func probe() async -> [String] {
      var lines: [String] = []
      for box in pages {
        guard let page = box.page, let status = page.status else { continue }
        lines.append("\(status) \(await page.probe())")
      }
      return lines
    }
  #endif
}
