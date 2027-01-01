import Foundation
import IrisCore
import IrisUI
import Testing

@testable import Iris

@MainActor
@Suite("MemoDetailModel")
struct MemoDetailModelTests {
  let client = FakeAPIClient(now: { MemoFactory.now })

  private func model(
    _ memo: Memo, steps: [StepEntry] = [],
    pasteboard: FakePasteboard = FakePasteboard(),
    sleep: @escaping @Sendable (Duration) async throws -> Void = {
      try await Task.sleep(for: $0)
    }
  ) async -> MemoDetailModel {
    await client.seed(MemoFactory.detail(memo, steps: steps))
    return MemoDetailModel(
      memo: memo, client: client, media: FakeMediaSource(), speech: SpeechPlayer(), pasteboard: pasteboard,
      sleep: sleep)
  }

  /// A finished memo whose summarize step failed for good: the server skipped it and ended the memo without a summary.
  private func skippedSummary() -> (memo: Memo, steps: [StepEntry]) {
    (
      MemoFactory.memo("s", state: .notified, route: "hermes", replyText: "Alles notiert."),
      [
        MemoFactory.step(.act, at: 0, for: 10),
        MemoFactory.step(.summarize, at: 10, for: 3, status: .failed, attempts: 3, error: "402"),
        MemoFactory.step(.notify, at: 13, for: 1),
      ]
    )
  }

  private func failed(typed: Bool = false, at step: MemoStep = .summarize) -> Memo {
    MemoFactory.memo("f", state: .failed, route: "hermes", failedStep: step, error: "boom", typed: typed)
  }

  @Test("load brings the steps and the stats baselines, and asks for the stats once")
  func loadsStepsAndBaselinesOnce() async {
    await client.setStats(
      Stats(
        days: 30, from: "a", to: "b",
        stepMedians: [StatsStepMedian(step: .act, kind: "task", medianMs: 5_000, samples: 30)]))
    let memo = MemoFactory.memo("m", kind: "task")
    let detail = await model(memo, steps: [MemoFactory.step(.act, at: 0, for: 10)])
    #expect(detail.detail.steps.isEmpty)

    await detail.load()
    await detail.load()
    #expect(detail.detail.steps.count == 1)
    #expect(detail.rows(now: MemoFactory.now)[0].badge?.tone == .slower)
    let statsCalls = await client.calls.filter { if case .stats = $0 { true } else { false } }
    #expect(statsCalls.count == 1)
  }

  @Test("a failed load keeps what the screen already has")
  func failedLoadKeepsDetail() async {
    let memo = MemoFactory.memo("m", transcript: "hello")
    let detail = await model(memo)
    await client.enqueueFailure(.unexpectedStatus(500), for: .memo)
    await detail.load()
    #expect(detail.memo.transcript == "hello")
  }

  @Test("retry calls the server with that step and shows the memo it returns")
  func retryFromStep() async {
    let detail = await model(failed(), steps: [MemoFactory.step(.summarize, at: 0, for: 1, status: .failed)])
    await detail.retry(from: .act)
    #expect(await client.calls.contains(.retryMemo(id: "f", request: RetryMemoRequest(from: .act))))
    #expect(detail.memo.state == .received)
    #expect(detail.failure == nil)
  }

  @Test("a plain tap retries from the step that failed; the choices run up to it and never name route")
  func retryChoices() async {
    let detail = await model(failed())
    #expect(detail.retrySteps == [.transcribe, .act, .summarize])
    #expect(detail.primaryRetryStep == .summarize)
  }

  @Test("a memo that failed at route retries from act, also from the failed step's row")
  func retryOfAFailedRoute() async {
    let memo = failed(at: .route)
    let detail = await model(memo, steps: [MemoFactory.step(.route, at: 0, for: 1, status: .failed)])
    #expect(detail.retrySteps == [.transcribe, .act])
    #expect(detail.primaryRetryStep == .act)

    await detail.load()
    #expect(detail.rows(now: MemoFactory.now).first?.retryTitle == "Retry from \(MemoStep.act.title)")
    #expect(PipelineSteps.retryStep(onRowOf: .route, in: detail.detail) == .act)
    #expect(PipelineSteps.retryStep(onRowOf: .transcribe, in: detail.detail) == nil)

    // Last: it takes the memo's place on the fake server.
    #expect(await model(failed(typed: true, at: .route)).retrySteps == [.act])
  }

