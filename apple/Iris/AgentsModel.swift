import Foundation
import IrisCore
import Observation
import os

/// The Agents tab's data: the asks and pins of `GET /v1/asks` and `/v1/pins`, kept current by the server's events, the last
/// state kept for when there is no connection, and the pins hidden on this device.
@MainActor
@Observable
final class AgentsModel {
  /// How long an answered ask stays under "Done", and how many of them do.
  static let doneWindow: TimeInterval = 24 * 3600
  static let doneLimit = 3

  /// One card model per ask that is open or recently answered; a model keeps its phase (confirming, sending, queued) across loads.
  private(set) var cards: [String: AskCardModel] = [:]
  private(set) var pins: [Pin] = []
  /// When what is shown came from the server; `nil` before the first load.
  private(set) var loadedAt: Date?
  /// When the server last delivered the lists; `nil` while only the saved snapshot (or nothing) is shown. What a notifier may take
  /// as "the questions open now".
  private(set) var fetchedAt: Date?
  /// The last load failed: what is shown is the last state.
  private(set) var isOffline = false
  private(set) var hiddenKeys: Set<String>
  /// The server the state belongs to.
  @ObservationIgnored private var server: String?
  /// The rows opened in place.
  private(set) var expanded: Set<String> = []
  /// The pins folded to one line.
  private(set) var collapsedPins: Set<String> = []

  @ObservationIgnored private let client: any APIClient
  @ObservationIgnored private let answers: any PendingAskAnswerStore
  @ObservationIgnored private let snapshots: AgentsSnapshotStore
  @ObservationIgnored private let hiddenStore: any HiddenMemoStore
  @ObservationIgnored private let now: @Sendable () -> Date
  @ObservationIgnored private let logger = Logger(subsystem: "com.jkrumm.iris", category: "agents")
  /// Bumped by every load; an answer that finds it changed belongs to a load that has been superseded.
  @ObservationIgnored private var generation = 0
  /// The load that is running, keyed by server, for the callers who may take its answer (`load(joins:)`).
  @ObservationIgnored private let requests = JoinedLoad<String?, Void>()

  init(
    client: any APIClient, answers: any PendingAskAnswerStore = InMemoryPendingAskAnswerStore(),
    snapshots: AgentsSnapshotStore = AgentsSnapshotStore(),
    hiddenStore: any HiddenMemoStore = InMemoryHiddenMemoStore(),
    server: String? = nil, now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.server = server
    self.client = client
    self.answers = answers
    self.snapshots = snapshots
    self.hiddenStore = hiddenStore
    self.now = now
    hiddenKeys = hiddenStore.load()
  }

  // MARK: What is shown

  /// The number of open asks: the tab's badge.
  var openCount: Int { cards.values.count { $0.ask.state == .open } }

  /// Open asks, the most urgent first (the earliest deadline, then the oldest question), with those answered here still in place.
  var needsYou: [AskCardModel] {
    cards.values
      .filter { $0.ask.state == .open || isFolded($0) }
      .sorted { Self.urgency($0.ask) < Self.urgency($1.ask) }
  }

  /// The ask shown as a full card without being opened.
  var mostUrgentID: String? { needsYou.first { $0.ask.state == .open }?.ask.id }

  /// The last answered asks of the past day, newest first.
  var done: [AskCardModel] {
    let since = now().addingTimeInterval(-Self.doneWindow)
    return Array(
      cards.values
        .filter {
          $0.ask.state == .answered && !isFolded($0) && ($0.ask.closedAt ?? .distantPast) > since
        }
        .sorted { ($0.ask.closedAt ?? .distantPast) > ($1.ask.closedAt ?? .distantPast) }
        .prefix(Self.doneLimit))
  }

  var visiblePins: [Pin] { pins.filter { !hiddenKeys.contains($0.key) } }
  var hiddenPins: [Pin] { pins.filter { hiddenKeys.contains($0.key) } }

  var isEmpty: Bool { needsYou.isEmpty && done.isEmpty && visiblePins.isEmpty }

  func isExpanded(_ id: String) -> Bool { expanded.contains(id) }
  func expand(_ id: String) { expanded.insert(id) }
  func isCollapsed(_ key: String) -> Bool { collapsedPins.contains(key) }

  func setCollapsed(_ key: String, _ collapsed: Bool) {
    if collapsed { collapsedPins.insert(key) } else { collapsedPins.remove(key) }
  }

  // MARK: Hiding pins

  func hide(_ key: String) {
    hiddenKeys.insert(key)
    hiddenStore.save(hiddenKeys)
  }

  func restore(_ key: String) {
    hiddenKeys.remove(key)
    hiddenStore.save(hiddenKeys)
  }

  // MARK: Loading

