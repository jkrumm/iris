import Foundation
import ImageIO
import Observation
import SwiftUI
import WebKit
import os

/// Heights of islands seen before, by caller id, so a lazy stack that recycles an island starts at the size it had.
@MainActor
enum ArtifactHeightCache {
  private static var heights: [String: CGFloat] = [:]

  static func height(for id: String) -> CGFloat? { heights[id] }
  static func store(_ height: CGFloat, for id: String) { heights[id] = height }
  static func removeAll() { heights.removeAll() }
}

/// What one island reports about itself: the numbers a host reads to tell an island that is up from one that stayed empty.
public struct ArtifactIslandStatus: Sendable, Equatable {
  public let id: String
  public let height: Double
  public let isReady: Bool
  public let renderCount: Int
  public let isRefused: Bool
  public let failure: String?
  /// Seconds since the island was made.
  public let age: Double
  /// How many height reports reached the host.
  public let heightReports: Int

  /// Why an island is not a working one.
  public enum Problem: String, Sendable {
    case failed
    case noHeightReport = "no_height_report"
    case heightZero = "height_zero"
    case notReady = "not_ready"
    case notRendered = "not_rendered"
  }

  /// Why this island is not a working one, or `nil` when it is: it never reported, reported nothing taller than a pixel, never
  /// became ready, never rendered its payload (a bundled page), or failed. An island younger than `grace` seconds is not judged yet.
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

/// Every island alive in this process, weakly: a Debug run and the Mac's telemetry ask it which of them are empty.
@MainActor
public enum ArtifactIslandLedger {
  private final class Box {
    weak var island: ArtifactIsland?
    init(_ island: ArtifactIsland) { self.island = island }
  }

  private static var boxes: [Box] = []
  private static var budgets: [WeakBudget] = []

  private struct WeakBudget {
    weak var budget: ArtifactIslandBudget?
  }

  static func register(_ budget: ArtifactIslandBudget) {
    budgets.removeAll { $0.budget == nil }
    budgets.append(WeakBudget(budget: budget))
  }

  /// One line per live budget: which islands it counts as on screen and which it lets hold a web view.
  public static func budgetSummaries() -> [String] {
    budgets.removeAll { $0.budget == nil }
    return budgets.compactMap { $0.budget?.summary }
  }

  static func register(_ island: ArtifactIsland) {
    boxes.removeAll { $0.island == nil }
    boxes.append(Box(island))
  }

  /// Called once for an island that is not working `watchdogDelay` after it was made (the Mac sends it to its device log).
  public static var onProblem: (@MainActor (ArtifactIslandStatus, ArtifactIslandStatus.Problem) -> Void)?
  static let watchdogDelay: Duration = .seconds(12)

  public static func statuses() -> [ArtifactIslandStatus] {
    boxes.removeAll { $0.island == nil }
    return boxes.compactMap { $0.island?.status }
  }

  #if DEBUG
    /// What each live page holds, for a run that has to say why an island is empty: the document's height, its canvases and their
    /// size, whether the renderer is defined, how much text it shows.
    public static func probe() async -> [String] {
      var lines: [String] = []
      for box in boxes {
        guard let island = box.island else { continue }
        lines.append("\(island.status) \(await island.probe())")
      }
      return lines
    }
  #endif
}

/// Decides every navigation of the island's page through `ArtifactNavigationPolicy`.
/// A navigation without a target frame is a new window (`target=_blank`): it counts as the main frame, so a link opens externally.
struct ArtifactNavigationDecider: WebPage.NavigationDeciding {
  let openExternal: @MainActor (URL) -> Void

