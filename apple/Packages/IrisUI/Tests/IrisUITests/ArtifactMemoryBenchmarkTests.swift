#if os(macOS)
  import AppKit
  import IrisCore
  import SwiftUI
  import Testing

  @testable import IrisUI

  /// Ten chart cards in one conversation on the Mac: the time to the first render, the summed footprint of the WebContent
  /// processes that appeared, and that the last card renders once scrolled to. Off unless `IRIS_MEASURE` is set (`cold`, or
  /// `warm` for a pool with its page warmed first); run it filtered, through `scripts/apple-slot`.
  @MainActor
  @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["IRIS_MEASURE"] != nil))
  struct ArtifactMemoryBenchmarkTests {
    private struct NoLoader: ReplyAssetLoader {
      func data(for ref: ReplyAssetRef) async throws -> Data { Data() }
    }

    private static func run(_ path: String, _ args: [String]) -> String {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: path)
      process.arguments = args
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = Pipe()
      try? process.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return String(bytes: data, encoding: .utf8) ?? ""
    }

    private static func webContent() -> Set<String> {
      Set(run("/usr/bin/pgrep", ["-f", "com.apple.WebKit.WebContent"]).split(separator: "\n").map(String.init))
    }

    private static func megabytes(_ pids: Set<String>) -> Double {
      var total = 0.0
      for pid in pids {
        let output = run("/usr/bin/footprint", ["-p", pid])
        guard let match = output.firstMatch(of: /Footprint: ([0-9.]+) (KB|MB|GB)/), let value = Double(match.1) else {
          continue
        }
        total += match.2 == "KB" ? value / 1024 : match.2 == "GB" ? value * 1024 : value
      }
      return total
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
      (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scrollView(in:)).first
    }

    // swiftlint:disable:next function_body_length - one timed sequence from cold start to the scrolled-to end
    @Test("ten chart cards") func tenCards() async throws {
      let store = ArtifactStore(loader: NoLoader())
      var assets: [ArtifactAsset] = []
      for index in 0..<10 {
        let asset = ArtifactAsset(
          ref: ReplyAssetRef(memoID: "m", assetID: "chart\(index)"), kind: .show, index: index, bytes: 0)
        let spec =
          #"{"type":"chart","kind":"bar","title":"Chart","x":["Mon","Tue","Wed"],"series":[{"name":"Memos","values":[4,7,5]}]}"#
        store.seed(Data(spec.utf8), for: asset.ref)
        assets.append(asset)
      }
      let before = Self.webContent()
      let pool = ArtifactPagePool()
      if ProcessInfo.processInfo.environment["IRIS_MEASURE"] == "warm" {
        pool.warm()
        try await Task.sleep(for: .seconds(5))
      }
      let start = ContinuousClock.now
      let view = ScrollView {
        VStack(spacing: 12) {
          ForEach(assets, id: \.ref) { ArtifactPreviewCard(asset: $0) }
        }
        .padding()
      }
      .environment(\.artifactStore, store)
      .environment(\.artifactPagePool, pool)
      .frame(width: 600, height: 700)
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 600, height: 700), styleMask: [.titled], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(rootView: view)
      window.orderFrontRegardless()
      var first: Duration?
      var peak = 0.0
      var settled = 0.0
      var samples = 0
      while ContinuousClock.now - start < .seconds(20) {
        if first == nil, ArtifactIslandLedger.statuses().contains(where: { $0.renderCount > 0 }) {
          first = ContinuousClock.now - start
        }
        try await Task.sleep(for: .milliseconds(20))
        samples += 1
        if samples % 100 == 0 {
          let new = Self.webContent().subtracting(before)
          settled = Self.megabytes(new)
          peak = max(peak, settled)
          print("MEASURE t=\(ContinuousClock.now - start) processes=\(new.count) MB=\(settled)")
        }
      }
      print("MEASURE first=\(String(describing: first)) settled=\(settled) peak=\(peak)")
      for line in ArtifactIslandLedger.poolSummaries() { print("MEASURE \(line.prefix(300))") }
      let scroll = try #require(window.contentView.flatMap(Self.scrollView(in:)))
      let document = try #require(scroll.documentView)
      scroll.contentView.scroll(to: NSPoint(x: 0, y: document.frame.height - scroll.contentView.bounds.height))
      scroll.reflectScrolledClipView(scroll.contentView)
      try await Task.sleep(for: .seconds(5))
      for status in ArtifactIslandLedger.statuses() {
        print("MEASURE scrolled \(status.id) rendered=\(status.renderCount) height=\(status.height)")
      }
      for line in ArtifactIslandLedger.poolSummaries() { print("MEASURE \(line.prefix(300))") }
      window.close()
    }
  }
#endif
