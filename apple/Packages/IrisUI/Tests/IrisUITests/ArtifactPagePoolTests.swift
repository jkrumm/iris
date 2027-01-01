import CoreGraphics
import Foundation
import Testing

@testable import IrisUI

/// A page with no WebContent process: it renders when the test says so.
@MainActor
private final class FakePage: ArtifactPage {
  var onHeight: ((CGFloat) -> Void)?
  var borrower: String?
  var isTornDown = false
  private var waiting: [CheckedContinuation<ArtifactRendering?, Never>] = []
  var renders = 0

  func begin(borrower: String) { self.borrower = borrower }
  func end() { borrower = nil }
  func render(_ content: ArtifactPageContent) async -> ArtifactRendering? {
    renders += 1
    return await withCheckedContinuation { waiting.append($0) }
  }
  func snapshot() async -> CGImage? {
    CGContext(
      data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
  }
  func teardown() { isTornDown = true }

  var isRendering: Bool { !waiting.isEmpty }
  func finish(_ height: CGFloat?) {
    waiting.removeFirst().resume(returning: height.map { ArtifactRendering(height: $0, isRefused: false) })
  }
}

@MainActor
private final class Pages {
  var made: [FakePage] = []
  // swiftlint:disable:next unowned_variable_capture - the pool is this object's own, so it never outlives it
  lazy var pool = ArtifactPagePool(maxLive: 3) { [unowned self] _ in
    let page = FakePage()
    made.append(page)
    return page
  }
}

@MainActor
struct ArtifactPagePoolTests {
  private static let bundled = ArtifactEntry.bundled("index.html")

  private func content(_ entry: ArtifactEntry = bundled, payload: String = "{}") -> ArtifactPageContent {
    ArtifactPageContent(entry: entry, payloadJSON: payload, colorScheme: .light)
  }

  @discardableResult
  private func card(
    _ pages: Pages, _ id: String, entry: ArtifactEntry = bundled, shown: Bool = true, viewer: UUID = UUID()
  ) -> UUID {
    pages.pool.request(viewer: viewer, id: id, snapshotKey: "\(id)/light", content: content(entry))
    if shown { pages.pool.setVisible(viewer, true) }
    return viewer
  }

