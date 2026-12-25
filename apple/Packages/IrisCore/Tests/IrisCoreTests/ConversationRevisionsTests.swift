import Testing

@testable import IrisCore

@Suite("ConversationRevisions")
struct ConversationRevisionsTests {
  @Test("events from before the opening load do not move the number when the load brings their memos")
  func joiningIsQuiet() {
    let counts = ["a": 2, "b": 3, "other": 9]
    var open = ConversationRevisions(anchor: "a")
    let before = open.changes(in: counts)
    open.join(["a", "b"], at: counts)
    #expect(open.changes(in: counts) == before)
  }

  @Test("an event during the load and every one after it move the number; another conversation's does not")
  func laterEventsMove() {
    var counts = ["a": 2, "b": 3]
    var open = ConversationRevisions(anchor: "a")
    let before = open.changes(in: counts)
    let asked = counts
    counts["b"] = 4
    open.join(["a", "b"], at: asked)
    #expect(open.changes(in: counts) == before + 1, "b changed after the load read the counts")
    open.join(["a", "b"], at: counts)
    #expect(open.changes(in: counts) == before + 1, "a memo keeps the baseline it joined with")
    counts["a"] = 3
    counts["other"] = 1
    #expect(open.changes(in: counts) == before + 2)
  }
}
