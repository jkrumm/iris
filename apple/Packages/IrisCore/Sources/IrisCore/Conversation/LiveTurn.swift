import Foundation

/// What a step is, as far as the screens draw it: they pick its glyph from this. The wire name is the Iris action name, so a
/// skill and a tool cannot be told apart and both are `other`.
public enum ToolKind: Equatable, Sendable {
  case terminal, web, commentary, other

  public init(tool: String) {
    switch tool {
    case "terminal": self = .terminal
    case "web": self = .web
    case "commentary": self = .commentary
    default: self = .other
    }
  }
}

/// One step of the turn that is running, from `memo.activity` events and, after a reconnect, from the memo detail's `activity`.
/// `title` and `detail` are the server's words; both are `nil` for a server from before steps, then the app words the `tool`.
public struct LiveStep: Equatable, Sendable, Identifiable {
  public enum State: Equatable, Sendable {
    case running, done, failed

    /// The wire's `state`: a start (`started`, absent, or one a later server adds) is running.
    init(wire: String?) {
      switch wire {
      case "done": self = .done
      case "failed": self = .failed
      default: self = .running
      }
    }
  }

  /// The step's number in the turn; a server from before steps sends none and the number is the order of arrival.
  public var id: Int
  public var tool: String
  public var state: State
  public var title: String?
  public var detail: String?
  /// How long the tool ran; `nil` while it runs.
  public var ms: Int?

  public var kind: ToolKind { ToolKind(tool: tool) }
  public var isCommentary: Bool { kind == .commentary }

  public init(
    id: Int, tool: String, state: State = .running, title: String? = nil, detail: String? = nil, ms: Int? = nil
  ) {
    self.id = id
    self.tool = tool
    self.state = state
    self.title = title
    self.detail = detail
    self.ms = ms
  }

  public init(_ step: AgentStep) {
    self.init(
      id: step.step, tool: step.tool, state: State(wire: step.state), title: step.title, detail: step.detail,
      ms: step.ms)
  }
}

/// What is known of a reply while `act` runs: the text streamed so far and the steps taken. Display only: never logged, stored or
/// sent to telemetry.
public struct LiveTurn: Equatable, Sendable {
  /// The attempt the turn belongs to; 0 while only the memo detail's steps are known (the first event names it).
  public var attempt: Int
  /// The highest `seq` applied; 0 when none.
  public var seq: Int
  public var text: String
  /// The steps of this attempt, in order of their number (a commentary line is one too).
  public var steps: [LiveStep]
  /// When the turn started: the memo's `act` step when the detail says, else the first event seen.
  public var startedAt: Date?
  /// A delta was missed (the first one seen was not `seq` 1, or one was skipped): `text` has a hole until a seed fills it.
  public var hasGap: Bool

  public init(
    attempt: Int, seq: Int = 0, text: String = "", steps: [LiveStep] = [], startedAt: Date? = nil, hasGap: Bool = false
  ) {
    self.attempt = attempt
    self.seq = seq
    self.text = text
    self.steps = steps
    self.startedAt = startedAt
    self.hasGap = hasGap
  }

  /// The text to show: nothing while it has a hole.
  public var shownText: String { hasGap ? "" : text }
  /// The tools started, in order (a tool may repeat); a line between tools is no tool.
  public var tools: [String] { steps.filter { !$0.isCommentary }.map(\.tool) }
  /// The step that runs now, else the last tool that ran.
  public var currentStep: LiveStep? {
    let tools = steps.filter { !$0.isCommentary }
    return tools.last { $0.state == .running } ?? tools.last
  }
  public var currentTool: String? { currentStep?.tool }
}

/// The live turns of the memos a screen follows, folded from `memo.delta` / `memo.activity` and seeded from a memo detail's
/// `partialReply` and `activity`. `attempt` is a per-memo in-memory counter that restarts at 1 after a server restart, so a
/// (re)connect (`.ready`) forgets everything and the caller seeds again.
public struct LiveTurns: Equatable, Sendable {
  private var turns: [String: LiveTurn] = [:]

  public init() {}

  public func turn(for memoID: String) -> LiveTurn? { turns[memoID] }