  /// Shows the last state while there is nothing newer, sends answers that could not be sent, and fetches both lists. A failure
  /// keeps what is on screen.
  /// - Parameter joins: Take the answer of a load already running for this server instead of starting one. Only for callers that
  ///   follow no change (a view appearing, the start, coming to the front).
  func load(joins: Bool = false) async {
    await requests.value(for: server, joins: joins) {
      generation += 1
      let current = generation
      return { await self.fetch(current) }
    }
  }

  private func fetch(_ current: Int) async {
    if loadedAt == nil, let snapshot = await snapshots.load(), snapshot.server == server, current == generation,
      loadedAt == nil
    {
      await apply(asks: snapshot.asks, pins: snapshot.pins, at: snapshot.at)
    }
    await sendKeptAnswers()
    do {
      let asks = try await client.asks(ListAsksQuery()).items
      let pins = try await pinsWithContent()
      guard current == generation else { return }
      let at = now()
      await apply(asks: asks, pins: pins, at: at, fetched: true)
      isOffline = false
      await snapshots.save(AgentsSnapshot(asks: asks, pins: pins, at: at, server: server))
    } catch is CancellationError {
      return
    } catch {
      guard current == generation else { return }
      logger.error("agents load failed: \(String(describing: error), privacy: .public)")
      isOffline = true
    }
  }

  /// A pull to refresh: the answered cards move under "Done".
  func refresh() async {
    leave()
    await load()
  }

  /// The screen is left: what was answered during this visit no longer stays in place, whenever the answer lands.
  func leave() {
    for card in cards.values { card.endVisit() }
  }

  /// Follows the server's events until the stream ends.
  func observe(_ events: AsyncStream<ServerEvent>) async {
    for await event in events {
      await handle(event)
    }
  }

  func handle(_ event: ServerEvent) async {
    switch event {
    case .ready, .askUpdated, .pinUpdated: await load()
    default: break
    }
  }

  /// The server is `server` and was not known before (the Keychain could not be read): the saved snapshot stays, and a load
  /// shows it only if it is that server's. A model that already has a server keeps it.
  func adopt(server: String) {
    if self.server == nil { self.server = server }
  }

  /// The saved connection changed. Another server: nothing shown of the last one stays (the answers that wait for it are kept,
  /// bound to it, by the store).
  func use(server: String?) async {
    guard server != self.server else { return }
    self.server = server
    generation += 1
    // A way back to this server must not join a load whose answer is dropped now.
    requests.forget()
    cards = [:]
    pins = []
    loadedAt = nil
    fetchedAt = nil
    isOffline = false
    expanded = []
    await snapshots.clear()
  }

  // MARK: Private

  /// Answered (or closed under the answer) during this visit of the screen: it stays under "Needs you" as a folded card. An
  /// ask closed elsewhere never does.
  private func isFolded(_ card: AskCardModel) -> Bool {
    card.answeredThisVisit && card.ask.state != .open
  }

  private func sendKeptAnswers() async {
    // The cards' own answers; a kept answer without a card goes out with History's flush on every connect.
    for card in cards.values { await card.resend() }
  }

  /// The list carries no content; an unchanged pin keeps the content it has. A pin that is gone is left out; one whose detail
  /// cannot be had (a kind a newer server sends, a server error) is shown by its line, so it never holds up the questions. A
  /// lost connection fails the load, which keeps the last state.
  private func pinsWithContent() async throws -> [Pin] {
    let list = try await client.pins().items
    var full: [Pin] = []
    for item in list {
      if let known = pins.first(where: { $0.key == item.key }), known.updatedAt == item.updatedAt, known.content != nil
      {
        var pin = item
        pin.content = known.content
        full.append(pin)
        continue
      }
      do {
        full.append(try await client.pin(key: item.key))
      } catch APIError.server(status: 404, _) {
        continue
      } catch let error as APIError {
        if case .transport = error { throw error }
        logger.error("pin load failed: \(String(describing: error), privacy: .public)")
        full.append(item)
      }
    }
    return full
  }

  /// `fetched`: the lists came from the server, not the snapshot. Set only when this call's state is the one that stands.
  private func apply(asks: [Ask], pins: [Pin], at: Date, fetched: Bool = false) async {
    let started = generation
    let since = now().addingTimeInterval(-Self.doneWindow)
    var next: [String: AskCardModel] = [:]
    for ask in asks where ask.state == .open || (ask.closedAt ?? .distantPast) > since {
      if let card = cards[ask.id] {
        await card.update(ask)
        next[ask.id] = card
      } else {
        let card = AskCardModel(ask: ask, api: client, store: answers, now: now)
        await card.load()
        next[ask.id] = card
      }
    }
    // A reset or a newer load ran while a card read its kept answer: theirs stands.
    guard started == generation else { return }
    cards = next
    self.pins = pins
    loadedAt = at
    if fetched { fetchedAt = at }
  }

  private static func urgency(_ ask: Ask) -> (Date, Date, String) {
    (ask.fallback?.at ?? ask.expiresAt ?? .distantFuture, ask.createdAt, ask.id)
  }
}
