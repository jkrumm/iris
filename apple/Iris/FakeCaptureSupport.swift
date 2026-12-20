import Foundation
import IrisCapture
import IrisCore

/// The silent microphone of `-IrisFakeCapture`: while a take runs it feeds the fake recorder a second of "audio" every
/// 250 ms, so a hold of a few seconds closes real segments the outbox uploads.
final class FakeMicrophone {
  private let capture: FakeCapture
  private var task: Task<Void, Never>?

  init(capture: FakeCapture) {
    self.capture = capture
  }

  func start() {
    task?.cancel()
    // Owned by `task`; cancelled by `stop()`.
    task = Task { [capture] in
      while !Task.isCancelled {
        await capture.record(seconds: 1)
        try? await Task.sleep(for: .milliseconds(250))
      }
    }
  }

  /// Stops feeding and waits until the feeder has returned, so no frame arrives after the take is closed.
  func stop() async {
    let running = task
    task = nil
    running?.cancel()
    await running?.value
  }
}

/// The fake server's pipeline for `-IrisFakeCapture`: once a take is complete the memo walks to `notified` on a short
/// timer, with a transcript and a reply, so the app shows processing and then the answer (events included).
actor FakePipeline {
  private let client: FakeAPIClient
  private let step: Duration
  private let holdsForFollowUp: Bool
  private var followedUp: Set<String> = []
  private var tasks: [String: Task<Void, Never>] = [:]
  /// The newest run of each conversation: a later one's `act` waits for it, as the server runs one turn of a thread at a time.
  private var lanes: [String: Task<Void, Never>] = [:]

  /// - Parameter holdsForFollowUp: `-IrisFakeHoldForFollowUp`: the first turn of a conversation is not done until a
  ///   second one has queued behind it, so a UI test sends its follow-up into a running reply however slow the runner is.
  init(client: FakeAPIClient, step: Duration = .milliseconds(1_200), holdsForFollowUp: Bool = false) {
    self.client = client
    self.step = step
    self.holdsForFollowUp = holdsForFollowUp
  }

  /// Walks `memoID` to `notified`. A typed memo is created already transcribed (and keeps its own words as the transcript),
  /// so it only has the act and the answer ahead of it. A transcribe memo has no act and no answer: its text is all there is.
  func run(_ memoID: String, typed: Bool = false) async {
    let lane = (try? await client.memo(id: memoID).memo.threadId) ?? memoID
    guard tasks[memoID] == nil else { return }
    let ahead = lanes[lane]
    if ahead != nil { followedUp.insert(lane) }
    // Owned by `tasks`; cancelled with the pipeline.
    let turn = Task { [self, client, step] in
      if let memo = try? await client.memo(id: memoID).memo, memo.mode == .transcribe {
        await Self.transcribeOnly(memoID, typed: typed, step: step, client: client)
        return
      }
      // The reply is stored at `notified`, so the running turn stays on screen for two steps (UI tests on a slow runner
      // still catch it); the streamed text is the same words.
      let answer = typed ? "This is the fake answer to your message." : "This is the fake answer to your voice memo."
      let voice: [(MemoState, String?, String?)] = [
        (.transcribed, "This is the fake transcript of your voice memo.", nil),
        (.acted, nil, nil),
        (.notified, nil, answer),
      ]
      let text: [(MemoState, String?, String?)] = [
        (.acted, nil, nil),
        (.notified, nil, answer),
      ]
      for (state, transcript, reply) in typed ? text : voice {
        // The step before `acted` is `act` running: tools start and the reply streams in a burst just before it ends.
        if state == .acted {
          await ahead?.value
          try? await client.openThread(memoID)
          await Self.streamAct(memoID, answer: answer, step: step, client: client)
        } else {
          if state == .notified, ahead == nil { await waitForFollowUp(in: lane) }
          try? await Task.sleep(for: step)
        }
        guard !Task.isCancelled else { return }
        try? await client.advance(memoID, to: state, transcript: transcript, replyText: reply)
      }
    }
    tasks[memoID] = turn
    lanes[lane] = turn
  }

  private func waitForFollowUp(in lane: String) async {
    guard holdsForFollowUp else { return }
    while !followedUp.contains(lane), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
  }

  /// The pipeline of a transcribe memo: the transcript, then done. A part that continues a transcript has its own words, so the
  /// whole text grows by this one.
  private static func transcribeOnly(_ memoID: String, typed: Bool, step: Duration, client: FakeAPIClient) async {
    if !typed {
      try? await Task.sleep(for: step)
      guard !Task.isCancelled else { return }
      try? await client.advance(memoID, to: .transcribed, transcript: "This is the fake transcript of your voice memo.")
    }
    try? await Task.sleep(for: step)
    guard !Task.isCancelled else { return }
    try? await client.advance(memoID, to: .notified)
  }

  /// What a running `act` emits, the way the server words it: at about 15 %, 40 %, 65 % and 85 % of the step, a tool starts (the one
  /// before it ends and reports its time, the second one fails, a line between tools comes before the third), then the last one
  /// ends and the answer arrives in three deltas; it sleeps for the whole step, then the caller advances to `acted`.
  private static func streamAct(_ memoID: String, answer: String, step: Duration, client: FakeAPIClient) async {
    func activity(
      _ number: Int, _ tool: String, _ state: String, _ title: String, detail: String? = nil, ms: Int? = nil
    ) -> ServerEvent {
      .memoActivity(
        MemoActivity(
          id: memoID, attempt: 1, tool: tool, step: number, state: state, title: title, detail: detail, ms: ms))
    }
    let marks = [0.15, 0.40, 0.65, 0.85]
    let events: [[ServerEvent]] = [
      [activity(1, "terminal", "started", "builder read flow", detail: "no changes pending")],
      [
        activity(1, "terminal", "done", "builder read flow", detail: "no changes pending", ms: 1_300),
        activity(2, "web", "started", "Searching the web", detail: "release notes format"),
      ],
      [
        activity(2, "web", "failed", "Searching the web", detail: "release notes format", ms: 400),
        activity(3, "commentary", "done", "The search came back empty, reading the report instead."),
        activity(4, "terminal", "started", "reports show", detail: "weekly"),
      ],
      [activity(4, "terminal", "done", "reports show", detail: "weekly", ms: 900)],
    ]
    var elapsed = 0.0
    for (index, mark) in marks.enumerated() {
      try? await Task.sleep(for: step * (mark - elapsed))
      guard !Task.isCancelled else { return }
      elapsed = mark
      for event in events[index] { client.emit(event) }
      guard index == marks.count - 1 else { continue }
      for (offset, piece) in pieces(of: answer, count: 3).enumerated() {
        client.emit(.memoDelta(MemoDelta(id: memoID, attempt: 1, seq: offset + 1, text: piece)))
      }
    }
    try? await Task.sleep(for: step * (1 - elapsed))
  }

  /// `text` cut into `count` consecutive parts (the last takes the remainder), so they concatenate to `text`.
  private static func pieces(of text: String, count: Int) -> [String] {
    let size = max(1, text.count / count)
    var parts: [String] = []
    var rest = Substring(text)
    while parts.count < count - 1, !rest.isEmpty {
      parts.append(String(rest.prefix(size)))
      rest = rest.dropFirst(size)
    }
    parts.append(String(rest))
    return parts
  }

  func cancelAll() {
    for task in tasks.values { task.cancel() }
    tasks = [:]
  }
}

/// The uploader of `-IrisFakeCapture`: the real adapter over the fake API, and the fake pipeline starts on `complete` (a
/// typed memo: on its create).
nonisolated struct FakePipelineUploader: SegmentUploader {
  let base: APIOutboxUploader
  let pipeline: FakePipeline

  func create(_ item: OutboxItem) async throws {
    try await base.create(item)
    // A typed memo has no segments and no `complete`: the server drives it on from the create.
    if case .text = item.kind { await pipeline.run(item.memoID.wireID, typed: true) }
  }
  func upload(_ segment: ClosedSegment) async throws { try await base.upload(segment) }
  func uploadImage(_ image: OutboxImage) async throws -> String { try await base.uploadImage(image) }
  func delete(memoID: MemoID) async throws { try await base.delete(memoID: memoID) }

  func complete(memoID: MemoID, segmentCount: Int) async throws {
    try await complete(memoID: memoID, segmentCount: segmentCount, preset: nil, images: [])
  }

  func complete(memoID: MemoID, segmentCount: Int, preset: String?, images: [String]) async throws {
    try await base.complete(memoID: memoID, segmentCount: segmentCount, preset: preset, images: images)
    await pipeline.run(memoID.wireID)
  }
}
