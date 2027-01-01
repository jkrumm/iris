import Foundation
import IrisCapture
import IrisCore
import Observation
import os

/// Typed replies written while a conversation's first memo was still before `act`, the one owner of them from the moment they are
/// held. The server has no thread to continue until then, so each is kept in a file and survives a kill.
///
/// A conversation on screen (``open(anchorID:by:onSettled:)``) shows its replies and has them delivered by its own loads. Without a
/// screen one follower per anchor memo polls the memo until it has a thread. A reply leaves the file once it was sent or queued;
/// one that cannot be sent stays as failed until its text is back in a field that can send it.
@Observable
final class HeldReplyQueue {
  nonisolated struct Reply: Codable, Equatable, Identifiable, Sendable {
    nonisolated enum State: String, Codable, Sendable {
      /// No request has gone out: more text may still join it.
      case waiting
      /// A request may have reached the server, which refuses the id with another text or start time: nothing changes any more.
      case sending
      case failed
    }

    /// The memo the reply becomes.
    var id: MemoID
    var server: String
    var anchorID: String
    var text: String
    /// The preset picked for it; `nil`: the conversation keeps its own.
    var preset: String?
    var startedAt: Date
    var state = State.waiting
    /// The conversation it goes to, known from the first send on.
    var threadID: String?
  }

  private struct Screen {
    weak var owner: AnyObject?
    var onSettled: (TypedReplyResult) -> Void
  }

  /// Told of every memo a held reply became (History lists it at once).
  @ObservationIgnored var onSent: (Memo) -> Void = { _ in }

