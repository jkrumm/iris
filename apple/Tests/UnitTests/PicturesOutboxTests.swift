import Foundation
import IrisCapture
import IrisCore
import Testing

@testable import Iris

/// Pictures through the app's real uploader and queue over the fake server: a typed memo, a take, offline, a retry, a relaunch.
@MainActor
@Suite("Pictures through the outbox")
struct PicturesOutboxTests {
  let client = FakeAPIClient(now: { MemoFactory.now })

  private func picture(_ byte: UInt8) -> PreparedPicture {
    PreparedPicture(jpeg: Data([byte, byte, byte]), width: 30, height: 20, thumbnail: Data([byte]))
  }

  private func composer(_ rig: OutboxRig, text: String = "") -> ComposerModel {
    let composer = ComposerModel(
      request: ComposerRequest(), outbox: rig.service, now: { MemoFactory.now },
      makeID: { MemoID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)) })
    composer.text = text
    return composer
  }

  private let memoID = "00000000-0000-0000-0000-000000000001"

  private var uploads: Int {
    get async {
      await client.calls.count { if case .uploadImage = $0 { true } else { false } }
    }
  }

  @Test("pictures alone are a memo: they go up first and the memo names them")
  func picturesAlone() async throws {
    let rig = OutboxRig(client: client)
    let composer = composer(rig)
    #expect(!composer.canSend)
    composer.tray.restore([picture(1), picture(2)])
    #expect(composer.canSend, "pictures are enough")
    #expect(!composer.canTranscribe, "Transcribe runs no model that could see them")

    guard case .sent(let memo)? = await composer.send() else {
      Issue.record("expected the memo")
      return
    }
    #expect(memo.images.map(\.index) == [0, 1])
    #expect(composer.tray.isEmpty, "the send took them")
    let calls = await client.calls
    guard case .createTextMemo(let request)? = calls.last else {
      Issue.record("the memo is the last call")
      return
    }
    #expect(request.text.isEmpty && request.images?.count == 2 && request.language != nil)
    #expect(await uploads == 2)
  }

  @Test("text and a picture go together")
  func textAndPicture() async throws {
    let rig = OutboxRig(client: client)
    let composer = composer(rig, text: "What is this error?")
    composer.tray.restore([picture(1)])
    guard case .sent(let memo)? = await composer.send() else {
      Issue.record("expected the memo")
      return
    }
    #expect(memo.transcript == "What is this error?" && memo.images.count == 1)
  }

  @Test("offline the memo waits with its pictures, and the retry sends the same memo with all of them")
  func offlineThenRetry() async throws {
    let rig = OutboxRig(client: client)
    let composer = composer(rig, text: "see")
    composer.tray.restore([picture(1), picture(2)])
    // One picture cannot go up: the memo is not created without it.
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .uploadImage)

    #expect(await composer.send() == .queued)
    #expect(await client.memos.isEmpty, "a memo is sent only with all its pictures")
    #expect(await rig.service.queuedItems().map(\.kind) == [.typedMemo])

    await rig.clock.advance(by: 5)
    #expect(await rig.drain())
    let sent = try #require(await client.memos[memoID]?.memo)
    #expect(sent.images.count == 2 && sent.transcript == "see")
  }

  @Test("a picture the server refuses for good stalls the memo, and the composer keeps the pictures")
  func refusedPicture() async throws {
    let rig = OutboxRig(client: client)
    let composer = composer(rig, text: "see")
    composer.tray.restore([picture(1)])
    await client.enqueueFailure(
      .server(status: 400, body: ErrorBody(error: .badRequest, message: "not an image")), for: .uploadImage)

    #expect(await composer.send() == nil, "the sheet stays open")
    #expect(composer.failure?.contains("not an image") == true)
    #expect(composer.tray.count == 1 && composer.text == "see")
    #expect(await rig.service.queuedItems().isEmpty, "nothing is left to go out as a second copy")
  }

  @Test("a relaunch finds the memo and its pictures in the queue file and sends them")
  func relaunch() async throws {
    let store = InMemoryOutboxStore()
    let first = OutboxRig(client: client, store: store)
    let composer = composer(first, text: "later")
    composer.tray.restore([picture(1), picture(2)])
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .uploadImage)
    #expect(await composer.send() == .queued)
    let saved = await store.load()
    #expect(saved.images.count == 2, "the pictures are in the saved queue")
    #expect(FileManager.default.fileExists(atPath: try #require(saved.images.first).fileURL.path))

    // The process dies; the next run opens the same queue file.
    let second = OutboxRig(client: client, store: store)
    await second.service.resume()
    #expect(await second.drain())
    #expect(await client.memos[memoID]?.memo.images.count == 2)
  }

  @Test("a take carries the pictures added before and while it records, and completes with them")
  func takeWithPictures() async throws {
    await client.seed(
      ThreadDetail(
        thread: MemoThread(id: "t", kind: "hermes", title: "T", createdAt: MemoFactory.now, updatedAt: MemoFactory.now),
        memos: [], messages: []))
    let rig = OutboxRig(client: client)
    let voice = rig.voice(seconds: 3)
    try await voice.begin(VoiceReplyRequest(threadId: "t", mode: .hermes, pictures: [picture(1)]))
    // Added while the take records: it goes up without stopping it.
    let live = picture(2)
    #expect(await voice.attach(live))
    let removed = picture(3)
    #expect(await voice.attach(removed))
    await voice.detach(removed)

    guard case .sent(let memo, _) = try await voice.end(cancelled: false) else {
      Issue.record("expected the memo")
      return
    }
    #expect(await rig.drain())
    #expect(await client.memos[memo.id]?.memo.images.count == 2)
    let completes = await client.calls.compactMap { call -> CompleteMemoRequest? in
      if case .completeMemo(_, let request) = call { request } else { nil }
    }
    #expect(completes.count == 1 && completes.first?.images?.count == 2)
  }
}
