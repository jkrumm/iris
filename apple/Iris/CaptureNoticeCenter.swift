import Foundation
import IrisCapture
import UserNotifications
import os

/// Where the notices go: the system's notification center, or a record of them.
protocol CaptureNoticePoster {
  /// Replaces a notice with the same id.
  func post(_ notice: CaptureNotice, after delay: TimeInterval?) async
  /// Takes back what is pending and what was delivered.
  func remove(_ notices: [CaptureNotice])
}

/// Tells the user with local notifications that a recording stands still or a memo is stuck. It follows the session and the queue
/// themselves and needs no screen: a take started from the Lock Screen has none.
final class CaptureNoticeCenter {
  private let poster: any CaptureNoticePoster
  private var take = TakeState.idle
  /// The items stalled at the last look at the queue; `nil` until it was read once.
  private(set) var told: Set<String>?
  /// Both run as long as this object, which they hold weakly.
  private var takeFollower: Task<Void, Never>?
  private var queueFollower: Task<Void, Never>?

  /// No take survives a launch, so what an earlier process scheduled for one goes.
  init(poster: any CaptureNoticePoster) {
    self.poster = poster
    poster.remove(CaptureNotice.ofPause)
  }

  deinit {
    takeFollower?.cancel()
    queueFollower?.cancel()
  }

  /// Follows the takes of `session`, this one and every later one. Called wherever a take starts; again changes nothing.
  func follow(_ session: CaptureSession) {
    guard takeFollower == nil else { return }
    takeFollower = Task { [weak self] in
      for await next in await session.updates() {
        guard let self else { return }
        let changes = CaptureNoticeChange.changes(from: take, to: next)
        take = next
        await apply(changes)
      }
    }
  }

  /// Follows the queue as soon as it is open. Called once, by the composition root.
  func follow(queueOf stack: CaptureStack, _ queue: any QueuedItemSource) {
    guard queueFollower == nil else { return }
    queueFollower = Task { [weak self] in
      // A closed queue reads as empty, which would make every item it holds look new later.
      for await _ in await stack.openings() { break }
      let changes = await queue.changes()
      await self?.look(at: queue)
      for await _ in changes {
        guard let self else { return }
        await look(at: queue)
      }
    }
  }

  private func look(at queue: any QueuedItemSource) async {
    let stalled = Set(await queue.queuedItems().filter(\.isStuck).map(\.id))
    let changes = CaptureNoticeChange.changes(told: told, stalled: stalled)
    told = stalled
    await apply(changes)
  }

  private func apply(_ changes: [CaptureNoticeChange]) async {
    for change in changes {
      switch change {
      case .post(let notice, let delay): await poster.post(notice, after: delay)
      case .remove(let notices): poster.remove(notices)
      }
    }
  }
}

final class SystemCaptureNoticePoster: CaptureNoticePoster {
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "capture-notice")
  private var center: UNUserNotificationCenter { .current() }

  func post(_ notice: CaptureNotice, after delay: TimeInterval?) async {
    let content = UNMutableNotificationContent()
    content.body = notice.text
    content.sound = .default
    content.userInfo = [CaptureNotice.userInfoKey: true]
    let trigger = delay.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }
    do {
      try await center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: trigger))
    } catch {
      logger.error("notice not posted: \(String(describing: error), privacy: .public)")
    }
  }

  func remove(_ notices: [CaptureNotice]) {
    let ids = notices.map(\.id)
    center.removePendingNotificationRequests(withIdentifiers: ids)
    center.removeDeliveredNotifications(withIdentifiers: ids)
  }
}

/// Keeps what would be on the phone (`-IrisFakeCapture` and the tests): no notification center is touched.
final class RecordingCaptureNoticePoster: CaptureNoticePoster {
  /// The delay of every notice that is pending or delivered; `nil` was posted at once.
  private(set) var notices: [CaptureNotice: TimeInterval?] = [:]
  private(set) var postCount = 0

  func post(_ notice: CaptureNotice, after delay: TimeInterval?) async {
    notices.updateValue(delay, forKey: notice)
    postCount += 1
  }

  func remove(_ removed: [CaptureNotice]) {
    for notice in removed { notices.removeValue(forKey: notice) }
  }
}
