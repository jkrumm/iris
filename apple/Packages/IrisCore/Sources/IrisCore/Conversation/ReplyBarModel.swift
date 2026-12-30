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
  public enum Notice: Equatable, Sendable {
    case couldNotStartRecording
    /// A hold shorter than ``ReplyBarModel/minimumTake``, or a take that recorded nothing and was not cancelled.
    case tooShort
    /// The recorder failed mid-take and the take is lost.
    case recordingFailed
    /// The recorder gave up mid-take and what it had went out.
    case cutShort
    case voiceFailed
    /// The reply went to the outbox instead of the server.
    case queued
  }

  /// A hold shorter than this is a touch, not a take.
  public static let minimumTake: TimeInterval = 0.8

  public var draft = ""
  /// The pictures of the next reply: staged while typing, they go with the text, or with the take that begins. While a take
  /// records they are queued as they are added.
  public let tray: AttachmentTray
  /// The preset the user picked in this conversation; `nil` while none was, so the conversation keeps its own. A reply carries it.
  public var chosenPreset: String?
  /// When the hold began; `nil` when idle. The bar's recording look shows from here.
  public private(set) var voiceStartedAt: Date?
  /// When the microphone began the take (the capture's `begin` returned); `nil` until then. The timer counts from here.
  public private(set) var recordingStartedAt: Date?
  /// Set after init when the owner needs `self` first (the app's screen model); the init parameter covers the plain case.
  @ObservationIgnored public var onNotice: (Notice) -> Void

  @ObservationIgnored private let voice: any VoiceReplyCapture
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private let logger = Logger(subsystem: "com.jkrumm.iris", category: "thread")
  @ObservationIgnored private var beginTask: Task<Bool, Never>?
  /// A take is being stopped and sent: a new hold must wait, the capture is still busy with the last one.
  private var isEndingVoice = false
  /// The pictures that were in the bar when the take began: they come back if the take ends without being sent.
  private var stagedForTake: [PreparedPicture] = []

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
    draft = ""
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
    draft = ""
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
      case .sent(let memo):
        return memo
      case .queued:
        onNotice(.queued)
        return nil
      case .discarded:
        tray.restore(staged)
        // Nothing was recorded and the user did not cancel: say so. A too-short hold was told already.
        if !cancelled && !tooShort { onNotice(.tooShort) }
        return nil
      case .cutShort(let memo):
        onNotice(.cutShort)
        return memo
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
}
