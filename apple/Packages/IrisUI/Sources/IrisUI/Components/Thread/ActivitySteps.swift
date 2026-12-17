import Foundation
import IrisCore
import SwiftUI

/// One step of a turn as the thread draws it: the words are final (the app words a step whose server sent none).
public struct ActivityStep: Equatable, Sendable, Identifiable {
  public typealias State = LiveStep.State

  /// The step's number; a grouped row keeps its first step's.
  public var id: Int
  public var kind: ToolKind
  public var state: State
  /// What the agent did, or for a line between tools (`.commentary`) what it said.
  public var title: String
  public var detail: String?
  /// How long the tool ran, summed over a group; `nil` while it runs or when unknown.
  public var seconds: Double?
  /// How many steps this row stands for: 1, more when the same title came in a row.
  public var count: Int

  public var isCommentary: Bool { kind == .commentary }

  public init(
    id: Int, kind: ToolKind, state: State = .done, title: String, detail: String? = nil, seconds: Double? = nil,
    count: Int = 1
  ) {
    self.id = id
    self.kind = kind
    self.state = state
    self.title = title
    self.detail = detail
    self.seconds = seconds
    self.count = count
  }

  /// A live step; `label` words the tool of a step whose server sent no title.
  public init(_ step: LiveStep, label: (String) -> String) {
    self.init(
      id: step.id, kind: step.kind, state: step.state, title: Self.words(step.title, step.tool, label),
      detail: step.detail, seconds: step.ms.map { Double($0) / 1_000 })
  }

  /// A step of a finished reply.
  public init(_ step: AgentStep, label: (String) -> String) {
    self.init(LiveStep(step), label: label)
  }

  private static func words(_ title: String?, _ tool: String, _ label: (String) -> String) -> String {
    guard let title, !title.isEmpty else { return label(tool) }
    return title
  }
}

extension Array where Element == ActivityStep {
  /// Steps with the same title in a row become one with a count; its time is the sum, its state and detail the last one's (a
  /// failed step says so only when it was the latest). A line between tools stays a line and ends a group.
  public func grouped() -> [ActivityStep] {
    var rows: [ActivityStep] = []
    for step in self {
      guard var last = rows.last, !step.isCommentary, !last.isCommentary, last.title == step.title else {
        rows.append(step)
        continue
      }
      last.count += step.count
      last.state = step.state
      last.detail = step.detail ?? last.detail
      if last.seconds != nil || step.seconds != nil { last.seconds = (last.seconds ?? 0) + (step.seconds ?? 0) }
      rows[rows.count - 1] = last
    }
    return rows
  }

  /// The tools among the steps, a line between them not counted (a grouped row counts as its `count`).
  public var stepCount: Int { filter { !$0.isCommentary }.reduce(0) { $0 + $1.count } }
}

/// The last steps of a running turn: what is drawn while it works.
public struct ActivityDigest: Equatable, Sendable {
  /// The tools shown with the lines between them; the earlier ones are `hiddenCount`.
  public var rows: [ActivityStep]
  /// How many steps came before `rows`.
  public var hiddenCount: Int

  /// How many steps stay in view.
  public static let visibleSteps = 3

  public init(_ steps: [ActivityStep], limit: Int = ActivityDigest.visibleSteps) {
    let grouped = steps.grouped()
    let toolRows = grouped.indices.filter { !grouped[$0].isCommentary }
    guard toolRows.count > limit else {
      rows = grouped
      hiddenCount = 0
      return
    }
    let first = toolRows[toolRows.count - limit]
    rows = Array(grouped[first...])
    hiddenCount = grouped[..<first].filter { !$0.isCommentary }.reduce(0) { $0 + $1.count }
  }
}

/// A turn that is still working: its steps and the clock.
public struct ActivityLive: Equatable, Sendable {
  public var steps: [ActivityStep]
  /// When the turn started; `nil` when unknown (no header time then).
  public var startedAt: Date?
  /// Stops the header's clock at this instant (the snapshot tests).
  public var timerFrozenAt: Date?

  public init(steps: [ActivityStep], startedAt: Date? = nil, timerFrozenAt: Date? = nil) {
    self.steps = steps
    self.startedAt = startedAt
    self.timerFrozenAt = timerFrozenAt
  }

