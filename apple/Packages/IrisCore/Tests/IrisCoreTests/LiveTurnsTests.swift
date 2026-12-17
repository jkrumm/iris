import Foundation
import Testing

@testable import IrisCore

@Suite("LiveTurns")
struct LiveTurnsTests {
  private func delta(_ seq: Int, _ text: String, attempt: Int = 1, id: String = "m") -> ServerEvent {
    .memoDelta(MemoDelta(id: id, attempt: attempt, seq: seq, text: text))
  }

  private func activity(_ tool: String, attempt: Int = 1, id: String = "m") -> ServerEvent {
    .memoActivity(MemoActivity(id: id, attempt: attempt, tool: tool))
  }

  @Test("deltas append and a replayed seq is dropped")
  func appends() {
    var live = LiveTurns()
    #expect(live.turn(for: "m") == nil)
    live.apply(delta(1, "Hel"))
    #expect(live.turn(for: "m")?.shownText == "Hel")
    live.apply(delta(2, "lo"))
    #expect(live.turn(for: "m")?.shownText == "Hello")
    live.apply(delta(2, "lo"))
    live.apply(delta(1, "Hel"))
    #expect(live.turn(for: "m")?.shownText == "Hello")
    #expect(live.turn(for: "m")?.seq == 2)
  }

  @Test("a new attempt resets text and tools")
  func newAttempt() {
    var live = LiveTurns()
    live.apply(activity("terminal"))
    live.apply(delta(1, "old"))
    live.apply(delta(1, "new", attempt: 2))
    #expect(live.turn(for: "m")?.shownText == "new")
    #expect(live.turn(for: "m")?.tools == [])
    live.apply(activity("web", attempt: 3))
    #expect(live.turn(for: "m")?.shownText == "")
    #expect(live.turn(for: "m")?.tools == ["web"])
  }

  @Test("ready forgets every turn")
  func ready() {
    var live = LiveTurns()
    live.apply(delta(1, "a", id: "x"))
    live.apply(activity("web", id: "y"))
    live.apply(.ready)
    #expect(live.turn(for: "x") == nil && live.turn(for: "y") == nil)
  }

  @Test("a mid-turn open hides the text until a seed fills the gap, then later deltas append")
  func midTurn() {
    var live = LiveTurns()
    live.apply(delta(5, "tail"))
    #expect(live.turn(for: "m")?.shownText == "")
    live.seed(memoID: "m", partial: PartialReply(attempt: 1, seq: 6, text: "partial"))
    #expect(live.turn(for: "m")?.shownText == "partial")
    live.apply(delta(6, "x"))
    live.apply(delta(3, "x"))
    #expect(live.turn(for: "m")?.shownText == "partial")
    live.apply(delta(7, "!"))
    #expect(live.turn(for: "m")?.shownText == "partial!")
  }

  @Test("a skipped delta opens a gap")
  func skipped() {
    var live = LiveTurns()
    live.apply(delta(1, "a"))
    live.apply(delta(3, "c"))
    #expect(live.turn(for: "m")?.shownText == "")
  }

  @Test("a seed with a lower seq keeps ours; a seed of another attempt replaces; no partial is a no-op")
  func seeds() {
    var live = LiveTurns()
    live.seed(memoID: "m", partial: nil)
    #expect(live.turn(for: "m") == nil)
    live.apply(activity("web"))
    live.apply(delta(1, "a"))
    live.apply(delta(2, "b"))
    live.seed(memoID: "m", partial: PartialReply(attempt: 1, seq: 1, text: "a"))
    #expect(live.turn(for: "m")?.shownText == "ab")
    live.seed(memoID: "m", partial: PartialReply(attempt: 1, seq: 2, text: "AB"))
    #expect(live.turn(for: "m")?.shownText == "AB")
    #expect(live.turn(for: "m")?.tools == ["web"])
    live.seed(memoID: "m", partial: PartialReply(attempt: 2, seq: 4, text: "other"))
    #expect(live.turn(for: "m")?.shownText == "other")
    #expect(live.turn(for: "m")?.tools == [])
    live.seed(memoID: "n", partial: PartialReply(attempt: 1, seq: 2, text: "fresh"))
    #expect(live.turn(for: "n")?.shownText == "fresh")
  }

  private func step(
    _ number: Int?, _ tool: String, _ state: String?, title: String? = nil, detail: String? = nil, ms: Int? = nil,
    attempt: Int = 1
  ) -> ServerEvent {
    .memoActivity(
      MemoActivity(
        id: "m", attempt: attempt, tool: tool, step: number, state: state, title: title, detail: detail, ms: ms))
  }

  private let t0 = Date(timeIntervalSince1970: 1_000)

  @Test("a step's end replaces its row; a line between tools is a step that is no tool")
  func stepStates() {
    var live = LiveTurns()
    live.apply(step(1, "terminal", "started", title: "build check"), at: t0)
    #expect(live.turn(for: "m")?.steps.map(\.state) == [.running])
    live.apply(step(1, "terminal", "done", title: "build check", ms: 1_260))
    live.apply(step(2, "commentary", "done", title: "Checking the second entry."))
    live.apply(step(3, "web", "started", title: "Searching the web"))
    live.apply(step(3, "web", "failed", ms: 400))
    let turn = live.turn(for: "m")
    #expect(turn?.steps.map(\.id) == [1, 2, 3])
    #expect(turn?.steps.map(\.state) == [.done, .done, .failed])
    #expect(turn?.steps[0].ms == 1_260 && turn?.steps[0].title == "build check")
    #expect(turn?.steps[2].title == "Searching the web", "an end without words keeps the start's")
    #expect(turn?.steps[2].ms == 400)
    #expect(turn?.tools == ["terminal", "web"])
    #expect(turn?.steps[1].isCommentary == true)
    #expect(turn?.startedAt == t0)
    // The first event of a turn may be a line between tools: it still opens the turn.
    var other = LiveTurns()
    other.apply(step(1, "commentary", "done", title: "Looking."))
    #expect(other.turn(for: "m")?.tools == [])
    #expect(other.turn(for: "m")?.steps.count == 1)
  }

