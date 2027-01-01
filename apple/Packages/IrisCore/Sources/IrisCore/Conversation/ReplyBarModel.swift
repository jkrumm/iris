import Foundation
import Observation
import os

/// The bottom bar of every conversation screen: the draft of a typed reply and the voice take. The screen sends the draft
/// itself (``takeDraft()``, then ``restoreDraft(_:)`` when it could not go out); a spoken reply is handled here, and the memo it
/// became is returned from ``endVoice(cancelled:)`` for the screen to merge. Everything the user should be told arrives as a
/// ``Notice`` through ``onNotice``, which the app localizes and shows.
@MainActor
@Observable
public final class ReplyBarModel {
  /// What the user is told about a voice reply. The app owns the words.
  public indirect enum Notice: Equatable, Sendable {
    case couldNotStartRecording
    /// A hold shorter than ``ReplyBarModel/minimumTake``, or a take that recorded nothing and was not cancelled.
    case tooShort
    /// The recorder failed mid-take and the take is lost.
    case recordingFailed
    /// The recorder gave up mid-take and what it had is the reply.
    case cutShort
    /// A picture of the bar could not join the take; it is back in the bar.
    case pictureMissing
    /// The server refused the reply, for this reason; it waits in the outbox.
    case notSent(String)
    /// More than one of these at once, to be said together.
    case several([Notice])
    case voiceFailed
    /// The reply went to the outbox instead of the server.
    case queued
  }

  /// A spoken reply to a factory chat waiting on its card.
  public struct HeldReply: Equatable, Sendable {
    /// The chat it goes to, as the card names it.
    public var receiver: String
    /// What the device heard; `nil` when it cannot say.
    public var words: String?
    public var sendsAt: Date
  }

  /// A hold shorter than this is a touch, not a take.
  public static let minimumTake: TimeInterval = 0.8
  /// How long a spoken reply to a chat waits on its card.
  public static let cardSeconds: TimeInterval = 3

  public var draft = "" {
    didSet { if draft != oldValue { keepTyped() } }
  }
  /// The pictures of the next reply: staged while typing, they go with the text, or with the take that begins. While a take
  /// records they are queued as they are added.
  public let tray: AttachmentTray
  /// The preset the user picked in this conversation; `nil` while none was, so the conversation keeps its own. A reply carries it.
  public var chosenPreset: String? {
    didSet { if chosenPreset != oldValue { keepTyped() } }
  }
  /// The card of a spoken reply to a chat; `nil` while none waits.
  public private(set) var held: HeldReply?
  /// When the hold began; `nil` when idle. The bar's recording look shows from here.
  public private(set) var voiceStartedAt: Date?
  /// When the microphone began the take (the capture's `begin` returned); `nil` until then. The timer counts from here.
  public private(set) var recordingStartedAt: Date?
  /// Set after init when the owner needs `self` first (the app's screen model); the init parameter covers the plain case.
  @ObservationIgnored public var onNotice: (Notice) -> Void
  /// A take the outbox keeps because the server does not have it; `refusal` is the server's reason when it refused it.
  @ObservationIgnored public var onKept: (_ take: OutboxedTake, _ refusal: String?) -> Void = { _, _ in }

  @ObservationIgnored private let voice: any VoiceReplyCapture
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private let logger = Logger(subsystem: "com.jkrumm.iris", category: "thread")
  @ObservationIgnored private var beginTask: Task<Bool, Never>?
  /// A take is being stopped and sent: a new hold must wait, the capture is still busy with the last one.
  private var isEndingVoice = false
  /// The pictures that were in the bar when the take began: they come back if the take ends without being sent.
  private var stagedForTake: [PreparedPicture] = []
  /// The factory chat of the take that runs, as the card names it; `nil` for a reply to Hermes.
  private var takeReceiver: String?
  /// A held take is to go out as soon as it is held (the app left the screen while it was still ending).
  private var sendsAsSoonAsHeld = false
  @ObservationIgnored private var countdown: Task<Void, Never>?
  @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
  /// Told the memo of a held reply that went out on its card.
  @ObservationIgnored public var onHeldSent: (Memo) -> Void = { _ in }

  /// Where the draft is kept past the life of this model; `nil` keeps none.
  @ObservationIgnored private var drafts: DraftStore?
  @ObservationIgnored private var draftServer: String?
  @ObservationIgnored private var draftPlace: DraftStore.Place?
  /// The field changes without the user: a send took the text, or the kept draft fills it.
  @ObservationIgnored private var isSilent = false

  public init(
    voice: any VoiceReplyCapture, tray: AttachmentTray = AttachmentTray(), now: @escaping () -> Date = { Date() },
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    onNotice: @escaping (Notice) -> Void = { _ in }
  ) {
    self.sleep = sleep
    self.voice = voice
    self.tray = tray
    self.now = now
    self.onNotice = onNotice
  }

