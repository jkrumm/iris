import Foundation
import IrisCapture

/// A local notification about a recording that stands still or a memo that is stuck. It names no memo and holds none of its text.
nonisolated enum CaptureNotice: Hashable, Sendable {
  case paused
  case stillPaused
  case stopped
  /// A queued item that stalled, by its id.
  case stalled(String)

  /// Marks the notification as one of these in its `userInfo` (``NotificationRoute`` shows none of them over the open app).
  static let userInfoKey = "captureNotice"
  /// Longer than a Siri request, so that one raises no banner.
  static let pausedDelay: TimeInterval = 20
  static let stillPausedDelay: TimeInterval = 600
  /// What a pause schedules.
  static let ofPause: [CaptureNotice] = [.paused, .stillPaused]

  var id: String {
    switch self {
    case .paused: "capture.paused"
    case .stillPaused: "capture.still-paused"
    case .stopped: "capture.stopped"
    case .stalled(let item): "capture.stalled.\(item)"
    }
  }

  var text: String {
    switch self {
    case .paused: String(localized: "Recording paused", comment: "Notification: a call or Siri paused the recording")
    case .stillPaused:
      String(localized: "Still paused", comment: "Notification: the recording is paused for ten minutes")
    case .stopped:
      String(
        localized: "The recording stopped. Open Iris to send it.",
        comment: "Notification: a paused recording could not go on")
    case .stalled: String(localized: "A memo could not be sent", comment: "Notification: a queued memo is stuck")
    }
  }
}

/// What to do with the notifications after a change of the take or the queue. Pure; ``CaptureNoticeCenter`` carries it out.
nonisolated enum CaptureNoticeChange: Equatable, Sendable {
  /// Now, or with iOS after `after` seconds (it fires while the app is suspended).
  case post(CaptureNotice, after: TimeInterval?)
  /// Pending and delivered.
  case remove([CaptureNotice])

  /// From one snapshot of the take to the next one seen. Snapshots in between may be missing, and one may repeat with nothing
  /// changed but the microphone's name.
  static func changes(from previous: TakeState, to next: TakeState) -> [CaptureNoticeChange] {
    var changes: [CaptureNoticeChange] = []
    if previous.phase == .failed, next.phase != .failed { changes.append(.remove([.stopped])) }
    if previous.pause != next.pause || previous.memoID != next.memoID {
      if previous.pause != nil { changes.append(.remove(CaptureNotice.ofPause)) }
      switch next.pause {
      case nil: break
      case .user: changes.append(.post(.stillPaused, after: CaptureNotice.stillPausedDelay))
      case .system:
        changes.append(.post(.paused, after: CaptureNotice.pausedDelay))
        changes.append(.post(.stillPaused, after: CaptureNotice.stillPausedDelay))
      }
    }
    if previous.phase == .paused, next.phase == .failed { changes.append(.post(.stopped, after: nil)) }
    return changes
  }

  /// One notice per stalled item, gone with the item or its retry. `told` are the items stalled at the last look; `nil` at the
  /// first one, whose stalled items count as told.
  static func changes(told: Set<String>?, stalled: Set<String>) -> [CaptureNoticeChange] {
    guard let told else { return [] }
    let gone = told.subtracting(stalled).sorted().map(CaptureNotice.stalled)
    let new = stalled.subtracting(told).sorted()
    return (gone.isEmpty ? [] : [.remove(gone)]) + new.map { .post(.stalled($0), after: nil) }
  }
}
