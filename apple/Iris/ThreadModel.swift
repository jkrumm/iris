import Foundation
import IrisCore
import IrisUI
import Observation
import os

/// How a typed reply left the device: the server has the memo, the outbox keeps it for later, or nothing took it.
enum TypedReplyResult: Equatable {
  case sent(Memo)
  /// It waits in the outbox; the memo is its stand-in.
  case queued(Memo)
  /// The server has it, with no memo this build can read.
  case delivered
  case failed
}

/// One open conversation, anchored at the memo History opened: the thread with its memos, the turns they make up, the
/// pending answer of a memo still in the pipeline, and the reply bar (typed or spoken). Before the thread loads, or when
/// it cannot, the screen shows the anchor's own turns. A `memo.updated` event for the anchor or any memo of the thread
/// makes the screen call ``load()`` again; when the reply lands, the pending turn turns into the answer in place.
///
/// The server creates a thread record as the first memo's `act` turn starts, so a reply typed while the first memo is still before
/// `act` is held on this device (shown as a turn waiting for Hermes to have the first message) and sent as soon as the memo has a thread id.
@Observable
final class ThreadModel {
  /// The memo the screen was opened on, as fresh as the last load.
  private(set) var anchor: Memo
  private(set) var detail: ThreadDetail?
  /// The document, and after it the answer to the newest reply's question while the server does not hold that turn yet.
  var turns: [ConversationTurn] {
    guard let answer = asks.pendingAnswer(in: memos) else { return timeline }
    return timeline + ConversationTurn.turns(of: answer)
  }
  /// The cards of the replies' questions.
  let asks: ConversationAsks
  /// The server's turns, derived once per change of its sources (not per render).
  private var timeline: [ConversationTurn] = []
  /// How many turns (questions asked) the thread holds, for the header.
  private(set) var turnCount = 0
  /// The last load failed.
  private(set) var loadFailed = false
  /// When a load last succeeded: what the offline line dates the rows by.
  private var loadedAt: Date?
  /// Per message the server refused, its reason.
  private var refusals: [String: String] = [:]
  /// The memos whose Stop was tapped and whose turn has not ended yet.
  private(set) var stopping: Set<String> = []
  /// Counts the copies of a bubble: what the screen's haptic confirms.
  private(set) var copyCount = 0
  /// The bottom bar: the draft and the voice take.
  let replyBar: ReplyBarModel
  /// The user switched the receiver line to Hermes; a switch back clears it.
  private var choseHermes = false
  /// A toast for the last failed action. The id tells two toasts with the same words apart.
  struct Failure: Equatable, Identifiable {
    let id: Int
    let message: String
  }

  /// The toast on screen. It goes away after ``toastDuration``, or at ``dismissFailure()``, whichever comes first; a
  /// newer toast takes over and its predecessor's timer is cancelled with it.
  private(set) var failure: Failure?
  /// Told of every memo this screen creates (History lists it at once).
  @ObservationIgnored var onSent: (Memo) -> Void = { _ in }
  /// Told the unread count the server answered with when this screen set the read mark (History's rows and badge follow it).
  @ObservationIgnored var onRead: (_ threadID: String, _ unread: Int) -> Void = { _, _ in }

  /// The conversation's memos as the screen's reload counts them.
  private(set) var revisions: ConversationRevisions
  /// Memos sent from this screen that the loaded thread does not hold: those sent before it loaded, and the stand-ins of
  /// messages still in the outbox.
  private var sentMemos: [Memo] = []
  /// Where the reply bar's draft is kept, and the server it is kept for (read as the screen opens).
  @ObservationIgnored private let drafts: DraftStore?
  @ObservationIgnored private let draftServer: String?
  /// The tools and reply text of the memos still in `act`. Display only: never logged or stored.
  @ObservationIgnored private var live = LiveTurns()

