import Foundation
import IrisCapture
import IrisCore
import os

/// A take recorded through the capture session and handed to the outbox: the memo is created when the take starts, the
/// segments go up while it runs, `complete` follows the stop. Under `-IrisFakeCapture` the same code runs on fake audio;
/// `claim` runs first thing in `begin`, before any `await` (the app sets its capture flag and pauses playback there: the
/// microphone must never hear it) and `release` once the session has ended or never began; `onBegan` / `willEnd` let the
/// fake composition feed its silent microphone.
final class OutboxVoiceReplyCapture: VoiceReplyCapture, AttachmentSink {
  private let stack: CaptureStack
  private let service: OutboxService
  private let isRecorderAvailable: Bool
  private let requestPermission: @Sendable () async -> Bool
  private let claim: () -> Int
  private let release: (_ claim: Int) async -> Void
  private let onBegan: () -> Void
  private let willEnd: () async -> Void
  /// A call with Hermes runs: a take and a call never run together, so a hold refuses before it claims anything.
  private let isBlocked: () -> Bool
  /// Tells the user when the take stands still.
  private let notices: CaptureNoticeCenter?
  private var held = 0
  /// Background time for the last seconds of a stopped take.
  private let holds: SendHolds
  /// The on-device recognizer behind the words of a reply to a chat (its card's Edit); `nil` offers no words.
  private let previewSource: LivePreviewSource?
  private(set) var preview: LivePreviewModel?
  /// The take whose `complete` is held back while its card counts down.
  private var heldTake: (memoID: MemoID, startedAt: Date, loss: VoiceReplyLoss)?
  /// The memo of the take in progress and the queue keys of the pictures given to it, by picture, for taking one back.
  private var takeMemo: MemoID?
  private var pictureKeys: [UUID: SegmentKey] = [:]
  /// The pictures of the request that could not join the take.
  private var missingPictures: [PreparedPicture] = []
  private(set) var requests: [VoiceReplyRequest] = []
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "capture")

  init(
    stack: CaptureStack, service: OutboxService, isAvailable: Bool = true,
    requestPermission: @escaping @Sendable () async -> Bool = { true }, claim: @escaping () -> Int = { 0 },
    release: @escaping (_ claim: Int) async -> Void = { _ in }, onBegan: @escaping () -> Void = {},
    willEnd: @escaping () async -> Void = {}, isBlocked: @escaping () -> Bool = { false },
    notices: CaptureNoticeCenter? = nil, holds: SendHolds = .system, preview: LivePreviewSource? = nil
  ) {
    previewSource = preview
    self.holds = holds
    self.stack = stack
    self.service = service
    isRecorderAvailable = isAvailable
    self.requestPermission = requestPermission
    self.claim = claim
    self.release = release
    self.onBegan = onBegan
    self.willEnd = willEnd
    self.isBlocked = isBlocked
    self.notices = notices
  }

  var isAvailable: Bool { isRecorderAvailable }

  var pictureSink: (any AttachmentSink)? { self }

  // MARK: AttachmentSink

  /// A picture added while the take records goes into the outbox at once, for the take's memo.
  func attach(_ picture: PreparedPicture) async -> Bool {
    guard let memoID = takeMemo, let key = await service.attach(picture, toTake: memoID) else { return false }
    pictureKeys[picture.id] = key
    return true
  }

  func detach(_ picture: PreparedPicture) async {
    guard let key = pictureKeys.removeValue(forKey: picture.id) else { return }
    await service.detach(key)
  }

  func begin(_ request: VoiceReplyRequest) async throws {
    DeviceLog.shared.commandSource = "thread"
    guard !isBlocked() else { throw StartMemoError.callRunning }
    let mine = claim()
    held = mine
    do {
      requests.append(request)
      guard await requestPermission() else { throw CaptureError.sessionFailure("microphone access was denied") }
      let session = try await stack.session()
      let memoID = try await session.start(
        TakeRequest(
          mode: request.mode.rawValue, threadID: request.threadId, holdToTalk: true,
          title: String(localized: "Voice reply", comment: "Outbox row of a recorded reply"), preset: request.preset,
          to: request.to?.outbox))
      takeMemo = memoID
      // Only a reply to a chat has a card that shows words. Display and Edit only, as the take screen's preview.
      if request.to?.outbox != nil {
        let heard = LivePreviewModel(source: previewSource, limit: .max)
        heard.begin(memo: memoID)
        preview = heard
      }
      notices?.follow(session)
      pictureKeys = [:]
      missingPictures = []
      for picture in request.pictures {
        if let key = await service.attach(picture, toTake: memoID) {
          pictureKeys[picture.id] = key
        } else {
          missingPictures.append(picture)
          logger.error("a staged picture could not be queued with the take")
        }
      }
    } catch {
      await release(mine)
      throw error
    }
    onBegan()
  }

  func end(cancelled: Bool) async throws -> VoiceReplyOutcome {
    try await end(cancelled: cancelled, holding: false)
  }

  func end(cancelled: Bool, holding: Bool) async throws -> VoiceReplyOutcome {
    // swiftlint:disable:previous cyclomatic_complexity - one decision in order, a split for the number alone hides it
    let heard = preview
    preview = nil
    defer { heard?.end() }
    // Before the first await: the app may be suspended as soon as this yields.
    let hold = holds.hold()
    let mine = held
    // From here a picture can no longer join the take.
    let ending = takeMemo
    takeMemo = nil
    pictureKeys = [:]
    await willEnd()
    let session: CaptureSession
    do {
      session = try await stack.session()
    } catch {
      hold.end()
      await release(mine)
      throw error
    }
    if cancelled {
      // The memo of a cancelled reply may already exist on the server (it is deleted there): History must not show it.
      let id = await session.cancel()
      if let id { hold.end(whenSent: id, by: stack) } else { hold.end() }
      await release(mine)
      if let id { await service.created.forget(id.wireID) }
      return .discarded
    }
    // Held before the stop, which queues the `complete`.
    if holding, let ending { await (try? await stack.outbox())?.holdCompletion(ending) }
    let result: TakeResult?
    do {
      result = try await session.stop()
    } catch CaptureError.recordingFailed(let reason) {
      hold.end()
      await release(mine)
      logger.error("voice take lost, the recorder failed: \(reason, privacy: .public)")
      return .recordingFailed
    } catch {
      hold.end()
      await release(mine)
      throw error
    }
    if let result { hold.end(whenSent: result.memoID, by: stack) } else { hold.end() }
    await release(mine)
    guard let result else { return .discarded }
    if let failure = result.failure {
      logger.error("voice take cut short, the recorder failed: \(failure, privacy: .public)")
    }
    let loss = VoiceReplyLoss(cutShort: result.failure != nil, missingPictures: missingPictures)
    guard !holding else {
      heldTake = (result.memoID, result.startedAt, loss)
      return .held(words: heard.flatMap(Self.words))
    }
    return await outcome(of: result.memoID, startedAt: result.startedAt, loss: loss)
  }

  func sendHeld() async throws -> VoiceReplyOutcome {
    guard let take = heldTake else { return .discarded }
    heldTake = nil
    let hold = holds.hold()
    await (try await stack.outbox()).releaseCompletion(take.memoID)
    hold.end(whenSent: take.memoID, by: stack)
    return await outcome(of: take.memoID, startedAt: take.startedAt, loss: take.loss)
  }

  func dropHeld() async {
    guard let take = heldTake else { return }
    heldTake = nil
    await service.discard(take.memoID)
  }

  private static func words(_ heard: LivePreviewModel) -> String? {
    let text = [heard.finalized, heard.volatile].filter { !$0.isEmpty }.joined(separator: " ")
    return text.isEmpty ? nil : text
  }

  private func outcome(of memoID: MemoID, startedAt: Date, loss: VoiceReplyLoss) async -> VoiceReplyOutcome {
    let kept = OutboxedTake(memoID: memoID.wireID, startedAt: startedAt)
    switch await service.awaitCreated(memoID) {
    case .sent(let memo): return .sent(memo, loss)
    case .queued, .refused: return .queued(kept, loss)
    case .delivered: return .delivered(loss)
    case .stalled(let reason): return .stalled(kept, reason: reason, loss)
    }
  }
}
