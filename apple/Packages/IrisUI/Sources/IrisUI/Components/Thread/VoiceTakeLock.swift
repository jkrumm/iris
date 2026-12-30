/// Whether the voice take of ``ThreadReplyBar`` is a locked recording (tap the microphone, send button to end) rather than a hold.
///
/// A tap on the microphone starts the take like a hold does and, on release, locks it. The take is locked at once when the app
/// already reports it running (`holdStartedAt` set), else once it does. A take that fails to start never reports, so the request
/// would otherwise outlive it and lock the next, unrelated take: any other way of beginning a take drops it first.
struct VoiceTakeLock: Equatable {
  private var isRequested = false
  private(set) var isLocked = false
  /// The screen took the hold over (the scene left the foreground): the finger's release no longer ends the take.
  private var isDetached = false

  /// The microphone was tapped, not held: the take it began is to keep running. `isRunning` is whether the app reports it so far.
  mutating func lockRunning(isRunning: Bool) {
    if isRunning { isLocked = true } else { isRequested = true }
  }

  /// A take begins by a touch or by the VoiceOver action: never locked yet.
  mutating func beginUnlocked() {
    isRequested = false
    isLocked = false
    isDetached = false
  }

  /// The scene stopped being active while the take runs: a held take becomes a locked one, because its release may never come.
  mutating func detachHold(isRunning: Bool) {
    lockRunning(isRunning: isRunning)
    isDetached = true
  }

  /// The finger left the screen. `true` when the release ends the take (send or cancel); a tap locks it instead, and a release
  /// that arrives after `detachHold` does nothing.
  mutating func release(isTap: Bool, isRunning: Bool) -> Bool {
    if isDetached { return false }
    if isTap {
      lockRunning(isRunning: isRunning)
      return false
    }
    return true
  }

  /// The app reported whether a take is running.
  mutating func takeChanged(isRecording: Bool) {
    isLocked = isRecording && isRequested
    isRequested = false
  }
}