  private let client: any APIClient
  private let now: () -> Date
  /// `nil` where the screen reads no queue.
  private let outbox: (any ReplyOutbox)?
  private let pasteboard: any Pasteboard
  private let sendText:
    (_ text: String, _ threadID: String, _ preset: String?, _ to: MemoReceiver?) async -> TypedReplyResult
  /// The send of a reply with pictures (the text may be empty); `nil` where the screen takes none.
  private let sendPictures:
    ((_ text: String, _ threadID: String, _ preset: String?, _ pictures: [PreparedPicture]) async -> TypedReplyResult)?
  /// The presets of the connected server; `nil` leaves the reply bar without a chip.
  @ObservationIgnored private let presets: PresetStore?
  private let toastDuration: Duration
  private let heldReplies: HeldReplyQueue
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "thread")
  /// Where the posts' chats are marked read; `nil` marks nothing there.
  private let factory: FactorySends?
  private let sleep: @Sendable (Duration) async throws -> Void
  /// Bumped by every fetch and every local change; a fetch that is no longer the latest drops its answer.
  private var generation = 0
  private var toastCount = 0
  private var isRetrying = false
  private let toastTimer: ExpiryTimer

  init(
    memo: Memo, client: any APIClient, voice: any VoiceReplyCapture,
    sendText:
      @escaping (_ text: String, _ threadID: String, _ preset: String?, _ to: MemoReceiver?) async -> TypedReplyResult,
    presets: PresetStore? = nil,
    now: @escaping () -> Date = { Date() }, toastDuration: Duration = .seconds(4),
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    heldReplies: HeldReplyQueue? = nil, askAnswers: any PendingAskAnswerStore = InMemoryPendingAskAnswerStore(),
    sendPictures:
      (
        (_ text: String, _ threadID: String, _ preset: String?, _ pictures: [PreparedPicture]) async -> TypedReplyResult
      )? =
      nil, factory: FactorySends? = nil, drafts: DraftStore? = nil, serverKey: String? = nil,
    pasteboard: any Pasteboard = SystemPasteboard(), outbox: (any ReplyOutbox)? = nil
  ) {
    self.outbox = outbox
    self.now = now
    self.pasteboard = pasteboard
    self.drafts = drafts
    draftServer = serverKey
    self.factory = factory
    self.sleep = sleep
    self.sendPictures = sendPictures
    anchor = memo
    revisions = ConversationRevisions(anchor: memo.id)
    asks = ConversationAsks(api: client, store: askAnswers, now: { Date() })
    self.client = client
    self.sendText = sendText
    self.presets = presets
    self.toastDuration = toastDuration
    self.heldReplies =
      heldReplies
      ?? HeldReplyQueue(
        client: client, sendReply: { reply, threadID in await sendText(reply.text, threadID, reply.preset, nil) },
        sleep: sleep)
    toastTimer = ExpiryTimer(sleep: sleep)
    replyBar = ReplyBarModel(voice: voice, now: now, sleep: sleep)
    replyBar.onNotice = { [weak self] notice in self?.show(notice) }
    replyBar.onKept = { [weak self] take, refusal in self?.kept(take, refusal: refusal) }
    replyBar.onHeldSent = { [weak self] memo in
      self?.didSend(memo)
      self?.onSent(memo)
    }
    keepDraft()
    reclaimHeld()
    rebuild()
  }

  /// Copy on a bubble.
  func copy(_ text: String) {
    pasteboard.copy(text)
    copyCount += 1
  }

  /// The draft is the conversation's: its thread's once it has one, before that its first memo's.
  private func keepDraft() {
    guard let drafts else { return }
    let ids = (threadID.map { [$0] } ?? []) + memoIDs + [anchor.id]
    replyBar.keepDraft(in: drafts, server: draftServer, places: ids.map(DraftStore.Place.conversation))
  }

  /// The screen (re)appears: what the queue holds for the conversation shows here. Also on a reappear of a screen whose model lives
  /// on (a full-screen cover such as the diagram zoom ends the presenter's appearance and hands the reply over).
  func reclaimHeld() {
    heldReplies.open(anchorID: anchor.id, by: self) { [weak self] in self?.heldReplySettled($0) }
    if let preset = heldReplies.pending(anchorID: anchor.id).last(where: { $0.preset != nil })?.preset,
      replyBar.chosenPreset == nil
    {
      replyBar.chosenPreset = preset
    }
    if showFailedReply() {
      showFailure(
        String(
          localized: "A reply you wrote earlier could not be sent. It is back in the field.",
          comment: "Toast when a reply handed over by a closed screen found no conversation to go to"))
    }
    // Without a thread the anchor may be older than the server's: the load that follows says whether the field can send.
    if threadID != nil { dropFailedReply() }
    rebuild()
  }

  /// The screen goes away: the queue follows a reply still held for the first memo's thread.
  func handOver() {
    heldReplies.close(anchorID: anchor.id, by: self)
  }

  /// The replies that could not be sent stand in the field, once: the kept draft may hold them from an earlier opening. `false`:
  /// there is none.
  @discardableResult
  private func showFailedReply() -> Bool {
    let failed = heldReplies.failed(anchorID: anchor.id, threadID: threadID)
    if replyBar.chosenPreset == nil { replyBar.chosenPreset = failed.last { $0.preset != nil }?.preset }
    let missing = failed.map(\.text).filter { !isInField($0) }
    if !missing.isEmpty { replyBar.restoreDraft(missing.joined(separator: "\n")) }
    return !failed.isEmpty
  }

  /// The field holds `text` as lines of its own, the way `restoreDraft` puts it there.
  private func isInField(_ text: String) -> Bool {
    "\n\(replyBar.draft)\n".contains("\n\(text)\n")
  }

  /// The field can send what could not be sent, so the queue lets go of it: the draft store keeps it from now on. While the field
  /// is off (the first memo ended without a thread) the queue keeps it, and with it the mark in History.
  private func dropFailedReply() {
    guard showFailedReply() else { return }
    drafts?.flush()
    heldReplies.drop(failed: heldReplies.failed(anchorID: anchor.id, threadID: threadID))
  }

  private func heldReplySettled(_ result: TypedReplyResult) {
    switch result {
    case .sent(let memo): didSend(memo)
    case .queued(let memo):
      didSend(memo)
      show(.queued)
    case .delivered: break
    case .failed:
      dropFailedReply()
      showFailure(Self.couldNotSend)
    }
    rebuild()
  }

  /// The navigation title: Hermes' headline of the first turn, and "New chat" until that turn has one. A finished conversation
  /// that never got one keeps the thread's own title, as does one an agent's post opened.
  var title: String {
    if detail == nil, let title = anchor.conversation?.title { return title }
    let first = memos.first ?? anchor
    if let headline = first.summary?.headline { return headline }
    if first.from == nil, !first.state.isTerminal {
      return String(localized: "New chat", comment: "Title of a conversation before its first answer has a headline")
    }
    return detail?.thread.title ?? anchor.rowHeadline
  }

  /// The thread is here with its unread count, or there is none to wait for.
  var isLoaded: Bool { detail != nil || threadID == nil }

  /// The posts of this conversation after the read mark, as of the last load.
  var unread: Int { detail?.thread.unread ?? 0 }

  /// Per chat the posts came from, the message reading this conversation marks there.
  var chatReadMarks: [Int: Int] { memos.chatReadMarks }

  /// The screen shows the conversation: once it has for `delay`, its posts count as read, here and in their chats. Cancelled before
  /// that, nothing happens.
  func read(after delay: Duration) async {
    guard (try? await sleep(delay)) != nil else { return }
    let marks = chatReadMarks
    await markRead()
    await factory?.markRead(marks)
  }

  /// The conversation has been on screen long enough: the read mark moves for every device. A failure leaves the posts unread, so the
  /// next appearance tries again.
  func markRead() async {
    guard let id = threadID, unread > 0 else { return }
    do {
      let thread = try await client.markThreadRead(id: id)
      guard !Task.isCancelled else { return }
      detail?.thread.unread = thread.unread
      onRead(id, thread.unread)
    } catch is CancellationError {
      return
    } catch {
      logger.error("read mark failed: \(String(describing: error), privacy: .public)")
    }
  }

  var memoIDs: [String] { detail?.memos.map(\.id) ?? [anchor.id] }
  var threadID: String? { detail?.thread.id ?? anchor.threadId }
  /// The first memo is still on its way to `act`: a reply typed now is held.
  private var anchorIsRunning: Bool { !anchor.state.isResultReady }
  /// A reply can be typed once the conversation has a thread, or will get one as the first turn starts.
  var canType: Bool { !anchor.isDeleted && (threadID != nil || anchorIsRunning) }
  var canRecordVoice: Bool { replyBar.isVoiceAvailable && threadID != nil }
  /// Pictures need the conversation's thread to go into (a reply held until then carries text only) and a send for them.
  var canAttach: Bool { sendPictures != nil && canType && threadID != nil }

  private func rebuild() {
    let entries =
      if let detail {
        // Stand-ins stay behind what the server holds.
        ConversationTimeline.entries(of: sentMemos.reduce(detail) { $0.appending(sent: $1) ?? $0 })
      } else {
        ([anchor] + sentMemos).flatMap { ConversationTimeline.entries(of: $0) }
      }
    var next = LiveConversation.turns(of: Self.withRecordings(entries), live: &live)
    turnCount = next.count { if case .user = $0.content { true } else { false } }
    next = delivering(next)
    // A held reply on its way out is already a stand-in.
    let held = heldReplies.pending(anchorID: anchor.id).filter { memo(id: $0.id.wireID) == nil }.map(\.text)
    if !held.isEmpty {
      next.append(
        ConversationTurn(id: "held.user", memoID: nil, date: nil, content: .user(held.joined(separator: "\n"))))
      next.append(
        ConversationTurn(
          id: "held.pending", memoID: nil, date: nil,
          content: .pending(
            StepProgress(completed: 0, total: 0),
            caption: String(
              localized: "Sends once Hermes has the first message", comment: "Pending turn of a held reply"))))
    }
    if next != timeline { timeline = next }
    // A turn that ended can run again (retry), with a Stop of its own.
    let ended = stopping.filter { memo(id: $0)?.state.isResultReady == true }
    if !ended.isEmpty { stopping.subtract(ended) }
  }

  /// A recording is in the conversation as sent before its transcript exists: a message that names it, under the id the transcript then takes.
  private static func withRecordings(_ entries: [ConversationEntry]) -> [ConversationEntry] {
    var said = Set(entries.compactMap { if case .user = $0.kind { $0.memo.id } else { nil } })
    return entries.flatMap { entry -> [ConversationEntry] in
      let memo = entry.memo
      guard !memo.isTyped, memo.from == nil, memo.mode == .hermes, said.insert(memo.id).inserted else { return [entry] }
      let text = String(localized: "Voice message", comment: "A recording in a conversation before its transcript")
      return [
        ConversationEntry(id: "\(memo.id).user", memo: memo, date: memo.createdAt, kind: .user(text)), entry,
      ]
    }
  }

  /// A message the server does not have says so itself and has no answer on its way yet. A pending answer that waits says
  /// why: an earlier reply is still being written (the server runs one turn of a conversation at a time).
  private func delivering(_ turns: [ConversationTurn]) -> [ConversationTurn] {
    var busy = false
    var queued: Set<String> = []
    for memo in memos where memo.from == nil && !memo.isDeleted && !memo.isOutgoing {
      if busy { queued.insert(memo.id) }
      if !memo.state.isResultReady, memo.replyText == nil { busy = true }
    }
    return turns.compactMap { turn in
      guard let id = turn.memoID else { return turn }
      let delivery: ConversationTurn.Delivery? =
        refusals[id].map { .notSent($0) } ?? (memo(id: id)?.isOutgoing == true ? .waiting : nil)
      switch turn.content {
      case .user:
        var sent = turn
        sent.delivery = delivery
        return sent
      case .pending where delivery != nil:
        return nil
      case .pending(let progress, _) where queued.contains(id):
        let caption = String(
          localized: "Waiting for the current reply", comment: "Pending answer of a message sent while a reply runs")
        return ConversationTurn(
          id: turn.id, memoID: turn.memoID, date: turn.date, content: .pending(progress, caption: caption))
      default:
        return turn
      }
    }
  }

  /// The memos of the conversation the server has (the anchor may still be a stand-in), oldest first: the Details sheet steps
  /// through them.
  var memos: [Memo] { detail?.memos ?? ([anchor] + sentMemos.filter { !$0.isOutgoing }) }

  /// The memo of a turn: the loaded thread's version, else the anchor or one sent from here.
  func memo(id: String) -> Memo? {
    if let found = detail?.memos.first(where: { $0.id == id }) { return found }
    return ([anchor] + sentMemos).first { $0.id == id }
  }

  // MARK: Handoff

  /// The conversation as the other device can open it; nil while the server does not have its memo (it waits in the outbox).
  var handoff: ConversationActivity? {
    guard let draftServer, memo(id: anchor.id)?.isOutgoing != true else { return nil }
    return ConversationActivity(memoID: anchor.id, serverKey: draftServer)
  }

  // MARK: Outbox

  /// Reads the thread's messages that are still in the outbox: one that appeared shows, a refused one says so, one that
  /// left the queue becomes its memo or, when it was discarded, goes.
  func syncOutbox() async {
    guard let outbox, let threadID else { return }
    // A queue that cannot be read says nothing about what is in it: the screen keeps what it shows.
    guard let waiting = await outbox.waitingReplies(threadID: threadID) else { return }
    let gone = sentMemos.filter { memo in memo.isOutgoing && !waiting.contains { $0.memo.id == memo.id } }
    var departures: [(id: String, departure: ReplyDeparture)] = []
    for memo in gone { departures.append((memo.id, await outbox.departure(of: memo.id))) }
    for reply in waiting {
      refusals[reply.memo.id] = reply.refusal
      if memo(id: reply.memo.id) == nil {
        sentMemos.append(reply.memo)
        revisions.join([reply.memo.id], at: [:])
      }
    }
    for (id, departure) in departures {
      switch departure {
      case .sent(let memo):
        refusals[id] = nil
        if let index = sentMemos.firstIndex(where: { $0.id == id }) { sentMemos[index] = memo }
      case .discarded:
        refusals[id] = nil
        sentMemos.removeAll { $0.id == id }
      case .unknown:
        break
      }
    }
    rebuild()
  }

  /// Follows the outbox while the screen is up.
  func followOutbox() async {
    guard let outbox else { return }
    for await _ in await outbox.changes() { await syncOutbox() }
  }

  /// The Retry under a message that was not sent.
  func resend(memoID: String) async {
    refusals[memoID] = nil
    rebuild()
    await outbox?.retry(id: memoID)
    await syncOutbox()
  }

  /// A take the outbox keeps shows as a message at once.
  private func kept(_ take: OutboxedTake, refusal: String?) {
    guard let id = UUID(uuidString: take.memoID) else { return }
    let standIn = Memo.outgoingTake(id, startedAt: take.startedAt)
    refusals[standIn.id] = refusal
    didSend(standIn)
    rebuild()
  }

  /// The line under a conversation whose last load failed.
  var loadNotice: String? {
    guard loadFailed else { return nil }
    guard detail != nil, let loadedAt else {
      return String(localized: "Could not load the conversation", comment: "Thread error title")
    }
    return HistoryModel.offlineText(since: loadedAt, now: now())
  }

  // MARK: Retry

  /// Runs the failed memo's last step again from the conversation (the Retry under its failed turn); a failure is the screen's toast.
  func retry(_ memo: MemoDetailModel) async {
    guard !isRetrying, let step = memo.primaryRetryStep else { return }
    // Every tap builds a model of its own, so the model's guard cannot stop a second tap while this one runs.
    isRetrying = true
    defer { isRetrying = false }
    await memo.retry(from: step)
    if let failed = memo.failure { showFailure(failed.message) }
    await load()
  }

  // MARK: Stop

  /// Stops the running answer of `memoID`. The turn ends on the event stream; until then its button stays disabled. A 409 means
  /// there was nothing left to stop, so the conversation is read again.
  func stop(memoID: String) async {
    guard stopping.insert(memoID).inserted else { return }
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
      showFailure(String(localized: "Could not stop the answer", comment: "Toast when Stop did not reach the server"))
      return
    }
    await load()
  }

  // MARK: Loading

  /// Fetches the thread (the anchor first, when it has no thread id yet) and sends a held reply once there is a thread. A
  /// failure keeps what is on screen. `counts` are the list's event counts as this load begins (`HistoryModel.revisions`).
  func load(counts: [String: Int] = [:]) async {
    await syncOutbox()
    generation += 1
    let mine = generation
    var seeded: String?
    do {
      if threadID == nil {
        let fresh = try await client.memo(id: anchor.id)
        guard !Task.isCancelled, mine == generation else { return }
        anchor = fresh.memo
        keepDraft()
        live.seed(fresh)
        seeded = anchor.id
        if anchor.threadId == nil {
          dropHeldIfAnchorEnded()
          rebuild()
          loadFailed = false
          loadedAt = now()
          await seedLive(except: seeded)
          await asks.load(memos)
          return
        }
      }
      guard let id = threadID else { return }
      let fresh = try await client.thread(id: id)
      guard !Task.isCancelled, mine == generation else { return }
      detail = fresh
      keepDraft()
      dropFailedReply()
      revisions.join(fresh.memos.map(\.id), at: counts)
      sentMemos.removeAll { sent in fresh.memos.contains { $0.id == sent.id } }
      if let landed = fresh.memos.first(where: { $0.id == anchor.id }) { anchor = landed }
      loadFailed = false
      loadedAt = now()
      rebuild()
      await seedLive(except: seeded)
      await asks.load(memos)
    } catch is CancellationError {
      return
    } catch APIError.server(status: 404, body: _) where anchor.isOutgoing {
      // The server does not have a memo that is still in the outbox: nothing failed.
      loadFailed = false
      rebuild()
    } catch {
      guard !Task.isCancelled, mine == generation else { return }
      logger.error("thread load failed: \(String(describing: error), privacy: .public)")
      loadFailed = true
      rebuild()
    }
    await sendHeld()
  }

  // MARK: Live

  /// A live event: `ready` (every connect) forgets what was streamed, since `attempt` restarts after a server restart, and
  /// fetches the partial reply again; a delta or tool of a memo of this conversation updates its live turn.
  func apply(_ event: ServerEvent) async {
    switch event {
    case .ready:
      live.reset()
      // The load seeds the live turn of every running memo, and shows a reply that landed while the stream was down.
      await load()
      _ = await asks.handle(event)
    case .memoDelta(let delta):
      guard belongs(delta.id) else { return }
      live.apply(event)
      rebuild()
    case .memoActivity(let activity):
      guard belongs(activity.id) else { return }
      live.apply(event)
      rebuild()
    case .askUpdated:
      // Answered, here or elsewhere: the next turn exists on the server by now.
      if await asks.handle(event) { await load() }
    case .threadUpdated(let update):
      // A post landed in this conversation (or the mark moved): a post that arrives while it is open is read from the server.
      guard update.id == threadID else { return }
      if update.unread > unread { await load() }
    case .memoUpdated, .memoDone, .pinUpdated, .callUpdated:
      return
    }
  }

  private func belongs(_ memoID: String) -> Bool {
    memoIDs.contains(memoID) || sentMemos.contains { $0.id == memoID }
  }

  /// Seeds the live turn of every running memo from its detail's `partialReply`, so a screen that opens mid-turn (or after a
  /// reconnect) has a complete base for the deltas that follow. `seeded` is a memo whose detail the caller has just read.
  private func seedLive(except seeded: String?) async {
    let mine = generation
    let running = memos.filter { !$0.isOutgoing && $0.id != seeded && !$0.state.isResultReady && $0.state != .failed }
      .map(\.id)
    for id in running {
      do {
        let detail = try await client.memo(id: id)
        guard !Task.isCancelled, mine == generation else { return }
        live.seed(detail)
      } catch is CancellationError {
        return
      } catch {
        logger.error("partial reply fetch failed: \(String(describing: error), privacy: .public)")
      }
    }
    rebuild()
  }

  /// The first memo ended without a thread (it failed before its turn, or finished with none): a held reply has nowhere to go.
  private func dropHeldIfAnchorEnded() {
    guard !anchorIsRunning else {
      // Retried: a reply written now is held again.
      dropFailedReply()
      return
    }
    guard !heldReplies.pending(anchorID: anchor.id).isEmpty else { return }
    heldReplies.fail(anchorID: anchor.id)
    showFailedReply()
    showFailure(
      String(
        localized: "The first memo has no conversation yet, so the reply was not sent",
        comment: "Toast when a held reply cannot be sent because the first memo ended without a thread"))
  }

  private func sendHeld() async {
    guard let id = threadID else { return }
    await heldReplies.deliver(anchorID: anchor.id, threadID: id)
  }

  // MARK: Receiver

  private var replyTarget: ReplyTarget {
    ReplyTarget(
      offersChats: factory?.offersChats == true, latestChat: memos.latestChat,
      hasPictures: replyBar.tray.count > 0 || replyBar.tray.preparing > 0, choseHermes: choseHermes)
  }

  /// Whether the reply bar says who gets the words: a server that takes `to`, and a chat here to switch to.
  var offersReceiver: Bool { replyTarget.isOffered }

  /// Pictures go only to Hermes, so a reply that holds some cannot go to the chat.
  var canSwitchReceiver: Bool { replyTarget.canSwitch }

  /// The chat the next reply goes to; `nil` is Hermes. What the bar shows is what goes out.
  var receiverChat: MemoChat? { replyBar.voiceStartedAt == nil ? replyTarget.chat : takeChat }

  /// The receiver of the take that records, as it was when the take began: the take empties the tray, which decides it.
  private var takeChat: MemoChat?

  private var wireReceiver: MemoReceiver? { receiverChat.map { .chat($0.number) } }

  func switchReceiver() { choseHermes.toggle() }

  // MARK: Preset

  /// The presets of the server, empty for one without presets (no chip).
  var presetCatalog: PresetCatalog { presets?.catalog ?? PresetCatalog() }

  /// The preset the server runs the next reply on when it is given none: the newest live memo's (a turn still queued or running
  /// counts), else the thread's (`presetFor` in `server/src/memo/service.ts`).
  private var conversationPreset: String? {
    memos.last(where: { !$0.isDeleted })?.preset ?? detail?.thread.preset
  }

  /// The preset the next reply runs on: the pick, else the conversation's own, else the default.
  var shownPreset: ModelPreset? {
    presetCatalog.shown(chosen: replyBar.chosenPreset, conversation: conversationPreset)
  }

  /// The menu of the reply bar.
  var presetOptions: [PresetOption] {
    presetCatalog.options(chosen: replyBar.chosenPreset, conversation: conversationPreset)
  }

  /// Whether the reply bar shows its chip without being asked: the conversation runs on something other than the default.
  var showsPresetAlways: Bool { shownPreset.map { $0 != presetCatalog.defaultPreset } ?? false }

  /// Whether the shown preset is above the default, which tints the chip.
  var isPresetAboveDefault: Bool { shownPreset.map(presetCatalog.isAboveDefault) ?? false }

  func choosePreset(_ id: String) {
    replyBar.chosenPreset = id
    heldReplies.choose(preset: wirePreset, anchorID: anchor.id)
  }

  /// What a reply carries: the pick if the server still has it, else nothing (the conversation keeps its own).
  private var wirePreset: String? { presetCatalog.wireID(for: replyBar.chosenPreset) }

  // MARK: Typed reply

  /// Sends the draft: into the thread, or held while the first memo has none yet.
  func sendDraft() async {
    // swiftlint:disable:previous function_body_length - one sequence, a split for the number alone hides it
    guard canType else { return }
    let failed = heldReplies.failed(anchorID: anchor.id, threadID: threadID).filter { isInField($0.text) }
    guard let draft = replyBar.takeSend() else { return }
    // A failed reply that stood in the field goes out with this send.
    heldReplies.drop(failed: failed)
    // Pictures make it a reply of its own: it is never the answer to an open question.
    guard draft.pictures.isEmpty else {
      await sendWithPictures(draft.text, draft.pictures)
      return
    }
    let text = draft.text
    // Words for a chat are no answer to a question Hermes asked.
    if let to = wireReceiver, let id = threadID {
      await send(text, threadID: id, to: to)
      return
    }
    // While the newest reply asks something, what is typed here is its answer.
    switch await asks.answer(text, in: memos) {
    case .answered:
      replyBar.delivered(text)
      await load()
      return
    case .rejected:
      replyBar.restoreDraft(text)
      showFailure(
        asks.couldNotSave(in: memos)
          ? String(
            localized: "Could not save your answer. Try again.",
            comment: "An answer to a question was neither sent nor kept on this device")
          : String(
            localized: "The question no longer takes this answer. Your text is back in the field.",
            comment: "Toast when text typed while a question was open could not be its answer"))
      await load()
      return
    case .waiting:
      replyBar.restoreDraft(text)
      showFailure(
        String(
          localized: "Your answer is still on its way. Send this after it.",
          comment: "Toast when text is typed while the answer to a question has not reached the server yet"))
      return
    case .unreached:
      replyBar.restoreDraft(text)
      showFailure(
        String(
          localized: "The question could not be loaded. Send again to reply without answering it.",
          comment: "Toast when text is typed while the newest reply's question could not be loaded"))
      return
    case .notAnAnswer:
      break
    }
    guard let id = threadID else {
      heldReplies.hold(text, anchorID: anchor.id, preset: wirePreset)
      replyBar.delivered(text)
      // The reply is on disk: a kill must not bring its text back into the field as well.
      drafts?.flush()
      rebuild()
      return
    }
    await send(text, threadID: id)
  }

  private func sendWithPictures(_ text: String, _ pictures: [PreparedPicture]) async {
    guard let sendPictures, let id = threadID else {
      replyBar.restoreSend(text: text, pictures: pictures)
      return
    }
    switch await sendPictures(text, id, wirePreset, pictures) {
    case .sent(let memo):
      replyBar.delivered(text)
      didSend(memo)
      onSent(memo)
    case .queued(let memo):
      replyBar.delivered(text)
      didSend(memo)
      show(.queued)
    case .delivered:
      replyBar.delivered(text)
    case .failed:
      replyBar.restoreSend(text: text, pictures: pictures)
      showFailure(Self.couldNotSend)
    }
  }

  private func send(_ text: String, threadID: String, to: MemoReceiver? = nil) async {
    // A chat runs no model, so its reply carries no preset.
    switch await sendText(text, threadID, to == nil ? wirePreset : nil, to) {
    case .sent(let memo):
      replyBar.delivered(text)
      didSend(memo)
      onSent(memo)
    case .queued(let memo):
      replyBar.delivered(text)
      didSend(memo)
      show(.queued)
    case .delivered:
      replyBar.delivered(text)
    case .failed:
      replyBar.restoreDraft(text)
      showFailure(Self.couldNotSend)
    }
  }

  private static var couldNotSend: String {
    String(
      localized: "Could not send the reply. Your text is back in the field.",
      comment: "Toast when a typed reply could not be sent")
  }

  /// A memo this device just created in the thread shows at once, before the next fetch brings the server's version. A
  /// stand-in waits beside the thread until the server holds it; it supersedes no fetch.
  func didSend(_ memo: Memo) {
    if memo.isOutgoing {
      guard self.memo(id: memo.id) == nil else { return }
      sentMemos.append(memo)
    } else {
      sentMemos.removeAll { $0.id == memo.id && $0.isOutgoing }
      if let current = detail {
        guard let next = current.appending(sent: memo) else { return }
        detail = next
      } else {
        guard !sentMemos.contains(where: { $0.id == memo.id }) else { return }
        sentMemos.append(memo)
      }
      generation += 1
    }
    revisions.join([memo.id], at: [:])
    rebuild()
  }

  // MARK: Voice

  /// Hold began. Voice needs a thread to bind the memo to, so it waits for ``threadID``.
  func beginVoice() {
    guard let threadID, replyBar.voiceStartedAt == nil else { return }
    let to = wireReceiver
    takeChat = receiverChat
    replyBar.beginVoice(
      threadID: threadID, preset: to == nil ? wirePreset : nil, to: to, receiver: takeChat?.title)
  }

  /// Hold ended; the memo the take became joins the thread and History. A reply to a chat waits on its card unless
  /// `sendsAtOnce`.
  func endVoice(cancelled: Bool, sendsAtOnce: Bool = false) async {
    guard let memo = await replyBar.endVoice(cancelled: cancelled, sendsAtOnce: sendsAtOnce) else { return }
    didSend(memo)
    onSent(memo)
  }

  // MARK: Toast

  private func show(_ notice: ReplyBarModel.Notice) {
    showFailure(words(for: notice, alone: true))
  }

  /// `alone: false` is a notice said together with others, where "it was sent" would contradict one that says it was not.
  private func words(for notice: ReplyBarModel.Notice, alone: Bool) -> String {
    switch notice {
    case .couldNotStartRecording:
      String(localized: "Could not start recording", comment: "Toast when a voice reply could not start")
    case .tooShort:
      String(localized: "That was too short to send", comment: "Toast after a too-short voice reply")
    case .recordingFailed:
      String(localized: "The recording failed and was not saved", comment: "Toast when the recorder failed mid-take")
    case .cutShort:
      alone
        ? RecordingWords.cutShortSent
        : String(localized: "The recording stopped early.", comment: "Toast part when the recorder gave up mid-take")
    case .pictureMissing:
      String(
        localized: "A picture could not be sent with it.", comment: "Toast when a picture did not join a voice reply")
    case .notSent(let reason):
      notSentWords(reason)
    case .voiceFailed:
      String(localized: "Could not send the voice reply", comment: "Toast when a voice reply failed")
    case .queued:
      String(
        localized: "Queued. It is sent as soon as the server answers.",
        comment: "Toast after a reply went to the outbox")
    case .several(let notices):
      notices.map { words(for: $0, alone: !notices.contains(where: Self.saysNotSent)) }.joined(separator: " ")
    }
  }

  private func notSentWords(_ reason: String) -> String {
    let reason = reason.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    return String(
      localized: "Not sent: \(reason). It waits in Settings.",
      comment: "Toast when the server refused a voice reply; the argument is its reason")
  }

  private static func saysNotSent(_ notice: ReplyBarModel.Notice) -> Bool {
    switch notice {
    case .queued, .notSent: true
    default: false
    }
  }

  func dismissFailure() {
    toastTimer.cancel()
    failure = nil
  }

  /// Shows `message` as the toast and starts its timer; the previous toast's timer is cancelled first, so it can
  /// never hide this one.
  private func showFailure(_ message: String) {
    toastCount += 1
    failure = Failure(id: toastCount, message: message)
    toastTimer.arm(after: toastDuration) { [weak self] in self?.dismissFailure() }
  }
}
