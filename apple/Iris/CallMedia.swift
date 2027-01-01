import Foundation

/// How loud each side of the call is right now, 0...1 (already scaled for a meter: speech sits well above 0.1).
struct CallLevels: Equatable, Sendable {
  var you: Float = 0
  var hermes: Float = 0
}

/// What the media path reports on its own.
enum CallMediaEvent: Equatable, Sendable {
  /// Audio flows between the phone and the voice provider.
  case connected
  /// The path is gone (ICE failed or closed); the reason is for the log, not for words.
  case lost(String)
}

enum CallMediaError: Error, Equatable {
  case audioSession(String)
  case offer(String)
  case answer(String)
}

/// The phone's side of a call's audio: a peer connection to the voice provider, whose SDP answer the server brings. A port, so the
/// call model runs in tests and previews on `FakeCallMedia`, and the WebRTC package is imported in one file only.
@MainActor
protocol CallMedia: AnyObject {
  /// `connected` and `lost`, from the moment the answer is applied; ends when the media closes.
  var events: AsyncStream<CallMediaEvent> { get }
  /// Sets the audio session up for a voice call, before the system activates it. The audio unit starts only once
  /// `setAudioEnabled(_:)` is told the system activated the session (CallKit owns the session's lifetime).
  func configureAudioSession() throws
  /// The SDP offer with its ICE candidates gathered.
  func makeOffer() async throws -> String
  func apply(answer: String) async throws
  func setMuted(_ muted: Bool)
  /// Speaker on, or the earpiece (or whatever route the system chose, a Bluetooth headset included).
  func setSpeaker(_ on: Bool)
  /// The system activated or deactivated the audio session (CallKit's `didActivate` / `didDeactivate`).
  func setAudioEnabled(_ enabled: Bool)
  func sampleLevels() async -> CallLevels
  /// Sounds a tone to the owner on the call's route; it never goes into the microphone's track. False when it did not play.
  func play(_ tone: CallTone) -> Bool
  func stopTone()
  func close()
}

/// A call's media without a network or a microphone: connects a moment after the answer, levels as scripted. `-IrisFakeCapture`
/// runs every call on it.
@MainActor
final class FakeCallMedia: CallMedia {
  let events: AsyncStream<CallMediaEvent>
  private let continuation: AsyncStream<CallMediaEvent>.Continuation
  private var connecting: Task<Void, Never>?

  /// What the next `sampleLevels()` answers.
  var levels: CallLevels
  /// How long after the answer the media is connected; `nil` never connects.
  var connectsAfter: Duration?
  /// The matching step fails with this.
  var failure: CallMediaError?

  private(set) var isMuted = false
  private(set) var isSpeaker = false
  private(set) var isAudioEnabled = false
  private(set) var isConfigured = false
  private(set) var appliedAnswer: String?
  private(set) var isClosed = false
  /// As on the device, there is no track to mute before the offer.
  private var hasTrack = false
  /// Sounds the tones for real: the simulator's calls. A test reads `tones` instead.
  private let tonePlayer: CallTonePlayer?
  private(set) var tones: [CallTone] = []
  private(set) var isToneSounding = false

  init(
    levels: CallLevels = CallLevels(), connectsAfter: Duration? = .milliseconds(150),
    tonePlayer: CallTonePlayer? = nil
  ) {
    self.tonePlayer = tonePlayer
    self.levels = levels
    self.connectsAfter = connectsAfter
    (events, continuation) = AsyncStream.makeStream(of: CallMediaEvent.self)
  }

  func configureAudioSession() throws {
    if case .audioSession = failure, let failure { throw failure }
    isConfigured = true
  }

  func makeOffer() async throws -> String {
    if case .offer = failure, let failure { throw failure }
    hasTrack = true
    return "v=0\r\ns=-\r\nt=0 0\r\n"
  }

  func apply(answer: String) async throws {
    if case .answer = failure, let failure { throw failure }
    appliedAnswer = answer
    guard let delay = connectsAfter else { return }
    connecting = Task { [continuation] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      continuation.yield(.connected)
    }
  }

  /// A test ends the path as the network would.
  func lose(_ reason: String = "ice_failed") {
    continuation.yield(.lost(reason))
  }

  func setMuted(_ muted: Bool) {
    guard hasTrack else { return }
    isMuted = muted
  }
  func setSpeaker(_ on: Bool) { isSpeaker = on }
  func setAudioEnabled(_ enabled: Bool) { isAudioEnabled = enabled }

  func sampleLevels() async -> CallLevels {
    isMuted ? CallLevels(you: 0, hermes: levels.hermes) : levels
  }

  func play(_ tone: CallTone) -> Bool {
    tones.append(tone)
    isToneSounding = true
    return tonePlayer?.play(tone) ?? true
  }

  func stopTone() {
    isToneSounding = false
    tonePlayer?.stop()
  }

  func close() {
    stopTone()
    isClosed = true
    connecting?.cancel()
    continuation.finish()
  }
}
