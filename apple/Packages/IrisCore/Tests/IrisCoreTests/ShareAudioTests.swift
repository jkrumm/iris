import Foundation
import Synchronization
import Testing

@testable import IrisCore

@MainActor
@Suite("ShareModel with a recording")
struct ShareAudioTests {
  nonisolated private static let epoch = Date(timeIntervalSince1970: 1_800_000_000)

  private final class Ids: Sendable {
    private let next = Mutex(0)
    func make() -> String {
      next.withLock { value in
        value += 1
        return "memo-\(value)"
      }
    }
  }

  private let folder: TemporaryFolder
  private let fake = FakeAPIClient()
  private let store = InMemoryPendingShareStore()
  private let ids = Ids()

  init() throws {
    folder = try TemporaryFolder()
  }

  private var directory: URL { folder.file("share-audio") }

  /// A sheet opened on a recording of `seconds`; the same file for the same name.
  private func open(
    _ name: String = "voice.wav", seconds: Int = 12 * 60, at date: Date = ShareAudioTests.epoch
  ) async throws -> ShareModel {
    let source = folder.file(name)
    if !FileManager.default.fileExists(atPath: source.path) { try AudioFixtures.write(source, seconds: seconds) }
    let ids = ids
    let model = ShareModel(
      client: fake, store: store, now: { date }, makeID: { ids.make() }, audioDirectory: directory)
    await model.add(.audio(SharedAudio.read(fileAt: source, name: name, into: directory)))
    await model.adoptPending()
    return model
  }

  private func sentParts() async -> [(id: String, index: Int, bytes: Int)] {
    await fake.calls.compactMap { call in
      if case .uploadSegment(let id, let index, let bytes) = call { (id, index, bytes) } else { nil }
    }
  }

  private func completes() async -> [CompleteMemoRequest] {
    await fake.calls.compactMap { call in
      if case .completeMemo(_, let request) = call { request } else { nil }
    }
  }

  private func deletes() async -> [String] {
    await fake.calls.compactMap { call in
      if case .deleteMemo(let id, _) = call { id } else { nil }
    }
  }

  @Test("12 minutes are three parts under the limit, in order, and one complete; Transcribe is chosen, no chat offered")
  func threeParts() async throws {
    let model = try await open()
    #expect(model.audioMode == .transcribe && model.canSend && !model.offersFactory)
    await model.send()
    #expect(model.phase == .sent)
    let parts = await sentParts()
    #expect(parts.map(\.index) == [0, 1, 2])
    #expect(parts.allSatisfy { $0.bytes > 0 && $0.bytes <= SharedAudio.maxPartBytes })
    #expect(await completes().map(\.segmentCount) == [3])
    let created = await fake.calls.compactMap { call in
      if case .createMemo(let request) = call { request.mode } else { nil }
    }
    #expect(created == [.transcribe])
    let left = try FileManager.default.subpathsOfDirectory(atPath: directory.path).filter { $0.hasSuffix("m4a") }
    #expect(left.isEmpty && store.load() == nil)
  }

  @Test("a failure at part two: the retry sends parts two and three under the same id, also from a new sheet")
  func retry() async throws {
    for reopened in [false, true] {
      let first = try await open("voice-\(reopened).wav")
      let before = await sentParts().count
      await fake.failSegment(1, with: .transport(.notConnectedToInternet))
      await first.send()
      #expect(first.phase == .failed(.offline))
      let tried = await sentParts().dropFirst(before)
      let id = try #require(tried.first?.id)
      let parts = try #require(first.audio?.parts(in: directory))
      let bytes = try parts.map { try Data(contentsOf: $0) }

      let model = reopened ? try await open("voice-\(reopened).wav") : first
      #expect(try #require(model.audio?.parts(in: directory)).map { try Data(contentsOf: $0) } == bytes)
      await model.send()
      #expect(model.phase == .sent)
      let again = await sentParts().dropFirst(before + tried.count)
      #expect(again.map(\.index) == [1, 2] && again.allSatisfy { $0.id == id })
      #expect(await fake.segments[id]?.count == 3)
    }
  }

  @Test("Cancel deletes the copy and the memo")
  func cancel() async throws {
    let model = try await open(seconds: 3)
    await fake.failSegment(0, with: .transport(.timedOut))
    await model.send()
    await model.discard()
    #expect(await deletes() == ["memo-1"])
    #expect(store.load() == nil)
    #expect(!FileManager.default.fileExists(atPath: try #require(model.audio?.url.path)))
  }

  @Test("another file, and a record that is too old, take the unfinished memo and its parts with them")
  func replaced() async throws {
    let first = try await open("one.wav", seconds: 3)
    await fake.failSegment(0, with: .transport(.timedOut))
    await first.send()
    let second = try await open("two.wav", seconds: 4)
    #expect(await deletes() == ["memo-1"])
    #expect(first.audio?.parts(in: directory) == nil)

    await fake.failSegment(0, with: .transport(.timedOut))
    await second.send()
    let later = Self.epoch.addingTimeInterval(ShareModel.pendingLifetime + 1)
    let third = try await open("two.wav", at: later)
    #expect(await deletes() == ["memo-1", "memo-2"])
    #expect(third.audio?.parts(in: directory) == nil)
    await third.send()
    #expect(third.phase == .sent)
  }

  @Test("a memo that cannot be deleted now is deleted by a later share")
  func deletedLater() async throws {
    let first = try await open("one.wav", seconds: 3)
    await fake.failSegment(0, with: .transport(.timedOut))
    await first.send()
    await fake.enqueueFailure(.unexpectedStatus(502), for: .memo)
    _ = try await open("two.wav", seconds: 4)
    #expect(await deletes() == [])
    _ = try await open("two.wav", seconds: 4)
    #expect(await deletes() == ["memo-1"])
  }

  @Test("parts that cannot be written keep the recording for a retry")
  func cannotPrepare() async throws {
    let model = try await open(seconds: 3)
    let blocked = directory.appending(path: "parts")
    try Data().write(to: blocked)
    await model.send()
    #expect(model.phase == .failed(.cannotPrepare) && model.audio != nil && model.canSend)
    try FileManager.default.removeItem(at: blocked)
    await model.send()
    #expect(model.phase == .sent)
  }

  @Test("parts that are gone, and another action, start a new memo")
  func newMemo() async throws {
    let model = try await open(seconds: 3)
    await fake.failSegment(0, with: .transport(.timedOut))
    await model.send()
    SharedAudio.purge(directory, keeping: nil)
    let again = try await open(seconds: 3)
    await fake.failSegment(0, with: .transport(.timedOut))
    await again.send()
    #expect(await deletes() == ["memo-1"])
    again.audioMode = .hermes
    await again.send()
    #expect(await deletes() == ["memo-1", "memo-2"])
    #expect(again.phase == .sent)
    #expect(await sentParts().last?.id == "memo-3")
  }

  @Test("an unreadable file names the reason and gives nothing to send")
  func unreadable() async throws {
    try Data("no audio".utf8).write(to: folder.file("broken.m4a"))
    let model = try await open("broken.m4a")
    #expect(model.audioRefusal == SharedAudio.Refusal(name: "broken.m4a", reason: .unreadable))
    #expect(model.audio == nil && !model.canSend)
  }
}
