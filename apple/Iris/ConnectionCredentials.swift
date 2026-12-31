import CryptoKit
import Foundation
import Observation
import Security
import Synchronization

/// Where the app talks to: the server's base URL and this device's bearer token.
nonisolated struct ConnectionCredentials: Equatable, Sendable {
  let serverURL: URL
  let token: String

  enum Problem: Error, Equatable {
    /// Not a URL with a host, or no token.
    case invalid
    /// Plain http to a host other than this machine: the bearer token would travel in cleartext.
    case insecure
  }

  /// The address with the case-insensitive parts (scheme, host) lower-cased and a trailing slash dropped. The path is not
  /// normalized: it is case-sensitive, and `/Iris` and `/iris` are different servers behind one proxy.
  static func normalizedAddress(of url: URL) -> String {
    var normalized = url.absoluteString
    if var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      parts.scheme = parts.scheme?.lowercased()
      parts.host = parts.host?.lowercased()
      normalized = parts.string ?? normalized
    }
    while normalized.hasSuffix("/") { normalized.removeLast() }
    return normalized
  }

  /// A short digest of the server URL: tells servers apart (a Live Activity remembers which one its memo lives on) without
  /// keeping the address.
  var serverKey: String {
    let digest = SHA256.hash(data: Data(Self.normalizedAddress(of: serverURL).utf8))
    return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
  }

  /// A short digest of the device token: tells a changed token apart without keeping it.
  var tokenKey: String {
    SHA256.hash(data: Data(token.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
  }

  private init(serverURL: URL, token: String) {
    self.serverURL = serverURL
    self.token = token
  }

  /// Parses what the connection form holds; nil when ``validate(urlText:token:)`` finds a problem.
  init?(urlText: String, token: String) {
    guard case .success(let credentials) = Self.validate(urlText: urlText, token: token) else { return nil }
    self = credentials
  }

  /// https with a host, or http only for this machine (the simulator's dev server); surrounding whitespace is dropped.
  static func validate(urlText: String, token: String) -> Result<ConnectionCredentials, Problem> {
    let text = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !token.isEmpty, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
      let host = url.host()?.lowercased(), !host.isEmpty
    else { return .failure(.invalid) }
    switch scheme {
    case "https": return .success(ConnectionCredentials(serverURL: url, token: token))
    case "http" where Self.loopbackHosts.contains(host):
      return .success(ConnectionCredentials(serverURL: url, token: token))
    case "http": return .failure(.insecure)
    default: return .failure(.invalid)
    }
  }

  private static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]
}

/// Persistence for the connection. The token is a secret and lives in the Keychain; the URL is not.
nonisolated protocol CredentialStore: Sendable {
  /// The saved connection; nil only when none is saved, a `KeychainError` when that cannot be told.
  func read() throws -> ConnectionCredentials?
  func save(_ credentials: ConnectionCredentials) throws
  func clear()
}

extension CredentialStore {
  /// For callers that treat an unreadable Keychain like no connection (the iPhone and its extensions).
  nonisolated func load() -> ConnectionCredentials? { try? read() }
}

nonisolated struct KeychainError: Error, Equatable {
  let status: OSStatus
}

/// What a read of the saved connection found. "Could not read" is its own state, never "not set up".
nonisolated enum SavedConnection: Equatable, Sendable {
  case none
  case saved(ConnectionCredentials)
  case unreadable(OSStatus)

  var credentials: ConnectionCredentials? {
    guard case .saved(let credentials) = self else { return nil }
    return credentials
  }
}

/// The last read of `ConnectionState`, for code off the main actor.
nonisolated final class LatestConnection: Sendable {
  private let state = Mutex<ConnectionCredentials?>(nil)

  var credentials: ConnectionCredentials? { state.withLock { $0 } }
  func set(_ credentials: ConnectionCredentials?) { state.withLock { $0 = credentials } }
}

/// The saved connection, read once and held: at start, after a save or a clear, and on `retry()`. Only this app writes it.
@MainActor
@Observable
final class ConnectionState {
  private(set) var saved: SavedConnection {
    didSet { latest.set(saved.credentials) }
  }
  nonisolated let latest = LatestConnection()
  let store: any CredentialStore

  init(store: any CredentialStore) {
    self.store = store
    saved = Self.read(store)
    latest.set(saved.credentials)
  }

  var credentials: ConnectionCredentials? { saved.credentials }

  var isUnreadable: Bool {
    if case .unreadable = saved { true } else { false }
  }

  func save(_ credentials: ConnectionCredentials) throws {
    try store.save(credentials)
    saved = Self.read(store)
  }

  func clear() {
    store.clear()
    saved = Self.read(store)
  }

  func retry() {
    saved = Self.read(store)
  }

  private static func read(_ store: any CredentialStore) -> SavedConnection {
    do {
      return try store.read().map(SavedConnection.saved) ?? SavedConnection.none
    } catch {
      return .unreadable((error as? KeychainError)?.status ?? errSecInternalError)
    }
  }
}

/// The two halves of a saved connection, stored apart: the token is a secret (Keychain), the URL is not (`UserDefaults`).
nonisolated protocol ConnectionStorage: Sendable {
  /// Nil only when there is no item; a `KeychainError` when the read failed.
  func readToken() throws -> String?
  func readURL() throws -> String?
  func write(token: String, url: String) throws
  func clear()
}

