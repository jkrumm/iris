import Foundation
import IrisCapture
import IrisCore
import IrisTelemetry
import Testing

@testable import Iris

/// A throwaway log that dumps to a file, and the records read back from it.
private struct Dump {
  let file = FileManager.default.temporaryDirectory.appending(path: "iris-dump-\(UUID().uuidString).jsonl")
  let log: DeviceLog

  init() {
    log = TelemetryBootstrap.makeDeviceLog(arguments: ["-IrisFakeCapture", "-IrisTelemetryDump", file.path])
  }

  func records() async throws -> [[String: Any]] {
    await log.flush()
    defer { try? FileManager.default.removeItem(at: file) }
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
    return try text.split(separator: "\n").flatMap { line -> [[String: Any]] in
      let batch = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
      return batch?["logs"] as? [[String: Any]] ?? []
    }
  }
}

private func attributes(_ record: [String: Any]) -> [String: Any] { record["attributes"] as? [String: Any] ?? [:] }

private struct ScriptedUploader: SegmentUploader {
  var failure: (any Error)?
  func create(_ item: OutboxItem) async throws { if let failure { throw failure } }
  func upload(_ segment: ClosedSegment) async throws { if let failure { throw failure } }
  func complete(memoID: MemoID, segmentCount: Int, preset: String?, images: [String]) async throws {
    if let failure { throw failure }
  }
  func delete(memoID: MemoID) async throws { if let failure { throw failure } }
}

private actor FullDiskStore: OutboxStore {
  private var isFull = true
  func load() -> OutboxRecord { OutboxRecord() }
  func save(_ record: OutboxRecord) throws {
    if isFull { throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: "/private/outbox.json"]) }
  }
  func setFull(_ full: Bool) { isFull = full }
}

@Suite("Capture device events")
struct CaptureDeviceEventsTests {
  private let segment = ClosedSegment(
    memoID: UUID(), index: 2, fileURL: URL(fileURLWithPath: "/tmp/x.m4a"), byteCount: 100, duration: 10)

