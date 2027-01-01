import Foundation

/// A voice reply being started: it continues `threadId`, and the memo is created in `mode`.
public struct VoiceReplyRequest: Equatable, Sendable {
  public let threadId: String
  public let mode: MemoMode
  /// The preset the user picked for this reply (`GET /v1/presets`); `nil` leaves the conversation's own.
  public let preset: String?
  /// The pictures staged in the bar when the take began: they go with the take, which is not completed before they are up.
  public let pictures: [PreparedPicture]

  public init(threadId: String, mode: MemoMode, preset: String? = nil, pictures: [PreparedPicture] = []) {
    self.threadId = threadId
    self.mode = mode
    self.preset = preset
    self.pictures = pictures
  }
}

/// What of a take that went on did not make it.
public struct VoiceReplyLoss: Equatable, Sendable {
  /// The recorder gave up mid-take: only what it had is in the memo.
  public var cutShort: Bool
  /// Pictures of the bar that could not join the take.
  public var missingPictures: [PreparedPicture]

  public init(cutShort: Bool = false, missingPictures: [PreparedPicture] = []) {
    self.cutShort = cutShort
    self.missingPictures = missingPictures
  }
}

/// A take the outbox keeps: its memo id and when it began, which a screen shows it by until the server has it.
public struct OutboxedTake: Equatable, Sendable {
  public var memoID: String
  public var startedAt: Date

  public init(memoID: String, startedAt: Date) {
    self.memoID = memoID
    self.startedAt = startedAt
  }
}

/// How a voice take ended.
public enum VoiceReplyOutcome: Equatable, Sendable {
  /// Cancelled, or nothing was said: nothing is sent.
  case discarded
  /// The server has the memo (the recording is still on its way up).
  case sent(Memo, VoiceReplyLoss = VoiceReplyLoss())
  /// The server has it, with no memo this build can read.
  case delivered(VoiceReplyLoss = VoiceReplyLoss())
  /// Recorded and kept in the outbox; it goes out by itself.
  case queued(OutboxedTake, VoiceReplyLoss = VoiceReplyLoss())
  /// Recorded and kept in the outbox, but the server refused it: it waits for the user, with the server's reason.
  case stalled(OutboxedTake, reason: String, VoiceReplyLoss = VoiceReplyLoss())
  /// The recorder failed before anything was kept: the take is lost, and the user is told so.
  case recordingFailed
}

/// The capture port of a conversation screen: one take bound to a thread. Production is the app's outbox-backed capture (the
/// real recorder through the outbox; `-IrisFakeCapture` runs the same stack on fake audio), and an unconfigured build has
/// ``UnavailableVoiceReplyCapture``. Main-actor, so the app's main-actor class conforms without ceremony.
@MainActor
public protocol VoiceReplyCapture {
  /// `false` while nothing can record; the hold-to-talk control is then disabled.
  var isAvailable: Bool { get }
  /// Starts a take for the request.
  func begin(_ request: VoiceReplyRequest) async throws
  /// Ends the take. Cancelled: nothing is sent and the outcome is `.discarded`.
  func end(cancelled: Bool) async throws -> VoiceReplyOutcome
  /// Where a picture added while the take records goes (it is queued at once); `nil` when this capture takes none.
  var pictureSink: (any AttachmentSink)? { get }
}

extension VoiceReplyCapture {
  public var pictureSink: (any AttachmentSink)? { nil }
}

public struct UnavailableVoiceReplyCapture: VoiceReplyCapture {
  public init() {}
  public var isAvailable: Bool { false }
  public func begin(_ request: VoiceReplyRequest) async throws {}
  public func end(cancelled: Bool) async throws -> VoiceReplyOutcome { .discarded }
}