/// The token as a generic password item and the URL in the App Group's `UserDefaults`. The item carries no explicit access group, so
/// it lands in the first `keychain-access-groups` entry, the App Group's, which the notification extension reads (it fetches the
/// ask it shows): the URL sits in the group's defaults for the same reason. The URL is also kept as a Keychain item of its own,
/// because the share extension holds the Keychain group but not the App Group (attaching an App ID to the group is a portal step).
///
/// The two halves are written one after the other, so a reader in between would see the new token with the old URL, and
/// the telemetry relay would send the new server's token to the old server. Every read and write of the pair therefore
/// goes through one process-wide gate: a load sees the old pair or the new one, never a mix.
nonisolated struct KeychainCredentialStore: CredentialStore {
  private let storage: any ConnectionStorage

  private static let gate = Mutex(())

  /// - Parameter readsAppGroupDefaults: `false` in a target without the App Group (the share extension): the URL then comes from
  ///   the Keychain copy alone.
  init(service: String = "com.jkrumm.iris.device-token", readsAppGroupDefaults: Bool = true) {
    self.init(storage: KeychainDefaultsStorage(service: service, readsAppGroupDefaults: readsAppGroupDefaults))
  }

  init(storage: any ConnectionStorage) {
    self.storage = storage
  }

  func read() throws -> ConnectionCredentials? {
    let (token, url) = try Self.gate.withLock { _ -> (String?, String?) in
      guard let token = try storage.readToken() else { return (nil, nil) }
      return (token, try storage.readURL())
    }
    guard let token, let url else { return nil }
    return ConnectionCredentials(urlText: url, token: token)
  }

  func save(_ credentials: ConnectionCredentials) throws {
    try Self.gate.withLock { _ in
      try storage.write(token: credentials.token, url: credentials.serverURL.absoluteString)
    }
  }

  func clear() {
    Self.gate.withLock { _ in storage.clear() }
  }
}

nonisolated struct KeychainDefaultsStorage: ConnectionStorage {
  let service: String
  private let urlKey: String
  private let readsAppGroupDefaults: Bool

  init(service: String, readsAppGroupDefaults: Bool = true) {
    self.service = service
    self.readsAppGroupDefaults = readsAppGroupDefaults
    urlKey = "\(service).server-url"
  }

  func readToken() throws -> String? {
    try readItem(tokenQuery)
  }

  private func readItem(_ base: [String: Any]) throws -> String? {
    var query = base
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw KeychainError(status: status) }
    guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
      throw KeychainError(status: errSecDecode)
    }
    return value
  }

  /// The App Group's defaults, shared with the extensions; `.standard` where the group is unavailable. The Mac app has no App Group
  /// (a Developer ID app would need a profile for it, and a group it does not hold prompts), so it keeps the app's own defaults.
  private var shared: UserDefaults {
    #if os(iOS)
      UserDefaults(suiteName: Self.appGroup) ?? .standard
    #else
      .standard
    #endif
  }
  static let appGroup = "group.com.jkrumm.iris"

  /// The Keychain copy first (the one every target can read). A connection saved before the copy existed has its URL in the group's
  /// defaults, or before that in the app's own: it is read from there and the copy is made.
  /// A Keychain copy that cannot be read still falls back to the defaults, and throws only when they have no URL either.
  func readURL() throws -> String? {
    var failure: (any Error)?
    do {
      if let url = try readItem(urlQuery) { return url }
    } catch {
      failure = error
    }
    if readsAppGroupDefaults {
      if let url = shared.string(forKey: urlKey) {
        storeKeychainURL(url)
        return url
      }
      if let legacy = UserDefaults.standard.string(forKey: urlKey) {
        shared.set(legacy, forKey: urlKey)
        storeKeychainURL(legacy)
        return legacy
      }
    }
    if let failure { throw failure }
    return nil
  }

  /// Best effort: without the copy only the share extension finds no connection, and the next save or read of the app makes it.
  private func storeKeychainURL(_ url: String) {
    let data = Data(url.utf8)
    let update = SecItemUpdate(urlQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    guard update == errSecItemNotFound else { return }
    var item = urlQuery
    item[kSecValueData as String] = data
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    SecItemAdd(item as CFDictionary, nil)
  }

  func write(token: String, url: String) throws {
    let data = Data(token.utf8)
    let update = SecItemUpdate(
      tokenQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if update == errSecItemNotFound {
      var item = tokenQuery
      item[kSecValueData as String] = data
      item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
      let add = SecItemAdd(item as CFDictionary, nil)
      guard add == errSecSuccess else { throw KeychainError(status: add) }
    } else if update != errSecSuccess {
      throw KeychainError(status: update)
    }
    shared.set(url, forKey: urlKey)
    storeKeychainURL(url)
    // The legacy key goes only when the group's defaults are a store of their own (else the line above just wrote it there).
    if shared !== UserDefaults.standard { UserDefaults.standard.removeObject(forKey: urlKey) }
  }

  func clear() {
    SecItemDelete(tokenQuery as CFDictionary)
    SecItemDelete(urlQuery as CFDictionary)
    shared.removeObject(forKey: urlKey)
    UserDefaults.standard.removeObject(forKey: urlKey)
  }

  private var tokenQuery: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
  }

  /// The URL's own item: its service name is the defaults key, so it never meets the token's.
  private var urlQuery: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: urlKey]
  }
}
