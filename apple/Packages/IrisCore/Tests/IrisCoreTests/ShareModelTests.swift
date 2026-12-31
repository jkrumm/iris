import Foundation
import Synchronization
import Testing

@testable import IrisCore

@MainActor
@Suite("ShareModel")
struct ShareModelTests {
  nonisolated private static let epoch = Date(timeIntervalSince1970: 1_800_000_000.7)

  private final class Ids: Sendable {
    private let next = Mutex(0)
    func make() -> String {
      next.withLock { value in
        value += 1
        return "memo-\(value)"
      }
    }
  }

  private func png(_ width: Int) -> Data { PictureFixtures.data(width: width, height: 80) }

  private func makeModel(
    client: (any APIClient)?, store: any PendingShareStore = InMemoryPendingShareStore(), presets: PresetStore? = nil,
    ids: Ids = Ids()
  ) -> ShareModel {
    ShareModel(
      client: client, presets: presets, store: store, language: "de", now: { Self.epoch }, makeID: { ids.make() })
  }

  private func requests(_ fake: FakeAPIClient) async -> [CreateTextMemoRequest] {
    await fake.calls.compactMap { call in
      if case .createTextMemo(let request) = call { request } else { nil }
    }
  }

  private func uploads(_ fake: FakeAPIClient) async -> Int {
    await fake.calls.filter { if case .uploadImage = $0 { true } else { false } }.count
  }

  @Test("pictures are uploaded one by one and the memo names them, in a Hermes memo with the app's language")
  func images() async throws {
    let fake = FakeAPIClient()
    let model = makeModel(client: fake)
    await model.add(.image(png(100)))
    await model.add(.image(png(101)))
    model.text = "  Which one?  "
    #expect(model.canSend)
    await model.send()
    #expect(model.phase == .sent)
    #expect(await uploads(fake) == 2)
    let request = try #require(await requests(fake).first)
    #expect(request.mode == .hermes && request.text == "Which one?" && request.language == "de")
    #expect(request.images?.count == 2 && request.id == "memo-1")
  }

  @Test("a link alone is the memo's text; with words it follows them on a line of its own")
  func link() async throws {
    let url = try #require(URL(string: "https://example.com/reports/weekly"))
    let fake = FakeAPIClient()
    let model = makeModel(client: fake)
    await model.add(.link(url))
    await model.send()
    var request = try #require(await requests(fake).first)
    #expect(request.text == "https://example.com/reports/weekly" && request.images == nil && request.language == nil)

    let second = makeModel(client: fake)
    await second.add(.link(url))
    second.text = "Summarize this"
    await second.send()
    request = try #require(await requests(fake).last)
    #expect(request.text == "Summarize this\n\nhttps://example.com/reports/weekly")
  }

  @Test("the chosen preset goes along, and one the server no longer has is dropped")
  func preset() async throws {
    let fake = FakeAPIClient()
    await fake.setPresets([
      ModelPreset(id: "fast", label: "Fast", detail: "Quick", isDefault: true),
      ModelPreset(id: "deep", label: "Deep", detail: "Slow"),
    ])
    let presets = PresetStore(client: fake)
    await presets.refresh()
    let model = makeModel(client: fake, presets: presets)
    #expect(model.offersPreset && model.shownPreset?.id == "fast")
    model.chosenPreset = "deep"
    model.text = "Look"
    await model.send()
    #expect(try #require(await requests(fake).first).preset == "deep")
  }

  @Test("without a saved connection nothing can be sent")
  func noConnection() async {
    let model = makeModel(client: nil)
    model.text = "Hello"
    #expect(!model.hasConnection && !model.canSend)
    await model.send()
    #expect(model.phase == .editing)
  }

  @Test("an empty share cannot be sent; a text past the limit cannot either")
  func canSend() async {
    let model = makeModel(client: FakeAPIClient())
    #expect(!model.canSend)
    model.text = String(repeating: "a", count: CreateTextMemoRequest.maxTextCharacters + 1)
    #expect(model.isOverLimit && !model.canSend)
    model.text = "ok"
    #expect(model.canSend)
  }

