import IrisCore
import IrisTelemetry
import Observation

/// Where a deep link, a notification tap or a Live Activity button wants the app to go. It holds one pending request until the
/// root can resolve it (a cold launch delivers the link before anything has loaded), and the input focus the opened
/// conversation still has to apply.
@MainActor
@Observable
final class ConversationRouter {
  struct Request: Equatable, Identifiable {
    let id: Int
    let link: ConversationLink
    /// Where it came from, for the log: `handoff`; nil for a link or a notification.
    var source: String?
  }

  /// A conversation ready to push: the memo and the focus its screen applies once.
  struct Opened: Equatable {
    let memo: Memo
    let focus: ComposerFocus
  }

  /// A notification wants one of the Agents tab's asks open.
  struct AskRequest: Equatable, Identifiable {
    let id: Int
    let askID: String
    /// The owner chose to answer by voice (the notification's button).
    let voice: Bool
  }

  /// A conversation this device just started (a take that ended, a text that was sent): the root pushes it at once.
  struct Started: Equatable, Identifiable {
    let id: Int
    let memo: Memo
  }

  /// A line the screen the user landed on shows for a moment (`takeBanner()`): how a voice reply went that leaving a
  /// conversation sent.
  struct Announcement: Equatable {
    let id: Int
    let message: String
  }

  private(set) var announcement: Announcement?

  func announce(_ message: String) {
    counter += 1
    announcement = Announcement(id: counter, message: message)
  }

  /// Takes the line down, unless a newer one replaced it.
  func dismissAnnouncement(id: Int) {
    if announcement?.id == id { announcement = nil }
  }

  /// The newest conversation started here; the root takes it with `takeStarted()`.
  private(set) var started: Started?
  /// The request waiting to be resolved.
  private(set) var pending: Request?
  /// The ask waiting to be opened in the Agents tab.
  private(set) var pendingAsk: AskRequest?
  /// The focus the screen of `memoID` still has to apply.
  private var routedFocus: (memoID: String, focus: ComposerFocus)?
  /// Bumped for every opened request, so a screen that is already showing the conversation can still apply a new focus.
  private(set) var focusRevision = 0
  private var counter = 0
  /// A link, a notification, a question or a started conversation has asked for the screen in this process: the place of the
  /// last run is not opened over it, also once the request is taken.
  private(set) var hasRouted = false
  @ObservationIgnored private let log: (String, [String: AttributeValue]) -> Void

  init(log: @escaping (String, [String: AttributeValue]) -> Void = { DeviceLog.shared.event($0, $1) }) {
    self.log = log
  }

  func open(_ link: ConversationLink, source: String? = nil) {
    counter += 1
    pending = Request(id: counter, link: link, source: source)
    hasRouted = true
  }

  /// What another device handed over (Handoff): its conversation opens like a link, one of another server is only named.
  func arrive(_ arrival: ConversationActivity.Arrival) {
    switch arrival {
    case .open(let link):
      open(link, source: "handoff")
    case .otherServer:
      announce(
        String(
          localized: "This conversation is on another server.",
          comment: "Banner when Handoff brings a conversation of a server this device is not connected to"))
      log("ui.route", ["source": "handoff", "opened": false, "reason": "other_server"])
    }
  }

  /// Opens the conversation of a memo this device just created, without reading it first: the server may not have it yet.
  func start(_ memo: Memo) {
    counter += 1
    started = Started(id: counter, memo: memo)
    hasRouted = true
    log("ui.route", ["memo": .string(memo.id), "started": true])
  }

  /// The conversation waiting to be pushed, once.
  func takeStarted() -> Memo? {
    defer { started = nil }
    return started?.memo
  }

  /// Opens the ask in the Agents tab (a notification's tap, its voice button, an answer that could not be given there). The root
  /// takes it with `takeAsk()`; a cold launch holds it here until the root exists.
  func openAsk(_ askID: String, voice: Bool = false) {
    counter += 1
    pendingAsk = AskRequest(id: counter, askID: askID, voice: voice)
    hasRouted = true
    log("ui.route", ["ask": "open", "voice": .bool(voice)])
  }

  /// The ask waiting to be opened, once.
  func takeAsk() -> AskRequest? {
    defer { pendingAsk = nil }
    return pendingAsk
  }

  /// Takes the pending ask and runs `load` in a task of its own: the root's task is keyed on `pendingAsk`, so taking the ask
  /// cancels it, and a load inside it would be cancelled too.
  func openPendingAsk(load: @escaping @MainActor () async -> Void) -> AskRequest? {
    guard let request = takeAsk() else { return nil }
    Task { await load() }
    return request
  }

  /// The memo of `request`, from `local` (History's list) or else `fetch`. Takes the request off the router either way, so
  /// a memo that cannot be found is dropped (and logged) instead of retried forever. `nil` then.
  func resolve(
    _ request: Request, isConfigured: Bool, local: (String) -> Memo?, fetch: (String) async throws -> Memo
  ) async -> Opened? {
    guard pending == request else { return nil }
    guard isConfigured else { return drop(request, reason: "not_configured") }
    let memoID = request.link.memoID
    let memo: Memo
    let known = local(memoID)
    // A voice reply needs the memo's thread, which the server sets at `act`: History's copy of a memo that finished while the
    // app was away may predate it, so that copy is read again from the server.
    if let known, request.link.focus != .voice || known.threadId != nil {
      memo = known
    } else {
      do {
        memo = try await fetch(memoID)
      } catch {
        guard let known else { return drop(request, reason: "not_found") }
        memo = known
      }
    }
    // A newer link arrived while the fetch ran: it wins.
    guard pending == request else { return nil }
    guard !memo.isDeleted else { return drop(request, reason: "deleted") }
    pending = nil
    // Only a conversation screen takes the focus; a document (the detail) never shows a reply bar.
    if memo.isConversation {
      routedFocus = (memo.id, request.link.focus)
      focusRevision += 1
    }
    var route: [String: AttributeValue] = [
      "memo": .string(memo.id), "focus": .string(request.link.focus.rawValue), "opened": true,
    ]
    if let source = request.source { route["source"] = .string(source) }
    log("ui.route", route)
    return Opened(memo: memo, focus: request.link.focus)
  }

  /// Reply by voice: for a conversation opened with `.voice` focus, hands its thread to `start` (a take bound to it). A memo
  /// without a thread yet has nothing to bind to, so the conversation takes the keyboard focus instead. `resolve` returns
  /// each request once, so this runs once per request.
  func startVoiceReply(_ opened: Opened, start: (String) -> Void) {
    guard opened.focus == .voice else { return }
    guard let threadID = opened.memo.threadId else {
      routedFocus = (opened.memo.id, .keyboard)
      focusRevision += 1
      log("ui.route", ["memo": .string(opened.memo.id), "voice": false, "reason": "no_thread"])
      return
    }
    log("ui.route", ["memo": .string(opened.memo.id), "voice": true])
    start(threadID)
  }

  /// The focus for the screen showing any of `memoIDs`, once: a later visit to the same conversation starts without it.
  func takeFocus(forAnyOf memoIDs: Set<String>) -> ComposerFocus {
    guard let routed = routedFocus, memoIDs.contains(routed.memoID) else { return .none }
    routedFocus = nil
    return routed.focus
  }

  private func drop(_ request: Request, reason: String) -> Opened? {
    // A newer request may have replaced this one while it was resolving; it stays.
    if pending == request { pending = nil }
    log("ui.route", ["memo": .string(request.link.memoID), "opened": false, "reason": .string(reason)])
    return nil
  }
}