  @Test("a new memo that failed at act retries from transcribe or act, never from the retired steps")
  func newPipelineRetryChoices() async {
    let detail = await model(MemoFactory.memo("f", state: .failed, failedStep: .act, error: "boom"))
    #expect(detail.retrySteps == [.transcribe, .act])
    #expect(detail.primaryRetryStep == .act)
  }

  @Test("a typed memo has no recording, so it cannot retry from transcribe")
  func typedRetry() async {
    let detail = await model(failed(typed: true))
    #expect(detail.retrySteps == [.act, .summarize])
  }

  @Test("only a failed memo can retry, and only from a step up to the failure")
  func retryGuards() async {
    let done = await model(MemoFactory.memo("d", state: .notified))
    #expect(done.retrySteps.isEmpty)
    await done.retry(from: .act)
    #expect(await client.calls.allSatisfy { if case .retryMemo = $0 { false } else { true } })

    let early = await model(failed(at: .route))
    await early.retry(from: .notify)
    #expect(await client.calls.allSatisfy { if case .retryMemo = $0 { false } else { true } })
  }

  @Test("a refused retry says so and leaves the memo failed")
  func retryFailure() async {
    let detail = await model(failed())
    await client.enqueueFailure(.unexpectedStatus(500), for: .retryMemo)
    await detail.retry(from: .summarize)
    #expect(detail.failure != nil)
    #expect(detail.memo.state == .failed)
    detail.dismissFailure()
    #expect(detail.failure == nil)
  }

  @Test("play needs a finished memo with something to say")
  func replyActions() async {
    let spoken = MemoSummary(headline: "h", detail: "d", spoken: "s")
    let ready = await model(MemoFactory.memo("a", state: .notified, summary: spoken, replyText: "Alles notiert."))
    #expect(ready.canPlayReply)
    let running = await model(MemoFactory.memo("b", state: .acted, replyText: "x"))
    #expect(!running.canPlayReply)
    let silent = await model(MemoFactory.memo("c", state: .notified))
    #expect(!silent.canPlayReply)
  }

  // MARK: Optional summarize

  @Test("a finished memo whose summarize failed offers a retry from summarize alone")
  func retryOfASkippedSummary() async {
    let skipped = skippedSummary()
    let detail = await model(skipped.memo, steps: skipped.steps)
    await detail.load()
    #expect(detail.retrySteps == [.summarize])
    #expect(detail.primaryRetryStep == .summarize)

    await detail.retry(from: .summarize)
    #expect(await client.calls.contains(.retryMemo(id: "s", request: RetryMemoRequest(from: .summarize))))
    #expect(detail.memo.state == .acted)
    #expect(detail.failure == nil)
  }

  @Test("a finished memo with a summary, or without a failed summarize step, has nothing to retry")
  func noRetryWithoutAFailedSummarize() async {
    let summary = MemoSummary(headline: "h", detail: "d", spoken: "s")
    let summarized = await model(
      MemoFactory.memo("a", state: .notified, summary: summary), steps: [MemoFactory.step(.summarize, at: 0, for: 1)])
    await summarized.load()
    #expect(summarized.retrySteps.isEmpty)

    let cut = await model(MemoFactory.memo("c", state: .notified), steps: [MemoFactory.step(.summarize, at: 0, for: 1)])
    await cut.load()
    #expect(cut.retrySteps == [.summarize], "the step ended but its summary never landed: the server takes that retry")

    let bare = await model(MemoFactory.memo("b", state: .notified), steps: [MemoFactory.step(.act, at: 0, for: 1)])
    await bare.load()
    #expect(bare.retrySteps.isEmpty)
  }

  // MARK: Toast

  private func refuseRetry(_ detail: MemoDetailModel) async {
    await client.enqueueFailure(.unexpectedStatus(500), for: .retryMemo)
    await detail.retry(from: .summarize)
  }