  @MainActor
  mutating func decidePolicy(
    for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences
  ) async -> WKNavigationActionPolicy {
    let decision = ArtifactNavigationPolicy.decide(
      url: action.request.url, isLinkActivation: action.navigationType == .linkActivated,
      island: ArtifactSchemeHandler.scheme, isMainFrame: action.target?.isMainFrame ?? true)
    switch decision {
    case .allow:
      return .allow
    case .cancel:
      return .cancel
    case .openExternally(let url):
      openExternal(url)
      return .cancel
    }
  }
}

/// The script-message handler the user content controller retains. It holds the island weakly, so the controller (which the
/// page's configuration keeps alive) never keeps the island alive.
@MainActor
final class ArtifactBridgeHandler: NSObject, WKScriptMessageHandler {
  static let name = "iris"
  weak var island: ArtifactIsland?

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
    switch type {
    case "height":
      guard let value = (body["value"] as? NSNumber)?.doubleValue else { return }
      island?.bridgeReportedHeight(CGFloat(value))
    case "ready":
      island?.bridgeReady()
    case "image":
      guard let source = body["src"] as? String else { return }
      island?.bridgeImageTapped(source)
    default:
      return
    }
  }
}

/// One sandboxed WebView: a page that sizes itself, takes its colors from the Theme and loads without a network.
///
/// The page is served from `iris-artifact://` (bundle or memory) under a CSP, navigation is filtered, and a bridge script in an
/// isolated content world (`iris-bridge`, invisible to page scripts) applies the theme variables, measures the document and posts
/// `height` / `ready` to the message handler `iris`. The page's own `window.iris.render(payload)` receives the data.
@MainActor
@Observable
final class ArtifactIsland {
  /// The height before the page has measured itself and none is cached.
  static let placeholderHeight: CGFloat = 120
  private static let logger = Logger(subsystem: "com.jkrumm.iris", category: "artifact")
  private static let bridgeWorld = WKContentWorld.world(name: "iris-bridge")

  @ObservationIgnored let page: WebPage
  let entry: ArtifactEntry
  /// The measured height of the document; drives the view's frame.
  private(set) var height: CGFloat
  /// The bridge has measured the document once: the page is up and `render` has been called.
  private(set) var isReady = false
  private(set) var failure: String?
  /// The renderer answered the last payload with its notice ("This content could not be displayed."): a spec it refuses.
  private(set) var isRefused = false
  /// Counts the payloads the page has rendered (and been measured after); a view waits on it to check `isRefused` or snapshot.
  private(set) var renderCount = 0
  private(set) var payloadJSON: String

  /// Called with the `data:image/…` URL of a picture the reader taps (the viewer opens it full screen). Inline islands set none.
  @ObservationIgnored var onImageTap: (@MainActor (String) -> Void)?
  @ObservationIgnored private var scheme: ColorScheme
  @ObservationIgnored private var textScale: Double
  @ObservationIgnored private let id: String?
  @ObservationIgnored private let controller: WKUserContentController
  @ObservationIgnored private let handler = ArtifactBridgeHandler()
  @ObservationIgnored private var loadTask: Task<Void, Never>?
  @ObservationIgnored private var watchdog: Task<Void, Never>?
  @ObservationIgnored private let start = ContinuousClock.now
  @ObservationIgnored private var isTornDown = false
  @ObservationIgnored private var heightReports = 0

