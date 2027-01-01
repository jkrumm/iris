import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// The one card's borrow of a page. Everything a page reports goes through it, so what an older borrow reports is dropped.
@MainActor
@Observable
final class ArtifactLease {
  @ObservationIgnored let page: any ArtifactPage
  @ObservationIgnored let viewer: UUID
  /// A page of this borrow alone (an HTML document), torn down when it is given back.
  @ObservationIgnored let isOwn: Bool
  @ObservationIgnored let entry: ArtifactEntry
  @ObservationIgnored let grantedAt: Int
  /// The card's `WebView` holds the page; a `WebPage` may sit in one `WebView` only.
  @ObservationIgnored var isMounted = false
  @ObservationIgnored var generation = 0
  /// The page gave up on an earlier borrow's content: it is torn down when this borrow gives it back.
  @ObservationIgnored var dropsPage = false
  /// The page's height, once it has rendered this card's content.
  fileprivate(set) var height: CGFloat?
  fileprivate(set) var isRendered = false
  fileprivate(set) var isRefused = false
  fileprivate(set) var hasFailed = false
  /// The card has to drop its `WebView`; the page is free once it has.
  fileprivate(set) var isRevoked = false

  init(page: any ArtifactPage, viewer: UUID, isOwn: Bool, entry: ArtifactEntry, grantedAt: Int) {
    self.page = page
    self.viewer = viewer
    self.isOwn = isOwn
    self.entry = entry
    self.grantedAt = grantedAt
  }
}

/// The app's web pages for inline artifacts: at most `maxLive` bundled pages, kept warm and lent to the cards on screen. A card
/// off screen holds none and shows the snapshot its page left behind, or the placeholder. An HTML document gets a page of its
/// own, outside the count, for as long as its card is on screen.
///
/// A card is on screen while its own view says so (`setVisible` with its viewer id): a rebuilt card is another viewer, so the
/// old one's disappearance cannot take the new one off screen.
@MainActor
@Observable
public final class ArtifactPagePool {
  public static let shared = ArtifactPagePool()
  public static let defaultMaxLive = 3
  private static let snapshotLimit = 60

  typealias MakePage = @MainActor (ArtifactPageContent) -> any ArtifactPage

  private struct Request {
    var id: String
    var snapshotKey: String
    var content: ArtifactPageContent
  }

  public let maxLive: Int
  private var leases: [UUID: ArtifactLease] = [:]
  private var snapshots: [String: CGImage] = [:]
  @ObservationIgnored private var snapshotOrder: [String] = []
  @ObservationIgnored private var requests: [UUID: Request] = [:]
  /// The viewers on screen, by when they last came on.
  @ObservationIgnored private var visible: [UUID: Int] = [:]
  /// Ids a host with no display holds on screen: its scroll views report nothing visible there.
  @ObservationIgnored private var held: Set<String> = []
  @ObservationIgnored private var free: [any ArtifactPage] = []
  @ObservationIgnored private var clock = 0
  @ObservationIgnored private let makePage: MakePage
  @ObservationIgnored private let memoryPressure: any DispatchSourceMemoryPressure

  public convenience init(maxLive: Int = ArtifactPagePool.defaultMaxLive) {
    self.init(maxLive: maxLive) { ArtifactWebPage(content: $0) }
  }