  @Test("a newer toast is not hidden by the timer of the toast it replaced, even with the same words")
  func newerToastKeepsItsOwnTimer() async {
    let timers = ToastTimers()
    let detail = await model(failed(), sleep: { try await timers.sleep($0) })

    await refuseRetry(detail)
    let first = detail.failure
    await refuseRetry(detail)
    let second = detail.failure
    #expect(first != nil && second != nil && first?.message == second?.message && first?.id != second?.id)
    await timers.waitForSleeps(2)

    timers.fire(0)
    await timers.settle()
    #expect(detail.failure == second, "the first toast's timer was cancelled with the toast")

    timers.fire(1)
    #expect(await timers.until { detail.failure == nil })
  }

  @Test("dismissing a toast cancels its timer, so it cannot hide the next one")
  func dismissCancelsTheTimer() async {
    let timers = ToastTimers()
    let detail = await model(failed(), sleep: { try await timers.sleep($0) })

    await refuseRetry(detail)
    await timers.waitForSleeps(1)
    detail.dismissFailure()
    #expect(detail.failure == nil)

    await refuseRetry(detail)
    let next = detail.failure
    await timers.waitForSleeps(2)
    timers.fire(0)
    await timers.settle()
    #expect(detail.failure == next)

    timers.fire(1)
    #expect(await timers.until { detail.failure == nil })
  }

  // MARK: Waterfall total and copy

  @Test("the line of Details is the total time and cost, once the steps have loaded")
  func totalOfTheLoadedSteps() async {
    let memo = MemoFactory.memo("m", route: "hermes")
    let detail = await model(
      memo,
      steps: [
        MemoFactory.step(.transcribe, at: 0, for: 8, cost: 0.0002),
        MemoFactory.step(.act, at: 8, for: 4, cost: 0.0001),
      ])
    #expect(detail.totalValue(now: MemoFactory.now) == nil, "no steps loaded yet, so no total")

    await detail.load()
    let expected = "\(StepText.duration(milliseconds: 12_000)) · \(StepText.dollars(0.0003))"
    #expect(detail.totalValue(now: MemoFactory.now) == expected)
    #expect(detail.rows(now: MemoFactory.now).count >= 2, "the rows are there")
  }

  @Test("copy puts the transcript, trimmed, on the pasteboard as one plain string")
  func copiesTheTranscript() async {
    let pasteboard = FakePasteboard()
    let memo = MemoFactory.memo("m", transcript: "  Plane den Wochenplan.\n")
    let detail = await model(memo, pasteboard: pasteboard)

    detail.copy(.transcript)
    #expect(pasteboard.copied == ["Plane den Wochenplan."])
    #expect(detail.copied == .transcript)
    #expect(detail.copyCount == 1)

    detail.clearCopied()
    #expect(detail.copied == nil)
  }

  @Test("a continued transcript reads its parts from the thread, copies them whole and offers Continue recording")
  func continuedTranscript() async throws {
    let pasteboard = FakePasteboard()
    let first = MemoFactory.memo("a", age: 60, mode: .transcribe, transcript: "One.")
    let detail = await model(first, pasteboard: pasteboard)
    #expect(detail.parts.map(\.id) == ["a"])
    #expect(detail.continuationTarget == "a", "a first part with a transcript continues itself")

    _ = try await client.createTextMemo(
      CreateTextMemoRequest(id: "b", mode: .transcribe, startedAt: MemoFactory.now, text: "Two.", threadId: "a"))
    await detail.load()
    #expect(detail.parts.map(\.id) == ["a", "b"])
    #expect(detail.wholeTranscript == "One.\n\nTwo.")

    detail.copy(.transcript)
    #expect(pasteboard.copied == ["One.\n\nTwo."])
    detail.copyPart(detail.parts[1])
    #expect(pasteboard.copied.last == "Two." && detail.copied == .part)
  }

  @Test("Continue recording is offered on any part, to the first part's thread, and only once there is a transcript")
  func continuationTarget() async throws {
    let part = MemoFactory.memo("b", age: 10, mode: .transcribe, transcript: "Two.", threadId: "a")
    #expect(await model(part).continuationTarget == "a")
    let empty = MemoFactory.memo("n", state: .received, mode: .transcribe, transcript: " ")
    #expect(await model(empty).continuationTarget == nil)
    #expect(await model(MemoFactory.memo("h")).continuationTarget == nil, "a Hermes memo is no transcript")
  }

