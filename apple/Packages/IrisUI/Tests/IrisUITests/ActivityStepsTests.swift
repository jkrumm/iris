import Foundation
import IrisCore
import Testing

@testable import IrisUI

@Suite("Activity steps")
struct ActivityStepsTests {
  private func step(
    _ id: Int, _ title: String, kind: ToolKind = .terminal, state: ActivityStep.State = .done, detail: String? = nil,
    seconds: Double? = nil
  ) -> ActivityStep {
    ActivityStep(id: id, kind: kind, state: state, title: title, detail: detail, seconds: seconds)
  }

  @Test("the same title in a row is one step with a count, its time summed and its end the last one's")
  func grouping() {
    let rows = [
      step(1, "Searching the web", kind: .web, detail: "first", seconds: 1.5),
      step(2, "Searching the web", kind: .web, detail: "second", seconds: 0.5),
      step(3, "Searching the web", kind: .web, state: .running),
      step(4, "Run a command"),
    ].grouped()
    #expect(rows.map(\.id) == [1, 4])
    #expect(rows[0].count == 3)
    #expect(rows[0].state == .running)
    #expect(rows[0].seconds == 2.0)
    #expect(rows[0].detail == "second", "a step without a detail keeps the one before")
    #expect(rows[1].count == 1)
  }

  @Test("a different title, or a line between tools, ends a group")
  func groupingBreaks() {
    let comment = ActivityStep(id: 2, kind: .commentary, title: "Checking.")
    let rows = [step(1, "Run"), comment, step(3, "Run"), step(4, "Other"), step(5, "Run")].grouped()
    #expect(rows.map(\.id) == [1, 2, 3, 4, 5])
    #expect(rows.allSatisfy { $0.count == 1 })
    // A failed step in the middle of a group does not mark the group failed: the latest decides.
    let failedThenDone = [step(1, "Run", state: .failed), step(2, "Run")].grouped()
    #expect(failedThenDone.first?.state == .done)
    #expect([step(1, "Run"), step(2, "Run", state: .failed)].grouped().first?.state == .failed)
  }

  @Test("a group with no times has none; a line between tools is no step")
  func counts() {
    #expect([step(1, "Run"), step(2, "Run")].grouped().first?.seconds == nil)
    let steps = [step(1, "Run"), ActivityStep(id: 2, kind: .commentary, title: "Hm."), step(3, "Run")]
    #expect(steps.stepCount == 2)
    #expect(steps.grouped().stepCount == 2)
  }

  @Test("the digest keeps the last three steps and the lines between them; the rest is one count")
  func digest() {
    let steps = [
      step(1, "A"), step(2, "A"), step(3, "B"), step(4, "C"),
      ActivityStep(id: 5, kind: .commentary, title: "Between."), step(6, "D"), step(7, "E", state: .running),
    ]
    let digest = ActivityDigest(steps)
    #expect(digest.rows.map(\.id) == [4, 5, 6, 7])
    #expect(digest.hiddenCount == 3, "A twice and B, counted as steps")
    let four = ActivityDigest([step(1, "A"), step(2, "B"), step(3, "C"), step(4, "D")])
    #expect(four.hiddenCount == 1 && four.rows.map(\.id) == [2, 3, 4])
  }

  @Test("a short turn shows everything and counts nothing as hidden")
  func shortDigest() {
    let steps = [ActivityStep(id: 1, kind: .commentary, title: "Starting."), step(2, "A"), step(3, "B")]
    let digest = ActivityDigest(steps)
    #expect(digest.rows.map(\.id) == [1, 2, 3] && digest.hiddenCount == 0)
    #expect(ActivityDigest([]).rows.isEmpty)
  }

  @Test("the live turn's current step runs, else it is the last tool")
  func current() {
    let live = ActivityLive(steps: [step(1, "A"), step(2, "B", state: .running), step(3, "C", state: .done)])
    #expect(live.current?.title == "B")
    #expect(ActivityLive(steps: [step(1, "A")]).current?.title == "A")
    #expect(ActivityLive(steps: [ActivityStep(id: 1, kind: .commentary, title: "Hm.")]).current == nil)
  }

