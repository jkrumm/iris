import Foundation
import IrisCore
import IrisUI
import Observation
import os

/// One open memo: its detail (steps included), the stats baselines the step durations are judged against, and the
/// actions (retry). A `memo.updated` event for the memo makes the screen call ``load()`` again; the model holds no
/// event stream of its own.
@Observable
final class MemoDetailModel {
  private(set) var detail: MemoDetail
  /// The transcript the memo is a part of (`GET /v1/threads/:id`), once the memo has a thread: a first part that something
  /// continued, or a continuation. Nil for a single recording, while it loads and when it cannot be read.
  private(set) var thread: ThreadDetail?
  private(set) var baselines = StepBaselines()
  /// What the call cost, for the entry of an ended call (`GET /v1/calls/:id`). Nil for every other memo, during the call, from
  /// an older server and until it has been read.
  private(set) var callCost: CallCost?
  private(set) var isRetrying = false

  /// What the Copy buttons copy.
  enum CopyTarget: Equatable {
    case transcript, reply, part
  }

  /// The text last copied, until the confirmation timer (``copiedDuration``) or ``clearCopied()`` ends it: the button shows "Copied" meanwhile.
  private(set) var copied: CopyTarget?
  /// Bumped on every copy; the confirmation timer of an older copy sees the newer count and leaves "Copied" alone.
  private(set) var copyCount = 0
  /// A toast for the last failed action. The id tells two toasts with the same words apart.
  struct Failure: Equatable, Identifiable {
    let id: Int
    let message: String
  }

  /// The toast on screen. It goes away after the toast duration, or at ``dismissFailure()``, whichever comes first; a
  /// newer toast takes over and its predecessor's timer is cancelled with it, so a stale timer never hides it.
  private(set) var failure: Failure?

