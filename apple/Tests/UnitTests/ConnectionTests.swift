import Foundation
import IrisCore
import Security
import Synchronization
import Testing

@testable import Iris

/// A saved connection behind a Keychain that refuses every read until it is unlocked.
nonisolated final class LockedStorage: ConnectionStorage {
  private let locked = Mutex(true)
  private let url: String

  init(url: String = "https://iris.example.com") {
    self.url = url
  }

  func unlock() { locked.withLock { $0 = false } }
  func readToken() throws -> String? { try read("token") }
  func readURL() throws -> String? { try read(url) }
  func write(token: String, url: String) throws {}
  func clear() {}

  private func read(_ value: String) throws -> String {
    if locked.withLock({ $0 }) { throw KeychainError(status: errSecInteractionNotAllowed) }
    return value
  }
}

@MainActor
@Suite("Connection")
struct ConnectionTests {
  @Test("an unreadable Keychain is its own state in Settings and asks the server nothing")
  func unreadableSettings() async {
    let client = FakeAPIClient()
    let model = SettingsModel(
      client: client,
      connection: ConnectionState(store: KeychainCredentialStore(storage: LockedStorage())))
    await model.load()
    #expect(model.connection == .unreadable)
    #expect(await client.calls.isEmpty)
  }

  @Test("the first server after an unreadable start keeps the Agents snapshot, another one after it clears it")
  func adoptedServer() async {
    let snapshots = AgentsSnapshotStore()
    await snapshots.save(AgentsSnapshot(asks: [], pins: [], at: Date(), server: "a"))
    let agents = AgentsModel(client: FakeAPIClient(), snapshots: snapshots)
    agents.adopt(server: "a")
    await agents.use(server: "a")
    #expect(await snapshots.load() != nil)
    await agents.use(server: "b")
    #expect(await snapshots.load() == nil)
  }

  @Test("the server key ignores host and scheme case but tells paths apart")
  func serverKey() throws {
    func key(_ url: String) throws -> String {
      try #require(ConnectionCredentials(urlText: url, token: "t")).serverKey
    }
    #expect(try key("https://Iris.Example.com/api") == key("HTTPS://iris.example.com/api"))
    #expect(try key("https://iris.example.com/Iris") != key("https://iris.example.com/iris"))
    #expect(try key("https://iris.example.com") != key("https://other.example.com"))
  }

  @Test("the form needs an https URL with a host and a token; whitespace is trimmed")
  func parsing() {
    let ok = ConnectionCredentials(urlText: "  https://iris.example.com/ \n", token: " abc ")
    #expect(ok?.serverURL.absoluteString == "https://iris.example.com/" && ok?.token == "abc")
    #expect(ConnectionCredentials(urlText: "iris.example.com", token: "t") == nil)
    #expect(ConnectionCredentials(urlText: "ftp://iris.example.com", token: "t") == nil)
    #expect(ConnectionCredentials(urlText: "https://", token: "t") == nil)
    #expect(ConnectionCredentials(urlText: "https://iris.example.com", token: "  ") == nil)
  }

  @Test("plain http is accepted for this machine only, so the bearer token never crosses a network in cleartext")
  func transport() {
    for local in ["http://localhost:3000", "http://127.0.0.1:3000", "http://[::1]:3000", "http://LocalHost"] {
      #expect(ConnectionCredentials(urlText: local, token: "t") != nil, "\(local)")
    }
    let remotes = [
      "http://iris.example.com", "http://192.0.2.1:3000", "HTTP://iris.example.com", "http://localhost.example.com",
    ]
    for remote in remotes {
      #expect(ConnectionCredentials.validate(urlText: remote, token: "t") == .failure(.insecure), "\(remote)")
    }
    #expect(ConnectionCredentials(urlText: "https://192.0.2.1:3000", token: "t") != nil)
    #expect(ConnectionCredentials.validate(urlText: "ftp://iris.example.com", token: "t") == .failure(.invalid))
  }

  @Test("saving an http address to another host stores nothing and says why")
  func insecureSave() throws {
    let store = InMemoryCredentialStore()
    var changes = 0
    let model = ConnectionModel(store: store) { changes += 1 }
    model.urlText = "http://iris.example.com"
    model.tokenText = "t"
    model.save()
    #expect(model.failure == .insecure && store.saved == nil && changes == 0)

    model.urlText = "http://localhost:3000"
    model.save()
    #expect(model.failure == nil && changes == 1 && store.saved != nil)
  }

  @Test("saving stores the connection and reports the change; a bad URL stores nothing")
  func saving() throws {
    let store = InMemoryCredentialStore()
    var changes = 0
    let model = ConnectionModel(store: store) { changes += 1 }
    #expect(!model.canSave)

    model.urlText = "not a url"
    model.tokenText = "t"
    model.save()
    #expect(model.failure == .invalid && store.saved == nil && changes == 0)

    model.urlText = " https://iris.example.com "
    model.save()
    #expect(model.failure == nil && changes == 1)
    #expect(try store.read()?.serverURL.absoluteString == "https://iris.example.com")
    #expect(model.urlText == "https://iris.example.com")
  }

  @Test("the form starts from what is saved")
  func seeded() throws {
    let saved = try #require(ConnectionCredentials(urlText: "https://iris.example.com", token: "secret"))
    let model = ConnectionModel(store: InMemoryCredentialStore(saved)) {}
    #expect(model.urlText == "https://iris.example.com" && model.tokenText == "secret" && model.canSave)
  }

