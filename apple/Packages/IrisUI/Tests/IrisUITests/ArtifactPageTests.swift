import BasaltUI
import Foundation
import SwiftUI
import Testing
import WebKit

@testable import IrisUI

/// What the bundled `island.html` renders: a title, stat tiles and bars.
struct IslandSamplePayload: Encodable, Sendable {
  struct Stat: Encodable, Sendable {
    let name: String
    let value: String
    let delta: String
  }

  let title: String
  let stats: [Stat]
  let bars: [Double]

  static let sample = IslandSamplePayload(
    // l10n:ignore sample data
    title: "Latency by step",
    stats: [
      Stat(name: "Transcribe", value: "1.8 s", delta: "-0.2"),
      Stat(name: "Act", value: "6.4 s", delta: "+0.9"),
      Stat(name: "Notify", value: "0.3 s", delta: "0.0"),
    ],
    bars: [1.8, 6.4, 0.3, 2.2, 4.1, 3.0])
}

/// Real `WebPage`s (macOS host): the bundled page, the page source with its CSP and the bridge as the app hands them to
/// basalt-swift's `WebIsland`, with no view attached. The navigation policy is `WebIsland`'s and tested there.
@MainActor
@Suite(.serialized)
struct ArtifactPageTests {
  /// Collects what the island handed to `openExternal`.
  private final class Opened {
    var urls: [URL] = []
  }

  /// One page and what it was asked to show.
  @MainActor
  private final class Island {
    let web: ArtifactWebPage
    private var content: ArtifactPageContent
    private(set) var renderCount = 0
    private(set) var isRefused = false

    var page: WebPage { web.island.page }
    var height: CGFloat { web.island.height }
    var isReady: Bool { web.island.isReady }

    init(content: ArtifactPageContent, opened: Opened) {
      self.content = content
      web = ArtifactWebPage(content: content, openExternal: { opened.urls.append($0) })
      web.begin(borrower: "test")
      render()
    }

    func render(payloadJSON: String) {
      content.payloadJSON = payloadJSON
      render()
    }

    func setScheme(_ scheme: ColorScheme) {
      content.colorScheme = scheme
      render()
    }

    func setTextScale(_ scale: Double) {
      content.textScale = scale
      render()
    }

    func refreshHeight() async { await web.island.refreshHeight() }

    func teardown() { web.teardown() }

    private func render() {
      Task { [content] in
        guard let rendering = await web.render(content) else { return }
        isRefused = rendering.isRefused
        renderCount += 1
      }
    }
  }

  private func makeIsland(
    _ entry: ArtifactEntry = .bundled("island.html"), payload: any Encodable = IslandSamplePayload.sample,
    scheme: ColorScheme = .light, opened: Opened = Opened()
  ) throws -> Island {
    let json: String? =
      if case .bundled = entry { String(data: try JSONEncoder().encode(payload), encoding: .utf8) } else { nil }
    return Island(
      content: ArtifactPageContent(entry: entry, payloadJSON: json, colorScheme: scheme), opened: opened)
  }

  // A page that no view hosts loads on the macOS host only: in the iOS simulator's unhosted test process the WebContent process
  // never becomes ready (the CI `snapshots` job timed out on every one of them). The island on iOS is covered by the
  // `proof-apple` screenshots (`-IrisArtifactSample`); the policy, the scheme handler, the theme and the height cache are tested
  // on both.
  #if os(macOS)

    /// The package's tests share one process: other suites hold the main actor for tens of seconds (`ChunkHeightTests`), and a page's
    /// first load (a cold WebContent process) waits behind them. The Prose benchmark, which holds it for minutes, runs in a process of
    /// its own (`make test-packages`).
    private static let ceiling: Duration = .seconds(180)