  private let client: any APIClient
  private let pasteboard: any Pasteboard
  let media: any MemoMediaSource
  /// The app's one spoken-reply player (Play, `PlayReplyIntent` and spoken replies share it).
  let speech: SpeechPlayer
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "detail")
  private var baselinesLoaded = false
  private var toastCount = 0
  private let toastTimer: ExpiryTimer
  private let copiedTimer: ExpiryTimer
  private let copiedDuration: Duration
  private let toastDuration: Duration

  /// `memo` is what the list already knows; the steps arrive with the first ``load()``.
  init(
    memo: Memo, client: any APIClient, media: any MemoMediaSource, speech: SpeechPlayer,
    pasteboard: any Pasteboard = SystemPasteboard(), toastDuration: Duration = .seconds(4),
    copiedDuration: Duration = .seconds(1.5),
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    detail = MemoDetail(memo: memo, steps: [])
    self.client = client
    self.media = media
    self.speech = speech
    self.pasteboard = pasteboard
    self.toastDuration = toastDuration
    self.copiedDuration = copiedDuration
    toastTimer = ExpiryTimer(sleep: sleep)
    copiedTimer = ExpiryTimer(sleep: sleep)
  }

  var memo: Memo { detail.memo }
  var audioRequest: MediaRequest? { media.audio(for: memo) }
  var speechRequest: MediaRequest? { media.speech(for: memo) }

  /// The parts of the transcript this memo belongs to, oldest first; the memo alone while it has no thread.
  var parts: [Memo] { TranscriptText.parts(of: memo, in: thread) }

  /// Every part's words, joined in order: what Copy transcript copies.
  var wholeTranscript: String? { TranscriptText.whole(of: parts) }

  /// The thread a Continue recording take belongs to; nil while the memo has no transcript to continue.
  var continuationTarget: String? { TranscriptText.continuationTarget(of: memo, in: thread) }

  /// Reply speech exists once the memo is done and has something to say.
  var canPlayReply: Bool { memo.state == .notified && speechRequest != nil }

  /// "Transcript · Today 07:44 · 13 s": the one quiet line of the transcript screen. What the run cost is in Details.
  var readingLine: String {
    [
      memo.kindLabel, "\(HistoryDaySection.title(of: memo.createdAt)) \(memo.timeText)",
      memo.audioSeconds.map(DurationText.string(seconds:)),
    ].compactMap { $0 }.joined(separator: " · ")
  }

  /// Day · time · what the run cost, for the header of the Details sheet.
  var metaLine: String {
    [HistoryDaySection.title(of: memo.createdAt), memo.timeText, totalCostUsd.map { StepText.dollars($0) }]
      .compactMap { $0 }.joined(separator: " · ")
  }

  // MARK: Waterfall

  func rows(now: Date) -> [StepWaterfallRow] {
    WaterfallBuilder.rows(for: detail, baselines: baselines, now: now)
  }

  /// The footer of the waterfall: the run's wall-clock time and summed cost.
  func totalValue(now: Date) -> String? {
    WaterfallBuilder.totalValue(for: detail, now: now) ?? finalCallTotalUsd.map { StepText.dollars($0) }
  }

  /// What the run cost, summed over the steps that report a cost (the header's meta line); nil while none does.
  var totalCostUsd: Double? {
    WaterfallBuilder.totals(for: detail, now: .now)?.costUsd ?? finalCallTotalUsd
  }

  // MARK: Call

  /// The call's total only once it is complete and exact: the header and the footer have no room to say "at least".
  private var finalCallTotalUsd: Double? {
    guard let callCost, callCost.complete, callCost.unknownParts == 0 else { return nil }
    return callCost.totalUsd
  }

  /// The three cost figures of a call's Details.
  var callCostLines: MemoDetailsContent.CallCostLines? {
    guard let callCost else { return nil }
    return MemoDetailsContent.CallCostLines(
      voice: callCost.voiceUsd.map { StepText.dollars($0) }, hermes: StepText.dollars(callCost.hermesUsd),
      hermesIsPartial: !callCost.complete,
      total: (callCost.complete ? callCost.totalUsd : nil).map { StepText.dollars($0) },
      totalIsLowerBound: callCost.unknownParts > 0)
  }

  /// A call's entry in its conversation has the call's id and no steps: its cost comes from the call. A failed read keeps what is
  /// on screen.
  private func loadCallCost() async {
    guard memo.isCall, let calls = client as? any CallAPI else { return }
    do {
      let fresh = try await calls.call(id: memo.id)
      guard !Task.isCancelled else { return }
      callCost = fresh.call.state == .ended ? fresh.cost : nil
    } catch is CancellationError {
      return
    } catch {
      logger.error("call cost load failed: \(String(describing: error), privacy: .public)")
    }
  }

  // MARK: Copy

  /// Puts the transcript or the reply on the pasteboard as plain text (a string, no markup, no style).
  func copy(_ target: CopyTarget) {
    let text: String? =
      switch target {
      case .transcript: wholeTranscript
      case .reply: memo.plainReply
      // A single part is copied through ``copyPart(_:)``, which knows which one.
      case .part: nil
      }
    guard let text else { return }
    put(text, as: target)
  }

  /// One part's words (a bubble's own Copy).
  func copyPart(_ part: Memo) {
    guard let text = part.plainTranscript else { return }
    put(text, as: .part)
  }

  private func put(_ text: String, as target: CopyTarget) {
    pasteboard.copy(text)
    copied = target
    copyCount += 1
    copiedTimer.arm(after: copiedDuration) { [weak self] in self?.clearCopied() }
  }

  /// Ends the "Copied" confirmation: its timer, or a newer state, calls this.
  func clearCopied() {
    copiedTimer.cancel()
    copied = nil
  }

  // MARK: Loading

  /// Fetches the memo with its steps, and the stats baselines the first time. A failure keeps what is on screen.
  func load() async {
    do {
      let fresh = try await client.memo(id: memo.id)
      guard !Task.isCancelled else { return }
      detail = fresh
      await loadThread()
      await loadCallCost()
    } catch is CancellationError {
      return
    } catch {
      logger.error("detail load failed: \(String(describing: error), privacy: .public)")
    }
    guard !baselinesLoaded else { return }
    do {
      baselines = StepBaselines(try await client.stats(StatsQuery()))
      baselinesLoaded = true
    } catch is CancellationError {
      return
    } catch {
      // No baseline means no faster/slower tags, which is the honest state.
      logger.error("stats load failed: \(String(describing: error), privacy: .public)")
    }
  }

  /// A transcript with more than one recording has a thread: its other parts come from there. A failed read keeps the parts on
  /// screen.
  private func loadThread() async {
    guard memo.mode == .transcribe, !memo.isDeleted, let threadId = memo.threadId else {
      thread = nil
      return
    }
    do {
      let fresh = try await client.thread(id: threadId)
      guard !Task.isCancelled else { return }
      thread = fresh
    } catch is CancellationError {
      return
    } catch {
      logger.error("transcript thread load failed: \(String(describing: error), privacy: .public)")
    }
  }

  // MARK: Retry

  /// The steps a retry can restart from; empty when the server would refuse any.
  var retrySteps: [MemoStep] { PipelineSteps.retryable(for: detail) }

  /// A plain tap on retry restarts at the step that failed.
  var primaryRetryStep: MemoStep? { retrySteps.last }

  func retry(from step: MemoStep) async {
    guard retrySteps.contains(step), !isRetrying else { return }
    isRetrying = true
    defer { isRetrying = false }
    do {
      detail.memo = try await client.retryMemo(id: memo.id, request: RetryMemoRequest(from: step))
      await load()
    } catch is CancellationError {
      return
    } catch {
      logger.error("retry failed: \(String(describing: error), privacy: .public)")
      showFailure(String(localized: "Could not retry the memo", comment: "Toast when a retry failed"))
    }
  }

  func dismissFailure() {
    toastTimer.cancel()
    failure = nil
  }

  /// Shows `message` as the toast and starts its timer; the previous toast's timer is cancelled first.
  private func showFailure(_ message: String) {
    toastCount += 1
    failure = Failure(id: toastCount, message: message)
    toastTimer.arm(after: toastDuration) { [weak self] in self?.dismissFailure() }
  }
}
