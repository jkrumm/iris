import Foundation
import Observation

/// What a conversation shows in place of a reply's `iris-ask` fence.
public enum ReplyAskSlot {
  /// The ask is being read: nothing shows yet.
  case loading
  case card(AskCardModel)
}

/// An answer given here that the conversation does not hold as a turn yet.
public struct PendingReplyAnswer: Hashable, Sendable {
  public var askID: String
  /// The turn's words, as the server writes them: the option's label, then the free text on a line of its own.
  public var text: String
  /// The server has not been reached: the answer is kept and sent later.
  public var isQueued: Bool

  public init(askID: String, text: String, isQueued: Bool) {
    self.askID = askID
    self.text = text
    self.isQueued = isQueued
  }
}

/// What became of text sent from the reply bar while a question was open.
public enum ReplyBarAnswer: Hashable, Sendable {
  /// No open question takes it: it is an ordinary reply.
  case notAnAnswer
  /// It answers the question (the server took it, or it is kept for later).
  case answered
  /// The question did not take it (closed meanwhile, refused, or neither sent nor kept): the text is still the owner's.
  case rejected
  /// An answer to the question is still on its way: a new turn now would withdraw the question and lose that answer, so
  /// the text has to wait.
  case waiting
  /// The question could not be read. The text is held once, so it does not withdraw the question unnoticed; sent again, it
  /// is an ordinary reply.
  case unreached
}

/// The questions of one conversation's replies: a card per ask, the answer shown as the next turn before the server's
/// version arrives, and the reply bar's text as the answer of the open question. Both platforms' conversation models own one.
@MainActor
@Observable
public final class ConversationAsks {
  /// The longest free text an answer carries (`POST /asks/:id/answer`); longer text is an ordinary reply.
  public static let maxAnswerCharacters = 2000

  private var cards: [String: AskCardModel] = [:]
  /// Asks the server says it does not have: their fence shows as code.
  private var unreadable: Set<String> = []
  /// Asks a fetch did not reach: they stay loading and are read again on the next load or `ready`.
  @ObservationIgnored private var unreached: Set<String> = []
  /// Asks the owner was already told about as unreached: their next text is an ordinary reply.
  @ObservationIgnored private var warned: Set<String> = []

  @ObservationIgnored private let api: any APIClient
  @ObservationIgnored private let store: any PendingAskAnswerStore
  @ObservationIgnored private let now: @Sendable () -> Date

  public init(
    api: any APIClient, store: any PendingAskAnswerStore = InMemoryPendingAskAnswerStore(),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.api = api
    self.store = store
    self.now = now
  }

  /// `nil` for a memo without a question, or one whose ask cannot be read at all.
  public func slot(for memo: Memo) -> ReplyAskSlot? {
    guard let ref = memo.replyAsk else { return nil }
    if let card = cards[ref.askId] { return .card(card) }
    return unreadable.contains(ref.askId) ? nil : .loading
  }

  /// Reads the asks of `memos` it does not hold yet, refreshes the open ones and sends a kept answer.
  public func load(_ memos: [Memo]) async {
    for id in memos.compactMap(\.replyAsk?.askId) {
      if let card = cards[id] {
        await card.resend()
        if card.ask.state == .open { await card.refresh() }
        continue
      }
      await read(id)
    }
  }

  private func read(_ id: String) async {
    do {
      let ask = try await api.ask(id: id)
      unreached.remove(id)
      // Another load may have made the card while this one waited: a card holds the answer in flight.
      guard cards[id] == nil else { return }
      let card = AskCardModel(ask: ask, api: api, store: store, now: now)
      await card.load()
      cards[id] = card
      unreadable.remove(id)
      await card.resend()
    } catch is CancellationError {
      return
    } catch {
      if Self.isFinal(error) { unreadable.insert(id) } else { unreached.insert(id) }
    }
  }

  private static func isFinal(_ error: any Error) -> Bool {
    switch error as? APIError {
    case .server(status: 404, body: _): true
    default: false
    }
  }

  /// `ready` and `ask.updated` reach the cards; true when the event concerns this conversation, which then reloads.
  public func handle(_ event: ServerEvent) async -> Bool {
    switch event {
    case .ready:
      for card in cards.values { await card.handle(event) }
      for id in unreached { await read(id) }
      return false
    case .askUpdated(let updated):
      guard let card = cards[updated.id] else { return false }
      await card.handle(event)
      return true
    default:
      return false
    }
  }

  /// The answer to show after the last turn: only while the asking memo is still the newest one, so the server's turn
  /// replaces it.
  public func pendingAnswer(in memos: [Memo]) -> PendingReplyAnswer? {
    guard let card = newestCard(in: memos) else { return nil }
    let choice: AskChoice
    var isQueued = false
    switch card.phase {
    case .sending(let sending): choice = sending
    case .queued(let queued):
      choice = queued
      isQueued = true
    case .answered:
      guard let submitted = card.submitted else { return nil }
      choice = submitted
    case .open, .confirming, .lapsed, .withdrawn: return nil
    }
    let label = choice.option.map { card.ask.option(id: $0)?.label ?? $0 }
    let text = [label, choice.text].compactMap { $0 }.joined(separator: "\n")
    return PendingReplyAnswer(askID: card.ask.id, text: text, isQueued: isQueued)
  }

  /// Text from the reply bar answers the open question of the newest turn, when that question takes text.
  public func answer(_ text: String, in memos: [Memo]) async -> ReplyBarAnswer {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let ref = memos.last(where: { !$0.isDeleted })?.replyAsk else { return .notAnAnswer }
    if cards[ref.askId] == nil, !unreadable.contains(ref.askId) { await read(ref.askId) }
    guard let card = cards[ref.askId] else {
      guard !unreadable.contains(ref.askId) else { return .notAnAnswer }
      // An answer kept from before (a relaunch) is on its way, whether or not its question can be read.
      if let kept = try? await store.all(), kept.contains(where: { $0.askID == ref.askId }) { return .waiting }
      // Not reached: it may well be open. A read that keeps failing must not block the conversation, so it warns once.
      return warned.insert(ref.askId).inserted ? .unreached : .notAnAnswer
    }
    switch card.phase {
    case .open, .confirming: break
    case .sending, .queued: return .waiting
    case .answered, .lapsed, .withdrawn: return .notAnAnswer
    }
    // The server counts UTF-16 units.
    guard card.ask.text != .off, trimmed.utf16.count <= Self.maxAnswerCharacters else { return .notAnAnswer }
    await card.send(text: trimmed)
    return card.wasRefused || card.lostRace || card.wasUnsaved ? .rejected : .answered
  }

  /// The last answer to the newest turn's question reached neither the server nor this device's store: why a text was
  /// `rejected` although its question still takes it.
  public func couldNotSave(in memos: [Memo]) -> Bool { newestCard(in: memos)?.wasUnsaved ?? false }

  private func newestCard(in memos: [Memo]) -> AskCardModel? {
    guard let newest = memos.last(where: { !$0.isDeleted }), let ref = newest.replyAsk else { return nil }
    return cards[ref.askId]
  }
}
