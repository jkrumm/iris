import Foundation
import Testing

@testable import IrisCore

/// Decodes the fixture's bytes into the Swift type and encodes the value back.
typealias RoundTrip = @Sendable (Data) throws -> Data

private func roundTrip<Wire: Codable & Sendable>(_ type: Wire.Type) -> RoundTrip {
  { data in
    let value = try IrisJSON.makeDecoder().decode(Wire.self, from: data)
    return try IrisJSON.makeEncoder().encode(value)
  }
}

/// The ONE place a contract schema name meets a Swift type. A new schema or fixture without an entry
/// here fails `everyFixtureRoundTrips`, which forces the Swift side to follow the contract.
///
/// Intentional asymmetry: `liveactivity.content-state` maps to `LiveActivityContentState`, which declares
/// an optional `inputName` the server never sends. It is omitted when `nil`, so every fixture still
/// round-trips exactly. No other type drops or adds a field.
let fixtureTypes: [String: RoundTrip] = [
  "artifacts.list.query": roundTrip(ListArtifactsQuery.self),
  "artifacts.list.response": roundTrip(ArtifactList.self),
  "artifacts.show-spec": roundTrip(ShowSpec.self),
  "asks.answer.request": roundTrip(AnswerAskRequest.self),
  "asks.answer.response": roundTrip(Ask.self),
  "asks.create.response": roundTrip(Ask.self),
  "asks.detail.response": roundTrip(Ask.self),
  "asks.list.query": roundTrip(ListAsksQuery.self),
  "asks.list.response": roundTrip(AskList.self),
  "asks.outcome.response": roundTrip(Ask.self),
  "asks.withdraw.response": roundTrip(Ask.self),
  "devices.presence.request": roundTrip(PresenceRequest.self),
  "devices.register.request": roundTrip(RegisterDeviceRequest.self),
  "devices.register.response": roundTrip(RegisterDeviceResponse.self),
  "error": roundTrip(ErrorBody.self),
  "error.ask-closed": roundTrip(AskClosedBody.self),
  "error.missing-segments": roundTrip(MissingSegmentsBody.self),
  "error.too-large": roundTrip(TooLargeBody.self),
  "events.ask-updated": roundTrip(AskEvent.self),
  "events.memo-activity": roundTrip(MemoActivity.self),
  "events.memo-delta": roundTrip(MemoDelta.self),
  "events.memo-done": roundTrip(MemoEvent.self),
  "events.memo-updated": roundTrip(MemoEvent.self),
  "events.pin-updated": roundTrip(PinEvent.self),
  "events.ready": roundTrip(ReadyEvent.self),
  "events.thread-updated": roundTrip(ThreadEvent.self),
  "health.response": roundTrip(Health.self),
  "liveactivity.content-state": roundTrip(LiveActivityContentState.self),
  "memos.activity-token.request": roundTrip(ActivityTokenRequest.self),
  "memos.complete.request": roundTrip(CompleteMemoRequest.self),
  "memos.complete.response": roundTrip(Memo.self),
  "memos.create.request": roundTrip(CreateMemoRequest.self),
  "memos.create.response": roundTrip(Memo.self),
  "memos.detail.response": roundTrip(MemoDetail.self),
  "memos.delete.response": roundTrip(Memo.self),
  "memos.flags.request": roundTrip(SetFlagsRequest.self),
  "memos.flags.response": roundTrip(Memo.self),
  "memos.list.query": roundTrip(ListMemosQuery.self),
  "memos.list.response": roundTrip(MemoPage.self),
  "memos.scope.query": roundTrip(MemoScopeQuery.self),
  "memos.text.request": roundTrip(CreateTextMemoRequest.self),
  "memos.text.response": roundTrip(Memo.self),
  "memos.restore.response": roundTrip(Memo.self),
  "memos.speech.query": roundTrip(SpeechQuery.self),
  "memos.result.query": roundTrip(MemoResultQuery.self),
  "memos.result.response": roundTrip(Memo.self),
  "memos.retry.request": roundTrip(RetryMemoRequest.self),
  "memos.retry.response": roundTrip(Memo.self),
  "pins.detail.response": roundTrip(Pin.self),
  "pins.list.response": roundTrip(PinList.self),
  "pins.put.response": roundTrip(Pin.self),
  "presets.list.response": roundTrip(PresetList.self),
  "push.alert": roundTrip(PushAlert.self),
  "push.ask": roundTrip(PushAsk.self),
  "push.ask-closed": roundTrip(PushAskClosed.self),
  "stats.query": roundTrip(StatsQuery.self),
  "stats.response": roundTrip(Stats.self),
  "threads.detail.response": roundTrip(ThreadDetail.self),
  "threads.list.query": roundTrip(ListThreadsQuery.self),
  "threads.list.response": roundTrip(ThreadPage.self),
  "threads.read.response": roundTrip(MemoThread.self),
  "topics.create.request": roundTrip(CreateTopicRequest.self),
  "topics.create.response": roundTrip(Topic.self),
  "topics.list.response": roundTrip(TopicList.self),
  "topics.update.request": roundTrip(UpdateTopicRequest.self),
  "topics.update.response": roundTrip(Topic.self),
  "uploads.create.response": roundTrip(UploadedImage.self),
  "whoami.response": roundTrip(Whoami.self),
]

