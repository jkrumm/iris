import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// The files of a conversation's artifacts (a show spec's JSON, a document): each one fetched once through the app's
/// ``ReplyAssetLoader`` (the authenticated, disk-cached media path; the web view never loads anything itself), in flight at most
/// once, and kept for the life of the store. A failure is remembered: ``load(_:)`` leaves it, only ``retry(_:)`` fetches again.
@MainActor
@Observable
public final class ArtifactStore {
  public enum Phase: Equatable {
    case loading
    case loaded(Data)
    case failed
  }

  private var files: [ReplyAssetRef: Data] = [:]
  private var failed: Set<ReplyAssetRef> = []
  @ObservationIgnored private var inFlight: [ReplyAssetRef: Task<Void, Never>] = [:]
  @ObservationIgnored private let loader: any ReplyAssetLoader

  public init(loader: any ReplyAssetLoader) {
    self.loader = loader
  }

  public func phase(for ref: ReplyAssetRef) -> Phase {
    if let data = files[ref] { return .loaded(data) }
    return failed.contains(ref) ? .failed : .loading
  }

  /// A file the store already holds (snapshot runs, previews).
  public func seed(_ data: Data, for ref: ReplyAssetRef) {
    files[ref] = data
    failed.remove(ref)
  }

  /// Loads `ref` unless it is loaded, loading or failed. A load is shared: a caller that goes away does not cancel it for others.
  public func load(_ ref: ReplyAssetRef) async {
    guard files[ref] == nil, !failed.contains(ref) else { return }
    let task = inFlight[ref] ?? start(ref)
    await task.value
  }

  /// Fetches `ref` again, also when a file is held (a page that refused it asks again). A held file stays while the fetch runs and
  /// when it fails: a retry never drops the only copy.
  public func retry(_ ref: ReplyAssetRef) async {
    failed.remove(ref)
    let task = inFlight[ref] ?? start(ref)
    await task.value
  }

  private func start(_ ref: ReplyAssetRef) -> Task<Void, Never> {
    let loader = loader
    let task = Task { [weak self] in
      let data = try? await loader.data(for: ref)
      self?.finish(ref, data: data)
    }
    inFlight[ref] = task
    return task
  }

  private func finish(_ ref: ReplyAssetRef, data: Data?) {
    inFlight[ref] = nil
    if let data { files[ref] = data } else if files[ref] == nil { failed.insert(ref) }
  }
}

/// Keeps at most ``maxLive`` inline artifact islands alive in one conversation: the ones on screen, the most recently shown
/// first. An island that leaves the screen (or loses its place to a newer one) is shown as the snapshot it left behind, and
/// is revived when it scrolls back in. One budget per conversation screen.
///
/// An island is on screen while any view of it says so: a layout change builds the card again (the old view's disappearance can
/// arrive after the new one's appearance), and two reports about one id must not cancel each other.
@MainActor
@Observable
public final class ArtifactIslandBudget {
  public static let defaultMaxLive = 3
  /// The viewer of a caller that names none.
  private static let anonymous = UUID()

  public let maxLive: Int
  /// On-screen islands, ordered by their last report of being on screen (the newest last).
  private var visible: [String] = []
  /// The views that report each island as on screen.
  @ObservationIgnored private var viewers: [String: Set<UUID>] = [:]
  /// Ids a host with no display holds on screen: its scroll views report nothing visible there.
  private var held: Set<String> = []
  private var snapshots: [String: CGImage] = [:]
  #if DEBUG
    /// Every call of `setVisible`, in order: shows whether an island flips between on and off screen.
    @ObservationIgnored private var history: [String] = []
  #endif

  public init(maxLive: Int = ArtifactIslandBudget.defaultMaxLive) {
    self.maxLive = max(1, maxLive)
    ArtifactIslandLedger.register(self)
  }