  /// - Parameters:
  ///   - scrollable: The document may scroll (the full-screen island, which also has no frame and no side padding of its own: the
  ///     host's screen margin is the only one); inline islands size to their content instead.
  ///   - id: Keys the process-wide height cache.
  ///   - textScale: The size of a document's text relative to its default (`--iris-doc-scale`); 1 is the default.
  ///   - bare: The page draws no card of its own (no padding, background or border): the host's card is the frame.
  init(
    entry: ArtifactEntry, payloadJSON: String, colorScheme: ColorScheme, id: String? = nil, scrollable: Bool = false,
    textScale: Double = 1, bare: Bool = false, openExternal: @escaping @MainActor (URL) -> Void
  ) {
    self.entry = entry
    self.payloadJSON = payloadJSON
    self.scheme = colorScheme
    self.textScale = textScale
    self.id = id
    height = id.flatMap { ArtifactHeightCache.height(for: $0) } ?? Self.placeholderHeight

    let controller = WKUserContentController()
    self.controller = controller
    var configuration = WebPage.Configuration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.upgradeKnownHostsToHTTPS = false
    configuration.userContentController = controller
    let document: String? =
      if case .html(let html) = entry { html } else { nil }
    var failure: String?
    if let urlScheme = URLScheme(ArtifactSchemeHandler.scheme) {
      configuration.urlSchemeHandlers[urlScheme] = ArtifactSchemeHandler(document: document)
    } else {
      failure = "scheme \(ArtifactSchemeHandler.scheme) rejected"
    }
    page = WebPage(
      configuration: configuration, navigationDecider: ArtifactNavigationDecider(openExternal: openExternal))
    #if DEBUG
      page.isInspectable = true
    #else
      page.isInspectable = false
    #endif

    handler.island = self
    controller.add(handler, contentWorld: Self.bridgeWorld, name: ArtifactBridgeHandler.name)
    controller.addUserScript(
      WKUserScript(
        source: Self.bridgeScript(
          variables: ArtifactTheme.json(for: colorScheme), scale: Self.scaleVariable(textScale), scrollable: scrollable,
          bare: bare),
        injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Self.bridgeWorld))
    #if DEBUG
      // The Mac demo walk runs on a hosted runner with no GPU, where an accelerated canvas throws `InvalidStateError` and a chart is
      // never drawn: there the page gets software canvases.
      if ProcessInfo.processInfo.arguments.contains("-IrisMacDemo") {
        controller.addUserScript(
          WKUserScript(
            source: Self.softwareCanvasScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
      }
    #endif

    if failure == nil, let url = ArtifactSchemeHandler.url(for: entry) {
      load(url)
    } else {
      failure = failure ?? "no URL for \(entry)"
    }
    self.failure = failure
    ArtifactIslandLedger.register(self)
    watchdog = Task { [weak self] in
      try? await Task.sleep(for: ArtifactIslandLedger.watchdogDelay)
      guard !Task.isCancelled, let self, !self.isTornDown else { return }
      let status = self.status
      let rendersPayload: Bool = if case .bundled = self.entry { true } else { false }
      if let problem = status.problem(grace: 0, needsRender: rendersPayload) {
        ArtifactIslandLedger.onProblem?(status, problem)
      }
    }
  }

  #if DEBUG
    private static let softwareCanvasScript = """
      const getContext = HTMLCanvasElement.prototype.getContext;
      HTMLCanvasElement.prototype.getContext = function (kind, options) {
        return getContext.call(this, kind, { ...options, willReadFrequently: true });
      };
      """
  #endif

  var status: ArtifactIslandStatus {
    ArtifactIslandStatus(
      id: id ?? "-", height: Double(height), isReady: isReady, renderCount: renderCount, isRefused: isRefused,
      failure: failure, age: (ContinuousClock.now - start) / .seconds(1), heightReports: heightReports)
  }

  isolated deinit {
    teardown()
  }

  /// Stops loading and releases the controller's hold on the handler. Safe to call twice.
  func teardown() {
    guard !isTornDown else { return }
    isTornDown = true
    loadTask?.cancel()
    watchdog?.cancel()
    controller.removeScriptMessageHandler(forName: ArtifactBridgeHandler.name, contentWorld: Self.bridgeWorld)
    controller.removeAllUserScripts()
    handler.island = nil
  }

  // MARK: Payload and theme

  /// Hands the page new data (`window.iris.render`). Generated documents have no script, so this is a no-op for them.
  func render(payloadJSON json: String) {
    payloadJSON = json
    guard isReady else { return }
    pushPayload()
  }

  /// Re-applies the theme variables for `scheme`.
  func setScheme(_ scheme: ColorScheme) {
    self.scheme = scheme
    guard !isTornDown else { return }
    Task { [page] in
      _ = try? await page.callJavaScript(
        "window.__irisApply(variables)", arguments: ["variables": ArtifactTheme.variables(for: scheme)],
        contentWorld: Self.bridgeWorld)
    }
  }

  /// Sets the size of a document's text (`--iris-doc-scale`); the page grows or shrinks and reports its new height.
  func setTextScale(_ scale: Double) {
    textScale = scale
    guard !isTornDown else { return }
    Task { [page] in
      _ = try? await page.callJavaScript(
        "window.__irisApply(variables)", arguments: ["variables": ["--iris-doc-scale": Self.scaleText(scale)]],
        contentWorld: Self.bridgeWorld)
    }
  }

  private static func scaleText(_ scale: Double) -> String { String(format: "%g", scale) }

  private static func scaleVariable(_ scale: Double) -> String { "\"\(scaleText(scale))\"" }

  /// Asks the page for its current height. The observers push it on their own; this is the fallback for a throttled page.
  func refreshHeight() async {
    guard !isTornDown else { return }
    let result = try? await page.callJavaScript(
      "return window.__irisMeasure ? window.__irisMeasure() : null", contentWorld: Self.bridgeWorld)
    guard let value = (result as? NSNumber)?.doubleValue else { return }
    Self.logger.notice("refresh height \(value, privacy: .public) at \(self.elapsed, privacy: .public)")
    bridgeReportedHeight(CGFloat(value))
    // A page that answered is up even if its animation frames are throttled (an occluded Mac window) and `ready` never came.
    // The bridge's measure hook exists from document start, before the page's own script has defined `window.iris`: ready then
    // would push a payload the page drops (`if (window.iris)`), and nothing pushes it again. A bundled page counts as up only
    // once `window.iris` is there; the bridge's `ready` message (after DOMContentLoaded) comes with it.
    guard case .bundled = entry else { return bridgeReady() }
    let renderer = try? await page.callJavaScript("return typeof window.iris === 'object'", contentWorld: .page)
    if (renderer as? Bool) == true { bridgeReady() }
  }

  // MARK: Bridge callbacks

  fileprivate func bridgeReportedHeight(_ value: CGFloat) {
    Self.logger.notice("height \(value, privacy: .public) at \(self.elapsed, privacy: .public)")
    heightReports += 1
    guard value >= 1, abs(value - height) >= 1 else { return }
    height = value
    if let id { ArtifactHeightCache.store(value, for: id) }
  }

  fileprivate func bridgeImageTapped(_ source: String) {
    guard source.lowercased().hasPrefix("data:image/") else { return }
    onImageTap?(source)
  }

  fileprivate func bridgeReady() {
    Self.logger.notice("ready at \(self.elapsed, privacy: .public)")
    guard !isReady else { return }
    isReady = true
    setScheme(scheme)
    pushPayload()
  }

  // MARK: Private

  private var elapsed: String {
    (ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds], width: .narrow))
  }

