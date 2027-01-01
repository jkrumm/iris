import CoreGraphics
import Testing

@testable import IrisUI

struct ConversationOpeningTests {
  private func question(_ id: String) -> ConversationTurn {
    ConversationTurn(id: id, memoID: id, date: nil, content: .user("Question"))
  }

  private func answer(_ id: String, sender: String? = nil) -> ConversationTurn {
    ConversationTurn(id: id, memoID: id, date: nil, content: .assistant("Answer", mermaid: [:]), sender: sender)
  }

  private func opening(
    _ turns: [ConversationTurn], unread: Int = 0, height: CGFloat? = 100
  ) -> ConversationOpening {
    ConversationOpening.choose(turns: turns, unread: unread, newestAnswerHeight: height, viewportHeight: 600)
  }

  @Test("unread posts open at the first unread one")
  func unread() {
    let turns = [answer("a", sender: "Reports"), answer("b", sender: "Reports"), answer("c", sender: "Reports")]
    #expect(opening(turns, unread: 2) == .turn("b"))
    #expect(opening(turns, unread: 9) == .turn("a"))
  }

  @Test("a newest answer taller than the screen opens at its first line")
  func tallAnswer() {
    #expect(opening([question("q"), answer("a")], height: 900) == .turn("a"))
  }

  @Test("short turns, and a question still waiting for its answer, open at the bottom")
  func bottom() {
    #expect(opening([question("q"), answer("a")]) == .bottom)
    #expect(opening([answer("a"), question("q")], height: 900) == .bottom)
    #expect(opening([], height: nil) == .bottom)
  }

  @Test("45 turns show the newest 40, and more when the first unread one is older")
  func window() {
    let turns = (0..<45).map { answer("\($0)", sender: "Reports") }
    #expect(ConversationOpening.hiddenCount(turns: turns, unread: 0) == 5)
    #expect(ConversationOpening.hiddenCount(turns: turns, unread: 3) == 5)
    #expect(ConversationOpening.hiddenCount(turns: turns, unread: 43) == 2)
    #expect(opening(turns, unread: 43) == .turn("2"))
    #expect(ConversationOpening.hiddenCount(turns: Array(turns.prefix(10)), unread: 0) == 0)
  }
}
