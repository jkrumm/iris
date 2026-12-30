import Foundation
import Observation

/// Where an ask card stands for the person looking at it.
public enum AskCardPhase: Hashable, Sendable {
  /// Open: the options can be picked.
  case open
  /// A destructive option was tapped once; it asks again in place.
  case confirming(option: String)
  /// The answer is on its way: the chosen option shows progress.
  case sending(AskChoice)
  /// The answer is kept (no connection) and goes out when the server is reachable again.
  case queued(AskChoice)
  /// Answered (here or on another device): the card folds to one line, and the outcome shows once the sender reports one.
  case answered
  /// Nobody answered in time; the sender's fallback ran.
  case lapsed
  /// The sender took the question back, or it no longer exists.
  case withdrawn
}

/// One ask card's state and its answering: confirm a destructive option, send, keep the answer offline, show the answer that
/// stands when another device was first (409).
@MainActor
@Observable
public final class AskCardModel {
  public private(set) var ask: Ask
  public private(set) var phase: AskCardPhase
  /// The ask was answered before this device's answer arrived: `ask.answer` is the one that stands, not the one chosen here.
  public private(set) var lostRace = false
  /// The server refused the last answer (it does not fit the ask); the card is open again.
  public private(set) var wasRefused = false
  /// The last answer reached neither the server nor this device's store; the card is open again.
  public private(set) var wasUnsaved = false
  /// What this device sent from this card and the server took or has yet to take: the conversation shows it as the next turn.
  public var submitted: AskChoice? { lostRace || wasRefused || wasUnsaved ? nil : sent }
  private var sent: AskChoice?
  /// An answer was given through this card since the screen holding it was last left (`endVisit()`).
  public private(set) var answeredThisVisit = false

  @ObservationIgnored private let api: any APIClient
  @ObservationIgnored private let store: any PendingAskAnswerStore
  @ObservationIgnored private let now: @Sendable () -> Date

  public init(
    ask: Ask, api: any APIClient, store: any PendingAskAnswerStore = InMemoryPendingAskAnswerStore(),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.ask = ask
    self.api = api
    self.store = store
    self.now = now
    phase = Self.phase(for: ask)
  }

  /// The phase an ask is in when nothing of this device is in flight.
  public static func phase(for ask: Ask) -> AskCardPhase {
    switch ask.state {
    case .open: .open
    case .answered: .answered
    case .lapsed: .lapsed
    case .withdrawn: .withdrawn
    }
  }

  /// Picks up an answer kept from before (a relaunch): the card shows it as waiting to be sent.
  public func load() async {
    guard ask.state == .open, phase == .open,
      let pending = try? await store.all().first(where: { $0.askID == ask.id })
    else { return }
    phase = .queued(pending.choice)
  }

  /// A tap on an option. A destructive one asks once more first; the second tap sends.
  public func choose(_ optionID: String) async {
    guard let option = ask.option(id: optionID) else { return }
    switch phase {
    case .open:
      if option.destructive {
        phase = .confirming(option: optionID)
        return
      }
    case .confirming(let pending):
      if pending != optionID, option.destructive {
        phase = .confirming(option: optionID)
        return
      }
    default:
      return
    }
    await submit(AskChoice(option: optionID, text: nil))
  }

  /// Backs out of a destructive confirmation.
  public func cancelConfirmation() {
    if case .confirming = phase { phase = .open }
  }

  /// A typed or dictated answer, optionally with an option.
  public func send(text: String, option: String? = nil) async {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty || option != nil else { return }
    switch phase {
    case .open, .confirming: break
    default: return
    }
    await submit(AskChoice(option: option, text: trimmed.isEmpty ? nil : trimmed))
  }

  /// Sends the kept answer again (the connection is back).
  public func resend() async {
    guard case .queued(let choice) = phase else { return }
    phase = .sending(choice)
    let pending = PendingAskAnswer(askID: ask.id, choice: choice, createdAt: now())
    show(await AskAnswerDelivery.deliver(pending, api: api, store: store), of: choice)
  }

  /// Fetches the ask: the outcome, an answer from another device, a lapse.
  public func refresh() async {
    guard let fresh = try? await api.ask(id: ask.id) else { return }
    await apply(fresh)
  }

  /// `ready` (the stream is back) sends a kept answer and refreshes; `ask.updated` for this ask refreshes.
  public func handle(_ event: ServerEvent) async {
    switch event {
    case .ready:
      await resend()
      await refresh()
    case .askUpdated(let updated) where updated.id == ask.id:
      await refresh()
    default:
      break
    }
  }

  /// The screen holding the card was left.
  public func endVisit() {
    answeredThisVisit = false
  }

  /// Takes a fresher ask a list load brought, with the same rules as `refresh()`.
  public func update(_ fresh: Ask) async {
    await apply(fresh)
  }

  // MARK: Private

  private func submit(_ choice: AskChoice) async {
    wasRefused = false
    wasUnsaved = false
    sent = choice
    answeredThisVisit = true
    phase = .sending(choice)
    let pending = PendingAskAnswer(askID: ask.id, choice: choice, createdAt: now())
    show(await AskAnswerDelivery.submit(pending, api: api, store: store), of: choice)
  }

  /// Shows what became of the answer `choice`.
  private func show(_ outcome: AskAnswerDelivery.Outcome, of choice: AskChoice) {
    switch outcome {
    case .answered(let updated):
      settle(updated)
    case .closed(let current):
      lostRace = Self.differs(current.answer, from: choice)
      settle(current)
    case .kept:
      // Only while this send is still what the card shows: an ask.updated may have settled the card while the request was in flight.
      if phase == .sending(choice) { phase = .queued(choice) }
    case .unsaved:
      guard phase == .sending(choice) else { return }
      wasUnsaved = true
      answeredThisVisit = false
      phase = .open
    case .refused(let gone):
      wasRefused = true
      phase = gone ? .withdrawn : .open
    }
  }

  /// Takes a fresher ask. A kept or sending answer of this device stays on screen until the server settles it.
  private func apply(_ fresh: Ask) async {
    // A closed ask never opens again: this was read before the answer arrived.
    if fresh.state == .open, ask.state != .open { return }
    if fresh.state != .open { await store.remove(askID: fresh.id) }
    ask = fresh
    switch phase {
    case .sending(let choice), .queued(let choice):
      guard fresh.state != .open else { return }
      lostRace = Self.differs(fresh.answer, from: choice)
    case .confirming:
      guard fresh.state != .open else { return }
    default:
      break
    }
    phase = Self.phase(for: fresh)
  }

  /// The answer that stands is not the one chosen here (another device, or a lapse, was first).
  private static func differs(_ answer: AskAnswer?, from choice: AskChoice) -> Bool {
    guard let answer else { return true }
    return answer.option != choice.option || answer.text != choice.text
  }

  private func settle(_ updated: Ask) {
    ask = updated
    phase = Self.phase(for: updated)
  }
}
