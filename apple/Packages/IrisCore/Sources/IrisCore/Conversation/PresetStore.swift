import Foundation
import OSLog
import Observation

/// Where the last known presets are kept, so the chip works offline and before the first answer of a launch.
public protocol PresetCache: Sendable {
  func load() -> PresetCatalog
  func save(_ catalog: PresetCatalog)
}

/// A cache in memory: tests and previews.
public final class InMemoryPresetCache: PresetCache, @unchecked Sendable {
  // @unchecked: every access holds `lock`.
  private let lock = NSLock()
  private var catalog: PresetCatalog

  public init(_ catalog: PresetCatalog = PresetCatalog()) {
    self.catalog = catalog
  }

  public func load() -> PresetCatalog { lock.withLock { catalog } }

  public func save(_ catalog: PresetCatalog) { lock.withLock { self.catalog = catalog } }
}

/// A cache in `UserDefaults`, one JSON value. Presets hold only labels, so there is nothing to protect.
public struct UserDefaultsPresetCache: PresetCache, @unchecked Sendable {
  // @unchecked: `UserDefaults` is thread safe.
  private let defaults: UserDefaults
  private let key: String

  public init(defaults: UserDefaults = .standard, key: String = "iris.modelPresets") {
    self.defaults = defaults
    self.key = key
  }

  public func load() -> PresetCatalog {
    guard let data = defaults.data(forKey: key),
      let list = try? JSONDecoder().decode(PresetList.self, from: data)
    else { return PresetCatalog() }
    return PresetCatalog(items: list.items)
  }

  public func save(_ catalog: PresetCatalog) {
    do {
      defaults.set(try JSONEncoder().encode(PresetList(items: catalog.items)), forKey: key)
    } catch {
      Logger(subsystem: "com.jkrumm.iris", category: "preferences").error(
        "\(key, privacy: .public) could not be written: \(String(describing: error), privacy: .private)")
    }
  }
}

/// The presets of the connected server, shared by every screen with a chip. It starts from the cache and takes the server's answer
/// when there is one; a failed fetch (offline, an older server without the route) keeps what is known, so the chip still works.
@MainActor
@Observable
public final class PresetStore {
  public private(set) var catalog: PresetCatalog

  @ObservationIgnored private let cache: any PresetCache
  @ObservationIgnored private var client: any APIClient
  @ObservationIgnored private var refreshing: Task<Void, Never>?

  public init(client: any APIClient, cache: any PresetCache = InMemoryPresetCache()) {
    self.client = client
    self.cache = cache
    catalog = cache.load()
  }

  /// Points the store at another connection (the connection changed; one store lives across it). What is known stays until the
  /// new server answers, and a request still out to the old one is cancelled and its answer dropped.
  public func use(client: any APIClient) {
    refreshing?.cancel()
    refreshing = nil
    self.client = client
  }

  /// Fetches the presets and keeps them. Calls that overlap share one request.
  public func refresh() async {
    if let refreshing {
      await refreshing.value
      return
    }
    let task = Task { [client] in
      guard let list = try? await client.presets(), !Task.isCancelled else { return }
      self.apply(PresetCatalog(items: list.items))
    }
    refreshing = task
    await task.value
    if refreshing == task { refreshing = nil }
  }

  private func apply(_ fetched: PresetCatalog) {
    guard fetched != catalog else { return }
    catalog = fetched
    cache.save(fetched)
  }
}
