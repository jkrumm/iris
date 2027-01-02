import Foundation

/// The Mac's side of a call. It has no system call screen (no CallKit), so every request is granted and answered at once, and
/// nothing outside the app ends, mutes or holds the call.
@MainActor
final class MacCallSystem: CallSystem {
  weak var handler: (any CallSystemHandler)?

  func start(id: UUID, name: String) async throws {
    handler?.systemAudioChanged(isActive: true)
  }

  func reportConnected(id: UUID) {}

  func reportEnded(id: UUID, failed: Bool) {
    handler?.systemAudioChanged(isActive: false)
  }

  func requestEnd(id: UUID) async throws {
    handler?.systemAudioChanged(isActive: false)
    handler?.systemEnded()
  }

  func requestMute(id: UUID, muted: Bool) async throws {
    handler?.systemMuted(muted)
  }
}