/// Schemas whose Swift types live in another package, which owns the fixture decode: IrisCore does not depend on
/// it, and these are not mapped in `fixtureTypes`. Every fixture of one is skipped by `everyFixtureRoundTrips`, and
/// `everySchemaIsMapped` does not ask for a type, but still requires the schema file to exist.
///
/// - `telemetry.*` (`POST /v1/telemetry`): `IrisTelemetry`, its `FixtureConformanceTests`.
/// - `notify.*` (`POST /v1/notify`): server-only, sent by agents, never by an app.
/// - `asks.create.request`, `asks.outcome.request` and `pins.put.request` (`POST /v1/asks`, `POST /v1/asks/:id/outcome`, `PUT /v1/pins/:key`):
///   sent by agents, never by an app. `asks.detail.query` is the agents' long poll; the app learns of an answer from `ask.updated`.
/// - `posts.create.*` (`POST /v1/posts`): sent by agents, never by an app; the app reads a post through the thread and memo routes.
/// - `calls.*` and `events.call-updated` (`/v1/calls`, the `call.updated` event): the server's side of a call landed first; the app's
///   call model decodes them with the call screen, and these names move into `fixtureTypes` then.
let decodedElsewhere: Set<String> = [
  "posts.create.request", "posts.create.response",
  "calls.start.request", "calls.start.response", "calls.detail.response", "calls.end.response",
  "events.call-updated",
  "telemetry.request", "telemetry.response", "notify.request", "notify.response",
  "asks.create.request", "asks.detail.query", "asks.outcome.request", "pins.put.request",
]

@Suite("Contract fixtures")
struct FixtureConformanceTests {
  @Test("The fixtures directory is found and not empty")
  func fixturesExist() throws {
    _ = try Contracts.root()
    #expect(Contracts.fixtures().count >= fixtureTypes.count)
  }

  @Test("Every fixture decodes into its Swift type and re-encodes to the same JSON", arguments: Contracts.fixtures())
  func everyFixtureRoundTrips(_ fixture: Fixture) throws {
    let schema = try #require(fixture.schema, "\(fixture.fileName) matches no schema in contracts/schema")
    guard !decodedElsewhere.contains(schema) else { return }
    let roundTrip = try #require(
      fixtureTypes[schema], "No Swift type is mapped for schema \(schema); add it to fixtureTypes")

    let original = try fixture.data
    let reencoded = try roundTrip(original)