  @Test("offline keeps the sheet, the text and the uploads; the retry is the same memo and sends no picture twice")
  func offlineThenRetry() async throws {
    let fake = FakeAPIClient()
    let model = makeModel(client: fake)
    await model.add(.image(png(100)))
    model.text = "Please look"
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)
    await model.send()
    #expect(model.phase == .failed(.offline) && model.text == "Please look" && model.tray.count == 1)
    #expect(model.canSend, "Try again is offered")
    await model.send()
    #expect(model.phase == .sent)
    let sent = await requests(fake)
    #expect(sent.count == 2 && sent[0] == sent[1], "the same body, so the server answers with the memo it has")
    #expect(await uploads(fake) == 1)
  }

  @Test("an answer this build cannot read for its own memo closes the sheet as sent")
  func unreadableAnswer() async throws {
    let fake = FakeAPIClient()
    let model = makeModel(client: fake)
    model.text = "Please look"
    await fake.enqueueFailure(.unreadableMemo("memo-1"), for: .createTextMemo)
    await model.send()
    #expect(model.phase == .sent)
  }

  @Test("a picture that failed to upload is uploaded again on the retry")
  func uploadFails() async throws {
    let fake = FakeAPIClient()
    let model = makeModel(client: fake)
    await model.add(.image(png(100)))
    await fake.enqueueFailure(.transport(.timedOut), for: .uploadImage)
    await model.send()
    #expect(model.phase == .failed(.offline))
    #expect(await requests(fake).isEmpty)
    await model.send()
    let created = await requests(fake)
    #expect(model.phase == .sent && created.count == 1)
  }

  @Test("words changed after a failed send are a new memo: the server refuses another body for a known id")
  func changedBodyNewID() async throws {
    let fake = FakeAPIClient()
    let model = makeModel(client: fake)
    model.text = "First"
    await fake.enqueueFailure(.transport(.networkConnectionLost), for: .createTextMemo)
    await model.send()
    model.text = "Second"
    await model.send()
    let sent = await requests(fake)
    #expect(sent.map(\.id) == ["memo-1", "memo-2"] && sent.last?.text == "Second")
    #expect(model.phase == .sent)
  }

  @Test("a refusal and a rejected token are told apart, and both keep the text")
  func refusals() async {
    let fake = FakeAPIClient()
    let model = makeModel(client: fake)
    model.text = "Hello"
    await fake.enqueueFailure(.unauthorized, for: .createTextMemo)
    await model.send()
    #expect(model.phase == .failed(.unauthorized))
    await fake.enqueueFailure(
      .server(status: 400, body: ErrorBody(error: .badRequest, message: "text must be 1-20000 characters")),
      for: .createTextMemo)
    await model.send()
    #expect(model.phase == .failed(.rejected(reason: "text must be 1-20000 characters")))
    #expect(model.text == "Hello")
  }

  @Test("the record is written before the first request and gone once the memo is created")
  func recordLifecycle() async throws {
    let store = InMemoryPendingShareStore()
    let fake = FakeAPIClient()
    let model = makeModel(client: fake, store: store)
    model.text = "Keep me"
    await fake.enqueueFailure(.transport(.timedOut), for: .createTextMemo)
    await model.send()
    let kept = try #require(store.load())
    #expect(kept.id == "memo-1" && kept.text == "Keep me")
    #expect(kept.startedAt == Date(timeIntervalSince1970: 1_800_000_000), "whole seconds")
    await model.send()
    #expect(store.load() == nil)
  }

  @Test("a sheet opened again on the same pictures gets its text and its memo id back")
  func resume() async throws {
    let store = InMemoryPendingShareStore()
    let fake = FakeAPIClient()
    let first = makeModel(client: fake, store: store)
    await first.add(.image(png(100)))
    first.text = "Compare these"
    first.chosenPreset = "deep"
    await fake.enqueueFailure(.transport(.timedOut), for: .createTextMemo)
    await first.send()

    let second = makeModel(client: fake, store: store)
    await second.add(.image(png(100)))
    second.adoptPending()
    #expect(second.text == "Compare these" && second.chosenPreset == "deep")
    await second.send()
    #expect(second.phase == .sent)
    #expect(await requests(fake).map(\.id) == ["memo-1", "memo-1"])
  }

  @Test("a record of other pictures, or an old one, is not taken")
  func staleRecord() async throws {
    let store = InMemoryPendingShareStore(
      PendingShare(id: "old", startedAt: Self.epoch, fingerprint: "other", text: "Not mine"))
    let model = makeModel(client: FakeAPIClient(), store: store)
    await model.add(.image(png(100)))
    model.adoptPending()
    #expect(model.text.isEmpty && store.load() == nil)

    let digest = PendingShare.fingerprint(link: nil, pictures: [])
    let aged = InMemoryPendingShareStore(
      PendingShare(
        id: "aged", startedAt: Self.epoch.addingTimeInterval(-ShareModel.pendingLifetime - 1), fingerprint: digest,
        text: "Too old"))
    let empty = makeModel(client: FakeAPIClient(), store: aged)
    empty.adoptPending()
    #expect(empty.text.isEmpty && aged.load() == nil)
  }

  @Test("a seventh picture is turned away with the notice, and a removed picture is not sent")
  func limitAndRemove() async throws {
    let fake = FakeAPIClient()
    let model = makeModel(client: fake)
    for width in 100..<107 { await model.add(.image(png(width))) }
    #expect(model.tray.count == 6 && model.tray.notice == .limitReached)
    let first = try #require(model.tray.pictures.first?.id)
    await model.remove(picture: first)
    await model.send()
    #expect(try #require(await requests(fake).first).images?.count == 5)
  }

  @Test("a file record round-trips")
  func fileStore() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "iris-share-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FilePendingShareStore(fileURL: directory.appending(path: "pending.json"))
    #expect(try store.load() == nil)
    let record = PendingShare(
      id: "memo-1", startedAt: Date(timeIntervalSince1970: 1_800_000_000), fingerprint: "abc", text: "Hi",
      preset: "fast",
      attempted: "body")
    try store.save(record)
    #expect(try store.load() == record)
    store.clear()
    #expect(try store.load() == nil)
  }

  @Test("a file record that does not decode is set aside by the next save, not written over")
  func garbageFile() throws {
    let folder = try TemporaryFolder()
    let garbage = Data("{ not json".utf8)
    try garbage.write(to: folder.file("pending.json"))
    let store = FilePendingShareStore(fileURL: folder.file("pending.json"))
    let record = PendingShare(
      id: "memo-1", startedAt: Date(timeIntervalSince1970: 1_800_000_000), fingerprint: "abc", text: "Hi")
    try store.save(record)
    let aside = try #require(try folder.quarantined().first)
    #expect(try Data(contentsOf: folder.file(aside)) == garbage)
    #expect(try store.load() == record)
  }

  @Test("a record that cannot be saved does not stop the send")
  func unsavedRecord() async {
    let fake = FakeAPIClient()
    let store = InMemoryPendingShareStore(saveError: CocoaError(.fileWriteOutOfSpace))
    let model = makeModel(client: fake, store: store)
    await model.add(.image(png(100)))
    model.text = "Compare these"
    await model.send()
    #expect(model.phase == .sent)
    #expect(await requests(fake).map(\.text) == ["Compare these"])
  }
}