  @Test("take.phase carries the control that asked, and events below the take join its memo")
  func sourceAndMemo() async throws {
    let dump = Dump()
    let events = DeviceLogCaptureEvents(log: dump.log)
    let memo = UUID()
    dump.log.commandSource = "island"
    events.event("take.phase", memoID: memo, ["phase": "starting"])
    events.event(
      "capture.session.error", memoID: nil, error: true, ["call": "setActive", "error.code": 561_145_187])
    events.event("take.phase", memoID: memo, ["phase": "stopped"])
    events.event("audio.route_change", memoID: nil, error: false, ["reason": "override"])

    let records = try await dump.records()
    #expect(
      records.map { attributes($0)["event.name"] as? String } == [
        "take.phase", "capture.session.error", "take.phase", "audio.route_change",
      ])
    #expect(attributes(records[0])["source"] as? String == "island")
    #expect(records[1]["traceId"] as? String == memo.uuidString.lowercased().replacing("-", with: ""))
    #expect(records[1]["severity"] as? String == "error")
    #expect(attributes(records[1])["error.code"] as? Int == 561_145_187)
    #expect(records[3]["traceId"] == nil, "the take is over: later events belong to no memo")
  }

  @Test("push.registered keeps the server's answer: a key naming a token would be dropped by the privacy filter")
  func pushRegistered() async throws {
    let dump = Dump()
    let log = dump.log
    let client = FakeAPIClient()
    let registrar = PushRegistrar(
      system: UIKitPushSystem(), environment: .sandbox,
      target: { PushTarget(serverKey: "s", tokenKey: "t", client: client) },
      log: { log.event($0, severity: $1, $2) })
    await registrar.didRegister(deviceToken: Data([1]))

    let records = try await dump.records()
    let registered = records.map(attributes).first { $0["event.name"] as? String == "push.registered" }
    #expect(registered?["has_apns"] as? Bool == true)
  }

  @Test("an upload is a line with its index, attempt, status and duration")
  func uploadSucceeds() async throws {
    let dump = Dump()
    let uploader = ObservedSegmentUploader(ScriptedUploader(), log: dump.log)
    try await uploader.upload(segment)
    try await uploader.complete(memoID: segment.memoID, segmentCount: 3, preset: nil, images: [])

    let records = try await dump.records()
    let upload = attributes(records[0])
    #expect(upload["event.name"] as? String == "outbox.segment.upload")
    #expect(upload["index"] as? Int == 2)
    #expect(upload["attempt"] as? Int == 1)
    #expect(upload["status"] as? String == "ok")
    #expect(upload["ms"] is Int)
    #expect(attributes(records[1])["segment_count"] as? Int == 3)
    #expect(records[0]["traceId"] as? String == segment.memoID.wireID.replacing("-", with: ""))
  }

  @Test("create and delete are lines with their status, a failure with the error's type and never its message")
  func createAndDelete() async throws {
    let dump = Dump()
    let memo = UUID()
    let item = OutboxItem(
      memoID: memo, kind: .text("hello"), mode: "auto", startedAt: Date(timeIntervalSince1970: 0),
      queuedAt: Date(timeIntervalSince1970: 0), title: "hello")
    try await ObservedSegmentUploader(ScriptedUploader(), log: dump.log).create(item)
    let refusing = ObservedSegmentUploader(
      ScriptedUploader(failure: PermanentTransferError("the server refused it")), log: dump.log)
    await #expect(throws: PermanentTransferError.self) { try await refusing.create(item) }
    await #expect(throws: PermanentTransferError.self) { try await refusing.delete(memoID: memo) }

    let records = try await dump.records()
    #expect(
      records.map { attributes($0)["event.name"] as? String } == [
        "outbox.create.sent", "outbox.create.sent", "outbox.delete.sent",
      ])
    #expect(records.map { attributes($0)["status"] as? String } == ["ok", "permanent", "permanent"])
    #expect(attributes(records[2])["error"] as? String == "PermanentTransferError")
    let wire = String(describing: records)
    #expect(!wire.contains("refused") && !wire.contains("hello"))
  }

  @Test("a queue that cannot be saved is one error when it starts, not one per retry")
  func saveFailure() async throws {
    let dump = Dump()
    let store = FullDiskStore()
    let outbox = try await Outbox(
      store: store, uploader: ScriptedUploader(), clock: ManualClock(),
      events: DeviceLogCaptureEvents(log: dump.log))
    await outbox.flush()
    await outbox.flush()
    await store.setFull(false)
    await outbox.flush()
    await store.setFull(true)
    await outbox.flush()
    await outbox.shutdown()

    let records = try await dump.records()
    #expect(records.map { attributes($0)["event.name"] as? String } == ["outbox.save.failed", "outbox.save.failed"])
    #expect(records[0]["severity"] as? String == "error")
    #expect(attributes(records[0])["error.code"] as? Int == CocoaError.fileWriteOutOfSpace.rawValue)
    #expect(!String(describing: records).contains("outbox.json"), "no message or path in a record")
  }

  @Test("a refused upload names what answered: the HTTP status and the server's error code, never its message")
  func uploadFailureCarriesTheAnswer() async throws {
    let dump = Dump()
    let refusal = APIOutboxUploader.classified(
      APIError.server(status: 400, body: ErrorBody(error: .badRequest, message: "empty segment")))
    let uploader = ObservedSegmentUploader(ScriptedUploader(failure: refusal), log: dump.log)
    await #expect(throws: PermanentTransferError.self) { try await uploader.upload(segment) }

    let records = try await dump.records()
    let upload = attributes(records[0])
    #expect(upload["status"] as? String == "permanent")
    #expect(upload["http_status"] as? Int == 400)
    #expect(upload["error.code"] as? String == "bad_request")
    #expect(!String(describing: records).contains("empty segment"))
  }

  @Test("a failed upload is a warning with the error and the attempt count, and still throws")
  func uploadFails() async throws {
    let dump = Dump()
    let uploader = ObservedSegmentUploader(
      ScriptedUploader(failure: PermanentTransferError("the server refused the segment")), log: dump.log)
    for _ in 1...2 { await #expect(throws: PermanentTransferError.self) { try await uploader.upload(segment) } }

    let records = try await dump.records()
    #expect(records.map { attributes($0)["attempt"] as? Int } == [1, 2])
    #expect(records.allSatisfy { $0["severity"] as? String == "warn" })
    #expect(attributes(records[0])["status"] as? String == "permanent")
    #expect(attributes(records[0])["error"] as? String == "PermanentTransferError")
    let wire = String(describing: records)
    #expect(!wire.contains("refused"), "the server's own words never reach a record")
  }
}