  private func load(_ url: URL) {
    loadTask = Task { [weak self, page] in
      do {
        for try await _ in page.load(url) {}
      } catch {
        self?.failure = String(describing: error)
        return
      }
      await self?.refreshHeight()
      // An HTML document has no payload to render: its loaded page is its one render, so it takes its snapshot as a bundled island does.
      guard let island = self, case .html = island.entry else { return }
      island.renderCount += 1
    }
  }

  private func pushPayload() {
    guard case .bundled = entry, !isTornDown else { return }
    Task { [page, payloadJSON] in
      _ = try? await page.callJavaScript(
        "if (window.iris) window.iris.render(JSON.parse(payload))", arguments: ["payload": payloadJSON],
        contentWorld: .page)
      // The page changed under the observers: measure it now, in case no rendering update comes to tell them.
      await self.refreshHeight()
      // The renderer's one notice (`web/src/App.tsx` `Notice`) stands for a payload or spec it refused.
      let refused = try? await page.callJavaScript(
        "return document.querySelector('p.notice[role=\"status\"]') !== null", contentWorld: .page)
      guard !self.isTornDown else { return }
      self.isRefused = (refused as? Bool) == true
      self.renderCount += 1
    }
  }

  #if DEBUG
    /// What the page holds right now, as one JSON line: the sizes its layout gives, its canvases, whether the renderer is defined.
    func probe() async -> String {
      let answer = try? await page.callJavaScript(
        """
        const root = document.documentElement.getBoundingClientRect();
        const canvases = [...document.querySelectorAll("canvas")].map(
          (c) => c.width + "x" + c.height + " css " + Math.round(c.getBoundingClientRect().width) + "x" + Math.round(c.getBoundingClientRect().height));
        return JSON.stringify({
          viewport: innerWidth + "x" + innerHeight, document: Math.round(root.height), canvases,
          renderer: typeof window.iris, text: document.body ? document.body.innerText.length : -1,
          visibility: document.visibilityState });
        """, contentWorld: .page)
      return (answer as? String) ?? "no answer"
    }
  #endif

