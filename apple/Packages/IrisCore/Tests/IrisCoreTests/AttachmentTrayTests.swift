import Foundation
import Testing

@testable import IrisCore

@MainActor
@Suite("AttachmentTray")
struct AttachmentTrayTests {
  private func png(_ width: Int = 120) -> Data { PictureFixtures.data(width: width, height: 80) }

  @Test("a picture is reduced and added; removing it takes it out")
  func addAndRemove() async throws {
    let tray = AttachmentTray()
    #expect(tray.isEmpty)
    await tray.add(png())
    #expect(tray.count == 1 && !tray.isEmpty && tray.preparing == 0)
    let id = try #require(tray.pictures.first?.id)
    await tray.remove(id)
    #expect(tray.isEmpty)
  }

  @Test("a memo takes at most six pictures, and the seventh is told so")
  func limit() async {
    let tray = AttachmentTray()
    for width in 100..<107 { await tray.add(png(width)) }
    #expect(tray.count == CreateTextMemoRequest.maxImages)
    #expect(tray.notice == .limitReached)
    #expect(!tray.canAdd)
  }

  @Test("bytes that are no picture are told so and add nothing")
  func unreadable() async {
    let tray = AttachmentTray()
    await tray.add(Data("text".utf8))
    #expect(tray.isEmpty && tray.notice == .unreadable)
    await tray.add(png())
    #expect(tray.count == 1 && tray.notice == nil, "the next picture clears the notice")
  }

  @Test("a batch with an unreadable item ends with the notice, whatever loaded after it")
  func unreadableInBatch() async {
    let tray = AttachmentTray()
    await tray.add(contentsOf: [Data("text".utf8), png()])
    #expect(tray.count == 1 && tray.notice == .unreadable)
  }

  @Test("the send takes the pictures and a failed send puts them back in front of newer ones")
  func takeAndRestore() async {
    let tray = AttachmentTray()
    await tray.add(png(100))
    await tray.add(png(101))
    let taken = tray.take()
    #expect(taken.count == 2 && tray.isEmpty)

    await tray.add(png(102))
    tray.restore(taken)
    #expect(tray.pictures.map(\.width) == [100, 101, 102])
  }

  @Test("with a sink each picture goes to it, and one it refuses is not shown")
  func sink() async {
    let sink = RecordingSink()
    let tray = AttachmentTray()
    tray.sink = sink
    await tray.add(png(100))
    sink.accepts = false
    await tray.add(png(101))
    #expect(sink.attached.map(\.width) == [100, 101])
    #expect(tray.pictures.map(\.width) == [100])
    #expect(tray.notice == .notAdded)

    await tray.add(contentsOf: [png(102), Data("text".utf8)])
    #expect(tray.notice == .unreadable)
    sink.accepts = true
    await tray.add(png(103))
    #expect(tray.notice == nil)
    sink.accepts = false
    await tray.addPick([png(104)]) { $0 }
    #expect(tray.notice == .notAdded)

    // A pick keeps the refusal, whatever the items after it do.
    for later in [Data("text".utf8), nil] {
      tray.dismissNotice()
      await tray.addPick([png(105), later]) { $0 }
      #expect(tray.notice == .notAdded)
    }
    // The first item is refused, the second one goes in.
    sink.refusedWidths = [106]
    sink.accepts = true
    await tray.addPick([png(106), png(107)]) { $0 }
    #expect(tray.notice == .notAdded)
    #expect(tray.pictures.map(\.width) == [100, 103, 107])

    if let first = tray.pictures.first { await tray.remove(first.id) }
    #expect(sink.detached.map(\.width) == [100])
    #expect(tray.pictures.map(\.width) == [103, 107])
  }

  @Test("when the take is over, what its sink queued leaves; a picture it never saw stays for the next send")
  func finishQueued() async {
    let sink = RecordingSink()
    let tray = AttachmentTray()
    await tray.add(png(100))  // before the take could take it: no sink yet
    tray.sink = sink
    await tray.add(png(101))
    tray.sink = nil
    tray.finishQueued()
    #expect(tray.pictures.map(\.width) == [100])
  }
}

@MainActor
private final class RecordingSink: AttachmentSink {
  var accepts = true
  var refusedWidths: Set<Int> = []
  private(set) var attached: [PreparedPicture] = []
  private(set) var detached: [PreparedPicture] = []

  func attach(_ picture: PreparedPicture) async -> Bool {
    attached.append(picture)
    return accepts && !refusedWidths.contains(picture.width)
  }

  func detach(_ picture: PreparedPicture) async { detached.append(picture) }
}
