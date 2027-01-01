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

  /// A hold shorter than this is a touch, not a take.
  public static let minimumTake: TimeInterval = 0.8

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

  /// Where the draft is kept past the life of this model; `nil` keeps none.
  @ObservationIgnored private var drafts: DraftStore?
  @ObservationIgnored private var draftServer: String?
  @ObservationIgnored private var draftPlace: DraftStore.Place?
  /// The field changes without the user: a send took the text, or the kept draft fills it.
  @ObservationIgnored private var isSilent = false

  public init(
    voice: any VoiceReplyCapture, tray: AttachmentTray = AttachmentTray(), now: @escaping () -> Date = { Date() },
    onNotice: @escaping (Notice) -> Void = { _ in }
  ) {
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

  public var isVoiceAvailable: Bool { voice.isAvailable && !isEndingVoice }

  /// Hold began. The state flips at once; the capture starts behind it, and ``endVoice(cancelled:)`` waits for that.
  public func beginVoice(threadID: String, preset: String? = nil) {
    guard voiceStartedAt == nil, !isEndingVoice, voice.isAvailable else { return }
    voiceStartedAt = now()
    let staged = tray.take()
    stagedForTake = staged
    let request = VoiceReplyRequest(threadId: threadID, mode: .hermes, preset: preset, pictures: staged)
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
  /// became one.
  @discardableResult
  public func endVoice(cancelled: Bool) async -> Memo? {
    // Claim the take before the first suspension: the gesture's release and a cancel from the screen can both arrive.
    guard let beginTask else { return nil }
    self.beginTask = nil
    // The release is read before the microphone's start is awaited.
    let released = now()
    isEndingVoice = true
    defer { isEndingVoice = false }
    let started = await beginTask.value
    // The take is measured from the moment the microphone began: a hold released before that is too short.
    let held = released.timeIntervalSince(recordingStartedAt ?? released)
    let tooShort = held < Self.minimumTake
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
      let outcome = try await voice.end(cancelled: cancelled || tooShort)
      if tooShort && !cancelled { onNotice(.tooShort) }
      switch outcome {
      case .sent(let memo, let loss):
        report(loss)
        return memo
      case .delivered(let loss):
        report(loss)
        return nil
      case .queued(let take, let loss):
        onKept(take, nil)
        report(loss, then: .queued)
        return nil
      case .stalled(let take, let reason, let loss):
        onKept(take, reason)
        report(loss, then: .notSent(reason))
        return nil
      case .discarded:
        tray.restore(staged)
        // Nothing was recorded and the user did not cancel: say so. A too-short hold was told already.
        if !cancelled && !tooShort { onNotice(.tooShort) }
        return nil
      case .recordingFailed:
        tray.restore(staged)
        onNotice(.recordingFailed)
        return nil
      }
    } catch {
      logger.error("voice reply failed: \(String(describing: error), privacy: .public)")
      tray.restore(staged)
      onNotice(.voiceFailed)
      return nil
    }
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