  /// The ids the budget holds on screen and the ones it lets live, for a run that has to say why an island is not.
  var summary: String {
    "budget maxLive=\(maxLive) onScreen=\(visible) live=\(Array(visible.suffix(maxLive))) held=\(held.sorted()) snapshots=\(snapshots.count)"
      + historyText
  }

  private var historyText: String {
    #if DEBUG
      " calls=\(history.suffix(40))"
    #else
      ""
    #endif
  }

  /// The island `id` came on screen or left it, as seen by one view (`viewer`).
  public func setVisible(_ id: String, _ isVisible: Bool, viewer: UUID? = nil, from source: String = "") {
    #if DEBUG
      history.append("\(isVisible ? "+" : "-")\(source)\(id.dropFirst(4))")
    #endif
    let who = viewer ?? Self.anonymous
    var seen = viewers[id] ?? []
    if isVisible { seen.insert(who) } else { seen.remove(who) }
    viewers[id] = seen.isEmpty ? nil : seen
    if seen.isEmpty, held.contains(id) { return }
    let shown = !seen.isEmpty || held.contains(id)
    // A hide that leaves the island shown (another view still reports it) changes nothing, not even its place in the order.
    if shown, !isVisible { return }
    visible.removeAll { $0 == id }
    if shown { visible.append(id) }
  }

  /// Keeps `id` on screen whatever the scroll views report afterwards (the Mac snapshot run, whose windows are never shown).
  public func hold(_ id: String) {
    held.insert(id)
    setVisible(id, true)
  }

  /// `id` may hold a live web view now.
  public func isLive(_ id: String) -> Bool {
    visible.suffix(maxLive).contains(id)
  }

  /// Whether the island `id` holds a web view now: one the budget lets live, and any island with no snapshot under `key` yet. Its web
  /// view takes that snapshot once the payload renders, so an island the budget never let live is not an empty space on screen.
  public func showsWebView(_ id: String, snapshotKey key: String) -> Bool {
    isLive(id) || snapshots[key] == nil
  }

  /// How many islands are live.
  public var liveCount: Int { min(visible.count, maxLive) }

  public func snapshot(for id: String) -> CGImage? { snapshots[id] }

  /// One snapshot per island and colour scheme: a new version of a pin drops the snapshot of the one before.
  public func store(_ image: CGImage, for id: String) {
    let island = Self.versionless(id)
    snapshots = snapshots.filter { Self.versionless($0.key) != island }
    snapshots[id] = image
  }

  /// A pin's snapshot key without its version: the asset id of a pin ends in `-<unix time>` (`PinCard.assetID`), so
  /// `pin/<key>-<time>/light` is `pin/<key>/light`. A pin key may hold dashes, so only an all-digit tail counts.
  private static func versionless(_ key: String) -> String {
    guard key.hasPrefix("pin/"), let slash = key.lastIndex(of: "/") else { return key }
    let asset = key[..<slash]
    guard let dash = asset.lastIndex(of: "-") else { return key }
    let version = asset[asset.index(after: dash)...]
    guard !version.isEmpty, version.allSatisfy(\.isNumber) else { return key }
    return String(asset[..<dash]) + String(key[slash...])
  }
}

extension EnvironmentValues {
  /// The artifact files of the conversation being shown; `nil` shows every artifact fence as code.
  @Entry public var artifactStore: ArtifactStore?
  /// The live-island budget of the conversation being shown; `nil` keeps every island live (a screen with one artifact).
  @Entry public var artifactIslandBudget: ArtifactIslandBudget?
  /// Opens an artifact's viewer (the Mac opens a window); `nil` presents it over the screen.
  @Entry public var openArtifact: OpenArtifactAction?
}

/// What `\.openArtifact` holds: called like a function, `openArtifact(request)`.
public struct OpenArtifactAction {
  private let handler: @MainActor (ArtifactViewerRequest) -> Void

  public init(_ handler: @escaping @MainActor (ArtifactViewerRequest) -> Void) {
    self.handler = handler
  }

  @MainActor public func callAsFunction(_ request: ArtifactViewerRequest) {
    handler(request)
  }
}