  public mutating func reset() { turns = [:] }

  public mutating func drop(memoID: String) { turns[memoID] = nil }

  /// `now` is when the event arrived: it starts the clock of a turn first seen here.
  public mutating func apply(_ event: ServerEvent, at now: Date = Date()) {
    switch event {
    case .ready:
      reset()
    case .memoDelta(let delta):
      apply(delta, at: now)
    case .memoActivity(let activity):
      apply(activity, at: now)
    case .memoUpdated, .memoDone, .askUpdated, .pinUpdated, .threadUpdated, .callUpdated:
      break
    }
  }

  /// Seeds a running memo from its detail: the partial reply as the base the deltas append to, the steps taken so far (an event
  /// that ended one since is never undone) and when `act` started. Each part is optional.
  public mutating func seed(
    memoID: String, partial: PartialReply?, steps: [AgentStep] = [], startedAt: Date? = nil
  ) {
    guard partial != nil || !steps.isEmpty else { return }
    if let partial { seedText(memoID: memoID, partial: partial) }
    guard !steps.isEmpty || startedAt != nil else { return }
    var turn = turns[memoID] ?? LiveTurn(attempt: 0)
    for step in steps.map(LiveStep.init) { merge(step, into: &turn) }
    if let startedAt { turn.startedAt = startedAt }
    turns[memoID] = turn
  }

  private mutating func seedText(memoID: String, partial: PartialReply) {
    guard var turn = turns[memoID], turn.attempt == partial.attempt || turn.attempt == 0 else {
      turns[memoID] = LiveTurn(attempt: partial.attempt, seq: partial.seq, text: partial.text)
      return
    }
    turn.attempt = partial.attempt
    guard partial.seq >= turn.seq else {
      turns[memoID] = turn
      return
    }
    turn.text = partial.text
    turn.seq = partial.seq
    turn.hasGap = false
    turns[memoID] = turn
  }

  private mutating func apply(_ delta: MemoDelta, at now: Date) {
    guard var turn = turns[delta.id], turn.attempt == delta.attempt || turn.attempt == 0 else {
      turns[delta.id] = LiveTurn(
        attempt: delta.attempt, seq: delta.seq, text: delta.text, startedAt: now, hasGap: delta.seq != 1)
      return
    }
    turn.attempt = delta.attempt
    guard delta.seq > turn.seq else {
      turns[delta.id] = turn
      return
    }
    if delta.seq != turn.seq + 1 { turn.hasGap = true }
    turn.text += delta.text
    turn.seq = delta.seq
    turns[delta.id] = turn
  }

  private mutating func apply(_ activity: MemoActivity, at now: Date) {
    guard var turn = turns[activity.id], turn.attempt == activity.attempt || turn.attempt == 0 else {
      var fresh = LiveTurn(attempt: activity.attempt, startedAt: now)
      merge(step(of: activity, in: fresh), into: &fresh)
      turns[activity.id] = fresh
      return
    }
    turn.attempt = activity.attempt
    merge(step(of: activity, in: turn), into: &turn)
    turns[activity.id] = turn
  }

  /// The step an event describes. One without a number (a server from before steps) is a start, numbered by arrival.
  private func step(of activity: MemoActivity, in turn: LiveTurn) -> LiveStep {
    LiveStep(
      id: activity.step ?? (turn.steps.map(\.id).max() ?? 0) + 1, tool: activity.tool,
      state: LiveStep.State(wire: activity.state), title: activity.title, detail: activity.detail, ms: activity.ms)
  }

  /// A step is reported again when it ends: it replaces the row of its number, and an end is never taken back by a late start.
  private func merge(_ step: LiveStep, into turn: inout LiveTurn) {
    guard let index = turn.steps.firstIndex(where: { $0.id == step.id }) else {
      turn.steps.append(step)
      turn.steps.sort { $0.id < $1.id }
      return
    }
    var known = turn.steps[index]
    if known.state != .running, step.state == .running { return }
    known.tool = step.tool
    known.state = step.state
    known.title = step.title ?? known.title
    known.detail = step.detail ?? known.detail
    known.ms = step.ms ?? known.ms
    turn.steps[index] = known
  }
}
