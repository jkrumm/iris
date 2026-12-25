import Foundation
import Testing

@testable import IrisCore

private let standard = ModelPreset(id: "standard", label: "Standard", detail: "Everyday", isDefault: true)
private let smart = ModelPreset(id: "smart", label: "Smart", detail: "A harder request")
private let sampleMemoID = "0b6d1f4e-3a52-4c1d-9f0e-7a2c5d8e1b34"
private let thorough = ModelPreset(id: "thorough", label: "Thorough", detail: "Thinking longer")

@Suite("Model presets")
struct PresetCatalogTests {
  private let catalog = PresetCatalog(items: [standard, smart, thorough])

  @Test("A new memo shows the default until something is picked")
  func defaultWithoutAPick() {
    #expect(catalog.shown() == standard)
    #expect(catalog.options().map(\.isSelected) == [true, false, false])
    #expect(catalog.wireID(for: nil) == nil)
  }

  @Test("A pick is shown, checked in the menu and sent")
  func pick() {
    #expect(catalog.shown(chosen: "smart") == smart)
    #expect(catalog.options(chosen: "smart").map(\.isSelected) == [false, true, false])
    #expect(catalog.wireID(for: "smart") == "smart")
  }

  @Test("Only the presets after the default are above it")
  func aboveDefault() {
    #expect(!catalog.isAboveDefault(standard))
    #expect(catalog.isAboveDefault(smart))
    #expect(catalog.isAboveDefault(thorough))
  }

  @Test("A conversation shows its own preset until the user picks another")
  func conversationPreset() {
    #expect(catalog.shown(conversation: "thorough") == thorough)
    #expect(catalog.shown(chosen: "smart", conversation: "thorough") == smart)
  }

  @Test("A server without presets offers nothing and sends nothing")
  func noPresets() {
    let none = PresetCatalog()
    #expect(none.isEmpty)
    #expect(none.shown() == nil)
    #expect(none.shown(chosen: "smart", conversation: "thorough") == nil)
    #expect(none.options().isEmpty)
    #expect(none.wireID(for: "smart") == nil)
    #expect(none.name(of: nil) == nil)
  }

  @Test("A preset the server removed shows as the default and is not sent; Details keeps its id")
  func removedPreset() {
    #expect(catalog.shown(chosen: "gone") == standard)
    #expect(catalog.shown(conversation: "gone") == standard)
    #expect(catalog.options(chosen: "gone").map(\.isSelected) == [true, false, false])
    #expect(catalog.wireID(for: "gone") == nil)
    #expect(catalog.name(of: "gone") == "gone")
    #expect(catalog.name(of: "smart") == "Smart")
  }

  @Test("A list with no default marked falls back to its first preset")
  func noDefaultMarked() {
    let unmarked = PresetCatalog(items: [smart, thorough])
    #expect(unmarked.defaultPreset == smart)
    #expect(!unmarked.isAboveDefault(smart))
  }
}

@Suite("Preset store")
@MainActor
struct PresetStoreTests {
  @Test("The cached presets are there before the first answer, and the answer replaces them")
  func cacheThenServer() async throws {
    let cache = InMemoryPresetCache(PresetCatalog(items: [standard]))
    let client = FakeAPIClient()
    await client.setPresets([standard, smart])
    let store = PresetStore(client: client, cache: cache)
    #expect(store.catalog.items == [standard])

    await store.refresh()
    #expect(store.catalog.items == [standard, smart])
    #expect(cache.load().items == [standard, smart])
  }

  @Test("A failed fetch keeps the last known presets, so the chip works offline")
  func offline() async throws {
    let cache = InMemoryPresetCache(PresetCatalog(items: [standard, smart]))
    let client = FakeAPIClient()
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .presets)
    let store = PresetStore(client: client, cache: cache)

