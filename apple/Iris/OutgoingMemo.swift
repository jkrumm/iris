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

  /// A typed memo, whose words are its transcript. Pictures alone are named as the queue names them, so the message has a
  /// bubble.
  nonisolated static func outgoingText(_ submission: TextSubmission) -> Memo {
    let words =
      submission.text.isEmpty && !submission.pictures.isEmpty
      ? OutboxService.picturesTitle(submission.pictures.count) : submission.text
    return outgoingText(
      submission.id, words: words, mode: submission.mode, threadId: submission.threadId, preset: submission.preset,
      startedAt: submission.startedAt)
  }

  nonisolated static func outgoingText(
    // swiftlint:disable:previous function_parameter_count - each argument is a separate collaborator
    _ id: MemoID, words: String, mode: MemoMode, threadId: String?, preset: String?, startedAt: Date
  ) -> Memo {
    Memo(
      id: id.wireID, mode: mode, device: "", startedAt: startedAt, state: .transcribed,
      transcript: words.isEmpty ? nil : words, threadId: threadId, preset: preset, isTyped: true, createdAt: startedAt,
      updatedAt: startedAt)
  }

  /// A stand-in the server has not answered for yet.
  nonisolated var isOutgoing: Bool { device.isEmpty }
}
