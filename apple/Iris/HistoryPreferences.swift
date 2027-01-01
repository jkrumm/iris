import Foundation
import OSLog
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
    do {
      defaults.set(try JSONEncoder().encode(seen), forKey: Self.key)
    } catch {
      Logger(subsystem: "com.jkrumm.iris", category: "preferences").error(
        "\(Self.key, privacy: .public) could not be written: \(String(describing: error), privacy: .private)")
    }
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

/// Where the app was left, so that the next start can open there. Kept per server: a place of another one is never opened.
nonisolated struct LastPlace: Codable, Equatable, Sendable {
  /// An older place is not opened: History at the top is where a new day starts.
  static let maxAge: TimeInterval = 24 * 60 * 60

  /// The app's own name of its section (a tab of the iPhone).
  var section: String
  /// The memo of the screen pushed over the list; nil on the list itself.
  var conversationID: String?
  /// The list beside the conversation, where an app has more than one (the Mac's sidebar).
  var listScope: HistoryScope?
  var savedAt: Date?

  func isRecent(now: Date) -> Bool {
    savedAt.map { now.timeIntervalSince($0) < Self.maxAge } ?? false
  }
}

nonisolated protocol LastPlaceStore: Sendable {
  func load(server: String) -> LastPlace?
  func save(_ place: LastPlace, server: String)
}

/// One value per server in `UserDefaults`.
nonisolated struct UserDefaultsLastPlaceStore: LastPlaceStore {
  static let keyPrefix = "iris.lastPlace."
  /// `nil` is the standard domain.
  private let suiteName: String?

  init(suiteName: String? = nil) {
    self.suiteName = suiteName
  }

  private var defaults: UserDefaults {
    suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
  }

  func load(server: String) -> LastPlace? {
    defaults.data(forKey: Self.keyPrefix + server).flatMap { try? JSONDecoder().decode(LastPlace.self, from: $0) }
  }

  func save(_ place: LastPlace, server: String) {
    do {
      defaults.set(try JSONEncoder().encode(place), forKey: Self.keyPrefix + server)
    } catch {
      Logger(subsystem: "com.jkrumm.iris", category: "preferences").error(
        "\(Self.keyPrefix, privacy: .public) could not be written: \(String(describing: error), privacy: .private)")
    }
  }
}

/// Nothing outlives the process: fakes, previews and tests.
nonisolated final class InMemoryLastPlaceStore: LastPlaceStore {
  private let places = Mutex<[String: LastPlace]>([:])

  func load(server: String) -> LastPlace? { places.withLock { $0[server] } }
  func save(_ place: LastPlace, server: String) { places.withLock { $0[server] = place } }
}
