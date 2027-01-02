import Foundation

/// What the phone's call system asks of the app: the Lock Screen, the Dynamic Island, a car or headset button, a telephone call
/// that comes in.
@MainActor
protocol CallSystemHandler: AnyObject {
  /// The system activated or deactivated the audio session of the call.
  func systemAudioChanged(isActive: Bool)
  /// The owner ended the call from the system's side (Lock Screen, headset button, car).
  func systemEnded()
  func systemMuted(_ muted: Bool)
  /// A telephone call took the line, or gave it back.
  func systemHeld(_ held: Bool)
  /// The system dropped every call (a media services reset): the call is over.
  func systemReset()
}

enum CallSystemError: Error, Equatable {
  /// The system refused the call: another call holds the line, or calls are restricted.
  case refused
}

/// How the system is told of the call (CallKit). A port: UI tests and the simulator run `FakeCallSystem`, which acts at once.
@MainActor
protocol CallSystem: AnyObject {
  var handler: (any CallSystemHandler)? { get set }
  /// Reports an outgoing call named `name` and asks the system to start it. Throws `CallSystemError.refused`.
  func start(id: UUID, name: String) async throws
  /// The media is connected: the system's call screen starts its timer.
  func reportConnected(id: UUID)
  /// The call ended on the app's side (the server's cap, the provider, a lost connection), not through the system.
  func reportEnded(id: UUID, failed: Bool)
  /// The owner ends the call in the app: the system ends it and tells `systemEnded()`.
  func requestEnd(id: UUID) async throws
  func requestMute(id: UUID, muted: Bool) async throws
}

/// The call system of the simulator and the tests: every request is granted and answered at once, as the real one does.
@MainActor
final class FakeCallSystem: CallSystem {
  weak var handler: (any CallSystemHandler)?
  /// `start` throws `refused`, as with a telephone call running.
  var refusesStart = false
  /// What reached the system, in order, for a test to read.
  private(set) var log: [String] = []
  /// `start` waits for `releaseStart()`, as the system does while its call screen opens.
  var holdsStart = false
  private var startGate: CheckedContinuation<Void, Never>?

  func releaseStart() {
    startGate?.resume()
    startGate = nil
  }

  func start(id: UUID, name: String) async throws {
    log.append("start")
    if holdsStart { await withCheckedContinuation { startGate = $0 } }
    if refusesStart { throw CallSystemError.refused }
    handler?.systemAudioChanged(isActive: true)
  }

  func reportConnected(id: UUID) { log.append("connected") }

  func reportEnded(id: UUID, failed: Bool) {
    log.append(failed ? "ended.failed" : "ended")
    handler?.systemAudioChanged(isActive: false)
  }

  func requestEnd(id: UUID) async throws {
    log.append("end")
    handler?.systemAudioChanged(isActive: false)
    handler?.systemEnded()
  }

  func requestMute(id: UUID, muted: Bool) async throws {
    log.append(muted ? "mute" : "unmute")
    handler?.systemMuted(muted)
  }

  /// A telephone call arrives and is answered with the line held, or hands the line back.
  func hold(_ held: Bool) {
    handler?.systemAudioChanged(isActive: !held)
    handler?.systemHeld(held)
  }
}