  public var digest: ActivityDigest { ActivityDigest(steps) }

  /// The step that runs now, else the last tool.
  public var current: ActivityStep? {
    let tools = steps.grouped().filter { !$0.isCommentary }
    return tools.last { $0.state == .running } ?? tools.last
  }
}

/// What a finished reply did: the one quiet line above it and the list that line opens.
public struct ActivityRecap: Equatable, Sendable {
  public var steps: [ActivityStep]
  /// The tools of a reply from before steps existed (no titles, no times): all there is to say.
  public var toolNames: [String]
  /// What the steps took together, when they say.
  public var seconds: Double?
  /// The list starts open (the snapshot tests; the app never sets it).
  public var startsOpen: Bool

  public init(steps: [ActivityStep] = [], toolNames: [String] = [], startsOpen: Bool = false) {
    self.steps = steps
    self.toolNames = toolNames
    let times = steps.filter { !$0.isCommentary }.compactMap(\.seconds)
    seconds = times.isEmpty ? nil : times.reduce(0, +)
    self.startsOpen = startsOpen
  }

  /// Nothing to say: no step and no tool.
  public var isEmpty: Bool { stepCount == 0 && toolNames.isEmpty }
  public var stepCount: Int { steps.stepCount }
  /// The line opens a list only when there are steps to list.
  public var canOpen: Bool { stepCount > 0 }
}

/// The words of the steps that need a number formatted.
public enum ActivityText {
  /// How long a step or a turn took: `0.4 s`, `3.2 s` below ten seconds, `42 s`, `1 min 5 s`. The units read the same in English and
  /// German; only the decimal mark follows `locale`.
  public static func duration(_ seconds: Double, locale: Locale = .current) -> String {
    let value = max(0, seconds)
    guard (value * 10).rounded() >= 100 else {
      let tenths = max(0.1, value).formatted(.number.precision(.fractionLength(1)).locale(locale))
      return "\(tenths) s"
    }
    let whole = Int(value.rounded())
    guard whole >= 60 else { return "\(whole) s" }
    let rest = whole % 60
    return rest == 0 ? "\(whole / 60) min" : "\(whole / 60) min \(rest) s"
  }
}

/// How often VoiceOver hears a new step: at most once in `interval` seconds, the latest step when the wait ends.
public enum AnnouncementPacing {
  public static let interval: TimeInterval = 5

  /// How long to wait before announcing, given when the last announcement was made.
  public static func delay(since last: Date?, now: Date) -> TimeInterval {
    guard let last else { return 0 }
    return min(interval, max(0, interval - now.timeIntervalSince(last)))
  }
}

/// What VoiceOver was last told about the steps, kept by the list that holds the turns (not by a bubble: the working bubble gives
/// way to the streaming one, and a new bubble must not say the same step again). A step is the same step by its turn and its
/// number, not by its words or by how long ago it was said: the same title in a later turn is a new step.
@MainActor
public final class StepAnnouncer {
  private var lastAt: Date?
  private var lastStep: String?

  public init() {}

  /// This announcer as the bubbles of one turn (a memo's id; `nil` for a turn without one) use it.
  public func scoped(to turn: String?) -> StepAnnouncement {
    StepAnnouncement(announcer: self, turn: turn ?? "")
  }

  /// How long to wait before saying step `key`, or `nil` when it was the last thing said.
  func wait(for key: String, now: Date) -> TimeInterval? {
    guard key != lastStep else { return nil }
    return AnnouncementPacing.delay(since: lastAt, now: now)
  }

  /// Tells `post` the step's title, but not sooner than the pacing allows. A step that comes meanwhile cancels the caller's task and
  /// the next call waits out what is left, so the latest step is the one that is heard.
  func announce(
    _ title: String, key: String, now: () -> Date = Date.init,
    post: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
  ) async {
    guard let wait = wait(for: key, now: now()) else { return }
    if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
    guard !Task.isCancelled else { return }
    lastAt = now()
    lastStep = key
    post(title)
  }
}

/// A `StepAnnouncer` bound to one turn: what a bubble is given.
@MainActor
public struct StepAnnouncement {
  let announcer: StepAnnouncer
  let turn: String

  func announce(_ step: ActivityStep) async {
    await announcer.announce(step.title, key: "\(turn)/\(step.id)")
  }
}