  @Test("the Copied confirmation ends with the injected timer, and a second copy restarts it")
  func copiedConfirmationTimer() async {
    let timers = ToastTimers()
    let memo = MemoFactory.memo("m", transcript: "hi", replyText: "ok")
    let detail = await model(memo, sleep: { try await timers.sleep($0) })

    detail.copy(.transcript)
    await timers.waitForSleeps(1)
    detail.copy(.reply)
    await timers.waitForSleeps(2)
    timers.fire(0)
    await timers.settle()
    #expect(detail.copied == .reply, "the first copy's timer was cancelled with the first copy")

    timers.fire(1)
    #expect(await timers.until { detail.copied == nil })
  }

  /// An ended call on the fake, its entry opened as the Details sheet opens it.
  private func endedCall(cost: CallCost) async throws -> MemoDetailModel {
    await client.setCallCost(cost)
    let started = try await client.startCall(StartCallRequest(transport: CallTransport()))
    _ = try await client.endCall(id: started.call.id)
    let entry = try await client.memo(id: started.call.id).memo
    return MemoDetailModel(
      memo: entry, client: client, media: FakeMediaSource(), speech: SpeechPlayer(), pasteboard: FakePasteboard())
  }

  @Test("an ended call shows the voice's, Hermes's and the total cost")
  func callCost() async throws {
    let detail = try await endedCall(
      cost: CallCost(
        voiceUsd: 0.1075, hermesUsd: 0.399, totalUsd: 0.5065, complete: true, turns: 2, incompleteTurns: 0))
    await detail.load()
    let lines = try #require(detail.callCostLines)
    #expect(lines.voice == StepText.dollars(0.1075))
    #expect(lines.hermes == StepText.dollars(0.399))
    #expect(!lines.hermesIsPartial)
    #expect(lines.total == StepText.dollars(0.5065))
    #expect(detail.totalValue(now: MemoFactory.now) == StepText.dollars(0.5065))
  }

  @Test(
    "an incomplete call cost shows no total, in the lines or as the run's cost",
    arguments: [
      CallCost(voiceUsd: nil, hermesUsd: 0.04, totalUsd: nil, complete: false, turns: 2, incompleteTurns: 1),
      // The voice is known and one turn's cost is missing: the server still sends the sum so far.
      CallCost(voiceUsd: 0.1075, hermesUsd: 0.04, totalUsd: 0.1475, complete: false, turns: 2, incompleteTurns: 1),
    ])
  func incompleteCallCost(cost: CallCost) async throws {
    let detail = try await endedCall(cost: cost)
    await detail.load()
    let lines = try #require(detail.callCostLines)
    #expect(lines.voice == cost.voiceUsd.map { StepText.dollars($0) })
    #expect(lines.hermesIsPartial)
    #expect(lines.total == nil)
    #expect(detail.totalCostUsd == nil)
    #expect(detail.totalValue(now: MemoFactory.now) == nil)
  }

  @Test("a total that is only a lower bound is marked in the lines and left out of the header and footer")
  func lowerBoundCallCost() async throws {
    let detail = try await endedCall(
      cost: CallCost(
        voiceUsd: 0.1075, hermesUsd: 0.399, totalUsd: 0.5065, complete: true, turns: 2, incompleteTurns: 0,
        unknownParts: 1))
    await detail.load()
    let lines = try #require(detail.callCostLines)
    #expect(lines.total == StepText.dollars(0.5065))
    #expect(lines.totalIsLowerBound)
    #expect(detail.totalCostUsd == nil)
    #expect(detail.totalValue(now: MemoFactory.now) == nil)
  }

  @Test("copy puts the reply on the pasteboard without its markdown")
  func copiesTheReplyAsPlainText() async {
    let pasteboard = FakePasteboard()
    let memo = MemoFactory.memo("m", replyText: "## Plan\n\nA **partial index** on `(repo)`.\n\n- one\n- two")
    let detail = await model(memo, pasteboard: pasteboard)

    detail.copy(.reply)
    #expect(pasteboard.copied == ["Plan\n\nA partial index on (repo).\n\n- one\n- two"])
  }

  @Test("there is nothing to copy for a memo with no reply, so nothing reaches the pasteboard")
  func copiesNothingWithoutText() async {
    let pasteboard = FakePasteboard()
    let detail = await model(MemoFactory.memo("m"), pasteboard: pasteboard)
    detail.copy(.reply)
    #expect(pasteboard.copied.isEmpty)
    #expect(detail.copied == nil)
  }
}