  /// The island's content as an image, for the snapshot that stands in for it once its web view is gone; `nil` when the page
  /// cannot be captured.
  func snapshot() async -> CGImage? {
    guard !isTornDown,
      let data = try? await page.exported(as: .image(region: .contents, allowTransparentBackground: true)),
      let source = CGImageSourceCreateWithData(data as CFData, nil)
    else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }

  /// Runs in the isolated `iris-bridge` world at document start. `window.__irisApply` and `window.__irisMeasure` live in that world
  /// only. Everything it sets is inline style through the CSSOM, which a CSP does not block.
  private static func bridgeScript(variables: String, scale: String, scrollable: Bool, bare: Bool) -> String {
    """
    (() => {
      const root = document.documentElement;
      const apply = (vars) => { for (const key in vars) root.style.setProperty(key, vars[key]); };
      apply(\(variables));
      apply({ "--iris-doc-scale": \(scale) });
      \(bare || scrollable ? "root.setAttribute(\"data-bare\", \"\");" : "")
      \(scrollable ? "apply({ \"--iris-doc-inset-x\": \"0px\" });" : "")
      window.__irisApply = apply;
      const measure = () => Math.ceil(root.getBoundingClientRect().height);
      window.__irisMeasure = measure;
      const post = (message) => window.webkit.messageHandlers.\(ArtifactBridgeHandler.name).postMessage(message);
      let last = -1;
      let queued = false;
      const report = () => {
        queued = false;
        const value = measure();
        if (Math.abs(value - last) < 1) return;
        const first = last < 0;
        last = value;
        post({ type: "height", value });
        if (first) post({ type: "ready" });
      };
      // A tap on a picture (not inside a link) goes to the host, which opens it full screen. Only data images ever load.
      document.addEventListener("click", (event) => {
        const image = event.target && event.target.closest ? event.target.closest("img") : null;
        if (!image || image.closest("a")) return;
        const source = image.currentSrc || image.src;
        if (source.startsWith("data:image/")) post({ type: "image", src: source });
      }, true);
      // An occluded Mac window gets no rendering updates, so neither animation frames nor ResizeObserver callbacks fire there:
      // a timer reports too (measuring forces layout), whichever comes first.
      const schedule = () => {
        if (queued) return;
        queued = true;
        requestAnimationFrame(report);
        setTimeout(report, 120);
      };
      document.addEventListener("DOMContentLoaded", () => {
        root.style.setProperty("height", "auto");
        root.style.setProperty("overflow", "\(scrollable ? "auto" : "hidden")");
        document.body.style.setProperty("height", "auto");
        document.body.style.setProperty("overflow", "\(scrollable ? "visible" : "hidden")");
        const observer = new ResizeObserver(schedule);
        observer.observe(root);
        observer.observe(document.body);
        schedule();
      });
    })();
    """
  }
}