  /// Oldest first, of every server.
  private var replies: [Reply] = []
  @ObservationIgnored private var isLoaded: Bool
  @ObservationIgnored private var screens: [String: Screen] = [:]
  @ObservationIgnored private var followers: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private var deliveries: [String: Task<Void, Never>] = [:]
  private let file: DurableFile<[Reply]>?
  private let serverKey: () -> String?
  private let client: any APIClient
  private let sendReply: (_ reply: Reply, _ threadID: String) async -> TypedReplyResult
  private let now: () -> Date
  private let sleep: @Sendable (Duration) async throws -> Void
  private let firstDelay: Duration
  private let maxDelay: Duration
  private let giveUpAfter: Duration
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "thread")

  /// - Parameters:
  ///   - url: `nil` keeps the replies in memory (fakes and tests).
  ///   - serverKey: The server configured now; replies of another one wait until it is configured again.
  ///   - giveUpAfter: How long one follower polls. It ends the polling, not the reply: ``resume()`` starts another.
  init(
    client: any APIClient, url: URL? = nil, serverKey: @escaping () -> String? = { nil },
    sendReply: @escaping (_ reply: Reply, _ threadID: String) async -> TypedReplyResult,
    now: @escaping () -> Date = { Date() },
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    firstDelay: Duration = .seconds(2), maxDelay: Duration = .seconds(30), giveUpAfter: Duration = .seconds(30 * 60)
  ) {
    self.client = client
    file = url.map {
      DurableFile(
        url: $0, name: "held-replies", options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication],
        onProblem: { DeviceLog.shared.storeProblem($0, $1) })
    }
    isLoaded = url == nil
    self.serverKey = serverKey
    self.sendReply = sendReply
    self.now = now
    self.sleep = sleep
    self.firstDelay = firstDelay
    self.maxDelay = maxDelay
    self.giveUpAfter = giveUpAfter
  }

  // MARK: The replies

  /// Keeps `text` for the conversation of `anchorID`, on disk when this returns. It joins a reply that still waits there.
  func hold(_ text: String, anchorID: String, preset: String? = nil) {
    load()
    let server = currentServer
    if let index = replies.lastIndex(where: {
      $0.server == server && $0.anchorID == anchorID && $0.state == .waiting
    }) {
      replies[index].text += "\n" + text
      replies[index].preset = preset ?? replies[index].preset
    } else {
      replies.append(
        Reply(id: MemoID(), server: server, anchorID: anchorID, text: text, preset: preset, startedAt: now()))
    }
    write()
    logger.info("reply held for memo \(anchorID, privacy: .public)")
    follow(anchorID)
  }

  /// The pick changed while a reply waits: it goes with that pick. One a request carries already keeps its own.
  func choose(preset: String?, anchorID: String) {
    guard var reply = pending(anchorID: anchorID).last(where: { $0.state == .waiting }), reply.preset != preset else {
      return
    }
    reply.preset = preset
    update(reply)
  }

  /// The replies on their way for `anchorID`: waiting for the thread, or being sent.
  func pending(anchorID: String) -> [Reply] {
    load()
    return unsent(anchorID)
  }

  /// Whether a reply of the conversation `memo` stands for could not be sent. Reads what is loaded, so a view may ask.
  func hasFailed(_ memo: Memo) -> Bool {
    let failed = replies.filter { $0.state == .failed && $0.belongs(to: memo) }
    guard !failed.isEmpty else { return false }
    let server = currentServer
    return failed.contains { $0.server == server }
  }

  /// The replies of a conversation that could not be sent.
  func failed(anchorID: String, threadID: String?) -> [Reply] {
    load()
    let server = currentServer
    return replies.filter {
      $0.server == server && $0.state == .failed
        && ($0.anchorID == anchorID || (threadID != nil && $0.threadID == threadID))
    }
  }

  /// The field has these failed replies, and it can send them.
  func drop(failed: [Reply]) {
    guard !failed.isEmpty else { return }
    let ids = Set(failed.map(\.id))
    replies.removeAll { ids.contains($0.id) }
    write()
  }

  /// The first memo ended without a thread: what waits for one has nowhere to go.
  func fail(anchorID: String) {
    load()
    let ids = Set(unsent(anchorID).filter { $0.state == .waiting }.map(\.id))
    guard !ids.isEmpty else { return }
    for index in replies.indices where ids.contains(replies[index].id) { replies[index].state = .failed }
    write()
    logger.info("held reply for memo \(anchorID, privacy: .public) has no thread to go to")
  }

  /// A deleted conversation takes its replies with it, except one that is being sent.
  func remove(deleted memo: Memo, scope: MemoScope) {
    load()
    let server = currentServer
    let count = replies.count
    replies.removeAll {
      $0.server == server && $0.state != .sending && (scope == .thread ? $0.belongs(to: memo) : $0.anchorID == memo.id)
    }
    if replies.count != count { write() }
  }

  // MARK: Screens

  /// The conversation of `anchorID` is on screen: its loads deliver from now on, and `onSettled` hears how each reply left.
  func open(anchorID: String, by owner: AnyObject, onSettled: @escaping (TypedReplyResult) -> Void) {
    screens[anchorID] = Screen(owner: owner, onSettled: onSettled)
    followers.removeValue(forKey: anchorID)?.cancel()
  }

  /// `owner`'s screen went away: a follower takes over what is left. A newer screen of the same conversation keeps its place.
  func close(anchorID: String, by owner: AnyObject) {
    guard let current = screens[anchorID]?.owner, current === owner else { return }
    screens[anchorID] = nil
    follow(anchorID)
  }

  // MARK: Sending

  /// Follows every reply that is still on its way (launch, each `ready` of the event stream, foreground).
  func resume() {
    load()
    // What an earlier write could not save.
    write()
    for anchorID in Set(replies.map(\.anchorID)) { follow(anchorID) }
  }

  /// Sends what is held for `anchorID` into its thread, oldest first. The caller's cancellation does not reach the send.
  func deliver(anchorID: String, threadID: String) async {
    if let running = deliveries[anchorID] {
      await running.value
      return
    }
    guard !pending(anchorID: anchorID).isEmpty else { return }
    let delivery = Task {
      while let reply = unsent(anchorID).first { await send(reply, threadID: threadID) }
      deliveries[anchorID] = nil
    }
    deliveries[anchorID] = delivery
    await delivery.value
  }

  private func send(_ held: Reply, threadID: String) async {
    var reply = held
    if reply.state == .waiting {
      reply.state = .sending
      reply.threadID = threadID
      update(reply)
    }
    let result = await sendReply(reply, reply.threadID ?? threadID)
    switch result {
    case .sent, .queued, .delivered:
      replies.removeAll { $0.id == reply.id }
      write()
    case .failed:
      reply.state = .failed
      update(reply)
      logger.error("held reply for memo \(reply.anchorID, privacy: .public) could not be sent")
    }
    if case .sent(let memo) = result { onSent(memo) }
    if let screen = screens[reply.anchorID], screen.owner != nil { screen.onSettled(result) }
  }

  private func follow(_ anchorID: String) {
    guard screens[anchorID]?.owner == nil, followers[anchorID] == nil, !unsent(anchorID).isEmpty else { return }
    followers[anchorID] = Task { [weak self] in
      await self?.poll(anchorID: anchorID)
      // A cancelled follower was taken out by whoever cancelled it, and its place may be another's by now.
      if !Task.isCancelled { self?.followers[anchorID] = nil }
    }
  }

  private func poll(anchorID: String) async {
    // The app ended during the send: the same request again, which the server answers with the memo it may already have.
    if let threadID = unsent(anchorID).first(where: { $0.state == .sending })?.threadID {
      await deliver(anchorID: anchorID, threadID: threadID)
    }
    var delay = firstDelay
    var waited = Duration.zero
    while !Task.isCancelled, !unsent(anchorID).isEmpty {
      do { try await sleep(delay) } catch { return }
      waited += delay
      delay = min(delay * 2, maxDelay)
      guard !Task.isCancelled, !unsent(anchorID).isEmpty else { return }
      if waited >= giveUpAfter {
        logger.info("held reply for memo \(anchorID, privacy: .public) waits on: no thread after the give-up time")
        return
      }
      let memo: Memo
      do {
        memo = try await client.memo(id: anchorID).memo
      } catch {
        logger.error("held reply poll failed: \(String(describing: error), privacy: .public)")
        continue
      }
      guard !Task.isCancelled else { return }
      if memo.isDeleted || (memo.state.isResultReady && memo.threadId == nil) {
        fail(anchorID: anchorID)
        return
      }
      if let threadID = memo.threadId {
        await deliver(anchorID: anchorID, threadID: threadID)
        return
      }
    }
  }

  // MARK: The file

  private var currentServer: String { serverKey() ?? "" }

  private func unsent(_ anchorID: String) -> [Reply] {
    let held = replies.filter { $0.anchorID == anchorID && $0.state != .failed }
    guard !held.isEmpty else { return [] }
    let server = currentServer
    return held.filter { $0.server == server }
  }

  private func update(_ reply: Reply) {
    guard let index = replies.firstIndex(where: { $0.id == reply.id }) else { return }
    replies[index] = reply
    write()
  }

  /// The file reports a failure itself; the replies stay in memory and go out with the next write.
  private func write() {
    load()
    guard isLoaded, let file else { return }
    // swiftlint:disable:next silent_write - DurableFile reports a failed write itself
    try? file.save(replies)
  }

  /// While the file cannot be read (a locked phone) nothing is written; the next access reads it again.
  private func load() {
    guard !isLoaded, let file, let stored = try? file.load() ?? [] else { return }
    isLoaded = true
    if !stored.isEmpty { replies = stored + replies }
  }
}

extension HeldReplyQueue.Reply {
  /// History opens a conversation by its newest memo; a reply that waited for the first memo's thread knows that memo, and the
  /// thread once it was sent.
  fileprivate func belongs(to memo: Memo) -> Bool {
    anchorID == memo.id || anchorID == memo.conversation?.id || (threadID != nil && threadID == memo.threadId)
  }
}
