import Foundation
import IrisCore
import Testing

@testable import IrisMac

@MainActor
@Suite("Mac last place")
struct MacLastPlaceTests {
  private static let chat = "0b6d1f4e-3a52-4c1d-9f0e-7a2c5d8e1b34"
  /// A memo no server has.
  private static let unknown = "00000000-0000-0000-0000-0000000000ff"

  private func makeRoot(
    _ places: InMemoryLastPlaceStore, credentials: InMemoryCredentialStore = InMemoryCredentialStore(),
    whatsNew: WhatsNewPresenter? = nil
  ) -> MacCompositionRoot {
    MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: credentials,
      poster: RecordingNotificationPoster(), places: places, whatsNew: whatsNew)
  }

  /// Starts the root and says what a server says once the stream is up; the fake says it only when told.
  private func connect(_ root: MacCompositionRoot) async {
    root.begin()
    #expect(await eventually { root.history.link == .live })
    root.fakeAPI?.emit(.ready)
  }

  private func place(_ id: String?, section: MacLibraryScope = .chats, view: HistoryScope = .chats) -> LastPlace {
    LastPlace(section: section.storedName, conversationID: id, listScope: view, savedAt: .distantPast)
  }

  @Test(
    "the next start has the same section, chat and switch",
    arguments: [
      (MacLibraryScope.chats, HistoryScope.transcripts), (.favorites, .all), (.archive, .chats), (.agents, .chats),
    ])
  func comesBack(section: MacLibraryScope, view: HistoryScope) {
    let places = InMemoryLastPlaceStore()
    let first = makeRoot(places)
    first.selectedMemoID = Self.chat
    first.scope = section
    first.windowHistory.select(scope: view)
    let second = makeRoot(places)
    #expect(second.scope == section)
    #expect(second.selectedMemoID == Self.chat)
    #expect(second.windowHistory.filters.scope == view)
  }

  @Test("an unknown section name reads as Chats")
  func unknownSection() {
    #expect(MacLibraryScope(storedName: "threads") == .chats)
    for scope in MacLibraryScope.allCases { #expect(MacLibraryScope(storedName: scope.storedName) == scope) }
  }

  @Test("a chat the server does not have gives way to the list of its section, and the id is dropped")
  func deletedChat() async {
    let places = InMemoryLastPlaceStore()
    places.save(place(Self.unknown, section: .archive), server: "fake")
    let root = makeRoot(places)
    #expect(root.selectedMemoID == Self.unknown)
    await connect(root)
    #expect(await eventually { root.selectedMemoID == nil })
    #expect(root.scope == .archive)
    #expect(places.load(server: "fake")?.conversationID == nil)
    #expect(places.load(server: "fake")?.section == "archive")
  }

  @Test("a server that does not answer keeps the chat")
  func offline() async throws {
    let places = InMemoryLastPlaceStore()
    places.save(place(Self.unknown), server: "fake")
    let root = makeRoot(places)
    let fake = try #require(root.fakeAPI)
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .memo)
    await connect(root)
    #expect(
      await eventually {
        await fake.calls.contains { if case .memo = $0 { true } else { false } }
      })
    try? await Task.sleep(for: .milliseconds(200))
    #expect(root.selectedMemoID == Self.unknown)
    #expect(places.load(server: "fake")?.conversationID == Self.unknown)
  }

  @Test("a banner clicked before the server answers wins over the restore")
  func notificationWins() async {
    let places = InMemoryLastPlaceStore()
    places.save(place(Self.unknown), server: "fake")
    let root = makeRoot(places)
    root.show(Self.chat, source: "notification")
    await connect(root)
    #expect(await eventually { root.reconnects > 0 })
    #expect(root.selectedMemoID == Self.chat)
    #expect(places.load(server: "fake")?.conversationID == Self.chat)
  }

  @Test("what was opened while the Keychain could not be read stays when the connection is read")
  func openedBeforeTheConnection() throws {
    let credentials = InMemoryCredentialStore()
    let saved = try #require(ConnectionCredentials(urlText: "https://iris.example.com", token: "t"))
    try credentials.save(saved)
    let places = InMemoryLastPlaceStore()
    places.save(place(Self.unknown), server: saved.serverKey)
    credentials.fail(KeychainError(status: -25308))
    let root = makeRoot(places, credentials: credentials)
    root.show(Self.chat, source: "notification")
    credentials.fail(nil)
    root.retryConnection()
    #expect(root.connectionRevision == 1)
    #expect(root.selectedMemoID == Self.chat)
  }

  @Test("each server keeps its own place, through a switch and the way back")
  func twoServers() throws {
    let credentials = InMemoryCredentialStore()
    let one = try #require(ConnectionCredentials(urlText: "https://one.example.com", token: "t"))
    let two = try #require(ConnectionCredentials(urlText: "https://two.example.com", token: "t"))
    try credentials.save(one)
    let places = InMemoryLastPlaceStore()
    places.save(place(Self.chat, section: .favorites, view: .all), server: one.serverKey)
    places.save(place(Self.unknown, section: .archive), server: two.serverKey)
    let root = makeRoot(places, credentials: credentials)
    #expect(root.selectedMemoID == Self.chat && root.scope == .favorites)

    func save(_ address: String) {
      root.connectionForm.urlText = address
      root.connectionForm.tokenText = "t"
      root.connectionForm.save()
    }
    save("https://two.example.com")
    #expect(root.selectedMemoID == Self.unknown && root.scope == .archive)
    save("https://one.example.com")
    #expect(root.selectedMemoID == Self.chat && root.scope == .favorites)
    #expect(root.windowHistory.filters.scope == .all)
    #expect(places.load(server: two.serverKey)?.conversationID == Self.unknown)
  }

  @Test("What's new still shows after a restore, and not once the user has opened a chat himself")
  func whatsNewAfterARestore() {
    func presenter() -> WhatsNewPresenter {
      WhatsNewPresenter(
        gate: WhatsNewGate(
          store: InMemoryWhatsNewStore(lastShownVersion: "0.1.0"),
          releases: [
            ReleaseNotesEntry(version: "0.2.0", date: "2026-12-01", groups: [.init(kind: "Added", items: ["New."])])
          ]), currentVersion: "0.2.0")
    }
    let places = InMemoryLastPlaceStore()
    places.save(place(Self.chat), server: "fake")
    let restored = makeRoot(places, whatsNew: presenter())
    restored.evaluateWhatsNew()
    #expect(restored.whatsNew.sheet != nil)

    let opened = makeRoot(places, whatsNew: presenter())
    opened.show(Self.chat)
    opened.evaluateWhatsNew()
    #expect(opened.whatsNew.sheet == nil)
  }
}
