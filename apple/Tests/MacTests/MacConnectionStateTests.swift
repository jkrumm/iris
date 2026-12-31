import Foundation
import IrisCore
import Security
import Synchronization
import Testing

@testable import IrisMac

/// A Keychain that counts its reads and can refuse them.
private nonisolated final class ScriptedStorage: ConnectionStorage {
  private struct State {
    var token: String?
    var url: String?
    var failure: OSStatus?
    var reads = 0
    var clears = 0
  }

  private let state = Mutex(State())

  init(saved: Bool, failure: OSStatus? = nil) {
    state.withLock {
      $0.token = saved ? "token" : nil
      $0.url = saved ? "https://iris.example.com" : nil
      $0.failure = failure
    }
  }

  /// Every Keychain item read, the token and the URL each one.
  var reads: Int { state.withLock { $0.reads } }
  var clears: Int { state.withLock { $0.clears } }
  func unlock() { state.withLock { $0.failure = nil } }

  func readToken() throws -> String? { try read(\.token) }
  func readURL() throws -> String? { try read(\.url) }

  private func read(_ item: KeyPath<State, String?>) throws -> String? {
    try state.withLock {
      $0.reads += 1
      if let status = $0.failure { throw KeychainError(status: status) }
      return $0[keyPath: item]
    }
  }

  func write(token: String, url: String) throws {
    state.withLock {
      $0.token = token
      $0.url = url
      $0.failure = nil
    }
  }

  func clear() { state.withLock { $0.clears += 1 } }
}

@MainActor
@Suite("Mac saved connection")
struct MacConnectionStateTests {
  private static let locked = errSecInteractionNotAllowed

  private func root(_ storage: ScriptedStorage, snapshots: HistorySnapshotStore? = nil) -> MacCompositionRoot {
    let store = KeychainCredentialStore(storage: storage)
    return MacCompositionRoot(
      arguments: [], credentials: store, poster: RecordingNotificationPoster(),
      askPoster: RecordingAskNotificationPoster(), takeEngine: FakeTakeEngine(),
      permission: FakeMicrophonePermission(.granted), log: MacTelemetry.makeDeviceLog(fake: true, credentials: store),
      historySnapshots: snapshots ?? HistorySnapshotStore())
  }

  @Test("the Keychain is read at start and never again for a look at the connection")
  func cached() {
    let storage = ScriptedStorage(saved: true)
    let root = root(storage)
    let afterStart = storage.reads
    for _ in 0..<100 { #expect(root.isConfigured) }
    #expect(!root.needsOnboarding && !root.isKeychainUnreadable)
    #expect(afterStart == 2 && storage.reads == afterStart)
  }

  @Test("a failed read is unreadable, not a missing setup, and clears nothing")
  func unreadable() async {
    let storage = ScriptedStorage(saved: true, failure: Self.locked)
    let root = root(storage)
    #expect(root.connection.saved == .unreadable(Self.locked))
    #expect(root.isKeychainUnreadable && !root.isConfigured && !root.needsOnboarding)
    #expect(root.connectionForm.urlText.isEmpty && root.connectionForm.tokenText.isEmpty)
    root.recording.toggle()
    await root.recording.settled()
    #expect(root.recording.phase == .failed(.keychainUnreadable))
    #expect(storage.clears == 0)
  }

  @Test("a retry that still fails changes nothing; the one that succeeds connects once")
  func retry() {
    let storage = ScriptedStorage(saved: true, failure: Self.locked)
    let root = root(storage)
    root.retryConnection()
    #expect(root.isKeychainUnreadable && root.connectionRevision == 0)

    storage.unlock()
    root.retryConnection()
    #expect(root.isConfigured && !root.isKeychainUnreadable && root.connectionRevision == 1)
    #expect(root.connectionForm.urlText == "https://iris.example.com" && root.connectionForm.tokenText == "token")

    let reads = storage.reads
    root.retryConnection()
    #expect(root.connectionRevision == 1 && storage.reads == reads)
  }

  @Test("the history kept on disk survives an unreadable start")
  func keepsSnapshots() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "iris-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = try #require(ConnectionCredentials(urlText: "https://iris.example.com", token: "token")).serverKey
    let scope = try #require(HistoryScope.allCases.first)
    let earlier = HistorySnapshotStore(folder: folder, server: server)
    await earlier.save(HistorySnapshot(rows: [], server: server, at: Date()), scope: scope)
    await earlier.flush()

    let storage = ScriptedStorage(saved: true, failure: Self.locked)
    let snapshots = HistorySnapshotStore(folder: folder)
    let root = root(storage, snapshots: snapshots)
    storage.unlock()
    root.retryConnection()

    #expect(await eventually { await snapshots.load(scope, server: server) != nil })
  }

  @Test("an item that is not there is not set up, and opens the setup")
  func notFound() {
    let root = root(ScriptedStorage(saved: false))
    #expect(root.connection.saved == SavedConnection.none)
    #expect(root.needsOnboarding && !root.isKeychainUnreadable)
  }

  @Test("saving works while the Keychain could not be read")
  func saveWhileUnreadable() {
    let root = root(ScriptedStorage(saved: true, failure: Self.locked))
    root.connectionForm.urlText = "https://iris.example.com"
    root.connectionForm.tokenText = "new"
    root.connectionForm.save()
    #expect(root.connectionForm.failure == nil)
    #expect(root.connection.credentials?.token == "new" && !root.isKeychainUnreadable)
  }
}