    /// Polls `condition` every 50 ms until it holds or the ceiling passes.
    @discardableResult
    private func wait(
      _ what: String, sourceLocation: SourceLocation = #_sourceLocation, until condition: () async -> Bool
    ) async -> Bool {
      let deadline = ContinuousClock.now + Self.ceiling
      while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
      }
      Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
      return false
    }

    private func script(_ island: Island, _ body: String) async -> Any? {
      try? await island.page.callJavaScript(body, contentWorld: .page)
    }

    private func text(_ island: Island, _ selector: String) async -> String? {
      await script(island, "return document.querySelector('\(selector)')?.textContent ?? null") as? String
    }

    private func loaded(_ island: Island, rendered selector: String = "#title") async -> Bool {
      guard
        await wait(
          "ready",
          until: {
            await island.refreshHeight()
            return island.isReady && island.height > 20
          })
      else {
        return false
      }
      guard await wait("rendered \(selector)", until: { await text(island, selector) != nil }) else { return false }
      // The height follows the render by a re-measure or an observer callback, never in the same tick.
      return await wait(
        "the island to grow to its content",
        until: {
          await island.refreshHeight()
          return island.height > 100
        })
    }

    @Test("The bundled page loads, measures itself and renders the payload")
    func rendersPayload() async throws {
      let island = try makeIsland()
      defer { island.teardown() }
      #expect(await loaded(island))
      #expect(await text(island, "#title") == "Latency by step")
      #expect(await script(island, "return document.querySelectorAll('.tile').length") as? Int == 3)
      #expect(island.page.url?.scheme == ArtifactPageSource.scheme)
    }

    @Test("The CSP stops the page from fetching over the network")
    func networkBlocked() async throws {
      let island = try makeIsland()
      defer { island.teardown() }
      #expect(await loaded(island, rendered: "#net"))
      await wait("the fetch verdict") { await text(island, "#net") != "network: checking" }
      #expect(await text(island, "#net") == "network: blocked")
    }

    @Test("A script navigation to an https URL is refused and does not leave the island")
    func scriptNavigationRefused() async throws {
      let opened = Opened()
      let island = try makeIsland(opened: opened)
      defer { island.teardown() }
      #expect(await loaded(island))
      _ = await script(island, "location.href = 'https://example.com/'; return null")
      // A refusal is the absence of an event: give a navigation that would have happened time to start.
      try await Task.sleep(for: .seconds(1.5))
      #expect(island.page.url?.scheme == ArtifactPageSource.scheme)
      #expect(opened.urls.isEmpty)
      #expect(await text(island, "#title") == "Latency by step")
    }

    @Test("A click on the button that navigates by script is refused too")
    func buttonNavigationRefused() async throws {
      let opened = Opened()
      let island = try makeIsland(opened: opened)
      defer { island.teardown() }
      #expect(await loaded(island))
      _ = await script(island, "document.getElementById('nav').click(); return null")
      try await Task.sleep(for: .seconds(1.5))
      #expect(island.page.url?.scheme == ArtifactPageSource.scheme)
      #expect(opened.urls.isEmpty)
    }

    @Test("A followed link opens externally once and the page stays")
    func linkOpensExternally() async throws {
      let opened = Opened()
      let island = try makeIsland(opened: opened)
      defer { island.teardown() }
      #expect(await loaded(island))
      _ = await script(island, "document.getElementById('ext').click(); return null")
      await wait("openExternal") { !opened.urls.isEmpty }
      try await Task.sleep(for: .seconds(1))
      #expect(opened.urls == [URL(string: "https://example.com/docs")!])
      #expect(island.page.url?.scheme == ArtifactPageSource.scheme)
    }

    @Test("The reported height follows the content up and down")
    func heightFollowsContent() async throws {
      let island = try makeIsland()
      defer { island.teardown() }
      #expect(await loaded(island))
      let base = island.height
      _ = await script(
        island,
        "const d = document.createElement('div'); d.id = 'tall'; d.style.height = '400px'; document.body.append(d); return null"
      )
      await wait("growth") {
        await island.refreshHeight()
        return island.height >= base + 399
      }
      let grown = island.height
      _ = await script(island, "document.getElementById('tall').remove(); return null")
      await wait("shrink") {
        await island.refreshHeight()
        return island.height <= grown - 399
      }
      #expect(abs(island.height - base) < 2)
    }

    @Test("More stat tiles make the island taller")
    func morePayloadMoreHeight() async throws {
      let island = try makeIsland()
      defer { island.teardown() }
      #expect(await loaded(island))
      let base = island.height
      let many = IslandSamplePayload(
        title: "Many",
        stats: (0..<12).map { IslandSamplePayload.Stat(name: "n\($0)", value: "\($0)", delta: "+0") },
        bars: [1, 2])
      let data = try JSONEncoder().encode(many)
      island.render(payloadJSON: try #require(String(data: data, encoding: .utf8)))
      await wait("taller") {
        await island.refreshHeight()
        return island.height > base + 20
      }
      #expect(await text(island, "#title") == "Many")
    }

    @Test("A generated document loads, reports a height and its script does not run")
    func inlineDocument() async throws {
      let html = """
        <!doctype html><html><body><p id="r" style="color:red">x</p>\
        <script>document.getElementById('r').textContent = 'ran'</script></body></html>
        """
      let island = try makeIsland(.html(html))
      defer { island.teardown() }
      await wait("height") {
        await island.refreshHeight()
        return island.isReady && island.height >= 1
      }
      #expect(await text(island, "#r") == "x")
      #expect(
        await script(island, "return getComputedStyle(document.getElementById('r')).color") as? String
          == "rgb(255, 0, 0)"
      )
      #expect(island.page.url?.absoluteString == "iris-artifact://app/page")
    }

    @Test("A document's pre.chart is drawn by the host's renderer while its own scripts and the network stay off")
    func documentChart() async throws {
      let html = """
        <!doctype html><html><head><script>window.inlineRan = true</script>\
        <script nonce="guessed">window.guessedRan = true</script></head>\
        <body><button id="b" onclick="window.clickRan = true">x</button>\
        <pre class="chart">{"type":"chart","kind":"bar","x":["Mon","Tue","Wed"],\
        "series":[{"name":"Memos","values":[4,7,5]}]}</pre>\
        <pre class="chart" id="bad">not JSON</pre></body></html>
        """
      let island = try makeIsland(.html(html))
      defer { island.teardown() }
      let bars = "return document.querySelectorAll('.iris-chart svg .ts-chart__bar rect').length"
      await wait("the three bars") { await script(island, bars) as? Int == 3 }
      let display = "return getComputedStyle(document.querySelector('pre.chart')).display"
      #expect(await script(island, display) as? String == "none")
      #expect(await text(island, "#bad") == "not JSON")
      _ = await script(island, "document.getElementById('b').click(); return null")
      #expect(
        await script(island, "return [window.inlineRan, window.guessedRan, window.clickRan].some(Boolean)") as? Bool
          == false)
      let fetched =
        await script(
          island, "try { await fetch('https://example.com/data.json'); return 'loaded' } catch { return 'refused' }")
        as? String
      #expect(fetched == "refused")
    }

    @Test("A generated document reads in the Iris style and its own CSS wins; a text size changes it")
    func documentStyle() async throws {
      let html = """
        <!doctype html><html><head><title>T</title><style>h1 { color: rgb(1, 2, 3); }</style></head>\
        <body><h1 id="h">Report</h1><p id="p">Text</p></body></html>
        """
      let island = try makeIsland(.html(html), scheme: .dark)
      defer { island.teardown() }
      await wait("the document") { await text(island, "#h") == "Report" }
      func computed(_ selector: String, _ property: String) async -> String? {
        await script(
          island, "return getComputedStyle(document.querySelector('\(selector)')).getPropertyValue('\(property)')")
          as? String
      }
      #expect(await computed("#p", "font-size") == "17px")
      #expect(await computed("#p", "color") == ArtifactTheme.variables(for: .dark)["--iris-ink"])
      #expect(await computed("#h", "color") == "rgb(1, 2, 3)")
      island.setTextScale(1.2)
      await wait("the larger text") { await computed("#p", "font-size") == "20.4px" }
    }

    @Test("A tap on a data picture reaches the host; a remote picture and a script stay blocked")
    func imageTap() async throws {
      let png =
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=="
      let html = """
        <!doctype html><html><body><img id="i" src="\(png)" alt="">\
        <img id="remote" src="https://example.com/pixel.png" alt="">\
        <script>document.title = 'ran'</script></body></html>
        """
      let island = try makeIsland(.html(html))
      defer { island.teardown() }
      var tapped: [String] = []
      island.web.onImageTap = { tapped.append($0) }
      await wait("the picture") {
        await script(island, "return document.getElementById('i') !== null") as? Bool == true
      }
      _ = await script(
        island, "document.getElementById('remote').click(); document.getElementById('i').click(); return null")
      await wait("the tap") { !tapped.isEmpty }
      #expect(tapped == [png])
      #expect(await script(island, "return document.getElementById('remote').naturalWidth") as? Int == 0)
      #expect(await script(island, "return document.title") as? String != "ran")
    }

    @Test("The island of an HTML document refuses a network request: the document CSP blocks fetch and remote images")
    func htmlDocumentNetworkRefused() async throws {
      let asset = ArtifactAsset(
        ref: ReplyAssetRef(memoID: "m", assetID: "a"), kind: .doc, index: 0, format: .html, bytes: 0)
      let html = """
        <!doctype html><html><body><h1 id="t">Report</h1>\
        <img id="remote" src="https://example.com/pixel.png" alt=""></body></html>
        """
      let content = try #require(ArtifactContent(asset: asset, data: Data(html.utf8), scheme: .light))
      #expect(content.entry == .html(html))
      #expect(content.payloadJSON == nil)
      let island = Island(
        content: ArtifactPageContent(entry: content.entry, colorScheme: .light), opened: Opened())
      defer { island.teardown() }
      await wait("the document") { await text(island, "#t") == "Report" }
      // The host's own script (not subject to the page CSP) asks the document's context to reach the network and records the
      // policy violations that context reports.
      let verdict =
        await script(
          island,
          """
          const violations = [];
          document.addEventListener('securitypolicyviolation', (event) => violations.push(event.effectiveDirective));
          let fetched;
          try { await fetch('https://example.com/data.json'); fetched = 'loaded'; } catch (error) { fetched = 'refused'; }
          await new Promise((resolve) => setTimeout(resolve, 300));
          return fetched + ' ' + violations.join(',');
          """) as? String
      #expect(verdict?.hasPrefix("refused ") == true, "verdict: \(verdict ?? "nil")")
      #expect(
        verdict?.contains("connect-src") == true || verdict?.contains("default-src") == true,
        "no CSP violation reported: \(verdict ?? "nil")")
      #expect(await script(island, "return document.getElementById('remote').naturalWidth") as? Int == 0)
    }

    @Test("The bundled renderer draws a show spec, and a spec it refuses is reported as refused")
    func rendererRefusal() async throws {
      let asset = ArtifactAsset(ref: ReplyAssetRef(memoID: "m", assetID: "s"), kind: .show, index: 0, bytes: 0)
      func island(_ spec: String) throws -> Island {
        let content = try #require(ArtifactContent(asset: asset, data: Data(spec.utf8), scheme: .light))
        return Island(
          content: ArtifactPageContent(entry: content.entry, payloadJSON: content.payloadJSON, colorScheme: .light),
          opened: Opened())
      }
      let table = try island(#"{"type":"table","title":"Tasks","columns":["Task","Done"],"rows":[["Ship",true]]}"#)
      defer { table.teardown() }
      await wait("the table to render") { table.renderCount > 0 }
      #expect(!table.isRefused)
      #expect(await script(table, "return document.querySelectorAll('table').length") as? Int == 1)

      // Rows longer than the columns: valid JSON, a spec the renderer's validation refuses.
      let bad = try island(#"{"type":"table","columns":["A"],"rows":[["x","y"]]}"#)
      defer { bad.teardown() }
      await wait("the refusal") { bad.renderCount > 0 }
      #expect(bad.isRefused)
    }

    @Test("The bundled renderer draws a bar chart as svg marks in the theme's colours")
    func chartMarks() async throws {
      let asset = ArtifactAsset(ref: ReplyAssetRef(memoID: "m", assetID: "c"), kind: .show, index: 0, bytes: 0)
      let spec = #"{"type":"chart","kind":"bar","x":["Mon","Tue","Wed"],"series":[{"name":"Memos","values":[4,7,5]}]}"#
      let content = try #require(ArtifactContent(asset: asset, data: Data(spec.utf8), scheme: .light))
      let island = Island(
        content: ArtifactPageContent(entry: content.entry, payloadJSON: content.payloadJSON, colorScheme: .light),
        opened: Opened())
      defer { island.teardown() }
      await wait("the three bars") {
        await script(island, "return document.querySelectorAll('.basalt-chart svg .ts-chart__bar rect').length")
          as? Int == 3
      }
      #expect(!island.isRefused)
      // An unset token would leave a bar black.
      let fill =
        await script(
          island, "return getComputedStyle(document.querySelector('.ts-chart__bar rect')).fill") as? String
      #expect(fill != nil && fill != "rgb(0, 0, 0)" && fill != "none", "fill: \(fill ?? "nil")")
    }

    @Test("A titled host takes the page's title out, and an untitled one leaves it")
    func hostTitle() async throws {
      let asset = ArtifactAsset(ref: ReplyAssetRef(memoID: "m", assetID: "t"), kind: .show, index: 0, bytes: 0)
      let spec = #"{"type":"list","title":"Groceries","items":[{"text":"Milk"}]}"#
      let content = try #require(ArtifactContent(asset: asset, data: Data(spec.utf8), scheme: .light))
      for (titled, display) in [(true, "none"), (false, "block")] {
        let island = Island(
          content: ArtifactPageContent(
            entry: content.entry, payloadJSON: content.payloadJSON, colorScheme: .light, isTitled: titled),
          opened: Opened())
        defer { island.teardown() }
        await wait("the list") { island.renderCount > 0 }
        let read = "return getComputedStyle(document.querySelector('.card-title')).display"
        #expect(await script(island, read) as? String == display)
      }
    }

    @Test("A titled host never marks an HTML document, whose headings are its own")
    func hostTitleDocument() async throws {
      let island = Island(
        content: ArtifactPageContent(
          entry: .html(#"<section class="card"><h2 class="card-title">Q3</h2></section>"#), colorScheme: .light,
          isTitled: true),
        opened: Opened())
      defer { island.teardown() }
      await wait("the document") { await text(island, ".card-title") != nil }
      #expect(await text(island, ".card-title") == "Q3")
      let read = "return document.documentElement.hasAttribute('data-titled')"
      #expect(await script(island, read) as? Bool == false)
    }

    @Test("Switching to dark changes the theme variables")
    func schemeSwitch() async throws {
      let island = try makeIsland(scheme: .light)
      defer { island.teardown() }
      #expect(await loaded(island))
      let read = "return getComputedStyle(document.documentElement).getPropertyValue('--iris-bg').trim()"
      let light = await script(island, read) as? String
      #expect(light == ArtifactTheme.variables(for: .light)["--iris-bg"])
      island.setScheme(.dark)
      let dark = ArtifactTheme.variables(for: .dark)["--iris-bg"]
      await wait("dark variables") { await script(island, read) as? String == dark }
      #expect(light != dark)
    }

  #endif

  @Test("The page source serves bundled files and the document, 404s the rest and always sends a CSP")
  func pageSource() throws {
    let source = ArtifactPageSource(document: nil)
    let found = try #require(source.response(for: "island.js"))
    #expect(found.contentType.hasPrefix("text/javascript"))
    #expect(found.contentSecurityPolicy == ArtifactPageSource.bundledPolicy)
    for name in ["missing.js", "../Package.swift", "a/b.js", ArtifactPageSource.documentPage] {
      #expect(source.response(for: name) == nil, "\(name)")
    }
    let document = try #require(
      ArtifactPageSource(document: "<p>x</p>").response(for: ArtifactPageSource.documentPage))
    #expect(document.contentSecurityPolicy == ArtifactPageSource.documentPolicy)
    #expect(!ArtifactPageSource.documentPolicy.contains("script-src"))
  }
}
