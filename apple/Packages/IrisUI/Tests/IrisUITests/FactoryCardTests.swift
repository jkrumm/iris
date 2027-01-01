import Foundation
import SwiftUI
import Synchronization
import Testing

@testable import IrisUI

#if os(macOS)
  import AppKit
#endif

/// The card of a factory document: drawn from the fence and the title alone, opened at the Console's own page.
@MainActor
struct FactoryCardTests {
  private static let id = "artifact_0f8fad5b-d9cb-469f-a165-70867728950e"
  private static let fence = "```iris-doc artifact=\(id)\n```"
  private static let console = URL(string: "https://console.example.com")!
  // swiftlint:disable:next force_unwrapping - a literal the test wrote, a wrong one should crash the run
  private static let page = URL(string: "https://console.example.com/artifacts/\(id)")!

  private static func asset(_ assetID: String, format: ArtifactAsset.Format? = nil, title: String? = nil)
    -> ArtifactAsset
  {
    ArtifactAsset(
      ref: ReplyAssetRef(memoID: "m", assetID: assetID), kind: .doc, index: 0, title: title, format: format, bytes: 0)
  }

  @Test("The page is the Console's base and the id of the fence, quoted or not")
  func page() {
    #expect(FactoryPage.url(fence: Self.fence, console: Self.console) == Self.page)
    let quoted = "```iris-doc artifact=\"\(Self.id)\"\n```"
    #expect(FactoryPage.url(fence: quoted, console: Self.console) == Self.page)
    #expect(FactoryPage.url(fence: Self.fence, console: nil) == nil)
    #expect(FactoryPage.url(fence: "```iris-doc title=x\nartifact=\(Self.id)\n```", console: Self.console) == nil)
    #expect(FactoryPage.url(fence: Self.fence, console: URL(string: "file:///tmp")) == nil)
  }

  @Test("Without a Console the card is no preview and never part of a row")
  func noConsoleNoRow() {
    let asset = Self.asset("a")
    let blocks = MessageBlock.split("\(Self.fence)\n\n\(Self.fence)").identified
    let second = ArtifactAsset(ref: asset.ref, kind: .doc, index: 1, bytes: 0)
    let artifacts = [asset.key: asset, second.key: second]
    #expect(MessageContentView.layout(blocks, artifacts: artifacts).map(\.blocks.count) == [1, 1])
    #expect(MessageContentView.layout(blocks, artifacts: artifacts, console: Self.console).map(\.blocks.count) == [2])
  }

  #if os(macOS)
    @MainActor private final class Opened { var urls: [URL] = [] }

    /// Records what was asked for and answers nothing.
    private final class RecordingLoader: ReplyAssetLoader {
      private let log = Mutex<[String]>([])
      var asked: [String] { log.withLock { $0 } }

      func data(for ref: ReplyAssetRef) async throws -> Data {
        log.withLock { $0.append(ref.assetID) }
        throw CancellationError()
      }
    }

    @Test(
      "A card draws from the title alone, asks for no asset and a click opens the Console's page",
      .timeLimit(.minutes(2)))
    func drawsAndOpens() async throws {
      let loader = RecordingLoader()
      let store = ArtifactStore(loader: loader)
      // The control: a stored document does ask for its file, so the card's silence is not the harness's.
      let stored = Self.asset("stored", format: .markdown)
      let opened = Opened()
      let hosting = NSHostingView(
        rootView: VStack {
          ArtifactPreviewCard(asset: Self.asset("card", title: "Release report"), source: Self.fence)
          ArtifactPreviewCard(asset: stored)
        }
        .environment(\.factoryConsole, Self.console)
        .environment(\.artifactStore, store)
        .environment(
          \.openURL,
          OpenURLAction { url in
            opened.urls.append(url)
            return .handled
          }
        )
        .frame(width: 390))
      hosting.frame = NSRect(x: 0, y: 0, width: 390, height: hosting.fittingSize.height)
      // A tap gesture hears a click only in a window that is ordered in, so it is, far off screen.
      let window = NSWindow(contentRect: hosting.frame, styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = hosting
      window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
      window.orderFrontRegardless()
      defer { window.close() }

      // The stored card asks for its file only once its view has appeared: the view appears while the run loop turns, and
      // its `.task` is a main-actor job, which runs only while this test suspends. So the wait does both. It has no
      // budget of its own, every other suite of the package shares the main actor: the time limit cancels the sleep.
      // Then the store's load is awaited, which returns once the loader has answered.
      while loader.asked.isEmpty {
        hosting.layoutSubtreeIfNeeded()
        Self.turn()
        try await Task.sleep(for: .milliseconds(20))
      }
      await store.load(stored.ref)
      #expect(store.phase(for: stored.ref) == .failed)

      // The head of the first card; window coordinates start at the bottom.
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(
          NSEvent.mouseEvent(
            with: type, location: NSPoint(x: 60, y: hosting.frame.height - 20), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        window.sendEvent(event)
      }
      Self.spin { !opened.urls.isEmpty }
      #expect(opened.urls == [Self.page])
      // Checked after the clicks, so the card has had its turns to ask for a file: only the stored one may have.
      #expect(loader.asked == ["stored"])
    }

    private static func turn() {
      RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
    }

    /// Turns the run loop, where SwiftUI renders and delivers a click, until `done`, at most 5 s. No main-actor task runs
    /// meanwhile.
    private static func spin(until done: () -> Bool) {
      let deadline = Date(timeIntervalSinceNow: 5)
      while !done(), Date() < deadline {
        turn()
      }
    }
  #endif
}
