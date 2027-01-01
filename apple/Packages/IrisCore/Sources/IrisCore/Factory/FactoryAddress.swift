import Foundation

/// What the Iris server says of the factory (`GET /v1/capabilities`): the Console's address and whether a memo may name a
/// chat. Remembered, so a memo can still go to the factory while the Iris server does not answer.
/// `@unchecked`: UserDefaults is thread-safe, and the type holds nothing else.
public struct FactoryAddress: @unchecked Sendable {
  private static let key = "factory.address"
  private static let chatsKey = "factory.chats"
  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// A memo may name a factory chat as its receiver, as the server last said.
  public var offersChats: Bool { defaults.bool(forKey: Self.chatsKey) }

  public func resolve(_ capabilities: @Sendable () async throws -> Capabilities) async -> URL? {
    if let answer = try? await capabilities() {
      // An answer without an address means the server has none: forget the old one.
      defaults.set(answer.factory, forKey: Self.key)
      defaults.set(answer.chats == true, forKey: Self.chatsKey)
    }
    return defaults.string(forKey: Self.key).flatMap(URL.init(string:))
  }
}
