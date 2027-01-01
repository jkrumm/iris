import Foundation
import IrisCapture
import IrisCore
import os

/// What the user sees of a submission: the server has the memo, it waits in the outbox, or it was refused.
enum SendOutcome: Equatable, Sendable {
  case sent(Memo)
  case queued
  /// The server has it, but this build cannot read its answer (``APIError/unreadableMemo(_:)``): sent, with no memo to show.
  case delivered
  /// The outbox could not be opened, so nothing was taken: the caller keeps the text and says so.
  case refused
  /// The server refused it for good (a 4xx a retry cannot change): it will never be sent as it is. The item is not kept, the
  /// caller keeps the text and shows the reason.
  case stalled(reason: String)
}

/// A typed memo handed to the outbox.
struct TextSubmission: Sendable, Equatable {
  var id: MemoID
  var mode: MemoMode
  var text: String
  var threadId: String?
  var startedAt: Date
  /// The model preset the memo asks for; `nil` leaves it to the server.
  var preset: String? = nil
  /// A factory chat instead of Hermes.
  var to: MemoReceiver? = nil
  /// The pictures that go with the text (at most six); the memo is created once every one is uploaded. The text may be empty then.
  var pictures: [PreparedPicture] = []
}

/// The memos the outbox created on the server, newest last, so a screen that waited for a send can show the memo and
/// History can list it. Bounded: only the recent ones are ever asked for.
actor CreatedMemoLog {
  private static let limit = 64
  private var memos: [String: Memo] = [:]
  private var order: [String] = []
  private var unreadable: Set<String> = []
  private var onCreatedOn: (@Sendable (Memo, String?) -> Void)?
  private var onForgotten: (@Sendable (String) -> Void)?
  private var onSettled: (@Sendable (String) -> Void)?

  init() {}

  /// Called for every memo the outbox created, with the server it was created on (``OutboxItem/serverKey``), so a consumer that has
  /// moved to another server by the time it acts on the event can drop it. `nil`: the item was bound to no server.
  func setServerHandler(_ handler: (@Sendable (Memo, String?) -> Void)?) {
    onCreatedOn = handler
  }

  func setForgottenHandler(_ handler: (@Sendable (String) -> Void)?) {
    onForgotten = handler
  }

  /// Called when the server `DELETE` of a discarded memo is over (done, or given up by the user): History no longer needs
  /// to hide it, the server's list decides from here on.
  func setSettledHandler(_ handler: (@Sendable (String) -> Void)?) {
    onSettled = handler
  }

  func record(_ memo: Memo, serverKey: String? = nil) {
    if memos[memo.id] == nil { order.append(memo.id) }
    memos[memo.id] = memo
    while order.count > Self.limit { memos[order.removeFirst()] = nil }
    onCreatedOn?(memo, serverKey)
  }

  func memo(id: String) -> Memo? { memos[id] }

  /// The server answered for the memo with something that does not decode: there is no memo to list, only that it arrived.
  func recordUnreadable(_ id: String) { unreadable.insert(id) }

  func isUnreadable(id: String) -> Bool { unreadable.contains(id) }

  /// The memo was discarded (a cancelled take; the server deletes it): it is no longer a created memo anyone should wait
  /// for, and the handler lets History drop it. Repeatable.
  func forget(_ id: String) {
    memos[id] = nil
    order.removeAll { $0 == id }
    onForgotten?(id)
  }

  /// The discard's server `DELETE` settled: the memo is gone from the server (or the user stopped trying), so History
  /// stops hiding it. Repeatable.
  func settle(_ id: String) {
    memos[id] = nil
    order.removeAll { $0 == id }
    onSettled?(id)
  }
}

/// A message of a conversation that is still in the outbox, as the conversation shows it.
struct WaitingReply: Equatable, Sendable {
  /// The stand-in for its memo.
  var memo: Memo
  /// Why the server refused it; `nil` while it is on its way.
  var refusal: String?
}

/// What became of a message the outbox no longer holds.
enum ReplyDeparture: Equatable, Sendable {
  case sent(Memo)
  case discarded
  /// Neither is known: the message stays on screen until the server's thread holds it.
  case unknown
}