  @Test("a recap says how long the steps took and how many there were; with no step, the tools of an old reply")
  func recap() {
    let steps = [
      step(1, "A", seconds: 1.5), ActivityStep(id: 2, kind: .commentary, title: "Hm."), step(3, "B", seconds: 2),
    ]
    let recap = ActivityRecap(steps: steps)
    #expect(recap.stepCount == 2 && recap.seconds == 3.5 && recap.canOpen && !recap.isEmpty)
    let old = ActivityRecap(toolNames: ["terminal", "web"])
    #expect(old.stepCount == 0 && old.seconds == nil && !old.canOpen && !old.isEmpty)
    #expect(ActivityRecap().isEmpty)
    #expect(ActivityRecap(steps: [step(1, "A")]).seconds == nil)
  }

  @Test("a step takes the server's words, else the app's for its tool")
  func words() {
    let label: (String) -> String = { "Using \($0)" }
    let titled = LiveStep(id: 1, tool: "terminal", state: .done, title: "build check", detail: "read", ms: 1_500)
    #expect(ActivityStep(titled, label: label).title == "build check")
    #expect(ActivityStep(titled, label: label).seconds == 1.5)
    let bare = LiveStep(id: 2, tool: "web")
    #expect(ActivityStep(bare, label: label).title == "Using web")
    #expect(ActivityStep(LiveStep(id: 3, tool: "web", title: ""), label: label).title == "Using web")
    let stored = AgentStep(step: 4, tool: "terminal", state: "failed", title: "deploy", ms: 20)
    #expect(ActivityStep(stored, label: label).state == .failed)
  }

  @Test("durations read as seconds with a tenth below ten, whole seconds, then minutes, in the reader's decimal mark")
  func durations() {
    let en = Locale(identifier: "en")
    let de = Locale(identifier: "de")
    #expect(ActivityText.duration(1.26, locale: en) == "1.3 s")
    #expect(ActivityText.duration(1.26, locale: de) == "1,3 s")
    #expect(ActivityText.duration(0.01, locale: en) == "0.1 s")
    #expect(ActivityText.duration(9.96, locale: en) == "10 s")
    #expect(ActivityText.duration(42.4, locale: en) == "42 s")
    #expect(ActivityText.duration(59.7, locale: en) == "1 min")
    #expect(ActivityText.duration(65, locale: de) == "1 min 5 s")
    #expect(ActivityText.duration(120, locale: en) == "2 min")
    #expect(ActivityText.duration(-3, locale: en) == "0.1 s")
  }

  @MainActor
  @Test(
    "a step is said once however many bubbles show it and however late; the same words in a later turn are a new step")
  func announcer() async {
    var clock = Date(timeIntervalSince1970: 100)
    var said: [String] = []
    let announcer = StepAnnouncer()
    let working = announcer.scoped(to: "a")
    let streaming = announcer.scoped(to: "a")
    let later = announcer.scoped(to: "b")
    let web = ActivityStep(id: 2, kind: .web, title: "Searching the web")
    func say(_ scope: StepAnnouncement, _ step: ActivityStep) async {
      await scope.announcer.announce(
        step.title, key: "\(scope.turn)/\(step.id)", now: { clock }, post: { said.append($0) })
    }
    await say(working, web)
    #expect(announcer.wait(for: "a/3", now: clock.addingTimeInterval(1)) == 4, "the next step waits out the pacing")
    clock = clock.addingTimeInterval(8)
    await say(streaming, web)
    #expect(said == ["Searching the web"], "the bubble that takes over, even much later, stays quiet")
    clock = clock.addingTimeInterval(60)
    await say(later, web)
    #expect(said == ["Searching the web", "Searching the web"], "the same title in turn b is a new step")
    #expect(StepAnnouncer().scoped(to: nil).turn == "")
  }

  @Test("VoiceOver hears a step at once the first time, then at most every five seconds")
  func pacing() {
    let start = Date(timeIntervalSince1970: 100)
    #expect(AnnouncementPacing.delay(since: nil, now: start) == 0)
    #expect(AnnouncementPacing.delay(since: start, now: start) == 5)
    #expect(AnnouncementPacing.delay(since: start, now: start.addingTimeInterval(3.5)) == 1.5)
    #expect(AnnouncementPacing.delay(since: start, now: start.addingTimeInterval(9)) == 0)
    #expect(
      AnnouncementPacing.delay(since: start, now: start.addingTimeInterval(-50)) == 5,
      "a clock that went back never waits longer")
  }
}
