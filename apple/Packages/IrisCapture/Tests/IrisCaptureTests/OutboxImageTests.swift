import Foundation
import Testing

@testable import IrisCapture

/// The outbox with pictures: the memo goes out only with all of them, offline and failures wait, a relaunch picks up where the
/// queue file was.
struct OutboxImageTests {
  /// A picture file in a directory of its own (the outbox deletes it once the server has the memo).
  private func picture(_ id: MemoID, _ index: Int, in directory: URL) throws -> OutboxImage {
    let url = directory.appending(path: "\(id.uuidString)-img-\(index).jpg")
    try Data("jpeg".utf8).write(to: url)
    return OutboxImage(memoID: id, index: index, fileURL: url, byteCount: 4)
  }

  @Test func aTypedMemoWaitsForItsPicturesAndNamesThem() async throws {
    let harness = try await OutboxHarness()
    let directory = try temporaryDirectory()
    let images = try [0, 1].map { try picture(memo(1), $0, in: directory) }

    try await harness.outbox.enqueueItem(textItem(memo(1)), images: images)
    await harness.outbox.settledInTime()

    #expect(await harness.uploader.created.map(\.imageRefs) == [["iris-image:0-1", "iris-image:1-1"]])
    #expect(await harness.uploader.log == ["image", "image", "create"], "both pictures before the memo")
    #expect(await harness.outbox.items().isEmpty)
    #expect(await harness.outbox.images().isEmpty)
    for image in images { #expect(!FileManager.default.fileExists(atPath: image.fileURL.path), "the file is deleted") }
    await harness.outbox.shutdown()
  }

  @Test func picturesAloneAreAMemo() async throws {
    let harness = try await OutboxHarness()
    let directory = try temporaryDirectory()
    let image = try picture(memo(1), 0, in: directory)

    try await harness.outbox.enqueueItem(textItem(memo(1), text: ""), images: [image])
    await harness.outbox.settledInTime()

    let created = try #require(await harness.uploader.created.first)
    #expect(created.kind == .text(""))
    #expect(created.imageRefs == ["iris-image:0-1"])
    await harness.outbox.shutdown()
  }

  @Test func offlineTheMemoWaitsInTheOutboxAndGoesOutWithTheConnection() async throws {
    let harness = try await OutboxHarness()
    let directory = try temporaryDirectory()
    let images = try [0, 1].map { try picture(memo(1), $0, in: directory) }
    await harness.uploader.failNextImage(1, for: images[1].key)

    try await harness.outbox.enqueueItem(textItem(memo(1)), images: images)
    await harness.outbox.settledInTime()

    #expect(await harness.uploader.created.isEmpty, "a memo is sent only with all its pictures")
    #expect(await harness.uploader.uploadedImages == [images[0].key])
    guard case .failed(let retryAt, _)? = await harness.outbox.queue().first?.status else {
      Issue.record("expected a failed row waiting out its backoff")
      return
    }
    #expect(retryAt == Date(timeIntervalSince1970: 1_000_002))

    await harness.clock.advance(by: 5)
    await harness.outbox.settledInTime()
    #expect(await harness.uploader.created.map(\.imageRefs) == [["iris-image:0-1", "iris-image:1-2"]])
    await harness.outbox.shutdown()
  }

  @Test func onePictureRefusedForGoodStallsTheMemoUntilRetryNow() async throws {
    let harness = try await OutboxHarness()
    let directory = try temporaryDirectory()
    let images = try [0, 1].map { try picture(memo(1), $0, in: directory) }
    await harness.uploader.refuseNextImage(1, for: images[0].key)

    try await harness.outbox.enqueueItem(textItem(memo(1)), images: images)
    await harness.outbox.settledInTime()
    await harness.clock.advance(by: 10_000)
    await harness.outbox.settledInTime()
    #expect(await harness.uploader.created.isEmpty)
    guard case .failed(let stalledAt, _)? = await harness.outbox.queue().first?.status else {
      Issue.record("expected a failed row")
      return
    }
    #expect(stalledAt == nil, "stalled, not backing off")

    await harness.outbox.retryNow(memo(1))
    await harness.outbox.settledInTime()
    #expect(await harness.uploader.created.count == 1, "the retry sends the one that stalled and then the memo")
    await harness.outbox.shutdown()
  }

  @Test func aRelaunchPicksUpTheQueueWithItsPictures() async throws {
    let first = try await OutboxHarness()
    let directory = try temporaryDirectory()
    let images = try [0, 1].map { try picture(memo(1), $0, in: directory) }
    await first.uploader.failNextImage(1_000, for: images[1].key)
    try await first.outbox.enqueueItem(textItem(memo(1)), images: images)
    await first.outbox.settledInTime()
    let onDisk = await first.store.load()
    #expect(onDisk.images.count == 2, "the pictures are in the saved queue")
    await first.outbox.shutdown()  // the process dies

    let second = try await OutboxHarness(record: onDisk)
    await second.clock.advance(by: 5)
    await second.outbox.resume()
    await second.outbox.settledInTime()

    #expect(await second.uploader.uploadedImages == [images[1].key], "the one that is up stays up")
    let created = try #require(await second.uploader.created.first)
    #expect(created.imageRefs.count == 2)
    await second.outbox.shutdown()
  }

  @Test func theServerForgettingAnUploadSendsThePicturesAgain() async throws {
    let harness = try await OutboxHarness()
    let directory = try temporaryDirectory()
    let image = try picture(memo(1), 0, in: directory)
    await harness.uploader.failNextCreate(unknownImages: ["iris-image:0-1"])

    try await harness.outbox.enqueueItem(textItem(memo(1)), images: [image])
    await harness.outbox.settledInTime()
    #expect(await harness.uploader.imageAttempts[image.key] == 2, "uploaded again")
    #expect(await harness.uploader.created.isEmpty, "the create waits out its backoff")

    await harness.clock.advance(by: 5)
    await harness.outbox.settledInTime()
    #expect(await harness.uploader.created.map(\.imageRefs) == [["iris-image:0-2"]])
    await harness.outbox.shutdown()
  }

  @Test func aTakeCompletesOnlyWithItsPicturesAndNamesThem() async throws {
    let harness = try await OutboxHarness()
    let directory = try temporaryDirectory()
    let file = directory.appending(path: "p.jpg")
    try Data("jpeg".utf8).write(to: file)

    try await harness.outbox.enqueueItem(voiceItem(memo(1)))
    await harness.outbox.enqueue(segment(memo(1), 0))
    // Added while the take is recording: it goes up at once.
    let added = await harness.outbox.addImage(memoID: memo(1), fileURL: file, byteCount: 4)
    #expect(added?.index == 0)
    await harness.outbox.finishMemo(memo(1), segmentCount: 1)
    await harness.outbox.settledInTime()

    #expect(await harness.uploader.completedImages == [["iris-image:0-1"]])
    let log = await harness.uploader.log
    let completeAt = try #require(log.firstIndex(of: "complete"))
    let imageAt = try #require(log.firstIndex(of: "image"))
    #expect(imageAt < completeAt)
    #expect(!FileManager.default.fileExists(atPath: file.path), "deleted with the finished take")
    #expect(await harness.outbox.addImage(memoID: memo(1), fileURL: file, byteCount: 4) == nil, "the memo is done")
    await harness.outbox.shutdown()
  }

  @Test func aPictureRemovedFromATakeIsGoneAndDoesNotHoldIt() async throws {
    let harness = try await OutboxHarness()
    let directory = try temporaryDirectory()
    let first = directory.appending(path: "a.jpg")
    let second = directory.appending(path: "b.jpg")
    try Data("a".utf8).write(to: first)
    try Data("b".utf8).write(to: second)
    await harness.uploader.hold()  // the take's segment waits, so the memo stays open

    try await harness.outbox.enqueueItem(voiceItem(memo(1)))
    await harness.outbox.enqueue(segment(memo(1), 0))
    let one = try #require(await harness.outbox.addImage(memoID: memo(1), fileURL: first, byteCount: 1))
    _ = await harness.outbox.addImage(memoID: memo(1), fileURL: second, byteCount: 1)
    await harness.outbox.removeImage(one.key)
    await harness.outbox.flush()

    #expect(await harness.outbox.images().map(\.index) == [1])
    #expect(!FileManager.default.fileExists(atPath: first.path))
    #expect(FileManager.default.fileExists(atPath: second.path))
    await harness.uploader.releaseAll()
    await harness.outbox.shutdown()
  }

  @Test func discardingAMemoDeletesItsPictureFiles() async throws {
    let harness = try await OutboxHarness()
    let directory = try temporaryDirectory()
    let image = try picture(memo(1), 0, in: directory)
    await harness.uploader.failNextImage(1_000, for: image.key)
    try await harness.outbox.enqueueItem(textItem(memo(1)), images: [image])
    await harness.outbox.settledInTime()

    #expect(await harness.outbox.discard(memo(1)))
    #expect(!FileManager.default.fileExists(atPath: image.fileURL.path))
    #expect(await harness.outbox.images().isEmpty)
    await harness.outbox.shutdown()
  }
}