  @Test("a late start never takes an end back, and steps stay in the order of their number")
  func lateStart() {
    var live = LiveTurns()
    live.apply(step(2, "web", "started"))
    live.apply(step(1, "terminal", "done"))
    live.apply(step(1, "terminal", "started"))
    #expect(live.turn(for: "m")?.steps.map(\.id) == [1, 2])
    #expect(live.turn(for: "m")?.steps.first?.state == .done)
    #expect(live.turn(for: "m")?.currentStep?.tool == "web")
  }

  @Test("a server from before steps sends no number or state: each event is a start, numbered by arrival")
  func oldServer() {
    var live = LiveTurns()
    live.apply(step(nil, "terminal", nil))
    live.apply(step(nil, "terminal", nil))
    live.apply(step(nil, "web", nil))
    let turn = live.turn(for: "m")
    #expect(turn?.steps.map(\.id) == [1, 2, 3])
    #expect(turn?.steps.allSatisfy { $0.title == nil && $0.state == .running } == true)
    #expect(turn?.tools == ["terminal", "terminal", "web"])
  }

  @Test("the current step is the one that runs, else the last tool")
  func current() {
    var live = LiveTurns()
    live.apply(step(1, "terminal", "started"))
    live.apply(step(2, "web", "started"))
    live.apply(step(1, "terminal", "done"))
    #expect(live.turn(for: "m")?.currentStep?.tool == "web")
    live.apply(step(2, "web", "done"))
    live.apply(step(3, "commentary", "done", title: "Now the answer."))
    #expect(live.turn(for: "m")?.currentStep?.tool == "web", "a line between tools is never the current step")
  }

  @Test("a reconnect in mid-turn: the detail's steps and start seed the turn, later events carry on")
  func reconnect() {
    var live = LiveTurns()
    live.apply(.ready)
    let steps = [
      AgentStep(step: 1, tool: "terminal", state: "done", title: "build check", detail: "read flow", ms: 900),
      AgentStep(step: 2, tool: "commentary", state: "done", title: "Two entries."),
      AgentStep(step: 3, tool: "web", state: "started", title: "Searching the web"),
    ]
    live.seed(memoID: "m", partial: nil, steps: steps, startedAt: t0)
    var turn = live.turn(for: "m")
    #expect(turn?.steps.count == 3 && turn?.startedAt == t0)
    #expect(turn?.attempt == 0)
    #expect(turn?.currentStep?.title == "Searching the web")
    // The first event names the attempt and keeps what was seeded; the web step ends.
    live.apply(step(3, "web", "done", ms: 2_100))
    live.apply(step(4, "terminal", "started", title: "deploy"))
    turn = live.turn(for: "m")
    #expect(turn?.attempt == 1)
    #expect(turn?.steps.map(\.state) == [.done, .done, .done, .running])
    #expect(turn?.startedAt == t0)
    // Text of the same memo seeds on top without losing the steps; its attempt must agree with the one the events named.
    live.seed(memoID: "m", partial: PartialReply(attempt: 1, seq: 2, text: "so far"))
    #expect(live.turn(for: "m")?.shownText == "so far")
    #expect(live.turn(for: "m")?.steps.count == 4)
    live.apply(delta(3, " more"))
    #expect(live.turn(for: "m")?.shownText == "so far more")
  }

  @Test("seeded steps do not undo an end the events already brought")
  func seedAfterEvent() {
    var live = LiveTurns()
    live.apply(step(1, "terminal", "done", ms: 5))
    live.seed(memoID: "m", partial: nil, steps: [AgentStep(step: 1, tool: "terminal", state: "started", title: "x")])
    #expect(live.turn(for: "m")?.steps.first?.state == .done)
    live.seed(memoID: "m", partial: nil, steps: [])
    #expect(live.turn(for: "m")?.steps.count == 1)
  }

  @Test("a step's kind comes from its tool")
  func kinds() {
    #expect(ToolKind(tool: "terminal") == .terminal)
    #expect(ToolKind(tool: "web") == .web)
    #expect(ToolKind(tool: "commentary") == .commentary)
    #expect(ToolKind(tool: "calendar") == .other)
  }

  @Test("activity comes before text; tools keep their order, repeats included")
  func tools() {
    var live = LiveTurns()
    live.apply(activity("terminal"))
    #expect(live.turn(for: "m")?.shownText == "")
    live.apply(activity("web"))
    live.apply(activity("terminal"))
    #expect(live.turn(for: "m")?.tools == ["terminal", "web", "terminal"])
    #expect(live.turn(for: "m")?.currentTool == "terminal")
    live.apply(delta(1, "hi"))
    #expect(live.turn(for: "m")?.tools.count == 3)
    #expect(live.turn(for: "m")?.shownText == "hi")
    live.drop(memoID: "m")
    #expect(live.turn(for: "m") == nil)
  }
}
