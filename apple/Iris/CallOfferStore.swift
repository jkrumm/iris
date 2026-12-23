import Foundation

/// The server's last word on whether it takes calls (`GET /v1/capabilities`), kept across launches per server: the buttons show
/// at once on the next launch, and another server never inherits the answer.
@MainActor
protocol CallOfferStore: AnyObject {
  func isOffered(server: String) -> Bool
  func save(_ offered: Bool, server: String)
}

@MainActor
final class UserDefaultsCallOfferStore: CallOfferStore {
  private static let key = "calls.offeredBy"
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  func isOffered(server: String) -> Bool { defaults.string(forKey: Self.key) == server }

  func save(_ offered: Bool, server: String) {
    if offered {
      defaults.set(server, forKey: Self.key)
    } else if isOffered(server: server) {
      defaults.removeObject(forKey: Self.key)
    }
  }
}

@MainActor
final class InMemoryCallOfferStore: CallOfferStore {
  private var server: String?

  func isOffered(server: String) -> Bool { self.server == server }

  func save(_ offered: Bool, server: String) {
    if offered {
      self.server = server
    } else if self.server == server {
      self.server = nil
    }
  }
}
