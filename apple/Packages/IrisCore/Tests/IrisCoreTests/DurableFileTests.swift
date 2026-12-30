import Foundation
import Synchronization
import Testing

@testable import IrisCore

/// A folder of its own for one test, gone with it.
final class TemporaryFolder: Sendable {
  let url = FileManager.default.temporaryDirectory.appending(path: "iris-files-\(UUID().uuidString)")

  init() throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit {
    try? setMode(0o700)
    try? FileManager.default.removeItem(at: url)
  }

  func file(_ name: String) -> URL { url.appending(path: name) }

  /// The names in the folder that were set aside.
  func quarantined() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0.contains(".quarantined-") }.sorted()
  }

  /// 0o500: what is there can be read, nothing can be written.
  func setMode(_ mode: Int) throws {
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
  }
}

final class Problems: Sendable {
  private let kinds = Mutex<[String]>([])
  var list: [String] { kinds.withLock { $0 } }
  func note(_ store: String, _ problem: DurableFileProblem) {
    kinds.withLock { $0.append("\(store) \(problem.rawValue)") }
  }
}

@Suite("DurableFile")
struct DurableFileTests {
  private let folder: TemporaryFolder
  private let problems = Problems()
  private let garbage = Data("{ not json".utf8)

  init() throws {
    folder = try TemporaryFolder()
  }

  private func file() -> DurableFile<[String]> {
    DurableFile(
      url: folder.file("words.json"), name: "words", now: { Date(timeIntervalSince1970: 1_800_000_000) },
      onProblem: { [problems] in problems.note($0, $1) })
  }

  @Test("no file is nil, and a value round-trips")
  func roundTrip() throws {
    #expect(try file().load() == nil)
    try file().save(["a"])
    #expect(try file().load() == ["a"])
    try file().remove()
    try file().remove()
    #expect(try file().load() == nil)
    #expect(problems.list.isEmpty)
  }

  @Test("a file that does not decode is set aside with its bytes, twice in one second too")
  func quarantine() throws {
    for _ in 1...2 {
      try garbage.write(to: folder.file("words.json"))
      #expect(try file().load() == nil)
    }
    try file().save(["new"])
    #expect(
      try folder.quarantined() == [
        "words.quarantined-20270115T080000Z-2.json", "words.quarantined-20270115T080000Z.json",
      ])
    for name in try folder.quarantined() { #expect(try Data(contentsOf: folder.file(name)) == garbage) }
    #expect(problems.list == ["words quarantined", "words quarantined"])
  }

  @Test("a file that cannot be read now throws and stays")
  func unreadable() throws {
    let url = folder.file("words.json")
    try file().save(["a"])
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
    #expect(throws: (any Error).self) { try file().load() }
    #expect(problems.list == ["words unreadable"])
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    #expect(try file().load() == ["a"])
  }

  @Test("a save that fails throws and leaves the file as it was")
  func unsaved() throws {
    try file().save(["a"])
    try folder.setMode(0o500)
    #expect(throws: (any Error).self) { try file().save(["b"]) }
    #expect(problems.list == ["words unsaved"])
    #expect(try file().load() == ["a"])
  }

  // MARK: The stores on it

  @Test("answers: garbage is set aside by the next save, not written over")
  func answersGarbage() async throws {
    let url = folder.file("ask-answers.json")
    try garbage.write(to: url)
    let answer = PendingAskAnswer(askID: "a1", choice: AskChoice(text: "t"), createdAt: AskSamples.now)
    try await FilePendingAskAnswerStore(url: url).save(answer)
    let aside = try #require(try folder.quarantined().first)
    #expect(try Data(contentsOf: folder.file(aside)) == garbage)
    #expect(try await FilePendingAskAnswerStore(url: url).all() == [answer])
  }

  @Test("answers: a failed save throws and is not shown as kept; an unreadable file is read again later")
  func answersFailures() async throws {
    let url = folder.file("ask-answers.json")
    let first = PendingAskAnswer(askID: "a1", choice: AskChoice(text: "one"), createdAt: AskSamples.now)
    let second = PendingAskAnswer(
      askID: "a2", choice: AskChoice(text: "two"), createdAt: AskSamples.now.addingTimeInterval(1))
    try await FilePendingAskAnswerStore(url: url).save(first)

    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
    let store = FilePendingAskAnswerStore(url: url)
    await #expect(throws: (any Error).self) { try await store.all() }
    await #expect(throws: (any Error).self) { try await store.save(second) }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    #expect(try await store.all() == [first])

    try folder.setMode(0o500)
    await #expect(throws: (any Error).self) { try await store.save(second) }
    #expect(try await store.all() == [first])
    try folder.setMode(0o700)
    try await store.save(second)
    #expect(try await FilePendingAskAnswerStore(url: url).all() == [first, second])
  }

  @Test("files written before this store existed load as they are")
  func earlierFiles() async throws {
    let answers = folder.file("ask-answers.json")
    try Data(
      #"[{"askID":"a1","choice":{"option":"x","text":"t"},"createdAt":"2026-03-14T09:20:41.512Z","server":"s"}]"#.utf8
    ).write(to: answers)
    let answer = try #require(try await FilePendingAskAnswerStore(url: answers).all().first)
    #expect(answer.askID == "a1" && answer.choice == AskChoice(option: "x", text: "t") && answer.server == "s")

    let sends = folder.file("factory-sends.json")
    try Data(
      #"""
      [{"memoID":"m1","target":{"chat":{"_0":12}},"since":790000000,"state":{"waiting":{}}},
       {"memoID":"m2","target":{"newChat":{"product":"argo"}},"text":"Hi","since":790000001,"state":{"kept":{}}},
       {"memoID":"m3","target":{"newChat":{}},"since":790000002,"state":{"sent":{"chat":40}}},
       {"memoID":"m4","target":{"chat":{"_0":9}},"since":790000003,"state":{"refused":{"_0":"no"}}}]
      """#.utf8
    ).write(to: sends)
    let loaded = try FileFactorySendStore(fileURL: sends).load()
    #expect(loaded.map(\.state) == [.waiting, .kept, .sent(chat: 40), .refused("no")])
    #expect(loaded.map(\.target) == [.chat(12), .newChat(product: "argo"), .newChat(product: nil), .chat(9)])

    let share = folder.file("pending-share.json")
    try Data(
      #"{"id":"memo-1","startedAt":"2027-01-15T08:00:00Z","fingerprint":"abc","text":"Hi","preset":"fast"}"#.utf8
    ).write(to: share)
    let record = try #require(try FilePendingShareStore(fileURL: share).load())
    #expect(record.text == "Hi" && record.startedAt == Date(timeIntervalSince1970: 1_800_000_000))
    #expect(try folder.quarantined().isEmpty)
  }
}
