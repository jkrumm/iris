import Foundation
import IrisCapture
import IrisCore

/// The stand-in for a memo this device has just handed to the outbox and the server has not answered for: what its conversation
/// opens on. It names no device (the server's memo always does), and the server's replaces it under the same id.
extension Memo {
  /// A take that just ended.
  nonisolated static func outgoingTake(_ id: MemoID, startedAt: Date) -> Memo {
    Memo(
      id: id.wireID, mode: .hermes, device: "", startedAt: startedAt, state: .receiving, createdAt: startedAt,
      updatedAt: startedAt)
  }

  /// A typed memo, whose words are its transcript.
  nonisolated static func outgoingText(_ submission: TextSubmission) -> Memo {
    Memo(
      id: submission.id.wireID, mode: submission.mode, device: "", startedAt: submission.startedAt, state: .transcribed,
      transcript: submission.text.isEmpty ? nil : submission.text, threadId: submission.threadId,
      preset: submission.preset, isTyped: true, createdAt: submission.startedAt, updatedAt: submission.startedAt)
  }

  /// A stand-in the server has not answered for yet.
  nonisolated var isOutgoing: Bool { device.isEmpty }
}
