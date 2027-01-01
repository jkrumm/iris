import AppKit
import Foundation
import IrisCore
import IrisUI
import Observation
import os

/// The system pasteboard behind the detail's Copy buttons (the iOS app has `UIPasteboard`).
struct MacPasteboard: Pasteboard {
  func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}

/// One memo open in the main window's detail pane: its steps, the stats baselines the step durations are judged against, the
/// conversation of a thread memo, Copy and retry. The iOS `MemoDetailModel` also owns the recording and spoken-reply players,
/// which configure an `AVAudioSession`; on the Mac the window owns one ``MacAudioPlayer`` and the pane drives it.
@Observable
final class MacMemoDetailModel {
  enum CopyTarget: Equatable {
    case transcript, reply
  }

  /// `nil` until the memo is known: the list had it when the panel opened, else the first ``load()`` brings it.
  private(set) var detail: MemoDetail?
  /// The conversation a memo in a Hermes session belongs to (`GET /v1/threads/:id`); nil for a memo without one or while it
  /// loads. A failed read leaves the memo's own turns on screen.
  private(set) var thread: ThreadDetail?
  /// The conversation could not be read: the view says so (for a conversation of several memos) and shows the memo's own turns.
  private(set) var threadFailed = false
  /// What the conversation shows, oldest first: the loaded thread's turns, else the open memo's own (the list's copy shows at once,
  /// and a thread that cannot be read still shows the memo's turn).
  var turns: [ConversationTurn] {
    guard let answer = asks.pendingAnswer(in: conversationMemos) else { return timeline }
    return timeline + ConversationTurn.turns(of: answer)
  }
  /// The turns from the open memo on: a question asked into an older chat shows without the chat's earlier turns.
  var turnsSinceQuestion: [ConversationTurn] {
    let turns = turns
    return Array(turns[(turns.firstIndex { $0.memoID == memoID } ?? turns.startIndex)...])
  }
  /// The cards of the replies' questions.
  let asks: ConversationAsks
  private var timeline: [ConversationTurn] = []
  /// The pane lays the memo out as a chat: ``Memo/isConversation``. Once a memo has shown as one it stays one, so the chat does not
  /// turn into a document when the memo is deleted meanwhile.
  private(set) var isChat = false
  /// What streams while a turn of this conversation runs: the tools started and the reply text so far (display only, folded from
  /// `memo.delta` / `memo.activity`). A turn that has some shows as the working list, then as the streaming answer.
  @ObservationIgnored private var live = LiveTurns()
  private(set) var baselines = StepBaselines()
  private(set) var isRetrying = false
  /// The memos whose Stop was tapped and whose turn has not ended yet.
  private(set) var stopping: Set<String> = []
  private(set) var loadFailed = false
  /// The user switched the composer's receiver line to Hermes; a switch back clears it.
  var choseHermes = false
  /// The toolbar's Details popover is open. A model per memo means it closes when the selection moves.
  var isShowingDetails = false
  /// The text last copied, until the confirmation timer ends it; the button reads "Copied" meanwhile.
  private(set) var copied: CopyTarget?
  /// What the last failed action says, until the next action.
  private(set) var failure: String?
  let memoID: String
  /// The conversation's memos as the pane's reload counts them.
  private(set) var revisions: ConversationRevisions
  private var baselinesLoaded = false
  /// Bumped by every load and by a retry's answer. A response that finds it changed belongs to a request that was
  /// superseded (an event-triggered load that a retry's load overtook, or the other way round) and is dropped.
  private var generation = 0
  private var copyCount = 0
  private var copiedTimer: Task<Void, Never>?
  private let client: any APIClient
  private let pasteboard: any Pasteboard
  private let copiedDuration: Duration
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "detail")

  init(
    memoID: String, memo: Memo? = nil, client: any APIClient, pasteboard: any Pasteboard,
    copiedDuration: Duration = .seconds(1.5), askAnswers: any PendingAskAnswerStore = InMemoryPendingAskAnswerStore()
  ) {
    asks = ConversationAsks(api: client, store: askAnswers, now: { Date() })
    self.memoID = memoID
    revisions = ConversationRevisions(anchor: memoID)
    detail = memo.map { MemoDetail(memo: $0, steps: []) }
    self.client = client
    self.pasteboard = pasteboard
    self.copiedDuration = copiedDuration
    refreshConversation()
  }

  var memo: Memo? { detail?.memo }

  /// A memo of the open conversation (the loaded thread's, else the open memo itself): what an answer's player speaks.
  func memo(id: String) -> Memo? {
    if let found = thread?.memos.first(where: { $0.id == id }) { return found }
    return memo?.id == id ? memo : nil
  }

  /// The open memo continues a conversation another memo started (a reply, not a first question).
  var continuesThread: Bool { memo?.continuesThread ?? false }

  /// The recordings of the transcript the open memo belongs to, oldest first; the memo alone while it has no thread.
  var parts: [Memo] { memo.map { TranscriptText.parts(of: $0, in: thread) } ?? [] }

  /// What Copy can put on the pasteboard for the open memo, transcript first: the toolbar is a plain button for one, a menu for two.
  var copyTargets: [CopyTarget] {
    guard let memo else { return [] }
    var targets: [CopyTarget] = []
    if memo.transcript != nil { targets.append(.transcript) }
    if memo.replyText != nil { targets.append(.reply) }
    return targets
  }

  /// Every part's words, joined in order: what Copy transcript copies.
  var wholeTranscript: String? { TranscriptText.whole(of: parts) }

  /// The thread a Continue recording take belongs to; nil while the memo has no transcript to continue.
  var continuationTarget: String? { memo.flatMap { TranscriptText.continuationTarget(of: $0, in: thread) } }

  /// The composer's thread (and the one the global key continues): only a Hermes memo that has a session can be replied to. A
  /// transcript's memos have a thread too, but the server refuses a Hermes memo in it.
  var replyThreadID: String? {
    guard let memo, !memo.isDeleted, memo.mode == .hermes else { return nil }
    return memo.threadId
  }

  private func refreshConversation() {
    guard let memo else {
      timeline = []
      return
    }
    if memo.isConversation { isChat = true }
    let entries = thread.map { ConversationTimeline.entries(of: $0) } ?? ConversationTimeline.entries(of: memo)
    let next = LiveConversation.turns(of: entries, live: &live)
    if next != timeline { timeline = next }
    // A turn that ended can run again (retry), with a Stop of its own.
    let ended = stopping.filter { self.memo(id: $0)?.state.isResultReady == true }
    if !ended.isEmpty { stopping.subtract(ended) }
  }

  /// The conversation's memos, oldest first: the loaded thread's, else the open memo alone.
  private var conversationMemos: [Memo] { thread?.memos ?? (memo.map { [$0] } ?? []) }

  /// Per chat the posts came from, the message reading this conversation marks there.
  var chatReadMarks: [Int: Int] { conversationMemos.chatReadMarks }

  /// The chat of the newest turn that came from or went to one.
  var latestChat: MemoChat? { conversationMemos.latestChat }

  // MARK: Questions

  /// Text from the composer answers the newest reply's open question, when there is one.
  func answer(_ text: String) async -> ReplyBarAnswer {
    failure = nil
    let outcome = await asks.answer(text, in: conversationMemos)
    switch outcome {
    case .answered: await load()
    case .rejected:
      failure =
        asks.couldNotSave(in: conversationMemos)
        ? String(
          localized: "Could not save your answer. Try again.",
          comment: "An answer to a question was neither sent nor kept on this Mac")
        : String(
          localized: "The question no longer takes this answer. Your text is back in the field.",
          comment: "Detail: text typed while a question was open could not be its answer")
      await load()
    case .waiting:
      failure = String(
        localized: "Your answer is still on its way. Send this after it.",
        comment: "Detail: text typed while the answer to a question has not reached the server yet")
    case .unreached:
      failure = String(
        localized: "The question could not be loaded. Send again to reply without answering it.",
        comment: "Detail: text typed while the newest reply's question could not be loaded")
    case .notAnAnswer: break
    }
    return outcome
  }

  // MARK: Live

  /// A live event of the event stream. `ready` (every connect) forgets what was streamed, since `attempt` restarts after a server
  /// restart, and fetches the partial reply again as the base; a delta or tool of a memo of this conversation updates its turn.
  func apply(_ event: ServerEvent) async {
    switch event {
    case .ready:
      live.reset()
      refreshConversation()
      await seedLive()
      _ = await asks.handle(event)
    case .memoDelta(let delta):
      guard belongs(delta.id) else { return }
      live.apply(event)
      refreshConversation()
    case .memoActivity(let activity):
      guard belongs(activity.id) else { return }
      live.apply(event)
      refreshConversation()
    case .askUpdated:
      if await asks.handle(event) { await load() }
    case .threadUpdated(let update):
      // A post landed in this conversation: it is read from the server.
      guard let current = thread, update.id == current.thread.id, update.unread > current.thread.unread else { return }
      await load()
    case .memoUpdated, .memoDone, .pinUpdated, .callUpdated:
      return
    }
  }

  private func belongs(_ id: String) -> Bool {
    memoID == id || (thread?.memos.contains { $0.id == id } ?? false)
  }

  /// Seeds the live turn of every running memo from its detail's `partialReply`, so a pane that opens mid-turn (or after a
  /// reconnect) has a complete base for the deltas that follow. `seeded` is a memo whose detail the caller has just read.
  func seedLive(except seeded: String? = nil) async {
    let current = generation
    let memos = thread?.memos ?? (memo.map { [$0] } ?? [])
    for running in memos where running.id != seeded && !running.state.isResultReady && running.state != .failed {
      do {
        let detail = try await client.memo(id: running.id)
        guard !Task.isCancelled, current == generation else { return }
        live.seed(detail)
      } catch is CancellationError {
        return
      } catch {
        logger.error("partial reply fetch failed: \(String(describing: error), privacy: .public)")
      }
    }
    refreshConversation()
  }

  /// The conversation is here with its unread count, or there is none to wait for.
  var isLoaded: Bool { thread != nil || (detail != nil && (detail?.memo.threadId == nil || threadFailed)) }

  /// The posts after the read mark, as of the last load.
  var unread: Int { thread?.thread.unread ?? 0 }

  /// The read mark was set: the conversation holds nothing unread.
  func didRead() {
    thread?.thread.unread = 0
  }

  /// A memo this Mac just created in the open conversation shows at once, as a user turn with its pending answer, before the next
  /// load brings the server's version.
  func didSend(_ memo: Memo) {
    guard let current = thread, let next = current.appending(sent: memo) else { return }
    generation += 1
    thread = next
    revisions.join([memo.id], at: [:])
    refreshConversation()
  }

  /// Puts one turn's text on the pasteboard (an answer as plain text).
  func copyTurn(_ text: String) {
    pasteboard.copy(text)
  }

  // MARK: Waterfall

  func rows(now: Date) -> [StepWaterfallRow] {
    detail.map { WaterfallBuilder.rows(for: $0, baselines: baselines, now: now) } ?? []
  }

  /// The footer of the waterfall: the run's wall-clock time and summed cost.
  func totalValue(now: Date) -> String? { detail.flatMap { WaterfallBuilder.totalValue(for: $0, now: now) } }

  // MARK: Loading

  /// Fetches the memo with its steps, and the stats baselines the first time. A failure keeps what is on screen. `counts` are the
  /// list's event counts as this load begins (`HistoryModel.revisions`).
  func load(counts: [String: Int] = [:]) async {
    generation += 1
    let current = generation
    do {
      let fresh = try await client.memo(id: memoID)
      guard !Task.isCancelled, current == generation else { return }
      detail = fresh
      loadFailed = false
      live.seed(fresh)
      refreshConversation()
      await loadThread(of: fresh.memo, generation: current)
      revisions.join(thread?.memos.map(\.id) ?? [], at: counts)
      // Again: after a retry the thread on screen still had the failed memo, which drops a live turn.
      if current == generation { live.seed(fresh) }
      refreshConversation()
      await seedLive(except: memoID)
      await asks.load(conversationMemos)
    } catch is CancellationError {
      return
    } catch {
      guard current == generation else { return }
      logger.error("detail load failed: \(String(describing: error), privacy: .public)")
      loadFailed = true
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

  private func loadThread(of memo: Memo, generation current: Int) async {
    guard !memo.isDeleted, let threadId = memo.threadId else {
      thread = nil
      threadFailed = false
      return
    }
    do {
      let fresh = try await client.thread(id: threadId)
      guard !Task.isCancelled, current == generation else { return }
      thread = fresh
      threadFailed = false
    } catch is CancellationError {
      return
    } catch {
      guard current == generation else { return }
      // A conversation already on screen stays; only a thread that never loaded is reported.
      if thread == nil { threadFailed = true }
      logger.error("thread load failed: \(String(describing: error), privacy: .public)")
    }
  }

  // MARK: Stop

  /// Stops the running answer of `memoID`. The turn ends on the event stream; until then its button stays disabled. A 409 means
  /// there was nothing left to stop, so the conversation is read again.
  func stop(memoID: String) async {
    guard stopping.insert(memoID).inserted else { return }
    failure = nil
    do {
      _ = try await client.stopMemo(id: memoID)
    } catch APIError.server(status: 409, body: _) {
      stopping.remove(memoID)
    } catch is CancellationError {
      stopping.remove(memoID)
      return
    } catch {
      stopping.remove(memoID)
      logger.error("stop failed: \(String(describing: error), privacy: .public)")
      failure = String(localized: "Could not stop the answer", comment: "Detail: Stop did not reach the server")
      return
    }
    await load()
  }

  // MARK: Copy

  /// Puts the transcript or the reply on the pasteboard as plain text.
  func copy(_ target: CopyTarget) {
    let text =
      switch target {
      case .transcript: wholeTranscript
      case .reply: memo?.plainReply
      }
    guard let text else { return }
    pasteboard.copy(text)
    copiedTimer?.cancel()
    copied = target
    copyCount += 1
    let count = copyCount
    let duration = copiedDuration
    copiedTimer = Task { [weak self] in
      guard (try? await Task.sleep(for: duration)) != nil, self?.copyCount == count else { return }
      self?.copied = nil
    }
  }

  // MARK: Retry

  /// The steps a retry can restart from; empty when the server would refuse any.
  var retrySteps: [MemoStep] { detail.map { PipelineSteps.retryable(for: $0) } ?? [] }

  func retry(from step: MemoStep) async {
    guard retrySteps.contains(step), !isRetrying else { return }
    isRetrying = true
    failure = nil
    defer { isRetrying = false }
    do {
      let retried = try await client.retryMemo(id: memoID, request: RetryMemoRequest(from: step))
      // The retried memo is newer than any load that is still on the wire.
      generation += 1
      detail?.memo = retried
      refreshConversation()
      await load()
    } catch is CancellationError {
      return
    } catch {
      logger.error("retry failed: \(String(describing: error), privacy: .public)")
      failure = String(localized: "Could not retry the memo", comment: "Detail: a retry failed")
    }
  }
}
