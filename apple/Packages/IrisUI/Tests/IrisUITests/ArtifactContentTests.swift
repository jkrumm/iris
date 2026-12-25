import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import IrisUI

/// The host side of an artifact with no web view: what a file becomes (page and payload), the Share file name, the live-island
/// budget and the file store.
@MainActor
struct ArtifactContentTests {
  private static func asset(
    _ kind: ArtifactBlock.Kind, format: ArtifactAsset.Format? = nil, title: String? = nil, assetID: String = "a1"
  ) -> ArtifactAsset {
    ArtifactAsset(
      ref: ReplyAssetRef(memoID: "m1", assetID: assetID), kind: kind, index: 0, title: title, format: format, bytes: 64)
  }

  private static func object(_ json: String?) throws -> [String: Any] {
    let data = try #require(json.map { Data($0.utf8) })
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  @Test("A show spec renders in the bundled page with the spec and the scheme in the payload")
  func showPayload() throws {
    let spec = Data(#"{"type":"table","columns":["A"],"rows":[[1]]}"#.utf8)
    let content = try #require(ArtifactContent(asset: Self.asset(.show), data: spec, scheme: .dark))
    #expect(content.entry == .bundled("index.html"))
    let payload = try Self.object(content.payloadJSON)
    let artifact = try #require(payload["artifact"] as? [String: Any])
    #expect(artifact["kind"] as? String == "show")
    #expect((artifact["spec"] as? [String: Any])?["type"] as? String == "table")
    #expect((payload["theme"] as? [String: Any])?["scheme"] as? String == "dark")
  }

  @Test("The payload carries the reader's language and the time cut to the minute")
  func clock() throws {
    let spec = Data(#"{"type":"table","columns":["A"],"rows":[[1]]}"#.utf8)
    let now = Date(timeIntervalSince1970: 1_765_908_037)  // 2025-12-16T18:00:37Z
    let content = try #require(
      ArtifactContent(
        asset: Self.asset(.show), data: spec, scheme: .light, locale: Locale(identifier: "de_DE"), now: now))
    let payload = try Self.object(content.payloadJSON)
    #expect(payload["locale"] as? String == "de-DE")
    #expect(payload["now"] as? String == "2025-12-16T18:00:00Z")
    let markdown = try #require(
      ArtifactContent(
        asset: Self.asset(.doc, format: .markdown), data: Data("# Hi".utf8), scheme: .light,
        locale: Locale(identifier: "en_US"),
        now: now))
    #expect(try Self.object(markdown.payloadJSON)["locale"] as? String == "en-US")
  }

  @Test("A file that is not a JSON object is no show spec")
  func badSpec() {
    #expect(ArtifactContent(asset: Self.asset(.show), data: Data("[1, 2]".utf8), scheme: .light) == nil)
    #expect(ArtifactContent(asset: Self.asset(.show), data: Data("not json".utf8), scheme: .light) == nil)
  }

  @Test("A markdown document goes to the renderer with its title; an HTML document is its own page with no payload")
  func documents() throws {
    let markdown = try #require(
      ArtifactContent(
        asset: Self.asset(.doc, format: .markdown, title: "Report"), data: Data("# Hi".utf8), scheme: .light))
    #expect(markdown.entry == .bundled("index.html"))
    let artifact = try #require(try Self.object(markdown.payloadJSON)["artifact"] as? [String: Any])
    #expect(artifact["format"] as? String == "markdown")
    #expect(artifact["title"] as? String == "Report")
    #expect(artifact["content"] as? String == "# Hi")

    let html = try #require(
      ArtifactContent(asset: Self.asset(.doc, format: .html), data: Data("<p>x</p>".utf8), scheme: .dark))
    #expect(html.entry == .html("<p>x</p>"))
    #expect(html.payloadJSON == nil)
  }

  @Test("Share files are named after the title with the format's extension")
  func exportNames() {
    let report = Self.asset(.doc, format: .markdown, title: "Week 12 / report")
    #expect(ArtifactExport.fileName(for: report) == "Week 12 - report.md")
    #expect(ArtifactExport.fileName(for: Self.asset(.doc, format: .html)) == "artifact-doc-1.html")
    #expect(ArtifactExport.fileName(for: Self.asset(.show, title: "Cost")) == "Cost.json")
  }

  @Test("The size line names the format and the file size")
  func detailLine() {
    let line = ArtifactLabels.detail(for: Self.asset(.doc, format: .html))
    #expect(line.hasPrefix("HTML · "))
  }

  @Test("At most three islands are live: the most recently shown; one that leaves frees its place")
  func budget() {
    let budget = ArtifactIslandBudget()
    for id in ["a", "b", "c", "d"] { budget.setVisible(id, true) }
    #expect(budget.liveCount == 3)
    #expect(!budget.isLive("a"))
    #expect(["b", "c", "d"].allSatisfy(budget.isLive))
    budget.setVisible("d", false)
    #expect(budget.isLive("a"))
    #expect(!budget.isLive("d"))
    budget.setVisible("a", true)
    #expect(budget.isLive("a") && budget.liveCount == 3)
  }

  @Test("An island over the budget with no snapshot yet holds a web view; its snapshot ends that")
  func budgetFirstSnapshot() throws {
    let budget = ArtifactIslandBudget()
    for id in ["a", "b", "c", "d"] { budget.setVisible(id, true) }
    #expect(!budget.isLive("a"))
    #expect(budget.showsWebView("a", snapshotKey: "a/light"))
    budget.store(try #require(Self.pixel()), for: "a/light")
    #expect(!budget.showsWebView("a", snapshotKey: "a/light"))
    #expect(budget.showsWebView("a", snapshotKey: "a/dark"))
  }

  private static func pixel() -> CGImage? {
    CGContext(
      data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
  }

  @Test(
    "A card built again keeps its island: the old view's disappearance after the new one's appearance changes nothing")
  func budgetSurvivesARebuiltCard() {
    let budget = ArtifactIslandBudget()
    let old = UUID()
    let new = UUID()
    budget.setVisible("pin", true, viewer: old)
    // The layout changed: the new card appears first, the old one disappears after it.
    budget.setVisible("pin", true, viewer: new)
    budget.setVisible("pin", false, viewer: old)
    #expect(budget.isLive("pin"))
    // The new card's own report still takes it off screen.
    budget.setVisible("pin", false, viewer: new)
    #expect(!budget.isLive("pin"))
  }

  @Test("A repeated on-screen report moves the island to the newest slot")
  func budgetRecency() {
    let budget = ArtifactIslandBudget()
    for id in ["a", "b", "c", "d"] { budget.setVisible(id, true) }
    budget.setVisible("a", true, viewer: UUID())
    #expect(budget.isLive("a"))
    #expect(!budget.isLive("b"))
  }

  @Test("A hide that leaves the island shown by another view keeps its place in the order")
  func budgetHideKeepsPlace() {
    let budget = ArtifactIslandBudget()
    let first = UUID()
    let second = UUID()
    budget.setVisible("x", true, viewer: first)
    budget.setVisible("x", true, viewer: second)
    for id in ["a", "b", "c"] { budget.setVisible(id, true) }
    budget.setVisible("x", false, viewer: first)
    #expect(!budget.isLive("x"))
    #expect(["a", "b", "c"].allSatisfy(budget.isLive))
  }

  @Test("A held island stays on screen whatever its views report")
  func budgetHold() {
    let budget = ArtifactIslandBudget()
    budget.hold("pin")
    budget.setVisible("pin", false, viewer: UUID())
    #expect(budget.isLive("pin"))
  }

  @Test("A new version of a pin replaces the snapshot of the one before, in the same colour scheme only")
  func oldVersionsLeaveNoSnapshot() throws {
    let budget = ArtifactIslandBudget()
    let image = try #require(Self.pixel())
    budget.store(image, for: "pin/my-key-100/light")
    budget.store(image, for: "pin/my-key-101/dark")
    budget.store(image, for: "pin/my-key-200/light")
    #expect(budget.snapshot(for: "pin/my-key-100/light") == nil)
    #expect(budget.snapshot(for: "pin/my-key-101/dark") != nil)
    #expect(budget.snapshot(for: "pin/my-key-200/light") != nil)
  }

  private func status(
    height: Double = 120, ready: Bool = true, renders: Int = 1, reports: Int = 3, failure: String? = nil,
    age: Double = 30
  ) -> ArtifactIslandStatus {
    ArtifactIslandStatus(
      id: "i", height: height, isReady: ready, renderCount: renders, isRefused: false, failure: failure, age: age,
      heightReports: reports)
  }

  @Test(
    "An island is judged by what it reported: none, height 0, not ready, not rendered, failed; a young one is not judged"
  )
  func islandProblems() {
    #expect(status().problem() == nil)
    #expect(status(ready: false, renders: 0, reports: 0).problem() == .noHeightReport)
    #expect(status(height: 0).problem() == .heightZero)
    #expect(status(ready: false).problem() == .notReady)
    #expect(status(renders: 0).problem() == .notRendered)
    #expect(status(renders: 0).problem(needsRender: false) == nil)
    #expect(status(failure: "load").problem() == .failed)
    #expect(status(height: 0, age: 2).problem() == nil)
  }

  private struct ScriptedLoader: ReplyAssetLoader {
    struct Failure: Error {}
    let calls: Calls

    final class Calls: @unchecked Sendable {
      // Tests only, touched from the main actor's tasks one at a time.
      var count = 0
      var fail = true
    }

    func data(for ref: ReplyAssetRef) async throws -> Data {
      calls.count += 1
      if calls.fail { throw Failure() }
      return Data("{}".utf8)
    }
  }

  @Test("The store remembers a failure until retry, and keeps a loaded file")
  func storeRetry() async {
    let calls = ScriptedLoader.Calls()
    let store = ArtifactStore(loader: ScriptedLoader(calls: calls))
    let ref = ReplyAssetRef(memoID: "m", assetID: "a")
    #expect(store.phase(for: ref) == .loading)
    await store.load(ref)
    #expect(store.phase(for: ref) == .failed)
    await store.load(ref)
    #expect(calls.count == 1)
    calls.fail = false
    await store.retry(ref)
    #expect(store.phase(for: ref) == .loaded(Data("{}".utf8)))
    await store.load(ref)
    #expect(calls.count == 2)
  }

  @Test("A seeded file stays loaded through a retry that fails: the retry never drops the only copy")
  func seededFileSurvivesRetry() async {
    let calls = ScriptedLoader.Calls()
    let store = ArtifactStore(loader: ScriptedLoader(calls: calls))
    let ref = ReplyAssetRef(memoID: "m", assetID: "seeded")
    store.seed(Data("{}".utf8), for: ref)
    await store.retry(ref)
    #expect(calls.count == 1)
    #expect(store.phase(for: ref) == .loaded(Data("{}".utf8)))
  }
}