    let decoder = JSONDecoder()
    #expect(try decoder.decode(JSONValue.self, from: reencoded) == decoder.decode(JSONValue.self, from: original))
  }

  @Test("Every schema and every schema the manifest names has a mapped Swift type")
  func everySchemaIsMapped() throws {
    let manifest = try Contracts.manifest()
    let schemas = try Contracts.schemaNames()
    let referenced = Set(manifest.strings(forKey: "schema") + manifest.strings(forKey: "query")).union(schemas)
    let unmapped = referenced.subtracting(fixtureTypes.keys).subtracting(decodedElsewhere)
    #expect(unmapped.isEmpty, "Unmapped: \(unmapped.sorted())")
    let stale = Set(fixtureTypes.keys).union(decodedElsewhere).subtracting(schemas)
    #expect(stale.isEmpty, "Mapped but no schema file: \(stale.sorted())")
  }

  @Test("Dates keep millisecond precision across a decode and encode")
  func dateRoundTrip() throws {
    struct Stamp: Codable { var at: Date }
    let json = #"{"at":"2026-03-14T09:20:50.440Z"}"#
    let stamp = try IrisJSON.makeDecoder().decode(Stamp.self, from: Data(json.utf8))
    #expect(String(decoding: try IrisJSON.makeEncoder().encode(stamp), as: UTF8.self) == json)
  }

  @Test("Dates without fractional seconds decode too")
  func dateWithoutFraction() throws {
    struct Stamp: Codable { var at: Date }
    let stamp = try IrisJSON.makeDecoder().decode(Stamp.self, from: Data(#"{"at":"2026-03-14T09:20:50Z"}"#.utf8))
    #expect(stamp.at == Date(timeIntervalSince1970: 1_773_480_050))
  }

  @Test("Register request distinguishes absent, null and set tokens")
  func registerRequestTriState() throws {
    let decoder = IrisJSON.makeDecoder()
    let minimal = try decoder.decode(
      RegisterDeviceRequest.self, from: Contracts.fixtureData("devices.register.request.minimal"))
    let cleared = try decoder.decode(
      RegisterDeviceRequest.self, from: Contracts.fixtureData("devices.register.request.clear-tokens"))
    let full = try decoder.decode(RegisterDeviceRequest.self, from: Contracts.fixtureData("devices.register.request"))
    #expect(minimal.apnsToken == .unchanged)
    #expect(cleared.apnsToken == .clear)
    #expect(cleared.apnsEnv == .clear)
    #expect(full.apnsEnv == .set(.sandbox))
  }

  @Test("An old parked row still decodes: needs_route state, no kind")
  func oldParkedRow() throws {
    let parked = try IrisJSON.makeDecoder().decode(
      Memo.self, from: Contracts.fixtureData("memos.result.response.needs-route"))
    #expect(parked.state == .needsRoute)
    #expect(parked.kind == nil)
  }

  @Test("kind and actions: decoded from the wire, omitted on encode when absent")
  func kindAndActions() throws {
    let decoder = IrisJSON.makeDecoder()
    let task = try decoder.decode(MemoDetail.self, from: Contracts.fixtureData("memos.detail.response"))
    #expect(task.memo.kind == "task")
    #expect(task.memo.actions == ["todo_add", "calendar_search"])
    #expect(task.memo.route == nil)
    #expect(task.memo.summary?.detail.isEmpty == false)

    let bare = try decoder.decode(
      MemoDetail.self, from: Contracts.fixtureData("memos.detail.response.hermes-no-block"))
    #expect(bare.memo.kind == nil && bare.memo.actions.isEmpty && bare.memo.summary != nil)
    let encoded = String(decoding: try IrisJSON.makeEncoder().encode(bare), as: UTF8.self)
    #expect(!encoded.contains("\"kind\"") && !encoded.contains("\"actions\""))
  }

  @Test("A page that still carries the retired pinned keys decodes and does not encode them back")
  func pageIgnoresPinned() throws {
    let page = try IrisJSON.makeDecoder().decode(
      MemoPage.self, from: Data(#"{"items":[],"pinned":[],"pinnedTruncated":true,"nextCursor":null}"#.utf8))
    #expect(page.items.isEmpty && page.nextCursor == nil)
    let encoded = String(decoding: try IrisJSON.makeEncoder().encode(page), as: UTF8.self)
    #expect(!encoded.contains("pinned"))
  }

  @Test("Stats carry kind, null for an unclassified memo, and costPerKind")
  func statsKind() throws {
    let stats = try IrisJSON.makeDecoder().decode(Stats.self, from: Contracts.fixtureData("stats.response"))
    #expect(stats.perDay.map(\.kind) == [nil, "task", "note", "question"])
    #expect(stats.costPerKind.map(\.kind) == [nil, "note", "question", "task"])
    let encoded = String(decoding: try IrisJSON.makeEncoder().encode(stats), as: UTF8.self)
    #expect(encoded.contains("costPerKind") && !encoded.contains("costPerRoute") && !encoded.contains("\"route\""))
  }

  @Test("The flags are always on the wire; deletedAt and purgeAt only while the memo is soft-deleted")
  func flags() throws {
    let decoder = IrisJSON.makeDecoder()
    let plain = try decoder.decode(Memo.self, from: Contracts.fixtureData("memos.create.response"))
    #expect(!plain.done && !plain.favorite && !plain.archived && !plain.isDeleted)
    let encoded = String(decoding: try IrisJSON.makeEncoder().encode(plain), as: UTF8.self)
    #expect(encoded.contains("\"done\":false") && encoded.contains("\"archived\":false"))
    #expect(!encoded.contains("deletedAt") && !encoded.contains("purgeAt"))

    let flagged = try decoder.decode(Memo.self, from: Contracts.fixtureData("memos.flags.response"))
    #expect(flagged.done && flagged.favorite && flagged.archived)

    let deleted = try decoder.decode(Memo.self, from: Contracts.fixtureData("memos.delete.response"))
    let deletedAt = try #require(deleted.deletedAt)
    #expect(deleted.isDeleted)
    #expect(deleted.purgeAt == deletedAt.addingTimeInterval(600))

    let restored = try decoder.decode(Memo.self, from: Contracts.fixtureData("memos.restore.response"))
    #expect(!restored.isDeleted && restored.purgeAt == nil)
  }

  @Test("A memo from a server without flags reads as unflagged")
  func memoWithoutFlagKeys() throws {
    let json = try JSONDecoder().decode(JSONValue.self, from: Contracts.fixtureData("memos.create.response"))
    guard case .object(var object) = json else {
      Issue.record("fixture is not an object")
      return
    }
    for key in ["done", "favorite", "archived"] { object[key] = nil }
    let data = try JSONEncoder().encode(JSONValue.object(object))
    let memo = try IrisJSON.makeDecoder().decode(Memo.self, from: data)
    #expect(!memo.done && !memo.favorite && !memo.archived)
  }

  @Test("The list query fixtures carry the flag filters as the string \"true\" and send them as query items")
  func listQueryFilters() throws {
    let decoder = IrisJSON.makeDecoder()
    let filters = try decoder.decode(ListMemosQuery.self, from: Contracts.fixtureData("memos.list.query.filters"))
    #expect(filters.favorite && !filters.archived && filters.kind == "note" && filters.thread)
    #expect(
      filters.queryItems == [
        URLQueryItem(name: "limit", value: "20"), URLQueryItem(name: "favorite", value: "true"),
        URLQueryItem(name: "kind", value: "note"), URLQueryItem(name: "thread", value: "true"),
      ])
    let archived = try decoder.decode(ListMemosQuery.self, from: Contracts.fixtureData("memos.list.query.archived"))
    #expect(archived.archived && !archived.favorite)
    let collapsed = try decoder.decode(ListMemosQuery.self, from: Contracts.fixtureData("memos.list.query.collapsed"))
    #expect(collapsed.collapse && !collapsed.thread)
    #expect(
      collapsed.queryItems == [
        URLQueryItem(name: "limit", value: "20"), URLQueryItem(name: "collapse", value: "thread"),
      ])
    #expect(throws: DecodingError.self) {
      try decoder.decode(ListMemosQuery.self, from: Data(#"{"collapse":"all"}"#.utf8))
    }
    let transcripts = try decoder.decode(
      ListMemosQuery.self, from: Contracts.fixtureData("memos.list.query.transcripts"))
    #expect(transcripts.transcripts == .only && transcripts.collapse)
    #expect(
      transcripts.queryItems == [
        URLQueryItem(name: "limit", value: "20"), URLQueryItem(name: "collapse", value: "thread"),
        URLQueryItem(name: "transcripts", value: "only"),
      ])
    let row = try decoder.decode(MemoPage.self, from: Contracts.fixtureData("memos.list.response.collapsed")).items[0]
    #expect(
      row.conversation
        == MemoConversation(id: "c4e8a2d6-7b19-4f35-a0c1-3d5e9f8b2a47", title: "Geschenkideen für Ines", turns: 3))
    #expect(row.favorite && row.threadId != row.conversation?.id)
    #expect(ListMemosQuery(favorite: false, archived: false).queryItems.isEmpty)
    #expect(throws: DecodingError.self) {
      try decoder.decode(ListMemosQuery.self, from: Data(#"{"favorite":"false"}"#.utf8))
    }
  }

  @Test("A flags request omits the flags it does not change")
  func flagsRequest() throws {
    let encoded = try IrisJSON.makeEncoder().encode(SetFlagsRequest(favorite: true))
    #expect(String(decoding: encoded, as: UTF8.self) == #"{"favorite":true}"#)
  }

  @Test("`typed` is explicit: true on a typed memo, absent on a recording, in a memo and in the detail")
  func typedMemo() throws {
    let decoder = IrisJSON.makeDecoder()
    let memo = try decoder.decode(Memo.self, from: Contracts.fixtureData("memos.text.response"))
    #expect(memo.state == .transcribed)
    #expect(memo.isTyped)

    let detail = try decoder.decode(MemoDetail.self, from: Contracts.fixtureData("memos.detail.response.typed"))
    #expect(detail.memo.segmentCount == 0)
    #expect(detail.memo.isTyped)

    let recorded = try decoder.decode(Memo.self, from: Contracts.fixtureData("memos.create.response"))
    #expect(!recorded.isTyped)
    let encoded = String(decoding: try IrisJSON.makeEncoder().encode(recorded), as: UTF8.self)
    #expect(!encoded.contains("\"typed\""))
  }

  @Test("a transcribe memo ends notified with a transcript, a summary and a gist, no route or reply, and three steps")
  func transcribeFixture() throws {
    let decoder = IrisJSON.makeDecoder()
    let detail = try decoder.decode(MemoDetail.self, from: Contracts.fixtureData("memos.detail.response.transcribe"))
    #expect(detail.memo.mode == .transcribe)
    #expect(detail.memo.state == .notified)
    #expect(detail.memo.transcript != nil)
    #expect(detail.memo.route == nil)
    #expect(detail.memo.replyText == nil)
    #expect(detail.memo.summary != nil)
    #expect(detail.memo.transcriptGist != nil)
    #expect(detail.steps.map(\.step) == [.transcribe, .summarize, .notify])

    let create = try decoder.decode(
      CreateMemoRequest.self, from: Contracts.fixtureData("memos.create.request.transcribe"))
    #expect(create.mode == .transcribe)
    let text = try decoder.decode(
      CreateTextMemoRequest.self, from: Contracts.fixtureData("memos.text.request.transcribe"))
    #expect(text.mode == .transcribe)
    #expect(MemoMode.allCases.contains(.transcribe))
  }

  @Test("`transcriptGist` decodes when present and is nil when null or missing (a server before the field)")
  func transcriptGistOptional() throws {
    let decoder = IrisJSON.makeDecoder()
    let transcribe = try Contracts.fixtureData("memos.detail.response.transcribe")
    let withGist = try decoder.decode(MemoDetail.self, from: transcribe).memo
    #expect(withGist.transcriptGist?.hasPrefix("Wochenendplan") == true)

    let null = try decoder.decode(MemoDetail.self, from: Contracts.fixtureData("memos.detail.response")).memo
    #expect(null.transcriptGist == nil)

    var object = try #require(JSONSerialization.jsonObject(with: transcribe) as? [String: Any])
    #expect(object.removeValue(forKey: "transcriptGist") != nil)
    let missing = try decoder.decode(MemoDetail.self, from: JSONSerialization.data(withJSONObject: object)).memo
    #expect(missing.transcriptGist == nil)
    #expect(missing.transcript == withGist.transcript)
  }

  @Test("a memo that finished without a summary: `summary` is null, the summarize step is failed, the memo is notified")
  func summarizeFailedFixture() throws {
    let detail = try IrisJSON.makeDecoder().decode(
      MemoDetail.self, from: Contracts.fixtureData("memos.detail.response.summarize-failed"))
    #expect(detail.memo.state == .notified)
    #expect(detail.memo.summary == nil)
    #expect(detail.memo.failedStep == nil)
    #expect(detail.memo.error == nil)
    let summarize = try #require(detail.steps.first { $0.step == .summarize })
    #expect(summarize.status == .failed)
    #expect(summarize.attempts == 3)
    #expect(summarize.error == "agw triage failed: 402 payment required")
    #expect(detail.steps.last?.step == .notify)
    #expect(detail.steps.last?.status == .done)
  }

  @Test("each step carries `attempts`: 3 on the step that exhausted its automatic retries, 1 elsewhere")
  func stepAttempts() throws {
    let decoder = IrisJSON.makeDecoder()
    let failed = try decoder.decode(MemoDetail.self, from: Contracts.fixtureData("memos.detail.response.failed"))
    #expect(failed.steps.map(\.attempts) == [3])
    let notified = try decoder.decode(MemoDetail.self, from: Contracts.fixtureData("memos.detail.response"))
    #expect(notified.steps.allSatisfy { $0.attempts == 1 })
    let encoded = String(decoding: try IrisJSON.makeEncoder().encode(failed), as: UTF8.self)
    #expect(encoded.contains("\"attempts\":3"))
  }

  @Test("`replyBlocks` carry the asset ids per block, format and scheme; a memo without rendered blocks omits the key")
  func replyBlocks() throws {
    let decoder = IrisJSON.makeDecoder()
    let detail = try decoder.decode(MemoDetail.self, from: Contracts.fixtureData("memos.detail.response.assets"))
    let block = try #require(detail.memo.replyBlocks.first)
    #expect(detail.memo.replyBlocks.count == 1)
    #expect(block.index == 0)
    #expect(block.width == 486)
    #expect(block.height == 64)
    #expect(block.kind == .mermaid)
    #expect(
      block.svg
        == SchemeAssets(light: "5b0e2f8a-3c41-4d7e-9a16-8f2d0c7b1e53", dark: "a4c19d62-7e08-4f35-b2a1-3d9e5f06c874"))
    #expect(block.png.dark == "2d84b6c9-0f17-4e3a-8b52-c6a9e1d37f40")
    #expect(detail.memo.replyText?.contains("```mermaid") == true)

    let plain = try decoder.decode(MemoDetail.self, from: Contracts.fixtureData("memos.detail.response.chat"))
    #expect(plain.memo.replyBlocks.isEmpty)
    let encoded = String(decoding: try IrisJSON.makeEncoder().encode(plain), as: UTF8.self)
    #expect(!encoded.contains("replyBlocks"))
  }

  @Test("`threadId` is present on a chat memo's detail and omitted on a memo without one")
  func threadId() throws {
    let decoder = IrisJSON.makeDecoder()
    let chat = try decoder.decode(MemoDetail.self, from: Contracts.fixtureData("memos.detail.response.chat"))
    #expect(chat.memo.mode == .hermes)
    #expect(chat.memo.threadId == chat.memo.id)

    let plain = try decoder.decode(Memo.self, from: Contracts.fixtureData("memos.create.response"))
    #expect(plain.threadId == nil)
    let encoded = String(decoding: try IrisJSON.makeEncoder().encode(plain), as: UTF8.self)
    #expect(!encoded.contains("threadId"))
  }

  @Test("`threadId` on a create request continues a thread; the thread detail is the conversation of its memos")
  func threads() throws {
    let decoder = IrisJSON.makeDecoder()
    let create = try decoder.decode(CreateMemoRequest.self, from: Contracts.fixtureData("memos.create.request.thread"))
    #expect(create.threadId == "9d4f2b68-1e73-4a85-b0c6-5f8a3e7d2c10")
    let text = try decoder.decode(CreateTextMemoRequest.self, from: Contracts.fixtureData("memos.text.request.thread"))
    #expect(text.threadId == create.threadId)
    let plain = try decoder.decode(CreateMemoRequest.self, from: Contracts.fixtureData("memos.create.request"))
    #expect(plain.threadId == nil)
    let encoded = String(decoding: try IrisJSON.makeEncoder().encode(plain), as: UTF8.self)
    #expect(!encoded.contains("threadId"))

    let detail = try decoder.decode(ThreadDetail.self, from: Contracts.fixtureData("threads.detail.response"))
    #expect(detail.thread.kind == "chat")
    #expect(detail.memos.map(\.threadId) == [detail.id, detail.id])
    #expect(detail.messages.map(\.role) == [.user, .assistant, .user, .assistant])
    #expect(detail.messages.map(\.memoId) == detail.memos.flatMap { [$0.id, $0.id] })
  }

  @Test("A transcribe memo's `threadId` names the transcript's first memo; the thread is its parts, oldest first")
  func transcriptThreads() throws {
    let decoder = IrisJSON.makeDecoder()
    let create = try decoder.decode(
      CreateMemoRequest.self, from: Contracts.fixtureData("memos.create.request.transcribe-continue"))
    #expect(create.mode == .transcribe)
    let text = try decoder.decode(
      CreateTextMemoRequest.self, from: Contracts.fixtureData("memos.text.request.transcribe-continue"))
    #expect(text.mode == .transcribe && text.threadId == create.threadId)

    let detail = try decoder.decode(
      ThreadDetail.self, from: Contracts.fixtureData("threads.detail.response.transcript"))
    #expect(detail.thread.kind == "transcript")
    #expect(detail.id == detail.memos.first?.id, "the thread is named by its first memo")
    #expect(detail.memos.map(\.isTranscriptPart) == [false, true])
    #expect(create.threadId == detail.id && detail.memos.last?.id == create.id)
    #expect(
      TranscriptText.whole(of: detail.memos)
        == "Für das Wochenende brauche ich Tomaten, Mozzarella und frisches Basilikum.\n\nAußerdem noch Hafermilch und Brot mitbringen."
    )
  }

  @Test("A thread kind is passed through as the wire string")
  func threadKindPassthrough() throws {
    let page = try IrisJSON.makeDecoder().decode(ThreadPage.self, from: Contracts.fixtureData("threads.list.response"))
    #expect(page.items.map(\.kind) == ["chat", "hermes"])
  }

  @Test("Every mode but transcribe decodes to .hermes, a retired or unknown one included; encoding writes the case")
  func modeDecoding() throws {
    let decoder = IrisJSON.makeDecoder()
    for raw in ["auto", "chat", "journal", "tab", "hermes", "voice-note"] {
      #expect(try decoder.decode(MemoMode.self, from: Data("\"\(raw)\"".utf8)) == .hermes, "\(raw)")
    }
    #expect(try decoder.decode(MemoMode.self, from: Data(#""transcribe""#.utf8)) == .transcribe)
    #expect(MemoMode.allCases == [.hermes, .transcribe])
    let encoder = IrisJSON.makeEncoder()
    #expect(try encoder.encode([MemoMode.hermes, .transcribe]) == Data(#"["hermes","transcribe"]"#.utf8))
  }

  @Test("Result-ready states match the server")
  func resultReadyStates() {
    #expect(MemoState.allCases.filter(\.isResultReady) == [.needsRoute, .notified, .failed])
  }
}