  /// Lets the pool's tasks run until `done`.
  private func until(_ done: () -> Bool) async {
    for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(2)) }
    #expect(done())
  }

  private func render(_ page: FakePage, height: CGFloat) async {
    await until { page.isRendering }
    page.finish(height)
  }

  @Test("Twenty cards shown in turn create at most three pages")
  func twentyCards() async {
    let pages = Pages()
    for index in 0..<20 {
      let viewer = card(pages, "card-\(index)")
      let lease = pages.pool.lease(for: viewer)
      #expect(lease != nil)
      if let page = lease?.page as? FakePage { await render(page, height: 200) }
      await until { pages.pool.snapshot(for: "card-\(index)/light") != nil }
      pages.pool.setVisible(viewer, false)
    }
    #expect(pages.made.count <= 3)
    #expect(pages.pool.pooledCount <= 3)
  }

  @Test("A card never shown creates no page")
  func neverShown() {
    let pages = Pages()
    for index in 0..<5 { card(pages, "card-\(index)", shown: false) }
    #expect(pages.made.isEmpty)
  }

  @Test("A late height of the last borrower changes nothing")
  func lateHeight() async throws {
    let pages = Pages()
    let first = card(pages, "late-first")
    let firstLease = try #require(pages.pool.lease(for: first))
    let page = try #require(firstLease.page as? FakePage)
    let late = page.onHeight
    await render(page, height: 200)
    await until { firstLease.height == 200 }
    pages.pool.remove(viewer: first)
    await until { pages.pool.lease(for: first) == nil }

    let second = card(pages, "late-second")
    let lease = try #require(pages.pool.lease(for: second))
    #expect(lease.page === firstLease.page)
    // The page still holds the first card's content: its heights are not the second's.
    page.onHeight?(999)
    late?(998)
    #expect(lease.height == nil)
    await render(page, height: 300)
    await until { lease.height == 300 }
    late?(997)
    #expect(lease.height == 300)
    #expect(firstLease.height == 200)
  }

  @Test("A result of an older borrow is dropped")
  func olderResult() async throws {
    let pages = Pages()
    let first = card(pages, "old")
    let page = try #require(pages.pool.lease(for: first)?.page as? FakePage)
    await until { page.isRendering }
    pages.pool.setVisible(first, false)
    let second = card(pages, "new")
    let lease = try #require(pages.pool.lease(for: second))
    page.finish(200)
    await until { page.renders == 2 }
    #expect(!lease.isRendered && lease.height == nil)
    page.finish(nil)
  }

  @Test("A page returns only after its WebView is gone")
  func mountedPage() throws {
    let pages = Pages()
    let viewers = (0..<3).map { card(pages, "m\($0)") }
    let lease = try #require(pages.pool.lease(for: viewers[0]))
    pages.pool.mounted(lease)
    pages.pool.setVisible(viewers[0], false)
    #expect(lease.isRevoked)
    let next = card(pages, "m3")
    #expect(pages.pool.lease(for: next) == nil)
    pages.pool.unmounted(lease)
    #expect(pages.pool.lease(for: next)?.page === lease.page)
    #expect(pages.made.count == 3)
  }

  @Test("A card with nothing to show takes the page of one that has its snapshot")
  func fourthCard() async throws {
    let pages = Pages()
    let viewers = (0..<4).map { card(pages, "f\($0)") }
    #expect(pages.pool.lease(for: viewers[3]) == nil)
    let page = try #require(pages.pool.lease(for: viewers[0])?.page as? FakePage)
    await render(page, height: 100)
    await until { pages.pool.lease(for: viewers[3]) != nil }
    #expect(pages.pool.lease(for: viewers[0]) == nil)
    #expect(pages.made.count == 3)
  }

  @Test("A rebuilt card keeps its page: the old view's disappearance changes nothing for the new one")
  func rebuiltCard() {
    let pages = Pages()
    let old = card(pages, "pin")
    let new = card(pages, "pin")
    pages.pool.remove(viewer: old)
    #expect(pages.pool.lease(for: new) != nil)
  }

  @Test("A held artifact stays on screen whatever its views report")
  func held() {
    let pages = Pages()
    pages.pool.hold("pin")
    let viewer = card(pages, "pin", shown: false)
    #expect(pages.pool.lease(for: viewer) != nil)
  }

  @Test("An HTML document gets a page of its own, torn down when it leaves the screen")
  func htmlDocument() throws {
    let pages = Pages()
    for index in 0..<3 { card(pages, "b\(index)") }
    let viewer = card(pages, "doc", entry: .html("<p>x</p>"))
    let page = try #require(pages.pool.lease(for: viewer)?.page as? FakePage)
    #expect(pages.made.count == 4 && pages.pool.pooledCount == 3)
    pages.pool.setVisible(viewer, false)
    #expect(page.isTornDown)
  }

  @Test("A page that cannot render is not lent again")
  func failedPage() async throws {
    let pages = Pages()
    let viewer = card(pages, "bad")
    let lease = try #require(pages.pool.lease(for: viewer))
    let page = try #require(lease.page as? FakePage)
    await until { page.isRendering }
    page.finish(nil)
    await until { lease.hasFailed }
    pages.pool.setVisible(viewer, false)
    #expect(page.isTornDown)
    #expect(pages.pool.pooledCount == 0)
  }

  @Test("A page that gives up after its card left is not lent again")
  func failedAfterLeaving() async throws {
    let pages = Pages()
    let first = card(pages, "gone")
    let page = try #require(pages.pool.lease(for: first)?.page as? FakePage)
    await until { page.isRendering }
    pages.pool.setVisible(first, false)
    let second = card(pages, "next")
    #expect(pages.pool.lease(for: second)?.page === page)
    page.finish(nil)
    await until { pages.pool.lease(for: second)?.page !== page }
    #expect(page.isTornDown)
    #expect(pages.pool.lease(for: second) != nil && pages.made.count == 2)
  }

  @Test("One page is warmed and lent to the first card; dropping free pages tears it down")
  func warm() throws {
    let pages = Pages()
    pages.pool.warm()
    pages.pool.warm()
    #expect(pages.made.count == 1)
    let viewer = card(pages, "w")
    #expect(pages.pool.lease(for: viewer)?.page === pages.made[0])
    pages.pool.setVisible(viewer, false)
    pages.pool.dropFreePages()
    #expect(pages.made[0].isTornDown && pages.pool.pooledCount == 0)
  }

  @Test("A new version of a pin replaces the snapshot of the one before, in the same colour scheme only")
  func oldVersionsLeaveNoSnapshot() async throws {
    let pages = Pages()
    let pool = pages.pool
    let drawn = await FakePage().snapshot()
    let image = try #require(drawn)
    pool.store(image, for: "pin/my-key-100/light")
    pool.store(image, for: "pin/my-key-101/dark")
    pool.store(image, for: "pin/my-key-200/light")
    #expect(pool.snapshot(for: "pin/my-key-100/light") == nil)
    #expect(pool.snapshot(for: "pin/my-key-101/dark") != nil)
    #expect(pool.snapshot(for: "pin/my-key-200/light") != nil)
    pool.store(image, for: "pin/my-key-100/light/titled")
    pool.store(image, for: "pin/my-key-101/light/titled")
    #expect(pool.snapshot(for: "pin/my-key-100/light/titled") == nil)
    #expect(pool.snapshot(for: "pin/my-key-101/light/titled") != nil)
  }
}