  // MARK: Draft

  /// Keeps the draft in `drafts` from now on, at the first of `places`; one kept under another of them (the conversation before it
  /// had a thread) moves there. An empty field takes up a kept draft it has not shown yet.
  public func keepDraft(in drafts: DraftStore, server: String?, places: [DraftStore.Place]) {
    guard let place = places.first else { return }
    let previous = draftPlace
    self.drafts = drafts
    draftServer = server
    draftPlace = place
    let older = places.dropFirst() + (previous.map { [$0] } ?? [])
    let found = ([place] + older).lazy
      .compactMap { key in drafts.draft(server: server, places: [key]).map { (key: key, draft: $0) } }
      .first
    guard let found else { return }
    if found.key != place {
      drafts.save(found.draft, server: server, place: place)
      drafts.remove(server: server, places: older.filter { $0 != place })
    }
    guard draft.isEmpty, found.key != previous else { return }
    silently {
      draft = found.draft.text
      if chosenPreset == nil { chosenPreset = found.draft.preset }
    }
  }

  /// The text a send took is gone for good (sent, queued, held or taken as an answer). Text typed meanwhile stays kept.
  public func delivered(_ text: String) {
    guard let drafts, let draftPlace,
      let kept = drafts.draft(server: draftServer, places: [draftPlace]),
      kept.text.trimmingCharacters(in: .whitespacesAndNewlines) == text
    else { return }
    drafts.remove(server: draftServer, places: [draftPlace])
  }

  private func keepTyped() {
    guard !isSilent, let drafts, let draftPlace else { return }
    drafts.save(.init(text: draft, preset: chosenPreset), server: draftServer, place: draftPlace)
  }

  private func silently(_ change: () -> Void) {
    isSilent = true
    defer { isSilent = false }
    change()
  }

  public var canSendDraft: Bool {
    (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || tray.count > 0) && tray.preparing == 0
  }

  /// The text of the draft, which may be empty when pictures go alone. Not cleared.
  public var draftText: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// What the send takes: the trimmed text (empty for pictures alone) and the pictures; both are cleared. `nil` when there is
  /// nothing to send, or a picture is still being reduced.
  public func takeSend() -> (text: String, pictures: [PreparedPicture])? {
    guard canSendDraft else { return nil }
    let text = draftText
    silently { draft = "" }
    return (text, tray.take())
  }

  /// Puts back what `takeSend()` took and the send did not take.
  public func restoreSend(text: String, pictures: [PreparedPicture]) {
    if !text.isEmpty { restoreDraft(text) }
    tray.restore(pictures)
  }

  /// The trimmed draft, which is cleared; `nil` when it is blank.
  public func takeDraft() -> String? {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    silently { draft = "" }
    return text
  }

  /// Puts a text back that could not be sent. A blank draft becomes the text; a draft the user has typed since is kept, with the
  /// restored text in front of it on its own line, so nothing is lost either way.
  public func restoreDraft(_ text: String) {
    guard !draftText.isEmpty else {
      draft = text
      return
    }
    draft = text + "\n" + draft
  }

  // MARK: Voice

  public var isVoiceAvailable: Bool { voice.isAvailable && !isEndingVoice && held == nil }

  /// Hold began. The state flips at once; the capture starts behind it, and ``endVoice(cancelled:)`` waits for that. `to` is a
  /// factory chat the words go to instead of Hermes, `receiver` its name on the card.
  public func beginVoice(threadID: String, preset: String? = nil, to: MemoReceiver? = nil, receiver: String? = nil) {
    guard voiceStartedAt == nil, !isEndingVoice, held == nil, voice.isAvailable else { return }
    voiceStartedAt = now()
    takeReceiver = to == nil ? nil : receiver
    sendsAsSoonAsHeld = false
    let staged = tray.take()
    stagedForTake = staged
    let request = VoiceReplyRequest(threadId: threadID, mode: .hermes, preset: preset, pictures: staged, to: to)
    beginTask = Task {
      do {
        try await voice.begin(request)
        recordingStartedAt = now()
        // From now on a picture goes to the take at once.
        tray.sink = voice.pictureSink
        return true
      } catch {
        logger.error("voice reply could not start: \(String(describing: error), privacy: .public)")
        onNotice(.couldNotStartRecording)
        voiceStartedAt = nil
        tray.restore(staged)
        return false
      }
    }
  }