  @Test("the Keychain keeps the token and the defaults the URL, and clear removes both")
  func keychainRoundTrip() throws {
    let store = KeychainCredentialStore(service: "com.jkrumm.iris.tests.\(UUID().uuidString)")
    defer { store.clear() }
    let first = try #require(ConnectionCredentials(urlText: "https://iris.example.com", token: "one"))
    do {
      #expect(try store.read() == nil)
      try store.save(first)
    } catch let error as KeychainError where error.status == errSecMissingEntitlement {
      // The unsigned simulator build (CODE_SIGNING_ALLOWED=NO) carries no entitlements; only a signed build has a Keychain.
      try Test.cancel("Keychain unavailable in an unsigned build (errSecMissingEntitlement)")
    }
    #expect(try store.read() == first)
    let second = try #require(ConnectionCredentials(urlText: "https://other.example.com", token: "two"))
    try store.save(second)
    #expect(try store.read() == second)
    store.clear()
    #expect(try store.read() == nil)
  }

  @Test("the shared client has no connection until one is saved, then follows it")
  func reconfigurable() async throws {
    let fake = FakeAPIClient()
    let client = ReconfigurableAPIClient(credentials: nil) { _ in fake }
    await #expect(throws: APIError.unauthorized) { try await client.health() }
    var eventsError: (any Error)?
    do {
      for try await _ in client.events() {}
    } catch {
      eventsError = error
    }
    #expect(eventsError as? APIError == .unauthorized)

    client.reconfigure(ConnectionCredentials(urlText: "https://iris.example.com", token: "t"))
    #expect(try await client.health().status == .ok)
    #expect(await fake.calls == [.health])

    client.reconfigure(nil)
    await #expect(throws: APIError.unauthorized) { try await client.health() }
  }
}

extension CaptureHandlerSuites {
  @MainActor
  @Suite("CompositionRoot")
  struct CompositionRootTests {
    @Test("-IrisFakeCapture keeps the app on fakes: configured, no form, no Keychain")
    func fake() {
      let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
      #expect(root.mode == .fake && root.isConfigured && !root.opensOnSettings)
      #expect(root.connectionForm == nil && root.fakeCapture != nil)
    }

    @Test("without it the app is production, and with nothing saved it opens on Settings and loads nothing")
    func unconfigured() async {
      let root = CompositionRoot(arguments: [], credentials: InMemoryCredentialStore())
      #expect(root.mode == .production && !root.isConfigured && root.opensOnSettings)
      #expect(root.connectionForm != nil && root.fakeCapture == nil)
      #expect(root.settings.connection == .notConfigured)
      await root.start()
      #expect(!root.history.hasLoaded && !root.history.loadFailed)
    }

    @Test("an unreadable Keychain opens no setup and keeps what is saved; a retry restores the connection")
    func unreadable() async throws {
      // The discard port of this machine: what the restored app asks for is refused at once.
      let storage = LockedStorage(url: "http://127.0.0.1:9")
      let server = try #require(ConnectionCredentials(urlText: "http://127.0.0.1:9", token: "token")).serverKey
      let folder = URL.applicationSupportDirectory.appending(path: "Iris", directoryHint: .isDirectory)
      let agentsFile = folder.appending(path: "agents.json", directoryHint: .notDirectory)
      let historyFile = folder.appending(path: "history-chats.json", directoryHint: .notDirectory)
      await AgentsSnapshotStore(url: agentsFile).save(AgentsSnapshot(asks: [], pins: [], at: Date(), server: server))
      let history = HistorySnapshotStore(folder: folder, server: server)
      await history.save(HistorySnapshot(rows: [], server: server, at: Date()), scope: .chats)
      await history.flush()
      defer {
        try? FileManager.default.removeItem(at: agentsFile)
        try? FileManager.default.removeItem(at: historyFile)
      }

      let root = CompositionRoot(arguments: [], credentials: KeychainCredentialStore(storage: storage))
      #expect(!root.opensOnSettings && !root.isConfigured && root.isKeychainUnreadable)
      #expect(root.settings.connection == .unreadable)
      await root.start()
      #expect(FileManager.default.fileExists(atPath: agentsFile.path(percentEncoded: false)))
      #expect(FileManager.default.fileExists(atPath: historyFile.path(percentEncoded: false)))

      root.retryConnection()
      #expect(root.connectionRevision == 0 && root.isKeychainUnreadable)

      storage.unlock()
      root.retryConnection()
      #expect(root.isConfigured && !root.isKeychainUnreadable && root.connectionRevision == 1)
      #expect(root.connectionForm?.tokenText == "token")
      // As `IrisApp` does on a new revision: the server is adopted, so nothing saved for it is cleared.
      let following = Task { await root.start() }
      defer { following.cancel() }
      #expect(await waitForCondition { root.agents.loadedAt != nil })
      #expect(FileManager.default.fileExists(atPath: agentsFile.path(percentEncoded: false)))
      #expect(await root.historySnapshots.load(.chats, server: server) != nil)
    }

    @Test("a saved connection starts configured; saving one later reconfigures and bumps the revision")
    func configured() throws {
      let saved = try #require(ConnectionCredentials(urlText: "https://iris.example.com", token: "t"))
      let root = CompositionRoot(arguments: [], credentials: InMemoryCredentialStore(saved))
      #expect(root.isConfigured && !root.opensOnSettings && root.connectionRevision == 0)

      let empty = CompositionRoot(arguments: [], credentials: InMemoryCredentialStore())
      let form = try #require(empty.connectionForm)
      form.urlText = "https://iris.example.com"
      form.tokenText = "t"
      form.save()
      #expect(empty.isConfigured && empty.connectionRevision == 1)
    }
  }
}
