import Foundation

/// The factory's address as the Iris server says it (`GET /v1/capabilities`), remembered so a memo can still go to the
/// factory while the Iris server does not answer.
// UserDefaults is thread-safe; the type holds nothing else.
public struct FactoryAddress: @unchecked Sendable {
  private static let key = "factory.address"
  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  public func resolve(_ capabilities: @Sendable () async throws -> Capabilities) async -> URL? {
    if let answer = try? await capabilities() {
      // An answer without an address means the server has none: forget the old one.
      defaults.set(answer.factory, forKey: Self.key)
    }
    return defaults.string(forKey: Self.key).flatMap(URL.init(string:))
  }
}
