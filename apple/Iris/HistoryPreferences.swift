import Foundation
import Synchronization

/// Remembers History's switch (Chats, Transcripts, All) between launches.
nonisolated protocol HistoryScopeStore: Sendable {
  func load() -> HistoryScope
  func save(_ scope: HistoryScope)
}

/// `UserDefaults` under `IrisHistoryScope`, which a launch argument of the same name overrides (`-IrisHistoryScope all`: the UI
/// tests that open a transcript start there). The first start, with nothing saved, is Chats.
nonisolated struct UserDefaultsHistoryScopeStore: HistoryScopeStore {
  static let key = "IrisHistoryScope"
  /// `nil` is the standard domain. A name rather than the `UserDefaults` object, which is not `Sendable`.
  private let suiteName: String?

  init(suiteName: String? = nil) {
    self.suiteName = suiteName
  }

  private var defaults: UserDefaults {
    suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
  }

  func load() -> HistoryScope {
    defaults.string(forKey: Self.key).flatMap(HistoryScope.init(rawValue:)) ?? .chats
  }

  func save(_ scope: HistoryScope) {
    defaults.set(scope.rawValue, forKey: Self.key)
  }
}

/// Nothing outlives the process: tests and every model that is not the iPhone's History (the Mac sets its scope from the sidebar).
nonisolated final class InMemoryHistoryScopeStore: HistoryScopeStore {
  private let scope: Mutex<HistoryScope>

  init(_ scope: HistoryScope = .all) {
    self.scope = Mutex(scope)
  }

  func load() -> HistoryScope { scope.withLock { $0 } }
  func save(_ scope: HistoryScope) { self.scope.withLock { $0 = scope } }
}

/// Which finished chats this device has opened: the answers newer than `baseline` that are not in `ids` are unread. The baseline is
/// the first launch with this feature, so the whole earlier history does not light up at once.
nonisolated struct HistorySeen: Codable, Equatable, Sendable {
  /// The most ids kept; the oldest go first.
  static let limit = 300

  var baseline: Date
  var ids: [String]

  mutating func insert(_ id: String) {
    guard !ids.contains(id) else { return }
    ids.append(id)
    if ids.count > Self.limit { ids.removeFirst(ids.count - Self.limit) }
  }
}

nonisolated protocol HistorySeenStore: Sendable {
  func load() -> HistorySeen?
  func save(_ seen: HistorySeen)
}

nonisolated struct UserDefaultsHistorySeenStore: HistorySeenStore {
  static let key = "iris.history.seen"
  private let suiteName: String?

  init(suiteName: String? = nil) {
    self.suiteName = suiteName
  }

  private var defaults: UserDefaults {
    suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
  }

  func load() -> HistorySeen? {
    defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(HistorySeen.self, from: $0) }
  }

  func save(_ seen: HistorySeen) {
    if let data = try? JSONEncoder().encode(seen) { defaults.set(data, forKey: Self.key) }
  }
}

nonisolated final class InMemoryHistorySeenStore: HistorySeenStore {
  private let seen: Mutex<HistorySeen?>

  init(_ seen: HistorySeen? = nil) {
    self.seen = Mutex(seen)
  }

  func load() -> HistorySeen? { seen.withLock { $0 } }
  func save(_ seen: HistorySeen) { self.seen.withLock { $0 = seen } }
}