  init(maxLive: Int, makePage: @escaping MakePage) {
    self.maxLive = max(1, maxLive)
    self.makePage = makePage
    memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
    memoryPressure.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.dropFreePages() }
    }
    memoryPressure.activate()
    ArtifactIslandLedger.register(self)
  }

  // MARK: What a card tells the pool

  /// What the card `viewer` of artifact `id` would show; a change re-renders the page it holds.
  func request(viewer: UUID, id: String, snapshotKey: String, content: ArtifactPageContent) {
    let request = Request(id: id, snapshotKey: snapshotKey, content: content)
    let before = requests.updateValue(request, forKey: viewer)
    if let lease = leases[viewer], !lease.isRevoked, before?.content != content {
      if lease.entry == content.entry { render(lease, request) } else { revoke(lease) }
    }
    balance()
  }

  func setVisible(_ viewer: UUID, _ isVisible: Bool) {
    if isVisible {
      guard visible[viewer] == nil else { return }
      visible[viewer] = tick()
    } else {
      guard visible.removeValue(forKey: viewer) != nil else { return }
    }
    balance()
  }

  /// The card is gone, and its `WebView` with it.
  func remove(viewer: UUID) {
    requests[viewer] = nil
    visible[viewer] = nil
    guard let lease = leases[viewer] else { return }
    lease.isRevoked = true
    // The next turn: the view tree has dropped the `WebView` by then.
    Task { returned(lease) }
  }

  /// Keeps `id` on screen whatever its views report afterwards (the Mac snapshot run, whose windows are never shown).
  public func hold(_ id: String) {
    held.insert(id)
    balance()
  }

  func lease(for viewer: UUID) -> ArtifactLease? { leases[viewer] }

  func mounted(_ lease: ArtifactLease) { lease.isMounted = true }

  /// The card's `WebView` is gone: a revoked page is free now.
  func unmounted(_ lease: ArtifactLease) {
    lease.isMounted = false
    guard lease.isRevoked else { return }
    returned(lease)
  }

  // MARK: Pages

  /// Starts one page ahead of the first card that needs it.
  public func warm() {
    guard pooledCount == 0 else { return }
    let content = ArtifactPageContent(
      entry: .bundled(ArtifactContent.rendererPage), payloadJSON: nil, colorScheme: .light)
    free.append(makePage(content))
  }

  func dropFreePages() {
    for page in free { page.teardown() }
    free = []
  }

  /// Pooled pages alive, free or lent.
  var pooledCount: Int { free.count + leases.values.filter { !$0.isOwn }.count }

  var summary: String {
    let lent = leases.values.map { requests[$0.viewer]?.id ?? "-" }.sorted()
    return "pool maxLive=\(maxLive) onScreen=\(visible.count) lent=\(lent) free=\(free.count) held=\(held.sorted()) "
      + "snapshots=\(snapshots.count)"
  }

  // MARK: Snapshots

  public func snapshot(for key: String) -> CGImage? { snapshots[key] }

  /// One snapshot per artifact and colour scheme: a new version of a pin drops the snapshot of the one before.
  func store(_ image: CGImage, for key: String) {
    let artifact = Self.versionless(key)
    snapshotOrder.removeAll { Self.versionless($0) == artifact }
    snapshotOrder.append(key)
    var kept = snapshots.filter { Self.versionless($0.key) != artifact }
    kept[key] = image
    while snapshotOrder.count > Self.snapshotLimit { kept[snapshotOrder.removeFirst()] = nil }
    snapshots = kept
  }

  /// A pin's snapshot key without its version: the asset id of a pin ends in `-<unix time>` (`PinCard.assetID`), so
  /// `pin/<key>-<time>/light` is `pin/<key>/light`, with or without a trailing `/titled`. A pin key may hold dashes, so only
  /// an all-digit tail counts.
  private static func versionless(_ key: String) -> String {
    let scheme = key.hasSuffix("/titled") ? key.dropLast("/titled".count) : key[...]
    guard key.hasPrefix("pin/"), let slash = scheme.lastIndex(of: "/") else { return key }
    let asset = key[..<slash]
    guard let dash = asset.lastIndex(of: "-") else { return key }
    let version = asset[asset.index(after: dash)...]
    guard !version.isEmpty, version.allSatisfy(\.isNumber) else { return key }
    return String(asset[..<dash]) + String(key[slash...])
  }

  // MARK: Lending

  private func tick() -> Int {
    clock += 1
    return clock
  }

  private func isShown(_ viewer: UUID) -> Bool {
    visible[viewer] != nil || requests[viewer].map { held.contains($0.id) } == true
  }

  /// Takes pages from cards that left the screen and lends them to the cards on it: first the ones with nothing to show, the
  /// newest first. A card with no snapshot may take the page of one that has its snapshot already.
  private func balance() {
    for lease in leases.values where !lease.isRevoked && !isShown(lease.viewer) { revoke(lease) }
    let waiting = requests.keys.filter { leases[$0] == nil && isShown($0) }
      .sorted { first, second in
        let bare = (hasSnapshot(first), hasSnapshot(second))
        if bare.0 != bare.1 { return !bare.0 }
        return (visible[first] ?? 0) > (visible[second] ?? 0)
      }
    var starved = 0
    for viewer in waiting {
      guard let request = requests[viewer] else { continue }
      if case .html = request.content.entry {
        grant(viewer, request, page: makePage(request.content), isOwn: true)
      } else if let page = free.popLast() {
        grant(viewer, request, page: page, isOwn: false)
      } else if pooledCount < maxLive {
        grant(viewer, request, page: makePage(request.content), isOwn: false)
      } else if !hasSnapshot(viewer) {
        starved += 1
      }
    }
    reclaim(for: starved)
  }

  private func reclaim(for starved: Int) {
    var coming = leases.values.filter { !$0.isOwn && $0.isRevoked }.count
    var freed = false
    let spare = leases.values.filter { !$0.isOwn && !$0.isRevoked && $0.isRendered && hasSnapshot($0.viewer) }
      .sorted { $0.grantedAt < $1.grantedAt }
    for lease in spare where coming < starved {
      coming += 1
      freed = freed || !lease.isMounted
      revoke(lease)
    }
    if freed { balance() }
  }

  private func hasSnapshot(_ viewer: UUID) -> Bool {
    requests[viewer].map { snapshots[$0.snapshotKey] != nil } == true
  }

  private func grant(_ viewer: UUID, _ request: Request, page: any ArtifactPage, isOwn: Bool) {
    let lease = ArtifactLease(
      page: page, viewer: viewer, isOwn: isOwn, entry: request.content.entry, grantedAt: tick())
    leases[viewer] = lease
    page.begin(borrower: request.id)
    page.onHeight = { [weak self, weak lease] height in
      guard let self, let lease, self.isCurrent(lease), lease.isRendered else { return }
      self.measured(height, for: lease)
    }
    render(lease, request)
  }

  private func render(_ lease: ArtifactLease, _ request: Request) {
    lease.generation += 1
    let generation = lease.generation
    let isStale = { [weak self] in self?.isCurrent(lease) != true || lease.generation != generation }
    Task {
      let rendering = await lease.page.render(request.content)
      guard let rendering else {
        gaveUp(lease, generation: generation)
        return
      }
      guard !isStale() else { return }
      lease.isRefused = rendering.isRefused
      lease.isRendered = true
      measured(rendering.height, for: lease)
      guard !rendering.isRefused, let image = await lease.page.snapshot(), !isStale() else { return }
      store(image, for: request.snapshotKey)
      balance()
    }
  }

  /// A page that could not render is not lent again, whoever holds it by now.
  private func gaveUp(_ lease: ArtifactLease, generation: Int) {
    if isCurrent(lease) {
      // A newer render of the same borrow follows and speaks for itself.
      if lease.generation == generation { lease.hasFailed = true }
    } else if let index = free.firstIndex(where: { $0 === lease.page }) {
      free.remove(at: index).teardown()
    } else if let holder = leases.values.first(where: { $0.page === lease.page }) {
      holder.dropsPage = true
      if holder !== lease {
        revoke(holder)
        balance()
      }
    }
  }

  private func measured(_ height: CGFloat, for lease: ArtifactLease) {
    guard height >= 1 else { return }
    lease.height = height
    if let id = requests[lease.viewer]?.id { ArtifactHeightCache.store(height, for: id) }
  }

  private func isCurrent(_ lease: ArtifactLease) -> Bool { leases[lease.viewer] === lease && !lease.isRevoked }

  private func revoke(_ lease: ArtifactLease) {
    lease.isRevoked = true
    if !lease.isMounted { release(lease) }
  }

  private func returned(_ lease: ArtifactLease) {
    guard leases[lease.viewer] === lease else { return }
    release(lease)
    balance()
  }

  private func release(_ lease: ArtifactLease) {
    leases[lease.viewer] = nil
    lease.page.onHeight = nil
    lease.page.end()
    if lease.isOwn || lease.hasFailed || lease.dropsPage { lease.page.teardown() } else { free.append(lease.page) }
  }
}

extension EnvironmentValues {
  /// The pool a screen's artifacts borrow from; `nil` is the app's one, `ArtifactPagePool.shared`.
  @Entry public var artifactPagePool: ArtifactPagePool?
}