/// The part of the outbox an open conversation reads.
protocol ReplyOutbox: Sendable {
  /// The messages for the thread that are still in the outbox, oldest first; `nil` when the queue cannot be opened, which is
  /// not "none".
  func waitingReplies(threadID: String) async -> [WaitingReply]?
  func departure(of memoID: String) async -> ReplyDeparture
  func changes() async -> AsyncStream<Void>
  func retry(id: String) async
}

/// The app's one door to the outbox: whole memos and messages go in, Settings reads the queue out. The outbox itself (and
/// the capture session around it) is built on first use by `CaptureStack`.
nonisolated final class OutboxService: QueuedItemSource, ReplyOutbox {
  /// How long a screen waits for the first attempt before it settles for "queued"; the item is sent either way.
  static let firstAttemptWindow: Duration = .seconds(6)

  private let stack: CaptureStack
  let created: CreatedMemoLog
  private let now: @Sendable () -> Date
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "outbox")

  init(stack: CaptureStack, created: CreatedMemoLog, now: @escaping @Sendable () -> Date = { Date() }) {
    self.stack = stack
    self.created = created
    self.now = now
  }

  /// Queues the text and tries to send it at once. `.sent` carries the memo when the server answered inside
  /// `window`; `.queued` means it waits in the outbox (offline, a slow server, a failed attempt) and goes out by itself.
  /// Handing over the same submission twice is one memo.
  func submitText(_ submission: TextSubmission, window: Duration = firstAttemptWindow) async -> SendOutcome {
    guard let outbox = try? await stack.outbox() else { return .refused }
    let changes = await outbox.changes()
    let text = submission.text
    var images: [OutboxImage] = []
    for (index, picture) in submission.pictures.enumerated() {
      guard let file = await stack.writePicture(picture, memoID: submission.id) else {
        await removeFiles(of: images)
        return .refused
      }
      images.append(OutboxImage(memoID: submission.id, index: index, fileURL: file.url, byteCount: file.byteCount))
    }
    let item = OutboxItem(
      memoID: submission.id, kind: .text(text), mode: submission.mode.rawValue, threadID: submission.threadId,
      startedAt: submission.startedAt, queuedAt: now(),
      title: text.isEmpty ? Self.picturesTitle(images.count) : String(text.prefix(80)), preset: submission.preset,
      to: submission.to?.outbox)
    do {
      try await outbox.enqueueItem(item, images: images)
    } catch {
      // The queue could not be written: nothing is held that a kill would lose, and the caller keeps the text and the pictures.
      logger.error("item not queued: \(String(describing: error), privacy: .public)")
      await removeFiles(of: images)
      return .refused
    }
    let outcome = await outcome(of: submission.id, outbox: outbox, changes: changes, window: window)
    if case .stalled = outcome {
      // The caller keeps the text and shows the reason: an item that can never be sent must not stay behind and go out as a
      // second copy of whatever the user sends next.
      await outbox.discard(submission.id)
    }
    return outcome
  }

  /// The queue row of a memo of pictures alone.
  static func picturesTitle(_ count: Int) -> String {
    String(localized: "\(count) pictures", comment: "Outbox row of a memo that holds pictures and no text")
  }

  private func removeFiles(of images: [OutboxImage]) async {
    for image in images { try? FileManager.default.removeItem(at: image.fileURL) }
  }

  /// Gives a picture to the take `memoID` that is being recorded: it goes up at once, and the take's `complete` waits for it.
  /// `nil` when the queue is closed or the take no longer takes pictures.
  func attach(_ picture: PreparedPicture, toTake memoID: MemoID) async -> SegmentKey? {
    guard let outbox = try? await stack.outbox(), let file = await stack.writePicture(picture, memoID: memoID) else {
      return nil
    }
    guard let image = await outbox.addImage(memoID: memoID, fileURL: file.url, byteCount: file.byteCount) else {
      try? FileManager.default.removeItem(at: file.url)
      return nil
    }
    return image.key
  }

  /// Takes a picture back off a take (the user removed it).
  func detach(_ key: SegmentKey) async {
    await (try? await stack.outbox())?.removeImage(key)
  }

  /// The outcome of a memo that is already in the outbox (a take that just stopped): `.sent` once the server has it.
  func awaitCreated(_ memoID: MemoID, window: Duration = firstAttemptWindow) async -> SendOutcome {
    guard let outbox = try? await stack.outbox() else { return .queued }
    let changes = await outbox.changes()
    return await outcome(of: memoID, outbox: outbox, changes: changes, window: window)
  }

  /// Sends what is waiting out a backoff now, and opens the queue if it is not open yet. The app calls it at launch,
  /// when the connection settings change, when it comes to the foreground and on each `ready` of the event stream: the moments the network may be back, so a
  /// transfer does not wait out the rest of a five-minute delay. What the server refused stays stalled until the user
  /// retries it.
  func resume() async {
    await (try? await stack.outbox())?.retryBackedOff()
  }

  /// A connection was saved: what stalled on a refused device token is tried again, and what waits out a backoff goes now.
  func connectionSaved() async {
    guard let outbox = try? await stack.outbox() else { return }
    await outbox.retryRefusedToken()
    await outbox.retryBackedOff()
  }

  // MARK: QueuedItemSource

  func queuedItems() async -> [QueuedItem] {
    guard let outbox = try? await stack.outbox() else { return [] }
    return await outbox.queue().map(QueuedItem.init)
  }

  // MARK: ReplyOutbox

  func waitingReplies(threadID: String) async -> [WaitingReply]? {
    guard let outbox = try? await stack.outbox() else { return nil }
    return await outbox.queue().compactMap { queued in
      let item = queued.item
      // A take that still records is the reply bar's, not yet a message.
      guard item.threadID == threadID, !queued.isDeletion, queued.status != .recording else { return nil }
      let memo: Memo
      switch item.kind {
      case .voice: memo = .outgoingTake(item.memoID, startedAt: item.startedAt)
      case .text(let text):
        // The row's title names a memo of pictures alone.
        memo = .outgoingText(
          item.memoID, words: text.isEmpty ? item.title : text, mode: MemoMode(rawValue: item.mode) ?? .hermes,
          threadId: threadID, preset: item.preset, startedAt: item.startedAt)
      }
      if case .failed(nil, let reason) = queued.status {
        return WaitingReply(memo: memo, refusal: reason ?? String(localized: "refused by the server"))
      }
      return WaitingReply(memo: memo)
    }
  }

  func departure(of memoID: String) async -> ReplyDeparture {
    if let memo = await created.memo(id: memoID) { return .sent(memo) }
    guard let id = UUID(uuidString: memoID), await wasDiscarded(id) else { return .unknown }
    return .discarded
  }

  func changes() async -> AsyncStream<Void> {
    guard let outbox = try? await stack.outbox() else { return AsyncStream { $0.finish() } }
    return await outbox.changes()
  }

  func retry(id: String) async {
    guard let memoID = UUID(uuidString: id) else { return }
    await (try? await stack.outbox())?.retryNow(memoID)
  }

  /// The memos whose server `DELETE` is still queued (running, waiting for a retry or stalled), by wire id. `nil` when the
  /// outbox cannot be opened: that is "unknown", never "none", and a caller must not act on it.
  func pendingDeletionIDs() async -> Set<String>? {
    guard let outbox = try? await stack.outbox() else { return nil }
    return Set(await outbox.queue().filter(\.isDeletion).map { $0.id.wireID })
  }

  func discardQueued(id: String) async -> Bool {
    guard let memoID = UUID(uuidString: id) else { return false }
    guard let outbox = try? await stack.outbox() else {
      logger.error("discard of \(id, privacy: .public) not applied, the outbox cannot be opened")
      return false
    }
    // A row the user cannot discard is refused, not silently "done": a waiting or running server `DELETE` (the discard that queued
    // it may have just returned) must not be abandoned, or the memo survives on the server.
    let row = await outbox.queue().first(where: { $0.id == memoID })
    if let row, !QueuedItem(row).offersDiscard { return false }
    // A stalled server `DELETE` has nothing to discard but the attempt itself.
    if let row, row.isDeletion {
      await outbox.abandonDeletion(memoID)
      await created.settle(memoID.wireID)
      return true
    }
    return await discard(memoID)
  }

  /// Drops the item (a cancelled take or a queue row): History stops showing its memo at once, the server deletes it.
  /// `false` (logged) when the outbox cannot be opened: nothing was dropped there, and the caller must not look done.
  @discardableResult
  func discard(_ memoID: MemoID) async -> Bool {
    // The memo is hidden only once the queue is known to open: a discard that cannot reach the outbox queues no `DELETE`,
    // and hiding the memo then would make a live one vanish from History with nothing to bring it back.
    guard let outbox = try? await stack.outbox() else {
      logger.error("discard of \(memoID.wireID, privacy: .public) not applied, the outbox cannot be opened")
      return false
    }
    await created.forget(memoID.wireID)
    await outbox.discard(memoID)
    return true
  }

  /// Whether the memo left the queue because it was discarded, not because the server has it complete.
  func wasDiscarded(_ memoID: MemoID) async -> Bool {
    guard let outbox = try? await stack.outbox() else { return false }
    return await outbox.wasDiscarded(memoID)
  }

  func isAvailable() async -> Bool {
    await stack.isAvailable()
  }

  func isUnreadable() async -> Bool {
    await stack.availability() == .unreadable
  }

  func resetOutbox() async -> OutboxResetOutcome {
    do {
      return try await stack.resetOutbox()
    } catch {
      logger.error("outbox not reset: \(String(describing: error), privacy: .public)")
      return .notReset
    }
  }

  func quarantinedFiles() async -> [URL] {
    await stack.quarantinedFiles()
  }

  func setAside() async -> SetAsideSummary {
    await stack.setAsideSummary()
  }

  func saveFailure() async -> String? {
    guard let outbox = try? await stack.outbox() else { return nil }
    return await outbox.saveFailure()
  }

  // MARK: Internals

  private func outcome(
    of memoID: MemoID, outbox: Outbox, changes: AsyncStream<Void>, window: Duration
  ) async -> SendOutcome {
    await withTaskGroup(of: SendOutcome.self) { group in
      group.addTask { await self.watch(memoID, outbox: outbox, changes: changes) }
      group.addTask {
        try? await Task.sleep(for: window)
        return .queued
      }
      let first = await group.next() ?? .queued
      group.cancelAll()
      return first
    }
  }

  /// Ends with the memo as soon as the server has created it, or `.queued` once the item failed or left the queue.
  private func watch(_ memoID: MemoID, outbox: Outbox, changes: AsyncStream<Void>) async -> SendOutcome {
    // The state right now first: a stall that happened before the watch began raises no further change.
    if let settled = await settled(memoID, outbox: outbox) { return settled }
    for await _ in changes {
      if let settled = await settled(memoID, outbox: outbox) { return settled }
    }
    return .queued
  }

  /// The outcome when the memo is settled one way or the other, `nil` while the outbox is still on it.
  private func settled(_ memoID: MemoID, outbox: Outbox) async -> SendOutcome? {
    // The queue first, then the log: the uploader records a memo before the outbox drops its row, so a row that is gone
    // means the log already has it. The other order misses a send that ends between the two reads and calls it queued.
    // A discarded take's queued `DELETE` is not the memo: it never makes the memo "on its way".
    let row = await outbox.queue().first(where: { $0.id == memoID && !$0.isDeletion })
    if let memo = await created.memo(id: memoID.wireID) { return .sent(memo) }
    if await created.isUnreadable(id: memoID.wireID) { return .delivered }
    switch row?.status {
    case .failed(nil, let reason)?: return .stalled(reason: reason ?? String(localized: "refused by the server"))
    case .failed?, nil: return .queued
    default: return nil
    }
  }
}

extension QueuedItem {
  nonisolated init(_ queued: OutboxQueueItem) {
    let item = queued.item
    let kind: Kind =
      switch (item.kind, item.threadID) {
      case _ where queued.isDeletion: .removal
      case (.voice, nil): .voiceMemo
      case (.voice, _): .voiceReply
      case (.text, nil): .typedMemo
      case (.text, _): .textReply
      }
    let state: State =
      switch queued.status {
      case .recording: .recording
      case .waiting: .waiting
      case .sending: .sending
      case .failed(let retryAt, let reason): .failed(retryAt: retryAt, reason: reason)
      }
    self.init(id: item.memoID.wireID, kind: kind, title: item.title, queuedAt: item.queuedAt, state: state)
  }
}
