import Foundation
import Testing

@testable import IrisCore

@MainActor
@Suite("DraftStore")
struct DraftStoreTests {
  private let url = FileManager.default.temporaryDirectory.appending(path: "drafts-\(UUID().uuidString)/drafts.json")

  @Test("A second store on the same file has the text, for that server and place only")
  func keptAcrossStores() {
    let first = DraftStore(url: url)
    first.save(.init(text: "Order a router", preset: "smart"), server: "a", place: .newMemo)
    first.flush()

    let second = DraftStore(url: url)
    #expect(second.draft(server: "a", places: [.newMemo]) == .init(text: "Order a router", preset: "smart"))
    #expect(second.draft(server: "b", places: [.newMemo]) == nil)
    #expect(second.draft(server: "a", places: [.conversation("t1")]) == nil)
  }

  @Test("It writes by itself after the last change")
  func writesAfterADelay() async throws {
    let store = DraftStore(url: url, delay: .milliseconds(1))
    store.save(.init(text: "a"), server: "a", place: .newMemo)
    try await waitForWrite { DraftStore(url: url).draft(server: "a", places: [.newMemo])?.text == "a" }
    #expect(DraftStore(url: url).draft(server: "a", places: [.newMemo])?.text == "a")
  }

  /// Polls until `holds` is true, and records an issue rather than waiting forever: the delayed write is the condition, not a time.
  private func waitForWrite(sourceLocation: SourceLocation = #_sourceLocation, _ holds: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !holds(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(holds(), "the delayed write did not land within 10 s", sourceLocation: sourceLocation)
  }

  @Test("A blank text and a removal take the draft away")
  func removal() {
    let store = DraftStore(url: url)
    store.save(.init(text: "a"), server: "a", place: .newMemo)
    store.save(.init(text: "b"), server: "a", place: .conversation("t1"))
    store.save(.init(text: "  "), server: "a", place: .newMemo)
    store.remove(server: "a", places: [.conversation("t1")])
    store.flush()
    let second = DraftStore(url: url)
    #expect(second.draft(server: "a", places: [.newMemo, .conversation("t1")]) == nil)
  }

  @Test("A draft older than 30 days is gone at load")
  func old() {
    let store = DraftStore(url: url, now: { Date(timeIntervalSince1970: 0) })
    store.save(.init(text: "a"), server: "a", place: .newMemo)
    store.flush()
    let later = DraftStore(url: url, now: { Date(timeIntervalSince1970: 31 * 86400) })
    #expect(later.draft(server: "a", places: [.newMemo]) == nil)
  }

  @Test("A reply bar keeps what is typed until the text is delivered; a returned or newer text stays")
  func replyBar() {
    let store = DraftStore()
    let place = DraftStore.Place.conversation("t1")
    let bar = ReplyBarModel(voice: UnavailableVoiceReplyCapture())
    bar.keepDraft(in: store, server: "a", places: [place])
    func kept() -> String? { store.draft(server: "a", places: [place])?.text }

    bar.draft = "first"
    #expect(bar.takeSend()?.text == "first")
    #expect(kept() == "first", "the outcome is not known yet")
    bar.restoreDraft("first")
    #expect(kept() == "first", "a refused text stays")

    _ = bar.takeSend()
    bar.delivered("first")
    #expect(kept() == nil, "sent, queued, held or answered")

    bar.draft = "second"
    _ = bar.takeSend()
    bar.draft = "typed meanwhile"
    bar.delivered("second")
    #expect(kept() == "typed meanwhile")
  }

  @Test("A draft typed before the thread has an id is found under it later")
  func beforeTheThread() {
    let store = DraftStore()
    let first = ReplyBarModel(voice: UnavailableVoiceReplyCapture())
    first.keepDraft(in: store, server: "a", places: [.conversation("memo")])
    first.draft = "and one more thing"
    first.chosenPreset = "smart"

    let later = ReplyBarModel(voice: UnavailableVoiceReplyCapture())
    later.keepDraft(in: store, server: "a", places: [.conversation("thread"), .conversation("memo")])
    #expect(later.draft == "and one more thing" && later.chosenPreset == "smart")
    #expect(store.draft(server: "a", places: [.conversation("thread")])?.text == "and one more thing")
    #expect(store.draft(server: "a", places: [.conversation("memo")]) == nil)
  }

  @Test("While the file cannot be read nothing is written, and the next access merges it")
  func unreadable() throws {
    let writer = DraftStore(url: url)
    writer.save(.init(text: "old"), server: "a", place: .newMemo)
    writer.save(.init(text: "gone"), server: "a", place: .conversation("t2"))
    writer.flush()
    let saved = try Data(contentsOf: url)
    // A directory in the file's place reads as an error that is not "no such file", as a locked phone does.
    try FileManager.default.removeItem(at: url)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)

    let store = DraftStore(url: url)
    store.save(.init(text: "new"), server: "a", place: .conversation("t1"))
    store.remove(server: "a", places: [.conversation("t2")])
    store.flush()

    try FileManager.default.removeItem(at: url)
    try saved.write(to: url)
    store.flush()
    let second = DraftStore(url: url)
    #expect(second.draft(server: "a", places: [.newMemo])?.text == "old")
    #expect(second.draft(server: "a", places: [.conversation("t1")])?.text == "new")
    #expect(second.draft(server: "a", places: [.conversation("t2")]) == nil)
  }
}