  /// Hold ended. A hold shorter than ``minimumTake`` counts as a cancel with a hint. The memo the take became, when it
  /// became one. A reply to a chat waits on its card (``held``) unless `sendsAtOnce` (nobody looks at it).
  @discardableResult
  public func endVoice(cancelled: Bool, sendsAtOnce: Bool = false) async -> Memo? {
    // Claim the take before the first suspension: the gesture's release and a cancel from the screen can both arrive.
    guard let beginTask else { return nil }
    self.beginTask = nil
    // The release is read before the microphone's start is awaited.
    let released = now()
    isEndingVoice = true
    defer { isEndingVoice = false }
    let started = await beginTask.value
    // The take is measured from the moment the microphone began: a hold released before that is too short.
    let length = released.timeIntervalSince(recordingStartedAt ?? released)
    let tooShort = length < Self.minimumTake
    voiceStartedAt = nil
    recordingStartedAt = nil
    let staged = stagedForTake
    stagedForTake = []
    // A take that never began already gave the pictures back.
    guard started else { return nil }
    // The take is over, sent or not: the pictures it took were queued with it and leave the bar; one added before the take
    // could take it stays in the bar for the next reply.
    tray.sink = nil
    tray.finishQueued()
    do {
      let discarded = cancelled || tooShort
      let holding = takeReceiver != nil && !discarded && !sendsAtOnce && !sendsAsSoonAsHeld
      let outcome = try await voice.end(cancelled: discarded, holding: holding)
      if tooShort && !cancelled { onNotice(.tooShort) }
      if case .held(let words) = outcome {
        held = HeldReply(receiver: takeReceiver ?? "", words: words, sendsAt: now() + Self.cardSeconds)
        if sendsAsSoonAsHeld { return await deliverHeld() }
        startCountdown()
        return nil
      }
      // Nothing was recorded and the user did not cancel: say so. A too-short hold was told already.
      return settle(outcome, staged: staged, saysEmpty: !cancelled && !tooShort)
    } catch {
      logger.error("voice reply failed: \(String(describing: error), privacy: .public)")
      tray.restore(staged)
      onNotice(.voiceFailed)
      return nil
    }
  }

  private func settle(_ outcome: VoiceReplyOutcome, staged: [PreparedPicture], saysEmpty: Bool) -> Memo? {
    switch outcome {
    case .sent(let memo, let loss):
      report(loss)
      return memo
    case .delivered(let loss):
      report(loss)
    case .queued(let take, let loss):
      onKept(take, nil)
      report(loss, then: .queued)
    case .stalled(let take, let reason, let loss):
      onKept(take, reason)
      report(loss, then: .notSent(reason))
    case .discarded:
      tray.restore(staged)
      if saysEmpty { onNotice(.tooShort) }
    case .recordingFailed:
      tray.restore(staged)
      onNotice(.recordingFailed)
    case .held:
      break
    }
    return nil
  }

  // MARK: Card

  private func startCountdown() {
    countdown = Task { [weak self, sleep] in
      guard (try? await sleep(.seconds(Self.cardSeconds))) != nil, let self, !Task.isCancelled else { return }
      // Not cancelled by the send it starts.
      self.countdown = nil
      await self.sendHeld()
    }
  }

  private func claimHeld() -> HeldReply? {
    countdown?.cancel()
    countdown = nil
    let claimed = held
    held = nil
    return claimed
  }

  /// The card's Send, its clock running out, and the app leaving the screen: the held reply goes out, and ``onHeldSent`` gets
  /// its memo. A take that is still ending goes out as soon as it has.
  public func sendHeld() async {
    guard held != nil else {
      if isEndingVoice { sendsAsSoonAsHeld = true }
      return
    }
    if let memo = await deliverHeld() { onHeldSent(memo) }
  }

  private func deliverHeld() async -> Memo? {
    guard claimHeld() != nil else { return nil }
    do {
      return settle(try await voice.sendHeld(), staged: [], saysEmpty: false)
    } catch {
      logger.error("held voice reply failed: \(String(describing: error), privacy: .public)")
      onNotice(.voiceFailed)
      return nil
    }
  }

  /// The card's cross.
  public func dropHeld() async {
    guard claimHeld() != nil else { return }
    await voice.dropHeld()
  }

  /// The card's Edit: the clock stops, the device's words go into the field to be sent as typed, and the take is dropped.
  public func editHeld() async {
    guard held?.words != nil, let words = claimHeld()?.words else { return }
    restoreDraft(words)
    await voice.dropHeld()
  }

  /// Puts the pictures that did not join back into the bar and says in one notice what went wrong.
  private func report(_ loss: VoiceReplyLoss, then last: Notice? = nil) {
    tray.restore(loss.missingPictures)
    var notices: [Notice] = []
    if loss.cutShort { notices.append(.cutShort) }
    if !loss.missingPictures.isEmpty { notices.append(.pictureMissing) }
    if let last { notices.append(last) }
    guard let first = notices.first else { return }
    onNotice(notices.count == 1 ? first : .several(notices))
  }
}