    await store.refresh()
    #expect(store.catalog.items == [standard, smart])
  }

  @Test("A server that has no presets any more empties the catalog")
  func presetsRemoved() async throws {
    let cache = InMemoryPresetCache(PresetCatalog(items: [standard, smart]))
    let store = PresetStore(client: FakeAPIClient(), cache: cache)

    await store.refresh()
    #expect(store.catalog.isEmpty)
    #expect(cache.load().isEmpty)
  }

  @Test("A connection change drops the request out to the old server and its answer", .timeLimit(.minutes(1)))
  func switching() async throws {
    let old = FakeAPIClient()
    await old.setPresets([standard])
    let gate = await old.hold(.presets)
    let new = FakeAPIClient()
    await new.setPresets([standard, smart])
    let store = PresetStore(client: old)

    let first = Task { await store.refresh() }
    await gate.waitUntilHeld()
    store.use(client: new)
    await store.refresh()
    #expect(store.catalog.items == [standard, smart])
    gate.release()
    await first.value
    #expect(store.catalog.items == [standard, smart])
  }

  @Test("The UserDefaults cache round-trips a list")
  func userDefaultsCache() throws {
    let suite = "iris.preset-tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let cache = UserDefaultsPresetCache(defaults: defaults)
    #expect(cache.load().isEmpty)
    cache.save(PresetCatalog(items: [standard, smart]))
    #expect(cache.load().items == [standard, smart])
  }
}

@Suite("Presets on the wire")
struct PresetWireTests {
  /// A top-level field of a JSON body; `nil` when it is not there.
  private func field(_ name: String, in body: Data) throws -> JSONValue? {
    guard case .object(let object) = try JSONDecoder().decode(JSONValue.self, from: body) else { return nil }
    return object[name]
  }

  @Test("presets(): GET /v1/presets decodes the fixture")
  func presets() async throws {
    let server = StubServer { _ in try .json(fixture: "presets.list.response") }
    let list = try await server.makeClient().presets()
    #expect(list.items.map(\.id) == ["standard", "smart", "thorough"])
    #expect(list.items.map(\.isDefault) == [true, false, false])
    #expect(server.request?.method == "GET")
    #expect(server.request?.url.path == "/v1/presets")
  }

  @Test("A request carries the preset only when there is one")
  func requestBodies() async throws {
    let server = StubServer { _ in try .json(201, fixture: "memos.create.response") }
    let started = Date(timeIntervalSince1970: 1_700_000_000)
    _ = try await server.makeClient().createMemo(
      CreateMemoRequest(id: sampleMemoID, mode: .hermes, startedAt: started, preset: "smart"))
    #expect(try field("preset", in: #require(server.request).body) == .string("smart"))

    let plain = StubServer { _ in try .json(201, fixture: "memos.create.response") }
    _ = try await plain.makeClient().createMemo(CreateMemoRequest(id: sampleMemoID, mode: .hermes, startedAt: started))
    #expect(try field("preset", in: #require(plain.request).body) == nil)

    let complete = StubServer { _ in try .json(202, fixture: "memos.complete.response") }
    _ = try await complete.makeClient().completeMemo(
      id: sampleMemoID, request: CompleteMemoRequest(segmentCount: 2, preset: "thorough"))
    #expect(try field("preset", in: #require(complete.request).body) == .string("thorough"))
  }

  @Test("A memo and a thread decode their preset, and omit it when there is none")
  func memoAndThread() throws {
    let memo = try IrisJSON.makeDecoder().decode(Memo.self, from: Contracts.fixtureData("memos.create.response"))
    #expect(memo.preset == nil)
    var withPreset = memo
    withPreset.preset = "smart"
    let data = try IrisJSON.makeEncoder().encode(withPreset)
    #expect(try IrisJSON.makeDecoder().decode(Memo.self, from: data).preset == "smart")

    let thread = try IrisJSON.makeDecoder().decode(
      ThreadDetail.self, from: Contracts.fixtureData("threads.detail.response")
    ).thread
    #expect(thread.preset == nil)
  }
}
